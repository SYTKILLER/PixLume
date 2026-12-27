import { NaviContainer } from "../../components/NaviContainer";
import { EmptyStateView } from "../../components/CommonWidgets";
import { PixivImageComponent } from "../../components/PixivImage";
import { userBlacklistVM } from "../../viewmodel/UserBlacklistVM";
import UserBlacklistInfo from "../../common/entity/UserBlacklistInfo";
import { UserDetailParams } from "../../common/entity/UserDetailEntity";
import { PixState } from "../../entryability/AppState";

@Builder
export function BlacklistPageBuilder(name: string, param: Object) {
  BlacklistPage()
}

/**
 * 黑名单管理页（UI 参考关注列表）：
 * 头像 + 昵称 + 拉黑时间 + 移出按钮；点击行进入作者主页（主页顶部有解除入口）。
 * 拉黑后除收藏页外全站不展示该作者的作品。
 */
@ComponentV2
struct BlacklistPage {

  @Local pageStack: NavPathStack = new NavPathStack()

  build() {
    NaviContainer({
      title: '黑名单',
      content: () => {
        this.Content()
      },
      onReady: (ctx) => {
        this.pageStack = ctx.pathStack
      }
    })
  }

  @Builder
  Content() {
    if (userBlacklistVM.records.length === 0) {
      Column() {
        EmptyStateView({
          icon: $r('sys.symbol.nosign'),
          message: '黑名单为空\n拉黑作者后，除收藏页外将不再展示该作者的作品'
        })
      }
      .width('100%').height('100%')
    } else {
      List({ space: 10 }) {
        ForEach(userBlacklistVM.records, (record: UserBlacklistInfo) => {
          ListItem() {
            this.UserRow(record)
          }
        }, (record: UserBlacklistInfo) => `${record.userId}`)
      }
      .width('100%').height('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, top: 10 })
    }
  }

  /** 单行：头像 + 昵称 + 拉黑时间 + 移出按钮 */
  @Builder
  UserRow(record: UserBlacklistInfo) {
    Row({ space: 12 }) {
      PixivImageComponent({
        imageUrl: record.avatarUrl,
        imageWidth: 50,
        imageHeight: 50,
        imageBorder: { radius: 50 }
      })
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(record.name || `用户 ${record.userId}`)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Row({ space: 3 }) {
            SymbolGlyph($r('sys.symbol.nosign'))
              .fontSize(10)
              .fontColor(['#FF3B30'])
            Text('已拉黑')
              .fontSize(10)
              .fontColor('#FF3B30')
          }
          .flexShrink(0)
        }
        Text(`拉黑于 ${new Date(record.createTime).toLocaleDateString()}`)
          .fontSize(11)
          .fontColor($r('sys.color.font_tertiary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Button('移出')
        .type(ButtonType.Normal)
        .fontSize(12)
        .height(28)
        .padding({ left: 14, right: 14 })
        .borderRadius(14)
        .backgroundColor($r('sys.color.comp_background_tertiary'))
        .fontColor('#FF3B30')
        .onClick(() => {
          userBlacklistVM.remove(record.userId, record.name)
        })
    }
    .width('100%')
    .padding(12)
    .borderRadius(16)
    .backgroundColor($r('sys.color.comp_background_tertiary'))
    .onClick(() => {
      // 点击进入作者主页（已拉黑作者主页顶部显示解除入口）
      const params: UserDetailParams = { id: record.userId }
      PixState.pageStack.pushPathByName('user_detail', params, true)
    })
  }
}
