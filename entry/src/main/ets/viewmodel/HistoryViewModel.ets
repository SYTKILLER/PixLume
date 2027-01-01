import { IIllustSwiperProvider } from '../common/entity/DetailEntity';
import IllustHistoryInfo from '../common/entity/IllustHistoryInfo';
import NovelHistoryInfo from '../common/entity/NovelHistoryInfo';
import { appSettings } from '../common/entity/SettingsModel';
import { IllustHistoryTable } from '../common/utils/database/impl/IllustHistoryDao';
import { NovelHistoryTable } from '../common/utils/database/impl/NovelHistoryDao';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { ResourceUtils } from '../common/utils/ResourceUtil';
import { _PixState } from '../entryability/AppState';
import { PixivNovel } from '../services/PixivTypes';
import { userBlacklistService } from '../common/utils/UserBlacklistService';
import { tagCollectionService } from '../common/utils/TagCollectionService';


const logger = createLogger('HistoryVM');

@ObservedV2
export class HistoryViewModel implements IIllustSwiperProvider {
  @Trace isEditMode: boolean = false;
  @Trace selectedIds: Set<number> = new Set();
  // 使用联合类型支持两种数据
  @Trace displayList: Array<IllustHistoryInfo | NovelHistoryInfo> = [];
  private allList: Array<IllustHistoryInfo | NovelHistoryInfo> = [];

  // 数据库懒加载，防止 Context 未初始化
  private illustDb: IllustHistoryTable | null = null;
  private novelDb: NovelHistoryTable | null = null;
  private keyword: string = '';

  private getIllustDB(): IllustHistoryTable {
    if (!this.illustDb) this.illustDb = new IllustHistoryTable(_PixState.Context);
    return this.illustDb;
  }

  private getNovelDB(): NovelHistoryTable {
    if (!this.novelDb) this.novelDb = new NovelHistoryTable(_PixState.Context);
    return this.novelDb;
  }

  private isNovelMode(): boolean {
    return appSettings.novel_mode;
  }

  // SwiperProvider 接口实现
  get illustIds(): number[] {
    if (this.isNovelMode()) return [];
    return this.displayList.map(i => Number((i as IllustHistoryInfo).pid));
  }
  get hasMore(): boolean { return false; }
  get isLoading(): boolean { return false; }
  async loadMore(): Promise<void> {}

  /** 拉取历史记录（黑名单作者、命中屏蔽词的记录均不展示，与其他列表屏蔽语义一致） */
  async fetchData() {
    try {
      await tagCollectionService.ready();
      await userBlacklistService.ready();
      if (this.isNovelMode()) {
        const list = await this.getNovelDB().queryAll();
        this.allList = list.filter(i => {
          const n = i as NovelHistoryInfo;
          return !userBlacklistService.isBlocked(n.userId) && !this.hasBlockedKeyword(n.tagsStr);
        });
      } else {
        const list = await this.getIllustDB().queryAllByAccessTimeDesc();
        this.allList = list.filter(i => {
          const il = i as IllustHistoryInfo;
          return !userBlacklistService.isBlocked(il.userId) && !this.hasBlockedKeyword(il.tagsStr);
        });
      }
      this.filter();
    } catch (e) {
      logger.error('fetchData Error', e);
    }
  }

  /** 逗号分隔标签串是否命中屏蔽词 */
  private hasBlockedKeyword(tagsStr: string): boolean {
    if (!tagsStr) return false;
    for (const t of tagsStr.split(',')) {
      const name = t.trim();
      if (name && tagCollectionService.isBlocked(name)) {
        return true;
      }
    }
    return false;
  }

  /**
   * 添加插画浏览记录（userId/tagsStr 用于黑名单过滤与屏蔽关键词占位标记）
   */
  async addIllustHistory(pid: string, title: string, coverUrl: string, userId: number = 0, tagsStr: string = '') {
    try {
      const item = new IllustHistoryInfo(pid, title);
      item.coverUrl = coverUrl;
      item.userId = userId;
      item.tagsStr = tagsStr;
      item.accessTime = Date.now(); // 更新为当前访问时间
      await this.getIllustDB().addHistory(item);
    } catch (e) {
      logger.error('addIllustHistory Error', e);
    }
  }

