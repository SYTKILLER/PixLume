import { PixivImageComponent } from "../../components/PixivImage";
import { PixState } from "../../entryability/AppState";
import { SegmentButtonV2Items, TabSegmentButtonV2, SymbolGlyphModifier } from '@kit.ArkUI';
import { UserDetailViewModel } from "../../viewmodel/UserDetailViewModel";
import { UserDetailParams } from "../../common/entity/UserDetailEntity";
import { DetailPageParams } from "../../common/entity/DetailEntity"; // 用于跳转插画
import { WaterFlowView } from "../../components/WaterFlowView";
import { NovelListView } from "../../components/NovelListView";
import { NaviContainer } from "../../components/NaviContainer";
import { ShareUtil } from "../../common/utils/ShareUtil";
import { toastUtil } from "../../common/utils/ToastUtils";
import { userBlacklistService } from "../../common/utils/UserBlacklistService";


@Builder
export function UserDetailBuilder(name: string, param: Object) {
  UserDetail()
}


@ComponentV2
struct UserDetail {

  @Local scroller: Scroller = new Scroller();
  // 内容是否已滚动（驱动标题栏毛玻璃渐入）
  @Local contentScrolled: boolean = false;
  // 关注按钮长按菜单
  @Local showFollowMenu: boolean = false;
  // 是否本人主页（个人主页复用本页）：隐藏关注按钮
  @Local isSelf: boolean = false;
  // 作者是否已拉黑（显示横幅与解除入口，长按菜单项同步切换）
  @Local isAuthorBlocked: boolean = false;
  @Local uDV: UserDetailViewModel =  new UserDetailViewModel()
  // 路由参数兜底的用户 id：详情未加载完成时分享用
  private authorId: number = 0;

  private tabItems: SegmentButtonV2Items = new SegmentButtonV2Items([
    { text: $r('app.string.illust') },
    { text: $r('app.string.manga') },
    { text: $r('app.string.novel') },
    { text: $r('app.string.details') },
  ]);

  /**
   * 详情/小说等内容较短的 Tab 的最小高度：
   * 补齐「分段按钮行以下」的视口剩余空间（窗口高 - 状态栏 - 标题栏60 - 分段按钮行及边距约70），
   * 保证从插画 Tab 深滚动位置切过来时外层 List 滚动位置不被回钳，头部（头像）不跳动。
   */
  private get shortTabContentMinHeight(): number {
    return PixState.windowHeight - PixState.topRectHeight - 130
  }

  /** 拉黑作者：除收藏页外全站不再展示该作者作品 */
  private async doBlacklist() {
    const user = this.uDV.userData?.user ?? this.uDV.preUserData;
    const userId = user?.id ?? this.authorId;
    if (!userId) {
      toastUtil.showToast({ message: '作者信息未加载，请稍后重试' });
      return;
    }
    const ok = await userBlacklistService.add(userId, user?.name ?? '', user?.profile_image_urls?.medium ?? '');
    this.isAuthorBlocked = true;
    toastUtil.showToast({ message: ok ? `已将 ${user?.name ?? ''} 加入黑名单` : '该作者已在黑名单中' });
  }

  /** 解除拉黑 */
  private async doUnblacklist() {
    const userId = this.uDV.userData?.user?.id ?? this.uDV.preUserData?.id ?? this.authorId;
    if (!userId) {
      return;
    }
    await userBlacklistService.removeById(userId);
    this.isAuthorBlocked = false;
    toastUtil.showToast({ message: `已将 ${this.uDV.userData?.user?.name ?? ''} 移出黑名单` });
  }

  /** 顶栏右上角：分享按钮（画师主页链接文本分享） */
  private navButtons(): NavigationMenuItem[] {
    return [{
      value: '分享',
      symbolIcon: new SymbolGlyphModifier($r('sys.symbol.share')),
      action: () => {
        const user = this.uDV.userData?.user ?? this.uDV.preUserData;
        const userId = user?.id ?? this.authorId;
        if (!userId) {
          toastUtil.showToast({ message: '作者信息未加载，请稍后重试' });
          return;
        }
        ShareUtil.shareUserText(userId, user?.name ?? '');
      }
    }];
  }

  build() {
    NaviContainer({
      title: this.uDV.userData?.user.name,
      contentScrolled: this.contentScrolled,
      buttons: this.navButtons(),
      content: () => {
        this.Content()
      },
      onReady: (ctx: NavDestinationContext) => {
        const params: UserDetailParams = ctx?.pathInfo?.param as UserDetailParams
        this.isSelf = !!params && PixState.currentUser?.id === params.id
        this.authorId = params?.id ?? 0
        this.isAuthorBlocked = userBlacklistService.isBlocked(this.authorId)
        this.uDV.onReady(ctx, params)
      }
    })
  }

