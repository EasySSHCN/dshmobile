import { randomBytes, timingSafeEqual } from "node:crypto";
import { ProtocolError } from "./errors.js";

function isBase64UrlCode(code: number): boolean {
  return (code >= 48 && code <= 57) // 0-9
    || (code >= 65 && code <= 90) // A-Z
    || (code >= 97 && code <= 122) // a-z
    || code === 45 // -
    || code === 95; // _
}

function isBase64Code(code: number): boolean {
  return (code >= 48 && code <= 57)
    || (code >= 65 && code <= 90)
    || (code >= 97 && code <= 122)
    || code === 43 // +
    || code === 47; // /
}

/** 检查 JS 字符串是否是合法 Unicode（无孤立代理项）。 */
export function isWellFormedString(input: string): boolean {
  for (let i = 0; i < input.length; i += 1) {
    const c = input.charCodeAt(i);
    if (c >= 0xd800 && c <= 0xdbff) {
      const next = input.charCodeAt(i + 1);
      if (!(next >= 0xdc00 && next <= 0xdfff)) return false;
      i += 1;
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      return false;
    }
  }
  return true;
}

export function utf8Encode(input: string, field = "value"): Buffer {
  if (!isWellFormedString(input)) {
    throw new ProtocolError("schema_invalid", { field, rule: "well_formed_unicode" });
  }
  return Buffer.from(input, "utf8");
}

export function utf8ByteLength(input: string, field = "value"): number {
  return utf8Encode(input, field).length;
}

export function bytesToUtf8Strict(bytes: Uint8Array): string {
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new ProtocolError("invalid_json", { rule: "utf8" });
  }
}

export function parseJsonBytes(
  bytes: Uint8Array,
  maxBytes: number,
  field = "payload",
): unknown {
  if (bytes.length > maxBytes) {
    throw new ProtocolError("limit_exceeded", { field, rule: "max_bytes" });
  }
  const text = bytesToUtf8Strict(bytes);
  try {
    return JSON.parse(text) as unknown;
  } catch {
    throw new ProtocolError("invalid_json", { field, rule: "json" });
  }
}

export function parseJsonText(text: string, maxBytes: number, field = "payload"): unknown {
  const bytes = utf8Encode(text, field);
  return parseJsonBytes(bytes, maxBytes, field);
}

export function encodeJsonBytes(value: unknown, field = "payload"): Buffer {
  let text: string;
  try {
    text = JSON.stringify(value);
  } catch {
    throw new ProtocolError("schema_invalid", { field, rule: "json_serializable" });
  }
  if (typeof text !== "string") {
    throw new ProtocolError("schema_invalid", { field, rule: "json_serializable" });
  }
  return utf8Encode(text, field);
}

export function b64urlEncode(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString("base64url");
}

export type B64UrlDecodeOptions = {
  bytes?: number;
  allowEmpty?: boolean;
  field?: string;
};

/** 严格无填充 base64url 解码：对非规范尾比特抛错尾比特、填充符、空白与长度错误。 */
export function b64urlDecode(input: string, opts: B64UrlDecodeOptions = {}): Buffer {
  const field = opts.field ?? "value";
  if (typeof input !== "string") {
    throw new ProtocolError("base64_invalid", { field, rule: "type" });
  }
  if (input.length === 0) {
    if (opts.allowEmpty === true) return Buffer.alloc(0);
    throw new ProtocolError("base64_invalid", { field, rule: "empty" });
  }
  if (input.length % 4 === 1) {
    throw new ProtocolError("base64_invalid", { field, rule: "base64url" });
  }
  // 手写扫描而不是正则：ct 可达 16MiB，重复分组正则在长输入上会栈溢出。
  for (let i = 0; i < input.length; i += 1) {
    if (!isBase64UrlCode(input.charCodeAt(i))) {
      throw new ProtocolError("base64_invalid", { field, rule: "base64url" });
    }
  }
  const padded = input + "=".repeat((4 - (input.length % 4)) % 4);
  const decoded = Buffer.from(padded, "base64url");
  if (b64urlEncode(decoded) !== input) {
    throw new ProtocolError("base64_invalid", { field, rule: "canonical" });
  }
  if (opts.bytes !== undefined && decoded.length !== opts.bytes) {
    throw new ProtocolError("base64_invalid", { field, rule: "length" });
  }
  return decoded;
}

export function base64Encode(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString("base64");
}

export type Base64DecodeOptions = {
  maxBytes?: number;
  minBytes?: number;
  field?: string;
};

/** 严格标准 base64（带 = 填充）解码，用于图片 / 音频 data 字段。 */
export function base64Decode(input: string, opts: Base64DecodeOptions = {}): Buffer {
  const field = opts.field ?? "data";
  if (typeof input !== "string" || input.length === 0) {
    throw new ProtocolError("base64_invalid", { field, rule: "empty" });
  }
  if (input.length % 4 !== 0) {
    throw new ProtocolError("base64_invalid", { field, rule: "base64" });
  }
  // 手写扫描：图片 base64 可达 ~5.6MiB，避免长输入上的正则栈溢出。
  for (let i = 0; i < input.length; i += 1) {
    const code = input.charCodeAt(i);
    if (!isBase64Code(code) && code !== 61) { // '='
      throw new ProtocolError("base64_invalid", { field, rule: "base64" });
    }
  }
  if (opts.maxBytes !== undefined && input.length > 4 * Math.ceil(opts.maxBytes / 3) + 4) {
    throw new ProtocolError("limit_exceeded", { field, rule: "max_bytes" });
  }
  const decoded = Buffer.from(input, "base64");
  // 重新编码必须逐字符一致：对非规范尾比特抛错尾比特、错误填充、中间 '='、空白等。
  if (base64Encode(decoded) !== input) {
    throw new ProtocolError("base64_invalid", { field, rule: "canonical" });
  }
  if (opts.maxBytes !== undefined && decoded.length > opts.maxBytes) {
    throw new ProtocolError("limit_exceeded", { field, rule: "max_bytes" });
  }
  if (opts.minBytes !== undefined && decoded.length < opts.minBytes) {
    throw new ProtocolError("base64_invalid", { field, rule: "min_bytes" });
  }
  return decoded;
}

export function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  return timingSafeEqual(Buffer.from(a), Buffer.from(b));
}

export function randomBytesBuffer(length: number): Buffer {
  return randomBytes(length);
}

export function randomId(): string {
  return b64urlEncode(randomBytes(16));
}

export function bytesToHex(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString("hex");
}

export function hexToBytes(hex: string, field = "hex"): Buffer {
  if (typeof hex !== "string" || hex.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(hex)) {
    throw new ProtocolError("base64_invalid", { field, rule: "hex" });
  }
  return Buffer.from(hex, "hex");
}

export function concatBytes(...parts: readonly Uint8Array[]): Buffer {
  return Buffer.concat(parts.map((part) => Buffer.from(part)));
}
