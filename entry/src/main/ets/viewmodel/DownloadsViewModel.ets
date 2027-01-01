import { request } from "@kit.BasicServicesKit";
import { common } from '@kit.AbilityKit';
import { fileUri, fileIo as fs, picker } from "@kit.CoreFileKit";
import { image } from "@kit.ImageKit";
import { getDownloadRecordTable, DownloadRecordTable } from "../common/utils/database/impl/DownloadRecordTable";
import DownloadRecordInfo from "../common/entity/DownloadRecordInfo";
import { PixivIllust, PixivNovel } from "../services/PixivTypes";
import { pixiv } from "../services/PixivService";
import { createLogger } from "../common/utils/Logger";
import { photoAccessHelper } from "@kit.MediaLibraryKit";
import { toastUtil } from "../common/utils/ToastUtils";
import { appSettings } from "../common/entity/SettingsModel";
import { networkModeManager } from "../common/utils/network/NetworkModeManager";
import { directDownloader } from "../common/utils/network/DirectDownloader";
import { ensureUgoiraFrames, ensureUgoiraZipPath, clearUgoiraFrames, UgoiraFrames, UgoiraSize } from "../common/utils/UgoiraCache";
import { downloadNotifier } from "../common/utils/DownloadNotifier";
import { _PixState } from "../entryability/AppState";
import { extractRawNovelBody } from "../services/NovelExportService";
import { util } from "@kit.ArkTS";

const logger = createLogger('DownloadsViewModel')

/** 批量插画入队结果 */
export interface IllustBatchResult {
  added: number;
  skipped: number;
}

/** 批量小说下载结果 */
export type NovelBatchResult = 'added' | 'skipped' | 'failed';

/** 保存到系统相册的文件条目 */
interface GallerySaveItem {
  filePath: string;
  title: string;
}

/** 转码解码阶段的总内存预算（字节，RGBA 4B/px）：帧数 × 分辨率超出时等比缩小解码尺寸 */
const UGOIRA_DECODE_BUDGET_BYTES = 256 * 1024 * 1024;

@ObservedV2
export class DownloadsViewModel {

  @Trace selectedIds: Set<string> = new Set()

  @Trace displayList: DownloadRecordInfo[] = []
  @Trace tasks: DownloadRecordInfo[] = []
  @Trace sandboxExistsMap: Map<string, boolean> = new Map()

  @Trace isEditMode: boolean = false
  @Trace currentPage: number = 0

  private downloadDir = ""
  private context: common.Context | null = null
  // 正在批量保存的作品 id，防止回调连续到达时重复弹窗
  private savingIllustIds: Set<number> = new Set()
  // 直连/代理引擎：进行中的任务 id（与系统/动图任务统一计入并发上限）
  private activeDirectTaskIds: Set<string> = new Set()
  // 直连/代理引擎：待派发的任务队列（并发有空位时按序启动）
  private pendingDirectTasks: DownloadRecordInfo[] = []
  // 动图转码管线：进行中/待派发（与直连、系统任务统一计入并发上限）
  private activeUgoiraTaskIds: Set<string> = new Set()
  private pendingUgoiraTasks: DownloadRecordInfo[] = []
  // 已删除/取消的任务 id 集合，防止在途下载或动图转码结束后重新落盘或弹窗保存
  private cancelledTaskIds: Set<string> = new Set()
  // 调度互斥锁：避免并发查询 request.agent.search 读到旧计数而超限派发
  private isScheduling: boolean = false
  private reschedulePending: boolean = false
  // 单调递增任务序号，杜绝同毫秒 task_id 冲突
  private taskSeq: number = 0

  // 公共请求头
  private readonly PIXIV_HEADERS: Record<string, string> = {
    "Referer": "https://www.pixiv.net/",
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
  };

  /** 初始化下载目录 */
  async initDownLoad(context: common.Context) {
    this.context = context
    try {
      this.downloadDir = `${context.filesDir}/Pixiv/Pictures`;
      if (!fs.accessSync(this.downloadDir)) fs.mkdirSync(this.downloadDir);
    } catch (e) {
      logger.error("initDownLoad Error:", e)
    }
  }

  // 监听页码和总任务列表的变化，自动刷新显示列表
  @Monitor('currentPage', 'tasks')
  onDataChanged() {
    this.refreshDisplayList();
  }

  /** 切换编辑模式 */
  toggleEditMode() {
    this.isEditMode = !this.isEditMode;
    this.selectedIds.clear();
  }

  /** 切换选中状态 */
  toggleSelect(task_id: string) {
    if (this.selectedIds.has(task_id)) {
      this.selectedIds.delete(task_id);
    } else {
      this.selectedIds.add(task_id);
    }
  }

  /** 切换缩略图显示 */
  toggleThumbnail() {
    appSettings.show_thumbnail = !appSettings.show_thumbnail;
  }

  /** 判断是否选中 */
  isSelected(task_id: string): boolean {
    return this.selectedIds.has(task_id); // O(1) 复杂度
  }

  /** 全选当前页面 */
  selectAllVisible() {
    this.selectedIds.clear();
    this.displayList.forEach(task => this.selectedIds.add(task.task_id));
  }

  /** 取消全选 */
  deselectAll() {
    this.selectedIds.clear();
  }

  /** 获取选中数量 */
  getSelectedCount(): number {
    return this.selectedIds.size;
  }

  editDelete() {
    // 筛选出当前选中的任务对象数组
    const selectedTasks = this.tasks.filter(t => this.selectedIds.has(t.task_id));
    const count = selectedTasks.length;
    // 根据数量动态生成提示文案
    let message = '';
    if (count === 1) {
      // 只选了一个：显示具体作品名
      const title = selectedTasks[0].title || '未知作品';
      message = `确定要删除「${title}」吗？此操作不可恢复。`;
    } else if (count > 1) {
      // 选了多个：显示数量
      message = `确定要删除选中的 ${count} 个任务吗？此操作不可恢复。`;
    }

    // 召唤弹窗
    if (message) {
      toastUtil.showAlertDialog({
        title: '确认删除',
        message: message,
        alignment: DialogAlignment.Center,
        primaryButton: {
          value: '删除',
          fontColor: Color.Red,
          action: async () => {
            await this.batchRemoveSelectedTasks();
          }
        },
        secondaryButton: {
          value: '取消',
          action: () => {}
        }
      })
    }
  }

  /** 多选后批量删除 */
  async batchRemoveSelectedTasks() {
    if (this.selectedIds.size === 0) return;
    // 获取待删除 ID
    const idsToDelete = Array.from(this.selectedIds);
    // 调用底层删除
    await this.batchDeleteTasksByIds(idsToDelete);
    // 清空勾选、退出编辑模式
    this.toggleEditMode();
  }

  async getFileUri(filePath: string | undefined): Promise<string> {
    return filePath ? fileUri.getUriFromPath(filePath) : '';
  }

  /** 刷新当前展示的列表数据 */
  refreshDisplayList() {
    const statusList: (number[] | null)[] = [
      null, // 0: 所有
      [request.agent.State.RUNNING, request.agent.State.RETRYING], // 1: 下载中
      [request.agent.State.COMPLETED], // 2: 已完成
      [request.agent.State.STOPPED, request.agent.State.FAILED] // 3: 失败
    ];
    const targetStatus = statusList[this.currentPage] ?? null;
    // 赋新数组引用，确保 @Trace 能通知到 UI
    this.displayList = targetStatus
      ? this.tasks.filter(d => targetStatus.includes(d.status))
      : [...this.tasks];
  }

