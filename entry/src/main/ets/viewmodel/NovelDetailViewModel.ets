import { createLogger } from '../common/utils/Logger';
import { pixiv } from '../services/PixivService';
import { PixivNovel, PrevNovel, SeriesNavigation } from '../services/PixivTypes';
import { historyVM } from './HistoryViewModel';
import { appSettings } from '../common/entity/SettingsModel';
import { NovelParagraph, ReadingFlipMode } from '../common/entity/NovelModel';
import { _PixState } from '../entryability/AppState';
import { toastUtil } from '../common/utils/ToastUtils';
import { downloaderVM } from './DownloadsViewModel';
import { ContinuationUtil } from '../common/utils/ContinuationUtil';
import {
  NovelExportFormat,
  exportNovelSeries,
  exportSingleNovel,
  parseNovelDocument
} from '../services/NovelExportService';

const logger = createLogger('NovelDetailVM');

@ObservedV2
export class NovelDetailViewModel {
  @Trace novelInfo: PixivNovel | null = null;
  @Trace isLoading: boolean = true;
  @Trace isBookmarked: boolean = false;
  @Trace isBookmarkLoading: boolean = false;
  @Trace isDownloading: boolean = false;

  @Trace novelHtmlString: string = '';
  @Trace novelText: string = '';
  @Trace paragraphs: NovelParagraph[] = [];
  @Trace isTextLoading: boolean = false;
  @Trace hasTextLoaded: boolean = false;

  @Trace seriesNavigation: SeriesNavigation | null = null;

  // 持久化阅读偏好
  @Trace fontSize: number = appSettings.novel_font_size || 18;
  @Trace lineHeight: number = appSettings.novel_line_height || 1.8;
  @Trace flipMode: ReadingFlipMode = (appSettings.novel_flip_mode as ReadingFlipMode) || 'simulation';
  @Trace volumePaging: boolean = appSettings.novel_volume_paging;

  // 阅读进度记忆（本地历史或跨端接续恢复）
  @Trace savedProgress: number = 0;
  @Trace savedPos: string = '';

  private novelId: number = 0;

  constructor(id: number, contProgress?: number, contPos?: string) {
    this.novelId = id;
    if (contProgress !== undefined && contProgress >= 0) {
      this.savedProgress = contProgress;
    }
    if (contPos) {
      this.savedPos = contPos;
    }
    logger.info(`Constructor created with ID: ${id}`);
  }

  async fetchDetail(): Promise<void> {
    this.isLoading = true;
    try {
      const info = await pixiv.getNovelDetail(this.novelId);
      this.novelInfo = info;
      this.isBookmarked = info.is_bookmarked;
      if (this.novelInfo) {
        await historyVM.addNovelHistory(this.novelInfo);
        // 若非跨端接续携带的进度，从本地历史恢复既有进度
        if (this.savedPos === '' && this.savedProgress === 0) {
          const hist = await historyVM.getNovelProgress(this.novelId);
          if (hist) {
            this.savedProgress = hist.readProgress || 0;
            this.savedPos = hist.readPos || '';
          }
        }
      }
    } catch (e) {
      logger.error(`fetchDetail error: ${JSON.stringify(e)}`);
    } finally {
      this.isLoading = false;
    }
  }

  async fetchNovelContent(): Promise<void> {
    if (this.hasTextLoaded) return;
    this.isTextLoading = true;
    try {
      const html = await pixiv.webviewNovelHtml(this.novelId);
      this.novelHtmlString = html || '';
      const doc = parseNovelDocument(this.novelHtmlString);
      this.novelText = doc.plainText;
      this.paragraphs = doc.paragraphs;
      this.seriesNavigation = this.parseSeriesNavigation(this.novelHtmlString);
      this.hasTextLoaded = true;
    } catch (e) {
      logger.error(`fetchNovelContent error: ${JSON.stringify(e)}`);
    } finally {
      this.isTextLoading = false;
    }
  }

  /** 持久化并同步当前阅读进度（本地库 + 应用接续上下文） */
  saveReadingProgress(progress: number, pos: string): void {
    const clamped = Math.max(0, Math.min(100, Math.round(progress)));
    this.savedProgress = clamped;
    this.savedPos = pos;
    ContinuationUtil.updateNovelProgress(this.novelId, clamped, pos);
    historyVM.updateNovelProgress(this.novelId, clamped, pos);
  }

  updateFontSize(size: number): void {
    this.fontSize = Math.max(14, Math.min(28, Math.round(size)));
    appSettings.novel_font_size = this.fontSize;
    appSettings.save();
  }

  updateLineHeight(lh: number): void {
    this.lineHeight = Math.max(1.3, Math.min(2.4, Math.round(lh * 10) / 10));
    appSettings.novel_line_height = this.lineHeight;
    appSettings.save();
  }

  updateFlipMode(mode: ReadingFlipMode): void {
    this.flipMode = mode;
    appSettings.novel_flip_mode = mode;
    appSettings.save();
  }

  updateVolumePaging(enabled: boolean): void {
    this.volumePaging = enabled;
    appSettings.novel_volume_paging = enabled;
    appSettings.save();
  }

