import { PixivIllust } from "../../services/PixivTypes";

// 定义滑动列表提供者接口
export interface IIllustSwiperProvider {
  illustIds: number[];    // 当前所有插画 ID 列表
  hasMore: boolean;       // 是否还有更多数据
  isLoading: boolean;     // 是否正在加载
  loadMore(): Promise<void>; // 加载下一页
  // 可选：详情页返回时回调最后浏览的作品 id，来源列表页据此自动滚动定位（未实现则不动作）
  onLastViewed?(id: number): void;
}

// 插画传参
export interface DetailPageParams {
  id: number;
  fromId?: string;
  illust?: PixivIllust;
  // Swiper 联动所需参数
  swiperProvider?: IIllustSwiperProvider;
  swiperIndex?: number;
}

// 小说传参
export interface NovelDetailParams {
  id: number;
  /** 应用接续恢复：直接进入阅读模式 */
  autoEnterReading?: boolean;
  /** 应用接续恢复：源端阅读进度百分比（0-100） */
  contProgress?: number;
  /** 应用接续恢复：源端精确分页位置（'p2:段:字'） */
  contPos?: string;
}