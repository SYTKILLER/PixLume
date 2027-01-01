import { PixivAuth } from './PixivAuth';
import { PixivData } from './PixivData';
import { PixivInteraction } from './PixivInteraction';
import { createLogger } from '../common/utils/Logger';
import {
  AccountContext,
  AutoCompleteResponse,
  BookmarkTagsResponse,
  FollowDetail,
  IllustBookmarkDetail,
  IllustSeriesIllustResponse,
  IllustSeriesResponse,
  MangaWatchListResponse,
  NovelSeriesResponse,
  NovelTextResponse,
  NovelWebResponse,
  NovelWatchListResponse,
  PixivCommentsResponse,
  PixivIllust,
  PixivListResult,
  PixivNovel,
  PixivTrendingTag,
  PixivUser,
  SearchFilterOptions,
  SearchUserResult,
  SpotlightResponse,
  UgoiraMetadata,
  UserAISettingsResponse,
  UserDetailResponse,
  UserPreview,
  UserRestrictedModeResponse,
} from './PixivTypes';

const logger = createLogger('PixivService');

/**
 * 简单并发闸门（FIFO 排队）：
 * 详情页 Swiper 每滑到一页都会新建子组件并发起详情+推荐请求（cachedCount=0），
 * 快速连滑几十个作品会在短时间内打出上百个请求，容易触发服务端限流或
 * 网络栈排队拥塞，表现为详情页整页空白。此闸门限制同时在途的请求数。
 */
class RequestGate {
  private inFlight: number = 0;
  private readonly waiters: Array<() => void> = [];

  constructor(private readonly max: number) {
  }

  async acquire(): Promise<void> {
    if (this.inFlight < this.max) {
      this.inFlight++;
      return;
    }
    await new Promise<void>(resolve => this.waiters.push(resolve));
    this.inFlight++;
  }

  release(): void {
    this.inFlight--;
    const next = this.waiters.shift();
    if (next) next();
  }
}

/**
 * Pixiv 服务主入口
 * 组合了认证服务、数据服务和交互服务，对外提供统一的调用接口
 */
export class PixivService {
  private auth: PixivAuth;
  private data: PixivData;
  private interaction: PixivInteraction;

  // ===== 详情页滑动浏览：详情/推荐缓存 + 并发限制 =====
  // Swiper 的 cachedCount=0 使得回滑到看过的作品也会重建子组件并重新请求；
  // 缓存让重访秒开且不再打请求，闸门避免快速连滑时请求风暴。
  private detailCache: Map<number, PixivIllust> = new Map();
  private relatedCache: Map<string, PixivListResult> = new Map();
  private readonly detailGate = new RequestGate(3);
  private static readonly DETAIL_CACHE_MAX = 64;
  private static readonly RELATED_CACHE_MAX = 32;

  /** LRU 写入：刷新 key 位置并淘汰最旧条目 */
  private touchCache<K, V>(cache: Map<K, V>, key: K, value: V, max: number): void {
    cache.delete(key);
    cache.set(key, value);
    while (cache.size > max) {
      const oldest = cache.keys().next().value;
      if (oldest === undefined) break;
      cache.delete(oldest);
    }
  }

  constructor() {
    this.auth = new PixivAuth();
    this.data = new PixivData(this.auth);
    this.interaction = new PixivInteraction(this.auth);
  }

  // ==============================
  // 认证方法
  // ==============================

  /** 检查当前是否已登录且 Token 有效 */
  isLogin(): boolean {
    return this.auth.isLogin();
  }

  /** 安装自定义请求适配器（直连模式用，透传给底层认证服务） */
  installAdapter(adapter: any) {
    this.auth.installAdapter(adapter);
  }

  /** 使用 Web OAuth 授权码进行登录 */
  async loginWithAuthCode(code: string, codeVerifier: string): Promise<AccountContext> {
    return this.auth.loginWithAuthCode(code, codeVerifier);
  }

