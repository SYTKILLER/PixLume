import { common } from '@kit.AbilityKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import {
  NOVEL_EMOJI_BASE,
  NovelEmojiSpan,
  NovelParagraph,
  splitNovelEmojiRuns
} from '../common/entity/NovelModel';
import { pixivEmojiUrl } from '../common/utils/PixivEmoji';
import { networkModeManager } from '../common/utils/network/NetworkModeManager';
import { PixivNovel } from './PixivTypes';
import { pixiv } from './PixivService';
import {
  EpubBook,
  EpubChapter,
  EpubImage,
  buildEpubBytes,
  escapeXml,
  guessImageExt,
  imageMimeOfExt
} from './EpubWriter';
import { createLogger } from '../common/utils/Logger';
import { toastUtil } from '../common/utils/ToastUtils';

const logger = createLogger('NovelExportService');

export type NovelExportFormat = 'txt' | 'epub' | 'md';

class ImageCounter {
  count: number = 0;
}

/** 从 webviewNovelHtml 解析出的结构化正文（供原生阅读器与多格式导出共用） */
export interface ParsedNovelDocument {
  plainText: string;
  paragraphs: NovelParagraph[];
}

/** 从 webviewNovelHtml 中提取内嵌图片 URL 映射表（uploadedimage / pixivimage） */
function extractEmbeddedImages(html: string): Record<string, string> {
  const map: Record<string, string> = {};
  const re = /"(\d+)"\s*:\s*\{[^{}]*"urls"\s*:\s*\{[^{}]*"original"\s*:\s*"([^"]+)"/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    try {
      map[m[1]] = JSON.parse(`"${m[2]}"`) as string;
    } catch (_e) {
      map[m[1]] = m[2];
    }
  }
  const reMed = /"(\d+)"\s*:\s*\{[^{}]*"urls"\s*:\s*\{[^{}]*"1200x1200"\s*:\s*"([^"]+)"/g;
  while ((m = reMed.exec(html)) !== null) {
    if (!map[m[1]]) {
      try {
        map[m[1]] = JSON.parse(`"${m[2]}"`) as string;
      } catch (_e) {
        map[m[1]] = m[2];
      }
    }
  }
  return map;
}

/**
 * 转义感知 JSON 字符串字段提取器：正确跳过 \" 与 \\ 等转义序列，
 * 避免正文含引号紧跟逗号/右花括号时被非贪婪正则提前截断。
 */
export function extractJsonStringField(source: string, fieldName: string): string | null {
  if (!source) return null;
  const token = `"${fieldName}"`;
  let searchFrom = 0;
  while (searchFrom < source.length) {
    const keyIdx = source.indexOf(token, searchFrom);
    if (keyIdx < 0) return null;
    let p = keyIdx + token.length;
    while (p < source.length && (source[p] === ' ' || source[p] === '\t' || source[p] === '\r' || source[p] === '\n')) {
      p++;
    }
    if (source[p] !== ':') {
      searchFrom = keyIdx + token.length;
      continue;
    }
    p++;
    while (p < source.length && (source[p] === ' ' || source[p] === '\t' || source[p] === '\r' || source[p] === '\n')) {
      p++;
    }
    if (source[p] !== '"') {
      searchFrom = p;
      continue;
    }
    const strStart = p;
    p++;
    let escaped = false;
    while (p < source.length) {
      const ch = source[p];
      if (escaped) {
        escaped = false;
      } else if (ch === '\\') {
        escaped = true;
      } else if (ch === '"') {
        const rawLiteral = source.substring(strStart, p + 1);
        try {
          return JSON.parse(rawLiteral) as string;
        } catch (_e) {
          return null;
        }
      }
      p++;
    }
    return null;
  }
  return null;
}

function cleanNovelHtmlEntities(raw: string): string {
  return raw
    .replace(/<br\s*\/?>/gi, '\n')
    .replace(/<p>/gi, '\n')
    .replace(/<\/p>/gi, '')
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&')
    .replace(/&quot;/g, '"')
    .trim();
}

/** 从 webviewNovelHtml 提取原始正文字符串 */
export function extractRawNovelBody(html: string): string {
  if (!html) return '';
  const extracted = extractJsonStringField(html, 'text');
  if (extracted !== null) {
    return cleanNovelHtmlEntities(extracted);
  }
  // 回退时先剥离 <script> / <style> 块，防止页面脚本与样式污染正文
  const stripped = html
    .replace(/<script[\s\S]*?<\/script>/gi, '')
    .replace(/<style[\s\S]*?<\/style>/gi, '');
  return cleanNovelHtmlEntities(stripped);
}

