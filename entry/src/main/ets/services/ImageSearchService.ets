import { rcp } from '@kit.RemoteCommunicationKit';
import { util } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { createLogger } from '../common/utils/Logger';
import { networkModeManager } from '../common/utils/network/NetworkModeManager';

const logger = createLogger('ImageSearchService');

/** 以图搜图单条匹配：Pixiv 作品（illustId > 0）或非 Pixiv 外链来源 */
export class ImageSearchMatch {
  illustId: number = 0;
  similarity: string = '';
  title: string = '';
  author: string = '';
  sourceName: string = '';
  sourceUrl: string = '';
  thumbnailUrl: string = '';

  key(): string {
    if (this.illustId > 0) {
      return `p${this.illustId}`;
    }
    return `e${this.sourceUrl}|${this.title}|${this.thumbnailUrl}`;
  }
}

export type ImageSearchSource = 'saucenao' | 'iqdb' | 'ascii2d';

const SAUCENAO_URL = 'https://saucenao.com/search.php';
const IQDB_URL = 'https://iqdb.org/';
const ASCII2D_URL = 'https://ascii2d.net/search/file';
const SEARCH_UA = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36';

export function parseImageSearchSource(value: string): ImageSearchSource {
  if (value === 'iqdb') return 'iqdb';
  if (value === 'ascii2d') return 'ascii2d';
  return 'saucenao';
}

export function sourceHomeUrl(source: ImageSearchSource): string {
  if (source === 'iqdb') return 'https://iqdb.org/';
  if (source === 'ascii2d') return 'https://ascii2d.net/';
  return 'https://saucenao.com/';
}

export function sourceDisplayName(source: ImageSearchSource): string {
  if (source === 'iqdb') return 'IQDB';
  if (source === 'ascii2d') return 'ascii2d';
  return 'SauceNAO';
}

/** 通过系统 PhotoViewPicker 选图（不申请媒体库读写权限） */
export async function pickImageUri(): Promise<string | null> {
  const picker = new photoAccessHelper.PhotoViewPicker();
  const options: photoAccessHelper.PhotoSelectOptions = {
    MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
    maxSelectNumber: 1
  };
  try {
    const result = await picker.select(options);
    if (!result.photoUris || result.photoUris.length === 0) {
      return null;
    }
    return result.photoUris[0];
  } catch (e) {
    const err = e as BusinessError;
    logger.error(`pickImageUri failed: ${err.code} ${err.message}`);
    return null;
  }
}

/** 压缩图片至长边 <= 720px，JPEG 75% */
export async function compressToJpegBuffer(uri: string): Promise<ArrayBuffer> {
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(file.fd);
    const info = await source.getImageInfo();
    const w = info.size.width;
    const h = info.size.height;
    let tw = w;
    let th = h;
    if (w >= 720 || h >= 720) {
      if (w > h) {
        th = 720;
        tw = Math.round(w * 720 / h);
      } else {
        tw = 720;
        th = Math.round(h * 720 / w);
      }
    }
    const pixelMap = await source.createPixelMap({ desiredSize: { width: tw, height: th } });
    const packer = image.createImagePacker();
    const data: ArrayBuffer = await packer.packToData(pixelMap, { format: 'image/jpeg', quality: 75 });
    packer.release();
    pixelMap.release();
    source.release();
    return data;
  } finally {
    try {
      fileIo.closeSync(file);
    } catch (_e) { /* ignore */ }
  }
}

/** 经 RCP 执行 multipart 上传（自动遵循自定义代理配置） */
async function multipartUpload(url: string, jpeg: ArrayBuffer): Promise<string> {
  const boundary = '----PixLumeBoundary' + Date.now().toString();
  const encoder = new util.TextEncoder();
  const head = `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="image.jpg"\r\nContent-Type: image/jpeg\r\n\r\n`;
  const tail = `\r\n--${boundary}--\r\n`;
  const headBytes: Uint8Array = encoder.encodeInto(head);
  const tailBytes: Uint8Array = encoder.encodeInto(tail);
  const body = new ArrayBuffer(headBytes.byteLength + jpeg.byteLength + tailBytes.byteLength);
  const view = new Uint8Array(body);
  view.set(headBytes, 0);
  view.set(new Uint8Array(jpeg), headBytes.byteLength);
  view.set(tailBytes, headBytes.byteLength + jpeg.byteLength);

  const session = rcp.createSession();
  try {
    const reqConfig: rcp.Configuration = {
      transfer: { timeout: { connectMs: 20000, transferMs: 60000 } }
    };
    const proxyUrl = networkModeManager.proxyUrl;
    if (proxyUrl) {
      reqConfig.proxy = { url: proxyUrl, createTunnel: 'auto' };
    }
    const req = new rcp.Request(
      url,
      'POST',
      {
        'content-type': `multipart/form-data; boundary=${boundary}`,
        'user-agent': SEARCH_UA
      },
      body,
      undefined,
      undefined,
      reqConfig
    );
    const resp = await session.fetch(req);
    if (resp.statusCode !== 200) {
      throw new Error(`HTTP ${resp.statusCode}`);
    }
    return resp.toString() ?? '';
  } finally {
    session.close();
  }
}