  /** 使用 Refresh Token 进行登录刷新会话 */
  async loginWithRefreshToken(refreshToken: string): Promise<AccountContext> {
    return this.auth.loginWithRefreshToken(refreshToken);
  }

  /** 注册账号凭据持久化回调（供 401 自动刷新后回写加密存储） */
  setOnAccountsChanged(callback: () => Promise<void> | void) {
    this.auth.setOnAccountsChanged(callback);
  }

  /** 清空详情与推荐内存缓存（切换/移除账号时防止收藏态与 R-18 策略串号） */
  clearCaches() {
    this.detailCache.clear();
    this.relatedCache.clear();
  }

  /** 刷新当前激活账号的 Access Token（走单飞锁且不覆写活跃账号） */
  async refreshAuthToken(): Promise<AccountContext> {
    const active = this.auth.getActiveAccount();
    if (!active?.refreshToken) {
      throw new Error('No active account to refresh');
    }
    return this.auth.refreshAccountToken(active.userId, active.refreshToken, false);
  }

  /** 加载并激活指定的 Refresh Token */
  async loadRefreshToken(refreshToken: string): Promise<void> {
    await this.auth.loginWithRefreshToken(refreshToken);
  }

  /** 修改账户信息 (邮箱/密码) */
  async editAccount(currentPassword: string, newMailAddress?: string, newPassword?: string): Promise<boolean> {
    return this.auth.editAccount(currentPassword, newMailAddress, newPassword);
  }

  /** 获取当前保存的 Refresh Token */
  getCurrentRefreshToken(): string {
    return this.auth.getCurrentRefreshToken();
  }

  /** 获取当前登录用户信息 */
  getCurrentUser(): PixivUser {
    return this.auth.getCurrentUser();
  }

  // ==============================
  // 多账号管理方法
  // ==============================

  /** 获取当前所有账号列表 */
  getAllAccounts(): AccountContext[] {
    return this.auth.getAllAccounts();
  }

  /** 更新指定账号的用户信息 */
  updateAccountUser(userId: string, updatedUser: PixivUser) {
    return this.auth.updateAccountUser(userId, updatedUser);
  }

  /** 切换当前激活账号 */
  switchAccount(userId: string) {
    this.auth.switchAccount(userId);
    this.clearCaches();
  }

  /** 登出并移除特定账号 */
  removeAccount(userId: string) {
    this.auth.removeAccount(userId);
    this.clearCaches();
  }

  /** 清空所有内存账号会话与缓存（退出登录用） */
  clearAllAccounts() {
    this.auth.clearAllAccounts();
    this.clearCaches();
  }

  /** 初始化账号数据 App启动时调用 */
  initAccounts(accounts: AccountContext[], activeId?: string) {
    this.auth.initAccounts(accounts, activeId);
    this.clearCaches();
  }

  /** 获取当前激活的账号上下文 */
  getActiveAccount(): AccountContext | undefined {
    return this.auth.getActiveAccount();
  }

  // ==============================
  // 插画模块
  // ==============================

  /** 搜索插画 */
  async searchIllust(word: string, nextUrl?: string, options?: SearchFilterOptions): Promise<PixivListResult> {
    return this.data.searchIllust(word, nextUrl, options);
  }

  /** 获取搜索热门预览 */
  async getPopularPreview(keyword: string): Promise<PixivListResult> {
    return this.data.getPopularPreview(keyword);
  }

  /** 获取排行榜 */
  async getRanking(mode: string = 'day', date?: string, nextUrl?: string): Promise<PixivListResult> {
    return this.data.getRanking(mode, date, nextUrl);
  }

  /** 获取个性化推荐 */
  async getRecommended(includeRanking: boolean = true, nextUrl?: string): Promise<PixivListResult> {
    return this.data.getRecommended(includeRanking, nextUrl);
  }

  /** 获取漫画推荐 */
  async getMangaRecommended(nextUrl?: string): Promise<PixivListResult> {
    return this.data.getMangaRecommended(nextUrl);
  }

