import { AbilityConstant, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { createLogger } from './Logger';
import { PixState, _PixState } from '../../entryability/AppState';
import { DetailPageParams, NovelDetailParams } from '../entity/DetailEntity';
import { appSettings } from '../entity/SettingsModel';
import { moreVM } from '../../viewmodel/MoreViewModel';

const logger = createLogger('Continuation');

/** 可接续（跨端迁移）的目标路由 */
const CONTINUABLE_ROUTES: string[] = ['illust_detail', 'novel_detail'];

/** 应用接续传输的页面上下文：仅基本类型字段，可安全放入 wantParam */
export class ContinuationPayload {
  route: string = '';
  contentId: number = 0;
  autoEnterReading: boolean = false;
  novelProgress: number = -1;
  novelPos: string = '';
}

/**
 * 鸿蒙应用接续（跨端迁移）工具：
 * - 源端：插画/小说详情页 onShown/onHidden 通过引用计数精准声明 setMissionContinueState(ACTIVE/INACTIVE)
 * - 目标端：onCreate/onNewWant 解析 want 暂存，待导航就绪且已登录后自动恢复至同作品与阅读进度
 */
export class ContinuationUtil {
  private static current: ContinuationPayload | null = null;
  private static pending: ContinuationPayload | null = null;
  private static visibleContinuableCount: number = 0;

  static updateCurrent(payload: ContinuationPayload): void {
    ContinuationUtil.current = payload;
  }

  static buildIllustPayload(illustId: number): ContinuationPayload {
    const p = new ContinuationPayload();
    p.route = 'illust_detail';
    p.contentId = illustId;
    return p;
  }

  static buildNovelPayload(novelId: number, autoEnterReading: boolean): ContinuationPayload {
    const p = new ContinuationPayload();
    p.route = 'novel_detail';
    p.contentId = novelId;
    p.autoEnterReading = autoEnterReading;
    const c = ContinuationUtil.current;
    if (c !== null && c.route === 'novel_detail' && c.contentId === novelId) {
      p.novelProgress = c.novelProgress;
      p.novelPos = c.novelPos;
    }
    return p;
  }

  static updateNovelReading(novelId: number, reading: boolean): void {
    const c = ContinuationUtil.current;
    if (c !== null && c.route === 'novel_detail' && c.contentId === novelId) {
      c.autoEnterReading = reading;
    }
  }

  static updateNovelProgress(novelId: number, progress: number, pos: string): void {
    const c = ContinuationUtil.current;
    if (c !== null && c.route === 'novel_detail' && c.contentId === novelId) {
      c.novelProgress = progress;
      c.novelPos = pos;
    }
  }

  static enterContinuable(payload: ContinuationPayload): void {
    ContinuationUtil.visibleContinuableCount++;
    ContinuationUtil.updateCurrent(payload);
    ContinuationUtil.applyContinueState();
  }

  static leaveContinuable(): void {
    if (ContinuationUtil.visibleContinuableCount > 0) {
      ContinuationUtil.visibleContinuableCount--;
    }
    ContinuationUtil.applyContinueState();
  }

  static refreshContinueState(): void {
    ContinuationUtil.applyContinueState();
  }

  private static applyContinueState(): void {
    const ctx = _PixState.Context;
    if (!ctx) return;
    const active = appSettings.app_continuation && ContinuationUtil.visibleContinuableCount > 0;
    const target = active ? AbilityConstant.ContinueState.ACTIVE : AbilityConstant.ContinueState.INACTIVE;
    ctx.setMissionContinueState(target)
      .then(() => {
        logger.info(`Mission continue state -> ${active ? 'ACTIVE' : 'INACTIVE'}`);
      })
      .catch((e: BusinessError) => {
        logger.warn(`setMissionContinueState failed: ${JSON.stringify(e)}`);
      });
  }

  /** 源端 onContinue：序列化页面上下文至 wantParam */
  static serializeToWantParam(wantParam: Record<string, Object>): void {
    wantParam['version'] = 1;
    if (!appSettings.app_continuation) return;
    const c = ContinuationUtil.current;
    if (c === null) return;
    wantParam['cont_route'] = c.route;
    wantParam['cont_content_id'] = c.contentId;
    wantParam['cont_auto_reading'] = c.autoEnterReading;
    wantParam['cont_novel_progress'] = c.novelProgress;
    wantParam['cont_novel_pos'] = c.novelPos;
  }

  /** 目标端：从 want.parameters 解析接续数据 */
  static parseFromWant(want: Want): ContinuationPayload | null {
    try {
      const raw = want.parameters;
      if (!raw) return null;
      const routeObj = raw['cont_route'];
      if (typeof routeObj !== 'string' || CONTINUABLE_ROUTES.indexOf(routeObj) < 0) {
        return null;
      }
      const idObj = raw['cont_content_id'];
      if (typeof idObj !== 'number' || idObj <= 0) {
        return null;
      }
      const payload = new ContinuationPayload();
      payload.route = routeObj;
      payload.contentId = idObj;
      const readingObj = raw['cont_auto_reading'];
      if (typeof readingObj === 'boolean') {
        payload.autoEnterReading = readingObj;
      }
      const progressObj = raw['cont_novel_progress'];
      if (typeof progressObj === 'number') {
        payload.novelProgress = progressObj;
      }
      const posObj = raw['cont_novel_pos'];
      if (typeof posObj === 'string') {
        payload.novelPos = posObj;
      }
      return payload;
    } catch (e) {
      logger.error(`parseFromWant failed: ${(e as Error).message}`);
      return null;
    }
  }

  static setPending(payload: ContinuationPayload): void {
    ContinuationUtil.pending = payload;
  }

  static takePendingAndRestore(): boolean {
    const p = ContinuationUtil.pending;
    if (p === null) return false;
    ContinuationUtil.pending = null;
    return ContinuationUtil.restore(p);
  }

  static restore(payload: ContinuationPayload): boolean {
    if (!appSettings.app_continuation || payload.contentId <= 0) {
      return false;
    }
    // 模式对齐：目标端与源端插画/小说模式不一致时先自动切换
    const wantNovel = payload.route === 'novel_detail';
    if (appSettings.novel_mode !== wantNovel) {
      moreVM.switchMode();
    }
    if (payload.route === 'illust_detail') {
      const params: DetailPageParams = { id: payload.contentId };
      PixState.pageStack.pushPathByName('illust_detail', params, true);
      return true;
    }
    if (payload.route === 'novel_detail') {
      const params: NovelDetailParams = {
        id: payload.contentId,
        autoEnterReading: payload.autoEnterReading
      };
      if (payload.novelProgress >= 0) {
        params.contProgress = payload.novelProgress;
      }
      if (payload.novelPos !== '') {
        params.contPos = payload.novelPos;
      }
      PixState.pageStack.pushPathByName('novel_detail', params, true);
      return true;
    }
    return false;
  }
}
