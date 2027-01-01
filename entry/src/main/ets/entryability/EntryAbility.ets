import { AbilityConstant, common, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { kvDbUtil } from '../common/utils/KVdbUtil';
import { toastUtil } from '../common/utils/ToastUtils';
import { BusinessError } from '@kit.BasicServicesKit';
import { AvoidanceManager, SmartAvoidance } from '../common/utils/AvoidManager';
import { PixState, _PixState } from './AppState';
import { ImageKnife } from '@ohos/imageknifepro';
import { ezCustomTransition } from '@hmanimations/ezcustomtransition';
import { preferenceUtil } from '../common/utils/persistence/PreferenceUtil';
import { appSettings, UISettings } from '../common/entity/SettingsModel';
import { AccountContext } from '../services/PixivTypes';
import { homeViewModel } from '../viewmodel/HomeViewModel';
import { createLogger, Logger } from '../common/utils/Logger';
import { EventHub, EventKey } from '../common/utils/EventHub';
import { pixiv } from '../services/PixivService';
import { ColorUtils } from '../common/utils/ColorUtils';
import { trendVM } from '../viewmodel/TrendViewModel';
import { collectionVM } from '../viewmodel/CollectionViewModel';
import { followVM } from '../viewmodel/FollowViewModel';
import { animation } from '../common/utils/AnimationUtil';
import { SettingsUtils } from '../common/utils/SettingsUtils';
import { ResourceUtils } from '../common/utils/ResourceUtil';
import { JumpUtil } from '../common/utils/JumpUtils';
import { bundleManager } from "@kit.AbilityKit";
import { AppConstants } from '../common/constants/AppConstants';
import { rankVM } from '../viewmodel/RankViewModel';
import { searchVM } from '../viewmodel/SearchViewModel';
import { tagCollectionService } from '../common/utils/TagCollectionService';
import { userBlacklistService } from '../common/utils/UserBlacklistService';
import { blockSettings } from '../common/utils/BlockSettings';
import { networkModeManager } from '../common/utils/network/NetworkModeManager';
import { rcpAdapter } from '../common/utils/network/RcpAxiosAdapter';
import { setWebAssetRoot } from '../common/utils/network/WebDirectBridge';
import { requestWidgetRefresh } from '../common/utils/widget/WidgetService';
import { ContinuationUtil } from '../common/utils/ContinuationUtil';
import { accountState } from '../services/AccountState';
import { accountSync } from '../services/AccountSync';
import axios from '@ohos/axios';

const logger = createLogger('EntryAbility')
const BREAKPOINT_RATIO_LANDSCAPE = 0.79;
const BREAKPOINT_RATIO_PORTRAIT = 1.2;

export default class EntryAbility extends UIAbility {
  private isFirstStart: boolean = true
  private avoidManager: AvoidanceManager | undefined = undefined;
  private mainWindow: window.Window | undefined = undefined;
  private windowSizeChangeCb: ((data: window.Size) => void) | undefined = undefined;
  private freeWindowModeChangeCb: ((data: boolean) => void) | undefined = undefined;
  private readonly fetchDataEventCb = () => {
    this.handleFetchDataEvent();
  };
  private avoidListener: (avoidance: SmartAvoidance) => void = (newAvoidance) => {
    PixState.bottomRectHeight = newAvoidance.bottom
    PixState.topRectHeight = newAvoidance.top
    PixState.leftAvoidWidth = newAvoidance.left
    PixState.rightAvoidWidth = newAvoidance.right
    if (_PixState.UIContext) {
      _PixState.topAvoidAreaHeight_px = _PixState.UIContext.vp2px(newAvoidance.top)
      _PixState.navigationIndicatorHeight_px = _PixState.UIContext.vp2px(newAvoidance.bottom)
    }
  }

  private formatError(e: Object | null | undefined): string {
    if (e instanceof Error) return e.message;
    const be = e as BusinessError;
    if (be && (be.code !== undefined || be.message !== undefined)) {
      return `code=${be.code ?? ''} msg=${be.message ?? ''}`;
    }
    return String(e);
  }

  // --- 生命周期 ---
  async onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): Promise<void> {
    Logger.getInstance().setLevel(this.context.applicationInfo?.debug ? 'DEBUG' : 'WARN');
    this.handleCardRouterWant(want)
    this.handleContinuationWant(want, false)
    try {
      await this.initAppEnvironment();
      await this.initAppStateAndAuth();
      await accountSync.init(this.context);
      ContinuationUtil.refreshContinueState();
      logger.info('Init', 'App environment and state initialized successfully.');
    } catch (error) {
      logger.error(`Init`, `Initialization failed, ${this.formatError(error as Object)}`);
    }
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 卡片 router 热启与跨端接续热启
    this.handleCardRouterWant(want)
    this.handleContinuationWant(want, true)
  }

  onContinue(wantParam: Record<string, Object>): AbilityConstant.OnContinueResult {
    if (!appSettings.app_continuation) {
      return AbilityConstant.OnContinueResult.REJECT;
    }
    ContinuationUtil.serializeToWantParam(wantParam);
    logger.info('Continuation', 'onContinue serialized current page context');
    return AbilityConstant.OnContinueResult.AGREE;
  }

  /** 解析跨端应用接续 Want，暂存待 Index 导航就绪后消费 */
  private handleContinuationWant(want: Want, notifyMounted: boolean): void {
    const payload = ContinuationUtil.parseFromWant(want);
    if (!payload) return;
    ContinuationUtil.setPending(payload);
    if (notifyMounted) {
      EventHub.sendEvent(EventKey.ContinuationPending);
    }
  }

  onDestroy(): void {
    EventHub.off(EventKey.FetchData, this.fetchDataEventCb);
    logger.info('Lifecycle', 'EntryAbility onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    logger.info('Lifecycle', 'EntryAbility onWindowStageCreate');
    ezCustomTransition.init(windowStage)
    windowStage.loadContent('pages/Index', async (err) => {
      if (err.code) {
        logger.error(`WindowStage`, `Failed to load the content., ${err}`)
        return;
      }
      // 沉浸式必须在 loadContent 完成回调里立刻设置：更早调用会静默失败（getWindowAvoidArea 报 1300002），
      // 窗口停留在安全区布局时 HdsTabs 悬浮栏会绘制不透明白色表面遮挡内容
      try {
        windowStage.getMainWindowSync().setWindowLayoutFullScreen(true).then(() => {
          logger.info('WindowRect', 'Succeeded in setting the window layout to full-screen mode.');
        }).catch((err: BusinessError) => {
          logger.error(`WindowRect`, `Failed to set the window layout to full-screen mode., ${err}`)
        });
      } catch (error) {
        logger.error(`WindowRect`, `Failed to getMainWindowSync for full-screen layout., ${error}`)
      }
      try {
        const data = await windowStage.getMainWindow()
        // 初始化UI上下文
        _PixState.UIContext = data.getUIContext()
        // 初始化通知工具
        toastUtil.initContext(_PixState.UIContext, _PixState.UIContext.getHostContext() as common.UIAbilityContext)
        // 直连探测「双失败」提示：探测阶段 UIContext 尚未就绪，这里补发
        if (networkModeManager.consumeFailureNotice()) {
          toastUtil.showToast({ message: '网络连接失败' })
        }
        // 初始化动画工具
        animation.init(_PixState.UIContext)
        // 初始化窗口相关
        this.intRectWindow(windowStage, _PixState.UIContext)
      } catch (error) {
        logger.error(`WindowStage`, `Failed to get the Main Window, ${error}`)
      }
      logger.info('WindowStage', 'Succeeded in loading the content.');
    });
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    ezCustomTransition.onConfigurationChanged()
  }

  onWindowStageWillDestroy(windowStage: window.WindowStage): void {
    // 销毁避让管理器并移除监听
    if (this.avoidManager) {
      this.avoidManager.offChangeListener(this.avoidListener);
      this.avoidManager.destroy();
      this.avoidManager = undefined;
    }
    if (this.mainWindow) {
      try {
        if (this.windowSizeChangeCb) {
          this.mainWindow.off('windowSizeChange', this.windowSizeChangeCb);
        }
        if (this.freeWindowModeChangeCb) {
          this.mainWindow.off('freeWindowModeChange', this.freeWindowModeChangeCb);
        }
      } catch (_e) { /* ignore */ }
      this.windowSizeChangeCb = undefined;
      this.freeWindowModeChangeCb = undefined;
      this.mainWindow = undefined;
    }
    logger.info('Lifecycle', 'EntryAbility onWindowStageWillDestroy');
  }

  onWindowStageDestroy(): void {
    logger.info('Lifecycle', 'EntryAbility onWindowStageDestroy');
    // 最近任务划掉等不经过 onBackground 的销毁路径，同样补一次卡片刷新
    this.kickWidgetRefresh()
  }

  onForeground(): void {
    logger.info('Lifecycle', 'EntryAbility onForeground');
  }

  onBackground(): void {
    logger.info('Lifecycle', 'EntryAbility onBackground');
    // "每次退出应用时刷新卡片"：reloadForms 只是毫秒级 IPC，
    // 由系统拉起卡片进程自取新图，主进程随后被回收不影响
    this.kickWidgetRefresh()
  }

  // --- 桌面卡片 ---
  private lastWidgetKick: number = 0

  /** 退出刷新去抖：返回键退出会先 onBackground 再 onWindowStageDestroy，只触发一次 */
  private kickWidgetRefresh(): void {
    const now = Date.now()
    if (now - this.lastWidgetKick < 10000) return
    this.lastWidgetKick = now
    requestWidgetRefresh(this.context)
  }

  /** 解析卡片 router 事件参数（params 为 JSON 字符串），登记待消费跳转 */
  private handleCardRouterWant(want: Want): void {
    try {
      const raw = want.parameters?.['params']
      let p: Record<string, Object> | null = null
      if (typeof raw === 'string') {
        p = JSON.parse(raw) as Record<string, Object>
      } else if (raw) {
        p = raw as Record<string, Object>
      }
      const target = p?.['target'] as string
      const id = Number(p?.['id'])
      if (p && (target === 'illust_detail' || target === 'novel_detail') && id > 0) {
        PixState.pendingDeepLink = { route: target, id: id }
        EventHub.sendEvent(EventKey.DeepLink)
        logger.info('CardRouterWant', `${target}#${id}`)
      }
    } catch (e) {
      logger.warn('CardRouterWant', `parse failed: ${this.formatError(e as Object)}`)
    }
  }

  // --- 核心初始化 ---
  /**
   * 初始化应用基础环境 (偏好设置、数据库、颜色、图片缓存等)
   */
  private async initAppEnvironment() {
    // 初始化上下文
    _PixState.Context = this.context
    // 初始化首选项
    await preferenceUtil.init(this.context, 'pixlume_preference');
    // 初始化加密 KV 数据库（首次升级时平滑迁移旧明文库并删除旧库）
    await kvDbUtil.initEncryptedWithMigration(this.context)
    // 初始化关键词收藏/屏蔽（本地表加载进内存缓存，供列表过滤与详情页高亮）
    tagCollectionService.init(this.context)
    // 初始化作者黑名单（同管线：内存缓存 + 列表过滤）
    userBlacklistService.init(this.context)
    // 加载设置数据
    await appSettings.load()
    await UISettings.load()
    // 同步服务层屏蔽开关镜像（.ts 数据层无法读 appSettings）
    blockSettings.blockAI = appSettings.block_ai_illust

    // 全局 + 实例安装 RCP 适配器：直连模式下按静态 DNS 规则解析 pixiv 域名，
    // 覆盖 axiosInstance 与裸 axios 调用（token 端点、更新检查、DoH）
    axios.defaults.adapter = rcpAdapter;
    pixiv.installAdapter(rcpAdapter);
    pixiv.setOnAccountsChanged(() => accountState.persistAccounts());

    // 直连模式探测尽早启动（与后续本地初始化并行），但必须在任何网络请求/图片发出前完成：
    // 关闭模式零开销，自动模式约 2s（普通/直连并行探测），开启模式直接生效并后台刷新节点
    const networkBootstrap = networkModeManager.bootstrap();

    // 初始化颜色工具
    ColorUtils.init(this.context)
    // 初始化资源工具
    ResourceUtils.init(this.context)
    // 初始化跳转工具
    JumpUtil.init(this.context)
    // 初始化 WebView 静态资源磁盘缓存目录（直连/代理桥用）
    setWebAssetRoot(this.context.filesDir)
    // 设置深浅色模式
    SettingsUtils.setColorMode()
    // 初始化 ImageKnife 文件缓存
    await ImageKnife.getInstance().initFileCache(this.context, 256, 256 * 1024 * 1024);
    // 全局添加 Pixiv 必需的 Referer
    ImageKnife.getInstance().addHeader('Referer', AppConstants.REFERER_URL);
    // 初始化AppVersion
    this.initAppVersion()
    // 等待直连探测完成，保证后续请求与图片按正确链路发出（loadContent 在 onCreate 之后才执行）
    await networkBootstrap;
  }

  /**
   * 初始化账号状态与授权逻辑 (决定进入主页还是登录页)
   */
  private async initAppStateAndAuth() {
    // 标记进入初始化阶段
    PixState.isLoading = true;
    PixState.isInitializing = true;

    // 初始化账号信息 (仅读取本地，速度极快)
    await this.initAccounts()

    // 只要本地有账号，立即关闭 Loading，优先渲染出主界面
    if (pixiv.isLogin()) {
      PixState.isLoggedIn = true;
      const currentUser = pixiv.getCurrentUser();
      if (currentUser) {
        PixState.currentUser = currentUser;
      }
      // 立即关闭初始化状态，UI 渲染主界面
      PixState.isLoading = false;
      PixState.isInitializing = false;

      // 在后台静默同步 Token 和加载数据 (不阻塞 UI)
      this.backgroundSyncData();
    } else {
      // 没有账号，也要关闭 Loading，让 UI 跳转到登录页
      PixState.isLoggedIn = false;
      PixState.isLoading = false;
      PixState.isInitializing = false;
    }

    // 注册数据获取事件
    EventHub.on(EventKey.FetchData, this.fetchDataEventCb);
  }

  /**
   * 纯本地账号初始化(不包含网络请求)
   */
  private async initAccounts() {
    let savedAccounts: AccountContext[] = [];
    let lastActiveUserId = '';
    let retryCount = 3;

    await accountState.loadRemovedIds();
    const autoLogin = await accountState.getAutoLogin();

    while (retryCount > 0) {
      try {
        savedAccounts = await accountState.loadRegistry();
        lastActiveUserId = await accountState.getActiveUserId();
        break;
      } catch (dbError) {
        retryCount--;
        if (retryCount > 0) {
          logger.warn('InitAccounts', `KVStore not ready, waiting 100ms... (${3 - retryCount}/3)`);
          await new Promise<void>((resolve: (value: void) => void) => { setTimeout(() => resolve(), 100); });
        } else {
          logger.error('InitAccounts', `KVStore failed after 3 retries: ${dbError?.message}`);
          return;
        }
      }
    }

    try {
      // 过滤本机已隐藏账号（不影响跨设备注册表）
      const visibleAccounts = savedAccounts.filter((a: AccountContext) => a && a.userId && !accountState.isRemoved(a.userId));
      // 兼容老版本：单 token 迁移
      if (visibleAccounts.length === 0) {
        const oldRefreshToken = await kvDbUtil.getData<string>('refresh_token', '');
        if (oldRefreshToken) {
          logger.info('InitAccounts', 'Migrating old single token to multi-account system...');
          try {
            const newAccount = await pixiv.loginWithRefreshToken(oldRefreshToken);
            pixiv.initAccounts([newAccount], newAccount.userId);
            await accountState.persistLoginState();
            logger.info('InitAccounts', 'Old token migrated successfully.');
            return;
          } catch (migrateError) {
            logger.error('InitAccounts', `Old token migration failed: ${this.formatError(migrateError as Object)}`);
            await kvDbUtil.putData('refresh_token', '');
            return;
          }
        }
      } else if (autoLogin) {
        // 正常多账号初始化（仅当本机开启自动登录时恢复登录态）
        pixiv.initAccounts(visibleAccounts, lastActiveUserId);
        logger.info('InitAccounts', `Multi-account initialized. Count: ${visibleAccounts.length}`);
      }
    } catch (e) {
      logger.error('InitAccounts', `Account logic error: ${this.formatError(e as Object)}`);
    }
  }

  // --- 数据同步与事件 ---
  /**
   * 全局数据刷新事件处理 (核心调度中心)
   */
  private async handleFetchDataEvent() {
    logger.info('FetchDataEvent', 'Received FetchData event, reloading all data...');

    if (!pixiv.isLogin()) {
      PixState.isLoggedIn = false;
      return;
    }

    // 更新全局基础状态
    PixState.isLoggedIn = true;
    const currentUser = pixiv.getCurrentUser();
    if (currentUser) {
      PixState.currentUser = currentUser;
      PixState.currentUserDetail = null;
    }

    // 通知所有 ViewModel 重置并重新加载
    homeViewModel.resetAndLoad();
    trendVM.resetAndLoad();
    collectionVM.resetAndLoad();
    followVM.resetAndLoad();
    rankVM.fetchRanking()
    searchVM.loadData()
    // 以后有新的 ViewModel 往这里加
  }

  /**
   * 后台静默同步数据 (Token刷新、用户详情、首页数据)
   * 不阻塞 UI 渲染，已经加载主界面
   */
  private async backgroundSyncData() {
    try {
      // 后台静默刷新当前激活账号的 Token（走单飞锁，自动持久化且不抢占活跃账号）
      const activeAccount = pixiv.getActiveAccount();
      if (activeAccount?.refreshToken) {
        try {
          logger.info('BackgroundSync', 'Silently refreshing active token in background...');
          await pixiv.refreshAuthToken();
          logger.info('BackgroundSync', 'Silent refresh successful.');
        } catch (refreshError) {
          logger.warn('BackgroundSync', `Silent refresh failed: ${this.formatError(refreshError as Object)}`);
        }
      }

      // 补全用户详细信息
      const currentUser = PixState.currentUser;
      if (currentUser && !currentUser.profile_image_urls?.medium) {
        logger.warn('BackgroundSync', 'Fetching missing user detail...');
        const full = await pixiv.getUserDetail(currentUser.id);
        PixState.currentUserDetail = full;
        const email = PixState.currentUser?.mail_address;
        PixState.currentUser = full.user;
        if (email) PixState.currentUser.mail_address = email;
        pixiv.updateAccountUser(currentUser.id.toString(), PixState.currentUser);
        await accountState.persistAccounts();
      }

      // 加载主页内容 (展示骨架屏)
      if (!PixState.isTest) {
        homeViewModel.loadHomeData();
      } else {
        await homeViewModel.loadHomeData();
      }
    } catch (e) {
      logger.error('BackgroundSync', `Error: ${this.formatError(e as Object)}`);
    }
  }

  private async initAppVersion() {
    // 更新应用版本号
    const packageInfo = await bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION)
    _PixState.appVersion = packageInfo.versionName
  }

  // --- 窗口与UI管理 ---
  /**
   * 初始化窗口
   */
  async intRectWindow(windowStage: window.WindowStage, UIContext: UIContext) {
    // 设置自动记忆最后关闭的窗口大小(仅2in1设备生效)
    try {
      await windowStage.setWindowRectAutoSave(true);
      logger.info("WindowAutoSave", 'Succeeded in setting window rect auto-save')
    } catch (exception) {
      logger.error("WindowAutoSave", `Failed to set window rect auto-save. Cause code: ${exception.code} smessage: ${exception.message}`)
    }

    // 获取应用主窗口
    try {
      const windowClass: window.Window = windowStage.getMainWindowSync();

      // 获取布局避让遮挡的区域
      this.avoidManager = new AvoidanceManager(windowClass, UIContext);
      await this.avoidManager.init();
      // 注册监听器，当避让值变化时，更新UI状态
      this.avoidManager.onChangeListener(this.avoidListener);
      logger.info('WindowRect', 'Manager initialized and listener registered.');

      // 初始化窗口尺寸与断点
      this.initWindowDimensions(windowClass, UIContext);

      // 注册窗口状态监听器
      this.registerWindowListeners(windowClass, UIContext);

    } catch (error) {
      logger.error(`WindowChange`, `#intRectWindow Failed to getMainWindowSync., ${error}`)
    }
  }

  /**
   * 初始化窗口尺寸与断点计算
   */
  private initWindowDimensions(windowClass: window.Window, UIContext: UIContext) {
    try {
      let properties = windowClass.getWindowProperties()
      let rect = properties.windowRect
      let WindowHeight = UIContext.px2vp(rect.height)
      let WindowWidth = UIContext.px2vp(rect.width)
      const widthBp: WidthBreakpoint = UIContext.getWindowWidthBreakpoint()

      _PixState.window = windowClass;
      _PixState.windowWidth_px = rect.width;
      _PixState.windowHeight_px = rect.height;
      PixState.widthBp = widthBp
      PixState.windowHeight = WindowHeight
      PixState.windowWidth = WindowWidth
      logger.info('WindowRect', `窗口高度：${rect.height} px 宽度：${rect.width} px`)

      // 初始化设备窗口模式
      this.onWindowModeChange(windowClass)
    } catch (error) {
      logger.error(`WindowDimensions`, `Failed to getWindowProperties., ${error}`)
    }
  }

  /**
   * 注册窗口大小与模式变化监听
   */
  private registerWindowListeners(windowClass: window.Window, UIContext: UIContext) {
    this.mainWindow = windowClass;
    this.windowSizeChangeCb = async (data: window.Size) => {
      logger.info('WindowChange', 'Succeeded in enabling the listener for window size changes. Data: ' + JSON.stringify(data))
      let WindowWidth = UIContext.px2vp(data.width)!
      let WindowHeight = UIContext.px2vp(data.height)!

      PixState.windowHeight = WindowHeight
      PixState.windowWidth = WindowWidth
      _PixState.windowWidth_px = data.width;
      _PixState.windowHeight_px = data.height;

      this.onWidthBpChange(UIContext)
      this.onHeightBpChange(WindowHeight, WindowWidth)
    };
    windowClass.on('windowSizeChange', this.windowSizeChangeCb);

    // 窗口模式状态监听
    try {
      this.freeWindowModeChangeCb = (data: boolean) => {
        PixState.windowMode = data
        this.onWindowModeChange(windowClass)
        logger.debug(`WindowMode 当前窗口状态：${PixState.windowMode}`)
      };
      windowClass.on('freeWindowModeChange', this.freeWindowModeChangeCb);
    } catch (exception) {
      logger.error(`Failed to enable the listener for free window mode changes: ${this.formatError(exception as Object)}`);
    }
  }

  private onWidthBpChange(UIContext: UIContext) {
    const widthBp: WidthBreakpoint = UIContext.getWindowWidthBreakpoint();
    PixState.widthBp = widthBp
  }

  private onHeightBpChange(WindowHeight: number, WindowWidth: number) {
    if (WindowWidth <= 0) {
      return;
    }
    let heightBp = 0
    const WindowAspectRatio = WindowHeight / WindowWidth
    // 重写高度断点
    if (WindowAspectRatio < BREAKPOINT_RATIO_LANDSCAPE) {
      heightBp = 0
      logger.debug('Layout', `断点测试 heightBp: ${heightBp} 高宽比：${WindowAspectRatio}`)
    } else if (WindowAspectRatio >= BREAKPOINT_RATIO_LANDSCAPE && WindowAspectRatio < BREAKPOINT_RATIO_PORTRAIT) {
      heightBp = 1
      logger.debug('Layout', `断点测试 heightBp: ${heightBp} 高宽比：${WindowAspectRatio}`)
    } else if (WindowAspectRatio >= BREAKPOINT_RATIO_PORTRAIT) {
      heightBp = 2
      logger.debug('Layout', `断点测试 heightBp: ${heightBp} 高宽比：${WindowAspectRatio}`)
    }
    PixState.heightBp = heightBp
  }

  private async onWindowModeChange(windowClass: window.Window) {
    try {
      // 设置默认标题栏是否显示
      windowClass.setWindowDecorVisible(false)
      // 设置默认标题栏功能按钮是否显示
      windowClass.setWindowTitleButtonVisible(true, true, true)
      // 全屏时鼠标移动至顶部不显示标题栏和dock栏，平板自由多窗则是无法唤起状态栏
      await windowClass.setTitleAndDockHoverShown(false, false)
      try {
        if (this.isFirstStart) {
          PixState.windowMode = windowClass.isInFreeWindowMode()
          this.isFirstStart = false
        }
      } catch (exception) {
        console.error(`WindowMode Failed to change the window limits. Cause code: ${exception.code}, message: ${exception.message}`);
      }
      logger.info("WindowMode", `当前为PC窗口模式 bottom: ${PixState.bottomRectHeight} mode: ${PixState.windowMode}`)
    } catch (exception) {
      logger.error("WindowMode", `#onWindowModeChange error: ${this.formatError(exception as Object)}`)
      logger.info("WindowMode", `当前为普通窗口模式 bottom: ${PixState.bottomRectHeight} mode: ${PixState.windowMode}`)
    }
  }

}