/**
 * 解析 Pixiv 小说正文标签为结构化段落数组：
 * - [chapter:标题] -> 章内小标题
 * - [newpage] -> 强制翻页标记
 * - [jump:N] -> 页内跳转标记
 * - [[rb:原文 > 注音]] -> 原文(注音)
 * - [pixivemoji:name] -> PUA 占位符 + NovelEmojiSpan
 * - [uploadedimage:id] / [pixivimage:id] -> 插图段
 */
export function parseNovelDocument(html: string): ParsedNovelDocument {
  const rawBody = extractRawNovelBody(html);
  const embeddedImages = extractEmbeddedImages(html);
  const paragraphs: NovelParagraph[] = [];
  const pageStartParaIdx: number[] = [0];
  let pendingPageBreak = false;

  const rawLines = rawBody.replace(/\r\n/g, '\n').split('\n');
  for (const rawLine of rawLines) {
    const trimmed = rawLine.trim();
    if (!trimmed) continue;

    if (trimmed === '[newpage]') {
      pendingPageBreak = true;
      pageStartParaIdx.push(paragraphs.length);
      continue;
    }

    const chapterMatch = trimmed.match(/^\[chapter:([^\]]+)\]$/);
    if (chapterMatch) {
      const p = new NovelParagraph();
      p.text = chapterMatch[1].trim();
      p.isTitle = true;
      p.pageBreakBefore = pendingPageBreak;
      pendingPageBreak = false;
      paragraphs.push(p);
      continue;
    }

    const jumpMatch = trimmed.match(/^\[jump:(\d+)\]$/);
    if (jumpMatch) {
      const pageNum = parseInt(jumpMatch[1], 10);
      const p = new NovelParagraph();
      p.kind = 'jump';
      p.jumpPage = pageNum;
      p.text = `跳转至第 ${pageNum} 页`;
      p.pageBreakBefore = pendingPageBreak;
      pendingPageBreak = false;
      paragraphs.push(p);
      continue;
    }

    const upImgMatch = trimmed.match(/^\[uploadedimage:(\d+)\]$/);
    if (upImgMatch) {
      const url = embeddedImages[upImgMatch[1]] || '';
      const p = new NovelParagraph();
      p.kind = url ? 'image' : 'text';
      p.imageUrl = url;
      p.text = url ? '' : `[插图 #${upImgMatch[1]}]`;
      p.pageBreakBefore = pendingPageBreak;
      pendingPageBreak = false;
      paragraphs.push(p);
      continue;
    }

    const pixImgMatch = trimmed.match(/^\[pixivimage:(\d+)(?:-(\d+))?\]$/);
    if (pixImgMatch) {
      const url = embeddedImages[pixImgMatch[1]] || '';
      const p = new NovelParagraph();
      p.kind = url ? 'image' : 'text';
      p.imageUrl = url;
      p.text = url ? '' : `[Pixiv 插画 #${pixImgMatch[1]}]`;
      p.pageBreakBefore = pendingPageBreak;
      pendingPageBreak = false;
      paragraphs.push(p);
      continue;
    }

    // 普通正文段：解析 [[rb:base > ruby]] 与 [pixivemoji:name]
    let line = trimmed
      .replace(/\[\[rb:([^>]+)>([^\]]+)\]\]/g, (_m: string, base: string, ruby: string) => `${base.trim()}(${ruby.trim()})`)
      .replace(/\[\[jumpuri:([^>]+)>([^\]]+)\]\]/g, (_m: string, label: string) => label.trim());

    const emojiSpans: NovelEmojiSpan[] = [];
    line = line.replace(/\[pixivemoji:([a-zA-Z0-9_]+)\]/g, (_m: string, name: string) => {
      const url = pixivEmojiUrl(name);
      if (!url) return '';
      const idx = emojiSpans.length;
      emojiSpans.push(new NovelEmojiSpan(name, url));
      return String.fromCharCode(NOVEL_EMOJI_BASE + idx);
    });

    const p = new NovelParagraph();
    p.text = line;
    p.emojiSpans = emojiSpans;
    p.pageBreakBefore = pendingPageBreak;
    pendingPageBreak = false;
    paragraphs.push(p);
  }

  // 解析 [jump:N] 目标段落索引
  for (const p of paragraphs) {
    if (p.kind === 'jump' && p.jumpPage >= 1 && p.jumpPage <= pageStartParaIdx.length) {
      p.jumpTargetPara = pageStartParaIdx[p.jumpPage - 1];
    }
  }

  return { plainText: rawBody, paragraphs };
}

