import { PixivIllust, PixivNovel } from '../../services/PixivTypes';

/**
 * 常见 AI 标签（illust_ai_type / novel_ai_type 缺失时的兜底判断）
 * 注：本文件为 .ts，供服务层（PixivData）与 UI 层共用，勿迁移到 .ets
 */
export const AI_TAG_NAMES: string[] = ['AI生成', 'AI-assisted', 'AI-generated', 'NovelAI', 'R-18AI', 'AI作品'];

/**
 * 判断插画是否为 AI 作品
 * @param illust 插画对象
 * @returns true 表示是 AI 作品
 */
export function isAIIllust(illust: PixivIllust): boolean {
  const aiType = (illust as PixivIllust).illust_ai_type;
  if (aiType === 2 || aiType === 3) {
    return true;
  }
  if (!illust.tags || illust.tags.length === 0) return false;
  const aiTagNames = AI_TAG_NAMES;
  return illust.tags.some(tag => aiTagNames.includes(tag.name));
}

/**
 * 判断小说是否为 AI 作品
 * @param novel 小说对象
 * @returns true 表示是 AI 作品
 */
export function isAINovel(novel: PixivNovel): boolean {
  const aiType = (novel as PixivNovel).novel_ai_type;
  if (aiType === 2 || aiType === 3) {
    return true;
  }
  if (!novel.tags || novel.tags.length === 0) return false;
  const aiTagNames = AI_TAG_NAMES;
  return novel.tags.some(tag => aiTagNames.includes(tag.name));
}

/**
 * 判断逗号分隔标签串是否命中 AI 标签（本地历史记录等无 tags 数组的场景用）
 */
export function isAITagStr(tagsStr: string): boolean {
  if (!tagsStr) return false;
  return tagsStr.split(',').some(t => AI_TAG_NAMES.includes(t.trim()));
}

/**
 * 判断插画是否为动图（ugoira）作品
 */
export function isUgoiraIllust(illust: PixivIllust): boolean {
  return illust.type === 'ugoira';
}
