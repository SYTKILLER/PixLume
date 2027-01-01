import { PixState } from '../entryability/AppState';
import { PixivIllust } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { pixiv } from '../services/PixivService';
import { DetailPageParams, IIllustSwiperProvider } from '../common/entity/DetailEntity';
import { FlowScrollSlot } from '../common/utils/FlowScrollUtil';

const logger = createLogger('UserBookmarkViewModel')

/**
 * 他人主页收藏页 ViewModel：加载指定用户的公开收藏插画
 */
@ObservedV2
export class UserBookmarkViewModel implements IIllustSwiperProvider {

  @Trace bookmarks: PixivIllust[] = [];
  @Trace isLoading: boolean = false;
  @Trace isLoadingMore: boolean = false;

  private nextUrl: string = '';
  private loaded: boolean = false;
  private userId: number = 0;
  private loadEpoch: number = 0;

  get illustIds(): number[] {
    return this.bookmarks.map(i => i.id);
  }

  get hasMore(): boolean {
    return !!this.nextUrl;
  }

  /** 内层瀑布流定位槽位：详情页幕后静默预就位 */
  flowSlot: FlowScrollSlot = new FlowScrollSlot();

  /** 详情页浏览/退场前幕后静默同步位置 */
  onSyncPosition(id: number): boolean {
    const idx = this.bookmarks.findIndex(i => i.id === id);
    if (idx < 0) return false;
    return this.flowSlot.alignToIndex(idx);
  }

  async loadMore(): Promise<void> {
    if (!this.nextUrl) return;
    await this.load(this.nextUrl);
  }

  async onReady(userId: number) {
    this.loadEpoch++;
    this.userId = userId;
    this.bookmarks = [];
    this.nextUrl = '';
    this.loaded = false;
    this.isLoading = false;
    this.isLoadingMore = false;
    await this.load();
    logger.debug(`[onReady] UserId: ${userId}, Loaded: ${this.bookmarks.length}`);
  }

  async load(url?: string) {
    const isLoadMore = !!url;
    if (this.isLoading || this.isLoadingMore) return;
    if (!isLoadMore && this.loaded) return;
    const epoch = this.loadEpoch;
    if (isLoadMore) {
      this.isLoadingMore = true;
    } else {
      this.isLoading = true;
    }

    try {
      // tag 和 maxBookmarkId 不需要，传 undefined；他人收藏仅能访问公开部分
      const data = await pixiv.getUserBookmarks(this.userId, 'public', undefined, undefined, url);
      if (epoch !== this.loadEpoch) return;
      const newItems = data.illusts || [];
      if (isLoadMore) {
        const existingIds = new Set(this.bookmarks.map(i => i.id));
        this.bookmarks = [...this.bookmarks, ...newItems.filter(i => !existingIds.has(i.id))];
      } else {
        this.bookmarks = newItems;
      }
      this.nextUrl = data.next_url || '';
      this.loaded = true;
      logger.debug(`[load] ${isLoadMore ? 'LoadMore' : 'Init'}. NewItems: ${newItems.length}, Total: ${this.bookmarks.length}, HasNext: ${!!this.nextUrl}`);
    } catch (e) {
      logger.error(`[load] Failed: ${e instanceof Error ? e.message : String(e)}`);
      toastUtil.showToast({ message: "无法加载收藏（可能未公开）" });
    } finally {
      if (epoch === this.loadEpoch) {
        this.isLoading = false;
        this.isLoadingMore = false;
      }
    }
  }

  handleIllustClick(illust: PixivIllust) {
    const index = this.bookmarks.findIndex(i => i.id === illust.id);
    const params: DetailPageParams = {
      id: illust.id,
      illust: illust.user ? illust : undefined,
      swiperProvider: this,
      swiperIndex: index >= 0 ? index : 0
    };
    PixState.pageStack.pushPathByName('illust_detail', params, true);
  }

}
