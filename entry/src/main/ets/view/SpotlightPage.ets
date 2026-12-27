import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { SymbolGlyphModifier } from '@kit.ArkUI';
import { SpotlightArticle } from '../services/PixivTypes';
import { DetailPageParams } from '../common/entity/DetailEntity';
import { UserDetailParams } from '../common/entity/UserDetailEntity';
import { PixState } from '../entryability/AppState';
import { NaviContainer } from '../components/NaviContainer';
import { PixivImageComponent } from '../components/PixivImage';
import { createLogger } from '../common/utils/Logger';
import { installWebSchemeHandler } from '../common/utils/network/WebDirectBridge';
import { toastUtil } from '../common/utils/ToastUtils';

const logger = createLogger('SpotlightPage');

/** 提取轮询上限（约 60s 后放弃解析，转为网页模式） */
const MAX_EXTRACT_ATTEMPTS: number = 20;
const SKELETON_SLOTS: number[] = [0, 1, 2, 3];

class SpotWork {
  illustId: number = 0;
  userId: number = 0;
  title: string = '';
  image: string = '';
  userName: string = '';
  userImage: string = '';
}

interface SoupRawWork {
  illustId?: number;
  userId?: number;
  title?: string;
  image?: string;
  userName?: string;
  userImage?: string;
}

interface SoupRawResult {
  ok?: boolean;
  description?: string;
  works?: SoupRawWork[];
}

/** 注入 Pixivision 专题页的 DOM 作品提取脚本 */
const SOUP_EXTRACT_JS = `(function () {
  try {
    var out = { ok: false, description: '', works: [] };
    var arts = document.getElementsByTagName('article');
    var desc = '';
    var heads = document.getElementsByClassName('amsp__header');
    if (!heads || !heads.length) {
      heads = arts && arts.length ? arts[0].getElementsByTagName('header') : [];
    }
    if (heads && heads.length) {
      var ps = heads[0].getElementsByTagName('p');
      var parts = [];
      for (var i = 0; i < ps.length; i++) {
        var t = (ps[i].textContent || '').replace(/\\s+/g, ' ').trim();
        if (t) parts.push(t);
      }
      desc = parts.join('\\n');
    }

    var works = [];
    var seen = {};
    var links = document.getElementsByTagName('a');
    for (var i2 = 0; i2 < links.length; i2++) {
      var href = links[i2].getAttribute('href') || '';
      var m = href.match(/artworks\\/(\\d+)/);
      if (!m) continue;
      var iid = parseInt(m[1], 10);
      if (!iid || seen[iid]) continue;

      var card = links[i2];
      var userLink = null;
      for (var lv = 0; lv < 8; lv++) {
        if (!card || !card.getElementsByTagName || card === document.body) { card = null; break; }
        var uls = card.getElementsByTagName('a');
        var hasUser = false;
        for (var uj = 0; uj < uls.length; uj++) {
          if (/users\\/(\\d+)/.test(uls[uj].getAttribute('href') || '')) { hasUser = true; userLink = uls[uj]; break; }
        }
        if (hasUser && card.getElementsByTagName('img').length >= 1) break;
        card = card.parentElement;
      }
      if (!card || card === document.body) continue;

      var mu = userLink ? ((userLink.getAttribute('href') || '').match(/users\\/(\\d+)/)) : null;
      if (!mu) continue;
      var work = { illustId: iid, userId: parseInt(mu[1], 10), title: '', image: '', userName: '', userImage: '' };

      var cardImgs = card.getElementsByTagName('img');
      if (userLink) {
        var uImgs = userLink.getElementsByTagName('img');
        if (uImgs && uImgs.length) {
          work.userImage = uImgs[0].getAttribute('src') || uImgs[0].getAttribute('data-src') || '';
        }
      }
      for (var ik = 0; ik < cardImgs.length; ik++) {
        var insideUser = false;
        var pn = cardImgs[ik].parentElement;
        for (var pk = 0; pk < 6 && pn; pk++) {
          if (userLink && pn === userLink) { insideUser = true; break; }
          pn = pn.parentElement;
        }
        if (!insideUser) {
          work.image = cardImgs[ik].getAttribute('src') || cardImgs[ik].getAttribute('data-src') || '';
          break;
        }
      }
      if (!work.image && cardImgs.length) {
        work.image = cardImgs[0].getAttribute('src') || '';
      }

      var h3s = card.getElementsByTagName('h3');
      if (h3s && h3s.length) {
        work.title = (h3s[0].textContent || '').replace(/\\s+/g, ' ').trim();
      }
      if (!work.title) {
        work.title = (links[i2].textContent || '').replace(/\\s+/g, ' ').trim();
      }
      if (userLink) {
        work.userName = (userLink.textContent || '').replace(/\\s+/g, ' ').trim();
      }
      if (!work.userName) {
        var cps = card.getElementsByTagName('p');
        if (cps && cps.length) {
          work.userName = (cps[0].textContent || '').replace(/\\s+/g, ' ').trim();
        }
      }

      seen[iid] = true;
      works.push(work);
    }
    out.ok = true;
    out.description = desc;
    out.works = works;
    return 'SOUPJSON:' + JSON.stringify(out);
  } catch (e) {
    return 'SOUPJSON:' + JSON.stringify({ ok: false, description: '', works: [] });
  }
})()`;