  /** 获取任务列表 */
  async fetchSysTask() {
    if (!this.context) return;
    const db = getDownloadRecordTable(this.context);
    let dbRecords = await db.queryAllDesc();

    const stateTypes = [
      request.agent.State.RUNNING, request.agent.State.FAILED, request.agent.State.PAUSED,
      request.agent.State.COMPLETED, request.agent.State.STOPPED, request.agent.State.RETRYING,
      request.agent.State.WAITING, request.agent.State.INITIALIZED,
    ];
    try {
      const task_ids = (await Promise.all(stateTypes.map(s => request.agent.search({ state: s })))).flat();
      const sysTasks = await Promise.all(task_ids.map(id => request.agent.show(id).catch(() => null)));

      const sysTaskMap = new Map<string, request.agent.TaskInfo>();
      sysTasks.forEach(task => {
        if (task) {
          sysTaskMap.set(task.tid, task);
        }
      });

      this.tasks = dbRecords.map(record => {
        if (record.task_id.startsWith('direct_') || record.task_id.startsWith('ugoira_')) {
          // 直连/动图管线任务没有系统侧任务：活跃中的保持现状；非活跃且未完成的视为失败（进程重启即中断）
          if (!this.activeDirectTaskIds.has(record.task_id) && !this.activeUgoiraTaskIds.has(record.task_id)
            && record.status !== request.agent.State.COMPLETED) {
            record.status = request.agent.State.FAILED;
          }
          return record;
        }
        const sysTask = sysTaskMap.get(record.task_id);
        if (sysTask) {
          record.status = sysTask.progress.state;
          if (sysTask.progress.sizes && sysTask.progress.sizes.length > 0) {
            const total = sysTask.progress.sizes[0];
            if (total > 0) {
              record.progress = Math.floor((sysTask.progress.processed / total) * 100);
            }
          }
        } else if (record.status !== request.agent.State.COMPLETED) {
          record.status = request.agent.State.FAILED;
        }
        return record;
      }).sort((a, b) => b.create_time - a.create_time);

      this.tasks.forEach(record => {
        this.updateSandboxCache(record.filePath);
        if (record.task_id.startsWith('direct_') || record.task_id.startsWith('ugoira_')) return;
        if (record.status !== request.agent.State.COMPLETED &&
          record.status !== request.agent.State.FAILED &&
          record.status !== request.agent.State.STOPPED) {
          this.attachSysTask(record.task_id);
        }
      });
    } catch (e) {
      logger.error("fetchSysTask failed", e);
    }
  }

  /** 事件驱动更新指定路径的沙箱存在缓存 */
  private updateSandboxCache(filePath: string | undefined, knownExists?: boolean): void {
    if (!filePath) return;
    const exists = knownExists !== undefined ? knownExists : this.isFileInSandbox(filePath);
    if (this.sandboxExistsMap.get(filePath) !== exists) {
      this.sandboxExistsMap.set(filePath, exists);
    }
  }

  /** 渲染期零同步 IO 查询沙箱文件状态 */
  hasSandboxFileCached(filePath: string | undefined): boolean {
    if (!filePath) return false;
    const cached = this.sandboxExistsMap.get(filePath);
    if (cached !== undefined) return cached;
    return false;
  }

  /** 检查沙箱文件是否真实存在（同步检测并顺带更新缓存） */
  isFileInSandbox(filePath: string | undefined): boolean {
    if (!filePath) return false;
    try {
      const ok = fs.accessSync(filePath);
      this.sandboxExistsMap.set(filePath, ok);
      return ok;
    } catch (e) {
      this.sandboxExistsMap.set(filePath, false);
      return false;
    }
  }

  /** 手动保存到相册 */
  async manualSaveToGallery(record: DownloadRecordInfo) {
    if (!this.isFileInSandbox(record.filePath)) {
      toastUtil.showToast({ message: "文件不存在或已保存" });
      return;
    }
    toastUtil.showToast({ message: `正在导出 ${record.title || '未命名作品'}` })
    // 复用保存逻辑，保存成功后它会自动 deleteFile 删除沙箱文件
    await this.saveImageToGallery(record.filePath, record.title || '未命名作品');
    // 保存成功后，主动刷新一次列表
    this.refreshDisplayList()
  }

  async pauseTask(id: string) {
    if (id.startsWith('direct_') || id.startsWith('ugoira_')) {
      toastUtil.showToast({ message: '该任务不支持暂停' });
      return;
    }
    (await this.getSysTask(id))?.pause();
  }

  // 恢复任务
  async resumeTask(id: string) {
    const task = await this.getSysTask(id);
    if (task) this.TryRunTask(task, true);
  }

  // 重启任务
  async restartTask(id: string) {
    if (!this.context) return;
    const record = this.tasks.find(d => d.task_id === id);
    if (!record) {
      toastUtil.showToast({ message: `未查询到下载记录` })
      return;
    }
    toastUtil.showToast({ message: `开始重试「${record.title}」任务` })
    const task = await this.getSysTask(id);
    if (task) {
      this.TryRunTask(task);
    } else {
      await this.recreateLostTask(record);
    }
  }

  async deleteOneTask(task: DownloadRecordInfo) {
    await this.removeTask(task)
  }

  async pauseAllTask() {
    const task_ids = await request.agent.search({ state: request.agent.State.RUNNING });
    for (let id of task_ids) {
      const task = await this.getSysTask(id);
      if (task) { this.attachTask(task); await task.pause(); }
    }
  }

  async resumeAllTask() {
    const task_ids = await request.agent.search({ state: request.agent.State.PAUSED });
    for (let id of task_ids) {
      const task = await this.getSysTask(id);
      if (task) {
        this.attachTask(task);
        await this.TryRunTask(task, true);
        await new Promise<void>(res => setTimeout(res, 100));
      }
    }
  }

  async restartAllTask() {
    // 找出本地内存中所有处于 失败 或 停止 状态的任务
    const failedTasks = this.tasks.filter(d =>
    d.status === request.agent.State.FAILED ||
      d.status === request.agent.State.STOPPED
    );
    if (failedTasks.length === 0) return;

    logger.debug(`restartAllSysTask: 发现 ${failedTasks.length} 个失败/停止任务，开始批量重试`);
    // 遍历并直接调用单个重试逻辑
    for (const task of failedTasks) {
      try {
        // 复用完善后的单个重试方法
        await this.restartTask(task.task_id);
      } catch (e) {
        toastUtil.showToast({ message: `任务 ${task.title} 重试失败`})
        // 防止某一个任务重试时抛出异常中断了整个批量循环
        logger.error(`restartAllSysTask: 单个任务重试异常 task_id: ${task.task_id}, err: ${JSON.stringify(e)}`);
      }
    }
  }

  /** 清空所有已完成的任务 */
  async clearAllCompletedTasks() {
    // 筛选已完成任务
    const completedTasks = this.tasks.filter(d => d.status === request.agent.State.COMPLETED);
    if (completedTasks.length === 0) {
      logger.warn("clearAllCompletedTasks: 没有已完成的任务需要清理");
      return;
    }
    // 提取 ID
    const ids = completedTasks.map(task => task.task_id);
    // 调用底层删除
    await this.batchDeleteTasksByIds(ids);
  }

  async attachSysTask(id: string) {
    const task = await this.getSysTask(id);
    if (task) this.attachTask(task);
  }

