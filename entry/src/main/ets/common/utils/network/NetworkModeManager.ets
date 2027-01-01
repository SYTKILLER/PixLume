import { ImageKnife, DnsOption, StaticDnsRuleItem } from '@ohos/imageknifepro';
import { rcp } from '@kit.RemoteCommunicationKit';
import { appSettings } from '../../entity/SettingsModel';
import { AppConstants } from '../../constants/AppConstants';
import { preferenceUtil } from '../persistence/PreferenceUtil';
import { toastUtil } from '../ToastUtils';
import { createLogger } from '../Logger';
import { DIRECT_HOST_CANDIDATES, DIRECT_PROBE_HOST, getPixivHostCandidates, isDirectHost } from '../HostMap';
import { NORMAL_PROBE_TIMEOUT_MS, DIRECT_PROBE_TIMEOUT_MS, probeHostCandidates, probeNormalEndpoint } from '../HostRefresher';

const logger = createLogger('NetworkModeManager')

/** 图床 CDN 单 IP 吞吐测速结果 */
export interface IpSpeedResult {
  ip: string;
  ok: boolean;
  bytes: number;
  totalMs: number;
  ttfbMs: number;
  speedKBs: number;
  error: string;
}

const SPEED_TEST_HOST = 'i.pximg.net';
const SPEED_TEST_PATH = '/c/600x1200_90/img-master/img/2016/04/29/03/33/27/56585648_p0_master1200.jpg';
const SPEED_TEST_RANGE_END = 262143; // 256KB
const SPEED_TEST_CONNECT_MS = 8000;
const SPEED_TEST_TRANSFER_MS = 15000;

/** 直连设置项取值 */
export type DirectConnectSetting = 'auto' | 'off' | 'on'

/** 探测后实际生效的网络模式 */
export type ResolvedNetworkMode = 'normal' | 'direct'

/**
 * 直连模式管理单例：APP 内三条网络链路（API / 图片 / 下载）统一从这里查询生效模式。
 *
 * - 职责：启动探测（自动模式）、胜出 IP 的内存与持久化、给 ImageKnife 下发静态 DNS 规则
 * - 时序约束：bootstrap() 必须在 EntryAbility.onCreate 内、loadContent / backgroundSyncData
 *   之前完成，保证任何请求与图片发出前链路已定型
 * - 失败语义：自动模式下普通网络与直连候选全部失败 → 置位待发通知（UI 就绪后 toast）并按普通模式放行
 */
@ObservedV2
export class NetworkModeManager {
  /** 设置项（appSettings.direct_connect_mode 的镜像，供状态展示） */
  @Trace setting: DirectConnectSetting = 'auto'
  /** 本次会话实际生效的模式（API 链路逐请求查询） */
  @Trace resolvedMode: ResolvedNetworkMode = 'normal'
  /** 基准主机探测到的直连 IP（设置页副标题展示用） */
  @Trace lastProbeIp: string = ''

  /** 各主机直连探测胜出的 IP（内存态，持久化于 preferences） */
  private winners: Record<string, string> = {}
  /** 自动模式探测双双失败时置位，UI 就绪后由 EntryAbility 消费并 toast */
  private pendingFailureNotice: boolean = false
  private bootstrapped: boolean = false
  /** 模式切换代际号：快速切换 on -> off -> auto 时丢弃过期后台探测回调 */
  private probeEpoch: number = 0

  /**
   * 启动探测入口。耗时预算：关闭 0ms；开启 0ms（后台刷新）；自动 ≤~2s（两路探测并行）
   */
  async bootstrap(): Promise<void> {
    if (this.bootstrapped) return
    this.bootstrapped = true
    this.setting = (appSettings.direct_connect_mode as DirectConnectSetting) || 'auto'
    await this.loadPersistedWinners()

    if (this.setting === 'off') {
      this.resolvedMode = 'normal'
      logger.info('bootstrap: mode=off -> normal')
      return
    }
    if (this.setting === 'on') {
      this.resolvedMode = 'direct'
      this.applyImageDns()
      this.refreshAllWinnersInBackground()
      logger.info('bootstrap: mode=on -> direct')
      return
    }

    // 自动模式：普通网络与直连候选两路并行探测，普通网络失败才切换直连
    const started = Date.now()
    const normalTask = probeNormalEndpoint(NORMAL_PROBE_TIMEOUT_MS)
    const directTask = probeHostCandidates(DIRECT_PROBE_HOST, DIRECT_PROBE_TIMEOUT_MS)
    const normalOk = await normalTask
    if (normalOk) {
      this.resolvedMode = 'normal'
      logger.info(`bootstrap: normal reachable in ${Date.now() - started}ms, keep normal`)
      this.refreshAllWinnersInBackground()
      return
    }
    const ip = await directTask
    if (ip) {
      this.resolvedMode = 'direct'
      logger.info(`bootstrap: normal failed, direct OK via ${ip} (${Date.now() - started}ms)`)
      // 补齐其余主机的胜出 IP 后再下发图片规则，避免图片域名落到无规则的普通链路
      await this.refreshAllWinners()
      this.applyImageDns()
    } else {
      this.resolvedMode = 'normal'
      this.pendingFailureNotice = true
      logger.warn(`bootstrap: normal & direct both failed (${Date.now() - started}ms), fallback normal`)
    }
  }

