import { display, LengthMetrics, SymbolGlyphModifier } from '@kit.ArkUI';
import { hdsEffect } from '@kit.UIDesignKit';
import { SearchingPageParams } from '../viewmodel/SearchViewModel';
import { NovelDetailViewModel } from '../viewmodel/NovelDetailViewModel';
import { PixivImageComponent } from '../components/PixivImage';
import { PixState, _PixState } from '../entryability/AppState';
import { PixivTag } from '../services/PixivTypes';
import { NaviContainer } from '../components/NaviContainer';
import { CommentPanel } from './CommentPanel';
import { ColorUtils } from '../common/utils/ColorUtils';
import { createLogger } from '../common/utils/Logger';
import {
  NovelEmojiSpan,
  NovelParagraph,
  ReadingFlipMode,
  ReadingTheme,
  decodeDomPos,
  encodeDomPos,
  getThemeConfig,
  hasNovelEmojiPlaceholder
} from '../common/entity/NovelModel';
import { EmojiBitmapStore, NovelEmojiText } from '../reader/NovelEmojiText';
import { pixivEmojiUrl } from '../common/utils/PixivEmoji';
import { directDownloader } from '../common/utils/network/DirectDownloader';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { NovelSeriesParams } from './NovelSeriesPage';
import { NovelDetailParams } from '../common/entity/DetailEntity';
import { UserDetailParams } from '../common/entity/UserDetailEntity';
import { toastUtil } from '../common/utils/ToastUtils';
import { UISettings, appSettings } from '../common/entity/SettingsModel';
import { tagCollectionVM } from '../viewmodel/TagCollectionVM';
import { EmptyStateView } from '../components/CommonWidgets';
import { BookmarkSheet, BookmarkResult } from '../components/BookmarkSheet';
import { ErrorStateView } from '../components/ErrorStateView';
import { ContinuationUtil } from '../common/utils/ContinuationUtil';
import { NovelExportFormat } from '../services/NovelExportService';
import { FqPaginationEngine, fqPageIndexForPosition } from '../reader/FqPagination';
import { FqChapterLayout, FqReaderLayoutMetrics, FqReaderPageData } from '../reader/ReaderTypes';
import { FqPageCanvas } from '../reader/FqPageCanvas';
import { FqReaderFlip } from '../reader/FqReaderFlip';
import { FqFlipTurnController } from '../reader/FqFlipTurn';
import { ReadingFooter } from '../reader/ReadingFooter';
import { FqVolumeKeyPaging } from '../reader/utils/FqVolumeKeyPaging';

const logger = createLogger('NovelDetailPage');

@Builder
export function NovelDetailBuilder() {
  NovelDetail()
}

@ComponentV2
struct NovelDetail {
  @Local vm: NovelDetailViewModel | null = null;
  @Local isReadingMode: boolean = false;
  @Local showReadingSettings: boolean = false;
  @Local showCommentPanel: boolean = false;
  @Local showBookmarkSheet: boolean = false;
  @Local showExportSheet: boolean = false;
  @Local showCoverViewer: boolean = false;
  @Local showReadingBars: boolean = true;
  @Local showTagMenu: boolean = false;
  @Local menuTagName: string = '';

  // 原生分页引擎状态
  @Local chapterLayout: FqChapterLayout | null = null;
  @Local pageMetrics: FqReaderLayoutMetrics = new FqReaderLayoutMetrics();
  @Local currentPageIndex: number = 0;
  @Local emojiStore: EmojiBitmapStore = new EmojiBitmapStore();

  private pageStack: NavPathStack = new NavPathStack();
  private novelId: number = 0;
  private scrollListScroller: Scroller = new Scroller();
  private turnController: FqFlipTurnController = new FqFlipTurnController();
  private paginationEngine: FqPaginationEngine | null = null;
  private readerWidthVp: number = 0;
  private readerHeightVp: number = 0;
  private pageVisible: boolean = true;
  private isDisposed: boolean = false;
  private loadingEmojis: Set<string> = new Set();
  private scrollSaveTimer: number = -1;
  private relayoutDebounceTimer: number = -1;

  aboutToDisappear(): void {
    this.isDisposed = true;
    FqVolumeKeyPaging.disable();
    if (this.scrollSaveTimer !== -1) {
      clearTimeout(this.scrollSaveTimer);
      this.scrollSaveTimer = -1;
    }
    if (this.relayoutDebounceTimer !== -1) {
      clearTimeout(this.relayoutDebounceTimer);
      this.relayoutDebounceTimer = -1;
    }
    this.emojiStore.bitmaps.forEach((pm: image.PixelMap) => {
      pm.release().catch(() => { /* ignore */ });
    });
    this.emojiStore.bitmaps.clear();
  }

  private resolveParagraphEmojiNames(paraIndex: number): string[] {
    const para = this.vm?.paragraphs[paraIndex];
    if (!para || !para.emojiSpans || para.emojiSpans.length === 0) return [];
    const names: string[] = para.emojiSpans.map((e: NovelEmojiSpan): string => e.name);
    this.prefetchEmojis(names);
    return names;
  }

  /** 按需异步下载并解码 [pixivemoji:name] 表情位图写入 EmojiBitmapStore */
  private prefetchEmojis(names: string[]): void {
    const ctx = _PixState.Context;
    if (!ctx) return;
    const dir = `${ctx.cacheDir}/pixiv_emoji`;
    try {
      if (!fs.accessSync(dir)) fs.mkdirSync(dir, true);
    } catch (_e) { /* ignore */ }

    for (const name of names) {
      if (!name || this.emojiStore.has(name) || this.loadingEmojis.has(name)) continue;
      const url = pixivEmojiUrl(name);
      if (!url) continue;
      this.loadingEmojis.add(name);
      const safeName = name.replace(/[^a-zA-Z0-9_-]/g, '_');
      const localPath = `${dir}/${safeName}.png`;
      (async () => {
        try {
          let exists = false;
          try { exists = fs.accessSync(localPath); } catch (_e) { exists = false; }
          if (!exists) {
            const ok = await directDownloader.download(url, localPath);
            if (!ok) return;
          }
          if (this.isDisposed) return;
          const imgSource = image.createImageSource(localPath);
          try {
            const pm = await imgSource.createPixelMap();
            if (this.isDisposed) {
              await pm.release();
              return;
            }
            this.emojiStore.put(name, pm);
          } finally {
            await imgSource.release();
          }
        } catch (_e) {
          // 单个表情拉取失败静默降级
        } finally {
          this.loadingEmojis.delete(name);
        }
      })();
    }
  }

