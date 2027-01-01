import { PixState, _PixState } from '../entryability/AppState';
import { PixivUser } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { pixiv } from '../services/PixivService';
import { accountState } from '../services/AccountState';
import { appSettings } from '../common/entity/SettingsModel';
import { TAB_ORDER } from '../common/entity/IndexEntity';
import { EventHub, EventKey } from '../common/utils/EventHub';
import { toastUtil } from '../common/utils/ToastUtils';
import { ResourceUtils } from '../common/utils/ResourceUtil';
import { requestWidgetRefresh, widgetService } from '../common/utils/widget/WidgetService';


const logger = createLogger('MoreViewModel');

@ObservedV2
export class MoreViewModel {

  @Trace emailPrivacy: boolean = true

  // 获取当前登录用户信息
  get currentUser(): PixivUser | null {
    return PixState.currentUser
  }

  get isLogin(): boolean {
    return pixiv.isLogin();
  }

  // 获取显示名称：优先 nickname，其次 name
  get displayName(): ResourceStr {
    if (this.currentUser) {
      return this.currentUser.name || this.currentUser.account || '未知用户';
    }
    return $r('app.string.not_logged_in');
  }

  // 获取邮箱显示
  get email(): string {
    return this.currentUser?.mail_address || '';
  }

  get avatarUrl(): string {
    return this.currentUser?.profile_image_urls?.medium || '';
  }

  get userID(): string {
    return (this.currentUser?.id || 0).toString();
  }

  switchMode() {
    // 按切换前的实际页签列表定位当前页签（小说模式仅 4 页，不含 rank）
    const prevTabs = appSettings.novel_mode
      ? TAB_ORDER.filter((name: string) => name !== 'rank')
      : TAB_ORDER;
    const currentName = prevTabs[PixState.currentTab] ?? 'more';
    appSettings.novel_mode = !appSettings.novel_mode
    EventHub.sendEvent(EventKey.FetchData)
    this.relocateTabAfterModeSwitch(currentName)
    if (appSettings.novel_mode) {
      toastUtil.showToast({ message: ResourceUtils.getString($r('app.string.enter')) + ResourceUtils.getString($r('app.string.novel_mode')) })
    } else {
      toastUtil.showToast({ message: ResourceUtils.getString($r('app.string.enter')) + ResourceUtils.getString($r('app.string.illust_mode')) })
    }
  }

  // 换算当前页签在切换后布局中的位置；排行榜页签被移除时回主页
  private relocateTabAfterModeSwitch(previousName: string) {
    if (!previousName) {
      return
    }
    // 当前布局：小说模式四页，插画模式五页
    const tabList = appSettings.novel_mode
      ? TAB_ORDER.filter((name: string) => name !== 'rank')
      : TAB_ORDER
    const target = (previousName === 'rank' && appSettings.novel_mode)
      ? 0
      : Math.max(0, tabList.indexOf(previousName))
    // 等待 HdsTabs 完成本帧 TabContent 增删重排后再落位，避免重建覆盖 changeIndex
    setTimeout(() => {
      PixState.currentTab = target
      PixState.tabsController.changeIndex(target)
    }, 50)
  }

  // 处理登出逻辑（本机退出登录，保留跨设备加密注册表供后续一键登录）
  async handleLogout() {
    try {
      logger.info('User requested logout.');
      await accountState.setAutoLogin(false);
      await accountState.setActiveUserId('');
      pixiv.clearAllAccounts();
      PixState.currentUser = null;
      PixState.currentUserDetail = null;
      PixState.isAddingAccount = false;
      PixState.isLoggedIn = false;
      PixState.pageStack.clear();
      if (_PixState.Context) {
        widgetService.clearSharedCache(_PixState.Context);
        requestWidgetRefresh(_PixState.Context);
      }
      toastUtil.showToast({ message: '已退出登录' });
    } catch (e) {
      logger.error('Logout failed: ' + (e instanceof Error ? e.message : String(e)));
      toastUtil.showToast({ message: '退出登录失败，请重试' });
    }
  }

}

export const moreVM = new MoreViewModel();
