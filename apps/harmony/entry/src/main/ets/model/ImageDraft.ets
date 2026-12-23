/**
 * ImageDraft：上行图片草稿（B-15 缩略图预览）的纯逻辑。
 * - 不依赖任何系统 Kit，主机测试可直接复制 .ets -> .ts 执行；
 * - 图片内容只保存在内存（base64），不写入 Preferences / 磁盘 / 相册；
 * - 限额与 protocol 包一致：≤4 张、单张 ≤4MiB、合计 ≤8MiB。
 */
import { Limits } from '../common/Limits';
import { ImageContent, PromptContent, TextContent } from './Protocol';

export interface PickedImage {
  name: string;
  mediaType: string;
  base64: string;
  byteLength: number;
  width: number;
  height: number;
}

export interface DraftSummary {
  count: number;
  totalBytes: number;
  maxCount: number;
  maxImageBytes: number;
  maxTotalBytes: number;
  canSend: boolean;
}

/** 构造 ArkUI Image 可用的 data URL（mediaType 缺省回退 image/jpeg）。 */
export function previewDataUrl(image: PickedImage): string {
  const mediaType: string = image.mediaType.length > 0 ? image.mediaType : 'image/jpeg';
  return 'data:' + mediaType + ';base64,' + image.base64;
}

/** 字节数展示文案（<1KiB 取整；否则一位小数 KB/MB）。 */
export function formatByteSize(bytes: number): string {
  if (bytes < 1024) { return Math.max(0, Math.round(bytes)) + ' B'; }
  if (bytes < 1024 * 1024) { return (bytes / 1024).toFixed(1) + ' KB'; }
  return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
}

/** 汇总待发送图片的张数/总大小与是否可发送（限额取自 Limits）。 */
export function summarizeDraft(images: PickedImage[]): DraftSummary {
  let total: number = 0;
  let overSingle: boolean = false;
  for (let i = 0; i < images.length; i++) {
    total += images[i].byteLength;
    if (images[i].byteLength > Limits.MAX_IMAGE_BYTES) { overSingle = true; }
  }
  const summary: DraftSummary = {
    count: images.length,
    totalBytes: total,
    maxCount: Limits.MAX_IMAGES,
    maxImageBytes: Limits.MAX_IMAGE_BYTES,
    maxTotalBytes: Limits.MAX_TOTAL_IMAGE_BYTES,
    canSend: images.length > 0 && images.length <= Limits.MAX_IMAGES && !overSingle
      && total <= Limits.MAX_TOTAL_IMAGE_BYTES
  };
  return summary;
}

/**
 * 追加上行图片：不修改入参；按上限（≤4 张、单张 ≤4MiB、合计 ≤8MiB）保留能放入的图片。
 * 已超限的存量项原样保留（由 summarizeDraft 标 canSend=false），避免静默丢用户已选内容。
 */
export function appendDraftImages(existing: PickedImage[], incoming: PickedImage[]): PickedImage[] {
  const out: PickedImage[] = [];
  let total: number = 0;
  for (let i = 0; i < existing.length; i++) {
    out.push(existing[i]);
    total += existing[i].byteLength;
  }
  for (let j = 0; j < incoming.length; j++) {
    if (out.length >= Limits.MAX_IMAGES) { break; }
    const img: PickedImage = incoming[j];
    if (img.byteLength <= 0 || img.byteLength > Limits.MAX_IMAGE_BYTES) { continue; }
    if (total + img.byteLength > Limits.MAX_TOTAL_IMAGE_BYTES) { continue; }
    out.push(img);
    total += img.byteLength;
  }
  return out;
}

/**
 * 构造 session.prompt 的 content 数组（纯逻辑，主机测试可直接复算）：
 * - 非空白文本才加入 text part；
 * - 图片 part 形状固定为 `{ type:'image', mediaType, data, name? }`，data 为裸标准 base64
 *   （不带 data: URL 前缀、含 '=' 填充）；name 为空串时省略（协议要求 name ≥1 字节）。
 * 与 DshMobile/packages/protocol/src/schema.ts 的 validatePromptContent 和网关
 * dispatcher.handlePrompt 的白名单（type/mediaType/data/name）保持一致。
 */
export function buildImagePromptContent(images: PickedImage[], text: string): PromptContent[] {
  const content: PromptContent[] = [];
  if (text.trim().length > 0) {
    const t: TextContent = { type: 'text', text: text };
    content.push(t);
  }
  for (let i = 0; i < images.length; i++) {
    const img: ImageContent = { type: 'image', mediaType: images[i].mediaType, data: images[i].base64 };
    if (images[i].name.length > 0) { img.name = images[i].name; }
    content.push(img);
  }
  return content;
}

/** 按索引移除一项并返回新数组（不修改入参；越界时返回等长副本）。 */
export function removeDraftImageAt<T>(items: T[], index: number): T[] {
  const out: T[] = [];
  for (let i = 0; i < items.length; i++) {
    if (i !== index) { out.push(items[i]); }
  }
  return out;
}
