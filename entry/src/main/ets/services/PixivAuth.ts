import axios, { AxiosInstance } from '@ohos/axios';
import { createLogger } from '../common/utils/Logger';
import { md5String } from '../common/utils/MD5';
import { Date2UTCTimeString } from '../common/utils/TimeUtils';
import { UrlUtils } from '../common/utils/UrlUtils';
import { AccountContext, PixivAuthResponse, PixivUser } from './PixivTypes';

const logger = createLogger('PixivAuth')


/**
 * 认证服务类
 * 处理 Pixiv 的登录、Token 刷新、凭证管理 (支持多账号)
 */
export class PixivAuth {

  // 将 axios 实例设为 public，以便 PixivData 可以复用（因其携带 Authorization Header）
  public axiosInstance: AxiosInstance;

  // 多账号映射表 (userId -> context)
  private accounts: Map<string, AccountContext> = new Map();
  // 当前激活的账号 ID
  private activeUserId: string | null = null;

  // 按 userId 隔离的刷新单飞锁，防止并发刷新及多账号串台
  private refreshingPromises: Map<string, Promise<AccountContext>> = new Map();
  // 刷新成功后通知上层持久化回加密 KVStore
  private onAccountsChanged?: () => Promise<void> | void;

  /**
   * 客户端凭据列表
   * 因为 Pixiv 的官方凭据可能会失效或变动，这里配置了多组，
   * 登录时会按顺序尝试，直到成功或全部失败
   */
  private readonly CREDENTIALS = [
    {
      client_id: 'MOBrBDS8blbauoSck0ZfDbtuzpyT',
      client_secret: 'lsACyCD94FhDUtGTXi3QzcFE2uU1hqtDaKeqrdwj',
      hash_secret: '28c1fdd170a5204386cb1313c7077b34f83e4aaf4aa829ce78c231e05b0bae2c',
    },
    {
      client_id: 'KzEZED7aCQvptjY3VfNH3VSF6o54OtvB',
      client_secret: 'W9J1Y5T4V9tT7o5cC3qM8pT3zF6pC2x',
      hash_secret: '28c1fdd170a5204386cb1313c7077b34f83e4aaf4aa829ce78c231e05b0bae2c',
    }
  ];

  constructor() {
    logger.info('Initializing Auth Service...');
    this.axiosInstance = axios.create({
      baseURL: 'https://app-api.pixiv.net/',
      timeout: 30000,
    });
    logger.info('Axios instance created.');

    // 请求拦截器：动态注入当前激活账号的 Token
    this.axiosInstance.interceptors.request.use((config) => {
      const account = this.getActiveAccount();
      if (account?.accessToken) {
        config.headers.set('Authorization', `Bearer ${account.accessToken}`);
        // 隐式标记：记录这个请求是由哪个账号发出的 (防止切换账号后 401 重试串台)
        config.headers.set('X-Request-UserId', account.userId);
      }
      // 注入其他必须的固定 Header
      config.headers.set('User-Agent', 'PixivAndroidApp/5.0.234 (Android 11; Pixel 5)');
      config.headers.set('App-OS', 'android');
      config.headers.set('App-OS-Version', '11.0');
      config.headers.set('App-Version', '5.0.234');
      // 请求中文标签翻译（Pixiv 官方 translated_name 字段，用于关键词收藏/屏蔽的排序分组）
      config.headers.set('Accept-Language', 'zh-CN');
      return config;
    });

    // 响应拦截器，处理 401 自动刷新 Token
    this.axiosInstance.interceptors.response.use(
      (response) => {
        return response;
      },
      async (error) => {
        const originalRequest = error.config;
        // 1. 判断错误状态码是否为 401 (未授权)
        // 2. 判断 originalRequest 是否存在
        // 3. 判断 originalRequest._retry 标记是否存在 (防止死循环)
        if (error.response?.status === 401 && originalRequest && !originalRequest._retry) {
          originalRequest._retry = true; // 标记该请求已重试过，避免无限循环

          // 提取发起该请求的原始账号 ID（大小写兼容读取 AxiosHeaders / 普通对象）
          const requestUserId = this.readHeader(originalRequest.headers, 'X-Request-UserId') || this.activeUserId;
          const currentActiveUserId = this.activeUserId;

          // 边界防御：如果发起请求的账号已经不是当前激活账号，说明用户已经切号了，直接放弃重试
          if (!requestUserId || requestUserId !== currentActiveUserId) {
            logger.warn(`Request account ${requestUserId} switched to ${currentActiveUserId}, abort retry.`);
            return Promise.reject(error);
          }

          const targetAccount = this.accounts.get(requestUserId);
          if (!targetAccount?.refreshToken) {
            return Promise.reject(new Error('No active account to refresh'));
          }

          try {
            logger.info(`Access token expired for ${requestUserId}, refreshing via single-flight lock...`);
            await this.refreshAccountToken(requestUserId, targetAccount.refreshToken, false);

            // 等待刷新完成后二次校验：若期间用户切号，放弃重试避免串台
            if (this.activeUserId !== requestUserId) {
              logger.warn(`Account switched during refresh (${requestUserId} -> ${this.activeUserId}), abort retry.`);
              return Promise.reject(error);
            }
            logger.info('Token refreshed, retrying original request.');
            return this.axiosInstance.request(originalRequest);
          } catch (refreshError) {
            logger.error('Refresh token failed, user needs to re-login.');
            return Promise.reject(refreshError);
          }
        }
        // 如果不是 401 错误，或者是重试后依然失败，直接抛出
        return Promise.reject(error);
      }
    );
  }

