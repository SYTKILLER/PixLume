import zlib from '@ohos.zlib';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { directDownloader } from './network/DirectDownloader';
import { createLogger } from './Logger';
import { UgoiraMetadata } from '../../services/PixivTypes';

const logger = createLogger('UgoiraCache')
let metaWriteId: number = 0

/** 帧包尺寸档位（对应 Pixiv zip URL 中的 600x600 / 1920x1080 标记） */
export type UgoiraSize = '600x600' | '1920x1080'

/** 已解压的帧序列：paths 与 delays 一一对应（顺序即播放顺序） */
export interface UgoiraFrames {
  paths: string[]
  delays: number[]
}

interface CachedFrame {
  file: string
  delay: number
}

interface CachedMeta {
  frames: CachedFrame[]
}

interface CacheDirEntry {
  path: string
  mtime: number
}

/** 仅允许安全单段文件名，防止路径遍历（../ 或路径分隔符） */
const SAFE_FRAME_FILE_RE = /^[a-zA-Z0-9._-]+$/;
/** 动图缓存最多保留的目录数（按 mtime 淘汰最旧条目，防止 cacheDir 无限膨胀） */
const MAX_CACHED_UGOIRA_DIRS = 20;

// 按 (illustId, size) 隔离的单飞锁：播放与转码/导出并发触发时只下载解压一次
const inflightFrames: Map<string, Promise<UgoiraFrames>> = new Map();
const inflightZips: Map<string, Promise<string>> = new Map();

function isSafeFrameName(name: string): boolean {
  return typeof name === 'string' && name.length > 0 && name !== '.' && name !== '..'
    && !name.includes('..') && SAFE_FRAME_FILE_RE.test(name);
}

async function fileExists(path: string): Promise<boolean> {
  try {
    return await fs.access(path);
  } catch (_e) {
    return false;
  }
}

async function ensureDir(dirPath: string): Promise<void> {
  if (!(await fileExists(dirPath))) {
    await fs.mkdir(dirPath, true);
  }
}

function ugoiraBaseDir(context: common.Context): string {
  return `${context.cacheDir}/ugoira`;
}

function cacheRootOf(context: common.Context, illustId: number): string {
  return `${ugoiraBaseDir(context)}/${illustId}`;
}

function zipPathOf(context: common.Context, illustId: number, size: UgoiraSize): string {
  return `${cacheRootOf(context, illustId)}/ugoira_${size}.zip`;
}

function framesDirOf(context: common.Context, illustId: number, size: UgoiraSize): string {
  return `${cacheRootOf(context, illustId)}/frames_${size}`;
}

function metaPathOf(context: common.Context, illustId: number): string {
  return `${cacheRootOf(context, illustId)}/meta.json`;
}

function getErrMsg(e: Object): string {
  const err = e as Error;
  return err?.message ?? String(e);
}

/** 递归删除目录（decompressFile 不接受已存在的目标目录，重新解压前必须清理） */
export async function removeDirRecursive(dirPath: string): Promise<void> {
  if (!(await fileExists(dirPath))) return;
  try {
    const names: string[] = await fs.listFile(dirPath);
    for (const name of names) {
      const child = `${dirPath}/${name}`;
      if ((await fs.stat(child)).isDirectory()) {
        await removeDirRecursive(child);
      } else {
        await fs.unlink(child);
      }
    }
    await fs.rmdir(dirPath);
  } catch (e) {
    logger.warn(`removeDirRecursive failed: ${dirPath}, ${getErrMsg(e)}`);
  }
}

async function deleteFileIfExists(filePath: string): Promise<void> {
  try {
    if (await fileExists(filePath)) await fs.unlink(filePath);
  } catch (e) {
    logger.warn(`deleteFile failed: ${filePath}, ${getErrMsg(e)}`);
  }
}

