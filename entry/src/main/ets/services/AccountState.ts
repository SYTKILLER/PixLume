import { kvDbUtil } from '../common/utils/KVdbUtil';
import { preferenceUtil } from '../common/utils/persistence/PreferenceUtil';
import { pixiv } from './PixivService';
import { AccountContext } from './PixivTypes';
import { createLogger } from '../common/utils/Logger';

const logger = createLogger('AccountState');

const PREF_ACTIVE_USER_ID = 'account_active_user_id';
const PREF_AUTO_LOGIN = 'account_auto_login';
const PREF_REMOVED_IDS = 'account_removed_user_ids';

/**
 * 账号状态持久化（本机视角 + 分布式注册表分离）：
 * - 分布式 KV 库仅保存账号档案注册表 pixiv_accounts（union 合并、只增不删）
 * - 本机激活账号、自动登录标记与本机隐藏账号全部保存在本地 Preferences，
 *   确保一台设备退登或移除账号不会影响同组网内的其他设备
 */
class AccountState {
  private removedIds: Set<string> = new Set<string>();

  async getActiveUserId(): Promise<string> {
    const local = await preferenceUtil.get<string>(PREF_ACTIVE_USER_ID, '');
    if (local) return local;
    // 兼容旧版本：首次升级时回退读一次 KV 遗留的 active_user_id 并迁入本地首选项
    try {
      const legacy = await kvDbUtil.getData<string>('active_user_id', '');
      if (legacy) {
        await this.setActiveUserId(legacy);
        return legacy;
      }
    } catch (_e) { /* ignore */ }
    return '';
  }

  async setActiveUserId(userId: string): Promise<void> {
    await preferenceUtil.put(PREF_ACTIVE_USER_ID, userId);
  }

  async getAutoLogin(): Promise<boolean> {
    const flag = await preferenceUtil.get<string>(PREF_AUTO_LOGIN, '1');
    return flag === '1';
  }

  async setAutoLogin(enabled: boolean): Promise<void> {
    await preferenceUtil.put(PREF_AUTO_LOGIN, enabled ? '1' : '0');
  }

  async loadRemovedIds(): Promise<void> {
    try {
      const json = await preferenceUtil.get<string>(PREF_REMOVED_IDS, '[]');
      const parsed = JSON.parse(json) as string[];
      this.removedIds = new Set<string>();
      if (Array.isArray(parsed)) {
        for (const id of parsed) {
          if (id) this.removedIds.add(id);
        }
      }
    } catch (_e) {
      this.removedIds = new Set<string>();
    }
  }

  isRemoved(userId: string): boolean {
    return this.removedIds.has(userId);
  }

  async addRemovedId(userId: string): Promise<void> {
    if (!userId || this.removedIds.has(userId)) return;
    this.removedIds.add(userId);
    await preferenceUtil.put(PREF_REMOVED_IDS, JSON.stringify(Array.from(this.removedIds)));
  }

  async removeRemovedId(userId: string): Promise<void> {
    if (!userId || !this.removedIds.has(userId)) return;
    this.removedIds.delete(userId);
    await preferenceUtil.put(PREF_REMOVED_IDS, JSON.stringify(Array.from(this.removedIds)));
  }

  /** 读取跨设备共享的账号档案注册表 */
  async loadRegistry(): Promise<AccountContext[]> {
    try {
      const json = await kvDbUtil.getData<string>('pixiv_accounts', '[]');
      const list = JSON.parse(json) as AccountContext[];
      return Array.isArray(list) ? list : [];
    } catch (_e) {
      return [];
    }
  }

  /**
   * 将内存账号与注册表做 union 合并落盘（只增不删、内存 token 优先），
   * 按 userId 排序后若内容无变化则跳过写盘，杜绝跨设备同步回环
   */
  async persistAccounts(): Promise<void> {
    const registry = await this.loadRegistry();
    const mergedMap = new Map<string, AccountContext>();
    for (const a of registry) {
      if (a && a.userId) mergedMap.set(a.userId, a);
    }
    for (const a of pixiv.getAllAccounts()) {
      if (a && a.userId) mergedMap.set(a.userId, a);
    }
    const sortById = (x: AccountContext, y: AccountContext): number => x.userId.localeCompare(y.userId);
    const merged = Array.from(mergedMap.values()).sort(sortById);
    const oldSorted = registry.slice().sort(sortById);
    if (JSON.stringify(merged) === JSON.stringify(oldSorted)) {
      return;
    }
    await kvDbUtil.putData('pixiv_accounts', JSON.stringify(merged));
    logger.info(`Account registry persisted. Count: ${merged.length}`);
  }

  /** 登录成功后统一持久化：合并注册表 + 记录本机激活账号 + 开启自动登录 */
  async persistLoginState(): Promise<void> {
    await this.persistAccounts();
    const active = pixiv.getActiveAccount();
    if (active) {
      await this.removeRemovedId(active.userId);
      await this.setActiveUserId(active.userId);
    }
    await this.setAutoLogin(true);
  }
}

export const accountState = new AccountState();