  /**
   * 设置项变更回调（设置页调用）。API 链路逐请求查询、立即生效；
   * 图片链路的 DNS 规则若未能即时生效，重启后完全生效。
   */
  onSettingChanged(value?: string): void {
    this.probeEpoch++;
    this.setting = ((value ?? appSettings.direct_connect_mode) as DirectConnectSetting) || 'auto';
    logger.info(`onSettingChanged: ${this.setting}`);
    if (this.setting === 'off') {
      this.resolvedMode = 'normal'
      // 以空规则覆盖，尽量即时停用图片直连
      try {
        ImageKnife.getInstance().setGlobalDnsOption(new DnsOption())
      } catch (e) {
        logger.warn(`clear image dns failed: ${getErrMsg(e)}`)
      }
      return
    }
    if (this.setting === 'on') {
      this.resolvedMode = 'direct'
      this.applyImageDns()
      this.refreshAllWinnersInBackground()
      toastUtil.showToast({ message: '直连已开启' })
      return
    }
    // auto：后台立即探测一次并应用结果
    this.reprobeAutoInBackground()
  }

  /** 当前生效的自定义代理 URL（空串表示未启用或配置不完整） */
  get proxyUrl(): string {
    if (!appSettings.proxy_enabled) {
      return '';
    }
    const host = appSettings.proxy_host.trim();
    const port = appSettings.proxy_port.trim();
    if (!host || !port) {
      return '';
    }
    const scheme = appSettings.proxy_scheme === 'socks5' ? 'socks5' : 'http';
    return `${scheme}://${host}:${port}`;
  }

  /** 是否处于有效自定义代理模式 */
  get isProxyActive(): boolean {
    return this.proxyUrl.length > 0;
  }

  /** 代理配置变更后同步刷新图片链路 DNS 状态 */
  onProxyConfigChanged(): void {
    if (this.isProxyActive) {
      try {
        ImageKnife.getInstance().setGlobalDnsOption(new DnsOption());
      } catch (e) {
        logger.warn(`clear image dns on proxy enable failed: ${getErrMsg(e)}`);
      }
    } else if (this.resolvedMode === 'direct') {
      this.applyImageDns();
    }
  }

  /** API/下载链路查询：该主机在当前模式下是否应走直连规则（自定义代理生效时不叠加静态 DNS） */
  isDirectModeForHost(host: string): boolean {
    if (this.isProxyActive) return false;
    return this.resolvedMode === 'direct' && isDirectHost(host) && !!this.winners[host]
  }

  /** 获取某主机探测胜出的直连 IP（无则返回空串） */
  getWinnerIp(host: string): string {
    return this.winners[host] ?? ''
  }

  /** 当前生效 IP 池摘要（网络设置页展示用） */
  get ipPoolSummary(): string {
    const apiIp = this.winners['app-api.pixiv.net'] || '-';
    const authIp = this.winners['oauth.secure.pixiv.net'] || '-';
    const imgIp = this.winners['i.pximg.net'] || '-';
    return `API: ${apiIp} · 认证: ${authIp} · 图床: ${imgIp}`;
  }

  /** 设置页副标题：当前链路状态 */
  get statusText(): string {
    if (this.isProxyActive) {
      return `代理模式 · ${appSettings.proxy_host.trim()}:${appSettings.proxy_port.trim()}`;
    }
    if (this.setting === 'off') return '已关闭'
    if (this.resolvedMode === 'direct') {
      return this.lastProbeIp ? `直连已生效 · ${this.lastProbeIp}` : '直连已生效'
    }
    return this.setting === 'on' ? '普通网络（直连不可用）' : '普通网络'
  }

