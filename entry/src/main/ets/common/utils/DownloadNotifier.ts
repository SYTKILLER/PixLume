import { notificationManager } from '@kit.NotificationKit';
import { common } from '@kit.AbilityKit';
import { createLogger } from './Logger';

const logger = createLogger('DownloadNotifier');

/** 下载通知 ID 基数（避开应用内其他通知 ID 空间） */
const NOTIFY_ID_BASE = 1000;
/** 进度通知最小发布间隔（ms），节流避免频繁刷新通知服务 */
const PROGRESS_THROTTLE_MS = 800;

interface SpeedSample {
  bytes: number;
  at: number;
  speed: number;
}

function formatBytes(bytes: number): string {
  if (bytes < 1024) {
    return `${bytes}B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)}KB`;
  }
  if (bytes < 1024 * 1024 * 1024) {
    return `${(bytes / 1024 / 1024).toFixed(2)}MB`;
  }
  return `${(bytes / 1024 / 1024 / 1024).toFixed(2)}GB`;
}

/** task_id -> 稳定通知 ID 偏移（djb2 哈希） */
function stableIdHash(taskId: string): number {
  let hash = 5381;
  for (let i = 0; i < taskId.length; i++) {
    hash = ((hash << 5) + hash + taskId.charCodeAt(i)) | 0;
  }
  return Math.abs(hash) % 900000;
}

/**
 * 直连/动图下载进度通知器（基于 NotificationKit downloadTemplate）：
 * - 按百分比去重 + 800ms 时间节流 + EMA 速度平滑
 * - 按任务串行入队发布，防止进度/终态乱序覆盖
 * - 首次发布前探测通知开关，未授权弹一次系统授权弹窗，拒绝则静默降级
 */
class DownloadNotifier {
  private notifyIds: Map<string, number> = new Map();
  private lastProgress: Map<string, number> = new Map();
  private lastPublishAt: Map<string, number> = new Map();
  private speedSamples: Map<string, SpeedSample> = new Map();
  private chains: Map<string, Promise<void>> = new Map();
  private finalized: Set<string> = new Set();
  private authorized: boolean | null = null;
  private requesting: boolean = false;

  async ensureAuthorized(context: common.UIAbilityContext): Promise<boolean> {
    if (this.authorized !== null) return this.authorized;
    if (this.requesting) return false;
    this.requesting = true;
    try {
      this.authorized = await notificationManager.isNotificationEnabled();
      if (!this.authorized) {
        await notificationManager.requestEnableNotification(context);
        this.authorized = true;
        logger.info('notification authorized via dialog');
      }
    } catch (e) {
      this.authorized = false;
      logger.warn(`notification not enabled: ${JSON.stringify(e)}`);
    } finally {
      this.requesting = false;
    }
    return this.authorized;
  }

  private getNotifyId(taskId: string): number {
    const existing = this.notifyIds.get(taskId);
    if (existing !== undefined) return existing;
    const id = NOTIFY_ID_BASE + stableIdHash(taskId);
    this.notifyIds.set(taskId, id);
    return id;
  }

  /** 任务重启前重置状态，解除收尾守卫 */
  reset(taskId: string): void {
    this.finalized.delete(taskId);
    this.lastProgress.delete(taskId);
    this.lastPublishAt.delete(taskId);
    this.speedSamples.delete(taskId);
  }

  private enqueue(taskId: string, job: () => Promise<void>): void {
    const prev = this.chains.get(taskId);
    const next = prev ? prev.then(job) : job();
    this.chains.set(taskId, next);
  }

  private isRevoked(taskId: string): boolean {
    return this.notifyIds.get(taskId) === undefined;
  }