  /** 添加 Pixiv 图片下载任务 */
  async addTask(context: common.Context, illustInfo: PixivIllust, url: string) {
    // 按 URL 检查该张图片是否已存在（同一作品的不同页允许同时入队）
    const existingTask = this.tasks.find(t => t.url === url);
    if (existingTask) {
      // 存在则弹窗询问，用 Promise 等待用户选择
      const shouldContinue = await new Promise<boolean>((resolve) => {
        toastUtil.showAlertDialog({
          title: '提示',
          message: `「${existingTask.title || '未知作品'}」已在下载列表中，是否继续下载？`,
          alignment: DialogAlignment.Center,
          primaryButton: {
            value: '继续下载',
            action: () => resolve(true)
          },
          secondaryButton: {
            value: '取消',
            action: () => resolve(false)
          }
        });
      });
      // 用户点了取消，直接 return
      if (!shouldContinue) return;
    }

    // 添加逻辑
    if (!this.downloadDir) await this.initDownLoad(context);
    const db = getDownloadRecordTable(context);
    const fileName = this._generateSafeFileName(illustInfo, url);
    const filePath = `${this.downloadDir}/${fileName}`;
    try {
      // 代理模式或直连模式：系统下载服务不支持自定义代理与静态 DNS，统一交由 RCP 引擎接管
      if (this.shouldUseDirectEngine(url)) {
        await this.addDirectIllustTask(db, illustInfo, url, filePath);
        return;
      }
      let task = await request.agent.create(context, this.getTaskConfig(url, fileName, filePath));
      const record = new DownloadRecordInfo();
      record.task_id = task.tid;
      record.illust_id = illustInfo.id;
      record.title = illustInfo.title;
      record.artistName = illustInfo.user?.name;
      record.artist_avatar = illustInfo.user?.profile_image_urls?.medium;
      record.thumbnail = illustInfo.image_urls?.medium || illustInfo.image_urls?.large;
      record.filePath = filePath;
      record.url = url;
      record.status = request.agent.State.INITIALIZED;
      record.create_time = Date.now();
      await db.insert(record);
      this.tasks.unshift(record);
      toastUtil.showToast({ message: $r('app.string.download_now', illustInfo.title) });
      await this.attachTask(task);
      await this.TryRunTask(task);
    } catch (e) {
      logger.error("Add Task Error", e);
    }
  }

  /**
   * 批量静默入队单个插画作品（全页 / 动图），跳过已下载项且不弹确认框
   */
  async addIllustBatchTask(context: common.Context, illustInfo: PixivIllust): Promise<IllustBatchResult> {
    const result: IllustBatchResult = { added: 0, skipped: 0 };
    if (!this.downloadDir) await this.initDownLoad(context);
    if (illustInfo.type === 'ugoira') {
      const existing = this.tasks.find(t => t.recordType === 'ugoira' && t.illust_id === illustInfo.id
        && t.status !== request.agent.State.FAILED);
      if (existing) {
        result.skipped = 1;
        return result;
      }
      await this.addUgoiraTask(context, illustInfo, true);
      result.added = 1;
      return result;
    }

    const urls: string[] = [];
    if (illustInfo.meta_pages && illustInfo.meta_pages.length > 0) {
      for (const page of illustInfo.meta_pages) {
        const u = page.image_urls?.original || page.image_urls?.large || page.image_urls?.medium;
        if (u) urls.push(u);
      }
    } else {
      const u = illustInfo.meta_single_page?.original_image_url || illustInfo.image_urls?.large || illustInfo.image_urls?.medium;
      if (u) urls.push(u);
    }

    const db = getDownloadRecordTable(context);
    for (const url of urls) {
      const existing = this.tasks.find(t => t.url === url && t.status !== request.agent.State.FAILED);
      if (existing) {
        result.skipped++;
        continue;
      }
      const fileName = this._generateSafeFileName(illustInfo, url);
      const filePath = `${this.downloadDir}/${fileName}`;
      try {
        if (this.shouldUseDirectEngine(url)) {
          await this.addDirectIllustTask(db, illustInfo, url, filePath, true);
        } else {
          const task = await request.agent.create(context, this.getTaskConfig(url, fileName, filePath));
          const record = new DownloadRecordInfo();
          record.task_id = task.tid;
          record.illust_id = illustInfo.id;
          record.title = illustInfo.title;
          record.artistName = illustInfo.user?.name;
          record.artist_avatar = illustInfo.user?.profile_image_urls?.medium;
          record.thumbnail = illustInfo.image_urls?.medium || illustInfo.image_urls?.large;
          record.filePath = filePath;
          record.url = url;
          record.status = request.agent.State.INITIALIZED;
          record.create_time = Date.now();
          await db.insert(record);
          this.tasks.unshift(record);
          await this.attachTask(task);
          await this.TryRunTask(task);
        }
        result.added++;
      } catch (e) {
        logger.error(`addIllustBatchTask failed for ${illustInfo.id}: ${getErrMsg(e)}`);
      }
    }
    return result;
  }

  /**
   * 批量静默保存单篇小说 TXT（跳过已保存记录）
   */
  async addNovelBatchTask(context: common.Context, novel: PixivNovel): Promise<NovelBatchResult> {
    if (!this.downloadDir) await this.initDownLoad(context);
    const existing = this.tasks.find(t => t.recordType === 'novel' && t.illust_id === novel.id);
    if (existing) {
      return 'skipped';
    }
    try {
      const html = await pixiv.webviewNovelHtml(novel.id);
      const text = this.extractPlainNovelText(html || '');
      if (!text) {
        return 'failed';
      }
      await this.addNovelTask(context, novel, text, true);
      return 'added';
    } catch (e) {
      logger.error(`addNovelBatchTask failed for ${novel.id}: ${getErrMsg(e)}`);
      return 'failed';
    }
  }

  /** 从 webviewNovelHtml 提取纯文本正文（复用转义感知状态机解析器，避免正则截断） */
  private extractPlainNovelText(html: string): string {
    return extractRawNovelBody(html);
  }

  /** 代理模式或目标域名开启直连模式时均使用 RCP 引擎 */
  private shouldUseDirectEngine(url: string): boolean {
    return networkModeManager.isProxyActive || networkModeManager.isDirectModeForHost(this.hostOf(url));
  }

  /** 生成严格唯一任务 ID（单调递增序号避免同毫秒冲突） */
  private nextTaskId(prefix: string, id: number): string {
    this.taskSeq = (this.taskSeq + 1) % 1000000;
    return `${prefix}_${id}_${Date.now()}_${this.taskSeq}`;
  }

  /** 直连/代理引擎入队：建记录、入列表，交给统一调度器按并发上限启动 */
  private async addDirectIllustTask(
    db: DownloadRecordTable,
    illustInfo: PixivIllust,
    url: string,
    filePath: string,
    silent: boolean = false
  ) {
    const record = new DownloadRecordInfo();
    record.task_id = this.nextTaskId('direct', illustInfo.id);
    record.illust_id = illustInfo.id;
    record.title = illustInfo.title;
    record.artistName = illustInfo.user?.name ?? '';
    record.artist_avatar = illustInfo.user?.profile_image_urls?.medium ?? '';
    record.thumbnail = illustInfo.image_urls?.medium || illustInfo.image_urls?.large || '';
    record.filePath = filePath;
    record.url = url;
    record.status = request.agent.State.INITIALIZED;
    record.progress = 0;
    record.create_time = Date.now();
    await db.insert(record);
    this.tasks.unshift(record);
    if (!silent) {
      toastUtil.showToast({ message: $r('app.string.download_now', illustInfo.title) });
    }
    this.dispatchDirectTask(record);
  }

  private dispatchDirectTask(record: DownloadRecordInfo) {
    this.cancelledTaskIds.delete(record.task_id);
    this.pendingDirectTasks.push(record);
    this.scheduleNextTasks();
  }

  /** 获取当前总运行任务数（系统 + 直连 + 动图三类统一计数） */
  private async getTotalRunningCount(): Promise<number> {
    let sysRunningCount = 0;
    try {
      sysRunningCount = (await request.agent.search({ state: request.agent.State.RUNNING })).length;
    } catch (_e) { /* 忽略：按 0 计 */ }
    return sysRunningCount + this.activeDirectTaskIds.size + this.activeUgoiraTaskIds.size;
  }