function sanitizeFileName(raw: string, fallback: string): string {
  return (raw || fallback)
    .replace(/[\\/:*?"<>|.]+/g, '_')
    .trim()
    .replace(/\s+/g, ' ')
    .replace(/^_|_$/g, '') || fallback;
}

/** 经 RCP 拉取图片原始字节（遵循代理/直连静态 DNS） */
async function fetchImageBytes(url: string): Promise<ArrayBuffer | null> {
  if (!url) return null;
  const session = rcp.createSession();
  try {
    const reqConfig: rcp.Configuration = {
      transfer: { timeout: { connectMs: 10000, transferMs: 20000 } }
    };
    const proxyUrl = networkModeManager.proxyUrl;
    const m = url.match(/^https?:\/\/([^/:?#]+)/);
    const host = m ? m[1] : '';
    if (proxyUrl) {
      reqConfig.proxy = { url: proxyUrl, createTunnel: 'auto' };
    } else if (host && networkModeManager.isDirectModeForHost(host)) {
      const ip = networkModeManager.getWinnerIp(host);
      if (ip) reqConfig.dns = { dnsRules: [{ host, port: 443, ipAddresses: [ip] }] };
    }
    const req = new rcp.Request(url, 'GET', { 'referer': 'https://app-api.pixiv.net/' }, undefined, undefined, undefined, reqConfig);
    const resp = await session.fetch(req);
    if (resp.statusCode >= 200 && resp.statusCode < 300 && resp.body && resp.body.byteLength > 0) {
      return resp.body;
    }
    return null;
  } catch (e) {
    logger.warn(`fetchImageBytes failed: ${url}`);
    return null;
  } finally {
    session.close();
  }
}

/** 写出文件至系统公共 Download/包名/ 目录 */
async function writeToPublicDownload(
  context: common.Context,
  fileName: string,
  content: string | Uint8Array
): Promise<boolean> {
  const tempPath = `${context.cacheDir}/export_${Date.now()}_${fileName}`;
  let targetPath = '';
  try {
    const tf = fs.openSync(tempPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    if (typeof content === 'string') {
      fs.writeSync(tf.fd, content);
    } else {
      fs.writeSync(tf.fd, content.buffer);
    }
    fs.closeSync(tf);

    const opts = new picker.DocumentSaveOptions();
    opts.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const documentPicker = new picker.DocumentViewPicker(context);
    const uris = await documentPicker.save(opts);
    if (!uris || uris.length === 0) return false;
    targetPath = new fileUri.FileUri(`${uris[0]}/${fileName}`).path;
    fs.copyFileSync(tempPath, targetPath);
    return true;
  } catch (e) {
    if (targetPath !== '') {
      try {
        if (fs.statSync(targetPath).size > 0) return true;
      } catch (_err) { /* ignore */ }
    }
    logger.error(`writeToPublicDownload failed: ${JSON.stringify(e)}`);
    return false;
  } finally {
    try {
      if (fs.accessSync(tempPath)) fs.unlinkSync(tempPath);
    } catch (_e) { /* ignore */ }
  }
}

function paragraphToPlainText(p: NovelParagraph): string {
  if (p.kind === 'image') return p.imageUrl ? `[插图] ${p.imageUrl}` : p.text;
  if (p.emojiSpans.length === 0) return p.text;
  const runs = splitNovelEmojiRuns(p.text);
  return runs.map(r => r.emojiIdx >= 0 ? `(${p.emojiSpans[r.emojiIdx]?.name || 'emoji'})` : r.text).join('');
}

function paragraphToMarkdown(p: NovelParagraph): string {
  if (p.isTitle) return `## ${p.text}\n`;
  if (p.kind === 'image' && p.imageUrl) return `![插图](${p.imageUrl})\n`;
  if (p.kind === 'jump') return `> ${p.text}\n`;
  return `${paragraphToPlainText(p)}\n`;
}

async function paragraphsToXhtml(
  title: string,
  paragraphs: NovelParagraph[],
  imageList: EpubImage[],
  imageCounter: ImageCounter
): Promise<string> {
  const lines: string[] = [`<h2>${escapeXml(title)}</h2>`];
  for (const p of paragraphs) {
    const cls = p.pageBreakBefore ? ' class="newpage"' : '';
    if (p.isTitle) {
      lines.push(`<h2${cls}>${escapeXml(p.text)}</h2>`);
    } else if (p.kind === 'image' && p.imageUrl) {
      const bytes = await fetchImageBytes(p.imageUrl);
      if (bytes) {
        imageCounter.count++;
        const ext = guessImageExt(p.imageUrl);
        const imgName = `images/img_${String(imageCounter.count).padStart(4, '0')}.${ext}`;
        const epubImg = new EpubImage();
        epubImg.name = imgName;
        epubImg.mime = imageMimeOfExt(ext);
        epubImg.bytes = bytes;
        imageList.push(epubImg);
        lines.push(`<div class="illust"><img src="../${escapeXml(imgName)}" alt=""/></div>`);
      }
    } else if (p.kind === 'jump') {
      lines.push(`<p class="jump">${escapeXml(p.text)}</p>`);
    } else {
      lines.push(`<p${cls}>${escapeXml(paragraphToPlainText(p))}</p>`);
    }
  }
  return lines.join('\n');
}

/** 导出单篇小说（支持 TXT / EPUB / Markdown） */
export async function exportSingleNovel(
  context: common.Context,
  novel: PixivNovel,
  html: string,
  format: NovelExportFormat
): Promise<boolean> {
  const doc = parseNovelDocument(html);
  const safeBase = `${sanitizeFileName(novel.title, `novel_${novel.id}`)}_${novel.id}`;
  const author = novel.user?.name || '未知作者';

  if (format === 'txt') {
    const body = `${novel.title}\n作者：${author}\n\n` + doc.paragraphs.map(paragraphToPlainText).join('\n\n');
    const ok = await writeToPublicDownload(context, `${safeBase}.txt`, body);
    toastUtil.showToast({ message: ok ? `已导出 TXT：${safeBase}.txt` : '导出 TXT 失败' });
    return ok;
  }

  if (format === 'md') {
    const body = `# ${novel.title}\n\n> 作者：${author} | Pixiv Novel #${novel.id}\n\n` +
      doc.paragraphs.map(paragraphToMarkdown).join('\n');
    const ok = await writeToPublicDownload(context, `${safeBase}.md`, body);
    toastUtil.showToast({ message: ok ? `已导出 Markdown：${safeBase}.md` : '导出 Markdown 失败' });
    return ok;
  }

  // EPUB 3.0
  toastUtil.showToast({ message: '正在打包 EPUB...' });
  const book = new EpubBook();
  book.title = novel.title || `Novel ${novel.id}`;
  book.author = author;
  book.language = 'zh';
  book.identifier = `pixiv-novel-${novel.id}`;

  const coverUrl = novel.image_urls?.large || novel.image_urls?.medium || '';
  if (coverUrl) {
    const coverBytes = await fetchImageBytes(coverUrl);
    if (coverBytes) {
      const ext = guessImageExt(coverUrl);
      const cover = new EpubImage();
      cover.name = `images/cover.${ext}`;
      cover.mime = imageMimeOfExt(ext);
      cover.bytes = coverBytes;
      book.cover = cover;
    }
  }

  const counter = new ImageCounter();
  const ch = new EpubChapter();
  ch.fileName = 'text/ch001.xhtml';
  ch.title = book.title;
  ch.bodyHtml = await paragraphsToXhtml(book.title, doc.paragraphs, book.images, counter);
  book.chapters.push(ch);

  const bytes = buildEpubBytes(book);
  const ok = await writeToPublicDownload(context, `${safeBase}.epub`, bytes);
  toastUtil.showToast({ message: ok ? `已导出 EPUB：${safeBase}.epub` : '导出 EPUB 失败' });
  return ok;
}

/** 合并导出整部小说系列（支持 TXT / EPUB / Markdown） */
export async function exportNovelSeries(
  context: common.Context,
  seriesId: number,
  seriesTitle: string,
  format: NovelExportFormat,
  onProgress?: (current: number, total: number) => void
): Promise<boolean> {
  toastUtil.showToast({ message: '正在拉取系列目录...' });
  try {
    const allNovels: PixivNovel[] = [];
    let res = await pixiv.novelSeries(seriesId);
    allNovels.push(...(res.novels || []));
    while (res.next_url) {
      res = await pixiv.novelSeries(seriesId, res.next_url);
      allNovels.push(...(res.novels || []));
    }
    if (allNovels.length === 0) {
      toastUtil.showToast({ message: '该系列暂无可导出章节' });
      return false;
    }

    const title = seriesTitle || res.novel_series_detail?.title || `series_${seriesId}`;
    const author = res.novel_series_detail?.user?.name || allNovels[0].user?.name || '未知作者';
    const safeBase = `${sanitizeFileName(title, `series_${seriesId}`)}_S${seriesId}`;

    if (format === 'txt') {
      const parts: string[] = [`${title}\n作者：${author}\n共 ${allNovels.length} 话\n`];
      for (let i = 0; i < allNovels.length; i++) {
        onProgress?.(i + 1, allNovels.length);
        const html = await pixiv.webviewNovelHtml(allNovels[i].id);
        const doc = parseNovelDocument(html || '');
        parts.push(`\n========== 第 ${i + 1} 话：${allNovels[i].title} ==========\n\n` +
          doc.paragraphs.map(paragraphToPlainText).join('\n\n'));
      }
      const ok = await writeToPublicDownload(context, `${safeBase}.txt`, parts.join('\n'));
      toastUtil.showToast({ message: ok ? `已合并导出系列 TXT：${safeBase}.txt` : '合并导出失败' });
      return ok;
    }

    if (format === 'md') {
      const parts: string[] = [`# ${title}\n\n> 作者：${author} | 共 ${allNovels.length} 话\n`];
      for (let i = 0; i < allNovels.length; i++) {
        onProgress?.(i + 1, allNovels.length);
        const html = await pixiv.webviewNovelHtml(allNovels[i].id);
        const doc = parseNovelDocument(html || '');
        parts.push(`\n---\n\n# 第 ${i + 1} 话：${allNovels[i].title}\n\n` +
          doc.paragraphs.map(paragraphToMarkdown).join('\n'));
      }
      const ok = await writeToPublicDownload(context, `${safeBase}.md`, parts.join('\n'));
      toastUtil.showToast({ message: ok ? `已合并导出系列 Markdown：${safeBase}.md` : '合并导出失败' });
      return ok;
    }

    // EPUB 合并打包
    const book = new EpubBook();
    book.title = title;
    book.author = author;
    book.language = 'zh';
    book.identifier = `pixiv-series-${seriesId}`;

    const firstCover = allNovels[0].image_urls?.large || allNovels[0].image_urls?.medium || '';
    if (firstCover) {
      const coverBytes = await fetchImageBytes(firstCover);
      if (coverBytes) {
        const ext = guessImageExt(firstCover);
        const cover = new EpubImage();
        cover.name = `images/cover.${ext}`;
        cover.mime = imageMimeOfExt(ext);
        cover.bytes = coverBytes;
        book.cover = cover;
      }
    }

    const counter = new ImageCounter();
    for (let i = 0; i < allNovels.length; i++) {
      onProgress?.(i + 1, allNovels.length);
      const html = await pixiv.webviewNovelHtml(allNovels[i].id);
      const doc = parseNovelDocument(html || '');
      const ch = new EpubChapter();
      ch.fileName = `text/ch${String(i + 1).padStart(3, '0')}.xhtml`;
      ch.title = allNovels[i].title || `第 ${i + 1} 话`;
      ch.bodyHtml = await paragraphsToXhtml(ch.title, doc.paragraphs, book.images, counter);
      book.chapters.push(ch);
    }

    const bytes = buildEpubBytes(book);
    const ok = await writeToPublicDownload(context, `${safeBase}.epub`, bytes);
    toastUtil.showToast({ message: ok ? `已合并导出系列 EPUB：${safeBase}.epub` : '合并导出失败' });
    return ok;
  } catch (e) {
    logger.error(`exportNovelSeries failed: ${JSON.stringify(e)}`);
    toastUtil.showToast({ message: '合并导出系列失败' });
    return false;
  }
}
