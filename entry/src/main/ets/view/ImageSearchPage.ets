import { NaviContainer } from '../components/NaviContainer';
import { PixState } from '../entryability/AppState';
import { appSettings } from '../common/entity/SettingsModel';
import {
  pickImageUri,
  ImageSearchSource,
  parseImageSearchSource,
  sourceHomeUrl,
  sourceDisplayName
} from '../services/ImageSearchService';
import { ImageSearchResultParams } from './ImageSearchResultPage';
import { ImageSearchWebParams } from './ImageSearchWebPage';

@Builder
export function ImageSearchPageBuilder() {
  ImageSearchPage()
}

/** 以图搜图入口页（SauceNAO / IQDB / ascii2d 三引擎） */
@ComponentV2
struct ImageSearchPage {
  @Local source: ImageSearchSource = 'saucenao';

  aboutToAppear(): void {
    this.source = parseImageSearchSource(appSettings.image_search_source);
  }

  private setSource(source: ImageSearchSource): void {
    this.source = source;
    appSettings.image_search_source = source;
    appSettings.save();
  }

  private sourceDesc(): string {
    if (this.source === 'iqdb') {
      return 'IQDB：覆盖 Danbooru / Gelbooru / Sankaku 等二次元图站';
    }
    if (this.source === 'ascii2d') {
      return 'ascii2d：适合查找经过裁剪或二次编辑的二次元图片（如遇站点验证可一键切换网页版）';
    }
    return 'SauceNAO：Pixiv 作品识别率最高，支持直接跳转作品详情页';
  }

  private async pickAndSearch(): Promise<void> {
    const uri = await pickImageUri();
    if (!uri) return;
    const params = new ImageSearchResultParams();
    params.source = this.source;
    params.pickedUri = uri;
    PixState.pageStack.pushPathByName('image_search_result', params, true);
  }

  private openWebSearch(): void {
    const params = new ImageSearchWebParams();
    params.title = sourceDisplayName(this.source);
    params.url = sourceHomeUrl(this.source);
    PixState.pageStack.pushPathByName('image_search_web', params, true);
  }

  build() {
    NaviContainer({
      title: $r('app.string.image_search'),
      content: () => {
        this.Content();
      }
    })
  }

  @Builder
  Content() {
    Column({ space: 20 }) {
      SymbolGlyph($r('sys.symbol.picture_star_fill'))
        .fontSize(64)
        .fontColor([PixState.currentThemeColor])

      Text($r('app.string.image_search'))
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('sys.color.font_primary'))

      Text(this.sourceDesc())
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .textAlign(TextAlign.Center)
        .lineHeight(20)
        .constraintSize({ maxWidth: '82%' })

      Row({ space: 10 }) {
        this.SourcePill('SauceNAO', 'saucenao')
        this.SourcePill('IQDB', 'iqdb')
        this.SourcePill('ascii2d', 'ascii2d')
      }

      Button($r('app.string.pick_image'))
        .width('64%')
        .height(46)
        .fontSize(16)
        .fontColor(Color.White)
        .backgroundColor(PixState.currentThemeColor)
        .borderRadius(23)
        .margin({ top: 6 })
        .onClick(() => {
          this.pickAndSearch();
        })

      Button('在网页中打开当前引擎')
        .fontSize(13)
        .fontColor($r('sys.color.font_secondary'))
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.openWebSearch();
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ bottom: PixState.bottomRectHeight + 24 })
  }

  @Builder
  SourcePill(label: string, target: ImageSearchSource) {
    Text(label)
      .fontSize(13)
      .fontColor(this.source === target ? Color.White : $r('sys.color.font_secondary'))
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor(this.source === target ? PixState.currentThemeColor : $r('sys.color.comp_background_tertiary'))
      .borderRadius(16)
      .onClick(() => {
        this.setSource(target);
      })
  }
}
