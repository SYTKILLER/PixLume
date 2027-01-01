import { PixivNovel, PixivTag } from '../services/PixivTypes'
import { PixivImageComponent } from './PixivImage'
import { PixState } from '../entryability/AppState'
import { NovelDetailParams } from '../common/entity/DetailEntity'
import { batchSelect } from './BatchSelect'


/**
 * 小说列表视图
 */
@ComponentV2
export struct NovelListView {

  @Param novelList: PixivNovel[] = []
  @Param contentEndOffset: number = 0
  @Param nestedScroll: NestedScrollOptions | undefined = undefined
  /** 最小高度：内容较短时补齐视口剩余空间，避免外层列表滚动位置回钳（嵌套滚动场景） */
  @Param minHeight: number = 0
  /** 是否支持长按进入批量选择模式 */
  @Param enableBatchSelect: boolean = true
  /** 批量选择条是否附加「取消收藏」按钮（收藏管理页使用） */
  @Param batchWithUnfavorite: boolean = false
  @Event onItemClick: (novel: PixivNovel) => void = () => {}
  @Event onReachEnd: () => void
  @Event onBatchUnfavorited: () => void = () => {}

  aboutToDisappear(): void {
    if (batchSelect.active && batchSelect.kind === 'novel') {
      batchSelect.cancel()
    }
  }

  build() {
    List({ space: 0 }) {
      ForEach(this.novelList, (novel: PixivNovel) => {
        ListItem() {
          this.NovelItem(novel)
        }
      }, (novel: PixivNovel) => novel.id.toString())
    }
    .width('100%')
    .layoutWeight(1)
    .constraintSize({ minHeight: this.minHeight })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .nestedScroll(this.nestedScroll)
    .contentEndOffset(PixState.bottomRectHeight + this.contentEndOffset)
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
    // 分割线留出左侧封面的位置：左边距 = 图片宽70 + 左右间距12 + 列表左margin
    .divider({ strokeWidth: 0.5, color: $r('sys.color.comp_divider'), startMargin: 100, endMargin: 16 })
    .onReachEnd(() => {
      this.onReachEnd()
    })
  }

  @Builder NovelItem(novel: PixivNovel) {
    Row({ space: 12 }) {
      // 批量选择态左侧复选图标
      if (batchSelect.active && batchSelect.kind === 'novel') {
        SymbolGlyph(batchSelect.selectedIds.has(novel.id)
          ? $r('sys.symbol.checkmark_circle_fill')
          : $r('sys.symbol.circle'))
          .fontSize(22)
          .fontColor([batchSelect.selectedIds.has(novel.id)
            ? PixState.currentThemeColor
            : $r('sys.color.font_tertiary')])
      }

      // 左侧封面
      PixivImageComponent({
        imageUrl: novel.image_urls?.medium || '',
        imageWidth: 70,
        imageHeight: 90,
        imageBorder: { radius: 8 }
      })

      // 右侧信息
      Column({ space: 4 }) {
        // 标题
        Text(novel.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%') // 强制占满父容器宽度，防止长标题撑开列

        // 标签 (取前几个展示)
        if (novel.tags && novel.tags.length > 0) {
          Row({ space: 4 }) {
            ForEach(novel.tags.slice(0, 4), (tag: PixivTag) => {
              Text(`#${tag.name}`)
                .fontSize(11)
                .fontColor(PixState.currentThemeColor)
                .maxLines(1) // 防止标签名字过长换行
                .constraintSize({ maxWidth: '40%' }) // 限制单个标签最大宽度
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }, (tag: PixivTag, index: number) => `${tag.name}_${index}`)
          }
          .width('100%')
        }

        // 作者与字数
        Row({ space: 8 }) {
          Text(novel.user?.name || '')
            .fontSize(12)
            .fontColor($r('sys.color.font_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1) // 占据剩余空间，超长时省略号截断

          if (novel.text_length) {
            Text($r('app.string.num_words', novel.text_length))
              .fontSize(11)
              .fontColor($r('sys.color.font_tertiary'))
              .flexShrink(0)
          }
        }
        .width('100%')
        .margin({ top: 2 })

        // 系列信息
        if (novel.series && novel.series.title) {
          Text() {
            Span($r('app.string.series'))
            Span('：')
            Span(novel.series.title)
          }
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
          .width('100%')
        }
      }
      .layoutWeight(1) // 占据剩余空间
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
    .backgroundColor(batchSelect.active && batchSelect.kind === 'novel' && batchSelect.selectedIds.has(novel.id)
      ? '#140096FA'
      : Color.Transparent)
    .borderRadius(8)
    .onClick(() => {
      if (batchSelect.active && batchSelect.kind === 'novel') {
        batchSelect.toggle(novel.id)
        return
      }
      const params: NovelDetailParams = {
        id: novel.id,
      };
      // 执行跳转
      PixState.pageStack.pushPathByName('novel_detail', params, true);
      this.onItemClick(novel)
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction(() => {
          if (!this.enableBatchSelect) return
          if (batchSelect.active && batchSelect.kind === 'novel') {
            batchSelect.toggle(novel.id)
            return
          }
          batchSelect.activateNovel(
            this.getUIContext(),
            () => this.novelList,
            novel.id,
            this.batchWithUnfavorite
              ? { withUnfavorite: true, onUnfavorited: () => this.onBatchUnfavorited() }
              : undefined
          )
        })
    )
  }

}
