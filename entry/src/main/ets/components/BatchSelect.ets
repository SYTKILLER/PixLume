import { ComponentContent } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { PixState, _PixState } from '../entryability/AppState';
import { PixivIllust, PixivNovel } from '../services/PixivTypes';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';
import { downloaderVM, IllustBatchResult, NovelBatchResult } from '../viewmodel/DownloadsViewModel';
import { pixiv } from '../services/PixivService';
import { bookmarkState } from '../common/entity/BookmarkState';

const logger = createLogger('BatchSelect');

/** 批量选择扩展能力（收藏管理页等场景使用） */
export interface BatchSelectExtras {
  /** 底部操作条追加「取消收藏」按钮 */
  withUnfavorite?: boolean;
  /** 取消收藏成功后的回调（如刷新收藏列表） */
  onUnfavorited?: () => void;
}

/**
 * 批量选择会话（全局单例，插画瀑布流 / 小说列表共用）
 * 长按卡片激活；底部悬浮操作条用「非模态自定义对话框」承载：
 * isModal:false 保证页面仍可正常滚动与点选卡片；autoCancel:false 点击外部不关闭。
 */
@ObservedV2
export class BatchSelectSession {
  @Trace active: boolean = false;
  @Trace selectedIds: Set<number> = new Set();
  /** 进度文本（"k/N"，空串隐藏） */
  @Trace progressText: string = '';
  /** 当前进行中的批量操作（'download' / 'unfavorite' / ''） */
  @Trace runningOp: string = '';
  /** 是否显示「取消收藏」按钮（收藏管理场景） */
  @Trace withUnfavorite: boolean = false;
  kind: 'illust' | 'novel' = 'illust';

  private illustProvider: (() => PixivIllust[]) | null = null;
  private novelProvider: (() => PixivNovel[]) | null = null;
  private ui: UIContext | null = null;
  private content: ComponentContent<BatchSelectSession> | null = null;
  private downloading: boolean = false;
  private unfavoriting: boolean = false;
  private onUnfavorited: (() => void) | null = null;

  @Computed
  get count(): number {
    return this.selectedIds.size;
  }

  get listLength(): number {
    if (this.kind === 'novel') {
      return this.novelProvider !== null ? this.novelProvider().length : 0;
    }
    return this.illustProvider !== null ? this.illustProvider().length : 0;
  }

  /** 长按激活（插画） */
  activate(ui: UIContext, provider: () => PixivIllust[], firstId: number, extras?: BatchSelectExtras): void {
    this.kind = 'illust';
    this.illustProvider = provider;
    this.novelProvider = null;
    this.beginActivate(ui, firstId, extras);
  }

  /** 长按激活（小说） */
  activateNovel(ui: UIContext, provider: () => PixivNovel[], firstId: number, extras?: BatchSelectExtras): void {
    this.kind = 'novel';
    this.novelProvider = provider;
    this.illustProvider = null;
    this.beginActivate(ui, firstId, extras);
  }

  private beginActivate(ui: UIContext, firstId: number, extras?: BatchSelectExtras): void {
    this.selectedIds = new Set<number>([firstId]);
    this.withUnfavorite = extras?.withUnfavorite === true;
    this.onUnfavorited = extras?.onUnfavorited ?? null;
    this.active = true;
    if (!this.content) {
      this.ui = ui;
      this.content = new ComponentContent<BatchSelectSession>(ui, wrapBuilder(BatchBarBuilder), this);
      // 位于主页时避开悬浮胶囊页签栏；位于二级子页时仅避开底部安全区
      const bottomOffset = PixState.pageStack.size() > 0
        ? (PixState.bottomRectHeight + 16)
        : (PixState.FloatTabBarAvoid + 8);
      ui.getPromptAction().openCustomDialog(this.content, {
        isModal: false,
        autoCancel: false,
        alignment: DialogAlignment.Bottom,
        offset: { dx: 0, dy: -bottomOffset },
        onWillDismiss: (dismissAction: DismissDialogAction) => {
          // 系统返回键/手势关闭悬浮操作条时同步退出批量选择态，避免残留勾选遮罩
          this.resetSessionState();
          dismissAction.dismiss();
        }
      }).catch((e: BusinessError): void => {
        logger.error(`open select bar dialog failed: ${JSON.stringify(e)}`);
      });
    }
  }

