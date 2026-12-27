import { userBlacklistService } from '../common/utils/UserBlacklistService';
import UserBlacklistInfo from '../common/entity/UserBlacklistInfo';
import { toastUtil } from '../common/utils/ToastUtils';

/**
 * 作者黑名单 ViewModel：
 * 包装 UserBlacklistService 的内存缓存为响应式状态，
 * 供黑名单管理页与各列表 UI（已拉黑标识）共用。
 */
@ObservedV2
export class UserBlacklistVM {

  /** 黑名单记录快照（响应式，管理页列表） */
  @Trace records: UserBlacklistInfo[] = [];

  constructor() {
    userBlacklistService.addListener(() => this.rebuild());
    this.rebuild();
  }

  /**
   * 由服务缓存重建响应式快照
   */
  rebuild(): void {
    this.records = userBlacklistService.getRecords();
  }

  isBlocked(userId: number): boolean {
    return this.records.some(r => r.userId === userId);
  }

  /** 拉黑作者（带 toast 反馈） */
  async add(userId: number, name: string, avatarUrl: string): Promise<void> {
    const ok = await userBlacklistService.add(userId, name, avatarUrl);
    if (!ok) {
      toastUtil.showToast({ message: '该作者已在黑名单中' });
    }
  }

  /** 解除拉黑（带 toast 反馈） */
  async remove(userId: number, name: string): Promise<void> {
    await userBlacklistService.removeById(userId);
    toastUtil.showToast({ message: `已将 ${name || userId} 移出黑名单` });
  }
}

export const userBlacklistVM = new UserBlacklistVM();
