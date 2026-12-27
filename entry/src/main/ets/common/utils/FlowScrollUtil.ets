/**
 * 详情页返回瀑布流的定位工具（七个瀑布流入口共用）。
 *
 * 目标条目仍在可视区内（浏览作品较少）时直接跳过，不触发自动滚动；
 * 屏幕外的目标直接平滑动画滚动到达，无瞬时跳转、无跳切感。
 */

/**
 * 滚动定位到最后浏览的条目。
 * @param scroller  瀑布流滚动器
 * @param idx       目标条目索引
 * @param visStart  当前可视区起始索引（WaterFlow.onScrollIndex 维护）
 * @param visEnd    当前可视区结束索引
 * @param beforeScroll 滚动前回调（双层结构页如首页/用户作品页用于先把外层 List 对到瀑布流区）
 */
export function scrollFlowToLastViewed(scroller: Scroller, idx: number, visStart: number, visEnd: number,
  beforeScroll?: () => void): void {
  // 目标仍在可视区内（浏览作品较少）：返回时原地可见，不触发自动滚动
  if (idx >= visStart && idx <= visEnd) {
    return
  }
  beforeScroll?.()
  // 直接平滑动画到达目标
  scroller.scrollToIndex(idx, true, ScrollAlign.START)
}
