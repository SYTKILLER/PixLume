import { AppConstants } from "../constants/AppConstants";
import { preferenceUtil } from "../utils/persistence/PreferenceUtil";
import { ConfigurationConstant } from "@kit.AbilityKit";
import { FunctionConstants } from "../constants/FunctionConstants";
import { ReadingTheme } from "./NovelModel";

/**
 * UI 设定类
 */
@ObservedV2
export class _UISettings {
  @Trace language: string = 'zh-CN'
  @Trace main_show: string = '0'
  @Trace reading_color_mode: ReadingTheme = 'sepia'
  @Trace color_mode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET

  constructor() {}

  public async load(): Promise<void> {
    try {
      const jsonStr: string = await preferenceUtil.get<string>(AppConstants.KEY_UI_SETTINGS, "");
      if (!jsonStr) return;
      const json: Record<string, Object> = JSON.parse(jsonStr);

      this.language = (json["language"] as string) ?? this.language;
      this.main_show = (json["main_show"] as string) ?? this.main_show;
      this.color_mode = (json["color_mode"] as number) ?? this.color_mode;
      this.reading_color_mode = (json["reading_color_mode"] as ReadingTheme) ?? this.reading_color_mode;

      console.info("[UISettings] UI配置加载成功");
    } catch (e) {
      console.error("[UISettings] JSON 解析失败，使用默认配置", e);
    }
  }

  @Monitor('language', 'main_show', 'color_mode', 'reading_color_mode')
  public async save(): Promise<void> {
    try {
      const data: Record<string, Object> = {
        "language": this.language,
        "main_show": this.main_show,
        "color_mode": this.color_mode,
        "reading_color_mode": this.reading_color_mode
      };
      const jsonStr: string = JSON.stringify(data);
      await preferenceUtil.put(AppConstants.KEY_UI_SETTINGS, jsonStr);
    } catch (error) {
      console.error("[UISettings] 保存失败:", error);
    }
  }

  public async reset(): Promise<void> {
    try {
      this.language = 'zh-CN';
      this.main_show = '0';
      this.color_mode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
      this.reading_color_mode = 'light'
      this.save();
      console.info("[UISettings] UI配置已恢复默认");
    } catch (error) {
      console.error("[UISettings] 重置失败:", error);
    }
  }

}

export const  UISettings: _UISettings = new _UISettings()

@ObservedV2
export class AppSettings {

  // number类型
  @Trace max_download_count: string = '5'
  @Trace image_preview_quality: string = 'medium'
  @Trace image_detail_quality: string = 'large'
  @Trace image_view_quality: string = 'original'
  @Trace rank_modes: string[] = [] // 排行榜已选项目 (存储 mode 的 key 数组，如 ['day', 'week', 'day_male'])
  @Trace novel_rank_modes: string[] = []
  @Trace file_name: string = FunctionConstants.DEFAULT_SAVE_FORMAT
  @Trace share_text: string = FunctionConstants.DEFAULT_SHARE_FORMAT
  @Trace show_ai_sign: boolean = true
  /** 瀑布流卡片下方显示标题/作者与快捷收藏按钮（默认关闭） */
  @Trace show_illust_title: boolean = false
  /** 屏蔽 AI 生成作品：列表阶段完全隐藏（黑名单同管线），默认关闭 */
  @Trace block_ai_illust: boolean = false
  @Trace show_H: boolean = false
  @Trace private_collecting: boolean = false
  @Trace follow_after_collecting: boolean = false
  @Trace download_after_collecting: boolean = false
  @Trace collecting_when_download: boolean = false
  @Trace swiper_browsing: boolean = true
  @Trace show_thumbnail: boolean = false
  @Trace novel_mode: boolean = false
  // 直连模式：auto=启动探测自动切换 / off=关闭 / on=开启
  @Trace direct_connect_mode: string = 'auto'
  // 代理配置（纯 ArkTS RCP 代理）
  @Trace proxy_enabled: boolean = false
  @Trace proxy_scheme: string = 'http'
  @Trace proxy_host: string = ''
  @Trace proxy_port: string = ''
  // 最近一次图床 CDN 测速胜出 IP 池（逗号分隔）
  @Trace speed_test_pool: string = ''
  // 以图搜图默认引擎：saucenao / iqdb / ascii2d
  @Trace image_search_source: string = 'saucenao'
  // 鸿蒙分布式能力开关：应用接续 / 账号跨设备同步
  @Trace app_continuation: boolean = true
  @Trace account_sync: boolean = true
  // 小说阅读与导出设置（持久化）
  @Trace novel_font_size: number = 18
  @Trace novel_line_height: number = 1.8
  @Trace novel_flip_mode: string = 'simulation'
  @Trace novel_volume_paging: boolean = false
  @Trace novel_export_format: string = 'epub'
  // 桌面卡片图片来源：recommend=推荐 / follow=动态 / rank:<mode>=排行页榜单
  @Trace card_image_source: string = 'recommend'

