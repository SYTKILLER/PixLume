import { webview } from '@kit.ArkWeb';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { NaviContainer } from '../components/NaviContainer';
import { PixState } from '../entryability/AppState';
import { DetailPageParams } from '../common/entity/DetailEntity';
import { UserDetailParams } from '../common/entity/UserDetailEntity';
import { JumpUtil } from '../common/utils/JumpUtils';

export class ImageSearchWebParams {
  title: string = '以图搜图';
  url: string = 'https://saucenao.com/';
}

@Builder
export function ImageSearchWebPageBuilder() {
  ImageSearchWebPage()
}

/** 以图搜图可见网页容器（外链来源预览或站点需人工交互时使用） */
@ComponentV2
struct ImageSearchWebPage {
  private webController: webview.WebviewController = new webview.WebviewController();
  @Local pageTitle: string = '以图搜图';
  @Local targetUrl: string = '';
  @Local progress: number = 0;

  private buttons(): NavigationMenuItem[] {
    return [{
      value: '浏览器打开',
      symbolIcon: new SymbolGlyphModifier($r('sys.symbol.share')),
      action: () => {
        if (this.targetUrl) {
          JumpUtil.goToWeb(this.targetUrl);
        }
      }
    }];
  }

  build() {
    NaviContainer({
      title: this.pageTitle,
      buttons: this.buttons(),
      content: () => {
        this.Content();
      },
      onReady: (ctx: NavDestinationContext) => {
        const p = ctx.pathInfo.param as ImageSearchWebParams | null;
        if (p) {
          this.pageTitle = p.title || '以图搜图';
          this.targetUrl = p.url || 'https://saucenao.com/';
        }
      },
      onBackPressed: () => {
        try {
          if (this.webController.accessBackward()) {
            this.webController.backward();
            return true;
          }
        } catch (_e) { /* ignore */ }
        return false;
      }
    })
  }

  @Builder
  Content() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.targetUrl !== '') {
        Web({ src: this.targetUrl, controller: this.webController })
          .domStorageAccess(true)
          .javaScriptAccess(true)
          .mixedMode(MixedMode.All)
          .width('100%')
          .height('100%')
          .onProgressChange((event) => {
            this.progress = event.newProgress;
          })
          .onLoadIntercept((event) => {
            const url = event.data.getRequestUrl();
            const artMatch = url.match(/pixiv\.net\/artworks\/(\d+)/);
            if (artMatch) {
              const params: DetailPageParams = { id: parseInt(artMatch[1], 10) };
              PixState.pageStack.pushPathByName('illust_detail', params, true);
              return true;
            }
            const userMatch = url.match(/pixiv\.net\/users\/(\d+)/);
            if (userMatch) {
              const params: UserDetailParams = { id: parseInt(userMatch[1], 10) };
              PixState.pageStack.pushPathByName('user_detail', params, true);
              return true;
            }
            return false;
          })
      }

      if (this.progress > 0 && this.progress < 100) {
        Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
          .width('100%')
          .color(PixState.currentThemeColor)
          .style({ strokeWidth: 2 })
      }
    }
    .width('100%')
    .height('100%')
  }
}
