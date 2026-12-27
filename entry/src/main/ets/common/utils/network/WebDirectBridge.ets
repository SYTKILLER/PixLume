import { webview } from '@kit.ArkWeb';
import { rcp } from '@kit.RemoteCommunicationKit';
import { WebNetErrorList } from '@ohos.web.netErrorList';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { createLogger } from '../Logger';
import { networkModeManager } from './NetworkModeManager';

const logger = createLogger('WebDirectBridge');

/** 桥接接管的 Pixiv 域名（仅在直连或自定义代理生效时接管，普通网络放行） */
const BRIDGE_HOSTS: string[] = [
  'app-api.pixiv.net',
  'oauth.secure.pixiv.net',
  'accounts.pixiv.net',
  'www.pixiv.net',
  'i.pximg.net',
  's.pximg.net',
  'www.pixivision.net',
];

/** 静态内容哈希资源缓存域名与单文件上限（16MB） */
const ASSET_CACHE_HOSTS: string[] = ['s.pximg.net'];
const ASSET_CACHE_MAX_BYTES = 16 * 1024 * 1024;
const BODY_CHUNK_SIZE = 65536;

/** 透传响应头排除项 */
const SKIP_RESPONSE_HEADERS: Set<string> = new Set<string>([
  'content-length',
  'transfer-encoding',
  'connection',
  'keep-alive',
]);

/** 共享 RCP 转发会话（关闭自动重定向，将 30x 交还给内核或截获 pixiv:// 回调） */
const bridgeSession: rcp.Session = rcp.createSession({
  requestConfiguration: {
    transfer: {
      autoRedirect: false,
      timeout: { connectMs: 15000, transferMs: 45000 }
    }
  }
});

let pixivSchemeCallback: ((url: string) => void) | null = null;
let webAssetRoot: string = '';
let webAssetDirReady: boolean = false;
const directCookieJar: Map<string, Map<string, string>> = new Map();

/** 注册 pixiv:// 登录重定向截获回调（防止 ArkWeb applink 16000019 白屏） */
export function setPixivSchemeCallback(callback: ((url: string) => void) | null): void {
  pixivSchemeCallback = callback;
}

/** 注入静态资源磁盘缓存根目录（EntryAbility 启动时调用） */
export function setWebAssetRoot(filesDir: string): void {
  webAssetRoot = `${filesDir}/webassets`;
  webAssetDirReady = false;
}

/** 清空桥内按域隔离的 Cookie 容器（登录页清 Cookie 时同步调用） */
export function clearDirectCookieJar(): void {
  directCookieJar.clear();
}