  /** 获取作品详情（带缓存：Swiper 回滑高频重访，命中缓存不重复请求） */
  async getIllustDetail(illust_id: number): Promise<PixivIllust> {
    const hit = this.detailCache.get(illust_id);
    if (hit) {
      logger.debug(`[DetailCache] hit ${illust_id}`);
      return hit;
    }
    await this.detailGate.acquire();
    try {
      // 排队期间可能已被并发请求填入缓存
      const hitAgain = this.detailCache.get(illust_id);
      if (hitAgain) return hitAgain;
      const illust = await this.data.getIllustDetail(illust_id);
      if (illust) {
        this.touchCache(this.detailCache, illust_id, illust, PixivService.DETAIL_CACHE_MAX);
      }
      return illust;
    } finally {
      this.detailGate.release();
    }
  }

  /** 获取相关推荐作品（带缓存，key 区分首页请求与翻页 URL） */
  async getRelatedIllusts(illust_id: number, nextUrl?: string): Promise<PixivListResult> {
    const cacheKey = nextUrl || `first:${illust_id}`;
    const hit = this.relatedCache.get(cacheKey);
    if (hit) {
      logger.debug(`[RelatedCache] hit ${cacheKey}`);
      return hit;
    }
    await this.detailGate.acquire();
    try {
      const hitAgain = this.relatedCache.get(cacheKey);
      if (hitAgain) return hitAgain;
      const data = await this.data.getRelatedIllusts(illust_id, nextUrl);
      // 空结果不写缓存：pixiv 对刚发布的作品暂不返回相关推荐，
      // 缓存空结果会让本会话内即使服务端稍后生成了推荐也不再重取
      if ((data.illusts || []).length > 0) {
        this.touchCache(this.relatedCache, cacheKey, data, PixivService.RELATED_CACHE_MAX);
      }
      return data;
    } finally {
      this.detailGate.release();
    }
  }

  /** 获取关注用户的新作品 (即"动态"页) */
  async getFollowingIllusts(restrict: 'public' | 'private' = 'public', nextUrl?: string): Promise<PixivListResult> {
    return this.data.getFollowIllusts(restrict, nextUrl);
  }

  /**
   * 获取动图元数据
   */
  async getUgoiraMetadata(illust_id: number): Promise<UgoiraMetadata> {
    return this.data.getUgoiraMetadata(illust_id);
  }

  /**
   * 获取收藏详情含系统推荐标签
   */
  async getIllustBookmarkDetail(illust_id: number): Promise<IllustBookmarkDetail> {
    return this.data.getIllustBookmarkDetail(illust_id);
  }

  /** 获取新手引导插画 */
  async walkthroughIllusts(): Promise<PixivListResult> {
    return this.data.walkthroughIllusts();
  }

  /**
   * 插画热门标签
   */
  async getIllustTrendTags(): Promise<PixivTrendingTag[]> {
    return this.data.getIllustTrendTags();
  }

  /**
   * 插画系列
   */
  async illustSeries(illustSeriesId: number, nextUrl?: string): Promise<IllustSeriesResponse> {
    return this.data.illustSeries(illustSeriesId, nextUrl);
  }

  /**
   * 插画系列中的插画
   */
  async illustSeriesIllust(illustId: number, nextUrl?: string): Promise<IllustSeriesIllustResponse> {
    return this.data.illustSeriesIllust(illustId, nextUrl);
  }

  // ==============================
  // 小说模块
  // ==============================

  /** 搜索小说 */
  async searchNovel(word: string, nextUrl?: string, options?: SearchFilterOptions): Promise<PixivListResult> {
    return this.data.searchNovel(word, nextUrl, options);
  }

  /** 获取小说排行榜 */
  async getNovelRanking(mode: string, date?: string, nextUrl?: string): Promise<PixivListResult> {
    return this.data.getNovelRanking(mode, date, nextUrl);
  }

  /** 获取小说推荐 */
  async getNovelRecommended(nextUrl?: string): Promise<PixivListResult> {
    return this.data.getNovelRecommended(nextUrl);
  }