  /** 统一互斥调度器：严格受 max_download_count 约束，依次唤醒直连、动图与系统队列 */
  private async scheduleNextTasks(): Promise<void> {
    if (this.isScheduling) {
      this.reschedulePending = true;
      return;
    }
    this.isScheduling = true;
    try {
      const limit = Math.max(1, Number(appSettings.max_download_count) || 1);
      let running = await this.getTotalRunningCount();

      while (running < limit && this.pendingDirectTasks.length > 0) {
        const next = this.pendingDirectTasks.shift();
        if (!next || this.cancelledTaskIds.has(next.task_id)) continue;
        this.startDirectTask(next);
        running++;
      }

      while (running < limit && this.pendingUgoiraTasks.length > 0) {
        const next = this.pendingUgoiraTasks.shift();
        if (!next || this.cancelledTaskIds.has(next.task_id)) continue;
        this.runUgoiraPipeline(next);
        running++;
      }

      if (running < limit && this.context) {
        try {
          const waiting = await request.agent.search({ state: request.agent.State.INITIALIZED });
          while (running < limit && waiting.length > 0) {
            const tid = waiting.pop();
            if (!tid || this.cancelledTaskIds.has(tid)) continue;
            const sysTask = await this.getSysTask(tid);
            if (!sysTask) continue;
            try {
              await sysTask.start();
              running++;
              const target = this.tasks.find(d => d.task_id === sysTask.tid);
              if (target) target.status = request.agent.State.RUNNING;
            } catch (_e) { /* ignore single start error */ }
          }
        } catch (_e) { /* ignore */ }
      }
    } finally {
      this.isScheduling = false;
      if (this.reschedulePending) {
        this.reschedulePending = false;
        this.scheduleNextTasks();
      }
    }
  }

  private startDirectTask(record: DownloadRecordInfo) {
    if (this.cancelledTaskIds.has(record.task_id)) {
      return;
    }
    const db = this.context ? getDownloadRecordTable(this.context) : null;
    const uiCtx = _PixState.Context;
    const fileName = record.filePath.substring(record.filePath.lastIndexOf('/') + 1) || record.title || 'image';
    record.status = request.agent.State.RUNNING;
    record.progress = 0;
    this.activeDirectTaskIds.add(record.task_id);
    db?.updateStatus(record.task_id, request.agent.State.RUNNING);
    if (uiCtx) {
      downloadNotifier.reset(record.task_id);
      downloadNotifier.notifyProgress(uiCtx, record.task_id, fileName, 0, 0, 0);
    }
    directDownloader.download(
      record.url,
      record.filePath,
      (percent: number, transferredSize?: number, totalSize?: number) => {
        if (this.cancelledTaskIds.has(record.task_id)) return;
        record.progress = percent;
        if (uiCtx) {
          downloadNotifier.notifyProgress(
            uiCtx,
            record.task_id,
            fileName,
            transferredSize ?? 0,
            totalSize ?? 0,
            percent
          );
        }
      },
      record.task_id
    ).then(async (ok: boolean) => {
      if (this.cancelledTaskIds.has(record.task_id)) {
        await this.deleteFile(record.filePath);
        return;
      }
      if (ok) {
        record.status = request.agent.State.COMPLETED;
        record.progress = 100;
        this.updateSandboxCache(record.filePath, true);
        await db?.updateStatus(record.task_id, request.agent.State.COMPLETED);
      } else {
        record.status = request.agent.State.FAILED;
        await db?.updateStatus(record.task_id, request.agent.State.FAILED);
      }
      if (uiCtx) {
        downloadNotifier.notifyFinished(uiCtx, record.task_id, fileName, ok);
      }
      // 与系统下载器一致：作品全部页结束后统一触发相册批量保存
      await this.trySaveIllustGroup(record.illust_id);
    }).catch(async () => {
      if (this.cancelledTaskIds.has(record.task_id)) {
        await this.deleteFile(record.filePath);
        return;
      }
      record.status = request.agent.State.FAILED;
      await db?.updateStatus(record.task_id, request.agent.State.FAILED);
      if (uiCtx) {
        downloadNotifier.notifyFinished(uiCtx, record.task_id, fileName, false);
      }
      await this.trySaveIllustGroup(record.illust_id);
    }).finally(() => {
      this.activeDirectTaskIds.delete(record.task_id);
      this.cancelledTaskIds.delete(record.task_id);
      this.scheduleNextTasks();
    });
  }