/** 淘汰最旧的动图缓存目录，保留当前活跃目录 */
async function pruneUgoiraCache(context: common.Context, keepIllustId: number): Promise<void> {
  try {
    const base = ugoiraBaseDir(context);
    if (!(await fileExists(base))) return;
    const names = await fs.listFile(base);
    if (names.length <= MAX_CACHED_UGOIRA_DIRS) return;
    const entries: CacheDirEntry[] = [];
    for (const name of names) {
      if (name === String(keepIllustId)) continue;
      const p = `${base}/${name}`;
      try {
        const stat = await fs.stat(p);
        entries.push({ path: p, mtime: stat.mtime });
      } catch (_e) { /* ignore */ }
    }
    entries.sort((a, b) => a.mtime - b.mtime);
    const removeCount = Math.max(0, names.length - MAX_CACHED_UGOIRA_DIRS);
    for (let i = 0; i < removeCount && i < entries.length; i++) {
      await removeDirRecursive(entries[i].path);
    }
  } catch (e) {
    logger.warn(`pruneUgoiraCache failed: ${getErrMsg(e)}`);
  }
}

async function readCachedMeta(context: common.Context, illustId: number): Promise<CachedMeta | null> {
  try {
    const metaPath = metaPathOf(context, illustId);
    if (!(await fileExists(metaPath))) return null;
    const parsed = JSON.parse(await fs.readText(metaPath)) as CachedMeta;
    if (!parsed || !Array.isArray(parsed.frames) || parsed.frames.length === 0) return null;
    return parsed;
  } catch (_e) {
    return null;
  }
}

