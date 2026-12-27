import { BusinessError } from '@kit.BasicServicesKit';
import { SpotlightArticle } from '../services/PixivTypes';
import { pixiv } from '../services/PixivService';
import { PixState } from '../entryability/AppState';
import { NaviContainer } from '../components/NaviContainer';
import { PixivImageComponent } from '../components/PixivImage';
import { ErrorStateView } from '../components/ErrorStateView';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';

const logger = createLogger('SpotlightListPage');

@Builder
export function SpotlightListPageBuilder() {
  SpotlightListPage()
}

/** Pixivision 特辑列表页（长按首页轮播图或点击更多特辑进入） */
@ComponentV2
struct SpotlightListPage {
  @Local articles: SpotlightArticle[] = [];
  @Local isRefreshing: boolean = false;
  @Local isLoadingMore: boolean = false;
  @Local initialLoaded: boolean = false;
  @Local loadFailed: boolean = false;

  private nextUrl: string = '';

  aboutToAppear(): void {
    this.loadFirstPage();
  }

  private async loadFirstPage(): Promise<void> {
    if (this.isRefreshing) return;
    this.isRefreshing = true;
    this.loadFailed = false;
    try {
      const data = await pixiv.getSpotlight();
      this.articles = data.spotlight_articles || [];
      this.nextUrl = data.next_url || '';
      this.initialLoaded = true;
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`load spotlight list failed: ${err.message}`);
      this.loadFailed = true;
    } finally {
      this.isRefreshing = false;
    }
  }

  private async loadMore(): Promise<void> {
    if (this.isLoadingMore || !this.nextUrl || this.isRefreshing) return;
    this.isLoadingMore = true;
    try {
      const data = await pixiv.getSpotlight('all', this.nextUrl);
      const more = data.spotlight_articles || [];
      const seen = new Set<number>(this.articles.map((a: SpotlightArticle) => a.id));
      const merged = this.articles.slice();
      for (const item of more) {
        if (!seen.has(item.id)) {
          merged.push(item);
          seen.add(item.id);
        }
      }
      this.articles = merged;
      this.nextUrl = data.next_url || '';
    } catch (e) {
      const err = e as BusinessError;
      logger.error(`load more spotlight failed: ${err.message}`);
      toastUtil.showToast({ message: $r('app.string.loading_failed') });
    } finally {
      this.isLoadingMore = false;
    }
  }

  private dateText(article: SpotlightArticle): string {
    const d = article.publish_date || '';
    return d.length >= 10 ? d.substring(0, 10) : d;
  }

  build() {
    NaviContainer({
      title: $r('app.string.spotlight_list_title'),
      content: () => {
        this.Content();
      }
    })
  }

  @Builder
  Content() {
    if (!this.initialLoaded && !this.loadFailed) {
      Column() {
        LoadingProgress()
          .width(38)
          .height(38)
          .color(PixState.currentThemeColor)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.loadFailed && this.articles.length === 0) {
      ErrorStateView({
        message: $r('app.string.loading_failed'),
        onRetry: () => {
          this.loadFirstPage();
        }
      })
    } else {
      Refresh({ refreshing: this.isRefreshing }) {
        List({ space: 12 }) {
          ForEach(this.articles, (article: SpotlightArticle) => {
            ListItem() {
              this.ArticleCard(article);
            }
          }, (article: SpotlightArticle) => article.id.toString())

          ListItem() {
            Row() {
              if (this.isLoadingMore) {
                LoadingProgress()
                  .width(24)
                  .height(24)
                  .color(PixState.currentThemeColor)
              } else if (this.articles.length > 0 && !this.nextUrl) {
                Text($r('app.string.recommend_not_tips'))
                  .fontSize(12)
                  .fontColor($r('sys.color.font_tertiary'))
              }
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding({ top: 10, bottom: 20 })
          }
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .contentEndOffset(PixState.bottomRectHeight)
        .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, top: 6 })
        .onReachEnd(() => {
          this.loadMore();
        })
      }
      .onRefreshing(() => {
        this.loadFirstPage();
      })
    }
  }

  @Builder
  ArticleCard(article: SpotlightArticle) {
    Column({ space: 8 }) {
      PixivImageComponent({
        imageUrl: article.thumbnail,
        imageObjectFit: ImageFit.Cover,
        imageBorder: { radius: 12 }
      })
        .width('100%')
        .aspectRatio(1.75)

      Text(article.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_primary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Row({ space: 8 }) {
        if (article.category) {
          Text(article.category)
            .fontSize(11)
            .fontColor(Color.White)
            .backgroundColor(PixState.currentThemeColor)
            .borderRadius(4)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
        Text(this.dateText(article))
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(16)
    .backgroundColor($r('app.color.card_bg'))
    .onClick(() => {
      PixState.pageStack.pushPathByName('spotlight_detail', article, true);
    })
  }
}
