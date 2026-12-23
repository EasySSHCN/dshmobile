import { AAD_PREFIX, LIMITS } from "./constants.js";
import {
  parseJsonBytes,
  parseJsonText,
  utf8ByteLength,
  utf8Encode,
} from "./encoding.js";
import { ProtocolError } from "./errors.js";
import { validateInnerMessage, validateOuterEnvelope } from "./schema.js";
import type { InnerMessage, OuterEnvelope } from "./types.js";

export type AadFields = {
  to: string;
  seq: number;
  kid: string;
  n: string;
};

/**
 * AAD 精确字符串（§5.2）：
 *   dsh-mobile/v1|e2e|<to>|<seq>|<kid>|<n>
 * `<n>` 是无填充 base64url；`seq` 用十进制无前导零。
 */
export function buildAadString(fields: AadFields): string {
  return `${AAD_PREFIX}|${fields.to}|${fields.seq}|${fields.kid}|${fields.n}`;
}

export function buildAadBytes(fields: AadFields): Buffer {
  return utf8Encode(buildAadString(fields), "aad");
}

/**
 * 外层信封规范序列化：字段顺序固定为 v,t,to,seq,kid,n,ct，无空白，
 * UTF-8 编码，总字节数 ≤ 16MiB。
 */
export function serializeEnvelope(value: unknown): string {
  const env = validateOuterEnvelope(value);
  const json = JSON.stringify({
    v: env.v,
    t: env.t,
    to: env.to,
    seq: env.seq,
    kid: env.kid,
    n: env.n,
    ct: env.ct,
  });
  if (utf8ByteLength(json, "envelope") > LIMITS.MAX_WSS_FRAME_BYTES) {
    throw new ProtocolError("limit_exceeded", { field: "envelope", rule: "max_wss_frame" });
  }
  return json;
}

export function parseEnvelopeBytes(bytes: Uint8Array): OuterEnvelope {
  const value = parseJsonBytes(bytes, LIMITS.MAX_WSS_FRAME_BYTES, "envelope");
  return validateOuterEnvelope(value);
}

export function parseEnvelopeText(text: string): OuterEnvelope {
  const value = parseJsonText(text, LIMITS.MAX_WSS_FRAME_BYTES, "envelope");
  return validateOuterEnvelope(value);
}

export type SerializedInner = {
  inner: InnerMessage;
  json: string;
  bytes: Buffer;
};

/**
 * 内层明文规范序列化：先做完整 schema 校验，再按协议字段顺序输出 JSON。
 * 外层信封的 AAD 不依赖内层 JSON 字节序；内层字段顺序在本包内固定以便向量复算。
 */
export function serializeInnerMessage(value: unknown): SerializedInner {
  const inner = validateInnerMessage(value);
  const json = JSON.stringify(inner);
  const bytes = utf8Encode(json, "inner");
  if (bytes.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES) {
    throw new ProtocolError("limit_exceeded", { field: "inner", rule: "max_plaintext_json" });
  }
  return { inner, json, bytes };
}

export function parseInnerBytes(bytes: Uint8Array): InnerMessage {
  const value = parseJsonBytes(bytes, LIMITS.MAX_PLAINTEXT_JSON_BYTES, "inner");
  return validateInnerMessage(value);
}

export function parseInnerText(text: string): InnerMessage {
  const value = parseJsonText(text, LIMITS.MAX_PLAINTEXT_JSON_BYTES, "inner");
  return validateInnerMessage(value);
}