  private isLoadingFromDisk: boolean = false;

  constructor() {}

  public async load(): Promise<void> {
    this.isLoadingFromDisk = true;
    try {
      const jsonStr: string = await preferenceUtil.get<string>(AppConstants.KEY_APP_SETTINGS, "");
      if (!jsonStr) return;
      const json: Record<string, Object> = JSON.parse(jsonStr);

      this.applyFromPlainObject(json);

      console.info("[AppSettings] App配置加载成功");
    } catch (e) {
      console.error("[AppSettings] JSON 解析失败，使用默认配置", e);
    } finally {
      this.isLoadingFromDisk = false;
    }
  }

  /** 导出纯数据对象（剔除 ArkUI V2 观察代理，防止导出文件出现 __ob_ 字段） */
  public toPlainObject(): Record<string, Object> {
    return {
      "max_download_count": this.max_download_count,
      "image_preview_quality": this.image_preview_quality,
      "image_detail_quality": this.image_detail_quality,
      "image_view_quality": this.image_view_quality,
      "rank_modes": [...this.rank_modes],
      "novel_rank_modes": [...this.novel_rank_modes],
      "file_name": this.file_name,
      "share_text": this.share_text,
      "show_ai_sign": this.show_ai_sign,
      "show_illust_title": this.show_illust_title,
      "block_ai_illust": this.block_ai_illust,
      "show_H": this.show_H,
      "private_collecting": this.private_collecting,
      "follow_after_collecting": this.follow_after_collecting,
      "download_after_collecting": this.download_after_collecting,
      "collecting_when_download": this.collecting_when_download,
      "swiper_browsing": this.swiper_browsing,
      "show_thumbnail": this.show_thumbnail,
      "novel_mode": this.novel_mode,
      "direct_connect_mode": this.direct_connect_mode,
      "proxy_enabled": this.proxy_enabled,
      "proxy_scheme": this.proxy_scheme,
      "proxy_host": this.proxy_host,
      "proxy_port": this.proxy_port,
      "speed_test_pool": this.speed_test_pool,
      "image_search_source": this.image_search_source,
      "app_continuation": this.app_continuation,
      "account_sync": this.account_sync,
      "novel_font_size": this.novel_font_size,
      "novel_line_height": this.novel_line_height,
      "novel_flip_mode": this.novel_flip_mode,
      "novel_volume_paging": this.novel_volume_paging,
      "novel_export_format": this.novel_export_format,
      "card_image_source": this.card_image_source
    };
  }