  // 账号管理模块
  /**
   * 安装自定义请求适配器（直连模式用，由 EntryAbility 在启动时注入 RCP 适配器）。
   * 必须在实例创建后、首个请求发出前调用；同时更新全局 defaults，
   * 覆盖下方三个裸 axios.post 的 oauth.secure token 端点。
   */
  installAdapter(adapter: any) {
    this.axiosInstance.defaults.adapter = adapter;
    axios.defaults.adapter = adapter;
    logger.info('Custom adapter installed.');
  }

  /** 注册账号凭据变更持久化回调（401 刷新成功后写回加密 KVStore） */
  setOnAccountsChanged(callback: () => Promise<void> | void) {
    this.onAccountsChanged = callback;
  }

  private readHeader(headers: any, name: string): string | undefined {
    if (!headers) return undefined;
    if (typeof headers.get === 'function') {
      const val = headers.get(name) ?? headers.get(name.toLowerCase());
      if (val !== undefined && val !== null) return String(val);
    }
    if (headers[name] !== undefined && headers[name] !== null) {
      return String(headers[name]);
    }
    const lower = name.toLowerCase();
    for (const key of Object.keys(headers)) {
      if (key.toLowerCase() === lower && headers[key] !== undefined && headers[key] !== null) {
        return String(headers[key]);
      }
    }
    return undefined;
  }

  /**
   * 初始化账号数据 (App启动时调用)
   * @param accounts 从持久化DB读取的账号列表
   * @param activeId 上次使用的激活账号ID
   */
  initAccounts(accounts: AccountContext[], activeId?: string) {
    this.accounts.clear();
    accounts.forEach(acc => this.accounts.set(acc.userId, acc));
    if (activeId && this.accounts.has(activeId)) {
      this.activeUserId = activeId;
    } else {
      this.activeUserId = this.accounts.keys().next().value || null;
    }
    logger.info(`Accounts initialized. Count: ${this.accounts.size}, Active: ${this.activeUserId}`);
  }

  /** 清空内存中的所有账号会话（退出登录用） */
  clearAllAccounts() {
    this.accounts.clear();
    this.activeUserId = null;
    this.refreshingPromises.clear();
    logger.info('All accounts cleared from memory.');
  }

  /** 切换当前激活账号 */
  switchAccount(userId: string) {
    if (this.accounts.has(userId)) {
      this.activeUserId = userId;
      // 因为用了请求拦截器，这里不需要再改 axios defaults 了！
      logger.info(`Switched to account: ${userId}`);
    } else {
      logger.error(`Account not found: ${userId}`);
    }
  }

  /**
   * 更新指定账号的用户信息 (用于补全头像等)
   */
  updateAccountUser(userId: string, updatedUser: PixivUser) {
    const account = this.accounts.get(userId);
    if (account) {
      // 保留原有的 mail_address (如果新获取的没有)
      const mergedUser = { ...updatedUser, mail_address: updatedUser.mail_address || account.user.mail_address };
      account.user = mergedUser;
      this.accounts.set(userId, account);
    }
  }