  async notifyProgress(
    context: common.UIAbilityContext,
    taskId: string,
    fileName: string,
    receivedBytes: number,
    totalBytes: number,
    progress: number
  ): Promise<void> {
    if (this.finalized.has(taskId)) return;
    const last = this.lastProgress.get(taskId);
    if (last !== undefined && last === progress && progress !== 0) return;
    const lastAt = this.lastPublishAt.get(taskId);
    if (progress !== 0 && lastAt !== undefined && Date.now() - lastAt < PROGRESS_THROTTLE_MS) return;
    if (!(await this.ensureAuthorized(context))) return;
    const id = this.getNotifyId(taskId);

    const now = Date.now();
    let speedBps = 0;
    const sample = this.speedSamples.get(taskId);
    if (progress !== 0 && sample && receivedBytes > sample.bytes) {
      if (sample.bytes > 0) {
        const elapsed = now - sample.at;
        if (elapsed > 0) {
          const instant = (receivedBytes - sample.bytes) * 1000 / elapsed;
          speedBps = sample.speed > 0 ? Math.round(sample.speed * 0.4 + instant * 0.6) : Math.round(instant);
        } else {
          speedBps = sample.speed;
        }
      }
    }
    this.speedSamples.set(taskId, { bytes: receivedBytes, at: now, speed: speedBps });

    let subtitle: string;
    if (totalBytes > 0) {
      subtitle = speedBps > 0
        ? `${formatBytes(speedBps)}/s ${formatBytes(receivedBytes)}/${formatBytes(totalBytes)}`
        : `${formatBytes(receivedBytes)}/${formatBytes(totalBytes)}`;
    } else if (receivedBytes > 0) {
      subtitle = speedBps > 0
        ? `${formatBytes(speedBps)}/s ${formatBytes(receivedBytes)}`
        : formatBytes(receivedBytes);
    } else {
      subtitle = `${progress}%`;
    }

    const templateData: Record<string, Object> = {
      title: fileName,
      fileName: subtitle,
      progressValue: progress
    };
    const request: notificationManager.NotificationRequest = {
      id: id,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: fileName,
          text: '下载中',
          additionalText: `${progress}%`
        }
      },
      template: {
        name: 'downloadTemplate',
        data: templateData
      }
    };
    this.enqueue(taskId, async (): Promise<void> => {
      if (this.isRevoked(taskId) || this.finalized.has(taskId)) return;
      try {
        await notificationManager.publish(request);
        this.lastProgress.set(taskId, progress);
        this.lastPublishAt.set(taskId, Date.now());
      } catch (e) {
        logger.warn(`publish progress notification failed: ${taskId}, ${JSON.stringify(e)}`);
      }
    });
  }

  async notifyFinished(
    context: common.UIAbilityContext,
    taskId: string,
    fileName: string,
    success: boolean
  ): Promise<void> {
    this.finalized.add(taskId);
    this.lastProgress.delete(taskId);
    this.lastPublishAt.delete(taskId);
    this.speedSamples.delete(taskId);
    if (!(await this.ensureAuthorized(context))) return;
    const id = this.getNotifyId(taskId);
    const titleText = success ? '下载完成' : fileName;
    const templateData: Record<string, Object> = {
      title: titleText,
      fileName: fileName,
      progressValue: success ? 100 : 0
    };
    const request: notificationManager.NotificationRequest = {
      id: id,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: titleText,
          text: success ? '下载完成' : '下载失败',
          additionalText: success ? fileName : 'PixLume'
        }
      },
      template: {
        name: 'downloadTemplate',
        data: templateData
      }
    };
    this.enqueue(taskId, async (): Promise<void> => {
      if (this.isRevoked(taskId)) return;
      try {
        await notificationManager.publish(request);
      } catch (e) {
        logger.warn(`publish finished notification failed: ${taskId}, ${JSON.stringify(e)}`);
      }
    });
  }

  async cancel(taskId: string): Promise<void> {
    const id = this.notifyIds.get(taskId);
    this.notifyIds.delete(taskId);
    this.lastProgress.delete(taskId);
    this.lastPublishAt.delete(taskId);
    this.speedSamples.delete(taskId);
    this.finalized.delete(taskId);
    this.chains.delete(taskId);
    if (id === undefined) return;
    try {
      await notificationManager.cancel(id);
    } catch (e) {
      logger.warn(`cancel notification failed: ${taskId}, ${JSON.stringify(e)}`);
    }
  }
}

export const downloadNotifier = new DownloadNotifier();
