/**
 * 详情页返回瀑布流的「幕后静默预就位」定位工具（七个瀑布流入口共用）。
 *
 * 核心原则：
 * 1. 绝不在页面返回后再触发带动画的 scrollToIndex（避免 ArkUI 不可打断的平滑滚动与用户手指抢手）。
 * 2. 在详情页浏览（Swiper.onChange）或退场前（NavDestination.onWillDisappear）的幕后遮挡期，
 *    使用 smooth = false + ScrollAlign.CENTER 瞬时居中对齐。
 * 3. 跨 Tab 未挂载时挂起待消费索引，在 WaterFlowView.onAppear 同步消费；用户落指瞬间（TouchType.Down）
 *    立即作废任何未消费的待定位标记，物理级杜绝抢手。
 */

/**
 * 最小滚动器接口（方便单元测试注入 mock，Scroller 天然满足该结构）
 */
export interface IFlowScroller {
  scrollToIndex(value: number, smooth?: boolean, align?: ScrollAlign): void;
  currentOffset(): OffsetResult | undefined;
}

/**
 * 单个瀑布流的定位槽位：封装 scroller、可视区范围与待消费定位状态
 */
export class FlowScrollSlot {
  readonly scroller: Scroller;
  visStart: number = 0;
  visEnd: number = -1;

  private attached: boolean = false;
  private pendingIdx: number = -1;
  private pendingBeforeScroll?: () => void;
  private readonly customScroller?: IFlowScroller;

  constructor(customScroller?: IFlowScroller) {
    this.scroller = new Scroller();
    this.customScroller = customScroller;
  }

  private get targetScroller(): IFlowScroller {
    return this.customScroller ?? this.scroller;
  }

  recordVisibleRange(start: number, end: number): void {
    this.visStart = start;
    this.visEnd = end;
  }

  onAttach(): void {
    this.attached = true;
    this.consumePending();
  }

  onDetach(): void {
    this.attached = false;
  }

  cancelPendingByUser(): void {
    this.pendingIdx = -1;
    this.pendingBeforeScroll = undefined;
  }

  isScrollerReady(): boolean {
    if (this.attached) {
      return true;
    }
    try {
      return this.targetScroller.currentOffset() !== undefined;
    } catch (_e) {
      return false;
    }
  }

  /**
   * 幕后静默对齐到目标索引：
   * - 目标已在可视区内：不动作，返回 false
   * - 滚动器已就绪：立即无动画居中对齐，返回 true
   * - 滚动器未挂载（如跨 Tab 远端页）：记录待消费索引，返回 true
   */
  alignToIndex(idx: number, beforeScroll?: () => void, forceDefer: boolean = false): boolean {
    if (idx < 0) {
      return false;
    }
    if (!forceDefer && this.visEnd >= this.visStart && idx >= this.visStart && idx <= this.visEnd) {
      this.cancelPendingByUser();
      return false;
    }
    if (!forceDefer && this.isScrollerReady()) {
      this.cancelPendingByUser();
      beforeScroll?.();
      this.targetScroller.scrollToIndex(idx, false, ScrollAlign.CENTER);
      return true;
    }
    this.pendingIdx = idx;
    this.pendingBeforeScroll = beforeScroll;
    return true;
  }

  consumePending(): boolean {
    if (this.pendingIdx < 0 || !this.isScrollerReady()) {
      return false;
    }
    const idx = this.pendingIdx;
    const beforeScroll = this.pendingBeforeScroll;
    this.pendingIdx = -1;
    this.pendingBeforeScroll = undefined;
    beforeScroll?.();
    this.targetScroller.scrollToIndex(idx, false, ScrollAlign.CENTER);
    return true;
  }
}

/**
 * 详情页返回不同作品时的「微呼吸聚焦高亮」状态（纯视觉提示，不阻塞手势、不触发重排）
 */
@ObservedV2
export class FlowHighlightState {
  @Trace activeId: number = -1;
  @Trace pulseOpacity: number = 0;

  private fadeTimer: number = -1;
  private clearTimer: number = -1;

  trigger(illustId: number): void {
    this.clearTimers();
    if (illustId <= 0) {
      this.activeId = -1;
      this.pulseOpacity = 0;
      return;
    }
    this.activeId = illustId;
    this.pulseOpacity = 1;
    this.fadeTimer = setTimeout(() => {
      this.fadeTimer = -1;
      this.pulseOpacity = 0;
    }, 260);
    this.clearTimer = setTimeout(() => {
      this.clearTimer = -1;
      this.activeId = -1;
    }, 680);
  }

  clear(): void {
    this.clearTimers();
    this.activeId = -1;
    this.pulseOpacity = 0;
  }

  private clearTimers(): void {
    if (this.fadeTimer !== -1) {
      clearTimeout(this.fadeTimer);
      this.fadeTimer = -1;
    }
    if (this.clearTimer !== -1) {
      clearTimeout(this.clearTimer);
      this.clearTimer = -1;
    }
  }
}

export const flowHighlightState = new FlowHighlightState();
