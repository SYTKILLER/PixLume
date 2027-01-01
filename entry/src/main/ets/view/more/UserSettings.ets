import { FunctionConstants } from "../../common/constants/FunctionConstants"
import { CustomItemInfo, ItemActionType,
  ItemGroupData,
  makeItemGroups,
  MenuOption } from "../../common/entity/CusItemInfo"
import { appSettings, UISettings } from "../../common/entity/SettingsModel"
import { blockSettings } from "../../common/utils/BlockSettings"
import { networkModeManager } from "../../common/utils/network/NetworkModeManager"
import { ContinuationUtil } from "../../common/utils/ContinuationUtil"
import { accountSync } from "../../services/AccountSync"
import { requestWidgetRefresh, widgetService } from "../../common/utils/widget/WidgetService"
import { SettingsUtils } from "../../common/utils/SettingsUtils"
import { toastUtil } from "../../common/utils/ToastUtils"
import { CustomListItem } from "../../components/CusItemBuilder"
import { NaviContainer } from "../../components/NaviContainer"
import { PixState } from "../../entryability/AppState"
import { common } from "@kit.AbilityKit"


@Builder
export function UserSettingsBuilder() {
  UserSettings()
}

@ComponentV2
struct UserSettings {
  private pageStack: NavPathStack = new NavPathStack()
  // 内容区是否已滚动（驱动标题栏毛玻璃渐入）
  @Local contentScrolled: boolean = false

  // 落地页选项：小说模式下主页面签无排行榜，对应选项随之隐藏（索引值保持固定五页布局语义）
  private mainShowMenuOptions(): MenuOption[] {
    const options: MenuOption[] = [new MenuOption('0', $r('app.string.home'), $r('sys.symbol.house'))]
    if (!appSettings.novel_mode) {
      options.push(new MenuOption('1', $r('app.string.rank'), $r('sys.symbol.ranking_badge_bolt')))
    }
    options.push(
      new MenuOption('2', $r('app.string.trend'), $r('sys.symbol.picture_fill')),
      new MenuOption('3', $r('app.string.search'), $r('sys.symbol.curve_magnifyingglass')),
      new MenuOption('4', $r('app.string.more'), $r('sys.symbol.square_grid_2x2'))
    )
    return options
  }

  // 卡片图片来源选项：跟随排行页显示（当前插画/小说模式下用户勾选的榜单）+ 动态 + 推荐
  private cardSourceMenuOptions(): MenuOption[] {
    const options: MenuOption[] = [
      new MenuOption('recommend', $r('app.string.card_source_recommend')),
      new MenuOption('follow', $r('app.string.card_source_follow'))
    ]
    const novelMode = appSettings.novel_mode
    const modesTable = novelMode ? FunctionConstants.NOVEL_RANK_MODES : FunctionConstants.ILLUST_RANK_MODES
    const modes = novelMode
      ? (appSettings.novel_rank_modes.length > 0 ? appSettings.novel_rank_modes : Object.keys(modesTable))
      : (appSettings.rank_modes.length > 0 ? appSettings.rank_modes : Object.keys(modesTable))
    for (const key of modes) {
      // 与排行页编辑面板同规则：未开启"不可以瑟瑟"反向开关时不展示 R-18 榜单
      if (!appSettings.show_H && key.includes('r18')) continue
      options.push(new MenuOption(`rank:${key}`, modesTable[key] ?? key))
    }
    return options
  }

