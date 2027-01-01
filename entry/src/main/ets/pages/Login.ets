import { curves } from '@kit.ArkUI';
import { NaviContainer } from '../components/NaviContainer';
import { PixState, _PixState } from '../entryability/AppState';
import { AccountContext } from '../services/PixivTypes';
import { accountState } from '../services/AccountState';
import { pixiv } from '../services/PixivService';
import { EventHub, EventKey } from '../common/utils/EventHub';
import { toastUtil } from '../common/utils/ToastUtils';
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('Login');

@Builder
export function LoginBuilder() {
  Login()
}

@ComponentV2
export struct Login {
  @Param mode: 'main' | 'router' = 'router';
  private pageStack: NavPathStack = new NavPathStack();
  @Local iconEnter: boolean = false;
  /** 历史 / 跨设备同步账号列表（点击一键登录） */
  @Local savedAccounts: AccountContext[] = [];
  @Local quickLoggingUserId: string = '';
  private readonly onSavedAccountsChanged = () => {
    this.refreshSavedAccounts();
  };

  aboutToAppear(): void {
    setTimeout(() => {
      this.iconEnter = true;
    }, 50);
    if (!PixState.isAddingAccount) {
      this.refreshSavedAccounts();
      EventHub.on(EventKey.SavedAccountsChanged, this.onSavedAccountsChanged);
    }
  }

  aboutToDisappear(): void {
    EventHub.off(EventKey.SavedAccountsChanged, this.onSavedAccountsChanged);
    // 路由模式（多账号添加）按返回键取消时复位标志位，避免残留
    if (this.mode === 'router' && PixState.isAddingAccount) {
      PixState.isAddingAccount = false;
    }
  }

  private async refreshSavedAccounts(): Promise<void> {
    try {
      await accountState.loadRemovedIds();
      const registry = await accountState.loadRegistry();
      this.savedAccounts = registry.filter(
        (a: AccountContext) => !!a && !!a.userId && !!a.refreshToken && !accountState.isRemoved(a.userId)
      );
    } catch (_e) {
      this.savedAccounts = [];
    }
  }

