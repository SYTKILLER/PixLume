import { NaviContainer } from '../../components/NaviContainer';
import { PixState } from '../../entryability/AppState';
import { novelWatchVM } from '../../viewmodel/NovelWatchViewModel';
import { PixivImageComponent } from '../../components/PixivImage';
import { ErrorStateView } from '../../components/ErrorStateView';
import { EmptyStateView } from '../../components/CommonWidgets';
import { WatchListSeriesModel } from '../../services/PixivTypes';
import { NovelSeriesParams } from '../NovelSeriesPage';
import { toastUtil } from '../../common/utils/ToastUtils';

@Builder
export function NovelWatchPageBuilder() {
  NovelWatchPage()
}

function formatUpdateDate(iso: string | undefined): string {
  if (!iso) return '';
  return iso.length >= 10 ? iso.substring(0, 10) : iso;
}

/** 小说追更页：在追小说系列列表，点击进入系列目录，长按取消追更 */
@ComponentV2
struct NovelWatchPage {
  aboutToAppear(): void {
    novelWatchVM.initIfNeeded();
  }

  build() {
    NaviContainer({
      title: $r('app.string.novel_watch'),
      content: () => {
        this.Content();
      },
      onNaviShown: () => {
        novelWatchVM.initIfNeeded();
        novelWatchVM.refreshIfLoaded();
      }
    })
  }

  @Builder
  Content() {
    if (!novelWatchVM.loaded && (novelWatchVM.isRefreshing || novelWatchVM.isLoading)) {
      Column() {
        LoadingProgress().width(38).height(38).color(PixState.currentThemeColor)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (novelWatchVM.loadFailed && novelWatchVM.watchSeries.length === 0) {
      ErrorStateView({
        message: $r('app.string.loading_failed'),
        onRetry: () => {
          novelWatchVM.loadWatchList();
        }
      })
    } else {
      Refresh({ refreshing: novelWatchVM.isRefreshing }) {
        if (novelWatchVM.watchSeries.length === 0) {
          EmptyStateView({
            icon: $r('sys.symbol.book'),
            message: $r('app.string.novel_watch_empty')
          })
        } else {
          List({ space: 10 }) {
            ForEach(novelWatchVM.watchSeries, (series: WatchListSeriesModel) => {
              ListItem() {
                this.SeriesCard(series);
              }
            }, (series: WatchListSeriesModel) => `${series.id}`)

            if (novelWatchVM.nextUrl) {
              ListItem() {
                Row() {
                  LoadingProgress().width(22).height(22).color(PixState.currentThemeColor)
                }
                .width('100%')
                .justifyContent(FlexAlign.Center)
                .padding({ top: 10, bottom: 16 })
              }
            }
          }
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .width('100%')
          .height('100%')
          .contentEndOffset(PixState.bottomRectHeight + 16)
          .padding({ left: PixState.PageMarginValue, right: PixState.PageMarginValue, top: 6 })
          .onReachEnd(() => {
            novelWatchVM.loadMoreWatch();
          })
        }
      }
      .onRefreshing(() => {
        novelWatchVM.loadWatchList();
      })
    }
  }

  @Builder
  SeriesCard(series: WatchListSeriesModel) {
    Row({ space: 12 }) {
      PixivImageComponent({
        imageUrl: series.user?.profile_image_urls?.medium || '',
        imageWidth: 48,
        imageHeight: 48,
        imageBorder: { radius: 24 }
      })
      Column({ space: 4 }) {
        Text(series.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`共 ${series.published_content_count} 话 · 更新于 ${formatUpdateDate(series.last_published_content_datetime)}`)
          .fontSize(12)
          .fontColor($r('sys.color.font_secondary'))
        if (series.user) {
          Text(series.user.name)
            .fontSize(12)
            .fontColor($r('sys.color.font_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(18)
        .fontColor([$r('sys.color.font_tertiary')])
    }
    .width('100%')
    .padding(14)
    .borderRadius(16)
    .backgroundColor($r('app.color.card_bg'))
    .onClick(() => {
      const params: NovelSeriesParams = {
        seriesId: series.id,
        seriesTitle: series.title
      };
      PixState.pageStack.pushPathByName('novel_series', params, true);
    })
    .gesture(
      LongPressGesture({ repeat: false, duration: 400 })
        .onAction(() => {
          toastUtil.showAlertDialog({
            title: '取消追更',
            message: `确定取消追更「${series.title}」吗？`,
            alignment: DialogAlignment.Center,
            primaryButton: {
              value: '取消追更',
              fontColor: Color.Red,
              action: async () => {
                const ok = await novelWatchVM.unwatch(series.id);
                toastUtil.showToast({ message: ok ? '已取消追更' : '操作失败' });
              }
            },
            secondaryButton: {
              value: '保留',
              action: () => {}
            }
          });
        })
    )
  }
}
