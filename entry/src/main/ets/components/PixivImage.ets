import { ImageKnifeComponent, DownSamplingStrategy } from "@ohos/imageknifepro";
import { appSettings, UISettings } from "../common/entity/SettingsModel";
import { ConfigurationConstant } from "@kit.AbilityKit";


@ComponentV2
export struct PixivImageComponent {

  @Param @Require imageUrl: string;
  @Param needMask: boolean = false
  @Param needClick: boolean = false
  @Param showAISign: boolean = false
  @Param showGifSign: boolean = false
  @Param showHTips: boolean = false
  /** 屏蔽占位：命中屏蔽关键词时不加载网络图，仅显示提示（命中词由数据层写入 blockedTags） */
  @Param blockedTags: string[] | undefined = undefined
  /** 作品页数：>1 时左下角显示页数角标（参考 Shaft） */
  @Param pageCount: number = 0

  @Param imageID: string | undefined = undefined
  @Param imageObjectFit: ImageFit = ImageFit.Cover
  @Param imageWidth: Length | undefined = undefined
  @Param imageHeight: Length | undefined = undefined
  @Param imageAspectRatio: number | undefined = undefined
  @Param imageBorder:  BorderOptions | undefined = undefined
  @Param placeholderSrc: ResourceStr = $rawfile('loading_placeholder.jpg')

  @Event progress:  (progress: number) => void
  @Event onImageLongPress: (url: string) => void
  @Event onImageClick?: (url: string) => void
  @Event onLoadListener: (width: number, height: number) => void

  /** 是否命中屏蔽关键词（数据层标记） */
  isBlocked(): boolean {
    return this.blockedTags !== undefined && this.blockedTags.length > 0
  }

  build() {
    Stack() {
      if (this.isBlocked()) {
        // 屏蔽占位：不渲染网络图组件，避免加载真实图片
        this.BlockedPlaceholder()
      } else {
        ImageKnifeComponent({
          imageKnifeOption: {
            loadSrc: this.imageUrl,
            // 加载中显示的占位图
            placeholderSrc: this.placeholderSrc,
            // 加载失败显示的错误图
            errorSrc: $rawfile('loading_failed.jpg'),
            // 图片缩放模式
            objectFit: this.imageObjectFit,
            // 开启降采样，减少内存占用
            downSampling: DownSamplingStrategy.FIT_CENTER_QUALITY,
            progressListener: (progress: number) => {
              // console.log('下载进度：' + progress + '%')
              this.progress(progress)
            },
            onLoadListener: {
              onLoadSuccess: (info) => {
                this.onLoadListener(info.componentWidth, info.componentHeight)
              }
            },
            border: this.imageBorder
          }
        })
          .id(this.imageID || this.imageUrl)
          .aspectRatio(this.imageAspectRatio)
          .size({ width: this.imageWidth, height: this.imageHeight })
          .foregroundBlurStyle(this.showHTips ? BlurStyle.Thick : BlurStyle.NONE,
            { colorMode: ThemeColorMode.SYSTEM, adaptiveColor: AdaptiveColor.DEFAULT, scale: 0.3 })
        if (this.needMask) {
          // 遮罩
          Row()
            .borderRadius(this.imageBorder?.radius)
            .aspectRatio(this.imageAspectRatio)
            .size({ width: this.imageWidth || '100%', height: this.imageHeight })
            .backgroundColor(UISettings.color_mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ? '#80000000' : '#40000000')
            .shadow({ radius: typeof this.imageBorder?.radius == 'number' ? this.imageBorder.radius: undefined,
              color: UISettings.color_mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ? '#000000' : '#aaaaaa',
              offsetX: 6, offsetY: 6
            })
        }
        if (this.showAISign && appSettings.show_ai_sign) {
          Text('AI')
            .padding(2)
            .borderRadius(2)
            .fontColor(Color.White)
            .backgroundColor('#40000000')
            .offset({ x: -6, y: 5 })
        }
        // GIF 角标：与 AI 角标同位（TopEnd），两者同现时向下错开
        if (this.showGifSign) {
          Text('GIF')
            .padding(2)
            .borderRadius(2)
            .fontColor(Color.White)
            .backgroundColor('#40000000')
            .offset({ x: -6, y: this.showAISign && appSettings.show_ai_sign ? 31 : 5 })
        }
      }
    }
    .hitTestBehavior(this.needClick ? HitTestMode.Default : HitTestMode.None)
    .alignContent(Alignment.TopEnd)
    .onClick(() => {
      if (this.onImageClick)
      this.onImageClick(this.imageUrl)
    })
    // 页数角标：左下角，与右上角 AI/GIF 角标互不干扰（屏蔽占位时同样显示，保持卡片信息完整）
    .overlay(this.PageCountBadge(), { align: Alignment.BottomStart })
  }

  /** 屏蔽占位：红色禁止图标 + 提示文案 + 命中关键词 */
  @Builder
  BlockedPlaceholder() {
    Column({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.exclamationmark_shield_fill'))
        .fontSize(30)
        .fontColor(['#FF3B30'])
      Text('已屏蔽关键词')
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('sys.color.font_secondary'))
      Text(this.blockedTags!!.join('、'))
        .fontSize(11)
        .maxLines(2)
        .textAlign(TextAlign.Center)
        .fontColor($r('sys.color.font_tertiary'))
        .padding({ left: 8, right: 8 })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .borderRadius(this.imageBorder?.radius)
    // 与真实图片同尺寸：有显式宽高用之，否则按 aspectRatio（无则 1:1 兜底）
    .aspectRatio(this.imageAspectRatio ?? 1)
    .size({ width: this.imageWidth, height: this.imageHeight })
  }

  /** 页数角标：左下角深色半透明胶囊（页数图标 + 数字），多图作品显示 */
  @Builder
  PageCountBadge() {
    if (this.pageCount > 1) {
      Row({ space: 3 }) {
        SymbolGlyph($r('sys.symbol.square_stack_3d_fill'))
          .fontSize(11)
          .fontColor([Color.White])
        Text(`${this.pageCount}`)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 6, right: 8, top: 3, bottom: 3 })
      .borderRadius(12)
      .backgroundColor('#66000000')
      .margin({ left: 6, bottom: 6 })
    }
  }

}