@Builder
export function SpotlightPageBuilder() {
  SpotlightPage()
}

/** Pixivision 亮点/特辑详情页：原生解析作品卡展示，支持一键切换网页模式 */
@ComponentV2
struct SpotlightPage {
  webviewController: webview.WebviewController = new webview.WebviewController();

  @Local article: SpotlightArticle | null = null;
  /** 0 解析中 / 1 原生模式 / 2 网页模式 */
  @Local loadState: number = 0;
  @Local works: SpotWork[] = [];
  @Local description: string = '';

  private urlLoaded: boolean = false;
  private extractAttempts: number = 0;
  private pollTimer: number = -1;

  aboutToDisappear(): void {
    this.stopPolling();
  }

  private topButtons(): NavigationMenuItem[] {
    return [{
      value: this.loadState === 2 ? '原生视图' : '网页视图',
      symbolIcon: new SymbolGlyphModifier(
        this.loadState === 2 ? $r('sys.symbol.list_bullet') : $r('sys.symbol.worldclock')
      ),
      action: () => {
        if (this.loadState === 2) {
          if (this.works.length > 0) {
            this.loadState = 1;
          } else {
            this.loadState = 0;
            this.extractAttempts = 0;
            this.startPolling();
          }
        } else {
          this.stopPolling();
          this.loadState = 2;
        }
      }
    }];
  }

  build() {
    NaviContainer({
      title: this.article ? (this.article.pure_title || this.article.title) : $r('app.string.spotlight'),
      buttons: this.topButtons(),
      content: () => {
        this.Content();
      },
      onReady: (ctx: NavDestinationContext) => {
        const p = ctx.pathInfo.param as SpotlightArticle | null;
        if (p) {
          this.article = p;
          this.tryLoadUrl();
          this.startPolling();
        }
      }
    })
  }

  private tryLoadUrl(): void {
    if (this.urlLoaded || !this.article?.article_url) return;
    try {
      this.webviewController.loadUrl(this.article.article_url);
      this.urlLoaded = true;
    } catch (_e) {
      // 等待 onControllerAttached 补载
    }
  }

  private startPolling(): void {
    if (this.pollTimer >= 0) return;
    this.pollTimer = setInterval(() => {
      this.tryExtract();
    }, 3000);
  }