  private get itemList(): CustomItemInfo[] {
    return [
      // 网络
      new CustomItemInfo({ id: 'network', title: $r('app.string.network_settings'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.network_acceleration'),
        iconBg: '#007AFF',
        title: $r('app.string.network_and_proxy'),
        subtitle: networkModeManager.statusText,
        type: ItemActionType.ROUTER,
        id: 'network_settings',
        onChange: () => {
          this.pushTo('network_settings')
        }
      }),
      // 跨端协同
      new CustomItemInfo({ id: 'distributed', title: $r('app.string.distributed_settings'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.arrow_right_circle'),
        iconBg: '#34C759',
        title: $r('app.string.app_continuation'),
        subtitle: '手机与平板间无缝接续浏览作品详情',
        type: ItemActionType.TOGGLE,
        id: 'app_continuation',
        value: appSettings.app_continuation,
        onChange: (value) => {
          appSettings.app_continuation = value as boolean
          appSettings.save()
          ContinuationUtil.refreshContinueState()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.person_2_fill'),
        iconBg: '#5856D6',
        title: $r('app.string.account_sync'),
        subtitle: '同账号组网设备共享历史登录档案',
        type: ItemActionType.TOGGLE,
        id: 'account_sync',
        value: appSettings.account_sync,
        onChange: (value) => {
          appSettings.account_sync = value as boolean
          appSettings.save()
          if (appSettings.account_sync) {
            accountSync.onEnabled()
          }
        }
      }),
      // 通用设置
      new CustomItemInfo({ id: 'general', title: $r('app.string.general_settings'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.paintpalette_fill'),
        iconBg: '#AF52DE',
        title: $r('app.string.color_mode'),
        type: ItemActionType.MENU,
        id: 'color_mode',
        value: UISettings.color_mode.toString(), // 默认跟随系统
        menuOptions: [
          new MenuOption('1', $r('app.string.light_mode')),
          new MenuOption('0', $r('app.string.dark_mode')),
          new MenuOption('-1', $r('app.string.follow_system'))
        ],
        onChange: (value) => {
          UISettings.color_mode = Number(value)
          SettingsUtils.setColorMode()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.Language_arrow_2_circlepath'),
        iconBg: '#0096FA',
        title: $r('app.string.language'),
        type: ItemActionType.MENU,
        id: 'language',
        value: UISettings.language,
        menuOptions: [
          new MenuOption('zh-CN', $r('app.string.zh_cn')),
          new MenuOption('en', 'English')
        ],
        onChange: (value) => {
          UISettings.language = value as string
          SettingsUtils.setLanguage()
        }
      }),
      // 浏览与展示
      new CustomItemInfo({ id: 'display', title: $r('app.string.browse_and_show'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.doc_plaintext_fill'),
        iconBg: '#3478F6',
        title: $r('app.string.image_preview_quality'),
        type: ItemActionType.MENU,
        id: 'image_preview_quality',
        value:  appSettings.image_preview_quality,
        menuOptions: FunctionConstants.IMAGE_QUALITY_MENU,
        onChange: (value) => {
          appSettings.image_preview_quality = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.picture_fill'),
        iconBg: '#FF9500',
        title: $r('app.string.image_detail_quality'),
        type: ItemActionType.MENU,
        id: 'image_detail_quality',
        value: appSettings.image_detail_quality,
        menuOptions: FunctionConstants.IMAGE_QUALITY_MENU,
        onChange: (value) => {
          appSettings.image_detail_quality = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.fullscreen'),
        iconBg: '#34C759',
        title: $r('app.string.image_view_quality'),
        type: ItemActionType.MENU,
        id: 'image_view_quality',
        value: appSettings.image_view_quality,
        menuOptions: FunctionConstants.IMAGE_QUALITY_MENU,
        onChange: (value) => {
          appSettings.image_view_quality = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.heart_house_fill'),
        iconBg: '#FF3B30',
        title: $r('app.string.main_show'),
        type: ItemActionType.MENU,
        id: 'main_show',
        value: UISettings.main_show,
        menuOptions: this.mainShowMenuOptions(),
        onChange: (value) => {
          UISettings.main_show = value as string
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.camera_macro_slash_circle'),
        iconBg: '#8E8E93',
        title: '不可以瑟瑟',
        type: ItemActionType.TOGGLE,
        id: 'no_H',
        value: !appSettings.show_H,
        onChange: (value) => {
          const disallowR18 = value as boolean
          if (disallowR18) {
            toastUtil.showToast({ message: '不可以瑟瑟哦' })
          } else {
            toastUtil.showToast({ message: '可以瑟瑟' })
          }
          appSettings.show_H = !disallowR18
          // 关闭 R-18 时若桌面卡片来源为 R-18 榜单则回退到推荐
          if (!appSettings.show_H && appSettings.card_image_source.includes('r18')) {
            appSettings.card_image_source = 'recommend'
          }
          appSettings.save().then(() => {
            const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined
            if (ctx) {
              if (!appSettings.show_H) {
                widgetService.clearSharedCache(ctx)
              }
              requestWidgetRefresh(ctx)
            }
          })
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.square_and_square'),
        iconBg: '#5AC8FA',
        title: $r('app.string.swiper_browsing'),
        type: ItemActionType.TOGGLE,
        id: 'swiper_browsing',
        value: appSettings.swiper_browsing,
        onChange: (value) => {
          appSettings.swiper_browsing = value as boolean
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.ai_edit'),
        iconBg: '#00C7BE',
        title: $r('app.string.display_ai_tag'),
        type: ItemActionType.TOGGLE,
        id: 'sign_ai',
        value: appSettings.show_ai_sign,
        onChange: (value) => {
          appSettings.show_ai_sign = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.doc_plaintext'),
        iconBg: '#5856D6',
        title: $r('app.string.show_illust_title'),
        type: ItemActionType.TOGGLE,
        id: 'show_illust_title',
        value: appSettings.show_illust_title,
        onChange: (value) => {
          appSettings.show_illust_title = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.exclamationmark_shield_fill'),
        iconBg: '#FF3B30',
        title: '屏蔽AI生成作品',
        type: ItemActionType.TOGGLE,
        id: 'block_ai',
        value: appSettings.block_ai_illust,
        onChange: (value) => {
          appSettings.block_ai_illust = value as boolean
          // 同步服务层镜像（.ts 数据层无法读 appSettings），即时生效
          blockSettings.blockAI = appSettings.block_ai_illust
          appSettings.save()
        }
      }),
      // 个人偏好
      new CustomItemInfo({ id: 'download', title: $r('app.string.personal_preference'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.arrow_down_layer'),
        iconBg: '#0096FA',
        title: $r('app.string.the_number_of_downloads'),
        type: ItemActionType.MENU,
        id: 'max_download_count',
        value: appSettings.max_download_count,
        menuOptions: [
          new MenuOption('3', '3'),
          new MenuOption('5', '5'),
          new MenuOption('10', '10')
        ],
        onChange: (value) => {
          appSettings.max_download_count = value.toString()
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.AI_typeset'),
        iconBg: '#34C759',
        title: $r('app.string.share_format'),
        type: ItemActionType.ROUTER,
        id: 'share_format',
        onChange: () => {
          this.pushTo('share_format')
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.doc_text'),
        iconBg: '#FF9500',
        title: $r('app.string.file_save_format'),
        subtitle: appSettings.file_name,
        type: ItemActionType.ROUTER,
        id: 'file_save_format',
        onChange: () => {
          this.pushTo('file_save_format')
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.book'),
        iconBg: '#5856D6',
        title: $r('app.string.novel_export_format'),
        type: ItemActionType.MENU,
        id: 'novel_export_format',
        value: appSettings.novel_export_format,
        menuOptions: [
          new MenuOption('epub', 'EPUB（含封面与插图）'),
          new MenuOption('txt', 'TXT 纯文本'),
          new MenuOption('md', 'Markdown')
        ],
        onChange: (value) => {
          appSettings.novel_export_format = value as string
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.person_badge_heart_fill'),
        iconBg: '#FF3B30',
        title: $r('app.string.follow_after_collecting'),
        type: ItemActionType.TOGGLE,
        id: 'follow_after_collecting',
        value: appSettings.follow_after_collecting,
        onChange: (value) => {
          appSettings.follow_after_collecting = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.heart_square_stack_fill'),
        iconBg: '#AF52DE',
        title: $r('app.string.private_collecting'),
        type: ItemActionType.TOGGLE,
        id: 'private_collecting',
        value: appSettings.private_collecting,
        onChange: (value) => {
          appSettings.private_collecting = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.download_fill'),
        iconBg: '#5AC8FA',
        title: $r('app.string.download_after_collecting'),
        type: ItemActionType.TOGGLE,
        id: 'download_after_collecting',
        value: appSettings.download_after_collecting,
        onChange: (value) => {
          appSettings.download_after_collecting = value as boolean
          appSettings.save()
        }
      }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.globe_badge_heart'),
        iconBg: '#00C7BE',
        title: $r('app.string.collecting_when_download'),
        type: ItemActionType.TOGGLE,
        id: 'collecting_when_download',
        value: appSettings.collecting_when_download,
        onChange: (value) => {
          appSettings.collecting_when_download = value as boolean
          appSettings.save()
        }
      }),
      // 桌面卡片
      new CustomItemInfo({ id: 'widget', title: $r('app.string.widget_settings'), type: ItemActionType.GROUP }),
      new CustomItemInfo({
        symbol: $r('sys.symbol.square_grid_2x2'),
        iconBg: '#FF2D55',
        title: $r('app.string.card_image_source'),
        type: ItemActionType.MENU,
        id: 'card_image_source',
        value: appSettings.card_image_source,
        menuOptions: this.cardSourceMenuOptions(),
        onChange: (value) => {
          appSettings.card_image_source = value as string
          appSettings.save()
          // 改源立即换图：批量触发卡片进程重取
          requestWidgetRefresh(this.getUIContext().getHostContext() as common.UIAbilityContext)
        }
      }),
    ]
  }

  build() {
    NaviContainer({
      title: $r('app.string.preference'),
      contentScrolled: this.contentScrolled,
      content: () => {
        this.Content()
      },
      onReady: (ctx) => {
        this.pageStack = ctx.pathStack
      },
      onBackPressed: () => {
        return false
      },
      onNaviDisAppear: () => {}
    })
  }

  @Builder
  Content() {
    Column() {
      List({ space: 16 }) {
        ForEach(makeItemGroups(this.itemList), (group: ItemGroupData) => {
          ListItemGroup({
            header: group.group?.title ? this.GroupHeader(group.group.title) : undefined
          }) {
            ForEach(group.items, (item: CustomItemInfo) => {
              ListItem() {
                CustomListItem({ item: item, itemPadding: { left: 16, right: 16, top: 12, bottom: 12 } })
              }
            })
          }
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(24)
        })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .contentEndOffset(PixState.bottomRectHeight + (PixState.widthBp == 2 ? 56 : 0) || 28)
      .onScrollIndex((start: number, end: number) => {
        this.contentScrolled = start > 0
      })
    }
    .width('100%')
    .height('100%')
    .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue})
  }

  /**
   * 分组标题
   */
  @Builder
  GroupHeader(title: ResourceStr) {
    Text(title)
      .fontSize(14)
      .width('100%')
      .padding({ left: 4, top: 8, bottom: 4 })
      .fontColor($r('sys.color.font_secondary'))
  }

  /**
   * 路由跳转辅助函数
   */
  pushTo(name: string, params?: Object) {
    if (!PixState.isLoggedIn || PixState.widthBp > 1) {
      this.pageStack.pushPathByName(name, params, true);
    } else {
      PixState.pageStack.pushPathByName(name, params, true);
    }
  }

}