async function writeMetaAtomically(context: common.Context, illustId: number, frames: CachedFrame[]): Promise<void> {
  const root = cacheRootOf(context, illustId);
  const metaPath = metaPathOf(context, illustId);
  const tmpPath = `${metaPath}.${++metaWriteId}.tmp`;
  try {
    await ensureDir(root);
    const file: fs.File = await fs.open(tmpPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    try {
      const cachedMeta: CachedMeta = { frames };
      await fs.write(file.fd, JSON.stringify(cachedMeta));
    } finally {
      try { await fs.close(file); } catch (_e) { /* ignore */ }
    }
    await fs.rename(tmpPath, metaPath);
  } catch (e) {
    await deleteFileIfExists(tmpPath);
    logger.warn(`write meta.json failed: ${getErrMsg(e)}`);
  }
}

/**
 * 读取已解压的帧缓存；任一帧文件缺失或文件名非法即视为未命中。
 */
export async function loadCachedUgoiraFrames(context: common.Context, illustId: number,
  size: UgoiraSize): Promise<UgoiraFrames | null> {
  const meta = await readCachedMeta(context, illustId);
  if (!meta) return null;
  const dir = framesDirOf(context, illustId, size);
  const paths: string[] = [];
  for (const frame of meta.frames) {
    if (!isSafeFrameName(frame.file)) {
      logger.warn(`Rejected unsafe ugoira frame filename: ${frame.file}`);
      return null;
    }
    const path = `${dir}/${frame.file}`;
    if (!(await fileExists(path))) return null;
    paths.push(path);
  }
  return { paths: paths, delays: meta.frames.map(f => f.delay) };
}

/** 按尺寸档位推导帧包地址：600x600 之外的档位由 medium URL 标记替换得出 */
function zipUrlForSize(mediumUrl: string, size: UgoiraSize): string {
  if (size === '600x600') return mediumUrl;
  const large = mediumUrl.replace('600x600', size);
  return large === mediumUrl ? mediumUrl : large;
}

/**
 * 确保指定尺寸的帧序列已解压就绪（带单飞锁、路径校验、原子落盘与缓存淘汰）：
 * 缓存命中直接返回；否则下载 zip → 解压 → 校验全部帧合法后再落盘 meta.json。
 */
export async function ensureUgoiraFrames(context: common.Context, illustId: number,
  meta: UgoiraMetadata, size: UgoiraSize, onProgress?: (percent: number) => void): Promise<UgoiraFrames> {
  const cached = await loadCachedUgoiraFrames(context, illustId, size);
  if (cached) {
    onProgress?.(100);
    return cached;
  }
  if (!meta.zip_urls?.medium || !meta.frames || meta.frames.length === 0) {
    throw new Error('ugoira metadata incomplete');
  }
  // 解压前即校验所有帧文件名合法，防止路径遍历
  for (const frame of meta.frames) {
    if (!isSafeFrameName(frame.file)) {
      throw new Error(`Invalid ugoira frame name: ${frame.file}`);
    }
  }

  const key = `${illustId}_${size}`;
  const existing = inflightFrames.get(key);
  if (existing) {
    return existing;
  }

  const job = (async (): Promise<UgoiraFrames> => {
    const root = cacheRootOf(context, illustId);
    await ensureDir(root);

    const zipPath = zipPathOf(context, illustId, size);
    if (!(await fileExists(zipPath))) {
      const url = zipUrlForSize(meta.zip_urls.medium, size);
      logger.info(`download ugoira zip: ${url}`);
      const ok = await directDownloader.download(url, zipPath,
        (percent: number) => onProgress?.(Math.floor(percent * 0.9)));
      if (!ok) {
        await deleteFileIfExists(zipPath);
        throw new Error(`ugoira zip download failed: ${url}`);
      }
    }

    const dir = framesDirOf(context, illustId, size);
    await removeDirRecursive(dir);
    await ensureDir(dir);
    onProgress?.(95);
    await zlib.decompressFile(zipPath, dir);

    // 校验所有目标帧确实存在后，再原子写入 meta.json
    const paths: string[] = [];
    for (const frame of meta.frames) {
      const p = `${dir}/${frame.file}`;
      if (!(await fileExists(p))) {
        await removeDirRecursive(dir);
        throw new Error('ugoira frames incomplete after unzip');
      }
      paths.push(p);
    }
    await writeMetaAtomically(context, illustId, meta.frames);
    await pruneUgoiraCache(context, illustId);
    onProgress?.(100);
    return { paths, delays: meta.frames.map(f => f.delay) };
  })().finally(() => {
    inflightFrames.delete(key);
  });

  inflightFrames.set(key, job);
  return job;
}

/**
 * 确保动图原始帧 ZIP 包在沙箱缓存就绪并返回文件路径（用于无损 ZIP 导出，带单飞锁）。
 */
export async function ensureUgoiraZipPath(
  context: common.Context,
  illustId: number,
  meta: UgoiraMetadata,
  size: UgoiraSize,
  onProgress?: (percent: number) => void
): Promise<string> {
  if (!meta.zip_urls?.medium) {
    throw new Error('ugoira metadata incomplete');
  }
  const key = `${illustId}_${size}`;
  const existing = inflightZips.get(key);
  if (existing) {
    return existing;
  }

  const job = (async (): Promise<string> => {
    const root = cacheRootOf(context, illustId);
    await ensureDir(root);
    const zipPath = zipPathOf(context, illustId, size);
    if (await fileExists(zipPath)) {
      try {
        if ((await fs.stat(zipPath)).size > 0) {
          onProgress?.(100);
          return zipPath;
        }
      } catch (_e) { /* re-download */ }
    }
    const url = zipUrlForSize(meta.zip_urls.medium, size);
    logger.info(`download ugoira zip for export: ${url}`);
    const ok = await directDownloader.download(url, zipPath, (percent: number) => onProgress?.(percent));
    if (!ok) {
      await deleteFileIfExists(zipPath);
      throw new Error(`ugoira zip download failed: ${url}`);
    }
    await pruneUgoiraCache(context, illustId);
    onProgress?.(100);
    return zipPath;
  })().finally(() => {
    inflightZips.delete(key);
  });

  inflightZips.set(key, job);
  return job;
}

/** 清理指定尺寸的转码缓存（zip + 帧目录），meta.json 保留 */
export async function clearUgoiraFrames(context: common.Context, illustId: number, size: UgoiraSize): Promise<void> {
  await removeDirRecursive(framesDirOf(context, illustId, size));
  await deleteFileIfExists(zipPathOf(context, illustId, size));
}