function extractPixivId(text: string): number {
  const patterns: RegExp[] = [
    /pixiv\.net\/artworks\/(\d+)/,
    /pixiv\.net\/member_illust\.php[^"'\s]*illust_id=(\d+)/,
    /"pixiv_id"\s*:\s*"?(\d+)"?/
  ];
  for (const pattern of patterns) {
    const m = text.match(pattern);
    if (m) return parseInt(m[1], 10);
  }
  return -1;
}

function decodeEntities(text: string): string {
  return text
    .replace(/&quot;/g, '"')
    .replace(/&#0?39;/g, "'")
    .replace(/&apos;/g, "'")
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .trim();
}

function absoluteUrl(url: string): string {
  if (url.startsWith('//')) return `https:${url}`;
  if (/^https?:\/\//.test(url)) return url;
  return '';
}

function hostToName(url: string): string {
  const m = url.match(/^https?:\/\/([^/?#]+)/);
  if (!m) return '';
  let host = m[1];
  if (host.startsWith('www.')) host = host.slice(4);
  if (host === 'danbooru.donmai.us') return 'Danbooru';
  if (host === 'gelbooru.com') return 'Gelbooru';
  if (host === 'yande.re') return 'yande.re';
  if (host === 'konachan.com' || host === 'konachan.net') return 'Konachan';
  if (host === 'chan.sankakucomplex.com') return 'Sankaku';
  if (host === 'seiga.nicovideo.jp') return 'Niconico Seiga';
  if (host === 'twitter.com' || host === 'x.com') return 'X (Twitter)';
  if (host === 'zerochan.net') return 'Zerochan';
  if (host === 'e-shuushuu.net') return 'e-shuushuu';
  return host;
}

interface AnchorInfo {
  url: string;
  text: string;
}

function externalAnchors(block: string, max: number): AnchorInfo[] {
  const out: AnchorInfo[] = [];
  const re = /<a[^>]*href=["']([^"']+)["'][^>]*>/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(block)) !== null && out.length < max) {
    const url = absoluteUrl(m[1]);
    if (!url) continue;
    if (url.includes('saucenao.com') || url.includes('iqdb.org') || url.includes('ascii2d.net') || url.includes('pixiv.net')) {
      continue;
    }
    const rest = block.substring(m.index + m[0].length);
    const tm = rest.match(/^\s*([^<]{1,300})/);
    out.push({ url, text: tm ? tm[1] : '' });
  }
  return out;
}

function extractFirstImage(block: string): string {
  const m = block.match(/<img[^>]+src=["']([^"']+)["']/);
  return m ? absoluteUrl(m[1]) : '';
}

export function parseSauceNaoResults(html: string): ImageSearchMatch[] {
  const results: ImageSearchMatch[] = [];
  const seen = new Set<string>();
  const blocks = html.split('<div class="result"');
  for (let i = 1; i < blocks.length; i++) {
    const block = blocks[i];
    const simMatch = block.match(/class="resultsimilarityinfo">\s*([\d.]+)\s*%/);
    const illustId = extractPixivId(block);
    if (illustId > 0) {
      const key = `p${illustId}`;
      if (seen.has(key)) continue;
      seen.add(key);
      const item = new ImageSearchMatch();
      item.illustId = illustId;
      item.similarity = simMatch ? `${simMatch[1]}%` : '';
      results.push(item);
      continue;
    }
    const titleMatch = block.match(/class="resulttitle">\s*(?:<strong>)?\s*([^<]+)/);
    const title = titleMatch ? decodeEntities(titleMatch[1]) : '';
    const anchors = externalAnchors(block, 1);
    const anchor = anchors.length > 0 ? anchors[0] : null;
    const thumbnail = extractFirstImage(block);
    if (!title && !anchor && !thumbnail) continue;
    const item = new ImageSearchMatch();
    item.similarity = simMatch ? `${simMatch[1]}%` : '';
    item.title = title;
    item.thumbnailUrl = thumbnail;
    if (anchor) {
      item.sourceUrl = anchor.url;
      item.sourceName = hostToName(anchor.url);
      if (!title && anchor.text) item.title = decodeEntities(anchor.text);
    }
    const creator = block.match(/Creator(?:\(s\))?:\s*<\/strong>\s*([^<]+)/);
    if (creator) item.author = decodeEntities(creator[1]);
    const dedup = item.key();
    if (seen.has(dedup)) continue;
    seen.add(dedup);
    results.push(item);
  }
  return results;
}

export function parseIqdbResults(html: string): ImageSearchMatch[] {
  const results: ImageSearchMatch[] = [];
  const seen = new Set<string>();
  const normalized = html.split('class="image"').join("class='image'");
  const blocks = normalized.split("<td class='image'>");
  for (let i = 1; i < blocks.length; i++) {
    const block = blocks[i];
    const simMatch = block.match(/([\d.]+)\s*%\s*similarity/);
    const illustId = extractPixivId(block);
    if (illustId > 0) {
      const key = `p${illustId}`;
      if (seen.has(key)) continue;
      seen.add(key);
      const item = new ImageSearchMatch();
      item.illustId = illustId;
      item.similarity = simMatch ? `${simMatch[1]}%` : '';
      results.push(item);
      continue;
    }
    const anchors = externalAnchors(block, 1);
    if (anchors.length === 0 || !simMatch) continue;
    const anchor = anchors[0];
    const item = new ImageSearchMatch();
    item.similarity = `${simMatch[1]}%`;
    item.sourceUrl = anchor.url;
    item.sourceName = hostToName(anchor.url);
    item.title = anchor.text ? decodeEntities(anchor.text) : '';
    const svc = block.match(/class=["']service-icon["'][^>]*>\s*([^<]+)/);
    if (svc) item.sourceName = decodeEntities(svc[1]);
    const thumb = block.match(/<img[^>]+src=["']([^"']+)["']/);
    if (thumb) {
      const src = thumb[1];
      item.thumbnailUrl = src.startsWith('/') ? `https://iqdb.org${src}` : absoluteUrl(src);
    }
    const dedup = item.key();
    if (seen.has(dedup)) continue;
    seen.add(dedup);
    results.push(item);
  }
  return results;
}

export function parseAscii2dResults(html: string): ImageSearchMatch[] {
  const results: ImageSearchMatch[] = [];
  const seen = new Set<string>();
  let blocks = html.split('<div class="row item-box"');
  if (blocks.length <= 1) {
    blocks = html.split('<div class="item-box');
  }
  for (let i = 1; i < blocks.length; i++) {
    const block = blocks[i];
    const illustId = extractPixivId(block);
    if (illustId > 0) {
      const key = `p${illustId}`;
      if (seen.has(key)) continue;
      seen.add(key);
      const item = new ImageSearchMatch();
      item.illustId = illustId;
      results.push(item);
      continue;
    }
    const anchors = externalAnchors(block, 2);
    if (anchors.length === 0) continue;
    const item = new ImageSearchMatch();
    item.sourceUrl = anchors[0].url;
    item.sourceName = hostToName(anchors[0].url);
    item.title = anchors[0].text ? decodeEntities(anchors[0].text) : '';
    if (anchors.length > 1 && anchors[1].text) {
      item.author = decodeEntities(anchors[1].text);
    }
    const thumb = block.match(/<img[^>]+src=["']([^"']+)["']/);
    if (thumb) {
      const src = thumb[1];
      item.thumbnailUrl = src.startsWith('/') ? `https://ascii2d.net${src}` : absoluteUrl(src);
    }
    const dedup = item.key();
    if (seen.has(dedup)) continue;
    seen.add(dedup);
    results.push(item);
  }
  return results;
}

export async function searchImageBySource(source: ImageSearchSource, jpeg: ArrayBuffer): Promise<ImageSearchMatch[]> {
  if (source === 'iqdb') {
    return parseIqdbResults(await multipartUpload(IQDB_URL, jpeg));
  }
  if (source === 'ascii2d') {
    return parseAscii2dResults(await multipartUpload(ASCII2D_URL, jpeg));
  }
  return parseSauceNaoResults(await multipartUpload(SAUCENAO_URL, jpeg));
}