  /** 切换单个作品勾选（重赋值触发 @Trace 刷新） */
  toggle(id: number): void {
    const next = new Set<number>(this.selectedIds);
    if (next.has(id)) {
      next.delete(id);
    } else {
      next.add(id);
    }
    this.selectedIds = next;
  }

  /** 全选 / 清空切换 */
  toggleAll(): void {
    if (this.listLength > 0 && this.selectedIds.size >= this.listLength) {
      this.selectedIds = new Set<number>();
      return;
    }
    const next = new Set<number>();
    if (this.kind === 'novel') {
      if (this.novelProvider !== null) {
        for (const novel of this.novelProvider()) {
          next.add(novel.id);
        }
      }
    } else {
      if (this.illustProvider !== null) {
        for (const illust of this.illustProvider()) {
          next.add(illust.id);
        }
      }
    }
    this.selectedIds = next;
  }

  private resetSessionState(): void {
    this.active = false;
    this.selectedIds = new Set<number>();
    this.withUnfavorite = false;
    this.onUnfavorited = null;
    this.content = null;
    this.ui = null;
  }

  /** 退出选择并关闭悬浮操作条 */
  cancel(): void {
    const content = this.content;
    const ui = this.ui;
    this.resetSessionState();
    if (content && ui) {
      ui.getPromptAction().closeCustomDialog(content)
        .catch((e: BusinessError): void => {
          logger.warn(`close select bar dialog failed: ${JSON.stringify(e)}`);
        });
    }
  }

  /** 批量取消收藏所选作品 */
  async unfavorite(): Promise<void> {
    if (this.unfavoriting || this.downloading || this.selectedIds.size === 0) {
      return;
    }
    this.unfavoriting = true;
    this.runningOp = 'unfavorite';
    try {
      const ids: number[] = Array.from(this.selectedIds);
      let ok = 0;
      let failed = 0;
      for (let i = 0; i < ids.length; i++) {
        this.progressText = `${i + 1}/${ids.length}`;
        try {
          if (this.kind === 'novel') {
            await pixiv.deleteNovelBookmark(ids[i]);
          } else {
            await pixiv.deleteBookmark(ids[i]);
            bookmarkState.setBookmarked(ids[i], false);
          }
          ok++;
        } catch (e) {
          failed++;
          logger.error(`batch unfavorite failed: ${ids[i]}, ${JSON.stringify(e)}`);
        }
      }
      let message: string;
      if (ok > 0 && failed > 0) {
        message = `已取消收藏 ${ok} 项，${failed} 项失败`;
      } else if (ok > 0) {
        message = `已取消收藏 ${ok} 项`;
      } else {
        message = '取消收藏失败，请稍后重试';
      }
      toastUtil.showToast({ message });
      logger.info(`batch unfavorite: ${ids.length} selected, ok=${ok}, failed=${failed}`);
      if (ok > 0 && this.onUnfavorited !== null) {
        this.onUnfavorited();
      }
    } finally {
      this.unfavoriting = false;
      this.progressText = '';
      this.runningOp = '';
      this.cancel();
    }
  }

  /** 批量下载所选作品（插画全页入队 / 动图入队 / 小说逐章保存） */
  async download(): Promise<void> {
    if (this.downloading || this.unfavoriting || this.selectedIds.size === 0) {
      return;
    }
    this.downloading = true;
    this.runningOp = 'download';
    try {
      if (this.kind === 'novel') {
        await this.downloadNovels();
      } else {
        await this.downloadIllusts();
      }
    } finally {
      this.downloading = false;
      this.progressText = '';
      this.runningOp = '';
      this.cancel();
    }
  }

