/**
 * 会话图片显示修复（2026-12-24）纯逻辑：
 * - list 引用按 seq 合并进本地消息（补缺失 images、去重、保留已有 data/mediaType/宽高/size、绑定乐观图片）；
 * - 投影消息替换时保留本地乐观/已拉取的图片数据；
 * - 自动拉取候选选择（缺 data、去重、排除 in-flight/failed）；
 * - 附件内存缓存（按 attachmentRef，容量有界）；
 * - data URL 构造（真实 mediaType，空则回退 image/jpeg）。
 * 本文件不 import 任何 ArkUI/系统 API，可由 host 测试直接编译复算。
 */
import { SessionImageRef } from './Protocol';
import { ChatImageRef, ChatMessage } from './Message';

export interface CachedAttachment {
  data: string;
  mediaType: string;
  size?: number;
}

/** 自动拉取队列项（sessionId 用于 attachments.get；ref 为去重键）。 */
export interface AutoFetchJob {
  sessionId: string;
  ref: string;
}

/** 自动拉取并发上限（建议 ≤2；共用同一 E2E 通道）。 */
export const MAX_AUTO_IMAGE_FETCH: number = 2;
/** 内存附件缓存条目上限（按 attachmentRef，超出淘汰最旧；仅内存，不写盘）。 */
export const ATTACHMENT_CACHE_MAX: number = 24;

export function imageHasData(img: ChatImageRef): boolean {
  return img.data !== undefined && img.data.length > 0;
}

/** data URL：使用图片真实 mediaType；为空/异常时回退 image/jpeg。 */
export function imageDataUrl(mediaType: string, data: string): string {
  const mt: string = typeof mediaType === 'string' && mediaType.length > 0 ? mediaType : 'image/jpeg';
  return 'data:' + mt + ';base64,' + data;
}

export function copyChatImageRef(img: ChatImageRef): ChatImageRef {
  const out: ChatImageRef = { attachmentRef: img.attachmentRef, mediaType: img.mediaType };
  if (img.width !== undefined) { out.width = img.width; }
  if (img.height !== undefined) { out.height = img.height; }
  if (img.size !== undefined) { out.size = img.size; }
  if (img.data !== undefined) { out.data = img.data; }
  return out;
}

function applyCachedToImage(cache: Map<string, CachedAttachment> | undefined, img: ChatImageRef): boolean {
  if (cache === undefined || img.attachmentRef.length === 0) { return false; }
  const entry: CachedAttachment | undefined = cache.get(img.attachmentRef);
  if (entry === undefined) { return false; }
  let changed: boolean = false;
  if (!imageHasData(img) && entry.data.length > 0) {
    img.data = entry.data;
    changed = true;
  }
  if (entry.mediaType.length > 0 && img.mediaType !== entry.mediaType && changed) {
    img.mediaType = entry.mediaType;
  }
  if (entry.size !== undefined && img.size === undefined && changed) { img.size = entry.size; }
  return changed;
}

/**
 * history 合并/确认时保留本地图片数据：
 * - 目标消息（投影）无 images 而本地旧消息有（如自己刚发的 user 乐观图片）→ 整组保留（含 data，attachmentRef 可为空）；
 * - 目标消息已有 images → 按 attachmentRef 对齐补 data/mediaType/宽高/size（不覆盖投影已有值）。
 * 不修改 prev。返回目标是否发生变化。
 */
