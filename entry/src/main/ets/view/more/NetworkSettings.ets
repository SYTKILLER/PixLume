import { FunctionConstants } from '../../common/constants/FunctionConstants';
import { appSettings } from '../../common/entity/SettingsModel';
import { IpSpeedResult, networkModeManager } from '../../common/utils/network/NetworkModeManager';
import { toastUtil } from '../../common/utils/ToastUtils';
import { NaviContainer } from '../../components/NaviContainer';
import { PixState } from '../../entryability/AppState';

@Builder
export function NetworkSettingsBuilder() {
  NetworkSettings()
}

/**
 * 独立网络设置页（纯 ArkTS 方案）：
 * - 直连模式（自动 / 开启 / 关闭）
 * - 自定义代理（HTTP / SOCKS5 + 主机 + 端口）
 * - 图床 CDN 候选 IP 吞吐测速（保留 SNI 与证书校验）与一键连通性自检
 */
@ComponentV2
struct NetworkSettings {
  @Local directMode: string = appSettings.direct_connect_mode;
  @Local proxyEnabled: boolean = appSettings.proxy_enabled;
  @Local proxyScheme: string = appSettings.proxy_scheme || 'http';
  @Local proxyHost: string = appSettings.proxy_host;
  @Local proxyPort: string = appSettings.proxy_port;

  @Local speedTesting: boolean = false;
  @Local selfChecking: boolean = false;
  @Local speedResultText: string = '';

  aboutToAppear(): void {
    this.directMode = appSettings.direct_connect_mode;
    this.proxyEnabled = appSettings.proxy_enabled;
    this.proxyScheme = appSettings.proxy_scheme || 'http';
    this.proxyHost = appSettings.proxy_host;
    this.proxyPort = appSettings.proxy_port;
    this.speedResultText = this.buildPersistedPoolText();
  }

  private buildPersistedPoolText(): string {
    const pool = appSettings.speed_test_pool.trim();
    if (!pool) return '';
    const lines = pool.split(',')
      .filter((s: string) => s.trim().length > 0)
      .map((ip: string, idx: number) => `${idx + 1}. ${ip.trim()}`);
    return `上次测速胜出图床 IP 池：\n${lines.join('\n')}`;
  }

  private saveProxySettings(): void {
    const host = this.proxyHost.trim();
    const port = this.proxyPort.trim();
    if (this.proxyEnabled && (!host || !port)) {
      toastUtil.showToast({ message: '请填写代理主机与端口' });
      return;
    }
    if (port && !/^\d{1,5}$/.test(port)) {
      toastUtil.showToast({ message: '端口格式不正确' });
      return;
    }
    appSettings.proxy_enabled = this.proxyEnabled;
    appSettings.proxy_scheme = this.proxyScheme;
    appSettings.proxy_host = host;
    appSettings.proxy_port = port;
    appSettings.save();
    networkModeManager.onProxyConfigChanged();
    toastUtil.showToast({
      message: this.proxyEnabled ? `代理已保存：${this.proxyScheme}://${host}:${port}` : '已关闭自定义代理'
    });
  }

  private async runCdnSpeedTest(): Promise<void> {
    if (this.speedTesting) return;
    this.speedTesting = true;
    try {
      const results: IpSpeedResult[] = await networkModeManager.testImageCdnSpeed();
      const lines = results.map((r: IpSpeedResult, idx: number) => {
        if (r.ok) {
          return `${idx + 1}. ${r.ip}  ${r.speedKBs} KB/s (TTFB ${r.ttfbMs}ms)`;
        }
        return `${idx + 1}. ${r.ip}  失败 (${r.error})`;
      });
      this.speedResultText = lines.join('\n');
      const okCount = results.filter((r: IpSpeedResult) => r.ok).length;
      toastUtil.showToast({
        message: okCount > 0 ? `测速完成，已应用最快 IP：${results[0].ip}` : '候选图床 IP 均测速失败'
      });
      this.showDialog('图床 CDN 测速结果', this.speedResultText);
    } finally {
      this.speedTesting = false;
    }
  }

  private async runSelfCheck(): Promise<void> {
    if (this.selfChecking) return;
    this.selfChecking = true;
    try {
      const report = await networkModeManager.runSelfCheck();
      this.showDialog('网络连通性自检', report);
    } finally {
      this.selfChecking = false;
    }
  }