  /**
   * 添加小说浏览记录
   * 直接传入 API 返回的 PixivNovel 对象即可，去重和转换逻辑在 DAO 层处理
   */
  async addNovelHistory(novel: PixivNovel) {
    try {
      await this.getNovelDB().saveOrUpdate(novel);
    } catch (e) {
      logger.error('addNovelHistory Error', e);
    }
  }

  /** 保存小说阅读进度与精确分页坐标 */
  async updateNovelProgress(novelId: number, progress: number, pos: string): Promise<void> {
    try {
      await this.getNovelDB().updateReadingProgress(novelId, progress, pos);
    } catch (e) {
      logger.warn('updateNovelProgress Error', e);
    }
  }

  /** 查询小说已保存的阅读进度 */
  async getNovelProgress(novelId: number): Promise<NovelHistoryInfo | null> {
    try {
      return await this.getNovelDB().getByNovelId(novelId);
    } catch (e) {
      logger.warn('getNovelProgress Error', e);
      return null;
    }
  }


  /** 搜索历史记录 */
  setKeyword(kw: string) {
    this.keyword = kw;
    this.filter();
  }

  private filter() {
    if (!this.keyword) {
      this.displayList = [...this.allList];
      return;
    }

    if (this.isNovelMode()) {
      // 小说：搜索标题、ID、作者、标签
      this.displayList = this.allList.filter(i => {
        const n = i as NovelHistoryInfo;
        return n.title.includes(this.keyword) ||
          String(n.novelId).includes(this.keyword) ||
          n.userName.includes(this.keyword) ||
          n.tagsStr.includes(this.keyword);
      });
    } else {
      // 插画：搜索标题、PID
      this.displayList = this.allList.filter(i => {
        const il = i as IllustHistoryInfo;
        return il.title.includes(this.keyword) || il.pid.includes(this.keyword);
      });
    }
  }

  /** 切换编辑模式 */
  toggleEditMode() {
    this.isEditMode = !this.isEditMode;
    this.selectedIds.clear();
  }

  toggleSelect(id: number) {
    if (this.selectedIds.has(id)) this.selectedIds.delete(id);
    else this.selectedIds.add(id);
  }

  isSelected(id: number): boolean {
    return this.selectedIds.has(id);
  }

  selectAllVisible() {
    this.selectedIds.clear();
    this.displayList.forEach(item => {
      if (item.id !== null) this.selectedIds.add(item.id!);
    });
  }

  deselectAll() { this.selectedIds.clear(); }
  getSelectedCount(): number { return this.selectedIds.size; }

  /** 编辑模式点击删除 */
  editDelete() {
    const count = this.selectedIds.size;
    if (count === 0) return;

    let message = count === 1
      ? `确定要删除该条历史记录吗？`
      : `确定要删除选中的 ${count} 条历史记录吗？`;

    toastUtil.showAlertDialog({
      title: '确认删除', message: message, alignment: DialogAlignment.Center,
      primaryButton: { value: $r('app.string.delete'), fontColor: Color.Red, action: async () => { await this.deleteSelected(); } },
      secondaryButton: { value: $r('app.string.cancel'), action: () => {} }
    });
  }

  /** 批量删除选中 */
  private async deleteSelected() {
    if (this.selectedIds.size === 0) return;
    const idsToDelete = Array.from(this.selectedIds);

    if (this.isNovelMode()) {
      await this.getNovelDB().deleteByIds(idsToDelete);
    } else {
      await this.getIllustDB().deleteByIds(idsToDelete);
    }

    this.toggleEditMode();
    await this.fetchData();
  }

  /** 清空所有历史 */
  clearAllHistory() {
    if (this.allList.length === 0) return;
    const typeStr = ResourceUtils.getString(this.isNovelMode() ? $r('app.string.novel') : $r('app.string.illust'));
    toastUtil.showAlertDialog({
      title: $r('app.string.clear_browse_history'),
      message: `确定要清空所有${typeStr}浏览历史吗？此操作不可恢复。`,
      alignment: DialogAlignment.Center,
      primaryButton: { value: $r('app.string.clear'), fontColor: Color.Red, action: async () => {
        if (this.isNovelMode()) await this.getNovelDB().clearAll();
        else await this.getIllustDB().clearAll();
        toastUtil.showToast({ message: `已清空${typeStr}浏览历史` });
        await this.fetchData();
      }},
      secondaryButton: { value: $r('app.string.cancel'), action: () => {} }
    });
  }

}

export const historyVM = new HistoryViewModel();