export function preserveProjectedLocalImages(target: ChatMessage, prev: ChatMessage | undefined): boolean {
  if (prev === undefined || prev.images.length === 0) { return false; }
  if (target.images.length === 0) {
    const copied: ChatImageRef[] = [];
    for (let i = 0; i < prev.images.length; i++) { copied.push(copyChatImageRef(prev.images[i])); }
    target.images = copied;
    return true;
  }
  let changed: boolean = false;
  for (let i = 0; i < target.images.length; i++) {
    const ti: ChatImageRef = target.images[i];
    if (ti.attachmentRef.length === 0) { continue; }
    for (let j = 0; j < prev.images.length; j++) {
      const pi: ChatImageRef = prev.images[j];
      if (pi.attachmentRef !== ti.attachmentRef) { continue; }
      if (!imageHasData(ti) && imageHasData(pi)) {
        ti.data = pi.data;
        changed = true;
      }
      if (ti.mediaType.length === 0 && pi.mediaType.length > 0) { ti.mediaType = pi.mediaType; changed = true; }
      if (ti.width === undefined && pi.width !== undefined) { ti.width = pi.width; changed = true; }
      if (ti.height === undefined && pi.height !== undefined) { ti.height = pi.height; changed = true; }
      if (ti.size === undefined && pi.size !== undefined) { ti.size = pi.size; changed = true; }
      break;
    }
  }
  return changed;
}

function findMessageBySeq(messages: ChatMessage[], seq: number): ChatMessage | undefined {
  for (let i = 0; i < messages.length; i++) {
    if (!messages[i].optimistic && messages[i].seq === seq) { return messages[i]; }
  }
  return undefined;
}

function hasImageRef(msg: ChatMessage, attachmentRef: string): boolean {
  for (let i = 0; i < msg.images.length; i++) {
    if (msg.images[i].attachmentRef === attachmentRef) { return true; }
  }
  return false;
}

/**
 * 把 session.attachments.list 的图片引用按 seq 合并进本地消息（就地修改，返回变化条数）。
 * - 仅匹配非乐观消息的 seq；无匹配 seq 的引用忽略；
 * - 已有同 attachmentRef 的去重；已有 data/mediaType/宽高/size 保留；
 * - user 与 assistant 一视同仁；
 * - 消息已有 attachmentRef 为空的本地图片（乐观发送带 data）时，优先按顺序绑定 ref（避免重复显示）；
 * - 提供 cache 时，新增/已有但缺 data 的图片立即用缓存回填。
 */
export function mergeSessionImages(messages: ChatMessage[], refs: SessionImageRef[],
  cache?: Map<string, CachedAttachment>): number {
  let changed: number = 0;
  for (let r = 0; r < refs.length; r++) {
    const ref: SessionImageRef = refs[r];
    if (ref.attachmentRef.length === 0) { continue; }
    const msg: ChatMessage | undefined = findMessageBySeq(messages, ref.seq);
    if (msg === undefined) { continue; }
    if (hasImageRef(msg, ref.attachmentRef)) {
      // 已有同 ref：仅补缺失 data（缓存命中时）。
      for (let i = 0; i < msg.images.length; i++) {
        if (msg.images[i].attachmentRef === ref.attachmentRef) {
          if (applyCachedToImage(cache, msg.images[i])) { changed++; }
          break;
        }
      }
      continue;
    }
    // 绑定未关联 ref 的本地图片（乐观消息确认后保留的带 data 图片），按顺序一一绑定。
    let bound: boolean = false;
    for (let i = 0; i < msg.images.length; i++) {
      const img: ChatImageRef = msg.images[i];
      if (img.attachmentRef.length !== 0) { continue; }
      img.attachmentRef = ref.attachmentRef;
      if (img.mediaType.length === 0) { img.mediaType = ref.mediaType; }
      if (img.width === undefined && ref.width !== undefined) { img.width = ref.width; }
      if (img.height === undefined && ref.height !== undefined) { img.height = ref.height; }
      if (img.size === undefined && ref.size !== undefined) { img.size = ref.size; }
      applyCachedToImage(cache, img);
      bound = true;
      changed++;
      break;
    }
    if (bound) { continue; }
    const added: ChatImageRef = { attachmentRef: ref.attachmentRef, mediaType: ref.mediaType };
    if (ref.width !== undefined) { added.width = ref.width; }
    if (ref.height !== undefined) { added.height = ref.height; }
    if (ref.size !== undefined) { added.size = ref.size; }
    applyCachedToImage(cache, added);
    msg.images.push(added);
    changed++;
  }
  return changed;
}