  @Builder
  Content() {
    // 主内容滚动区域
    List({ scroller: this.uDV.listScroller }) {
      // 顶部背景 & 用户信息卡片
      ListItem() {
        this.UserHeader()
      }
      // 内容主题
      ListItem() {
        Column() {
          // 作品 收藏 详情分段按钮
          Row() {
            TabSegmentButtonV2({
              items: this.tabItems,
              selectedIndex: this.uDV.tabIndex,
              enableStateAnimation: true,
              onItemClicked: (tab) => {
                this.uDV.handleTabChange(tab)
              }
            })
          }
          .width('100%')
          .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
          .margin({ top: 20, bottom: 10 })
          // 内容区域
          if (this.uDV.tabIndex === 0) {
            // 插画
            WaterFlowView({
              contentEndOffset: PixState.bottomRectHeight === 0 ? PixState.PageMarginValue : PixState.bottomRectHeight,
              nestedScroll: this.uDV.nestedScrollOptions,
              illustList: this.uDV.userIllusts,
              scrollSlot: this.uDV.illustSlot,
              onCardClick: (illust) => {
                this.uDV.handleIllustClick(illust)
              },
              onReachEnd: () => {
                this.uDV.loadMoreCurrentData()
              }
            })
          } else if (this.uDV.tabIndex === 1) {
            // 漫画
            WaterFlowView({
              contentEndOffset: PixState.bottomRectHeight === 0 ? PixState.PageMarginValue : PixState.bottomRectHeight,
              nestedScroll: this.uDV.nestedScrollOptions,
              illustList: this.uDV.userMangas,
              scrollSlot: this.uDV.mangaSlot,
              onCardClick: (illust) => {
                this.uDV.handleIllustClick(illust)
              },
              onReachEnd: () => {
                this.uDV.loadMoreCurrentData()
              }
            })
          } else if (this.uDV.tabIndex === 2) {
            // 小说
            NovelListView({
              novelList: this.uDV.userNovels,
              minHeight: this.shortTabContentMinHeight,
              onReachEnd: () => {
                this.uDV.loadMoreCurrentData()
              }
            })
          } else if (this.uDV.tabIndex === 3) {
            // 详细信息
            this.UserDetailList()
          }
        }
        .width('100%')
      }
    }
    .backgroundColor($r('sys.color.background_primary'))
    .edgeEffect(EdgeEffect.Spring)
    .width('100%').height('100%')
    .align(Alignment.TopStart)
    .scrollBar(BarState.Off)
    .onScrollIndex((start: number, end: number) => {
      this.contentScrolled = start > 0
    })
    .onReachEnd(() => {
      this.uDV.loadMoreCurrentData()
    })
  }

  /** 关注长按菜单：按当前关注状态给出可切换项 */
  @Builder
  FollowMenu() {
    Menu() {
      if (!this.uDV.isFollow) {
        // 未关注：私密关注 / 公开关注
        MenuItem({
          content: $r('app.string.follow_private'),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.eye_slash')).fontColor([$r('sys.color.font_secondary')])
        })
          .onClick(() => {
            // 选中即收起：必须先关菜单再改数据，否则数据刷新引发菜单收起-展开-收起的闪烁
            this.showFollowMenu = false;
            this.uDV.setFollowState('follow_private');
          })
        MenuItem({
          content: $r('app.string.follow_public'),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.eye')).fontColor([$r('sys.color.font_secondary')])
        })
          .onClick(() => {
            this.showFollowMenu = false;
            this.uDV.setFollowState('follow_public');
          })
      } else if (!this.uDV.isFollowPrivate) {
        // 已关注（公开）：取消关注 / 私密关注
        MenuItem({
          content: $r('app.string.unfollow'),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.xmark')).fontColor([$r('sys.color.font_secondary')])
        })
          .onClick(() => {
            this.showFollowMenu = false;
            this.uDV.setFollowState('unfollow');
          })
        MenuItem({
          content: $r('app.string.follow_private'),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.eye_slash')).fontColor([$r('sys.color.font_secondary')])
        })
          .onClick(() => {
            this.showFollowMenu = false;
            this.uDV.setFollowState('follow_private');
          })
      } else {
        // 私密关注：公开关注 / 取消关注
        MenuItem({
          content: $r('app.string.follow_public'),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.eye')).fontColor([$r('sys.color.font_secondary')])
        })
          .onClick(() => {
            this.showFollowMenu = false;
            this.uDV.setFollowState('follow_public');
          })
        MenuItem({
          content: $r('app.string.unfollow'),
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.xmark')).fontColor([$r('sys.color.font_secondary')])
        })
          .onClick(() => {
            this.showFollowMenu = false;
            this.uDV.setFollowState('unfollow');
          })
      }
      // 黑名单操作（红色禁止符号；Menu 仅允许 MenuItem 子组件，不加分隔线）
      if (!this.isAuthorBlocked) {
        MenuItem({
          content: '拉黑作者',
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.nosign')).fontColor(['#FF3B30'])
        })
          .contentFontColor('#FF3B30')
          .onClick(() => {
            this.showFollowMenu = false;
            this.doBlacklist();
          })
      } else {
        MenuItem({
          content: '解除拉黑',
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.nosign')).fontColor([$r('sys.color.font_secondary')])
        })
          .onClick(() => {
            this.showFollowMenu = false;
            this.doUnblacklist();
          })
      }
    }
  }

