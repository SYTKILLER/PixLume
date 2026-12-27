import { emitter } from "@kit.BasicServicesKit";
import { createLogger } from "./Logger";

const logger = createLogger('EventHub')

export enum EventKey {
  FetchData = 10000,
  // 桌面卡片 router 事件带来的待消费跳转（onNewWant 热启时通知已挂载的 Index 消费）
  DeepLink = 10001,
  // 跨设备同步收到新账号注册表时通知登录页刷新历史账号列表
  SavedAccountsChanged = 10002,
  // 应用接续热启到达待恢复页面时通知 Index 消费
  ContinuationPending = 10003,
}

export class EventHub {

  static sendEvent(key: EventKey, data: any = null) {
    if (canIUse("SystemCapability.Notification.Emitter")) {
      emitter.emit({ eventId: key }, { data: data })
    } else {
      logger.warn('当前设备不支持 emitter.emit')
    }
  }

  static on(key: EventKey,callback: (data: any) => void, once: boolean = true) {
    if (once) {
      if (canIUse("SystemCapability.Notification.Emitter")) {
        emitter.off(key)
      } else {
        logger.warn('当前设备不支持 emitter.off')
      }
    }
    if (canIUse("SystemCapability.Notification.Emitter")) {
      emitter.on({ eventId: key }, (data) => {
        callback(data.data)
      })
    } else {
      logger.warn('当前设备不支持 emitter.on')
    }
  }

  static off(key: EventKey) {
    if (canIUse("SystemCapability.Notification.Emitter")) {
      emitter.off(key)
    } else {
      logger.warn('当前设备不支持 emitter.off')
    }
  }

}