  private async downloadIllusts(): Promise<void> {
    if (this.illustProvider === null) {
      return;
    }
    const list: PixivIllust[] = this.illustProvider();
    const selected = list.filter((i: PixivIllust) => this.selectedIds.has(i.id));
    let added = 0;
    let skippedPages = 0;
    for (let i = 0; i < selected.length; i++) {
      this.progressText = `${i + 1}/${selected.length}`;
      const result: IllustBatchResult = await downloaderVM.addIllustBatchTask(_PixState.Context, selected[i]);
      added += result.added;
      skippedPages += result.skipped;
    }
    let message: string;
    if (added > 0 && skippedPages > 0) {
      message = `${added} 项已加入下载队列，${skippedPages} 项已下载过`;
    } else if (added > 0) {
      message = `${added} 项已加入下载队列`;
    } else {
      message = '所选作品均已下载过';
    }
    toastUtil.showToast({ message });
    logger.info(`batch download enqueued: ${selected.length} illusts, added=${added}, skipped=${skippedPages}`);
  }

  private async downloadNovels(): Promise<void> {
    if (this.novelProvider === null) {
      return;
    }
    const selected: PixivNovel[] = this.novelProvider()
      .filter((n: PixivNovel) => this.selectedIds.has(n.id));
    let added = 0;
    let skipped = 0;
    let failed = 0;
    for (let i = 0; i < selected.length; i++) {
      this.progressText = `${i + 1}/${selected.length}`;
      const result: NovelBatchResult = await downloaderVM.addNovelBatchTask(_PixState.Context, selected[i]);
      if (result === 'added') {
        added++;
      } else if (result === 'skipped') {
        skipped++;
      } else {
        failed++;
      }
    }
    let message: string;
    if (added > 0 && skipped > 0) {
      message = `${added} 篇小说已保存，${skipped} 篇已下载过`;
    } else if (added > 0) {
      message = `${added} 篇小说已保存至下载目录`;
    } else if (skipped > 0) {
      message = '所选小说均已下载过';
    } else {
      message = '保存失败，请稍后重试';
    }
    if (failed > 0) {
      message = `${message}，${failed} 篇失败`;
    }
    toastUtil.showToast({ message });
    logger.info(`batch novel download: ${selected.length} novels, added=${added}, skipped=${skipped}, failed=${failed}`);
  }
}

export const batchSelect = new BatchSelectSession();

/** 底部悬浮批量操作条 */
@ComponentV2
struct BatchSelectBar {
  build() {
    Row({ space: 12 }) {
      SymbolGlyph($r('sys.symbol.xmark'))
        .fontSize(15)
        .fontColor([$r('sys.color.font_secondary')])
        .padding(8)
        .onClick(() => {
          batchSelect.cancel();
        })
      Text(`已选 ${batchSelect.count}`)
        .fontSize(13)
        .fontColor($r('sys.color.font_primary'))
      Text(batchSelect.listLength > 0 && batchSelect.count >= batchSelect.listLength ? '清空' : '全选')
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .onClick(() => {
          batchSelect.toggleAll();
        })
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.circle_and_arrow_down_fill'))
          .fontSize(18)
          .fontColor([Color.White])
        Text(batchSelect.progressText !== '' && batchSelect.runningOp === 'download' ? batchSelect.progressText : '下载')
          .fontSize(14)
          .fontColor(Color.White)
      }
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .backgroundColor(PixState.currentThemeColor)
      .borderRadius(20)
      .opacity(batchSelect.count > 0 ? 1 : 0.5)
      .onClick(() => {
        batchSelect.download();
      })
      if (batchSelect.withUnfavorite) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.trash'))
            .fontSize(16)
            .fontColor([Color.White])
          Text(batchSelect.progressText !== '' && batchSelect.runningOp === 'unfavorite' ? batchSelect.progressText : '取消收藏')
            .fontSize(14)
            .fontColor(Color.White)
        }
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })
        .backgroundColor('#E84026')
        .borderRadius(20)
        .opacity(batchSelect.count > 0 ? 1 : 0.5)
        .onClick(() => {
          batchSelect.unfavorite();
        })
      }
    }
    .padding({ left: 10, right: 12, top: 8, bottom: 8 })
    .backgroundColor($r('sys.color.comp_background_primary'))
    .borderRadius(28)
    .shadow({
      radius: 20,
      color: '#28000000',
      offsetX: 0,
      offsetY: 6
    })
  }
}

@Builder
export function BatchBarBuilder(_session: BatchSelectSession) {
  BatchSelectBar()
}