  /** 获取关注用户的小说动态 */
  async getNovelFollow(restrict: string, nextUrl?: string): Promise<PixivListResult> {
    return this.data.getNovelFollow(restrict, nextUrl);
  }

  /** 获取小说详情 */
  async getNovelDetail(novel_id: number): Promise<PixivNovel> {
    return this.data.getNovelDetail(novel_id);
  }

  /** 获取小说纯文本正文 已废弃 */
  async getNovelText(novel_id: number): Promise<NovelTextResponse> {
    return this.data.getNovelText(novel_id);
  }

  /**
   * WebView 小说（HTML web返回值版，含插图、系列导航等）
   */
  async webviewNovel(novel_id: number): Promise<NovelWebResponse> {
    return this.data.webviewNovel(novel_id);
  }

  /**
   * WebView 小说（HTML 富文本版）
   */
  async webviewNovelHtml(novel_id: number): Promise<string> {
    return this.data.webviewNovelHtml(novel_id);
  }

  /** 获取用户的小说列表 */
  async getUserNovels(userId: number, nextUrl?: string): Promise<PixivListResult> {
    return this.data.getUserNovels(userId, nextUrl);
  }

  /**
   * 获取小说热门标签
   */
  async getNovelTrendTags(): Promise<PixivTrendingTag[]> {
    return this.data.getNovelTrendTags();
  }

  /** 获取小说评论 */
  async getNovelComments(novel_id: number, nextUrl?: string): Promise<PixivCommentsResponse> {
    return this.data.getNovelComments(novel_id, nextUrl);
  }

  /** 获取小说评论回复 */
  async getNovelCommentsReplies(comment_id: number, nextUrl?: string): Promise<PixivCommentsResponse> {
    return this.data.getNovelCommentsReplies(comment_id, nextUrl);
  }

  /**
   * 获取小说系列详情
   */
  async novelSeries(series_id: number, nextUrl?: string): Promise<NovelSeriesResponse> {
    return this.data.novelSeries(series_id, nextUrl);
  }

  /**
   * 获取小说关注列表
   */
  async watchListNovel(nextUrl?: string): Promise<NovelWatchListResponse> {
    return this.data.watchListNovel(nextUrl);
  }

  /**
   * 获取漫画关注列表
   */
  async watchListManga(nextUrl?: string): Promise<MangaWatchListResponse> {
    return this.data.watchListManga(nextUrl);
  }

  // ==============================
  // 用户模块
  // ==============================

  /** 搜索用户 */
  async searchUser(word: string, nextUrl?: string): Promise<SearchUserResult> {
    return this.data.searchUser(word, nextUrl);
  }

  /** 获取推荐用户 */
  async getUserRecommended(nextUrl?: string): Promise<SearchUserResult> {
    return this.data.getUserRecommended(nextUrl);
  }

  /** 获取用户详细信息 */
  async getUserDetail(userId: number): Promise<UserDetailResponse> {
    return this.data.getUserDetail(userId);
  }

  /** 获取用户的作品列表 */
  async getUserIllusts(userId: number, type: 'illust' | 'manga' = 'illust', nextUrl?: string): Promise<PixivListResult> {
    return this.data.getUserIllusts(userId, type, nextUrl);
  }

  /** 获取用户的收藏列表 */
  async getUserBookmarks(userId: number, restrict: 'public' | 'private' = 'public', tag?: string, maxBookmarkId?: number, nextUrl?: string): Promise<PixivListResult> {
    return this.data.getUserBookmarks(userId, restrict, tag, maxBookmarkId, nextUrl);
  }

  /** 获取用户收藏的小说 */
  async getUserBookmarkNovel(userId: number, restrict: string, nextUrl?: string): Promise<PixivListResult> {
    return this.data.getUserBookmarkNovel(userId, restrict, nextUrl);
  }

  /**
   * 获取用户插画收藏标签
   */
  async getUserBookmarkTagsIllust(userId: number, restrict: string = 'public'): Promise<BookmarkTagsResponse> {
    return this.data.getUserBookmarkTagsIllust(userId, restrict);
  }