  private scheduleRelayout(): void {
    if (this.relayoutDebounceTimer !== -1) {
      clearTimeout(this.relayoutDebounceTimer);
    }
    this.relayoutDebounceTimer = setTimeout(() => {
      this.relayoutDebounceTimer = -1;
      if (!this.isDisposed && this.vm && this.vm.flipMode !== 'scroll') {
        this.relayoutPages(true);
      }
    }, 150);
  }

  private syncVolumeKey(): void {
    const want = this.pageVisible &&
      this.isReadingMode &&
      (this.vm?.volumePaging ?? false) &&
      this.vm?.flipMode !== 'scroll' &&
      !this.showReadingSettings &&
      !this.showReadingBars;
    FqVolumeKeyPaging.sync(
      want,
      () => { if (this.turnController.turn) this.turnController.turn(false); },
      () => { if (this.turnController.turn) this.turnController.turn(true); }
    );
  }

  private getFlipModeCode(): number {
    const mode = this.vm?.flipMode || 'simulation';
    if (mode === 'slide') return 1;
    if (mode === 'cover') return 2;
    return 0; // simulation
  }

  private buildMetrics(widthVp: number, heightVp: number): FqReaderLayoutMetrics {
    const m = new FqReaderLayoutMetrics();
    let density = 3;
    let scaledDensity = 3;
    try {
      const d = display.getDefaultDisplaySync();
      if (d.densityPixels > 0) density = d.densityPixels;
      if (d.scaledDensity > 0) scaledDensity = d.scaledDensity;
    } catch (_e) { /* fallback */ }

    const fontFp = this.vm?.fontSize || 18;
    const lhRatio = this.vm?.lineHeight || 1.8;
    const sidePadVp = 20;
    const headerVp = PixState.topRectHeight + 24;
    const footerVp = Math.max(PixState.bottomRectHeight, 16) + 22;
    const contentTopVp = 8;
    const contentBottomVp = 8;

    m.density = density;
    m.textDensity = scaledDensity;
    m.pageWidthPx = Math.max(100, Math.floor(widthVp * density));
    m.pageHeightPx = Math.max(100, Math.floor(heightVp * density));
    m.sidePaddingVp = sidePadVp;
    m.headerZoneVp = headerVp;
    m.footerZoneVp = footerVp;
    m.contentTopVp = contentTopVp;
    m.contentBottomVp = contentBottomVp;
    m.contentWidthPx = Math.max(80, Math.floor((widthVp - sidePadVp * 2) * density));
    m.contentHeightPx = Math.max(120, Math.floor((heightVp - headerVp - footerVp - contentTopVp - contentBottomVp) * density));
    m.fontSizeFp = fontFp;
    m.lineHeightFp = Math.round(fontFp * lhRatio * 10) / 10;
    m.fontSizePx = fontFp * scaledDensity;
    m.lineHeightPx = m.lineHeightFp * scaledDensity;
    m.paraGapVp = Math.round(fontFp * 0.55);
    m.paraGapPx = m.paraGapVp * density;
    m.titleFontFp = fontFp + 4;
    m.titleLineFp = Math.round((fontFp + 4) * 1.4);
    m.titleLinePx = m.titleLineFp * scaledDensity;
    m.titleTopVp = 12;
    m.titleTopPx = m.titleTopVp * density;
    m.titleBottomVp = 12;
    m.titleBottomPx = m.titleBottomVp * density;
    m.columns = widthVp >= 720 ? 2 : 1;
    m.columnGapPx = m.columns > 1 ? Math.floor(28 * density) : 0;
    m.columnWidthPx = m.columns > 1 ? Math.floor((m.contentWidthPx - m.columnGapPx) / 2) : m.contentWidthPx;
    return m;
  }

  private ensurePaginationEngine(): FqPaginationEngine {
    if (!this.paginationEngine) {
      this.paginationEngine = new FqPaginationEngine((text: string, fontSizeFp: number, fontWeight: string): number => {
        try {
          return _PixState.UIContext.getMeasureUtils().measureText({
            textContent: text,
            fontSize: `${fontSizeFp}fp`,
            fontWeight: fontWeight === 'bold' ? FontWeight.Bold : FontWeight.Normal
          });
        } catch (_e) {
          return text.length * fontSizeFp * this.pageMetrics.textDensity;
        }
      });
    }
    return this.paginationEngine;
  }

  /** 对当前小说执行原生分页排版，并恢复阅读位置 */
  private relayoutPages(preserveCurrentPos: boolean = false): void {
    if (!this.vm || this.vm.paragraphs.length === 0) return;
    if (this.readerWidthVp <= 0 || this.readerHeightVp <= 0) return;

    let anchorPara = 0;
    let anchorChar = 0;
    if (preserveCurrentPos && this.chapterLayout && this.chapterLayout.pages[this.currentPageIndex]) {
      anchorPara = Math.max(0, this.chapterLayout.pages[this.currentPageIndex].startPara);
      anchorChar = Math.max(0, this.chapterLayout.pages[this.currentPageIndex].startChar);
    } else if (this.vm.savedPos) {
      const dom = decodeDomPos(this.vm.savedPos);
      if (dom) {
        anchorPara = dom.para;
        anchorChar = dom.char;
      }
    }

    const metrics = this.buildMetrics(this.readerWidthVp, this.readerHeightVp);
    this.pageMetrics = metrics;

    const title = this.vm.novelInfo?.title || '';
    const texts: string[] = [title];
    const commentCounts: number[] = [0];
    const pageBreaks: boolean[] = [false];
    const titleFlags: boolean[] = [true];
    const imageRatios: number[] = [0];

    for (const p of this.vm.paragraphs) {
      texts.push(p.isTitle || p.kind !== 'text' ? p.text : `\u3000\u3000${p.text}`);
      commentCounts.push(0);
      pageBreaks.push(p.pageBreakBefore);
      titleFlags.push(p.isTitle);
      imageRatios.push(p.kind === 'image' && p.imageUrl ? (p.imageRatio > 0 ? p.imageRatio : 1.33) : 0);
    }

    const engine = this.ensurePaginationEngine();
    const layout = engine.layout(0, texts, metrics, commentCounts, pageBreaks, titleFlags, imageRatios);
    this.chapterLayout = layout;

    if (layout.pages.length === 0) {
      this.currentPageIndex = 0;
      return;
    }
    if (anchorPara > 0 || anchorChar > 0) {
      this.currentPageIndex = Math.max(0, Math.min(layout.pages.length - 1,
        fqPageIndexForPosition(layout.pages, anchorPara, anchorChar)));
    } else if (!preserveCurrentPos && this.vm.savedProgress > 0) {
      this.currentPageIndex = Math.min(layout.pages.length - 1,
        Math.floor((this.vm.savedProgress / 100) * layout.pages.length));
    } else {
      this.currentPageIndex = 0;
    }
  }