  private async quickLogin(account: AccountContext): Promise<void> {
    if (this.quickLoggingUserId !== '') return;
    this.quickLoggingUserId = account.userId;
    try {
      const updated = await pixiv.loginWithRefreshToken(account.refreshToken);
      const visible = this.savedAccounts.map((a: AccountContext) => a.userId === updated.userId ? updated : a);
      pixiv.initAccounts(visible, updated.userId);
      PixState.currentUser = pixiv.getCurrentUser();
      PixState.isLoggedIn = true;
      await accountState.persistLoginState();
      EventHub.sendEvent(EventKey.FetchData);
      toastUtil.showToast({ message: $r('app.string.login_successfully') });
    } catch (e) {
      logger.error(`quickLogin failed for ${account.userId}: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: '快速登录失败，凭证可能已过期' });
    } finally {
      this.quickLoggingUserId = '';
    }
  }

  build() {
    if (this.mode === 'main') {
      Navigation(this.pageStack) {
        this.Content()
      }
      .height('100%')
      .width('100%')
      .hideToolBar(true)
      .hideTitleBar(true)
      .mode(NavigationMode.Stack)
    } else {
      NaviContainer({
        hideTitleBar: !PixState.isAddingAccount,
        content: () => {
          this.Content()
        },
        onReady: (ctx) => {
          if (ctx.pathStack) {
            this.pageStack = ctx.pathStack;
          }
        }
      })
    }
  }

  @Builder
  Content() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Scroll() {
        Column() {
          // 图标（入场动效）
          Image($r('app.media.app_icon_round'))
            .height(100)
            .margin({ bottom: 44 })
            .scale({ x: this.iconEnter ? 1 : 0.6, y: this.iconEnter ? 1 : 0.6 })
            .opacity(this.iconEnter ? 1 : 0)
            .animation({ duration: 500, curve: curves.springMotion(0.42, 0.8) })

          // 登录 (跳转到 Web 登录页) —— 主 CTA
          Button(PixState.isAddingAccount ? $r('app.string.add_an_account') : $r('app.string.login'))
            .width('80%')
            .height(50)
            .fontSize(18)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.brand'))
            .margin({ bottom: 16 })
            .onClick(() => {
              this.pageStack.pushPathByName('web_login', null);
            })

          // 注册账号 —— 次级描边按钮
          if (!PixState.isAddingAccount) {
            Button($r('app.string.register_account'))
              .width('80%')
              .height(50)
              .fontSize(18)
              .fontColor($r('app.color.brand'))
              .backgroundColor(Color.Transparent)
              .border({ width: 1, color: $r('app.color.brand') })
              .margin({ bottom: 16 })
              .onClick(() => {
                this.pageStack.pushPathByName('register', null);
              })
          }

          // Token 登录 —— 文字按钮
          Button($r('app.string.token_login'))
            .width('80%')
            .height(44)
            .fontSize(15)
            .backgroundColor(Color.Transparent)
            .fontColor($r('sys.color.font_secondary'))
            .onClick(() => {
              this.pageStack.pushPathByName('token_login', null);
            })

          // 历史 / 跨设备同步账号一键登录卡片
          if (!PixState.isAddingAccount && this.savedAccounts.length > 0) {
            Column({ space: 8 }) {
              Text($r('app.string.saved_accounts_quick_login'))
                .fontSize(12)
                .fontColor($r('sys.color.font_tertiary'))
                .width('100%')
                .padding({ left: 4 })

              ForEach(this.savedAccounts, (account: AccountContext) => {
                Row({ space: 12 }) {
                  SymbolGlyph($r('sys.symbol.person_crop_circle_fill'))
                    .fontSize(32)
                    .fontColor([PixState.currentThemeColor])
                  Column({ space: 2 }) {
                    Text(account.user?.name || `ID: ${account.userId}`)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('sys.color.font_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(account.user?.mail_address || `UID ${account.userId}`)
                      .fontSize(12)
                      .fontColor($r('sys.color.font_tertiary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  if (this.quickLoggingUserId === account.userId) {
                    LoadingProgress().width(20).height(20).color(PixState.currentThemeColor)
                  } else {
                    Text('一键登录')
                      .fontSize(12)
                      .fontColor(PixState.currentThemeColor)
                      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                      .borderRadius(12)
                      .backgroundColor($r('app.color.brand_weak'))
                  }
                }
                .width('100%')
                .padding(12)
                .borderRadius(14)
                .backgroundColor($r('app.color.card_bg'))
                .onClick(() => {
                  this.quickLogin(account);
                })
              }, (account: AccountContext) => account.userId)
            }
            .width('80%')
            .margin({ top: 24 })
          }

          // 底部版本号
          Text(`v${_PixState.appVersion}`)
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .margin({ top: 32 })
        }
        .width('100%')
        .constraintSize({ minHeight: '100%' })
        .padding({ top: PixState.topRectHeight + 56, bottom: PixState.bottomRectHeight + 24 })
        .justifyContent(FlexAlign.Center)
      }
      .scrollBar(BarState.Off)
      .width('100%')
      .height('100%')
      .linearGradient({
        angle: 180,
        colors: [[$r('app.color.brand_weak'), 0], ['#00000000', 0.45]]
      })

      // 右上角设置入口：登录前即可切换直连/代理设置
      if (!PixState.isAddingAccount) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.gearshape'))
            .fontSize(20)
            .fontColor([$r('sys.color.font_primary')])
          Text($r('app.string.settings'))
            .fontSize(14)
            .fontColor($r('sys.color.font_primary'))
        }
        .padding({ left: 14, right: 14, top: 8, bottom: 8 })
        .borderRadius(20)
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .margin({ top: PixState.topRectHeight + 12, right: 16 })
        .onClick(() => {
          this.pageStack.pushPathByName('user_settings', null);
        })
      }
    }
    .width('100%')
    .layoutWeight(1)
  }
}