  @Builder
  UserHeader() {
    Column() {
      // 背景图
      Stack({ alignContent: Alignment.Bottom }) {
        if (this.uDV.userData?.profile?.background_image_url) {
          PixivImageComponent({
            imageUrl: this.uDV.userData.profile.background_image_url,
            imageObjectFit: ImageFit.Cover,
            imageBorder: { radius: 0 }
          })
            .width('100%')
            .height(200)
        } else {
          // 如果没有背景图（或者还在加载详情），显示灰色占位
          Row()
            .width('100%')
            .height(200)
            .backgroundColor($r('sys.color.font_on_fourth'))
        }
        // 背景图渐变压暗层（保证白字头像区对比度）
        Row()
          .width('100%')
          .height(200)
          .linearGradient({
            angle: 180,
            colors: [['#33000000', 0], ['#8C000000', 1.0]]
          })
      }
      .width('100%')

      // 信息内容
      Column({ space: 12 }) {
        // 头像：优先取 userData.user，取不到则取 preUserData
        PixivImageComponent({
          imageUrl: this.uDV.userData?.user.profile_image_urls.medium || this.uDV.preUserData?.profile_image_urls.medium || '',
          imageWidth: 80, imageHeight: 80,
          imageBorder: { radius: 40 }
        })
        // 名字
        Text(this.uDV.userData?.user.name || this.uDV.preUserData?.name || '')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
        // ID
        Text(`ID: ${this.uDV.userData?.user.id || this.uDV.preUserData?.id || ''}`)
          .fontSize(12)
          .fontColor($r('sys.color.font_tertiary'))
        // 已拉黑横幅：红色禁止符号 + 解除入口（作品仅在收藏页可见）
        if (this.isAuthorBlocked) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.nosign'))
              .fontSize(12)
              .fontColor(['#FF3B30'])
            Text('该作者已拉黑，作品仅收藏页可见')
              .fontSize(12)
              .fontColor('#FF3B30')
              .layoutWeight(1)
            Text('解除')
              .fontSize(12)
              .fontColor(PixState.currentThemeColor)
              .onClick(() => {
                this.doUnblacklist()
              })
          }
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(10)
          .backgroundColor('#1AFF3B30')
          .width('100%')
        }
        // 简介
        Text(this.uDV.userData?.user.comment || (this.uDV.isDetailLoading ? $r('app.string.loading_info') : $r('app.string.no_comment')))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 4 })
        // 关注按钮（三态：关注 / 已关注 / 私密关注；点击默认公开关注或取消，长按弹出切换菜单；本人主页隐藏）
        if (!this.isSelf) {
          Button(this.uDV.isFollow ? (this.uDV.isFollowPrivate ? $r('app.string.follow_private') : $r('app.string.followed')) : $r('app.string.follow'))
            .backgroundColor(this.uDV.isFollow ? $r('sys.color.comp_background_tertiary') : $r('app.color.brand'))
            .fontColor(this.uDV.isFollow ? $r('sys.color.font_primary') : Color.White)
            .padding({ left: 24, right: 24 })
            .type(ButtonType.Normal)
            .fontSize(14)
            .height(36)
            .borderRadius(18)
            .onClick(() => {
              this.uDV.setFollowState(this.uDV.isFollow ? 'unfollow' : 'follow_public')
            })
            .gesture(
              LongPressGesture({ repeat: false, duration: 400 })
                .onAction(() => {
                  this.showFollowMenu = true
                })
            )
            .bindMenu(this.showFollowMenu, this.FollowMenu(), {
              placement: Placement.Bottom,
              backgroundBlurStyle: BlurStyle.Thin,
              onDisappear: () => {
                this.showFollowMenu = false
              }
            })
        }
        // 统计数据
        Row() {
          Column({ space: 4 }) {
            Text($r('app.string.follow'))
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Text(`${this.uDV.userData?.profile?.total_follow_users ?? '--'}`)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .layoutWeight(1)
          Column({ space: 4 }) {
            Text($r('app.string.works'))
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Text(`${(this.uDV.userData?.profile?.total_illusts ?? 0) + (this.uDV.userData?.profile?.total_manga ?? 0) || '--'}`)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .layoutWeight(1)
          Column({ space: 4 }) {
            Text($r('app.string.collection'))
              .fontSize(12)
              .fontColor($r('sys.color.font_tertiary'))
            Text(`${this.uDV.userData?.profile?.total_illust_bookmarks_public ?? '--'}`)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .layoutWeight(1)
          .onClick(() => {
            const userId = this.uDV.userData?.user?.id || this.uDV.preUserData?.id
            if (userId) {
              const params: UserDetailParams = { id: userId }
              PixState.pageStack.pushPathByName('user_bookmark', params, true)
            }
          })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
      .margin({ top: -40 })
      .zIndex(2)
    }
    .width('100%')
  }

  @Builder
  UserDetailList() {
    List({ space: 1 }) {
      // 简介
      ListItem() {
        this.InfoRow($r('app.string.comment'), this.uDV.userData?.user.comment || '~')
      }
      ListItem() {
        this.InfoRow('ID', this.uDV.userData?.user?.id ? `${this.uDV.userData.user.id}` : $r('app.string.unknown'))
      }
      ListItem() {
        this.InfoRow($r('app.string.created_date'), this.uDV.userData?.user?.created_date || $r('app.string.unknown'))
      }
      ListItem() {
        this.InfoRow($r('app.string.gender'), this.uDV.userData?.profile?.gender || $r('app.string.unknown'))
      }
      ListItem() {
        this.InfoRow($r('app.string.region'), this.uDV.userData?.profile?.region || $r('app.string.unknown'))
      }
      // 生日
      if (this.uDV.userData?.profile?.birth) {
        ListItem() {
          this.InfoRow($r('app.string.birthday'), this.uDV.userData.profile.birth)
        }
      }
      // 个人网站
      if (this.uDV.userData?.profile?.webpage) {
        ListItem() {
          this.InfoRow($r('app.string.website'), this.uDV.userData.profile.webpage)
        }
      }
      // Twitter (品牌名通常不翻译，或者你可以加个 "Twitter" 的 key)
      if (this.uDV.userData?.profile?.twitter_account) {
        ListItem() {
          this.InfoRow('Twitter', this.uDV.userData.profile.twitter_account)
        }
      }
      // 工作区 PC
      if (this.uDV.userData?.workspace?.pc) {
        ListItem() {
          this.InfoRow($r('app.string.pc_model'), this.uDV.userData.workspace.pc)
        }
      }
      // 显示器
      if (this.uDV.userData?.workspace?.monitor) {
        ListItem() {
          this.InfoRow($r('app.string.monitor'), this.uDV.userData.workspace.monitor)
        }
      }
      // 绘图软件
      if (this.uDV.userData?.workspace?.tool) {
        ListItem() {
          this.InfoRow($r('app.string.tool'), this.uDV.userData.workspace.tool)
        }
      }
      // 数位板
      if (this.uDV.userData?.workspace?.tablet) {
        ListItem() {
          this.InfoRow($r('app.string.tablet'), this.uDV.userData.workspace.tablet)
        }
      }

    }
    .width('100%')
    .borderRadius(12)
    .constraintSize({ minHeight: this.shortTabContentMinHeight })
    // 底部留白：避开手势条并留出边距，滚动到底时最后一行不贴屏幕底边
    .padding({ bottom: PixState.bottomRectHeight + PixState.PageMarginValue })
    .margin({ left: PixState.PageMarginValue, right: PixState.PageMarginValue })
  }

  @Builder
  InfoRow(title: ResourceStr, value: ResourceStr) {
    Row() {
      Text(title)
        .fontColor($r('sys.color.font_tertiary'))
        .fontSize(14)
        .width(100)
      Text(value)
        .fontColor($r('sys.color.font_primary'))
        .fontSize(14)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
  }

}
