import { EventHub, EventKey } from "../../common/utils/EventHub";
import { accountState } from "../../services/AccountState";
import { clipboard } from "../../common/utils/ClipBoardUtil";
import { createLogger } from "../../common/utils/Logger";
import { toastUtil } from "../../common/utils/ToastUtils";
import { NaviContainer } from "../../components/NaviContainer";
import { PixState } from "../../entryability/AppState";
import { pixiv } from "../../services/PixivService";

const logger = createLogger('TokenLogin');

/** 获取 Token 教程中的回调地址（支持一键复制） */
const CALLBACK_URL = 'https://app-api.pixiv.net/web/v1/users/auth/pixiv/callback';

@Builder
export function TokenLoginPage() {
  TokenLoginPageComponent()
}

@ComponentV2
struct TokenLoginPageComponent {
  @Local tokenInput: string = '';
  @Local isLogging: boolean = false;

  private pageStack: NavPathStack = new NavPathStack();

  build() {
    NaviContainer({
      title: $r('app.string.token_login'),
      content: () => {
        this.Content()
      },
      onReady: (ctx) => {
        this.pageStack = ctx.pathStack
      }
    })
  }

  private async doLogin(): Promise<void> {
    const token = this.tokenInput.trim();
    if (!token) {
      toastUtil.showToast({ message: '请输入 Refresh Token' });
      return;
    }
    if (this.isLogging) return;
    this.isLogging = true;
    PixState.isLoading = true;
    try {
      const addingMode = PixState.isAddingAccount;
      await pixiv.loginWithRefreshToken(token);
      PixState.isLoggedIn = true;
      await accountState.persistLoginState();
      EventHub.sendEvent(EventKey.FetchData);
      toastUtil.showToast({
        message: addingMode
          ? $r('app.string.account_added_successfully')
          : $r('app.string.login_successfully')
      });
      if (addingMode) {
        const idx = this.pageStack.popToName('user_accounts', true);
        if (idx < 0) {
          this.pageStack.pop(true);
          this.pageStack.pop(true);
        }
      }
      PixState.isAddingAccount = false;
    } catch (e) {
      logger.error('Login failed: ' + (e instanceof Error ? e.message : String(e)));
      toastUtil.showToast({ message: 'Token 无效或已过期' });
    } finally {
      this.isLogging = false;
      PixState.isLoading = false;
    }
  }

  @Builder
  Content() {
    Scroll() {
      Column({ space: 24 }) {
        // 顶部图标徽标
        Column() {
          SymbolGlyph($r('sys.symbol.lock'))
            .fontSize(44)
            .fontColor([PixState.currentThemeColor])
        }
        .width(84)
        .height(84)
        .justifyContent(FlexAlign.Center)
        .borderRadius(24)
        .backgroundColor($r('sys.color.comp_background_tertiary'))

        // Token 输入框（密码形态 + 可见切换）
        TextInput({ placeholder: $r('app.string.token_input_placeholder') })
          .type(InputType.Password)
          .showPasswordIcon(true)
          .width('100%')
          .height(50)
          .fontSize(16)
          .fontColor($r('sys.color.font_primary'))
          .placeholderColor($r('sys.color.font_tertiary'))
          .backgroundColor($r('sys.color.comp_background_tertiary'))
          .borderRadius(12)
          .padding({ left: 16, right: 16 })
          .onChange((v: string) => {
            this.tokenInput = v;
          })
          .onSubmit(() => {
            this.doLogin();
          })

        // 登录按钮（内嵌加载态 + 防重复提交）
        Button() {
          if (this.isLogging) {
            LoadingProgress()
              .width(24)
              .height(24)
              .color(Color.White)
          } else {
            Text($r('app.string.token_login_button'))
              .fontSize(17)
              .fontColor(Color.White)
          }
        }
        .width('100%')
        .height(50)
        .borderRadius(12)
        .backgroundColor(PixState.currentThemeColor)
        .enabled(!this.isLogging)
        .opacity(this.isLogging ? 0.7 : 1)
        .onClick(() => {
          this.doLogin();
        })

        // 获取 Token 指南卡片
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.lightbulb_fill'))
              .fontSize(18)
              .fontColor([PixState.currentThemeColor])
            Text($r('app.string.token_get_guide'))
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('sys.color.font_primary'))
          }

          this.GuideStep('1', '在浏览器中登录 Pixiv 账号')
          this.GuideStep('2', '打开浏览器开发者工具 (F12) 并切换到 Network 面板')
          this.GuideStep('3', '复制下方回调地址并在浏览器中访问')
          this.GuideStep('4', '在授权响应中找到 refresh_token 并粘贴至上方输入框')

          // 回调地址 + 一键复制
          Row({ space: 10 }) {
            Text(CALLBACK_URL)
              .fontSize(12)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Button($r('app.string.copy'))
              .height(30)
              .fontSize(12)
              .fontColor(PixState.currentThemeColor)
              .backgroundColor($r('app.color.brand_weak'))
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                clipboard.copyData(CALLBACK_URL);
                toastUtil.showToast({ message: $r('app.string.copied_to_clipboard') });
              })
          }
          .width('100%')
          .padding({ left: 12, right: 8, top: 8, bottom: 8 })
          .borderRadius(10)
          .backgroundColor($r('sys.color.comp_background_tertiary'))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))
      }
      .width('100%')
      .constraintSize({ maxWidth: 480 })
      .padding({ left: 20, right: 20, top: 24, bottom: PixState.bottomRectHeight + 24 })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
  }

  @Builder
  GuideStep(step: string, text: string) {
    Row({ space: 8 }) {
      Text(step)
        .fontSize(11)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
        .width(18)
        .height(18)
        .textAlign(TextAlign.Center)
        .borderRadius(9)
        .backgroundColor(PixState.currentThemeColor)
      Text(text)
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }
}
