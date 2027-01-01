import { rcp } from '@kit.RemoteCommunicationKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { createLogger } from '../Logger';
import { networkModeManager } from './NetworkModeManager';

const logger = createLogger('DirectDownloader')

/** 与系统下载器一致的请求头（i.pximg.net 需要 Referer 防盗链） */
const DOWNLOAD_HEADERS: Record<string, string> = {
  'Referer': 'https://www.pixiv.net/',
  'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
}

/**
 * 直连/代理下载引擎：系统下载服务 request.agent 无法自定义 DNS 也无法走应用内自定义代理，
 * 直连或代理模式下由本引擎接管下载 —— 代理优先，否则按静态 DNS 规则解析到探测胜出 IP，
 * SNI/证书仍按原域名校验。支持按 taskId 即时取消在途请求。
 */
export class DirectDownloader {
  private session: rcp.Session = rcp.createSession();
  private activeRequests: Map<string, rcp.Request> = new Map();

  /** 取消指定 taskId 对应的在途请求 */
  cancel(taskId: string): void {
    const req = this.activeRequests.get(taskId);
    if (!req) return;
    this.activeRequests.delete(taskId);
    try {
      this.session.cancel(req);
      logger.info(`cancelled direct download: ${taskId}`);
    } catch (e) {
      logger.warn(`cancel direct download failed (${taskId}): ${getErrMsg(e)}`);
    }
  }

  /**
   * 下载文件到指定路径（先落盘 .tmp 再原子重命名，避免中断残留半截损坏文件）
   * @returns 是否成功（HTTP 2xx）
   */
  async download(
    url: string,
    filePath: string,
    onProgress?: (percent: number, transferredSize?: number, totalSize?: number) => void,
    taskId?: string
  ): Promise<boolean> {
    const tmpPath = `${filePath}.tmp_${Date.now()}`;
    const request = new rcp.Request(url, 'GET');
    if (taskId) {
      this.activeRequests.set(taskId, request);
    }
    try {
      request.headers = DOWNLOAD_HEADERS;
      const requestConfiguration: rcp.Configuration = {
        transfer: { timeout: { connectMs: 15000, transferMs: 600000, inactivityMs: 30000 } },
        tracing: {
          httpEventsHandler: {
            onDownloadProgress: (totalSize: number, transferredSize: number) => {
              if (onProgress && totalSize > 0) {
                const percent = Math.min(100, Math.floor((transferredSize / totalSize) * 100));
                onProgress(percent, transferredSize, totalSize);
              }
            }
          }
        },
      };
      // 代理模式优先走代理；否则在直连模式下注入静态 DNS 规则（保留原域名 SNI 与证书校验）
      const proxyUrl = networkModeManager.proxyUrl;
      const host = hostOf(url);
      if (proxyUrl) {
        requestConfiguration.proxy = { url: proxyUrl, createTunnel: 'auto' };
      } else if (host && networkModeManager.isDirectModeForHost(host)) {
        requestConfiguration.dns = {
          dnsRules: [{ host: host, port: 443, ipAddresses: [networkModeManager.getWinnerIp(host)] }]
        };
      }
      request.configuration = requestConfiguration;
      request.destination = { kind: 'file', file: tmpPath };
      const response = await this.session.fetch(request);
      const ok = response.statusCode >= 200 && response.statusCode < 300;
      if (!ok) {
        logger.warn(`download ${url} -> http ${response.statusCode}`);
        this.safeUnlink(tmpPath);
        return false;
      }
      this.safeUnlink(filePath);
      fs.renameSync(tmpPath, filePath);
      return true;
    } catch (e) {
      this.safeUnlink(tmpPath);
      logger.error(`download failed: ${url}, ${getErrMsg(e)}`);
      return false;
    } finally {
      if (taskId) {
        this.activeRequests.delete(taskId);
      }
    }
  }

  private safeUnlink(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (_e) { /* ignore */ }
  }
}

function getErrMsg(e: Object): string {
  const err = e as Error
  return err?.message ?? String(e)
}

/** 从 URL 提取主机名（直连 DNS 规则选择用） */
function hostOf(url: string): string {
  const match = url.match(/^https?:\/\/([^/:?#]+)/);
  return match ? match[1] : '';
}

export const directDownloader = new DirectDownloader();