  private showDialog(title: string, message: string): void {
    toastUtil.showAlertDialog({
      title,
      message,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '确定', action: () => {} }
    });
  }

  build() {
    NaviContainer({
      title: $r('app.string.network_settings'),
      content: () => {
        this.Content();
      }
    })
  }

  @Builder
  Content() {
    Scroll() {
      Column({ space: 16 }) {
        // 状态概览卡片
        Column({ space: 6 }) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.network_acceleration'))
              .fontSize(20)
              .fontColor([PixState.currentThemeColor])
            Text(networkModeManager.statusText)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('sys.color.font_primary'))
          }
          Text(networkModeManager.ipPoolSummary)
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))

        // 直连模式分组
        this.SectionHeader('直连模式')
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            this.ModeChip('auto', $r('app.string.direct_connect_auto'))
            this.ModeChip('on', $r('app.string.direct_connect_on'))
            this.ModeChip('off', $r('app.string.direct_connect_off'))
          }
          .width('100%')
          Text('自动模式启动时并行探测普通网络与直连候选，普通链路不可用时自动切换；登录网页将同步经由 WebView 直连桥转发。')
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .lineHeight(18)
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))

        // 自定义代理分组
        this.SectionHeader('代理模式')
        Column({ space: 14 }) {
          Row() {
            Column({ space: 2 }) {
              Text('启用自定义代理')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
              Text('启用后 API、下载与 WebView 优先走代理，不叠加静态 DNS')
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Toggle({ type: ToggleType.Switch, isOn: this.proxyEnabled })
              .selectedColor(PixState.currentThemeColor)
              .onChange((isOn: boolean) => {
                this.proxyEnabled = isOn;
                if (!isOn) {
                  this.saveProxySettings();
                }
              })
          }
          .width('100%')

          if (this.proxyEnabled) {
            Row({ space: 8 }) {
              this.SchemeChip('http', 'HTTP')
              this.SchemeChip('socks5', 'SOCKS5')
            }
            .width('100%')

            Row({ space: 10 }) {
              TextInput({ placeholder: '代理地址，如 127.0.0.1', text: this.proxyHost })
                .layoutWeight(2)
                .height(42)
                .borderRadius(10)
                .onChange((v: string) => {
                  this.proxyHost = v;
                })
              TextInput({ placeholder: '端口', text: this.proxyPort })
                .type(InputType.Number)
                .layoutWeight(1)
                .height(42)
                .borderRadius(10)
                .onChange((v: string) => {
                  this.proxyPort = v;
                })
            }
            .width('100%')

            Button('保存并应用代理')
              .width('100%')
              .height(42)
              .borderRadius(10)
              .backgroundColor(PixState.currentThemeColor)
              .fontColor(Color.White)
              .onClick(() => {
                this.saveProxySettings();
              })
          }
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))

        // 诊断与测速分组
        this.SectionHeader('测速与诊断')
        Column({ space: 10 }) {
          Row() {
            Column({ space: 2 }) {
              Text('图床 CDN 候选 IP 测速')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
              Text('对候选图床 IP 实测吞吐并自动应用最快节点')
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Button(this.speedTesting ? '测速中...' : '开始测速')
              .height(34)
              .fontSize(13)
              .enabled(!this.speedTesting)
              .backgroundColor(PixState.currentThemeColor)
              .fontColor(Color.White)
              .onClick(() => {
                this.runCdnSpeedTest();
              })
          }
          .width('100%')

          if (this.speedResultText.length > 0) {
            Divider().color($r('sys.color.comp_divider'))
            Row() {
              Text('上次测速结果')
                .fontSize(14)
                .fontColor($r('sys.color.font_secondary'))
                .layoutWeight(1)
              Text('点击查看')
                .fontSize(13)
                .fontColor(PixState.currentThemeColor)
            }
            .width('100%')
            .padding({ top: 4, bottom: 4 })
            .onClick(() => {
              this.showDialog('图床 CDN 测速结果', this.speedResultText);
            })
          }

          Divider().color($r('sys.color.comp_divider'))

          Row() {
            Column({ space: 2 }) {
              Text('网络连通性自检')
                .fontSize(15)
                .fontColor($r('sys.color.font_primary'))
              Text('依次检测当前网络与直连候选可达性')
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Button(this.selfChecking ? '检测中...' : '开始检测')
              .height(34)
              .fontSize(13)
              .enabled(!this.selfChecking)
              .backgroundColor($r('sys.color.ohos_id_color_button_normal'))
              .fontColor($r('sys.color.font_primary'))
              .onClick(() => {
                this.runSelfCheck();
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))
      }
      .width('100%')
      .padding({
        left: PixState.PageMarginValue,
        right: PixState.PageMarginValue,
        top: 8,
        bottom: PixState.bottomRectHeight + 24
      })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
  }

  @Builder
  SectionHeader(title: string) {
    Text(title)
      .fontSize(13)
      .fontColor($r('sys.color.font_secondary'))
      .width('100%')
      .padding({ left: 4 })
  }

  @Builder
  ModeChip(mode: string, label: ResourceStr) {
    Text(label)
      .fontSize(14)
      .fontColor(this.directMode === mode ? Color.White : $r('sys.color.font_primary'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(38)
      .borderRadius(10)
      .backgroundColor(this.directMode === mode ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .onClick(() => {
        if (this.directMode === mode) return;
        this.directMode = mode;
        appSettings.direct_connect_mode = mode;
        appSettings.save();
        networkModeManager.onSettingChanged(mode);
      })
  }

  @Builder
  SchemeChip(scheme: string, label: string) {
    Text(label)
      .fontSize(13)
      .fontColor(this.proxyScheme === scheme ? Color.White : $r('sys.color.font_primary'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(34)
      .borderRadius(8)
      .backgroundColor(this.proxyScheme === scheme ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .onClick(() => {
        this.proxyScheme = scheme;
      })
  }
}