function extractHost(url: string): string {
  const match = url.match(/^https?:\/\/([^/:?#]+)/);
  return match ? match[1] : '';
}

function isCacheableAsset(url: string, method: string): boolean {
  if (webAssetRoot === '' || method !== 'GET') return false;
  return ASSET_CACHE_HOSTS.indexOf(extractHost(url)) >= 0;
}

function assetCacheKey(url: string): string {
  let hash = 2166136261;
  for (let i = 0; i < url.length; i++) {
    hash = (hash ^ url.charCodeAt(i)) * 16777619 % 4294967296;
  }
  const match = /\.([a-zA-Z0-9]{1,8})(?:\?|$)/.exec(url);
  const ext = match !== null ? `.${match[1].toLowerCase()}` : '.bin';
  return `${hash.toString(16)}${ext}`;
}

function mimeForUrl(url: string): string {
  const match = /\.([a-zA-Z0-9]{1,8})(?:\?|$)/.exec(url);
  const ext = match !== null ? match[1].toLowerCase() : '';
  if (ext === 'css') return 'text/css';
  if (ext === 'js' || ext === 'mjs') return 'application/javascript';
  if (ext === 'json' || ext === 'map') return 'application/json';
  if (ext === 'png') return 'image/png';
  if (ext === 'jpg' || ext === 'jpeg') return 'image/jpeg';
  if (ext === 'webp') return 'image/webp';
  if (ext === 'gif') return 'image/gif';
  if (ext === 'svg') return 'image/svg+xml';
  if (ext === 'woff2') return 'font/woff2';
  if (ext === 'woff') return 'font/woff';
  if (ext === 'ttf') return 'font/ttf';
  return 'application/octet-stream';
}

async function ensureAssetDir(): Promise<boolean> {
  if (webAssetRoot === '') return false;
  if (webAssetDirReady) return true;
  try {
    if (!await fileIo.access(webAssetRoot)) {
      await fileIo.mkdir(webAssetRoot, true);
    }
    webAssetDirReady = true;
    return true;
  } catch (e) {
    logger.warn(`ensureAssetDir failed: ${JSON.stringify(e)}`);
    return false;
  }
}

async function readCachedAsset(url: string): Promise<ArrayBuffer | null> {
  if (!await ensureAssetDir()) return null;
  const path = `${webAssetRoot}/${assetCacheKey(url)}`;
  try {
    if (!await fileIo.access(path)) return null;
    const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = await fileIo.stat(file.fd);
      const buf = new ArrayBuffer(stat.size);
      await fileIo.read(file.fd, buf);
      return buf;
    } finally {
      await fileIo.close(file);
    }
  } catch (e) {
    return null;
  }
}

function writeCachedAsset(url: string, body: ArrayBuffer): void {
  ensureAssetDir().then((ok: boolean): Promise<void> => {
    if (!ok) return Promise.resolve();
    const path = `${webAssetRoot}/${assetCacheKey(url)}`;
    return fileIo.open(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      .then((file: fileIo.File): Promise<void> => {
        return fileIo.write(file.fd, body).then(() => fileIo.close(file));
      });
  }).catch((e: BusinessError): void => {
    logger.warn(`writeCachedAsset failed: ${e.message}`);
  });
}

function storeSetCookie(requestUrl: string, cookie: string): void {
  const host = extractHost(requestUrl);
  if (!host) return;
  const segments = cookie.split(';');
  const eq = segments[0].indexOf('=');
  if (eq <= 0) return;
  const name = segments[0].substring(0, eq).trim();
  const value = segments[0].substring(eq + 1).trim();
  let domain = host;
  for (let i = 1; i < segments.length; i++) {
    const seg = segments[i].trim().toLowerCase();
    if (seg.startsWith('domain=')) {
      const d = segments[i].trim().substring('domain='.length).trim().replace(/^\./, '').toLowerCase();
      const hostLower = host.toLowerCase();
      if (hostLower === d || hostLower.endsWith('.' + d)) {
        domain = d;
      }
      break;
    }
  }
  let jar = directCookieJar.get(domain);
  if (!jar) {
    jar = new Map<string, string>();
    directCookieJar.set(domain, jar);
  }
  if (value === '' || value === 'deleted') {
    jar.delete(name);
  } else {
    jar.set(name, value);
  }
}

function buildCookieHeader(url: string): string {
  const host = extractHost(url).toLowerCase();
  if (!host) return '';
  const parts: string[] = [];
  directCookieJar.forEach((jar: Map<string, string>, domain: string) => {
    const d = domain.toLowerCase();
    if (host === d || host.endsWith('.' + d)) {
      jar.forEach((value: string, name: string) => {
        parts.push(`${name}=${value}`);
      });
    }
  });
  return parts.join('; ');
}

function getHeaderRaw(headers: Record<string, string | string[] | undefined>, name: string): string | string[] | undefined {
  const keys = Object.keys(headers);
  for (const key of keys) {
    if (key.toLowerCase() === name) {
      return headers[key];
    }
  }
  return undefined;
}

async function readRequestBody(stream: webview.WebHttpBodyStream | null): Promise<ArrayBuffer | undefined> {
  if (!stream) return undefined;
  await stream.initialize();
  const chunks: ArrayBuffer[] = [];
  let total = 0;
  while (!stream.isEof()) {
    const chunk = await stream.read(BODY_CHUNK_SIZE);
    if (chunk.byteLength === 0) break;
    chunks.push(chunk);
    total += chunk.byteLength;
  }
  if (total === 0) return undefined;
  const merged = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    merged.set(new Uint8Array(chunk), offset);
    offset += chunk.byteLength;
  }
  return merged.buffer;
}

async function forwardRequest(
  request: webview.WebSchemeHandlerRequest,
  resourceHandler: webview.WebResourceHandler
): Promise<void> {
  const url = request.getRequestUrl();
  const method = request.getRequestMethod();

  // 静态哈希资源命中磁盘缓存直接回填
  if (isCacheableAsset(url, method)) {
    const cached = await readCachedAsset(url);
    if (cached !== null) {
      const cacheResp = new webview.WebSchemeHandlerResponse();
      cacheResp.setStatus(200);
      cacheResp.setMimeType(mimeForUrl(url));
      try {
        resourceHandler.didReceiveResponse(cacheResp);
        resourceHandler.didReceiveResponseBody(cached);
        resourceHandler.didFinish();
      } catch (e) { /* handler canceled */ }
      return;
    }
  }

  const headers: Record<string, string> = {};
  for (const header of request.getHeader()) {
    headers[header.headerKey.toLowerCase()] = header.headerValue;
  }
  headers['accept-encoding'] = 'identity';
  const ownCookie = buildCookieHeader(url);
  if (ownCookie !== '') {
    headers['cookie'] = ownCookie;
  }

  let body: ArrayBuffer | undefined = undefined;
  try {
    body = await readRequestBody(request.getHttpBodyStream());
  } catch (e) {
    try {
      resourceHandler.didFail(WebNetErrorList.ERR_CONNECTION_FAILED);
    } catch (_e) { /* ignore */ }
    return;
  }

  let delivered = false;
  try {
    const host = extractHost(url);
    const reqConfig: rcp.Configuration = {
      transfer: {
        autoRedirect: false,
        timeout: { connectMs: 15000, transferMs: 45000 }
      }
    };
    const proxyUrl = networkModeManager.proxyUrl;
    if (proxyUrl) {
      reqConfig.proxy = { url: proxyUrl, createTunnel: 'auto' };
    } else if (networkModeManager.isDirectModeForHost(host)) {
      const ip = networkModeManager.getWinnerIp(host);
      if (ip) {
        reqConfig.dns = { dnsRules: [{ host: host, port: 443, ipAddresses: [ip] }] };
      }
    }

    const rcpReq = new rcp.Request(
      url,
      method.toUpperCase() as rcp.HttpMethod,
      headers as rcp.RequestHeaders,
      body,
      undefined,
      undefined,
      reqConfig
    );
    const rawResp = await bridgeSession.fetch(rcpReq);
    const respHeaders = (rawResp.headers ?? {}) as Record<string, string | string[] | undefined>;

    // 截获 302 Location: pixiv:// 登录回调
    if (rawResp.statusCode >= 300 && rawResp.statusCode < 400) {
      const locValue = getHeaderRaw(respHeaders, 'location');
      const location = (Array.isArray(locValue) ? locValue[0] : locValue) || '';
      if (location.startsWith('pixiv://') && pixivSchemeCallback) {
        logger.info(`pixiv scheme redirect intercepted: ${location}`);
        pixivSchemeCallback(location);
        resourceHandler.didFail(WebNetErrorList.ERR_ABORTED);
        return;
      }
    }

    const response = new webview.WebSchemeHandlerResponse();
    response.setStatus(rawResp.statusCode);
    for (const key of Object.keys(respHeaders)) {
      if (SKIP_RESPONSE_HEADERS.has(key.toLowerCase())) continue;
      const value = respHeaders[key];
      if (value === undefined) continue;
      if (key.toLowerCase() === 'set-cookie') {
        const cookies = Array.isArray(value) ? value : [value];
        for (const cookie of cookies) {
          storeSetCookie(url, cookie);
          try {
            webview.WebCookieManager.configCookieSync(url, cookie);
          } catch (_e) { /* ignore */ }
        }
        continue;
      }
      response.setHeaderByName(key, Array.isArray(value) ? value.join(', ') : value, true);
    }

    const ctVal = getHeaderRaw(respHeaders, 'content-type');
    const ctStr = Array.isArray(ctVal) ? ctVal[0] : ctVal;
    if (ctStr) {
      const parts = ctStr.split(';');
      response.setMimeType(parts[0].trim());
      for (const part of parts) {
        const trimmed = part.trim().toLowerCase();
        if (trimmed.startsWith('charset=')) {
          response.setEncoding(part.trim().substring('charset='.length));
          break;
        }
      }
    }

    const respBody = rawResp.body ?? new ArrayBuffer(0);
    if (rawResp.statusCode === 200 && isCacheableAsset(url, method)
      && respBody.byteLength > 0 && respBody.byteLength <= ASSET_CACHE_MAX_BYTES) {
      writeCachedAsset(url, respBody);
    }

    resourceHandler.didReceiveResponse(response);
    delivered = true;
    try {
      resourceHandler.didReceiveResponseBody(respBody);
      resourceHandler.didFinish();
    } catch (_e2) {
      // 30x 重定向交付后内核可能提前消费 handler
    }
  } catch (e) {
    logger.warn(`forwardRequest failed: ${method} ${url}: ${JSON.stringify(e)}`);
    if (!delivered) {
      try {
        resourceHandler.didFail(WebNetErrorList.ERR_CONNECTION_FAILED);
      } catch (_e3) { /* ignore */ }
    }
  }
}

/**
 * 为 WebView 安装 https 桥接处理器（WebLogin / RegisterPage / SpotlightPage 使用）
 * 仅当启用自定义代理或当前处于直连模式时接管 Pixiv 域名，普通网络放行走默认栈。
 */
export function installWebSchemeHandler(controller: webview.WebviewController): void {
  try {
    controller.clearWebSchemeHandler();
  } catch (_e) {
    // 首次安装无旧 handler
  }
  const handler = new webview.WebSchemeHandler();
  handler.onRequestStart((request: webview.WebSchemeHandlerRequest,
    resourceHandler: webview.WebResourceHandler): boolean => {
    const url = request.getRequestUrl();
    const host = extractHost(url);
    if (!host || BRIDGE_HOSTS.indexOf(host) < 0) {
      return false;
    }
    if (!networkModeManager.isProxyActive && !networkModeManager.isDirectModeForHost(host)) {
      return false;
    }
    forwardRequest(request, resourceHandler);
    return true;
  });
  try {
    controller.setWebSchemeHandler('https', handler);
    logger.info('WebDirectBridge scheme handler installed');
  } catch (e) {
    logger.error(`setWebSchemeHandler failed: ${JSON.stringify(e)}`);
  }
}
