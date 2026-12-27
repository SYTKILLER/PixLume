/**
 * 服务层可读的屏蔽开关镜像。
 * .ts 数据层无法 import .ets（SettingsModel/appSettings），
 * 由 EntryAbility 加载设置后同步一次，设置页切换时由 UI 侧同步更新。
 */
class BlockSettings {
  /** 屏蔽 AI 生成作品：列表阶段完全隐藏（黑名单同管线），默认关闭 */
  blockAI: boolean = false;
}

export const blockSettings = new BlockSettings();