  /** 获取关注的用户列表 */
  async getUserFollowing(userId: number, restrict: 'public' | 'private' = 'public', nextUrl?: string): Promise<SearchUserResult> {
    return this.data.getUserFollowing(userId, restrict, nextUrl);
  }

  /** 获取粉丝列表 */
  async getFollowUser(userId: number, restrict: 'public' | 'private' = 'public', nextUrl?: string): Promise<SearchUserResult> {
    return this.data.getFollowUser(userId, restrict, nextUrl);
  }

  /**
   * 获取与指定用户的关系详情
   */
  async getUserFollowDetail(userId: number): Promise<FollowDetail> {
    return this.data.getUserFollowDetail(userId);
  }

  /** 同步获取当前用户关注的所有用户 */
  async syncFollowingStatus(userId: number, restrict: 'public' | 'private' = 'public'): Promise<UserPreview[]> {
    return this.data.getFollowings(userId, restrict);
  }

  /**
   * 获取用户 AI 显示设置
   */
  async getUserAISettings(): Promise<UserAISettingsResponse> {
    return this.data.getUserAISettings();
  }

  /**
   * 获取用户受限模式设置
   */
  async getUserRestrictedModeSettings(): Promise<UserRestrictedModeResponse> {
    return this.data.getUserRestrictedModeSettings();
  }

  // ==============================
  // 评论模块
  // ==============================

  /** 获取插画评论 */
  async getIllustComments(illust_id: number, nextUrl?: string): Promise<PixivCommentsResponse> {
    return this.data.getIllustComments(illust_id, nextUrl);
  }

  /** 获取插画评论回复 */
  async getIllustCommentReplies(comment_id: number, nextUrl?: string): Promise<PixivCommentsResponse> {
    return this.data.getIllustCommentReplies(comment_id, nextUrl);
  }

  // ==============================
  // 其他与发现
  // ==============================

  /**
   * 获取热门标签
   */
  async getTrendingTags(): Promise<PixivTrendingTag[]> {
    return this.data.getTrendingTags();
  }

  /** 获取 Pixiv 亮点或专题文章列表 */
  async getSpotlight(category: string = 'all', nextUrl?: string): Promise<SpotlightResponse> {
    return this.data.getSpotlight(category, nextUrl);
  }

  /**
   * 搜索自动补全
   */
  async getSearchAutocomplete(word: string): Promise<AutoCompleteResponse> {
    return this.data.getSearchAutocomplete(word);
  }

  // ==============================
  // 用户交互 — 关注模块
  // ==============================

  /** 关注用户 */
  async followUser(userId: number, restrict: 'public' | 'private' = 'public'): Promise<void> {
    return this.interaction.followUser(userId, restrict);
  }

  /**
   * 取消关注用户
   */
  async unfollowUser(userId: number): Promise<void> {
    return this.interaction.unfollowUser(userId);
  }

  // ==============================
  // 用户交互 — 插画收藏模块
  // ==============================

  /** 收藏插画 */
  async addBookmark(illust_id: number, restrict: 'public' | 'private' = 'public', tags: string[] = []): Promise<void> {
    await this.interaction.addBookmark(illust_id, restrict, tags);
    // 同步缓存与在用详情对象的收藏态，避免命中缓存的重访页显示过期状态
    const cached = this.detailCache.get(illust_id);
    if (cached) cached.is_bookmarked = true;
  }

  /** 取消收藏插画 */
  async deleteBookmark(illust_id: number): Promise<void> {
    await this.interaction.deleteBookmark(illust_id);
    const cached = this.detailCache.get(illust_id);
    if (cached) cached.is_bookmarked = false;
  }

  // ==============================
  // 用户交互 — 小说收藏模块
  // ==============================

  /** 收藏小说 */
  async addNovelBookmark(novel_id: number, restrict: 'public' | 'private' = 'public', tags: string[] = []): Promise<void> {
    return this.interaction.addNovelBookmark(novel_id, restrict, tags);
  }

