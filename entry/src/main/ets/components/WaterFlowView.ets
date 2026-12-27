import { PixState, _PixState } from "../entryability/AppState"
import { PixivIllust } from "../services/PixivTypes"
import { WaterFlowColumnsTemplate } from "../common/utils/breakpoint/BreakPoint"
import { CardUtil } from "../common/utils/CardUtil"
import { createLogger } from "../common/utils/Logger"
import { PixivImageComponent } from "./PixivImage"
import { appSettings } from "../common/entity/SettingsModel"
import { bookmarkState } from "../common/entity/BookmarkState"
import { ImageUtils } from '../common/utils/ImageUtils';
import { FunctionConstants } from "../common/constants/FunctionConstants"
import { isAIIllust, isUgoiraIllust } from "../common/utils/IllustUtils"
import { EmptyStateView } from "./CommonWidgets"
import { batchSelect } from "./BatchSelect"
import { pixiv } from "../services/PixivService"
import { toastUtil } from "../common/utils/ToastUtils"

const logger = createLogger('WaterFlowView')


/**
 * 瀑布流视图
 */
@ComponentV2
export struct WaterFlowView {

  @Param contentEndOffset: number = 0
  @Param illustList: PixivIllust[] = []
  @Param nestedScroll: NestedScrollOptions | undefined = undefined
  /** 外部滚动器（用于标题栏联动等场景） */
  @Param scroller: Scroller | undefined = undefined
  /** 空态文案（传入后列表为空时展示空态视图） */
  @Param emptyText: ResourceStr | undefined = undefined
  @Param emptyIcon: Resource = $r('sys.symbol.picture_slash')
  /** 是否在卡片上显示收藏角标（收藏页内已全为收藏，可关闭） */
  @Param showBookmarkBadge: boolean = true
  /** 嵌套非自滚场景可传 false 关闭瀑布流裁剪以保留卡片阴影；自身滚动页保持 true */
  @Param clipContent: boolean = true
  /** 是否支持长按进入批量选择模式 */
  @Param enableBatchSelect: boolean = true
  /** 批量选择条是否附加「取消收藏」按钮（收藏管理页使用） */
  @Param batchWithUnfavorite: boolean = false

  @Event onCardClick: (illust: PixivIllust) => void
  @Event onReachEnd: () => void
  /** 批量取消收藏成功后的刷新回调 */
  @Event onBatchUnfavorited: () => void = () => {}
  /** 可视区索引范围回调（onScrollIndex 转发）：详情页返回定位的"目标仍在页面内"跳过判断 */
  @Event onVisibleRange: (start: number, end: number) => void = (_start: number, _end: number) => {}

  aboutToDisappear(): void {
    if (batchSelect.active && batchSelect.kind === 'illust') {
      batchSelect.cancel()
    }
  }

