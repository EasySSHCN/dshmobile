/**
 * ComposerLogic：输入框「引用 + 32KiB 发送上限」纯逻辑（无 UI/存储依赖，可 host 单测）。
 * 依据：docs/消息选择复制与回复引用-需求与设计记录-20261224.md §2.3 / §2.5 / §3。
 * 上限来源：协议 LIMITS.MAX_TEXT_BYTES = 32 * 1024（common/Limits.ets 的 Limits.MAX_TEXT_BYTES）。
 */

import { Limits } from '../common/Limits';

/** 发送上限（UTF-8 字节）；与协议 LIMITS.MAX_TEXT_BYTES 同源（common/Limits.ets:7）。 */
export const COMPOSER_MAX_TEXT_BYTES: number = Limits.MAX_TEXT_BYTES;

/** 上限来源说明（报告/排查用）。 */
export const COMPOSER_MAX_TEXT_BYTES_SOURCE: string = 'protocol LIMITS.MAX_TEXT_BYTES = 32 * 1024 (common/Limits.ets)';

/**
 * 回复引用事件（单一原子对象）：父页每次点击「回复」构造新对象并递增 seq；
 * Composer 用单一 @Prop quoteEvent + @Watch 接收，避免依赖兄弟 @Prop 同帧更新顺序。
 */
export interface QuoteEvent {
  seq: number;
  text: string;
  truncated: boolean;
}

/**
 * 纯 TS 实现的 UTF-8 字节计数（不依赖 Node Buffer / TextEncoder）：
 *  - ASCII 1 字节；U+0080–U+07FF 2 字节；U+0800–U+FFFF 3 字节；代理对（U+10000 以上）4 字节；
 *  - 孤立代理项按 U+FFFD 替换口径计 3 字节（与协议 Buffer.byteLength 的 UTF-8 编码一致）。
 */
export function utf8ByteLength(text: string): number {
  if (text === null || text === undefined) { return 0; }
  let bytes: number = 0;
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 0x80) {
      bytes += 1;
    } else if (code < 0x800) {
      bytes += 2;
    } else if (code >= 0xD800 && code <= 0xDBFF) {
      if (i + 1 < text.length) {
        const next: number = text.charCodeAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          bytes += 4;
          i++;
        } else {
          bytes += 3;
        }
      } else {
        bytes += 3;
      }
    } else {
      // 普通 BMP 3 字节；孤立低代理项同样按替换字符 3 字节。
      bytes += 3;
    }
  }
  return bytes;
}

/** `text.trim()` 后的 UTF-8 字节数（发送判定口径：实际发送 text.trim()）。 */
export function trimmedByteLength(text: string): number {
  if (text === null || text === undefined) { return 0; }
  return utf8ByteLength(text.trim());
}

/** 发送前判定：trim 后 UTF-8 字节数 ≤ 32 KiB。 */
export function canSendText(text: string): boolean {
  return trimmedByteLength(text) <= COMPOSER_MAX_TEXT_BYTES;
}

/**
 * 生成引用块：空正文 → ''；非空 → 保留内部换行/字符原样，去掉尾部已有 '\n' 后统一补一个 '\n'。
 */
export function buildQuote(body: string): string {
  if (body === null || body === undefined || body.length === 0) { return ''; }
  let end: number = body.length;
  while (end > 0 && body.charCodeAt(end - 1) === 0x0A) { end--; }
  return body.substring(0, end) + '\n';
}

/**
 * 追加引用：existing 为空 → buildQuote(body)；
 * 否则 existing + (existing 以 '\n' 结尾 ? '' : '\n') + buildQuote(body)；不删改 existing 任何字符。
 */
export function appendQuote(existing: string, body: string): string {
  const quote: string = buildQuote(body);
  if (existing === null || existing === undefined || existing.length === 0) { return quote; }
  const separator: string = existing.endsWith('\n') ? '' : '\n';
  return existing + separator + quote;
}
