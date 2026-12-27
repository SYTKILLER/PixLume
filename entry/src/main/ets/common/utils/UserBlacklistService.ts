import { Context } from '@kit.AbilityKit';
import { PixivIllust, PixivNovel } from '../../services/PixivTypes';
import UserBlacklistInfo from '../entity/UserBlacklistInfo';
import { UserBlacklistTable } from './database/impl/UserBlacklistDao';
import { createLogger } from './Logger';

const logger = createLogger('UserBlacklistService');

export type BlacklistChangeListener = () => void;

/** 批量导入结果汇总 */
export interface BlacklistImportSummary {
  /** 新增条数 */
  added: number;
  /** 已存在跳过条数 */
  skipped: number;
}

/**
 * 作者黑名单服务：
 * 持有全量内存缓存（Set 匹配 userId，避免逐条查库），由 EntryAbility 启动时 init，
 * 供 PixivData 列表过滤（黑名单剔除）与 UserBlacklistVM（管理页）共用。
 * 豁免约定：收藏页接口（getUserBookmarks / getUserBookmarkNovel）不经过本服务，收藏内容永远展示。
 */
export class UserBlacklistService {

  private table: UserBlacklistTable | null = null;
  private readyPromise: Promise<void> | null = null;
  private records: UserBlacklistInfo[] = [];
  private blockedUserIds: Set<number> = new Set();
  private listeners: BlacklistChangeListener[] = [];

  /**
   * 启动时初始化（EntryAbility 调用，传入上下文）
   */
  init(context: Context): void {
    if (this.readyPromise) {
      return;
    }
    this.table = new UserBlacklistTable(context);
    this.readyPromise = this.reload();
  }

  /**
   * 等待缓存就绪（未初始化时直接放行，按空数据兜底）
   */
  async ready(): Promise<void> {
    if (!this.readyPromise) {
      return;
    }
    await this.readyPromise;
  }

  private async reload(): Promise<void> {
    try {
      if (!this.table) {
        return;
      }
      this.records = await this.table.queryAll();
      this.blockedUserIds = new Set(this.records.map(r => r.userId));
      this.notify();
    } catch (e) {
      logger.error(`reload failed: ${JSON.stringify(e)}`);
    }
  }

  private notify(): void {
    this.listeners.forEach(l => {
      try {
        l();
      } catch (e) {
        logger.error(`listener error: ${JSON.stringify(e)}`);
      }
    });
  }

  addListener(listener: BlacklistChangeListener): void {
    this.listeners.push(listener);
  }

  removeListener(listener: BlacklistChangeListener): void {
    const idx = this.listeners.indexOf(listener);
    if (idx >= 0) {
      this.listeners.splice(idx, 1);
    }
  }

  getRecords(): UserBlacklistInfo[] {
    return this.records;
  }

  isBlocked(userId: number | undefined): boolean {
    return userId !== undefined && userId > 0 && this.blockedUserIds.has(userId);
  }

  /**
   * 拉黑作者（快照昵称/头像用于管理页展示）。已存在时静默返回 false。
   */
  async add(userId: number, name: string = '', avatarUrl: string = ''): Promise<boolean> {
    if (!userId || userId <= 0) {
      return false;
    }
    await this.ready();
    try {
      if (this.blockedUserIds.has(userId)) {
        return false;
      }
      if (this.table) {
        await this.table.saveOrUpdate(new UserBlacklistInfo(userId, name || '', avatarUrl));
      }
      await this.reload();
      return true;
    } catch (e) {
      logger.error(`add failed: ${JSON.stringify(e)}`);
      return false;
    }
  }

  /**
   * 解除拉黑（按 user id）
   */
  async removeById(userId: number): Promise<void> {
    await this.ready();
    try {
      if (this.table) {
        await this.table.deleteByUserId(userId);
      }
      await this.reload();
    } catch (e) {
      logger.error(`removeById failed: ${JSON.stringify(e)}`);
    }
  }

  /**
   * 批量导入黑名单（应用数据导入用）。合并语义：已存在的跳过，其余新增并保留原拉黑时间。
   * 结束后统一 reload + notify，过滤与管理页立即生效。
   */
  async importRecords(items: UserBlacklistInfo[]): Promise<BlacklistImportSummary> {
    const summary: BlacklistImportSummary = { added: 0, skipped: 0 };
    if (!items || items.length === 0) {
      return summary;
    }
    await this.ready();
    try {
      if (!this.table) {
        return summary;
      }
      for (const raw of items) {
        if (!raw || typeof raw.userId !== 'number' || raw.userId <= 0) {
          summary.skipped++;
          continue;
        }
        if (this.blockedUserIds.has(raw.userId)) {
          summary.skipped++;
          continue;
        }
        const record = new UserBlacklistInfo(raw.userId, raw.name || '', raw.avatarUrl || '');
        record.createTime = (typeof raw.createTime === 'number' && raw.createTime > 0)
          ? raw.createTime : new Date().getTime();
        await this.table.saveOrUpdate(record);
        summary.added++;
      }
      await this.reload();
    } catch (e) {
      logger.error(`importRecords failed: ${JSON.stringify(e)}`);
    }
    return summary;
  }

  /**
   * 过滤插画列表（获取阶段剔除黑名单作者的作品）
   */
  filterIllusts(illusts: PixivIllust[]): PixivIllust[] {
    if (this.blockedUserIds.size === 0) {
      return illusts;
    }
    return illusts.filter(i => !this.isBlocked(i.user?.id));
  }

  /**
   * 过滤小说列表（获取阶段剔除黑名单作者的作品）
   */
  filterNovels(novels: PixivNovel[]): PixivNovel[] {
    if (this.blockedUserIds.size === 0) {
      return novels;
    }
    return novels.filter(n => !this.isBlocked(n.user?.id));
  }
}

export const userBlacklistService = new UserBlacklistService();
