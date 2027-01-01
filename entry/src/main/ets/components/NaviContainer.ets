import UIConstants from "../common/constants/UIConstants"
import { PixState } from "../entryability/AppState"
import { KeyCode } from "@kit.InputKit"
import { LongTakeAnimationProperties } from "../common/utils/customtransition/LongTakeAnimationProperties"
import { SnapShotUtils } from "../common/utils/SnapShotUtils"


@ComponentV2
export struct NaviContainer {

  @Param title: ResourceStr | undefined = undefined
  @Param subTitle: ResourceStr = ''

  @Param showMenu: boolean = false
  @Param hideTitleBar: boolean = false

  @Param transitionEffect?: TransitionEffect = undefined
  /** 可选一镜到底共享元素转场属性（由卡片点击进入详情页时传入） */
  @Param longTake?: LongTakeAnimationProperties = undefined

  /** 内容区是否已滚动（由页面滚动回调驱动），控制标题栏毛玻璃渐入 */
  @Param contentScrolled: boolean = false
  /** 是否启用标题栏滚动联动毛玻璃 */
  @Param enableTitleBlur: boolean = true

  @BuilderParam menusBuilder?: () => void
  @BuilderParam content: () => void;

  @Param buttons: NavigationMenuItem[] = []

  private pageStack: NavPathStack = new NavPathStack()

  @Event onReady: (ctx: NavDestinationContext) => void = () => {}
  @Event onBackPressed: () => boolean = () => false
  @Event onNaviWillDisappear: () => void = () => {}
  @Event onNaviDisAppear: () => void = () => {}
  @Event onNaviShown: () => void = () => {}
  @Event onNaviHidden: () => void = () => {}

  private get showBlurBar(): boolean {
    return this.enableTitleBlur && !this.hideTitleBar && this.title !== undefined
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.Top }) {
        // 滚动联动毛玻璃标题栏背景层（不拦截点击）
        if (this.showBlurBar) {
          Row()
            .width('100%')
            .height(PixState.topRectHeight + 56)
            .backgroundBlurStyle(BlurStyle.Thin, {
              colorMode: ThemeColorMode.SYSTEM,
              adaptiveColor: AdaptiveColor.DEFAULT
            })
            .border({ width: { bottom: 0.5 }, color: $r('sys.color.comp_divider') })
            .opacity(this.contentScrolled ? 1 : 0)
            .animation({ duration: 250, curve: Curve.Ease })
            .hitTestBehavior(HitTestMode.None)
        }
        Column() {
          if (this.menusBuilder) {
            Row().height(1).width('100%')
              .bindContextMenu(this.showMenu!!, this.menusBuilder,
                {
                  placement: PixState.widthBp < 2 ? Placement.LeftBottom : Placement.BottomRight,
                })
          }
          Column() {
            this.content()
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Start)
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .backgroundColor($r('sys.color.background_primary'))
        .opacity(this.longTake?.isActive ? this.longTake.postPageOpacity : 1)

        // 共享元素一镜到底截图过渡层（仅在转场动画期间短暂叠加显示）
        if (this.longTake?.isActive && SnapShotUtils.pixelMap && this.longTake.snapShotOpacity > 0) {
          Image(SnapShotUtils.pixelMap)
            .size(this.longTake.snapShotSize)
            .objectFit(ImageFit.Auto)
            .position({ x: this.longTake.snapShotPositionX, y: this.longTake.snapShotPositionY })
            .opacity(this.longTake.snapShotOpacity)
            .hitTestBehavior(HitTestMode.None)
        }
      }
      .width(this.longTake?.isActive ? this.longTake.clipWidth : '100%')
      .height(this.longTake?.isActive ? this.longTake.clipHeight : '100%')
      .borderRadius(this.longTake?.isActive ? this.longTake.radius : 0)
      .clip(this.longTake?.isActive ?? false)
      .scale(this.longTake?.isActive ? { x: this.longTake.scaleValue, y: this.longTake.scaleValue } : { x: 1, y: 1 })
      .translate(this.longTake?.isActive ? { x: this.longTake.translateX, y: this.longTake.translateY } : { x: 0, y: 0 })
    }
    .backgroundColor(this.longTake?.isActive ? this.longTake.navDestinationBgColor : $r('sys.color.background_primary'))
    .height('100%')
    .hideToolBar(true)
    .menus(this.buttons)
    .hideTitleBar(this.hideTitleBar || !this.title)
    .transition(this.transitionEffect)
    .padding((this.hideTitleBar || !this.title) ? undefined : { top: PixState.topRectHeight || 12 })
    .title({ main: this.title, sub: this.subTitle }, { backgroundColor: Color.Transparent })
    .onBackPressed(() => {
      return this.onBackPressed()
    })
    // NavDestination 即将销毁（转场动画开始前）同步触发
    .onWillDisappear(() => {
      this.onNaviWillDisappear()
    })
    // NavDestination 销毁（pop 完成）时向外转发，供页面做返回清理
    .onDisAppear(() => {
      this.onNaviDisAppear()
    })
    .onShown(() => {
      this.onNaviShown()
    })
    .onHidden(() => {
      this.onNaviHidden()
    })
    .onKeyEvent((event: KeyEvent) => {
      if (event.type === KeyType.Down) {
        if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
          if (!this.onBackPressed()) {
            this.pageStack.pop()
          }
        }
      }
    })
    .onReady((ctx: NavDestinationContext) => {
      this.pageStack = ctx.pathStack
      this.onReady(ctx)
    })
    .animation({ duration: UIConstants.AnimationSpeed_300, curve: Curve.Ease })
  }

}