  /**
   * 对图床候选 IP 逐一执行 256KB Range 吞吐测速（保留 SNI 与证书校验），
   * 按实测吞吐降序排列并应用胜出 IP 至图床直连池
   */
  async testImageCdnSpeed(): Promise<IpSpeedResult[]> {
    const candidates = getPixivHostCandidates(SPEED_TEST_HOST);
    const session = rcp.createSession();
    const results: IpSpeedResult[] = [];
    try {
      for (const ip of candidates) {
        results.push(await this.measureSingleCdnIp(session, ip));
      }
    } finally {
      session.close();
    }
    results.sort((a: IpSpeedResult, b: IpSpeedResult) => {
      if (a.ok !== b.ok) return a.ok ? -1 : 1;
      return b.speedKBs - a.speedKBs;
    });
    const okIps = results.filter((r: IpSpeedResult) => r.ok).map((r: IpSpeedResult) => r.ip);
    if (okIps.length > 0) {
      const best = okIps[0];
      this.winners['i.pximg.net'] = best;
      this.winners['s.pximg.net'] = best;
      appSettings.speed_test_pool = okIps.slice(0, 5).join(',');
      appSettings.save();
      try {
        await preferenceUtil.put(AppConstants.KEY_DIRECT_WINNERS, JSON.stringify(this.winners));
      } catch (e) {
        logger.warn(`persist speed test winner failed: ${getErrMsg(e)}`);
      }
      if (!this.isProxyActive && this.resolvedMode === 'direct') {
        this.applyImageDns();
      }
    }
    return results;
  }

  private async measureSingleCdnIp(session: rcp.Session, ip: string): Promise<IpSpeedResult> {
    const startAt = Date.now();
    let ttfbMs = -1;
    let receivedBytes = 0;
    try {
      const url = `https://${SPEED_TEST_HOST}${SPEED_TEST_PATH}`;
      const req = new rcp.Request(url, 'GET');
      req.headers = {
        'referer': 'https://app-api.pixiv.net/',
        'range': `bytes=0-${SPEED_TEST_RANGE_END}`
      };
      req.configuration = {
        dns: { dnsRules: [{ host: SPEED_TEST_HOST, port: 443, ipAddresses: [ip] }] },
        transfer: { timeout: { connectMs: SPEED_TEST_CONNECT_MS, transferMs: SPEED_TEST_TRANSFER_MS } },
        tracing: {
          httpEventsHandler: {
            onDownloadProgress: (_total: number, transferred: number) => {
              if (ttfbMs < 0 && transferred > 0) {
                ttfbMs = Date.now() - startAt;
              }
              if (transferred > receivedBytes) {
                receivedBytes = transferred;
              }
            }
          }
        }
      };
      const resp = await session.fetch(req);
      const totalMs = Math.max(1, Date.now() - startAt);
      const bytes = resp.body ? resp.body.byteLength : receivedBytes;
      if (ttfbMs < 0 && bytes > 0) {
        ttfbMs = totalMs;
      }
      const ok = resp.statusCode < 400 && bytes > 0;
      const bodyMs = Math.max(1, totalMs - Math.max(0, ttfbMs));
      const speedKBs = ok ? Math.round((bytes / 1024) / (bodyMs / 1000)) : 0;
      return {
        ip,
        ok,
        bytes,
        totalMs,
        ttfbMs,
        speedKBs,
        error: ok ? '' : `HTTP ${resp.statusCode}`
      };
    } catch (e) {
      const totalMs = Math.max(1, Date.now() - startAt);
      return {
        ip,
        ok: false,
        bytes: receivedBytes,
        totalMs,
        ttfbMs,
        speedKBs: 0,
        error: getErrMsg(e)
      };
    }
  }

  /** 网络连通性自检（返回可读诊断报告） */
  async runSelfCheck(): Promise<string> {
    const lines: string[] = [];
    lines.push(`当前策略：${this.statusText}`);
    if (this.isProxyActive) {
      const session = rcp.createSession();
      const start = Date.now();
      try {
        const req = new rcp.Request(`https://${DIRECT_PROBE_HOST}/`, 'GET');
        req.configuration = {
          proxy: { url: this.proxyUrl, createTunnel: 'auto' },
          transfer: { timeout: { connectMs: 8000, transferMs: 10000 } }
        };
        const resp = await session.fetch(req);
        lines.push(`代理探测：成功（HTTP ${resp.statusCode}，${Date.now() - start}ms）`);
      } catch (e) {
        lines.push(`代理探测：失败（${getErrMsg(e)}）`);
      } finally {
        session.close();
      }
      return lines.join('\n');
    }
    const t0 = Date.now();
    const normalOk = await probeNormalEndpoint(3000);
    lines.push(`普通网络：${normalOk ? `可用（${Date.now() - t0}ms）` : '不可用'}`);
    const t1 = Date.now();
    const directIp = await probeHostCandidates(DIRECT_PROBE_HOST, 3000);
    lines.push(`直连探测：${directIp ? `可用（${directIp}，${Date.now() - t1}ms）` : '全部候选超时'}`);
    lines.push(`当前 IP 池：${this.ipPoolSummary}`);
    return lines.join('\n');
  }

