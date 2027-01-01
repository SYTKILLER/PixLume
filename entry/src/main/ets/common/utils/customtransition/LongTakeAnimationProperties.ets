/*
 * Copyright (c) 2024 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { ComponentAttrUtils, RectInfoInPx } from '../ComponentAttrUtils';
import { CardUtil } from '../CardUtil';
import { CustomTransition } from './CustomNavigationUtils';
import { BusinessError } from '@kit.BasicServicesKit';
import UIConstants from '../../constants/UIConstants';
import { _PixState } from '../../../entryability/AppState';

// 封装自定义共享元素一镜到底转场动画（ArkUI V2 @ObservedV2）
@ObservedV2
export class LongTakeAnimationProperties {
  @Trace public isActive: boolean = false;
  @Trace public navDestinationBgColor: ResourceColor = UIConstants.INIT_OVERLAY_COLOR;
  @Trace public snapShotOpacity: number = 0;
  @Trace public postPageOpacity: number = 1;
  @Trace public translateX: number = 0;
  @Trace public translateY: number = 0;
  @Trace public scaleValue: number = 1;
  @Trace public clipWidth: Dimension = '100%';
  @Trace public clipHeight: Dimension = '100%';
  @Trace public radius: number = 0;
  @Trace public positionXValue: number = 0;
  @Trace public positionYValue: number = 0;
  @Trace public snapShotSize: SizeOptions = { width: '100%', height: '100%' };
  @Trace public snapShotPositionX: number = 0;
  @Trace public snapShotPositionY: number = 0;

  private animationCount: number = 0;
  private initScale: number = 1;
  private initTranslateX: number = 0;
  private initTranslateY: number = 0;
  private initClipWidth: Dimension = '100%';
  private initClipHeight: Dimension = '100%';
  private initPositionValueX: number = 0;
  private initPositionValueY: number = 0;
  private cardItemInfo_px: RectInfoInPx = new RectInfoInPx();
  private hasValidCardRect: boolean = false;
  private hasValidParams: boolean = false;
  private recoverPrePage: () => void = () => {};
  private canPlayBackToCard: () => boolean = () => true;
  private clickedCardId: string = '';

  private getUIContext(): UIContext | undefined {
    if (_PixState.UIContext) {
      return _PixState.UIContext;
    }
    try {
      return _PixState.window?.getUIContext();
    } catch (_e) {
      return undefined;
    }
  }

  public init(
    prePageCardId: string,
    prePageOnFinish: () => void,
    canBackToCard?: () => boolean
  ): void {
    this.clickedCardId = prePageCardId;
    this.recoverPrePage = prePageOnFinish;
    this.canPlayBackToCard = canBackToCard ?? (() => true);
    this.hasValidCardRect = false;
    this.hasValidParams = false;

    const uiContext = this.getUIContext();
    if (!uiContext || !prePageCardId) {
      this.setFinalStatus();
      return;
    }
    try {
      const rect = ComponentAttrUtils.getRectInfoById(uiContext, prePageCardId);
      if (rect && rect.width > 0 && rect.height > 0) {
        this.cardItemInfo_px = rect;
        this.hasValidCardRect = true;
        this.isActive = true;
        this.snapShotOpacity = 1;
        this.postPageOpacity = 0;
        this.radius = 16;
      } else {
        this.setFinalStatus();
      }
    } catch (err) {
      const error = err as BusinessError;
      hilog.error(0x0000, 'LongTakeAnimationProperties',
        `init failed. error code=${error.code}, message=${error.message}`);
      this.setFinalStatus();
    }
  }

  private initParams(): boolean {
    const uiContext = this.getUIContext();
    const windowWidthPx = _PixState.windowWidth_px || 0;
    const windowHeightPx = _PixState.windowHeight_px || 0;
    if (!uiContext || !this.hasValidCardRect || windowWidthPx <= 0 || windowHeightPx <= 0) {
      this.hasValidParams = false;
      return false;
    }

    let postNodePositionX_vp: number = 0;
    let postNodePositionY_vp: number = 0;
    let postNodeWidth_px: number = windowWidthPx;
    let postNodeHeight_px: number = windowHeightPx;

    let postNode: FrameNode | null = null;
    try {
      const targetId = CardUtil.getPostPageImageId(this.clickedCardId);
      if (targetId) {
        postNode = uiContext.getFrameNodeById(targetId);
      }
    } catch (err) {
      const error = err as BusinessError;
      hilog.error(0x0000, 'LongTakeAnimationProperties',
        `initParams failed. error code=${error.code}, message=${error.message}`);
    }

    if (postNode && postNode.getMeasuredSize().width > 0 && postNode.getMeasuredSize().height > 0) {
      postNodePositionX_vp = postNode.getPositionToWindowWithTransform().x;
      postNodePositionY_vp = postNode.getPositionToWindowWithTransform().y;
      postNodeWidth_px = postNode.getMeasuredSize().width;
      postNodeHeight_px = postNode.getMeasuredSize().height;
    }

    if (postNodeWidth_px <= 0) {
      this.hasValidParams = false;
      return false;
    }

    const scale = this.cardItemInfo_px.width / postNodeWidth_px;
    if (!Number.isFinite(scale) || scale <= 0) {
      this.hasValidParams = false;
      return false;
    }
    this.initScale = Math.min(Math.max(scale, 0.05), 2.0);

    const topAvoidPx = _PixState.topAvoidAreaHeight_px || 0;
    this.initPositionValueX = -postNodePositionX_vp;
    this.initPositionValueY = -postNodePositionY_vp;
    this.snapShotPositionX = postNodePositionX_vp;
    this.snapShotPositionY = Math.max(0, postNodePositionY_vp - uiContext.px2vp(topAvoidPx));

    const clipHeightPx = this.cardItemInfo_px.height / this.initScale;
    const clipHeightVp = uiContext.px2vp(clipHeightPx);
    const translateYPx = this.cardItemInfo_px.top - ((clipHeightPx - clipHeightPx * this.initScale) / 2);

    if (!CardUtil.isLargeSize()) {
      this.initTranslateX = uiContext.px2vp(this.cardItemInfo_px.left - (windowWidthPx - this.cardItemInfo_px.width) / 2);
      this.initClipWidth = '100%';
      this.initClipHeight = clipHeightVp;
      this.snapShotSize = { width: '100%' };
      this.initTranslateY = uiContext.px2vp(translateYPx);
    } else {
      this.initClipHeight = clipHeightVp;
      this.initTranslateY = uiContext.px2vp(translateYPx);
      this.initClipWidth = uiContext.px2vp(this.cardItemInfo_px.width / this.initScale);
      this.snapShotSize = { width: uiContext.px2vp(postNodeWidth_px) };
      this.initTranslateX = uiContext.px2vp(this.cardItemInfo_px.left - (windowWidthPx / 2 - this.cardItemInfo_px.width / 2));
    }

    if (!Number.isFinite(this.initTranslateX) || !Number.isFinite(this.initTranslateY)) {
      this.hasValidParams = false;
      return false;
    }

    this.hasValidParams = true;
    return true;
  }

  /**
   * 底层瀑布流发生过幕后滚动后，若用户滑回初始卡片再返回，重算原卡片最新屏幕坐标；
   * 取不到有效节点时清空 hasValidParams，退场自动降级为简洁淡出。
   */
  public refreshCardRect(): void {
    const uiContext = this.getUIContext();
    if (!uiContext || !this.clickedCardId) {
      this.hasValidParams = false;
      return;
    }
    try {
      const rect = ComponentAttrUtils.getRectInfoById(uiContext, this.clickedCardId);
      if (rect && rect.width > 0 && rect.height > 0) {
        this.cardItemInfo_px = rect;
        this.hasValidCardRect = true;
        this.initParams();
      } else {
        this.hasValidParams = false;
      }
    } catch (_err) {
      this.hasValidParams = false;
    }
  }

  public doAnimation(transitionProxy: NavigationTransitionProxy): void {
    const operation = CustomTransition.getInstance().operation;
    if (operation === NavigationOperation.PUSH) {
      if (this.initParams()) {
        this.doEnterAnimation(transitionProxy);
      } else {
        this.setFinalStatus();
        transitionProxy.finishTransition();
      }
    } else if (operation === NavigationOperation.POP) {
      this.doBackAnimation(transitionProxy);
    } else {
      this.setFinalStatus();
      transitionProxy.finishTransition();
    }
  }

  public doEnterAnimation(transitionProxy: NavigationTransitionProxy): void {
    const uiContext = this.getUIContext();
    if (!uiContext || !this.hasValidParams) {
      this.setFinalStatus();
      transitionProxy.finishTransition();
      return;
    }

    this.isActive = true;
    this.scaleValue = this.initScale;
    this.translateX = this.initTranslateX;
    this.clipWidth = this.initClipWidth;
    this.clipHeight = this.initClipHeight;
    this.translateY = this.initTranslateY;
    this.positionYValue = this.initPositionValueY;
    this.positionXValue = this.initPositionValueX;
    this.radius = 16;
    this.snapShotOpacity = 1;
    this.postPageOpacity = 0;

    const animationCount = ++this.animationCount;

    uiContext.animateTo({
      duration: 320,
      curve: Curve.EaseInOut,
      onFinish: () => {
        if (animationCount === this.animationCount) {
          this.setFinalStatus();
        }
        transitionProxy.finishTransition();
      }
    }, () => {
      this.scaleValue = 1.0;
      this.translateX = 0;
      this.translateY = 0;
      this.clipWidth = '100%';
      this.clipHeight = '100%';
      this.positionYValue = 0;
      this.positionXValue = 0;
      this.radius = 0;
      this.navDestinationBgColor = UIConstants.FINAL_OVERLAY_COLOR;
    });

    uiContext.animateTo({
      delay: 40,
      duration: 120,
      curve: Curve.Sharp
    }, () => {
      this.snapShotOpacity = 0;
    });

    uiContext.animateTo({
      duration: 140,
      curve: Curve.Sharp
    }, () => {
      this.postPageOpacity = 1.0;
    });
  }

  public doBackAnimation(transitionProxy?: NavigationTransitionProxy): void {
    ++this.animationCount;
    const uiContext = this.getUIContext();
    const canBackToOrigin = this.hasValidParams && this.canPlayBackToCard();

    if (!uiContext) {
      this.recoverPrePage();
      this.setFinalStatus();
      transitionProxy?.finishTransition();
      return;
    }

    if (!canBackToOrigin) {
      // 用户已在 Swiper 中切换到其他作品或截图失效：使用简洁淡出返回，避免飞回错误卡片
      this.isActive = true;
      this.snapShotOpacity = 0;
      uiContext.animateTo({
        duration: 200,
        curve: Curve.EaseOut,
        onFinish: () => {
          this.recoverPrePage();
          transitionProxy?.finishTransition();
        }
      }, () => {
        this.postPageOpacity = 0;
        this.navDestinationBgColor = UIConstants.INIT_OVERLAY_COLOR;
      });
      return;
    }

    this.isActive = true;
    uiContext.animateTo({
      duration: 300,
      curve: Curve.EaseInOut,
      onFinish: () => {
        this.recoverPrePage();
        transitionProxy?.finishTransition();
      }
    }, () => {
      this.scaleValue = this.initScale;
      this.translateX = this.initTranslateX;
      this.clipWidth = this.initClipWidth;
      this.clipHeight = this.initClipHeight;
      this.translateY = this.initTranslateY;
      this.radius = 16;
      this.positionXValue = this.initPositionValueX;
      this.positionYValue = this.initPositionValueY;
      this.navDestinationBgColor = UIConstants.INIT_OVERLAY_COLOR;
    });

    uiContext.animateTo({
      duration: 60,
      delay: 120,
      curve: Curve.Friction
    }, () => {
      this.snapShotOpacity = 1;
    });

    uiContext.animateTo({
      duration: 80,
      delay: 160,
      curve: Curve.Friction
    }, () => {
      this.postPageOpacity = 0;
    });
  }

  // 非自定义转场或转场结束：恢复至正常静态布局，释放变换与裁剪
  public setFinalStatus(): void {
    this.isActive = false;
    this.navDestinationBgColor = UIConstants.INIT_OVERLAY_COLOR;
    this.translateX = 0;
    this.translateY = 0;
    this.scaleValue = 1;
    this.positionXValue = 0;
    this.positionYValue = 0;
    this.clipWidth = '100%';
    this.clipHeight = '100%';
    this.snapShotOpacity = 0;
    this.postPageOpacity = 1;
    this.radius = 0;
  }
}