  get prevNovel(): PrevNovel | null {
    return this.seriesNavigation?.prevNovel || null;
  }

  get hasPrev(): boolean {
    const prev = this.prevNovel;
    return prev !== null && prev.viewable;
  }

  get hasNext(): boolean {
    const next = this.nextNovel;
    return next !== null && next.viewable;
  }

  get nextNovel(): PrevNovel | null {
    return this.seriesNavigation?.nextNovel || null;
  }

  get isInSeries(): boolean {
    return !!this.novelInfo?.series && this.novelInfo.series.id > 0;
  }

  get coverImageUrl(): string {
    return this.novelInfo?.image_urls?.large || this.novelInfo?.image_urls?.medium || '';
  }

  get estimatedReadTime(): string {
    const len = this.novelInfo?.text_length || 0;
    const minutes = Math.ceil(len / 500);
    if (minutes < 60) return `约 ${minutes} 分钟`;
    return `约 ${Math.floor(minutes / 60)} 小时 ${minutes % 60} 分钟`;
  }

  private parseSeriesNavigation(html: string): SeriesNavigation | null {
    if (!html) return null;
    const key = '"seriesNavigation"';
    const startIndex = html.indexOf(key);
    if (startIndex === -1) return null;
    const braceStart = html.indexOf('{', startIndex + key.length);
    if (braceStart === -1) return null;

    let level = 0;
    let inString = false;
    let escape = false;
    for (let i = braceStart; i < html.length; i++) {
      const ch = html[i];
      if (ch === '\\' && !escape) {
        escape = true;
        continue;
      }
      if (ch === '"' && !escape) {
        inString = !inString;
      }
      escape = false;
      if (!inString) {
        if (ch === '{') level++;
        else if (ch === '}') {
          level--;
          if (level === 0) {
            try {
              return JSON.parse(html.substring(braceStart, i + 1)) as SeriesNavigation;
            } catch (_e) {
              return null;
            }
          }
        }
      }
    }
    return null;
  }

  formatDate(dateStr: string | undefined): string {
    if (!dateStr) return '';
    const date = new Date(dateStr);
    return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;
  }

  formatWordCount(count: number): string {
    if (count < 1000) return `${count}字`;
    if (count < 10000) return `${(count / 1000).toFixed(1)}千字`;
    return `${(count / 10000).toFixed(1)}万字`;
  }

  async toggleBookmark(forceAdd?: boolean): Promise<void> {
    if (this.isBookmarkLoading) return;
    if (forceAdd && this.isBookmarked) return;
    this.isBookmarkLoading = true;
    try {
      if (this.isBookmarked) await pixiv.deleteNovelBookmark(this.novelId);
      else await pixiv.addNovelBookmark(this.novelId, appSettings.private_collecting ? 'private' : 'public');
      this.isBookmarked = !this.isBookmarked;
    } catch (e) {
      logger.error(`toggleBookmark error: ${JSON.stringify(e)}`);
    } finally {
      this.isBookmarkLoading = false;
    }
  }

  async bookmarkWithOptions(restrict: 'public' | 'private', tags: string[]): Promise<void> {
    if (this.isBookmarkLoading) return;
    this.isBookmarkLoading = true;
    try {
      await pixiv.addNovelBookmark(this.novelId, restrict, tags);
      this.isBookmarked = true;
      toastUtil.showToast({ message: $r('app.string.bookmarked', this.novelInfo?.title || '') });
    } catch (e) {
      logger.error(`bookmarkWithOptions error: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: '收藏失败' });
    } finally {
      this.isBookmarkLoading = false;
    }
  }

  /** 按指定格式导出单篇小说（默认读取设置中的 novel_export_format） */
  async downloadNovel(format?: NovelExportFormat): Promise<void> {
    if (this.isDownloading) return;
    this.isDownloading = true;
    try {
      if (!this.hasTextLoaded) {
        await this.fetchNovelContent();
      }
      if (!this.novelInfo || !this.novelHtmlString) {
        toastUtil.showToast({ message: '正文加载失败，无法导出' });
        return;
      }
      const fmt: NovelExportFormat = format || (appSettings.novel_export_format as NovelExportFormat) || 'epub';
      if (fmt === 'txt') {
        await downloaderVM.addNovelTask(_PixState.Context, this.novelInfo, this.novelText);
      } else {
        await exportSingleNovel(_PixState.Context, this.novelInfo, this.novelHtmlString, fmt);
      }
    } catch (e) {
      logger.error(`downloadNovel error: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: '导出失败' });
    } finally {
      this.isDownloading = false;
    }
  }

  /** 合并导出所属整个小说系列 */
  async exportWholeSeries(format?: NovelExportFormat): Promise<void> {
    if (this.isDownloading || !this.novelInfo?.series?.id) return;
    this.isDownloading = true;
    try {
      const fmt: NovelExportFormat = format || (appSettings.novel_export_format as NovelExportFormat) || 'epub';
      await exportNovelSeries(_PixState.Context, this.novelInfo.series.id, this.novelInfo.series.title, fmt);
    } finally {
      this.isDownloading = false;
    }
  }
}