  build() {
    Stack() {
      WaterFlow({ scroller: this.scroller }) {
        ForEach(this.illustList, (illust: PixivIllust) => {
          FlowItem() {
            Column() {
              Stack() {
                PixivImageComponent({
                  showHTips: showHTips(illust),
                  showAISign: isAIIllust(illust),
                  showGifSign: isUgoiraIllust(illust),
                  imageUrl: ImageUtils.getImageUrlByQuality(illust.image_urls, appSettings.image_preview_quality),
                  imageObjectFit: ImageFit.Auto,
                  imageBorder: appSettings.show_illust_title ? undefined : { radius: 16 },
                  pageCount: illust.page_count,
                })
                  .id(CardUtil.getFlowItemIdByIndex(illust.id))
                  .overlay(this.BookmarkBadge(illust), { align: Alignment.BottomEnd })

                // 批量选择态遮罩与勾选徽标
                if (batchSelect.active && batchSelect.kind === 'illust') {
                  this.BatchSelectOverlay(illust.id)
                }
              }
              .width('100%')

              // 可选信息行：标题 / 作者 / 快捷收藏（偏好设置中开启）
              if (appSettings.show_illust_title) {
                this.CardInfoRow(illust)
              }
            }
            .width('100%')
            .borderRadius(16)
            .clip(true)
            .backgroundColor(appSettings.show_illust_title ? $r('app.color.card_bg') : Color.Transparent)
          }
          .clip(true)
          .stateStyles({
            pressed: { .opacity(0.85) },
            normal: { .opacity(1) }
          })
          .onClick(() => {
            if (batchSelect.active && batchSelect.kind === 'illust') {
              batchSelect.toggle(illust.id)
              return
            }
            this.onCardClick(illust)
          })
          .gesture(
            LongPressGesture({ repeat: false, duration: 400 })
              .onAction(() => {
                if (!this.enableBatchSelect) return
                if (batchSelect.active && batchSelect.kind === 'illust') {
                  batchSelect.toggle(illust.id)
                  return
                }
                batchSelect.activate(
                  this.getUIContext(),
                  () => this.illustList,
                  illust.id,
                  this.batchWithUnfavorite
                    ? { withUnfavorite: true, onUnfavorited: () => this.onBatchUnfavorited() }
                    : undefined
                )
              })
          )
        }, (illust: PixivIllust) => `${illust.id}${illust.title}`)
      }
      .rowsGap(appSettings.show_illust_title ? 10 : 5)
      .columnsGap(10)
      .clip(this.clipContent)
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .nestedScroll(this.nestedScroll)
      .margin({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      .contentEndOffset(PixState.bottomRectHeight + this.contentEndOffset)
      .columnsTemplate(WaterFlowColumnsTemplate(PixState.widthBp)) // 瀑布流列数
      .onReachEnd(() => {
        logger.debug('滚动到瀑布流底部，开始加载更多');
        this.onReachEnd()
      })
      .onScrollIndex((start: number, end: number) => {
        this.onVisibleRange(start, end)
      })

      if (this.emptyText !== undefined && this.illustList.length === 0) {
        EmptyStateView({
          icon: this.emptyIcon,
          message: this.emptyText
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 批量选择态覆盖层 */
  @Builder
  BatchSelectOverlay(illustId: number) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(batchSelect.selectedIds.has(illustId) ? '#4D0096FA' : '#26000000')
      Row() {
        SymbolGlyph(batchSelect.selectedIds.has(illustId)
          ? $r('sys.symbol.checkmark_circle_fill')
          : $r('sys.symbol.circle'))
          .fontSize(22)
          .fontColor([batchSelect.selectedIds.has(illustId) ? PixState.currentThemeColor : Color.White])
      }
      .padding(6)
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
  }

  /** 可选卡片信息行：标题、画师名与一键收藏 */
  @Builder
  CardInfoRow(illust: PixivIllust) {
    Row({ space: 6 }) {
      Column({ space: 2 }) {
        Text(illust.title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(illust.user?.name || '')
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph(bookmarkState.isBookmarked(illust) ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
        .fontSize(18)
        .fontColor([bookmarkState.isBookmarked(illust) ? '#FF3B30' : $r('sys.color.font_tertiary')])
        .padding(4)
        .onClick(() => {
          this.quickToggleBookmark(illust)
        })
    }
    .width('100%')
    .padding({ left: 10, right: 8, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
  }

  private async quickToggleBookmark(illust: PixivIllust): Promise<void> {
    const currentlyBookmarked = bookmarkState.isBookmarked(illust)
    try {
      if (currentlyBookmarked) {
        await pixiv.deleteBookmark(illust.id)
        illust.is_bookmarked = false
        bookmarkState.setBookmarked(illust.id, false)
      } else {
        await pixiv.addBookmark(illust.id, appSettings.private_collecting ? 'private' : 'public')
        illust.is_bookmarked = true
        bookmarkState.setBookmarked(illust.id, true)
      }
    } catch (e) {
      logger.error(`quickToggleBookmark failed: ${illust.id}, ${JSON.stringify(e)}`)
      toastUtil.showToast({ message: '操作失败' })
    }
  }

  /** 收藏角标：右下角红心，会话内收藏/取消后即时刷新（展示信息行时避免重复红心） */
  @Builder
  BookmarkBadge(illust: PixivIllust) {
    if (this.showBookmarkBadge && !appSettings.show_illust_title && bookmarkState.isBookmarked(illust)) {
      Row() {
        SymbolGlyph($r('sys.symbol.heart_fill'))
          .fontSize(14)
          .fontColor(['#FF3B30'])
      }
      .padding(5)
      .borderRadius(14)
      .backgroundColor('#40000000')
      .margin({ right: 6, bottom: 6 })
    }
  }

}

function showHTips(illust: PixivIllust): boolean {
  if (appSettings.show_H) return false
  if (!illust.tags || illust.tags.length === 0) return false;
  const aiTagNames = FunctionConstants.R18_TAG;
  return illust.tags.some(tag => aiTagNames.includes(tag.name))
}