  /** 按白名单字段做类型校验后写回配置（供 load 与偏好设置导入共用） */
  public applyFromPlainObject(json: Record<string, Object>): number {
    let applied = 0;
    const readStr = (key: string): string | undefined => {
      const v = json[key];
      return typeof v === 'string' ? v : undefined;
    };
    const readBool = (key: string): boolean | undefined => {
      const v = json[key];
      return typeof v === 'boolean' ? v : undefined;
    };
    const readNum = (key: string): number | undefined => {
      const v = json[key];
      return typeof v === 'number' && Number.isFinite(v) ? v : undefined;
    };
    const readStrArr = (key: string): string[] | undefined => {
      const v = json[key];
      if (!Array.isArray(v)) return undefined;
      const out: string[] = [];
      for (const item of (v as Object[])) {
        if (typeof item === 'string') {
          out.push(item);
        }
      }
      return out;
    };

    const sMaxDl = readStr('max_download_count');
    if (sMaxDl !== undefined) { this.max_download_count = sMaxDl; applied++; }
    const sPrev = readStr('image_preview_quality');
    if (sPrev !== undefined) { this.image_preview_quality = sPrev; applied++; }
    const sDetail = readStr('image_detail_quality');
    if (sDetail !== undefined) { this.image_detail_quality = sDetail; applied++; }
    const sView = readStr('image_view_quality');
    if (sView !== undefined) { this.image_view_quality = sView; applied++; }
    const aRank = readStrArr('rank_modes');
    if (aRank !== undefined) { this.rank_modes = aRank; applied++; }
    const aNovelRank = readStrArr('novel_rank_modes');
    if (aNovelRank !== undefined) { this.novel_rank_modes = aNovelRank; applied++; }
    const sFile = readStr('file_name');
    if (sFile !== undefined) { this.file_name = sFile; applied++; }
    const sShare = readStr('share_text');
    if (sShare !== undefined) { this.share_text = sShare; applied++; }
    const bAi = readBool('show_ai_sign');
    if (bAi !== undefined) { this.show_ai_sign = bAi; applied++; }
    const bTitle = readBool('show_illust_title');
    if (bTitle !== undefined) { this.show_illust_title = bTitle; applied++; }
    const bBlockAi = readBool('block_ai_illust');
    if (bBlockAi !== undefined) { this.block_ai_illust = bBlockAi; applied++; }
    const bH = readBool('show_H');
    if (bH !== undefined) { this.show_H = bH; applied++; }
    const bPriv = readBool('private_collecting');
    if (bPriv !== undefined) { this.private_collecting = bPriv; applied++; }
    const bFollow = readBool('follow_after_collecting');
    if (bFollow !== undefined) { this.follow_after_collecting = bFollow; applied++; }
    const bDlAfter = readBool('download_after_collecting');
    if (bDlAfter !== undefined) { this.download_after_collecting = bDlAfter; applied++; }
    const bColWhen = readBool('collecting_when_download');
    if (bColWhen !== undefined) { this.collecting_when_download = bColWhen; applied++; }
    const bSwiper = readBool('swiper_browsing');
    if (bSwiper !== undefined) { this.swiper_browsing = bSwiper; applied++; }
    const bThumb = readBool('show_thumbnail');
    if (bThumb !== undefined) { this.show_thumbnail = bThumb; applied++; }
    const bNovel = readBool('novel_mode');
    if (bNovel !== undefined) { this.novel_mode = bNovel; applied++; }
    const sDirect = readStr('direct_connect_mode');
    if (sDirect !== undefined) { this.direct_connect_mode = sDirect; applied++; }
    const bProxy = readBool('proxy_enabled');
    if (bProxy !== undefined) { this.proxy_enabled = bProxy; applied++; }
    const sProxyScheme = readStr('proxy_scheme');
    if (sProxyScheme !== undefined) { this.proxy_scheme = sProxyScheme; applied++; }
    const sProxyHost = readStr('proxy_host');
    if (sProxyHost !== undefined) { this.proxy_host = sProxyHost; applied++; }
    const sProxyPort = readStr('proxy_port');
    if (sProxyPort !== undefined) { this.proxy_port = sProxyPort; applied++; }
    const sSpeed = readStr('speed_test_pool');
    if (sSpeed !== undefined) { this.speed_test_pool = sSpeed; applied++; }
    const sImgSearch = readStr('image_search_source');
    if (sImgSearch !== undefined) { this.image_search_source = sImgSearch; applied++; }
    const bCont = readBool('app_continuation');
    if (bCont !== undefined) { this.app_continuation = bCont; applied++; }
    const bSync = readBool('account_sync');
    if (bSync !== undefined) { this.account_sync = bSync; applied++; }
    const nFont = readNum('novel_font_size');
    if (nFont !== undefined) { this.novel_font_size = nFont; applied++; }
    const nLine = readNum('novel_line_height');
    if (nLine !== undefined) { this.novel_line_height = nLine; applied++; }
    const sFlip = readStr('novel_flip_mode');
    if (sFlip !== undefined) { this.novel_flip_mode = sFlip; applied++; }
    const bVol = readBool('novel_volume_paging');
    if (bVol !== undefined) { this.novel_volume_paging = bVol; applied++; }
    const sExp = readStr('novel_export_format');
    if (sExp !== undefined) { this.novel_export_format = sExp; applied++; }
    const sCard = readStr('card_image_source');
    if (sCard !== undefined) { this.card_image_source = sCard; applied++; }
    return applied;
  }

