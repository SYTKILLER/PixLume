import { WatchListSeriesModel } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { pixiv } from '../services/PixivService';

const logger = createLogger('NovelWatchViewModel');

/** 小说追更页 ViewModel：在追小说系列列表 */
@ObservedV2
class NovelWatchViewModel {
  @Trace watchSeries: WatchListSeriesModel[] = [];
  @Trace nextUrl: string = '';
  @Trace isLoading: boolean = false;
  @Trace isRefreshing: boolean = false;
  @Trace loaded: boolean = false;
  @Trace loadFailed: boolean = false;

  initIfNeeded(): void {
    if (!this.loaded && !this.isLoading && !this.isRefreshing) {
      this.loadWatchList();
    }
  }

  async loadWatchList(): Promise<void> {
    if (this.isLoading || this.isRefreshing) return;
    this.isRefreshing = true;
    this.loadFailed = false;
    try {
      const data = await pixiv.watchListNovel();
      this.watchSeries = data.series || [];
      this.nextUrl = data.next_url || '';
      this.loaded = true;
    } catch (e) {
      logger.error(`加载在追小说失败: ${JSON.stringify(e)}`);
      this.loadFailed = true;
      toastUtil.showToast({ message: $r('app.string.loading_failed') });
    } finally {
      this.isRefreshing = false;
    }
  }

  refreshIfLoaded(): void {
    if (this.loaded && !this.isLoading && !this.isRefreshing) {
      this.loadWatchList();
    }
  }

  async loadMoreWatch(): Promise<void> {
    if (this.isLoading || this.isRefreshing || !this.nextUrl) return;
    this.isLoading = true;
    try {
      const data = await pixiv.watchListNovel(this.nextUrl);
      this.nextUrl = data.next_url || '';
      const list = data.series || [];
      const seen = new Set<number>(this.watchSeries.map((s: WatchListSeriesModel) => s.id));
      const merged = this.watchSeries.slice();
      for (const item of list) {
        if (!seen.has(item.id)) {
          merged.push(item);
          seen.add(item.id);
        }
      }
      this.watchSeries = merged;
    } catch (e) {
      logger.error(`加载更多在追小说失败: ${JSON.stringify(e)}`);
      toastUtil.showToast({ message: $r('app.string.loading_failed') });
    } finally {
      this.isLoading = false;
    }
  }

  async unwatch(seriesId: number): Promise<boolean> {
    try {
      await pixiv.watchListNovelDelete(String(seriesId));
      this.watchSeries = this.watchSeries.filter((s: WatchListSeriesModel) => s.id !== seriesId);
      return true;
    } catch (e) {
      logger.error(`取消追更失败: ${JSON.stringify(e)}`);
      return false;
    }
  }
}

export const novelWatchVM = new NovelWatchViewModel();
