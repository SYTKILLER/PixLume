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
  private static listenerMap: Map<EventKey, Map<(data: any) => void, (eventData: emitter.EventData) => void>> = new Map()

  static sendEvent(key: EventKey, data: any = null) {
    if (canIUse("SystemCapability.Notification.Emitter")) {
      emitter.emit({ eventId: key }, { data: data })
    } else {
      logger.warn('当前设备不支持 emitter.emit')
    }
  }

  /**
   * 订阅事件
   * @param replaceExisting 为 true 时先清空该事件的全部既有监听（单订阅者模式）；false 时追加监听
   */
  static on(key: EventKey, callback: (data: any) => void, replaceExisting: boolean = true) {
    if (!canIUse("SystemCapability.Notification.Emitter")) {
      logger.warn('当前设备不支持 emitter.on')
      return
    }
    if (replaceExisting) {
      emitter.off(key)
      EventHub.listenerMap.delete(key)
    }
    let map = EventHub.listenerMap.get(key)
    if (!map) {
      map = new Map()
      EventHub.listenerMap.set(key, map)
    }
    const existingWrapper = map.get(callback)
    if (existingWrapper) {
      emitter.off(key, existingWrapper)
    }
    const wrapper = (eventData: emitter.EventData) => {
      callback(eventData.data)
    }
    map.set(callback, wrapper)
    emitter.on({ eventId: key }, wrapper)
  }

  static off(key: EventKey, callback?: (data: any) => void) {
    if (!canIUse("SystemCapability.Notification.Emitter")) {
      logger.warn('当前设备不支持 emitter.off')
      return
    }
    if (!callback) {
      emitter.off(key)
      EventHub.listenerMap.delete(key)
      return
    }
    const map = EventHub.listenerMap.get(key)
    const wrapper = map?.get(callback)
    if (wrapper) {
      emitter.off(key, wrapper)
      map!.delete(callback)
      if (map!.size === 0) {
        EventHub.listenerMap.delete(key)
      }
    }
  }

}