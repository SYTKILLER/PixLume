import { SymbolGlyphModifier } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { NaviContainer } from '../components/NaviContainer';
import { PixivImageComponent } from '../components/PixivImage';
import { ErrorStateView } from '../components/ErrorStateView';
import { PixState } from '../entryability/AppState';
import { pixiv } from '../services/PixivService';
import { PixivIllust } from '../services/PixivTypes';
import { DetailPageParams } from '../common/entity/DetailEntity';
import { appSettings } from '../common/entity/SettingsModel';
import { ImageUtils } from '../common/utils/ImageUtils';
import { createLogger } from '../common/utils/Logger';
import {
  ImageSearchMatch,
  ImageSearchSource,
  compressToJpegBuffer,
  pickImageUri,
  searchImageBySource,
  sourceDisplayName,
  sourceHomeUrl
} from '../services/ImageSearchService';
import { ImageSearchWebParams } from './ImageSearchWebPage';

const logger = createLogger('ImageSearchResultPage');

export class ImageSearchResultParams {
  source: ImageSearchSource = 'saucenao';
  pickedUri: string = '';
}

@ObservedV2
class ResolvedMatchCard {
  readonly match: ImageSearchMatch;
  @Trace illust: PixivIllust | null = null;
  @Trace failed: boolean = false;

  constructor(match: ImageSearchMatch) {
    this.match = match;
  }
}

@Builder
export function ImageSearchResultPageBuilder() {
  ImageSearchResultPage()
}

/** 以图搜图结果页：展示 Pixiv 原生卡片与外链来源，支持切换引擎重搜或一键跳转网页版 */
@ComponentV2
struct ImageSearchResultPage {
  /** 0 待开始 / 1 搜索中 / 2 完成 / 3 失败 */
  @Local phase: number = 0;
  @Local cards: ResolvedMatchCard[] = [];
  @Local errorMessage: string = '';
  @Local pickedUri: string = '';
  @Local source: ImageSearchSource = 'saucenao';

  private searching: boolean = false;
  private cachedJpeg: ArrayBuffer | null = null;

  private titleButtons(): NavigationMenuItem[] {
    return [
      {
        value: '重选图片',
        symbolIcon: new SymbolGlyphModifier($r('sys.symbol.picture_fill')),
        action: () => {
          this.repickAndSearch();
        }
      },
      {
        value: '网页打开',
        symbolIcon: new SymbolGlyphModifier($r('sys.symbol.worldclock')),
        action: () => {
          this.openWebFallback();
        }
      }
    ];
  }

  build() {
    NaviContainer({
      title: $r('app.string.image_search_result_title'),
      buttons: this.titleButtons(),
      content: () => {
        this.Content();
      },
      onReady: (ctx: NavDestinationContext) => {
        const p = ctx.pathInfo.param as ImageSearchResultParams | null;
        if (p && p.pickedUri) {
          this.source = p.source;
          this.pickedUri = p.pickedUri;
          this.cachedJpeg = null;
          this.startSearch();
        }
      }
    })
  }

  private async startSearch(): Promise<void> {
    if (this.searching || !this.pickedUri) return;
    this.searching = true;
    this.phase = 1;
    this.cards = [];
    this.errorMessage = '';
    try {
      if (!this.cachedJpeg) {
        this.cachedJpeg = await compressToJpegBuffer(this.pickedUri);
      }
      const matches = await searchImageBySource(this.source, this.cachedJpeg);
      const nextCards = matches.map((m: ImageSearchMatch) => new ResolvedMatchCard(m));
      this.cards = nextCards;
      this.phase = 2;
      this.hydratePixivCards(nextCards);
    } catch (e) {
      const err = e as BusinessError;
      this.errorMessage = err.message || String(e);
      this.phase = 3;
      logger.error(`search (${this.source}) failed: ${this.errorMessage}`);
    } finally {
      this.searching = false;
    }
  }

  /** 逐条补充 Pixiv 作品详情（限前 12 条避免瞬时并发过高） */
  private hydratePixivCards(cards: ResolvedMatchCard[]): void {
    const pixivCards = cards.filter((c: ResolvedMatchCard) => c.match.illustId > 0).slice(0, 12);
    for (const card of pixivCards) {
      pixiv.getIllustDetail(card.match.illustId).then((detail: PixivIllust) => {
        card.illust = detail;
      }).catch(() => {
        card.failed = true;
      });
    }
  }

  private async repickAndSearch(): Promise<void> {
    const uri = await pickImageUri();
    if (!uri) return;
    this.pickedUri = uri;
    this.cachedJpeg = null;
    this.startSearch();
  }

  private switchSource(next: ImageSearchSource): void {
    if (this.source === next && this.phase !== 3) return;
    this.source = next;
    appSettings.image_search_source = next;
    appSettings.save();
    this.startSearch();
  }