/** 用缓存回填所有缺 data 的引用图片（历史重载后避免重复下载）。返回变化条数。 */
export function applyCachedAttachments(messages: ChatMessage[], cache: Map<string, CachedAttachment>): number {
  let changed: number = 0;
  for (let m = 0; m < messages.length; m++) {
    const imgs: ChatImageRef[] = messages[m].images;
    for (let i = 0; i < imgs.length; i++) {
      const img: ChatImageRef = imgs[i];
      if (img.attachmentRef.length === 0 || imageHasData(img)) { continue; }
      if (applyCachedToImage(cache, img)) { changed++; }
    }
  }
  return changed;
}

/** 自动拉取候选：所有消息中 attachmentRef 非空、data 为空、且不在 excluded 中的唯一 ref（保序去重）。 */
export function collectAutoFetchRefs(messages: ChatMessage[], excluded: string[]): string[] {
  const out: string[] = [];
  for (let m = 0; m < messages.length; m++) {
    const imgs: ChatImageRef[] = messages[m].images;
    for (let i = 0; i < imgs.length; i++) {
      const img: ChatImageRef = imgs[i];
      if (img.attachmentRef.length === 0 || imageHasData(img)) { continue; }
      if (excluded.indexOf(img.attachmentRef) >= 0 || out.indexOf(img.attachmentRef) >= 0) { continue; }
      out.push(img.attachmentRef);
    }
  }
  return out;
}

/** 把拉取到的数据写入本会话所有匹配 ref 且缺 data 的图片；返回是否有变化。 */
export function applyAttachmentToMessages(messages: ChatMessage[], ref: string, data: string,
  mediaType: string, size?: number): boolean {
  if (ref.length === 0 || data.length === 0) { return false; }
  let changed: boolean = false;
  for (let m = 0; m < messages.length; m++) {
    const imgs: ChatImageRef[] = messages[m].images;
    for (let i = 0; i < imgs.length; i++) {
      const img: ChatImageRef = imgs[i];
      if (img.attachmentRef !== ref || imageHasData(img)) { continue; }
      img.data = data;
      if (mediaType.length > 0) { img.mediaType = mediaType; }
      if (size !== undefined) { img.size = size; }
      changed = true;
    }
  }
  return changed;
}

/** 在本会话消息中查找某 ref 已存在的图片数据（跨消息复用，避免重复下载）。 */
export function findAttachmentData(messages: ChatMessage[], ref: string): CachedAttachment | undefined {
  for (let m = 0; m < messages.length; m++) {
    const imgs: ChatImageRef[] = messages[m].images;
    for (let i = 0; i < imgs.length; i++) {
      const img: ChatImageRef = imgs[i];
      if (img.attachmentRef === ref && imageHasData(img)) {
        const out: CachedAttachment = { data: img.data as string, mediaType: img.mediaType };
        if (img.size !== undefined) { out.size = img.size; }
        return out;
      }
    }
  }
  return undefined;
}

/** 写入/刷新附件缓存（按 attachmentRef；超出 maxEntries 淘汰最旧条目）。 */
export function cacheAttachment(cache: Map<string, CachedAttachment>, ref: string, data: string,
  mediaType: string, size?: number, maxEntries: number = ATTACHMENT_CACHE_MAX): void {
  if (ref.length === 0 || data.length === 0) { return; }
  const entry: CachedAttachment = { data: data, mediaType: mediaType.length > 0 ? mediaType : 'image/jpeg' };
  if (size !== undefined) { entry.size = size; }
  if (cache.has(ref)) { cache.delete(ref); }
  cache.set(ref, entry);
  while (cache.size > maxEntries) {
    let oldest: string = '';
    cache.forEach((value: CachedAttachment, key: string) => {
      if (oldest.length === 0) { oldest = key; }
    });
    if (oldest.length === 0) { break; }
    cache.delete(oldest);
  }
}

export function cachedAttachment(cache: Map<string, CachedAttachment>, ref: string): CachedAttachment | undefined {
  return cache.get(ref);
}