  /**
   * 修改账户信息 (邮箱/密码)
   * @param currentPassword 当前密码 (必填)
   * @param newMailAddress 新邮箱 (可选)
   * @param newPassword 新密码 (可选)
   */
  async editAccount(currentPassword: string, newMailAddress?: string, newPassword?: string): Promise<boolean> {
    logger.info('Editing account info...');
    // 构造请求参数，过滤掉空值
    const params: Record<string, string> = {
      current_password: currentPassword,
    };
    if (newMailAddress) params.new_mail_address = newMailAddress;
    if (newPassword) params.new_password = newPassword;

    try {
      // 复用 axiosInstance，拦截器会自动注入 Bearer Token
      const response = await this.axiosInstance.post(
        '/v1/user/account/edit',
        UrlUtils.encodeQuery({   // 表单格式提交
          current_password: currentPassword,
          new_mail_address: newMailAddress,
          new_password: newPassword
        }),
        {
          headers: {
            'Content-Type': 'application/x-www-form-urlencoded',
          }
        }
      );
      logger.info('Account edit successful!');

      // 修改成功后，更新本地存储的邮箱和密码 (参考 PixEz 逻辑)
      const activeAccount = this.getActiveAccount();
      if (activeAccount) {
        if (newMailAddress) activeAccount.user.mail_address = newMailAddress;
        // TODO 本地密码一般不存明文
        this.accounts.set(activeAccount.userId, activeAccount);
      }
      return true;
    } catch (error: any) {
      logger.error('Account edit failed.', error?.response?.data || error.message);
      // 抛出错误，UI 层提示用户 (Pixiv 会返回 validation_errors)
      throw error?.response?.data?.body?.validation_errors || error;
    }
  }


  /** 获取当前所有账号列表 (给 UI 画侧滑菜单用) */
  getAllAccounts(): AccountContext[] {
    return Array.from(this.accounts.values());
  }

  /** 登出/移除特定账号 */
  removeAccount(userId: string) {
    this.accounts.delete(userId);
    if (this.activeUserId === userId) {
      // 如果删除的是当前账号，切到列表里第一个，或者置空
      this.activeUserId = this.accounts.keys().next().value || null;
    }
    logger.info(`Account removed: ${userId}`);
  }

  // 状态获取模块

  /** 获取当前激活的账号上下文 */
  getActiveAccount(): AccountContext | undefined {
    if (!this.activeUserId) return undefined;
    return this.accounts.get(this.activeUserId);
  }

  /**
   * 检查当前是否已登录且 Token 有效
   * @returns 是否已登录
   */
  isLogin(): boolean {
    const account = this.getActiveAccount();
    return !!account && account.accessToken.length > 0;
  }

  /**
   * 获取当前登录用户信息
   */
  getCurrentUser(): PixivUser | undefined {
    return this.getActiveAccount()?.user;
  }

  /**
   * 获取当前保存的 Refresh Token
   * 用于将 Token 持久化存储到本地
   */
  getCurrentRefreshToken(): string {
    return this.getActiveAccount()?.refreshToken || '';
  }

  // 登录模块
  /**
   * 使用 Web OAuth 授权码进行登录
   */
  async loginWithAuthCode(code: string, codeVerifier: string): Promise<AccountContext> {
    logger.info('Login with auth code.');
    const creds = this.CREDENTIALS[0];
    const now = new Date();
    const localTime = Date2UTCTimeString(now);
    const hashString = `${localTime}${creds.hash_secret}`;
    const clientHash = await md5String(hashString);

    const response = await this.retryRequest(() => axios.post(
      'https://oauth.secure.pixiv.net/auth/token',
      UrlUtils.encodeQuery({
        client_id: creds.client_id,
        client_secret: creds.client_secret,
        get_secure_url: '1',
        grant_type: 'authorization_code',
        code: code,
        code_verifier: codeVerifier,
        redirect_uri: 'https://app-api.pixiv.net/web/v1/users/auth/pixiv/callback',
        include_policy: true
      }),
      {
        headers: {
          'User-Agent': 'PixivAndroidApp/5.0.234 (Android 11; Pixel 5)',
          'Accept': 'application/json',
          'Content-Type': 'application/x-www-form-urlencoded',
          'X-Client-Time': localTime,
          'X-Client-Hash': clientHash,
          'App-OS': 'android',
          'App-OS-Version': '11.0',
          'App-Version': '5.0.234',
        },
      }
    ), 'Auth Code Login');

    const body: { response: PixivAuthResponse } = response.data;
    const auth = body.response;
    logger.info('Auth code login successful!');
    return this.updateAccountContext(auth.access_token, auth.refresh_token, auth.user);
  }