  /** 取消收藏小说 */
  async deleteNovelBookmark(novel_id: number): Promise<void> {
    return this.interaction.deleteNovelBookmark(novel_id);
  }

  // ==============================
  // 用户交互 — 小说正在看列表模块
  // ==============================

  /**
   * 添加小说系列到正在看列表
   */
  async watchListNovelAdd(seriesId: string): Promise<void> {
    return this.interaction.watchListNovelAdd(seriesId);
  }

  /**
   * 从正在看列表移除小说系列
   */
  async watchListNovelDelete(seriesId: string): Promise<void> {
    return this.interaction.watchListNovelDelete(seriesId);
  }

  // ==============================
  // 用户交互 — 漫画正在看列表模块
  // ==============================

  /**
   * 添加漫画系列到正在看列表
   */
  async watchListMangaAdd(seriesId: number): Promise<void> {
    return this.interaction.watchListMangaAdd(seriesId);
  }

  /**
   * 从正在看列表移除漫画系列
   */
  async watchListMangaDelete(seriesId: number): Promise<void> {
    return this.interaction.watchListMangaDelete(seriesId);
  }

  // ==============================
  // 用户交互 — 评论 (插画与小说)
  // ==============================

  /** 获取评论 (合并版) */
  async getComments(type: 'illust' | 'novel', id: number, nextUrl?: string): Promise<PixivCommentsResponse> {
    return type === 'illust' ? this.getIllustComments(id, nextUrl) : this.getNovelComments(id, nextUrl);
  }

  /** 获取评论回复 (合并版) */
  async getCommentReplies(type: 'illust' | 'novel', comment_id: number, nextUrl?: string): Promise<PixivCommentsResponse> {
    return type === 'illust' ? this.getIllustCommentReplies(comment_id, nextUrl) : this.getNovelCommentsReplies(comment_id, nextUrl);
  }

  /** 发表评论 (合并版) */
  async addComment(type: 'illust' | 'novel', id: number, comment: string, parent_comment_id?: number): Promise<void> {
    return type === 'illust' ? this.addIllustComment(id, comment, parent_comment_id) : this.addNovelComment(id, comment, parent_comment_id);
  }

  /** 删除评论 (合并版) */
  async deleteComment(type: 'illust' | 'novel', comment_id: number): Promise<void> {
    return type === 'illust' ? this.deleteIllustComment(comment_id) : this.deleteNovelComment(comment_id);
  }

  // ==============================
  // 用户交互 — 插画评论模块
  // ==============================

  /** 发表插画评论 */
  async addIllustComment(illust_id: number, comment: string, parent_comment_id?: number): Promise<void> {
    return this.interaction.addIllustComment(illust_id, comment, parent_comment_id);
  }

  /** 删除插画评论 */
  async deleteIllustComment(comment_id: number): Promise<void> {
    return this.interaction.deleteIllustComment(comment_id);
  }

  // ==============================
  // 用户交互 — 小说评论模块
  // ==============================

  /** 发表小说评论 */
  async addNovelComment(novel_id: number, comment: string, parent_comment_id?: number): Promise<void> {
    return this.interaction.addNovelComment(novel_id, comment, parent_comment_id);
  }

  /** 删除小说评论 */
  async deleteNovelComment(comment_id: number): Promise<void> {
    return this.interaction.deleteNovelComment(comment_id);
  }

  // ==============================
  // 用户交互 — 用户设置模块
  // ==============================

  /** 设置 AI 作品显示偏好 */
  async postUserAIShowSettings(show: boolean): Promise<void> {
    return this.interaction.postUserAIShowSettings(show);
  }

  /** 设置受限模式 */
  async postUserRestrictedModeSettings(isRestrictedModeEnabled: boolean): Promise<void> {
    return this.interaction.postUserRestrictedModeSettings(isRestrictedModeEnabled);
  }

}

export const pixiv: PixivService = new PixivService();