  @Monitor(
    'swiper_browsing', 'show_thumbnail', 'rank_modes', 'novel_rank_modes', 'novel_mode',
    'max_download_count', 'image_preview_quality', 'image_detail_quality', 'image_view_quality',
    'file_name', 'share_text', 'show_ai_sign', 'show_illust_title', 'block_ai_illust',
    'show_H', 'private_collecting', 'follow_after_collecting', 'download_after_collecting',
    'collecting_when_download', 'direct_connect_mode', 'proxy_enabled', 'proxy_scheme',
    'proxy_host', 'proxy_port', 'speed_test_pool', 'image_search_source',
    'app_continuation', 'account_sync', 'novel_font_size', 'novel_line_height',
    'novel_flip_mode', 'novel_volume_paging', 'novel_export_format', 'card_image_source'
  )
  public onSettingFieldChanged(): void {
    if (this.isLoadingFromDisk) return;
    this.save();
  }

  public async save(): Promise<void> {
    try {
      const jsonStr: string = JSON.stringify(this.toPlainObject());
      await preferenceUtil.put(AppConstants.KEY_APP_SETTINGS, jsonStr);
    } catch (error) {
      console.error("[AppSettings] 保存失败:", error);
    }
  }

  public async reset(): Promise<void> {
    this.isLoadingFromDisk = true;
    try {
      // 重置 App 配置
      this.max_download_count = '5';
      this.image_preview_quality = 'medium';
      this.image_detail_quality = 'large';
      this.image_view_quality = 'original';
      this.rank_modes = [];
      this.novel_rank_modes = [];
      this.file_name = FunctionConstants.DEFAULT_SAVE_FORMAT;
      this.share_text = FunctionConstants.DEFAULT_SHARE_FORMAT;
      this.show_ai_sign = true;
      this.show_illust_title = false;
      this.block_ai_illust = false;
      this.show_H = false;
      this.private_collecting = false;
      this.follow_after_collecting = false;
      this.download_after_collecting = false;
      this.collecting_when_download = false;
      this.swiper_browsing = true;
      this.show_thumbnail = false;
      this.novel_mode = false;
      this.direct_connect_mode = 'auto';
      this.proxy_enabled = false;
      this.proxy_scheme = 'http';
      this.proxy_host = '';
      this.proxy_port = '';
      this.speed_test_pool = '';
      this.image_search_source = 'saucenao';
      this.app_continuation = true;
      this.account_sync = true;
      this.novel_font_size = 18;
      this.novel_line_height = 1.8;
      this.novel_flip_mode = 'simulation';
      this.novel_volume_paging = false;
      this.novel_export_format = 'epub';
      this.card_image_source = 'recommend';

      await this.save();
      console.info("[AppSettings] App配置已恢复默认");
    } catch (error) {
      console.error("[AppSettings] 重置失败:", error);
    } finally {
      this.isLoadingFromDisk = false;
    }
  }

}

export const appSettings: AppSettings = new AppSettings()