  private openWebFallback(url?: string, title?: string): void {
    const params = new ImageSearchWebParams();
    params.url = url || sourceHomeUrl(this.source);
    params.title = title || sourceDisplayName(this.source);
    PixState.pageStack.pushPathByName('image_search_web', params, true);
  }

  @Builder
  Content() {
    Column({ space: 10 }) {
      // 引擎切换栏
      Row({ space: 8 }) {
        this.EngineTab('SauceNAO', 'saucenao')
        this.EngineTab('IQDB', 'iqdb')
        this.EngineTab('ascii2d', 'ascii2d')
      }
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, top: 4 })
      .width('100%')

      if (this.phase === 1) {
        Column({ space: 12 }) {
          LoadingProgress().width(40).height(40).color(PixState.currentThemeColor)
          Text(`正在使用 ${sourceDisplayName(this.source)} 检索...`)
            .fontSize(14)
            .fontColor($r('sys.color.font_secondary'))
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.phase === 3) {
        Column({ space: 12 }) {
          ErrorStateView({
            message: `${sourceDisplayName(this.source)} 检索失败`,
            detail: this.errorMessage,
            onRetry: () => {
              this.startSearch();
            }
          })
            .height(260)
          Button('在网页中继续检索')
            .height(40)
            .fontSize(14)
            .fontColor(Color.White)
            .backgroundColor(PixState.currentThemeColor)
            .borderRadius(20)
            .onClick(() => {
              this.openWebFallback();
            })
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.cards.length === 0) {
        Column({ space: 14 }) {
          Text('未找到匹配结果，可切换其他引擎重试')
            .fontSize(15)
            .fontColor($r('sys.color.font_secondary'))
          Button('打开引擎网页版查看')
            .height(38)
            .fontSize(14)
            .backgroundColor($r('sys.color.ohos_id_color_button_normal'))
            .fontColor($r('sys.color.font_primary'))
            .onClick(() => {
              this.openWebFallback();
            })
        }
        .layoutWeight(1)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          ForEach(this.cards, (card: ResolvedMatchCard) => {
            ListItem() {
              this.ResultCard(card);
            }
          }, (card: ResolvedMatchCard) => card.match.key())
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .contentEndOffset(PixState.bottomRectHeight + 16)
        .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  EngineTab(label: string, target: ImageSearchSource) {
    Text(label)
      .fontSize(13)
      .fontColor(this.source === target ? Color.White : $r('sys.color.font_secondary'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(34)
      .borderRadius(17)
      .backgroundColor(this.source === target ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .onClick(() => {
        this.switchSource(target);
      })
  }

  @Builder
  ResultCard(card: ResolvedMatchCard) {
    Row({ space: 12 }) {
      if (card.match.illustId > 0 && card.illust) {
        PixivImageComponent({
          imageUrl: ImageUtils.getImageUrlByQuality(card.illust.image_urls, appSettings.image_preview_quality),
          imageObjectFit: ImageFit.Cover,
          imageBorder: { radius: 10 }
        })
          .width(88)
          .height(88)
          .borderRadius(10)
          .clip(true)
      } else if (card.match.thumbnailUrl) {
        Image(card.match.thumbnailUrl)
          .width(88)
          .height(88)
          .objectFit(ImageFit.Cover)
          .borderRadius(10)
      } else {
        Column() {
          SymbolGlyph($r('sys.symbol.picture_fill'))
            .fontSize(26)
            .fontColor([$r('sys.color.font_tertiary')])
        }
        .width(88)
        .height(88)
        .borderRadius(10)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('sys.color.comp_background_tertiary'))
      }

      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text(card.match.illustId > 0 ? 'Pixiv' : (card.match.sourceName || '外链来源'))
            .fontSize(11)
            .fontColor(Color.White)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(4)
            .backgroundColor(card.match.illustId > 0 ? PixState.currentThemeColor : '#6E6E73')
          if (card.match.similarity) {
            Text(`相似度 ${card.match.similarity}`)
              .fontSize(11)
              .fontColor(PixState.currentThemeColor)
          }
        }

        Text(card.illust ? card.illust.title : (card.match.title || (card.match.illustId > 0 ? `Pixiv #${card.match.illustId}` : card.match.sourceUrl)))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Text(card.illust?.user?.name || card.match.author || (card.match.illustId > 0 ? `ID: ${card.match.illustId}` : card.match.sourceUrl))
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(10)
    .borderRadius(14)
    .backgroundColor($r('app.color.card_bg'))
    .onClick(() => {
      if (card.match.illustId > 0) {
        const params: DetailPageParams = { id: card.match.illustId, illust: card.illust ?? undefined };
        PixState.pageStack.pushPathByName('illust_detail', params, true);
      } else if (card.match.sourceUrl) {
        this.openWebFallback(card.match.sourceUrl, card.match.sourceName || '来源页面');
      }
    })
  }
}
