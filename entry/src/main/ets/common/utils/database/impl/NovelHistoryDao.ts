import { Context } from '@kit.AbilityKit';
import NovelHistoryInfo from '../../../entity/NovelHistoryInfo';
import AutoTable from '../AutoTable';
import { Table } from '../decorator/Decorators';


@Table({ db: 'pixiv_manager', name: 'novel_history' })
export class NovelHistoryTable extends AutoTable<NovelHistoryInfo> {
  constructor(context: Context) {
    super(context, 'pixiv_manager', 'novel_history');
  }

  protected getEntityClass(): Function {
    return NovelHistoryInfo;
  }

  getColumnId(): string {
    return 'id';
  }

  getEntityId(item: NovelHistoryInfo): number | string {
    return item.id;
  }

  /**
   * 保存或更新浏览记录
   * 直接传入 API 返回的 novel 对象即可
   */
  async saveOrUpdate(novel: any): Promise<void> {
    const novelId = novel.id;
    // 根据 novel_id 查询是否已存在记录
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const existingList = await this.query(predicates);
    // 构建实体数据
    const info = new NovelHistoryInfo(novel);
    if (existingList.length > 0) {
      // 已存在：更新主键和访问时间，保留既有阅读进度
      info.id = existingList[0].id;
      info.readProgress = existingList[0].readProgress || 0;
      info.readPos = existingList[0].readPos || '';
      info.accessTime = new Date().getTime();
      await this.update(info);
    } else {
      // 不存在：直接插入
      await this.insert(info);
    }
  }

  /** 更新小说阅读进度与精确分页位置 */
  async updateReadingProgress(novelId: number, progress: number, pos: string): Promise<void> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const existing = await this.query(predicates);
    if (existing.length === 0) return;
    const item = existing[0];
    item.readProgress = Math.max(0, Math.min(100, Math.round(progress)));
    item.readPos = pos;
    item.accessTime = Date.now();
    await this.update(item);
  }

  /** 读取单篇小说保存的阅读进度记录 */
  async getByNovelId(novelId: number): Promise<NovelHistoryInfo | null> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    const existing = await this.query(predicates);
    return existing.length > 0 ? existing[0] : null;
  }

  /**
   * 查询所有浏览记录，按最后浏览时间倒序
   */
  async queryAll(): Promise<NovelHistoryInfo[]> {
    let predicates = this.getPredicates().orderByDesc('access_time');
    return this.query(predicates);
  }

  /**
   * 根据标签模糊搜索历史记录
   * 利用我们存的 tagsStr 字段
   */
  async searchByTag(keyword: string, limit: number = 20): Promise<NovelHistoryInfo[]> {
    const predicates = this.getPredicates()
      .like('tags_str', `%${keyword}%`)
      .orderByDesc('access_time')
      .limitAs(limit);
    return this.query(predicates);
  }

  /**
   * 删除指定小说的浏览记录
   */
  async deleteByNovelId(novelId: number): Promise<number> {
    const predicates = this.getPredicates().equalTo('novel_id', novelId);
    return this.deleteItem(predicates);
  }

  async deleteByIds(ids: number[]): Promise<void> {
    const predicates = this.getPredicates().in('id', ids);
    await this.deleteItem(predicates);
  }

  /**
   * 清空所有浏览记录
   */
  async clearAll(): Promise<void> {
    await this.clearTable();
  }

}