  private persistCurrentPageProgress(): void {
    if (!this.vm || !this.chapterLayout || this.chapterLayout.pages.length === 0) return;
    const total = this.chapterLayout.pages.length;
    const page = this.chapterLayout.pages[this.currentPageIndex];
    const pct = total <= 1 ? 100 : Math.round(((this.currentPageIndex + 1) / total) * 100);
    const pos = page && page.startPara >= 0 ? encodeDomPos(page.startPara, page.startChar) : '';
    this.vm.saveReadingProgress(pct, pos);
  }

  private enterReadingMode(): void {
    this.isReadingMode = true;
    this.showReadingBars = false;
    ContinuationUtil.updateNovelReading(this.novelId, true);
    if (this.vm && !this.vm.hasTextLoaded) {
      this.vm.fetchNovelContent().then(() => {
        if (this.vm && this.vm.flipMode !== 'scroll') {
          this.relayoutPages(false);
        }
        this.syncVolumeKey();
      });
    } else {
      if (this.vm && this.vm.flipMode !== 'scroll') {
        this.relayoutPages(false);
      }
      this.syncVolumeKey();
    }
  }

  private exitReadingMode(): void {
    this.persistCurrentPageProgress();
    this.isReadingMode = false;
    this.showReadingSettings = false;
    ContinuationUtil.updateNovelReading(this.novelId, false);
    FqVolumeKeyPaging.disable();
  }

  private switchToNovel(targetId: number): void {
    this.persistCurrentPageProgress();
    this.novelId = targetId;
    this.chapterLayout = null;
    this.currentPageIndex = 0;
    this.vm = new NovelDetailViewModel(targetId);
    ContinuationUtil.updateCurrent(ContinuationUtil.buildNovelPayload(targetId, this.isReadingMode));
    this.vm.fetchDetail();
    this.vm.fetchNovelContent().then(() => {
      if (this.isReadingMode && this.vm && this.vm.flipMode !== 'scroll') {
        this.relayoutPages(false);
      }
    });
  }

