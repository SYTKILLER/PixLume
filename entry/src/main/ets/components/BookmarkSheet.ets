import { LengthMetrics } from '@kit.ArkUI';
import { PixState } from '../entryability/AppState';
import { tagCollectionService, TAG_TYPE_FAVORITE } from '../common/utils/TagCollectionService';
import TagCollectionInfo from '../common/entity/TagCollectionInfo';

/** 收藏弹层确认结果 */
export interface BookmarkResult {
  restrict: 'public' | 'private';
  tags: string[];
}

/**
 * 高级收藏弹层：支持单次切换公开/私密 + 收藏标签多选
 * 候选标签融合「作品自身标签 + 自定义输入标签 + 本地收藏关键词」
 */
@ComponentV2
export struct BookmarkSheet {
  /** 作品标题（展示用） */
  @Param workTitle: string = '';
  /** 候选标签（通常传作品自身标签） */
  @Param tagCandidates: string[] = [];
  /** 默认是否私密（跟随「默认私密收藏」设置） */
  @Param defaultPrivate: boolean = false;
  /** 确认收藏回调 */
  @Event onConfirm: (result: BookmarkResult) => void = () => {
  };
  /** 取消回调 */
  @Event onCancel: () => void = () => {
  };

  @Local isPrivate: boolean = false;
  @Local selectedTags: string[] = [];
  @Local customTag: string = '';
  @Local extraTags: string[] = [];
  @Local storeTags: string[] = [];

  aboutToAppear(): void {
    this.isPrivate = this.defaultPrivate;
    tagCollectionService.ready().then(() => {
      this.storeTags = tagCollectionService.getRecords()
        .filter((r: TagCollectionInfo) => r.type === TAG_TYPE_FAVORITE)
        .map((r: TagCollectionInfo) => r.name);
    }).catch(() => {
    });
  }

  build() {
    Column({ space: 20 }) {
      // 标题区
      Column({ space: 4 }) {
        Text($r('app.string.bookmark_advanced_title'))
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('sys.color.font_primary'))
        if (this.workTitle) {
          Text(this.workTitle)
            .fontSize(13)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')

      // 公开 / 私密切换
      Row({ space: 12 }) {
        this.RestrictButton(false, $r('app.string.public'), $r('sys.symbol.lock_open'))
        this.RestrictButton(true, $r('app.string.private'), $r('sys.symbol.lock'))
      }
      .width('100%')

      // 标签选择区（内容较多时可滚动）
      Column({ space: 10 }) {
        Text($r('app.string.bookmark_tag_hint'))
          .fontSize(14)
          .fontColor($r('sys.color.font_secondary'))
          .width('100%')

        Scroll() {
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
            ForEach(this.allTags, (tag: string) => {
              Text(this.selectedTags.includes(tag) ? `✓ ${tag}` : tag)
                .fontSize(13)
                .fontColor(this.selectedTags.includes(tag) ? Color.White : $r('sys.color.font_primary'))
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .borderRadius(14)
                .backgroundColor(this.selectedTags.includes(tag) ? PixState.currentThemeColor : $r('sys.color.ohos_id_color_hover'))
                .onClick(() => this.toggleTag(tag))
            }, (tag: string) => `${tag}_${this.selectedTags.includes(tag)}`)
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 160 })
        .scrollBar(BarState.Off)
        .width('100%')

        // 自定义标签输入
        Row({ space: 8 }) {
          TextInput({ placeholder: $r('app.string.bookmark_tag_input_placeholder'), text: this.customTag })
            .fontSize(14)
            .height(40)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.customTag = value;
            })
            .onSubmit(() => this.addCustomTag())
          Button($r('app.string.add'))
            .fontSize(14)
            .height(40)
            .backgroundColor(PixState.currentThemeColor)
            .onClick(() => this.addCustomTag())
        }
        .width('100%')
      }
      .width('100%')

      // 底部操作按钮
      Row({ space: 12 }) {
        Button($r('app.string.cancel'))
          .layoutWeight(1)
          .height(44)
          .fontSize(16)
          .backgroundColor($r('sys.color.ohos_id_color_button_normal'))
          .fontColor($r('sys.color.font_primary'))
          .onClick(() => {
            this.onCancel();
          })
        Button($r('app.string.confirm'))
          .layoutWeight(1)
          .height(44)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .backgroundColor(PixState.currentThemeColor)
          .fontColor(Color.White)
          .onClick(() => {
            this.onConfirm({
              restrict: this.isPrivate ? 'private' : 'public',
              tags: [...this.selectedTags]
            });
          })
      }
      .width('100%')
    }
    .padding(24)
    .width('100%')
  }

  /** 公开 / 私密切换按钮 */
  @Builder
  RestrictButton(isPrivate: boolean, label: ResourceStr, icon: Resource) {
    Row({ space: 6 }) {
      SymbolGlyph(icon)
        .fontSize(18)
        .fontColor([this.isPrivate === isPrivate ? Color.White : $r('sys.color.font_primary')])
      Text(label)
        .fontSize(15)
        .fontColor(this.isPrivate === isPrivate ? Color.White : $r('sys.color.font_primary'))
    }
    .height(44)
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
    .borderRadius(12)
    .backgroundColor(this.isPrivate === isPrivate ? PixState.currentThemeColor : $r('sys.color.ohos_id_color_hover'))
    .onClick(() => {
      this.isPrivate = isPrivate;
    })
  }

  /** 候选标签 = 作品标签 + 已添加自定义标签 + 本地收藏关键词（去重） */
  private get allTags(): string[] {
    const merged: string[] = [];
    const appendUnique = (list: string[]) => {
      for (const raw of list) {
        const t = raw.trim();
        if (t && !merged.includes(t)) {
          merged.push(t);
        }
      }
    };
    appendUnique(this.tagCandidates);
    appendUnique(this.extraTags);
    appendUnique(this.storeTags);
    return merged;
  }

  private toggleTag(tag: string): void {
    if (this.selectedTags.includes(tag)) {
      this.selectedTags = this.selectedTags.filter((t: string): boolean => t !== tag);
    } else {
      this.selectedTags = [...this.selectedTags, tag];
    }
  }

  private addCustomTag(): void {
    const tag = this.customTag.trim().replace(/^#+/, '').trim();
    if (!tag) return;
    if (!this.allTags.includes(tag)) {
      this.extraTags = [...this.extraTags, tag];
    }
    if (!this.selectedTags.includes(tag)) {
      this.selectedTags = [...this.selectedTags, tag];
    }
    this.customTag = '';
  }
}
