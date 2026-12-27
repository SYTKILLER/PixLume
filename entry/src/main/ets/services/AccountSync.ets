import { distributedDeviceManager } from '@kit.DistributedServiceKit';
import { distributedKVStore } from '@kit.ArkData';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { kvDbUtil } from '../common/utils/KVdbUtil';
import { pixiv } from './PixivService';
import { AccountContext } from './PixivTypes';
import { accountState } from './AccountState';
import { appSettings } from '../common/entity/SettingsModel';
import { EventHub, EventKey } from '../common/utils/EventHub';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';

const logger = createLogger('AccountSync');

const REGISTRY_KEY: string = 'pixiv_accounts';
const LEGACY_SYNC_KEYS: string[] = ['removed_user_ids', 'active_user_id', 'auto_login'];
const PUSH_DEBOUNCE_MS: number = 800;

/**
 * Pixiv 账号档案跨设备同步（同华为账号组网设备间）：
 * - 同步库仅同步 pixiv_accounts 注册表（union 只增不删）
 * - 本端未登录时不强制自动登录，仅通知登录页刷新历史账号供用户一键登录
 */
class AccountSync {
  private context: common.UIAbilityContext | null = null;
  private deviceManager: distributedDeviceManager.DeviceManager | null = null;
  private pushTimer: number = -1;
  private merging: boolean = false;

  async init(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    await accountState.loadRemovedIds();
    try {
      this.deviceManager = distributedDeviceManager.createDeviceManager(context.applicationInfo.name);
    } catch (e) {
      const error = e as BusinessError;
      logger.warn(`createDeviceManager unavailable: ${error.code} ${error.message}`);
      this.deviceManager = null;
      return;
    }

    kvDbUtil.subscribeDataChange(
      (data: distributedKVStore.ChangeNotification): void => {
        this.onLocalChange(data);
      },
      distributedKVStore.SubscribeType.SUBSCRIBE_TYPE_LOCAL
    );
    kvDbUtil.subscribeDataChange(
      (data: distributedKVStore.ChangeNotification): void => {
        this.onRemoteChange(data);
      },
      distributedKVStore.SubscribeType.SUBSCRIBE_TYPE_REMOTE
    );
    kvDbUtil.onSyncComplete((results: Array<[string, number]>): void => {
      for (const r of results) {
        logger.info(`Sync completed: device=${r[0].substring(0, 8)}, code=${r[1]}`);
      }
    });

    this.cleanupLegacyKeys();
    this.syncNow();
    logger.info('AccountSync initialized');
  }

  private cleanupLegacyKeys(): void {
    for (const key of LEGACY_SYNC_KEYS) {
      kvDbUtil.hasKey(key)
        .then((exists: boolean): Promise<void> => {
          if (!exists) return Promise.resolve();
          return kvDbUtil.deleteData(key);
        })
        .catch(() => { /* ignore */ });
    }
  }

  /** 设置页开启账号同步时动态申请分布式数据同步权限并立即同步 */
  onEnabled(): void {
    if (!this.context) return;
    const atManager = abilityAccessCtrl.createAtManager();
    atManager.requestPermissionsFromUser(this.context, ['ohos.permission.DISTRIBUTED_DATASYNC'])
      .then((result): void => {
        const granted = result.authResults.length > 0 && result.authResults[0] === 0;
        if (granted) {
          this.syncNow(true);
        } else {
          toastUtil.showToast({ message: $r('app.string.account_sync_no_permission') });
        }
      })
      .catch((e: BusinessError): void => {
        logger.warn(`request DISTRIBUTED_DATASYNC failed: ${e.code} ${e.message}`);
        this.syncNow(true);
      });
  }

  /** 手动端端同步（推送 + 拉取）；feedback=true 时弹出结果提示 */
  syncNow(feedback: boolean = false): void {
    if (!appSettings.account_sync) return;
    if (!this.deviceManager) {
      if (feedback) {
        toastUtil.showToast({ message: $r('app.string.account_sync_no_device') });
      }
      return;
    }
    try {
      const devices = this.deviceManager.getAvailableDeviceListSync();
      const deviceIds: string[] = [];
      for (const d of devices) {
        if (d.networkId) deviceIds.push(d.networkId);
      }
      if (deviceIds.length === 0) {
        if (feedback) {
          toastUtil.showToast({ message: $r('app.string.account_sync_no_device') });
        }
        return;
      }
      kvDbUtil.sync(deviceIds, distributedKVStore.SyncMode.PUSH_PULL);
      if (feedback) {
        toastUtil.showToast({ message: $r('app.string.account_sync_started', deviceIds.length) });
      }
    } catch (e) {
      const error = e as BusinessError;
      logger.warn(`syncNow failed: ${error.code} ${error.message}`);
    }
  }

  private containsKey(data: distributedKVStore.ChangeNotification, keys: string[]): boolean {
    const changed: string[] = [];
    for (const e of data.insertEntries) changed.push(e.key);
    for (const e of data.updateEntries) changed.push(e.key);
    for (const e of data.deleteEntries) changed.push(e.key);
    return changed.some((k: string): boolean => keys.includes(k));
  }

  private onLocalChange(data: distributedKVStore.ChangeNotification): void {
    if (!appSettings.account_sync || !this.containsKey(data, [REGISTRY_KEY])) return;
    const active = pixiv.getActiveAccount();
    if (active && accountState.isRemoved(active.userId)) {
      accountState.removeRemovedId(active.userId);
    }
    if (this.pushTimer !== -1) {
      clearTimeout(this.pushTimer);
    }
    this.pushTimer = setTimeout(() => {
      this.pushTimer = -1;
      this.syncNow();
    }, PUSH_DEBOUNCE_MS);
  }

  private onRemoteChange(data: distributedKVStore.ChangeNotification): void {
    if (!appSettings.account_sync || !this.containsKey(data, [REGISTRY_KEY]) || this.merging) {
      return;
    }
    this.merging = true;
    this.mergeRemoteAccounts()
      .catch((e: BusinessError) => {
        logger.error(`mergeRemoteAccounts failed: ${e.code} ${e.message}`);
      })
      .finally(() => {
        this.merging = false;
      });
  }

  private async mergeRemoteAccounts(): Promise<void> {
    const registry = await accountState.loadRegistry();
    if (registry.length === 0) return;
    if (pixiv.isLogin()) {
      const localList = pixiv.getAllAccounts();
      const localIds = new Set<string>(localList.map((a: AccountContext) => a.userId));
      const merged = localList.slice();
      let added = 0;
      for (const a of registry) {
        if (a && a.userId && a.refreshToken && !localIds.has(a.userId) && !accountState.isRemoved(a.userId)) {
          merged.push(a);
          added++;
        }
      }
      if (added > 0) {
        pixiv.initAccounts(merged, pixiv.getActiveAccount()?.userId);
        logger.info(`Merged ${added} remote account(s)`);
      }
    }
    EventHub.sendEvent(EventKey.SavedAccountsChanged);
  }
}

export const accountSync = new AccountSync();