  build() {
    Stack() {
      NaviContainer({
        title: this.isReadingMode ? undefined : $r('app.string.novel_detail'),
        onReady: (ctx: NavDestinationContext) => {
          this.pageStack = ctx.pathStack;
          const params = ctx?.pathInfo?.param as NovelDetailParams | null;
          if (params && params.id) {
            this.novelId = params.id;
            const autoReading = params.autoEnterReading === true;
            this.vm = new NovelDetailViewModel(this.novelId, params.contProgress, params.contPos);
            this.vm.fetchDetail();
            this.vm.fetchNovelContent().then(() => {
              if (autoReading && !this.isReadingMode) {
                this.enterReadingMode();
              }
            });
          }
        },
        onNaviShown: () => {
          this.pageVisible = true;
          if (this.novelId > 0) {
            ContinuationUtil.enterContinuable(ContinuationUtil.buildNovelPayload(this.novelId, this.isReadingMode));
          }
          this.syncVolumeKey();
        },
        onNaviHidden: () => {
          this.pageVisible = false;
          FqVolumeKeyPaging.disable();
          ContinuationUtil.leaveContinuable();
        },
        onBackPressed: () => {
          if (this.showCoverViewer) {
            this.showCoverViewer = false;
            return true;
          }
          if (this.isReadingMode) {
            this.exitReadingMode();
            return true;
          }
          return false;
        },
        content: () => {
          this.Content();
        }
      })
        .bindSheet(this.showReadingSettings!!, this.ReadingSettingsPanel(), {
          height: SheetSize.FIT_CONTENT,
          dragBar: true,
          onDisappear: () => {
            this.syncVolumeKey();
          }
        })

      // 封面大图查看器
      if (this.showCoverViewer && this.vm && this.vm.coverImageUrl) {
        this.CoverViewerOverlay();
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet(this.showCommentPanel!!, this.CommentPanelBuilder(), {
      height: '70%',
      dragBar: true
    })
    .bindSheet(this.showBookmarkSheet!!, this.BookmarkSheetBuilder(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true
    })
    .bindSheet(this.showExportSheet!!, this.ExportSheetBuilder(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true
    })
  }

  @Builder
  Content() {
    if (!this.vm || this.vm.isLoading) {
      Column({ space: 12 }) {
        LoadingProgress().width(42).height(42).color(PixState.currentThemeColor)
        Text($r('app.string.loading_info')).fontSize(14).fontColor($r('sys.color.font_tertiary'))
      }
      .width('100%').height('100%').justifyContent(FlexAlign.Center)
    } else if (this.isReadingMode) {
      this.ReadingMode();
    } else if (this.vm.novelInfo && tagCollectionVM.hasBlockedTags(this.vm.novelInfo.tags)) {
      Column() {
        EmptyStateView({
          icon: $r('sys.symbol.exclamationmark_shield_fill'),
          message: `该作品包含已屏蔽的关键词：${this.blockedTagNames().join('、')}`,
          actionText: '取消屏蔽',
          onAction: () => {
            tagCollectionVM.removeBlockedNames(this.blockedTagNames());
          }
        })
      }
      .width('100%').height('100%').justifyContent(FlexAlign.Center)
    } else if (!this.vm.novelInfo) {
      ErrorStateView({
        message: $r('app.string.loading_failed'),
        onRetry: () => {
          this.vm?.fetchDetail();
        }
      })
    } else {
      this.DetailMode();
    }
  }

  private blockedTagNames(): string[] {
    return tagCollectionVM.blockedNamesIn(this.vm?.novelInfo?.tags);
  }

  // ==================== 详情视图 ====================

  @Builder
  DetailMode() {
    Stack({ alignContent: 8 - PixState.buttonPosition }) {
      Scroll() {
        Column({ space: 16 }) {
          this.HeroHeader();
          this.StatsRow();
          this.TagsSection();
          if (this.vm!.novelInfo?.caption) {
            this.CaptionSection();
          }
          if (this.vm!.isInSeries) {
            this.SeriesCard();
          }
          this.CommentEntry();
          this.TextPreviewSection();
        }
        .width('100%')
        .padding({
          left: PixState.PageMarginValue,
          right: PixState.PageMarginValue,
          top: 8,
          bottom: PixState.bottomRectHeight + 90
        })
      }
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .height('100%')

      this.BottomActionBar();
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  HeroHeader() {
    Row({ space: 16 }) {
      PixivImageComponent({
        imageUrl: this.vm!.coverImageUrl,
        imageWidth: 108,
        imageHeight: 148,
        imageBorder: { radius: 12 },
        imageObjectFit: ImageFit.Cover
      })
        .onClick(() => {
          if (this.vm!.coverImageUrl) {
            this.showCoverViewer = true;
          }
        })

      Column({ space: 8 }) {
        Text(this.vm!.novelInfo?.title || '')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row({ space: 8 }) {
          PixivImageComponent({
            imageUrl: this.vm!.novelInfo?.user?.profile_image_urls?.medium || '',
            imageWidth: 24,
            imageHeight: 24,
            imageBorder: { radius: 12 }
          })
          Text(this.vm!.novelInfo?.user?.name || '')
            .fontSize(13)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .onClick(() => {
          if (this.vm!.novelInfo?.user) {
            const p: UserDetailParams = { id: this.vm!.novelInfo.user.id, user: this.vm!.novelInfo.user };
            this.pageStack.pushPathByName('user_detail', p, true);
          }
        })

        Text(`${this.vm!.formatDate(this.vm!.novelInfo?.create_date)} · ${this.vm!.estimatedReadTime}`)
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  StatsRow() {
    Row() {
      this.StatCell('字数', this.vm!.formatWordCount(this.vm!.novelInfo?.text_length || 0))
      this.StatCell('浏览', `${this.vm!.novelInfo?.total_view || 0}`)
      this.StatCell('收藏', `${this.vm!.novelInfo?.total_bookmarks || 0}`)
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
  }

  @Builder
  StatCell(label: string, val: string) {
    Column({ space: 2 }) {
      Text(val).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('sys.color.font_primary'))
      Text(label).fontSize(11).fontColor($r('sys.color.font_tertiary'))
    }
    .layoutWeight(1)
  }

  @Builder
  TagsSection() {
    if (this.vm!.novelInfo?.tags && this.vm!.novelInfo.tags.length > 0) {
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(this.vm!.novelInfo.tags, (tag: PixivTag) => {
          Text(tag.translated_name ? `#${tag.name} (${tag.translated_name})` : `#${tag.name}`)
            .fontSize(12)
            .fontColor(tagCollectionVM.isFavorite(tag.name) ? Color.White : PixState.currentThemeColor)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(12)
            .backgroundColor(tagCollectionVM.isFavorite(tag.name) ? PixState.currentThemeColor : $r('app.color.brand_weak'))
            .onClick(() => {
              const p: SearchingPageParams = { keyword: tag.name, searchType: 'novel' };
              this.pageStack.pushPathByName('searching_page', p, true);
            })
            .gesture(
              LongPressGesture({ repeat: false, duration: 400 })
                .onAction(() => {
                  this.menuTagName = tag.name;
                  this.showTagMenu = true;
                })
            )
            .bindMenu(this.showTagMenu && this.menuTagName === tag.name, this.TagMenu(tag), {
              onDisappear: () => {
                if (this.menuTagName === tag.name) {
                  this.showTagMenu = false;
                }
              }
            })
        }, (tag: PixivTag, idx: number) => `${tag.name}_${idx}`)
      }
      .width('100%')
    }
  }

  @Builder
  TagMenu(tag: PixivTag) {
    Menu() {
      MenuItem({
        content: tagCollectionVM.isFavorite(tag.name) ? '取消收藏关键词' : '收藏关键词',
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.star_circle')).fontColor(['#FF9500'])
      })
        .onClick(() => {
          this.showTagMenu = false;
          if (tagCollectionVM.isFavorite(tag.name)) tagCollectionVM.removeFavorite(tag.name);
          else tagCollectionVM.addFavorite(tag.name, tag.translated_name || '');
        })
      MenuItem({
        content: tagCollectionVM.isBlocked(tag.name) ? '取消屏蔽关键词' : '屏蔽关键词',
        symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.exclamationmark_shield_fill'))
      })
        .onClick(() => {
          this.showTagMenu = false;
          if (tagCollectionVM.isBlocked(tag.name)) tagCollectionVM.removeBlocked(tag.name);
          else tagCollectionVM.addBlocked(tag.name, tag.translated_name || '');
        })
    }
  }

  @Builder
  CaptionSection() {
    Column({ space: 6 }) {
      Text('简介')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_secondary'))
      Text((this.vm!.novelInfo?.caption || '').replace(/<br\s*\/?>/gi, '\n').replace(/<[^>]+>/g, ''))
        .fontSize(14)
        .lineHeight(22)
        .fontColor($r('sys.color.font_primary'))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
  }

  @Builder
  SeriesCard() {
    Row() {
      Column({ space: 4 }) {
        Text($r('app.string.series_works'))
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
        Text(this.vm!.novelInfo?.series?.title || '')
          .fontSize(15)
          .fontColor($r('sys.color.font_primary'))
          .fontWeight(FontWeight.Medium)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(18).fontColor([$r('sys.color.font_tertiary')])
    }
    .padding(14)
    .width('100%')
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
    .onClick(() => {
      const series = this.vm!.novelInfo?.series;
      if (!series) return;
      const params: NovelSeriesParams = { seriesId: series.id, seriesTitle: series.title };
      this.pageStack.pushPathByName('novel_series', params, true);
    })
  }

  @Builder
  CommentEntry() {
    Row() {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.ellipsis_message_1'))
          .fontColor([$r('sys.color.font_primary')])
          .fontSize(19)
        Text($r('app.string.check_out_comments')).fontSize(16)
      }
      Blank()
      if ((this.vm!.novelInfo?.total_comments ?? 0) > 0) {
        Text(`${this.vm!.novelInfo?.total_comments}`)
          .fontSize(13)
          .fontColor($r('sys.color.font_tertiary'))
          .margin({ right: 4 })
      }
      SymbolGlyph($r('sys.symbol.chevron_right')).fontColor([$r('sys.color.font_tertiary')]).fontSize(19)
    }
    .width('100%')
    .padding(14)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
    .onClick(() => {
      this.showCommentPanel = true;
    })
  }

  @Builder
  TextPreviewSection() {
    Column({ space: 12 }) {
      Text(this.vm!.novelText ? `${this.vm!.novelText.substring(0, 200)}...` : '正文加载中...')
        .fontSize(15)
        .lineHeight(26)
        .fontColor($r('sys.color.font_secondary'))
        .maxLines(6)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Button(this.vm!.savedProgress > 0 && this.vm!.savedProgress < 100
        ? `继续阅读（已读 ${this.vm!.savedProgress}%）`
        : $r('app.string.start_reading'))
        .width('100%')
        .height(48)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(PixState.currentThemeColor)
        .borderRadius(24)
        .onClick(() => {
          this.enterReadingMode();
        })
    }
    .width('100%')
    .padding({ top: 4 })
  }

  @Builder
  BottomActionBar() {
    Column({ space: 4 }) {
      // 导出按钮（短按默认格式导出，长按选择 EPUB/TXT/MD 或整系列合并导出）
      Row() {
        if (this.vm!.isDownloading) {
          LoadingProgress().width(24).height(24).color(Color.White)
        } else {
          SymbolGlyph($r('sys.symbol.circle_and_arrow_down')).fontSize(24).fontColor([Color.White])
        }
      }
      .width(56)
      .height(52)
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.vm!.downloadNovel();
        if (appSettings.collecting_when_download) {
          this.vm!.toggleBookmark(true);
        }
      })
      .gesture(
        LongPressGesture({ repeat: false, duration: 400 })
          .onAction(() => {
            this.showExportSheet = true;
          })
      )

      Divider().strokeWidth(0.5).width(28).color('#33FFFFFF')

      // 收藏按钮（短按一键收藏，长按弹出高级收藏弹层）
      Row() {
        SymbolGlyph(this.vm!.isBookmarked ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
          .fontSize(27)
          .fontColor([this.vm!.isBookmarked ? PixState.currentThemeColor : Color.White])
      }
      .width(56)
      .height(52)
      .justifyContent(FlexAlign.Center)
      .borderRadius(26)
      .backgroundColor(this.vm!.isBookmarked
        ? ColorUtils.getColorWithAlphaString(PixState.currentThemeColor, 30) : Color.Transparent)
      .onClick(() => {
        this.vm!.toggleBookmark();
      })
      .gesture(
        LongPressGesture({ repeat: false, duration: 400 })
          .onAction(() => {
            this.showBookmarkSheet = true;
          })
      )
    }
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 4, bottom: 4 })
    .width(60)
    .borderRadius(30)
    .backgroundColor($r('sys.color.ohos_id_color_bottom_tab_icon_auxcolor_off02'))
    .offset({
      x: PixState.buttonPosition === 0 ? -PixState.PageMarginValue : PixState.PageMarginValue,
      y: -PixState.windowHeight * 0.3
    })
    .visualEffect(new hdsEffect.HdsEffectBuilder()
      .pointLight({
        sourceType: hdsEffect.PointLightSourceType.BRIGHT,
        illuminatedType: hdsEffect.PointLightIlluminatedType.DEFAULT_FEATHERING_BORDER
      })
      .buildEffect())
  }

  // ==================== 原生阅读器 ====================

  @Builder
  ReadingMode() {
    Stack() {
      if (this.vm!.isTextLoading) {
        Column({ space: 12 }) {
          LoadingProgress().width(40).height(40).color(PixState.currentThemeColor)
          Text($r('app.string.content_loading')).fontSize(14).fontColor(getThemeConfig(UISettings.reading_color_mode).subtext)
        }
        .width('100%').height('100%').justifyContent(FlexAlign.Center)
      } else if (this.vm!.paragraphs.length === 0) {
        ErrorStateView({
          message: $r('app.string.content_loading_failed'),
          onRetry: () => {
            if (this.vm) {
              this.vm.hasTextLoaded = false;
              this.vm.fetchNovelContent().then(() => {
                if (this.vm && this.vm.flipMode !== 'scroll') {
                  this.relayoutPages(false);
                }
              });
            }
          }
        })
      } else if (this.vm!.flipMode === 'scroll') {
        this.ScrollReader();
      } else {
        this.PagedReader();
      }

      if (this.showReadingBars) {
        this.ReadingTopBar();
        this.ReadingBottomBar();
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(getThemeConfig(UISettings.reading_color_mode).bg)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const w = Number(newVal.width);
      const h = Number(newVal.height);
      if (w > 0 && h > 0 && (Math.abs(w - this.readerWidthVp) > 1 || Math.abs(h - this.readerHeightVp) > 1)) {
        this.readerWidthVp = w;
        this.readerHeightVp = h;
        if (this.vm && this.vm.flipMode !== 'scroll' && this.vm.paragraphs.length > 0) {
          this.relayoutPages(this.chapterLayout !== null);
        }
      }
    })
  }

  private pageForSlot(slot: number): FqReaderPageData | null {
    if (!this.chapterLayout) return null;
    const idx = this.currentPageIndex + slot;
    if (idx < 0 || idx >= this.chapterLayout.pages.length) return null;
    return this.chapterLayout.pages[idx];
  }

  private footerTextForSlot(slot: number): string {
    if (!this.chapterLayout || this.chapterLayout.pages.length === 0) return '';
    const idx = this.currentPageIndex + slot;
    const total = this.chapterLayout.pages.length;
    if (idx < 0 || idx >= total) return '';
    const pct = Math.round(((idx + 1) / total) * 100);
    return `${idx + 1}/${total} · ${pct}%`;
  }

  private resolveParagraphImage(paraIndex: number): string {
    if (!this.vm || paraIndex <= 0) return '';
    const p = this.vm.paragraphs[paraIndex - 1];
    return p && p.kind === 'image' ? p.imageUrl : '';
  }

  private resolveParagraphJump(paraIndex: number): number {
    if (!this.vm || paraIndex <= 0) return -1;
    const p = this.vm.paragraphs[paraIndex - 1];
    return p && p.kind === 'jump' && p.jumpTargetPara >= 0 ? p.jumpTargetPara + 1 : -1;
  }

  /** 分页模式：仿真折角 / 平移 / 覆盖（FqReaderFlip + FqPageCanvas） */
  @Builder
  PagedReader() {
    FqReaderFlip({
      flipMode: this.getFlipModeCode(),
      snapshotPrefix: `pixlume_novel_${this.novelId}`,
      hasPrev: this.currentPageIndex > 0,
      hasNext: this.chapterLayout !== null && this.currentPageIndex + 1 < this.chapterLayout.pages.length,
      headerZoneVp: this.pageMetrics.headerZoneVp,
      footerZoneVp: this.pageMetrics.footerZoneVp,
      pageBgColor: getThemeConfig(UISettings.reading_color_mode).bg,
      tapBlocked: this.showReadingBars,
      turnController: this.turnController,
      headerRenderer: (slot: number) => {
        this.ReaderHeaderSlot(slot);
      },
      pageRenderer: (slot: number) => {
        this.ReaderPageSlot(slot);
      },
      footerRenderer: (slot: number) => {
        this.ReaderFooterSlot(slot);
      },
      ribbonRenderer: (slot: number) => {
        this.ReaderRibbonSlot(slot);
      },
      onTurn: (isNext: boolean) => {
        if (!this.chapterLayout) return;
        const nextIdx = this.currentPageIndex + (isNext ? 1 : -1);
        if (nextIdx >= 0 && nextIdx < this.chapterLayout.pages.length) {
          this.currentPageIndex = nextIdx;
          this.persistCurrentPageProgress();
        }
      },
      onMenuTap: () => {
        this.showReadingBars = !this.showReadingBars;
        this.syncVolumeKey();
      }
    })
  }

  @Builder
  ReaderHeaderSlot(_slot: number) {
    Row() {
      Text(this.vm?.novelInfo?.title || '')
        .fontSize(11)
        .fontColor(getThemeConfig(UISettings.reading_color_mode).subtext)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: PixState.topRectHeight })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  ReaderPageSlot(slot: number) {
    FqPageCanvas({
      page: this.pageForSlot(slot),
      metrics: this.pageMetrics,
      fontColor: getThemeConfig(UISettings.reading_color_mode).text,
      pageBgColor: getThemeConfig(UISettings.reading_color_mode).bg,
      imageResolver: (paraIndex: number) => this.resolveParagraphImage(paraIndex),
      emojiStore: this.emojiStore,
      emojiNamesResolver: (paraIndex: number) => this.resolveParagraphEmojiNames(paraIndex),
      jumpResolver: (paraIndex: number) => this.resolveParagraphJump(paraIndex),
      linkColor: getThemeConfig(UISettings.reading_color_mode).accent,
      onJumpTap: (targetPara: number) => {
        if (this.chapterLayout && targetPara >= 0) {
          const targetPage = fqPageIndexForPosition(this.chapterLayout.pages, targetPara, 0);
          this.currentPageIndex = Math.max(0, Math.min(this.chapterLayout.pages.length - 1, targetPage));
          this.persistCurrentPageProgress();
        }
      }
    })
  }

  @Builder
  ReaderFooterSlot(slot: number) {
    Row() {
      ReadingFooter({
        centerText: this.footerTextForSlot(slot),
        fontColor: getThemeConfig(UISettings.reading_color_mode).subtext
      })
    }
    .width('100%')
    .height('100%')
    .padding({ bottom: Math.max(PixState.bottomRectHeight, 8) })
  }

  @Builder
  ReaderRibbonSlot(_slot: number) {
    Row().width(0).height(0)
  }

  /** 滚动模式：原生 List 排版，脱离 WebView */
  @Builder
  ScrollReader() {
    Column() {
      List({ space: 12, scroller: this.scrollListScroller }) {
        ListItem() {
          Text(this.vm!.novelInfo?.title || '')
            .fontSize(this.vm!.fontSize + 4)
            .fontWeight(FontWeight.Bold)
            .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
            .width('100%')
            .padding({ top: PixState.topRectHeight + 16, bottom: 8 })
        }

        ForEach(this.vm!.paragraphs, (para: NovelParagraph, idx: number) => {
          ListItem() {
            if (para.kind === 'image' && para.imageUrl) {
              PixivImageComponent({
                imageUrl: para.imageUrl,
                imageWidth: '100%',
                imageObjectFit: ImageFit.Contain,
                imageBorder: { radius: 8 }
              })
            } else if (para.isTitle) {
              Text(para.text)
                .fontSize(this.vm!.fontSize + 2)
                .fontWeight(FontWeight.Bold)
                .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
                .width('100%')
                .padding({ top: 10, bottom: 4 })
            } else if (para.kind === 'jump') {
              Text(para.text)
                .fontSize(this.vm!.fontSize - 1)
                .fontColor(getThemeConfig(UISettings.reading_color_mode).accent)
                .onClick(() => {
                  if (para.jumpTargetPara >= 0) {
                    this.scrollListScroller.scrollToIndex(para.jumpTargetPara + 1, true);
                  }
                })
            } else if (hasNovelEmojiPlaceholder(para.text)) {
              NovelEmojiText({
                text: para.text,
                fontSizeFp: this.vm!.fontSize,
                lineHeightFp: this.vm!.fontSize * this.vm!.lineHeight,
                fontColor: getThemeConfig(UISettings.reading_color_mode).text,
                textIndentFp: this.vm!.fontSize * 2,
                emojiNames: this.resolveParagraphEmojiNames(idx),
                emojiStore: this.emojiStore
              })
            } else {
              Text(`\u3000\u3000${para.text}`)
                .fontSize(this.vm!.fontSize)
                .lineHeight(this.vm!.fontSize * this.vm!.lineHeight)
                .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
                .width('100%')
            }
          }
        }, (_p: NovelParagraph, idx: number) => `p_${idx}`)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .padding({ left: 20, right: 20 })
      .contentEndOffset(PixState.bottomRectHeight + 36)
      .onScrollIndex((_start: number, end: number) => {
        if (this.vm && this.vm.paragraphs.length > 0) {
          const pct = Math.min(100, Math.round((end / this.vm.paragraphs.length) * 100));
          const pos = encodeDomPos(Math.max(0, end), 0);
          if (this.scrollSaveTimer !== -1) {
            clearTimeout(this.scrollSaveTimer);
          }
          this.scrollSaveTimer = setTimeout(() => {
            this.scrollSaveTimer = -1;
            if (!this.isDisposed && this.vm) {
              this.vm.saveReadingProgress(pct, pos);
            }
          }, 500);
        }
      })
      .onClick(() => {
        this.showReadingBars = !this.showReadingBars;
      })

      ReadingFooter({
        centerText: `${this.vm!.savedProgress}%`,
        fontColor: getThemeConfig(UISettings.reading_color_mode).subtext
      })
        .height(26)
        .margin({ bottom: Math.max(PixState.bottomRectHeight, 8) })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  ReadingTopBar() {
    Row({ space: 12 }) {
      SymbolGlyph($r('sys.symbol.chevron_left'))
        .fontSize(22)
        .fontColor([getThemeConfig(UISettings.reading_color_mode).text])
        .padding(8)
        .onClick(() => {
          this.exitReadingMode();
        })

      Text(this.vm?.novelInfo?.title || '')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.circle_and_arrow_down'))
        .fontSize(20)
        .fontColor([getThemeConfig(UISettings.reading_color_mode).text])
        .padding(8)
        .onClick(() => {
          this.showExportSheet = true;
        })

      SymbolGlyph($r('sys.symbol.gearshape'))
        .fontSize(20)
        .fontColor([getThemeConfig(UISettings.reading_color_mode).text])
        .padding(8)
        .onClick(() => {
          this.showReadingSettings = true;
          this.syncVolumeKey();
        })
    }
    .width('100%')
    .padding({ top: PixState.topRectHeight + 6, bottom: 8, left: 10, right: 12 })
    .backgroundColor(getThemeConfig(UISettings.reading_color_mode).topBarBg)
    .position({ x: 0, y: 0 })
  }

  @Builder
  ReadingBottomBar() {
    Column({ space: 8 }) {
      if (this.vm && this.vm.flipMode !== 'scroll' && this.chapterLayout && this.chapterLayout.pages.length > 1) {
        Row({ space: 10 }) {
          Text(`${this.currentPageIndex + 1}`)
            .fontSize(12)
            .fontColor(getThemeConfig(UISettings.reading_color_mode).subtext)
          Slider({
            value: this.currentPageIndex,
            min: 0,
            max: this.chapterLayout.pages.length - 1,
            step: 1
          })
            .layoutWeight(1)
            .selectedColor(PixState.currentThemeColor)
            .onChange((val: number) => {
              const target = Math.round(val);
              if (target !== this.currentPageIndex) {
                this.currentPageIndex = target;
                this.persistCurrentPageProgress();
              }
            })
          Text(`${this.chapterLayout.pages.length}`)
            .fontSize(12)
            .fontColor(getThemeConfig(UISettings.reading_color_mode).subtext)
        }
        .width('100%')
      }

      if (this.vm!.isInSeries && (this.vm!.hasPrev || this.vm!.hasNext)) {
        Row({ space: 12 }) {
          Button($r('app.string.prev_page'))
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .enabled(this.vm!.hasPrev)
            .backgroundColor(getThemeConfig(UISettings.reading_color_mode).cardBg)
            .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
            .onClick(() => {
              if (this.vm!.prevNovel) this.switchToNovel(this.vm!.prevNovel.id);
            })
          Button($r('app.string.next_page'))
            .layoutWeight(1)
            .height(36)
            .fontSize(13)
            .enabled(this.vm!.hasNext)
            .backgroundColor(getThemeConfig(UISettings.reading_color_mode).cardBg)
            .fontColor(getThemeConfig(UISettings.reading_color_mode).text)
            .onClick(() => {
              if (this.vm!.nextNovel) this.switchToNovel(this.vm!.nextNovel.id);
            })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: Math.max(PixState.bottomRectHeight, 12) + 6 })
    .backgroundColor(getThemeConfig(UISettings.reading_color_mode).topBarBg)
    .position({ x: 0, y: '100%' })
    .markAnchor({ x: 0, y: '100%' })
  }

  // ==================== 阅读设置 / 弹层 ====================

  @Builder
  ReadingSettingsPanel() {
    Column({ space: 18 }) {
      Text($r('app.string.reading_srttings'))
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')

      // 阅读主题
      Row({ space: 10 }) {
        this.ThemeChip('白昼', 'light', '#FFFFFF', '#333333')
        this.ThemeChip('羊皮纸', 'sepia', '#FBF5E5', '#5B4636')
        this.ThemeChip('夜间', 'dark', '#1A1A2E', '#E0E0E0')
      }
      .width('100%')

      // 翻页模式
      Column({ space: 8 }) {
        Text('翻页模式').fontSize(13).fontColor($r('sys.color.font_secondary')).width('100%')
        Row({ space: 8 }) {
          this.FlipModeChip('仿真', 'simulation')
          this.FlipModeChip('平移', 'slide')
          this.FlipModeChip('覆盖', 'cover')
          this.FlipModeChip('滚动', 'scroll')
        }
        .width('100%')
      }

      // 字号
      Row({ space: 12 }) {
        Text(`字号 ${this.vm?.fontSize || 18}`)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
          .width(68)
        Slider({ value: this.vm?.fontSize || 18, min: 14, max: 28, step: 1 })
          .layoutWeight(1)
          .selectedColor(PixState.currentThemeColor)
          .onChange((v: number, mode: SliderChangeMode) => {
            this.vm?.updateFontSize(v);
            if (mode === SliderChangeMode.End) {
              if (this.vm && this.vm.flipMode !== 'scroll') this.relayoutPages(true);
            } else {
              this.scheduleRelayout();
            }
          })
      }
      .width('100%')

      // 行距
      Row({ space: 12 }) {
        Text(`行距 ${(this.vm?.lineHeight || 1.8).toFixed(1)}`)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
          .width(68)
        Slider({ value: (this.vm?.lineHeight || 1.8) * 10, min: 13, max: 24, step: 1 })
          .layoutWeight(1)
          .selectedColor(PixState.currentThemeColor)
          .onChange((v: number, mode: SliderChangeMode) => {
            this.vm?.updateLineHeight(v / 10);
            if (mode === SliderChangeMode.End) {
              if (this.vm && this.vm.flipMode !== 'scroll') this.relayoutPages(true);
            } else {
              this.scheduleRelayout();
            }
          })
      }
      .width('100%')

      // 音量键翻页
      Row() {
        Column({ space: 2 }) {
          Text('音量键翻页').fontSize(14).fontColor($r('sys.color.font_primary'))
          Text('分页阅读模式下按音量上/下键翻页').fontSize(11).fontColor($r('sys.color.font_tertiary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Toggle({ type: ToggleType.Switch, isOn: this.vm?.volumePaging ?? false })
          .selectedColor(PixState.currentThemeColor)
          .onChange((isOn: boolean) => {
            this.vm?.updateVolumePaging(isOn);
          })
      }
      .width('100%')
    }
    .padding({ left: 20, right: 20, top: 12, bottom: PixState.bottomRectHeight + 24 })
    .width('100%')
  }

  @Builder
  ThemeChip(label: string, theme: ReadingTheme, bg: string, fg: string) {
    Text(label)
      .fontSize(13)
      .fontColor(fg)
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(38)
      .borderRadius(10)
      .backgroundColor(bg)
      .border({
        width: UISettings.reading_color_mode === theme ? 2 : 1,
        color: UISettings.reading_color_mode === theme ? PixState.currentThemeColor : $r('sys.color.comp_divider')
      })
      .onClick(() => {
        UISettings.reading_color_mode = theme;
      })
  }

  @Builder
  FlipModeChip(label: string, mode: ReadingFlipMode) {
    Text(label)
      .fontSize(13)
      .fontColor(this.vm?.flipMode === mode ? Color.White : $r('sys.color.font_primary'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(34)
      .borderRadius(8)
      .backgroundColor(this.vm?.flipMode === mode ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .onClick(() => {
        this.vm?.updateFlipMode(mode);
        if (mode !== 'scroll') {
          this.relayoutPages(false);
        }
        this.syncVolumeKey();
      })
  }

  @Builder
  ExportSheetBuilder() {
    Column({ space: 12 }) {
      Text('导出小说')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))
        .width('100%')

      this.ExportOptionRow('导出为 EPUB（含封面与插图）', 'epub', false)
      this.ExportOptionRow('导出为 TXT 纯文本', 'txt', false)
      this.ExportOptionRow('导出为 Markdown', 'md', false)

      if (this.vm?.isInSeries) {
        Divider().color($r('sys.color.comp_divider'))
        this.ExportOptionRow('合并导出整系列为 EPUB', 'epub', true)
        this.ExportOptionRow('合并导出整系列为 TXT', 'txt', true)
        this.ExportOptionRow('合并导出整系列为 Markdown', 'md', true)
      }
    }
    .padding({ left: 20, right: 20, top: 12, bottom: PixState.bottomRectHeight + 24 })
    .width('100%')
  }

  @Builder
  ExportOptionRow(label: string, format: NovelExportFormat, wholeSeries: boolean) {
    Button(label)
      .width('100%')
      .height(44)
      .fontSize(14)
      .fontColor(wholeSeries ? PixState.currentThemeColor : $r('sys.color.font_primary'))
      .backgroundColor(wholeSeries ? $r('app.color.brand_weak') : $r('sys.color.comp_background_tertiary'))
      .borderRadius(12)
      .onClick(() => {
        this.showExportSheet = false;
        if (wholeSeries) {
          this.vm?.exportWholeSeries(format);
        } else {
          this.vm?.downloadNovel(format);
        }
      })
  }

  @Builder
  CoverViewerOverlay() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column() {
        PixivImageComponent({
          imageUrl: this.vm!.coverImageUrl,
          imageWidth: '100%',
          imageHeight: '100%',
          imageObjectFit: ImageFit.Contain
        })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.showCoverViewer = false;
      })

      SymbolGlyph($r('sys.symbol.xmark'))
        .fontSize(22)
        .fontColor([Color.White])
        .padding(10)
        .borderRadius(20)
        .backgroundColor('#66000000')
        .margin({ top: PixState.topRectHeight + 12, right: 16 })
        .onClick(() => {
          this.showCoverViewer = false;
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#E6000000')
  }

  @Builder
  CommentPanelBuilder() {
    CommentPanel({
      targetId: this.novelId,
      type: 'novel',
      onClose: () => {
        this.showCommentPanel = false;
      }
    })
  }

  @Builder
  BookmarkSheetBuilder() {
    BookmarkSheet({
      workTitle: this.vm?.novelInfo?.title || '',
      tagCandidates: (this.vm?.novelInfo?.tags || []).map((t: PixivTag) => t.name),
      defaultPrivate: appSettings.private_collecting,
      onConfirm: (result: BookmarkResult) => {
        this.showBookmarkSheet = false;
        this.vm?.bookmarkWithOptions(result.restrict, result.tags);
      },
      onCancel: () => {
        this.showBookmarkSheet = false;
      }
    })
  }
}