  /**
   * 使用 Refresh Token 进行登录（刷新会话）- 带重试机制
   * @param activate 是否将刷新后的账号设为当前激活账号（显式登录为 true，后台/401 静默刷新为 false）
   */
  async loginWithRefreshToken(refreshToken: string, activate: boolean = true): Promise<AccountContext> {
    logger.info('Login with refresh token.');
    if (!refreshToken) throw new Error('请提供 refresh token');

    const now = new Date();
    const localTime = Date2UTCTimeString(now);
    const hashString = `${localTime}${this.CREDENTIALS[0].hash_secret}`;
    const clientHash = await md5String(hashString);

    const response = await this.retryRequest(() => axios.post(
      'https://oauth.secure.pixiv.net/auth/token',
      UrlUtils.encodeQuery({
        client_id: this.CREDENTIALS[0].client_id,
        client_secret: this.CREDENTIALS[0].client_secret,
        get_secure_url: '1',
        grant_type: 'refresh_token',
        refresh_token: refreshToken,
      }),
      {
        headers: {
          'User-Agent': 'PixivAndroidApp/5.0.234 (Android 11; Pixel 5)',
          'Accept': 'application/json',
          'Content-Type': 'application/x-www-form-urlencoded',
          'X-Client-Time': localTime,
          'X-Client-Hash': clientHash,
          'App-OS': 'android',
          'App-OS-Version': '11.0',
          'App-Version': '5.0.234',
        },
      }
    ), 'Refresh Token Login');

    const body: { response: PixivAuthResponse } = response.data;
    const auth = body.response;
    logger.info('Refresh token login successful!');
    return this.updateAccountContext(auth.access_token, auth.refresh_token, auth.user, undefined, activate);
  }

  /**
   * 按 userId 隔离的单飞刷新入口（401 拦截器与后台静默刷新共用，不修改 activeUserId，刷新后触发持久化）
   */
  async refreshAccountToken(userId: string, refreshToken: string, activate: boolean = false): Promise<AccountContext> {
    const existing = this.refreshingPromises.get(userId);
    if (existing) {
      logger.info(`Token refresh already in progress for ${userId}, joining single-flight promise.`);
      return existing;
    }
    const promise = this.loginWithRefreshToken(refreshToken, activate)
      .then(async (ctx) => {
        if (this.onAccountsChanged) {
          try {
            await this.onAccountsChanged();
          } catch (persistErr) {
            logger.warn('Failed to persist refreshed token.', persistErr);
          }
        }
        return ctx;
      })
      .finally(() => {
        this.refreshingPromises.delete(userId);
      });
    this.refreshingPromises.set(userId, promise);
    return promise;
  }

  /**
   * 内部方法：更新/添加账号上下文
   * @param activate true 时设为当前激活账号；false 时仅刷新内存中的 Token 而不抢占活跃账号
   */
  private updateAccountContext(
    access: string,
    refresh: string,
    user: PixivUser,
    password?: string,
    activate: boolean = true
  ): AccountContext {
    const userId = user.id.toString();
    const prev = this.accounts.get(userId);
    const mergedUser = prev
      ? { ...user, mail_address: user.mail_address || prev.user.mail_address }
      : user;
    const context: AccountContext = {
      userId,
      accessToken: access,
      refreshToken: refresh,
      user: mergedUser,
      passWord: password ?? prev?.passWord ?? '',
      isMailAuthorized: mergedUser.mail_address?.length > 0 ? 1 : 0
    };
    this.accounts.set(userId, context);
    if (activate || !this.activeUserId) {
      this.activeUserId = userId;
    }

    logger.info(`Account context updated. userId=${userId}, active=${this.activeUserId}`);
    return context;
  }

  // 辅助模块
  /**
   * 辅助方法：延迟函数
   * @param ms 毫秒
   */
  private sleep(ms: number): Promise<void> {
    return new Promise(resolve => setTimeout(resolve, ms));
  }

  /**
   * 辅助方法：带重试机制的请求执行器
   */
  private async retryRequest<T>(
    requestFn: () => Promise<T>,
    operationName: string = 'Request',
    maxAttempts: number = 3,
    baseDelay: number = 1000
  ): Promise<T> {
    let lastError: any;
    for (let attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        return await requestFn();
      } catch (error: any) {
        lastError = error;
        const isLastAttempt = attempt === maxAttempts;

        const status = error?.response?.status;
        const isNetworkError = !error.response && error.code;

        let shouldRetry = false;
        if (isNetworkError) {
          shouldRetry = true;
        } else if (status && status >= 500) {
          shouldRetry = true;
        } else {
          shouldRetry = false;
        }

        if (!shouldRetry || isLastAttempt) {
          logger.error(`${operationName} failed finally (attempt ${attempt}/${maxAttempts}).`, error?.message || error);
          throw lastError;
        }

        const delay = baseDelay * Math.pow(2, attempt - 1);
        logger.warn(`${operationName} failed (attempt ${attempt}/${maxAttempts}), retrying in ${delay}ms...`);
        await this.sleep(delay);
      }
    }
    throw lastError;
  }

}