  /** 从 URL 提取主机名（直连引擎选择用） */
  private hostOf(url: string): string {
    const match = url.match(/^https?:\/\/([^/:?#]+)/);
    return match ? match[1] : '';
  }

  /**
   * 添加动图下载任务：下载高清帧包 → 解压 → 逐帧解码 → 编码 GIF 落盘，
   * 完成后随作品组自动保存到相册。动图无单一原图 URL，不走 request.agent，
   * 全程 RCP 管线（直连模式由 DirectDownloader 注入 DNS 规则）。
   */
  async addUgoiraTask(context: common.Context, illustInfo: PixivIllust, silent: boolean = false) {
    const existing = this.tasks.find(t => t.recordType === 'ugoira' && t.illust_id === illustInfo.id);
    if (existing) {
      const activeStates = [
        request.agent.State.INITIALIZED,
        request.agent.State.WAITING,
        request.agent.State.RUNNING,
        request.agent.State.RETRYING,
        request.agent.State.PAUSED
      ];
      if (activeStates.includes(existing.status)) {
        if (!silent) {
          toastUtil.showToast({ message: `「${illustInfo.title}」已在下载列表中` });
        }
        return;
      }
      if (existing.status === request.agent.State.COMPLETED) {
        if (!silent) {
          toastUtil.showToast({ message: `「${illustInfo.title}」已下载过，可在下载管理中重新保存` });
        }
        return;
      }
      // 失败任务直接重新入队
      this.dispatchUgoiraTask(existing);
      return;
    }

    if (!this.downloadDir) await this.initDownLoad(context);
    const db = getDownloadRecordTable(context);
    const fileName = this._generateSafeFileName(illustInfo, '', 'gif');
    const record = new DownloadRecordInfo();
    record.task_id = this.nextTaskId('ugoira', illustInfo.id);
    record.illust_id = illustInfo.id;
    record.title = illustInfo.title;
    record.artistName = illustInfo.user?.name ?? '';
    record.artist_avatar = illustInfo.user?.profile_image_urls?.medium ?? '';
    record.thumbnail = illustInfo.image_urls?.medium || illustInfo.image_urls?.large || '';
    record.recordType = 'ugoira';
    record.filePath = `${this.downloadDir}/${fileName}`;
    record.url = '';
    record.status = request.agent.State.INITIALIZED;
    record.progress = 0;
    record.create_time = Date.now();
    await db.insert(record);
    this.tasks.unshift(record);
    if (!silent) {
      toastUtil.showToast({ message: $r('app.string.download_now', illustInfo.title) });
    }
    this.dispatchUgoiraTask(record);
  }

  /**
   * 导出动图原始帧 ZIP 包（无损原始帧），通过系统下载目录写出到公共 Download/包名/ 目录
   */
  async exportUgoiraZip(context: common.Context, illustInfo: PixivIllust): Promise<void> {
    if (!this.downloadDir) await this.initDownLoad(context);
    toastUtil.showToast({ message: $r('app.string.ugoira_export_zip_start') });
    let targetPath = '';
    try {
      const meta = await pixiv.getUgoiraMetadata(illustInfo.id);
      if (!meta?.zip_urls?.medium) {
        toastUtil.showToast({ message: $r('app.string.ugoira_export_zip_failed') });
        return;
      }
      let zipPath = '';
      try {
        zipPath = await ensureUgoiraZipPath(context, illustInfo.id, meta, '1920x1080');
      } catch (e) {
        logger.warn(`exportUgoiraZip 1080 failed, fallback 600: ${getErrMsg(e)}`);
        zipPath = await ensureUgoiraZipPath(context, illustInfo.id, meta, '600x600');
      }
      const fileName = this._generateSafeFileName(illustInfo, '', 'zip');
      const documentSaveOptions = new picker.DocumentSaveOptions();
      documentSaveOptions.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
      const documentViewPicker = new picker.DocumentViewPicker(context);
      const saveResult: Array<string> = await documentViewPicker.save(documentSaveOptions);
      if (!saveResult || saveResult.length === 0) {
        return;
      }
      targetPath = new fileUri.FileUri(`${saveResult[0]}/${fileName}`).path;
      fs.copyFileSync(zipPath, targetPath);
      toastUtil.showToast({ message: $r('app.string.ugoira_export_zip_success', fileName) });
    } catch (e) {
      let savedAnyway = false;
      if (targetPath !== '') {
        try {
          savedAnyway = fs.statSync(targetPath).size > 0;
        } catch (err) {
          savedAnyway = false;
        }
      }
      if (savedAnyway) {
        const fileName = targetPath.substring(targetPath.lastIndexOf('/') + 1);
        toastUtil.showToast({ message: $r('app.string.ugoira_export_zip_success', fileName) });
        return;
      }
      logger.error(`exportUgoiraZip failed: ${getErrMsg(e)}`);
      toastUtil.showToast({ message: $r('app.string.ugoira_export_zip_failed') });
    }
  }

  /** 动图转码任务入队：并发上限与直连/系统任务统一计数 */
  private dispatchUgoiraTask(record: DownloadRecordInfo) {
    this.cancelledTaskIds.delete(record.task_id);
    record.status = request.agent.State.INITIALIZED;
    record.progress = 0;
    this.pendingUgoiraTasks.push(record);
    this.scheduleNextTasks();
  }

  private runUgoiraPipeline(record: DownloadRecordInfo) {
    if (this.cancelledTaskIds.has(record.task_id)) {
      return;
    }
    const db = this.context ? getDownloadRecordTable(this.context) : null;
    const uiCtx = _PixState.Context;
    const fileName = record.filePath.substring(record.filePath.lastIndexOf('/') + 1) || record.title || 'ugoira.gif';
    record.status = request.agent.State.RUNNING;
    record.progress = 0;
    this.activeUgoiraTaskIds.add(record.task_id);
    db?.updateStatus(record.task_id, request.agent.State.RUNNING);
    if (uiCtx) {
      downloadNotifier.reset(record.task_id);
      downloadNotifier.notifyProgress(uiCtx, record.task_id, fileName, 0, 0, 0);
    }
    this.executeUgoiraPipeline(record, (progress: number) => {
      if (this.cancelledTaskIds.has(record.task_id)) return;
      if (uiCtx) {
        downloadNotifier.notifyProgress(uiCtx, record.task_id, fileName, 0, 0, progress);
      }
    }).then(async () => {
      if (this.cancelledTaskIds.has(record.task_id)) {
        await this.deleteFile(record.filePath);
        return;
      }
      record.status = request.agent.State.COMPLETED;
      record.progress = 100;
      this.updateSandboxCache(record.filePath, true);
      await db?.updateStatus(record.task_id, request.agent.State.COMPLETED);
      if (uiCtx) {
        downloadNotifier.notifyFinished(uiCtx, record.task_id, fileName, true);
      }
      // 与图片一致：作品组全部到终态后统一触发相册保存（ugoira 记录天然在分组过滤内）
      await this.trySaveIllustGroup(record.illust_id);
    }).catch(async (e: Object) => {
      // 转码失败或取消时清理半成品损坏 GIF
      await this.deleteFile(record.filePath);
      if (this.cancelledTaskIds.has(record.task_id)) {
        return;
      }
      logger.error(`ugoira pipeline failed: ${getErrMsg(e)}`);
      record.status = request.agent.State.FAILED;
      await db?.updateStatus(record.task_id, request.agent.State.FAILED);
      if (uiCtx) {
        downloadNotifier.notifyFinished(uiCtx, record.task_id, fileName, false);
      }
      await this.trySaveIllustGroup(record.illust_id);
    }).finally(() => {
      this.activeUgoiraTaskIds.delete(record.task_id);
      this.cancelledTaskIds.delete(record.task_id);
      this.scheduleNextTasks();
    });
  }

  /**
   * 转码管线：元数据 → 1080 帧包下载（失败回退 600）→ 解压 → 逐帧解码（按总像素
   * 预算自适应缩放，防大帧数撑爆内存）→ ImagePacker 序列编码 GIF 落盘。
   * 进度：下载 5~60%，解码 60~90%，编码 90~100%。
   */
  private async executeUgoiraPipeline(record: DownloadRecordInfo, onNotify?: (progress: number) => void): Promise<void> {
    if (!this.context) throw new Error('context not ready');
    const checkCancelled = () => {
      if (this.cancelledTaskIds.has(record.task_id)) {
        throw new Error('ugoira task cancelled');
      }
    };
    checkCancelled();
    const illustId = record.illust_id;

    record.progress = 2;
    onNotify?.(2);
    const meta = await pixiv.getUgoiraMetadata(illustId);
    checkCancelled();
    if (!meta?.zip_urls?.medium || !meta.frames || meta.frames.length === 0) {
      throw new Error('ugoira metadata incomplete');
    }

    const onProgress = (percent: number) => {
      if (this.cancelledTaskIds.has(record.task_id)) return;
      record.progress = 5 + Math.floor(percent * 0.55);
      onNotify?.(record.progress);
    };
    let usedSize: UgoiraSize = '1920x1080';
    let frames: UgoiraFrames;
    try {
      frames = await ensureUgoiraFrames(this.context, illustId, meta, usedSize, onProgress);
    } catch (e) {
      checkCancelled();
      logger.warn(`ugoira 1080 zip failed, fallback to 600x600: ${getErrMsg(e)}`);
      usedSize = '600x600';
      frames = await ensureUgoiraFrames(this.context, illustId, meta, usedSize, onProgress);
    }
    checkCancelled();

    // 解首帧取尺寸（try/finally 确保 ImageSource 原生句柄释放）
    const firstSource = image.createImageSource(frames.paths[0]);
    let imageInfo: image.ImageInfo;
    try {
      imageInfo = await firstSource.getImageInfo();
    } finally {
      try { await firstSource.release(); } catch (_e) { /* ignore */ }
    }
    const frameW = imageInfo.size.width;
    const frameH = imageInfo.size.height;
    const totalBytes = frames.paths.length * frameW * frameH * 4;
    const scale = totalBytes <= UGOIRA_DECODE_BUDGET_BYTES
      ? 1
      : Math.sqrt(UGOIRA_DECODE_BUDGET_BYTES / totalBytes);
    const targetW = Math.max(1, Math.floor(frameW * scale));
    const targetH = Math.max(1, Math.floor(frameH * scale));

    const pixelMaps: image.PixelMap[] = [];
    try {
      for (let i = 0; i < frames.paths.length; i++) {
        checkCancelled();
        const source = image.createImageSource(frames.paths[i]);
        try {
          const pm = await source.createPixelMap({ desiredSize: { width: targetW, height: targetH } });
          pixelMaps.push(pm);
        } finally {
          try { await source.release(); } catch (_e) { /* ignore */ }
        }
        record.progress = 60 + Math.floor(((i + 1) / frames.paths.length) * 30);
      }
      checkCancelled();

      const packer = image.createImagePacker();
      const ops: image.PackingOptionsForSequence = {
        frameCount: pixelMaps.length,
        // GIF 帧延迟单位 10ms；Pixiv delay 为 ms；下限 2（=20ms）防止 0 值
        delayTimeList: frames.delays.map(d => Math.max(2, Math.round(d / 10))),
        disposalTypes: new Array(pixelMaps.length).fill(1),
        loopCount: 0,
      };
      const file = fs.openSync(record.filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        await packer.packToFileFromPixelmapSequence(pixelMaps, file.fd, ops);
      } finally {
        try { fs.closeSync(file); } catch (_e) { /* ignore */ }
        try { await packer.release(); } catch (_e) { /* ignore */ }
      }
    } finally {
      // 已解码帧及时释放原生内存
      for (const pm of pixelMaps) {
        try {
          await pm.release();
        } catch (e) { /* ignore */ }
      }
    }

    // 清理 1080 转码缓存；回退 600 转码时保留缓存供播放器复用（cacheDir 系统可回收）
    if (usedSize === '1920x1080') {
      await clearUgoiraFrames(this.context, illustId, usedSize);
    }
  }


  /**
   * 添加小说 TXT 记录：正文写入沙箱并登记到下载列表，然后通过系统下载目录接口导出。
   * 小说内容由接口生成而非 URL 下载，因此不走 request.agent，直接以已完成状态入库。
   */
  async addNovelTask(context: common.Context, novel: PixivNovel, text: string, silent: boolean = false) {
    if (!this.downloadDir) await this.initDownLoad(context);
    const db = getDownloadRecordTable(context);
    const novelDir = `${context.filesDir}/Pixiv/Novels`;
    try {
      if (!fs.accessSync(novelDir)) fs.mkdirSync(novelDir, true);
      const fileName = this._generateSafeNovelFileName(novel);
      const filePath = `${novelDir}/${fileName}`;
      const file = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        try { fs.closeSync(file); } catch (_e) { /* ignore */ }
      }
      this.updateSandboxCache(filePath, true);

      // 同一本小说重复保存时复用已有记录，只重写沙箱文件并再次导出
      let record = this.tasks.find(t => t.recordType === 'novel' && t.illust_id === novel.id);
      if (!record) {
        record = new DownloadRecordInfo();
        record.task_id = this.nextTaskId('novel', novel.id);
        record.illust_id = novel.id;
        record.title = novel.title;
        record.artistName = novel.user?.name;
        record.artist_avatar = novel.user?.profile_image_urls?.medium;
        record.thumbnail = novel.image_urls?.medium || novel.image_urls?.square_medium || '';
        record.recordType = 'novel';
        record.filePath = filePath;
        record.status = request.agent.State.COMPLETED;
        record.progress = 100;
        record.create_time = Date.now();
        const rowId = await db.insert(record);
        record.id = rowId;
        this.tasks.unshift(record);
      } else {
        // 修复旧版本遗留的空路径记录（文件名由小说 id 决定，重复保存路径不变）
        record.filePath = filePath;
        record.status = request.agent.State.COMPLETED;
        record.progress = 100;
        await db.update(record);
      }
      await this.saveNovelToDevice(record, silent);
    } catch (e) {
      logger.error("Add Novel Task Error", e);
      if (!silent) {
        toastUtil.showToast({ message: '保存失败' });
      }
    }
  }

  /** 通过系统下载目录（DOWNLOAD 模式）将小说 TXT 导出到公共 Download/包名/ 目录 */
  async saveNovelToDevice(record: DownloadRecordInfo, silent: boolean = false) {
    if (!this.context) return;
    if (!this.isFileInSandbox(record.filePath)) {
      if (!silent) {
        toastUtil.showToast({ message: "文件不存在或已保存" });
      }
      return;
    }
    const fileName = record.filePath.substring(record.filePath.lastIndexOf('/') + 1);
    let targetPath = '';
    try {
      // DOWNLOAD 模式跳过文件选择界面，直接在 Download/包名/ 下保存，
      // save() 返回的是该目录的 URI（具备持久化权限），newFileNames 等参数不生效
      const documentSaveOptions = new picker.DocumentSaveOptions();
      documentSaveOptions.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
      const documentViewPicker = new picker.DocumentViewPicker(this.context);
      const saveResult: Array<string> = await documentViewPicker.save(documentSaveOptions);
      if (!saveResult || saveResult.length === 0) {
        logger.warn("saveNovelToDevice: save 返回为空");
        return;
      }
      targetPath = new fileUri.FileUri(`${saveResult[0]}/${fileName}`).path;
      fs.copyFileSync(record.filePath, targetPath);
      // 导出成功后清理沙箱文件，与图片保存流程保持一致
      await this.deleteFile(record.filePath);
      if (!silent) {
        toastUtil.showToast({ message: `已保存「${record.title || '未命名小说'}」到下载目录` });
      }
      this.refreshDisplayList();
    } catch (e) {
      // 真机出现过误报：内容已完整写入 Download/包名/ 后，copyFileSync 仍抛 13900001
      // （copy_file.cpp IsAllPath）。以目标文件实际存在且非空为准，避免把成功报成失败
      let savedAnyway = false;
      if (targetPath !== '') {
        try {
          savedAnyway = fs.statSync(targetPath).size > 0;
        } catch (err) {
          savedAnyway = false;
        }
      }
      if (savedAnyway) {
        logger.warn("saveNovelToDevice: copyFileSync 抛错但目标文件已写入，按成功处理");
        await this.deleteFile(record.filePath);
        if (!silent) {
          toastUtil.showToast({ message: `已保存「${record.title || '未命名小说'}」到下载目录` });
        }
        this.refreshDisplayList();
        return;
      }
      logger.error(`saveNovelToDevice failed, code: ${e.code}, message: ${e.message}`);
      if (!silent) {
        toastUtil.showToast({ message: '保存到下载目录失败' });
      }
    }
  }

  /** 纯函数：生成小说 TXT 文件名（限制 UTF-8 字节长度防落盘超限） */
  private _generateSafeNovelFileName(novel: PixivNovel): string {
    const rawTitle = (novel.title || `novel_${novel.id}`)
      .replace(/\.\.+/g, '_')
      .replace(/[\\/:*?"<>|.]+/g, '_')
      .trim()
      .replace(/\s+/g, ' ')
      .replace(/^_|_$/g, '') || `novel_${novel.id}`;
    const suffix = `_${novel.id}.txt`;
    const safeTitle = truncateUtf8Bytes(rawTitle, 200 - suffix.length) || `novel`;
    return `${safeTitle}${suffix}`;
  }


  private async getSysTask(id: string | undefined): Promise<request.agent.Task | undefined> {
    if (!id || !this.context) return undefined;
    try {
      return await request.agent.getTask(this.context, id);
    } catch (e) {
      return undefined;
    }
  }

  // 丢失任务重建
  private async recreateLostTask(record: DownloadRecordInfo) {
    if (!this.context) {
      record.status = request.agent.State.FAILED;
      return;
    }
    // 动图转码任务（url 为空）：优先放行重跑整条管线
    if (record.task_id.startsWith('ugoira_') || record.recordType === 'ugoira') {
      logger.info(`restartTask: 动图转码任务重建: ${record.title}`);
      record.status = request.agent.State.INITIALIZED;
      record.progress = 0;
      const db = getDownloadRecordTable(this.context);
      await db.update(record);
      this.dispatchUgoiraTask(record);
      return;
    }
    if (!record.url) {
      record.status = request.agent.State.FAILED;
      return;
    }
    // 直连/代理引擎任务：重走 RCP 引擎
    if (record.task_id.startsWith('direct_') || this.shouldUseDirectEngine(record.url)) {
      logger.info(`restartTask: 直连/代理任务重建: ${record.url}`);
      record.status = request.agent.State.INITIALIZED;
      record.progress = 0;
      const db = getDownloadRecordTable(this.context);
      await db.update(record);
      this.dispatchDirectTask(record);
      return;
    }
    logger.info(`restartTask: 系统任务丢失, 使用链接重建: ${record.url}`);

    try {
      const db = getDownloadRecordTable(this.context);
      const fileName = record.filePath ? record.filePath.substring(record.filePath.lastIndexOf('/') + 1) : `pixiv_${Date.now()}`;
      const filePath = record.filePath || `${this.downloadDir}/${fileName}`;

      const newTask = await request.agent.create(this.context, this.getTaskConfig(record.url, fileName, filePath));

      record.task_id = newTask.tid;
      record.status = request.agent.State.INITIALIZED;
      record.progress = 0;
      await db.update(record);

      await this.attachTask(newTask);
      await this.TryRunTask(newTask);
    } catch (e) {
      logger.error(`restartTask: 重建失败. ${JSON.stringify(e)}`);
      record.status = request.agent.State.FAILED;
    }
  }

  private async attachTask(task: request.agent.Task) {
    if (!this.context) return;
    this.unAttackTask(task);
    const db = getDownloadRecordTable(this.context);

    task.on('progress', (progress) => {
      const target = this.tasks.find(d => d.task_id === task.tid);
      if (target && progress.sizes && progress.sizes.length > 0) {
        const total = progress.sizes[0];
        if (total > 0) target.progress = Math.floor((progress.processed / total) * 100);
      }
    });

    task.on('completed', async () => {
      const target = this.tasks.find(d => d.task_id === task.tid);
      if (target) {
        target.status = request.agent.State.COMPLETED;
        target.progress = 100;
        this.updateSandboxCache(target.filePath, true);
        await db.updateStatus(task.tid, request.agent.State.COMPLETED);
        // 等同作品所有页下载结束后，合并为一次授权弹窗批量保存
        await this.trySaveIllustGroup(target.illust_id);
      }
      this.TryRunNextTask();
    });

    task.on('pause', () => {
      const target = this.tasks.find(d => d.task_id === task.tid);
      if (target) target.status = request.agent.State.PAUSED;
      db.updateStatus(task.tid, request.agent.State.PAUSED);
      this.TryRunNextTask();
    });

    task.on('resume', () => {
      const target = this.tasks.find(d => d.task_id === task.tid);
      if (target) target.status = request.agent.State.RUNNING;
      db.updateStatus(task.tid, request.agent.State.RUNNING);
    });

    task.on('failed', async () => {
      const target = this.tasks.find(d => d.task_id === task.tid);
      if (target) target.status = request.agent.State.FAILED;
      await db.updateStatus(task.tid, request.agent.State.FAILED);
      // 部分页失败时，若其余页均已终态，把已完成的页批量保存（一次弹窗）
      if (target) await this.trySaveIllustGroup(target.illust_id);
      this.TryRunNextTask();
    });

    task.on('remove', () => {
      this.tasks = this.tasks.filter(d => d.task_id !== task.tid);
      this.TryRunNextTask();
    });
  }

  private async TryRunNextTask() {
    await this.scheduleNextTasks();
  }

  private async TryRunTask(task: request.agent.Task, resume: boolean = false) {
    const running = await this.getTotalRunningCount();
    const limit = Math.max(1, Number(appSettings.max_download_count) || 1);
    if (running < limit) {
      resume ? await task.resume() : await task.start();
      return true;
    }
    return false;
  }

  private unAttackTask(task: request.agent.Task) {
    task.off('progress'); task.off('completed'); task.off('failed');
    task.off('pause'); task.off('resume'); task.off('remove');
  }

  /**
   * 按作品分组保存：当同一作品的所有下载任务均到达终态（完成/失败/停止）后，
   * 将其中已完成且沙箱文件仍存在的图片合并为一次 showAssetsCreationDialog 授权弹窗批量保存。
   * 仍有任务处于排队/下载中/暂停时不触发，等最后一页结束后再统一处理。
   */
  private async trySaveIllustGroup(illustId: number | undefined) {
    if (illustId === undefined || illustId === null || this.savingIllustIds.has(illustId)) return;
    // 只统计插画记录，避免小说记录（illust_id 存的是小说 id）被误归组保存到相册
    const group = this.tasks.filter(d => d.illust_id === illustId && d.recordType !== 'novel');
    if (group.length === 0) return;

    const activeStates = [
      request.agent.State.INITIALIZED,
      request.agent.State.WAITING,
      request.agent.State.RUNNING,
      request.agent.State.RETRYING,
      request.agent.State.PAUSED
    ];
    // 还有页未结束（含暂停，用户可能恢复下载），暂不保存
    if (group.some(d => activeStates.includes(d.status))) return;

    const readyItems: GallerySaveItem[] = group
      .filter(d => d.status === request.agent.State.COMPLETED && this.isFileInSandbox(d.filePath))
      .map(d => ({ filePath: d.filePath as string, title: d.title || '未命名作品' } as GallerySaveItem));
    if (readyItems.length === 0) return;

    this.savingIllustIds.add(illustId);
    try {
      await this.saveImagesToGallery(readyItems);
    } finally {
      this.savingIllustIds.delete(illustId);
    }
  }

  /** 将单个沙箱文件保存到系统相册（内部复用批量保存） */
  private async saveImageToGallery(localPath: string, title: string) {
    if (!localPath || !this.context) return;
    await this.saveImagesToGallery([{ filePath: localPath, title: title } as GallerySaveItem]);
  }

  /** 将多个沙箱文件一次性保存到系统相册，只弹一次授权弹窗 */
  private async saveImagesToGallery(items: Array<GallerySaveItem>) {
    if (!this.context || items.length === 0) return;

    try {
      // 过滤出沙箱中真实存在的文件
      const validItems = items.filter(item => item.filePath && this.isFileInSandbox(item.filePath));
      if (validItems.length === 0) return;

      const phAccessHelper = photoAccessHelper.getPhotoAccessHelper(this.context);
      const srcUris: string[] = [];
      const configs: Array<photoAccessHelper.PhotoCreationConfig> = [];
      for (const item of validItems) {
        const fileName = item.filePath.substring(item.filePath.lastIndexOf('/') + 1);
        const dotIndex = fileName.lastIndexOf('.');
        let safeTitle = dotIndex > 0 ? fileName.substring(0, dotIndex) : fileName;
        const extension = dotIndex > 0 ? fileName.substring(dotIndex + 1) : 'jpg';
        // 系统媒体库对相册标题有字符黑名单（CheckTitleCompatible）：. \ / : * ? " ' ` < > | { } [ ]
        // 命中后 showAssetsCreationDialog 弹窗直接中止且 Promise 挂起（真机日志：
        // Title contains invalid characters → CloseModalUIExtension），统一替换为下划线
        safeTitle = safeTitle.replace(/[.\\\/:*?"'`<>|{}\[\]]+/g, '_').replace(/_{2,}/g, '_');
        srcUris.push(fileUri.getUriFromPath(item.filePath));
        configs.push({
          title: safeTitle,
          fileNameExtension: extension,
          photoType: photoAccessHelper.PhotoType.IMAGE,
          subtype: photoAccessHelper.PhotoSubtype.DEFAULT
        });
      }
      logger.info(`[SaveDebug] 准备批量保存 ${srcUris.length} 张图片, 调起 showAssetsCreationDialog...`);
      // 一次弹窗授权所有图片
      const desFileUris = await phAccessHelper.showAssetsCreationDialog(srcUris, configs);
      logger.info(`[SaveDebug] 弹窗返回结果: ${JSON.stringify(desFileUris)}`);
      if (desFileUris && desFileUris.length > 0) {
        // 逐个拷贝，任一张失败则跳过该张继续，try/finally 确保 srcFd/destFd 必关闭
        let savedCount = 0;
        for (let i = 0; i < validItems.length && i < desFileUris.length; i++) {
          let srcFd: fs.File | null = null;
          let destFd: fs.File | null = null;
          try {
            srcFd = fs.openSync(validItems[i].filePath, fs.OpenMode.READ_ONLY);
            destFd = await fs.open(desFileUris[i], fs.OpenMode.WRITE_ONLY);
            await fs.copyFile(srcFd.fd, destFd.fd);
            savedCount++;
          } catch (e) {
            logger.error(`[SaveDebug] 拷贝第 ${i} 张失败: ${getErrMsg(e as Object)}`);
            continue;
          } finally {
            if (srcFd) {
              try { fs.closeSync(srcFd); } catch (_e) { /* ignore */ }
            }
            if (destFd) {
              try { await fs.close(destFd.fd); } catch (_e) { /* ignore */ }
            }
          }
          await this.deleteFile(validItems[i].filePath);
        }
        if (savedCount > 0) {
          toastUtil.showToast({ message: savedCount === 1
            ? `已保存 ${validItems[0].title || '未命名作品'}`
            : `已保存 ${savedCount} 张图片到相册` });
        }
      } else {
        // 用户点击取消，或者弹窗莫名返回空数组
        logger.warn(`[SaveDebug] 弹窗返回为空，大概率是用户取消了保存`);
      }
    } catch (e) {
      logger.error(`[SaveDebug] ❌ 发生异常！错误码: ${e.code}, 错误信息: ${e.message}`);
      logger.error(`[SaveDebug] 完整错误堆栈: ${JSON.stringify(e)}`);
    }
  }

  private async removeTask(task: DownloadRecordInfo) {
    if (!this.context) return;
    // 1. 立即标记取消、移除待派发队列并中止正在进行的直连请求
    this.cancelledTaskIds.add(task.task_id);
    this.pendingDirectTasks = this.pendingDirectTasks.filter(t => t.task_id !== task.task_id);
    this.pendingUgoiraTasks = this.pendingUgoiraTasks.filter(t => t.task_id !== task.task_id);
    if (task.task_id.startsWith('direct_')) {
      directDownloader.cancel(task.task_id);
    }
    const db = getDownloadRecordTable(this.context);
    try { await request.agent.remove(task.task_id); } catch (e) { /* ignore */ }
    await this.deleteFile(task.filePath);
    if (task.id) await db.deleteByID(task.id);
    this.tasks = this.tasks.filter(f => f.task_id !== task.task_id);
    // 非运行中任务（或已立即移出待派发队列）可直接清理取消标记
    if (!this.activeDirectTaskIds.has(task.task_id) && !this.activeUgoiraTaskIds.has(task.task_id)) {
      this.cancelledTaskIds.delete(task.task_id);
    }
  }

  private async deleteFile(filePath: string | undefined) {
    if (!filePath) return;
    try {
      if (fs.accessSync(filePath)) await fs.unlink(filePath);
    } catch (e) {
      logger.warn("Delete file failed", e);
    } finally {
      this.updateSandboxCache(filePath, false);
    }
  }

  /**
   * @param ids 待删除的任务ID列表
   * 底层辅助函数：根据 任务ID 列表批量删除任务
   * 只负责删文件、删数据库、更新内存列表
   */
  private async batchDeleteTasksByIds(ids: string[]) {
    if (ids.length === 0) return;

    logger.info(`batchDeleteTasksByIds: 开始批量删除 ${ids.length} 个任务`);

    for (const id of ids) {
      const task = this.tasks.find(d => d.task_id === id);
      if (task) {
        try {
          // 复用单条删除（里面包含了删系统任务、删文件、删DB、更新 this.tasks）
          await this.removeTask(task);
        } catch (e) {
          logger.error(`batchDeleteTasksByIds: 删除任务失败 id: ${id}, err:${JSON.stringify(e)}`);
        }
      }
    }
  }

  /** 提取公共的下载任务配置 */
  private getTaskConfig(url: string, fileName: string, filePath: string): request.agent.Config {
    return {
      action: request.agent.Action.DOWNLOAD,
      url: url,
      title: fileName,
      saveas: filePath,
      headers: this.PIXIV_HEADERS,
      retry: true,
      gauge: true,
      mode: request.agent.Mode.BACKGROUND,
      overwrite: true,
    };
  }

  /** 纯函数：生成安全文件名（剥离 URL query/hash、二次清洗路径字符与 ..、限制 UTF-8 字节长度） */
  private _generateSafeFileName(illustInfo: PixivIllust, url: string, extOverride?: string): string {
    return buildSafeDownloadFileName(
      illustInfo.id,
      illustInfo.title,
      illustInfo.user?.id,
      illustInfo.user?.name,
      url,
      appSettings.file_name,
      extOverride
    );
  }

}

/** UTF-8 安全字节截断（纯码点计算，不切破多字节字符或 emoji 代理对，避免超 255 字节文件系统上限） */
export function truncateUtf8Bytes(input: string, maxBytes: number): string {
  if (!input || maxBytes <= 0) return '';
  let result = '';
  let usedBytes = 0;
  let i = 0;
  while (i < input.length) {
    const code = input.codePointAt(i) ?? 0;
    const charLen = code > 0xFFFF ? 2 : 1;
    let byteLen = 1;
    if (code <= 0x7F) {
      byteLen = 1;
    } else if (code <= 0x7FF) {
      byteLen = 2;
    } else if (code <= 0xFFFF) {
      byteLen = 3;
    } else {
      byteLen = 4;
    }
    if (usedBytes + byteLen > maxBytes) {
      break;
    }
    result += input.slice(i, i + charLen);
    usedBytes += byteLen;
    i += charLen;
  }
  return result;
}

/** 构造安全下载文件名（独立纯函数，便于单测验证） */
export function buildSafeDownloadFileName(
  illustId: number,
  title: string | undefined,
  uid: number | undefined,
  userName: string | undefined,
  url: string,
  templateInput: string,
  extOverride?: string
): string {
  // 先剥离 ?query 与 #hash 再提取扩展名
  const cleanUrl = (url || '').split('#')[0].split('?')[0];
  const lastSegment = cleanUrl.substring(cleanUrl.lastIndexOf('/') + 1);
  const dotIdx = lastSegment.lastIndexOf('.');
  const rawExt = extOverride || (dotIdx > 0 ? lastSegment.substring(dotIdx + 1) : 'jpg');
  const extension = rawExt.replace(/[^a-zA-Z0-9]/g, '').toLowerCase() || 'jpg';

  const pageMatch = cleanUrl.match(/_p(\d+)/);
  const safeIllustId = `${illustId}`;
  const safePart = pageMatch ? pageMatch[1] : '0';
  const safeUid = `${uid || '0'}`;

  const safeTitle = (title || 'Untitled')
    .replace(/\.\.+/g, '_')
    .replace(/[\\/:*?"<>|.]+/g, '_')
    .trim()
    .replace(/\s+/g, ' ')
    .replace(/^_|_$/g, '');
  const safeUserName = (userName || 'Pixiv')
    .replace(/\.\.+/g, '_')
    .replace(/[\\/:*?"<>|.]+/g, '_')
    .trim()
    .replace(/\s+/g, ' ')
    .replace(/^_|_$/g, '');

  const template = (templateInput || '').trim() || '{illust_id}_p{part}_{title}_{user_name}';

  let fileName = template
    .replace(/\{illust_id\}/g, () => safeIllustId)
    .replace(/\{part\}/g, () => safePart)
    .replace(/\{title\}/g, () => safeTitle)
    .replace(/\{user_name\}/g, () => safeUserName)
    .replace(/\{uid\}/g, () => safeUid);

  // 对最终替换结果做二次路径与非法字符清洗，防止用户在模板中写入 / \ .. : 等
  fileName = fileName
    .replace(/\.\.+/g, '_')
    .replace(/[\\/:*?"<>|]+/g, '_')
    .trim()
    .replace(/^_+|_+$/g, '');

  if (!fileName) {
    fileName = `pixiv_${safeIllustId}_p${safePart}`;
  }

  // 限制 UTF-8 字节长度（保留扩展名和点号空间，严格 <= 200 字节）
  const maxBaseBytes = Math.max(32, 200 - extension.length - 1);
  fileName = truncateUtf8Bytes(fileName, maxBaseBytes).replace(/\.+$/, '') || `pixiv_${safeIllustId}_p${safePart}`;

  return `${fileName}.${extension}`;
}

export const downloaderVM = new DownloadsViewModel();

function getErrMsg(e: Object): string {
  const err = e as Error
  return err?.message ?? String(e)
}