  private stopPolling(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private tryExtract(): void {
    if (this.loadState !== 0) return;
    if (this.extractAttempts >= MAX_EXTRACT_ATTEMPTS) {
      this.loadState = 2;
      this.stopPolling();
      toastUtil.showToast({ message: $r('app.string.spotlight_web_fallback') });
      return;
    }
    if (!this.urlLoaded) return;
    this.extractAttempts++;
    try {
      this.webviewController.runJavaScript(SOUP_EXTRACT_JS, (err: BusinessError, result: string) => {
        if (err || typeof result !== 'string') return;
        this.handleExtractResult(result);
      });
    } catch (_e) { /* wait next tick */ }
  }

  private handleExtractResult(result: string): void {
    try {
      let json = result;
      if (json.length > 0 && json.charAt(0) === '"') {
        json = JSON.parse(json) as string;
      }
      const marker = 'SOUPJSON:';
      if (!json.startsWith(marker)) return;
      const raw = JSON.parse(json.substring(marker.length)) as SoupRawResult;
      if (raw.ok !== true) return;
      const list: SpotWork[] = [];
      for (const w of (raw.works ?? [])) {
        if (!w || typeof w.illustId !== 'number' || typeof w.userId !== 'number') continue;
        if (w.illustId <= 0 || w.userId <= 0) continue;
        const item = new SpotWork();
        item.illustId = w.illustId;
        item.userId = w.userId;
        item.title = typeof w.title === 'string' ? w.title : '';
        item.image = typeof w.image === 'string' ? w.image : '';
        item.userName = typeof w.userName === 'string' ? w.userName : '';
        item.userImage = typeof w.userImage === 'string' ? w.userImage : '';
        list.push(item);
      }
      const desc = typeof raw.description === 'string' ? raw.description : '';
      if (list.length === 0 && desc.length === 0) return;
      this.works = list;
      this.description = desc;
      this.loadState = 1;
      this.stopPolling();
    } catch (e) {
      logger.warn(`handleExtractResult error: ${JSON.stringify(e)}`);
    }
  }

  private interceptLink(url: string): boolean {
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
  }

  @Builder
  Content() {
    Stack() {
      // ArkWeb 始终保留挂载（原生模式时退至底层 1vp），网页模式撑满可见
      Web({ src: this.article?.article_url || '', controller: this.webviewController })
        .domStorageAccess(true)
        .javaScriptAccess(true)
        .mixedMode(MixedMode.All)
        .width(this.loadState === 2 ? '100%' : 1)
        .height(this.loadState === 2 ? '100%' : 1)
        .opacity(this.loadState === 2 ? 1 : 0.01)
        .onControllerAttached(() => {
          installWebSchemeHandler(this.webviewController);
          this.tryLoadUrl();
        })
        .onPageEnd(() => {
          if (this.loadState === 0) {
            setTimeout(() => this.tryExtract(), 600);
          }
        })
        .onLoadIntercept((event) => {
          return this.interceptLink(event.data.getRequestUrl());
        })

      if (this.loadState !== 2) {
        this.NativeContent();
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  NativeContent() {
    Scroll() {
      Column({ space: 12 }) {
        if (this.article) {
          PixivImageComponent({
            imageUrl: this.article.thumbnail,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 14 }
          })
            .width('100%')
            .aspectRatio(1.75)

          Text(this.article.title)
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('sys.color.font_primary'))
            .width('100%')
        }

        if (this.loadState === 0) {
          this.LoadingSkeleton();
        } else {
          if (this.description.length > 0) {
            Text(this.description)
              .fontSize(14)
              .lineHeight(22)
              .fontColor($r('sys.color.font_secondary'))
              .width('100%')
          }
          ForEach(this.works, (work: SpotWork) => {
            this.WorkCard(work);
          }, (work: SpotWork) => `${work.illustId}`)
        }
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
    .backgroundColor($r('sys.color.background_primary'))
  }

  @Builder
  LoadingSkeleton() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        LoadingProgress().width(18).height(18).color(PixState.currentThemeColor)
        Text('正在解析专题作品...').fontSize(13).fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
      .padding({ top: 4, bottom: 4 })

      ForEach(SKELETON_SLOTS, (slot: number) => {
        Row({ space: 12 }) {
          Row().width(104).aspectRatio(1).borderRadius(12).backgroundColor($r('sys.color.comp_divider'))
          Column({ space: 8 }) {
            Row().height(15).width('88%').borderRadius(6).backgroundColor($r('sys.color.comp_divider'))
            Row().height(15).width('55%').borderRadius(6).backgroundColor($r('sys.color.comp_divider'))
            Row().height(12).width('36%').borderRadius(6).backgroundColor($r('sys.color.comp_divider'))
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding(10)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))
      }, (slot: number) => `${slot}`)
    }
    .width('100%')
  }

  @Builder
  WorkCard(work: SpotWork) {
    Row({ space: 12 }) {
      PixivImageComponent({
        imageUrl: work.image,
        imageObjectFit: ImageFit.Cover,
        imageBorder: { radius: 12 }
      })
        .width(108)
        .aspectRatio(1)
        .borderRadius(12)
        .clip(true)

      Column({ space: 8 }) {
        Text(work.title || `作品 #${work.illustId}`)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Row({ space: 6 }) {
          if (work.userImage) {
            PixivImageComponent({
              imageUrl: work.userImage,
              imageObjectFit: ImageFit.Cover,
              imageBorder: { radius: 10 }
            })
              .width(20)
              .height(20)
              .borderRadius(10)
          }
          Text(work.userName || `画师 #${work.userId}`)
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .onClick(() => {
          const params: UserDetailParams = { id: work.userId };
          PixState.pageStack.pushPathByName('user_detail', params, true);
        })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(10)
    .borderRadius(16)
    .backgroundColor($r('app.color.card_bg'))
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      const params: DetailPageParams = { id: work.illustId };
      PixState.pageStack.pushPathByName('illust_detail', params, true);
    })
  }
}