  /** 消费「双失败」待发通知（UI 就绪后由 EntryAbility 调用） */
  consumeFailureNotice(): boolean {
    const value = this.pendingFailureNotice
    this.pendingFailureNotice = false
    return value
  }

  /** 自动模式的后台重探测（设置切回自动时触发，带 probeEpoch 防止过期回包覆写） */
  private async reprobeAutoInBackground(): Promise<void> {
    const epoch = this.probeEpoch;
    const normalOk = await probeNormalEndpoint(NORMAL_PROBE_TIMEOUT_MS)
    if (epoch !== this.probeEpoch || this.setting !== 'auto') return;
    if (normalOk) {
      this.resolvedMode = 'normal'
      toastUtil.showToast({ message: '直连模式：自动（当前普通网络可用）' })
      return
    }
    const ip = await probeHostCandidates(DIRECT_PROBE_HOST, DIRECT_PROBE_TIMEOUT_MS)
    if (epoch !== this.probeEpoch || this.setting !== 'auto') return;
    if (ip) {
      this.resolvedMode = 'direct'
      await this.refreshAllWinners()
      if (epoch !== this.probeEpoch || this.setting !== 'auto') return;
      this.applyImageDns()
      toastUtil.showToast({ message: `已切换为直连 · ${ip}` })
    } else {
      this.resolvedMode = 'normal'
      toastUtil.showToast({ message: '网络连接失败' })
    }
  }

  /** 后台刷新全部主机的胜出 IP，完成后在非关闭且非代理态下重下图片规则 */
  private refreshAllWinnersInBackground(): void {
    const epoch = this.probeEpoch;
    this.refreshAllWinners().then(() => {
      if (epoch === this.probeEpoch && this.setting !== 'off' && !this.isProxyActive && this.resolvedMode === 'direct') {
        this.applyImageDns()
      }
    })
  }

  /** 并行探测映射表内全部主机，仅覆盖本次探测成功的主机 IP（避免全失败清空历史胜出 IP） */
  private async refreshAllWinners(): Promise<void> {
    const hosts = Object.keys(DIRECT_HOST_CANDIDATES)
    const results = await Promise.all(hosts.map((h: string) => probeHostCandidates(h, DIRECT_PROBE_TIMEOUT_MS)))
    let okCount = 0;
    const merged: Record<string, string> = {};
    for (const prevHost of Object.keys(this.winners)) {
      merged[prevHost] = this.winners[prevHost];
    }
    for (let i = 0; i < hosts.length; i++) {
      const ip = results[i]
      if (ip) {
        merged[hosts[i]] = ip
        okCount++
      }
    }
    if (okCount === 0) {
      logger.warn(`refreshAllWinners: 0/${hosts.length} hosts OK, keeping previous winners`);
      return;
    }
    this.winners = merged
    if (merged[DIRECT_PROBE_HOST]) {
      this.lastProbeIp = merged[DIRECT_PROBE_HOST]
    }
    try {
      await preferenceUtil.put(AppConstants.KEY_DIRECT_WINNERS, JSON.stringify(merged))
      logger.info(`refreshAllWinners: ${okCount}/${hosts.length} hosts OK`)
    } catch (e) {
      logger.warn(`persist winners failed: ${getErrMsg(e)}`)
    }
  }

  /** 把胜出 IP 下发给 ImageKnife（图片链路的直连规则，静态 DNS + 原 SNI/证书校验） */
  private applyImageDns(): void {
    if (this.setting === 'off' || this.isProxyActive) {
      return;
    }
    try {
      const hosts = Object.keys(this.winners)
      if (hosts.length === 0) return
      const dnsOption = new DnsOption()
      for (const host of hosts) {
        const item = new StaticDnsRuleItem()
        item.host = host
        item.port = 443
        item.ipAddresses = [this.winners[host]]
        dnsOption.staticDnsRule.push(item)
      }
      ImageKnife.getInstance().setGlobalDnsOption(dnsOption)
      logger.info(`applyImageDns: ${hosts.length} hosts applied`)
    } catch (e) {
      logger.error(`applyImageDns failed: ${getErrMsg(e)}`)
    }
  }

  private async loadPersistedWinners(): Promise<void> {
    try {
      const json = await preferenceUtil.get<string>(AppConstants.KEY_DIRECT_WINNERS, '')
      if (!json) return
      this.winners = JSON.parse(json) as Record<string, string>
      if (this.winners[DIRECT_PROBE_HOST]) {
        this.lastProbeIp = this.winners[DIRECT_PROBE_HOST]
      }
    } catch (e) {
      logger.warn(`load persisted winners failed: ${getErrMsg(e)}`)
    }
  }
}

function getErrMsg(e: Object): string {
  const err = e as Error
  return err?.message ?? String(e)
}

export const networkModeManager: NetworkModeManager = new NetworkModeManager()
