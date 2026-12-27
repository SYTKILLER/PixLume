import { appSettings } from '../common/entity/SettingsModel';
import { PixState } from '../entryability/AppState';
import { ListColumnsTemplate, WaterFlowColumnsTemplate } from '../common/utils/breakpoint/BreakPoint';

/**
 * 通用骨架屏内容占位：
 * - 小说模式：左侧封面 + 右侧标题/标签/作者多列占位（列数同 NovelListView）
 * - 插画模式：瀑布流卡片占位（列数同 WaterFlowView）
 * 闪烁透明度由父组件驱动或使用默认呼吸动效。
 */
@ComponentV2
export struct SkeletonPlaceholder {
  /** 外部驱动的闪烁透明度（传入时使用外部值，不重复开定时器） */
  @Param blinkOpacity: number = -1;
  @Local innerOpacity: number = 0.85;
  private timerId: number = -1;

  aboutToAppear(): void {
    if (this.blinkOpacity < 0) {
      this.timerId = setInterval(() => {
        this.innerOpacity = this.innerOpacity > 0.6 ? 0.35 : 0.85;
      }, 850);
    }
  }

  aboutToDisappear(): void {
    if (this.timerId !== -1) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  private get activeOpacity(): number {
    return this.blinkOpacity >= 0 ? this.blinkOpacity : this.innerOpacity;
  }

  build() {
    if (appSettings.novel_mode) {
      List({ space: 12 }) {
        ForEach([1, 2, 3, 4, 5, 6], (index: number) => {
          ListItem() {
            Row({ space: 12 }) {
              Column()
                .width(70).height(90)
                .borderRadius(8)
                .opacity(this.activeOpacity)
                .backgroundColor($r('sys.color.comp_divider'))
                .animation({ duration: 800, curve: Curve.EaseInOut })
              Column({ space: 10 }) {
                Row()
                  .width('85%').height(16)
                  .borderRadius(4)
                  .opacity(this.activeOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
                Row({ space: 6 }) {
                  Row()
                    .width(64).height(12)
                    .borderRadius(6)
                    .opacity(this.activeOpacity)
                    .backgroundColor($r('sys.color.comp_divider'))
                    .animation({ duration: 800, curve: Curve.EaseInOut })
                  Row()
                    .width(44).height(12)
                    .borderRadius(6)
                    .opacity(this.activeOpacity)
                    .backgroundColor($r('sys.color.comp_divider'))
                    .animation({ duration: 800, curve: Curve.EaseInOut })
                }
                Row()
                  .width('55%').height(12)
                  .borderRadius(4)
                  .opacity(this.activeOpacity)
                  .backgroundColor($r('sys.color.comp_divider'))
                  .animation({ duration: 800, curve: Curve.EaseInOut })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding({ top: 12, bottom: 12 })
          }
        }, (index: number) => `novel_sk_${index}`)
      }
      .width('100%')
      .lanes(ListColumnsTemplate(PixState.widthBp), 12)
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      .scrollBar(BarState.Off)
    } else {
      Grid() {
        ForEach([220, 180, 250, 200, 240, 190, 210, 230, 180, 200, 240, 190],
          (height: number, index: number) => {
            GridItem() {
              Column()
                .width('100%')
                .height(height)
                .borderRadius(14)
                .opacity(this.activeOpacity)
                .backgroundColor($r('sys.color.comp_divider'))
                .animation({ duration: 800, curve: Curve.EaseInOut })
            }
          }, (height: number, index: number) => `illust_sk_${index}_${height}`)
      }
      .columnsTemplate(WaterFlowColumnsTemplate(PixState.widthBp))
      .columnsGap(10)
      .rowsGap(10)
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      .width('100%')
    }
  }
}
