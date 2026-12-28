import {
  BUSINESS_METHODS,
  CRYPTO,
  EVENT_METHODS,
  IMAGE_MEDIA_TYPES,
  LIMITS,
  PAKE,
  PAKE_ERROR_REASONS,
  PAKE_SUITE,
  PROTOCOL_VERSION,
  RATE_AND_DEDUPE,
  SESSION_ARCHIVED_MODES,
  SESSION_WORKSPACE_SCOPES,
  WIRE_ERROR_CODES,
  WIRE_ERROR_RETRYABLE,
  isAllowedWireErrorMessage,
  type BusinessMethod,
  type EventMethod,
  type ImageMediaType,
  type PakeErrorReason,
  type WireErrorCode,
} from "./constants.js";
import {
  b64urlDecode,
  base64Decode,
  constantTimeEqual,
  utf8ByteLength,
  utf8Encode,
} from "./encoding.js";
import { ProtocolError } from "./errors.js";
import type {
  AnyRequestParams,
  AttachmentsGetParams,
  AttachmentsGetResult,
  ControlFrame,
  ImageContent,
  InnerMessage,
  InnerRequest,
  JsonValue,
  OuterEnvelope,
  PairPakeConfirm,
  PairPakeError,
  PairPakeStart,
  PairPakeVerify,
  PairingPayload,
  PakeMhfParams,
  PakeParams,
  PakeQrPayloadV2,
  ProjectedImage,
  ProjectedItem,
  ProjectedMessage,
  ProjectedTurnEnd,
  PromptContent,
  QrPayload,
  RequestParamsMap,
  ResultMap,
  SessionArchiveParams,
  SessionArchiveResult,
  SessionAttachmentImage,
  SessionAttachmentsListParams,
  SessionAttachmentsListResult,
  SessionAwaitParams,
  SessionAwaitResult,
  SessionCreateParams,
  SessionCreateResult,
  SessionHistoryParams,
  SessionHistoryResult,
  SessionListParams,
  SessionListResult,
  SessionPromptParams,
  SessionPromptResult,
  SessionSummary,
  TextContent,
  VoiceTranscribeParams,
  VoiceTranscribeResult,
  WireError,
} from "./types.js";

const KID_RE = /^[A-Za-z0-9_-]{1,64}$/;
const RECIPIENT_RE = /^(?:d|pair):[A-Za-z0-9_-]{22}$/;
const SESSION_ID_RE = /^[A-Za-z0-9_.:-]{1,128}$/;
const SAFE_REF_RE = /^[A-Za-z0-9_.:-]{1,512}$/;
const STATE_RE = /^[A-Za-z0-9_.:-]{1,128}$/;
const LANGUAGE_RE = /^[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8}){0,4}$/;

export function expectObject(value: unknown, field: string): Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new ProtocolError("schema_invalid", { field, rule: "type_object" });
  }
  const proto = Object.getPrototypeOf(value) as unknown;
  if (proto !== Object.prototype && proto !== null) {
    throw new ProtocolError("schema_invalid", { field, rule: "plain_object" });
  }
  return value as Record<string, unknown>;
}

export function expectKeys(
  obj: Record<string, unknown>,
  field: string,
  required: readonly string[],
  optional: readonly string[] = [],
): void {
  const allowed = new Set<string>([...required, ...optional]);
  for (const key of Object.keys(obj)) {
    if (!allowed.has(key)) {
      throw new ProtocolError("schema_invalid", {
        field: field.length > 0 ? `${field}.${key}` : key,
        rule: "unknown_field",
      });
    }
  }
  for (const key of required) {
    if (!Object.prototype.hasOwnProperty.call(obj, key)) {
      throw new ProtocolError("schema_invalid", {
        field: field.length > 0 ? `${field}.${key}` : key,
        rule: "required",
      });
    }
  }
}

export type StringRule = {
  minBytes?: number;
  maxBytes: number;
  pattern?: RegExp;
  /** 超过 maxBytes 时按 too_large（limit_exceeded）而不是 schema_invalid 报错。 */
  tooLarge?: boolean;
};

export function expectString(value: unknown, field: string, rule: StringRule): string {
  if (typeof value !== "string") {
    throw new ProtocolError("schema_invalid", { field, rule: "type_string" });
  }
  const bytes = utf8Encode(value, field).length;
  if (bytes > rule.maxBytes) {
    if (rule.tooLarge === true) {
      throw new ProtocolError("limit_exceeded", { field, rule: "string_length" });
    }
    throw new ProtocolError("schema_invalid", { field, rule: "string_length" });
  }
  if (bytes < (rule.minBytes ?? 0)) {
    throw new ProtocolError("schema_invalid", { field, rule: "string_length" });
  }
  if (rule.pattern !== undefined && !rule.pattern.test(value)) {
    throw new ProtocolError("schema_invalid", { field, rule: "pattern" });
  }
  return value;
}

export function expectInteger(
  value: unknown,
  field: string,
  rule: { min?: number; max?: number } = {},
): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value)) {
    throw new ProtocolError("schema_invalid", { field, rule: "type_integer" });
  }
  if (value < (rule.min ?? 0) || value > (rule.max ?? Number.MAX_SAFE_INTEGER)) {
    throw new ProtocolError("schema_invalid", { field, rule: "integer_range" });
  }
  return value;
}

export function expectBoolean(value: unknown, field: string): boolean {
  if (typeof value !== "boolean") {
    throw new ProtocolError("schema_invalid", { field, rule: "type_boolean" });
  }
  return value;
}

export function expectArray(
  value: unknown,
  field: string,
  rule: { min?: number; max: number },
): unknown[] {
  if (!Array.isArray(value)) {
    throw new ProtocolError("schema_invalid", { field, rule: "type_array" });
  }
  if (value.length < (rule.min ?? 0) || value.length > rule.max) {
    throw new ProtocolError("schema_invalid", { field, rule: "array_length" });
  }
  return value;
}

export function expectEnum<T extends string>(
  value: unknown,
  field: string,
  allowed: readonly T[],
): T {
  const list: readonly string[] = allowed;
  if (typeof value !== "string" || !list.includes(value)) {
    throw new ProtocolError("schema_invalid", { field, rule: "enum" });
  }
  return value as T;
}

export function expectLiteral<T extends string | boolean | number>(
  value: unknown,
  field: string,
  expected: T,
): T {
  if (value !== expected) {
    throw new ProtocolError("schema_invalid", { field, rule: "const" });
  }
  return expected;
}

export function expectB64UrlBytes(
  value: unknown,
  field: string,
  bytes?: number,
): Buffer {
  if (typeof value !== "string") {
    throw new ProtocolError("schema_invalid", { field, rule: "type_string" });
  }
  return b64urlDecode(value, bytes === undefined ? { field } : { field, bytes });
}

export function expectId(value: unknown, field: string): string {
  const text = expectString(value, field, { minBytes: 1, maxBytes: 64 });
  b64urlDecode(text, { bytes: CRYPTO.ID_BYTES, field });
  return text;
}

export function expectDeviceName(value: unknown, field: string): string {
  return expectString(value, field, { minBytes: 1, maxBytes: LIMITS.MAX_DEVICE_NAME_BYTES });
}

export function validateKid(value: unknown, field = "kid"): string {
  return expectString(value, field, { minBytes: 1, maxBytes: 64, pattern: KID_RE });
}

export function validateRecipientHandle(to: unknown, field = "envelope.to"): string {
  return expectString(to, field, { minBytes: 4, maxBytes: 64, pattern: RECIPIENT_RE });
}

export function validateJsonValue(value: unknown, field: string, depth = 0): JsonValue {
  if (depth > 64) {
    throw new ProtocolError("schema_invalid", { field, rule: "json_depth" });
  }
  if (value === null) return null;
  if (typeof value === "string") {
    utf8Encode(value, field);
    return value;
  }
  if (typeof value === "boolean") return value;
  if (typeof value === "number") {
    if (!Number.isFinite(value)) {
      throw new ProtocolError("schema_invalid", { field, rule: "json_number" });
    }
    return value;
  }
  if (Array.isArray(value)) {
    const out: JsonValue[] = [];
    for (let i = 0; i < value.length; i += 1) {
      out.push(validateJsonValue(value[i], `${field}[${i}]`, depth + 1));
    }
    return out;
  }
  if (typeof value === "object") {
    const obj = expectObject(value, field);
    const out: { [key: string]: JsonValue } = {};
    for (const key of Object.keys(obj)) {
      utf8Encode(key, field);
      out[key] = validateJsonValue(obj[key], `${field}.${key}`, depth + 1);
    }
    return out;
  }
  throw new ProtocolError("schema_invalid", { field, rule: "json_value" });
}

export function validateOuterEnvelope(value: unknown): OuterEnvelope {
  const obj = expectObject(value, "envelope");
  expectKeys(obj, "envelope", ["v", "t", "to", "seq", "kid", "n", "ct"]);
  if (obj.v !== PROTOCOL_VERSION) {
    throw new ProtocolError("version_unsupported", { field: "envelope.v", rule: "const" });
  }
  if (obj.t !== "e2e") {
    throw new ProtocolError("schema_invalid", { field: "envelope.t", rule: "const" });
  }
  const to = validateRecipientHandle(obj.to, "envelope.to");
  const seq = expectInteger(obj.seq, "envelope.seq", {
    min: 1,
    max: CRYPTO.MAX_FRAME_SEQ,
  });
  const kid = validateKid(obj.kid, "envelope.kid");
  const n = expectString(obj.n, "envelope.n", { minBytes: 1, maxBytes: 64 });
  b64urlDecode(n, { bytes: CRYPTO.NONCE_BYTES, field: "envelope.n" });
  const ctText = expectString(obj.ct, "envelope.ct", {
    minBytes: 1,
    maxBytes: LIMITS.MAX_WSS_FRAME_BYTES,
  });
  const ct = b64urlDecode(ctText, { field: "envelope.ct" });
  if (
    ct.length < CRYPTO.GCM_TAG_BYTES + 1 ||
    ct.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES + CRYPTO.GCM_TAG_BYTES
  ) {
    throw new ProtocolError("limit_exceeded", { field: "envelope.ct", rule: "ciphertext_length" });
  }
  return { v: 1, t: "e2e", to, seq, kid, n, ct: ctText };
}

export function validateWireError(value: unknown): WireError {
  const obj = expectObject(value, "error");
  expectKeys(obj, "error", ["code", "message", "retryable"], ["retryAfterMs"]);
  const code = expectEnum(obj.code, "error.code", WIRE_ERROR_CODES);
  const message = expectString(obj.message, "error.message", {
    minBytes: 1,
    maxBytes: LIMITS.MAX_ERROR_MESSAGE_BYTES,
  });
  if (!isAllowedWireErrorMessage(code, message)) {
    throw new ProtocolError("schema_invalid", { field: "error.message", rule: "catalog" });
  }
  const retryable = expectBoolean(obj.retryable, "error.retryable");
  // 只有 conflict 的 retryable 允许按实例变化（busy=true；参数/幂等冲突=false）。
  if (code !== "conflict" && retryable !== WIRE_ERROR_RETRYABLE[code]) {
    throw new ProtocolError("schema_invalid", { field: "error.retryable", rule: "catalog" });
  }
  const error: WireError = { code, message, retryable };
  if (obj.retryAfterMs !== undefined) {
    error.retryAfterMs = expectInteger(obj.retryAfterMs, "error.retryAfterMs", {
      min: 1,
      max: LIMITS.MAX_RETRY_AFTER_MS,
    });
  }
  return error;
}

export function validateInnerMessage(value: unknown): InnerMessage {
  const obj = expectObject(value, "inner");
  if (obj.v !== PROTOCOL_VERSION) {
    throw new ProtocolError("version_unsupported", { field: "inner.v", rule: "const" });
  }
  const kind = obj.kind;
  if (kind === "req") {
    expectKeys(obj, "inner", ["v", "id", "kind", "method", "params", "ts"]);
    const id = expectId(obj.id, "inner.id");
    const method = expectEnum(obj.method, "inner.method", BUSINESS_METHODS);
    const params = validateRequestParams(method, obj.params, "inner.params");
    const ts = expectInteger(obj.ts, "inner.ts");
    return { v: 1, id, kind: "req", method, params, ts } as InnerRequest;
  }
  if (kind === "res") {
    if (typeof obj.ok !== "boolean") {
      throw new ProtocolError("schema_invalid", { field: "inner.ok", rule: "type_boolean" });
    }
    const id = expectId(obj.id, "inner.id");
    const ts = expectInteger(obj.ts, "inner.ts");
    if (obj.ok) {
      expectKeys(obj, "inner", ["v", "id", "kind", "ok", "result", "ts"]);
      const result = validateJsonValue(obj.result, "inner.result");
      return { v: 1, id, kind: "res", ok: true, result, ts };
    }
    expectKeys(obj, "inner", ["v", "id", "kind", "ok", "error", "ts"]);
    const error = validateWireError(obj.error);
    return { v: 1, id, kind: "res", ok: false, error, ts };
  }
  if (kind === "evt") {
    expectKeys(obj, "inner", ["v", "id", "kind", "method", "params", "ts"]);
    const id = expectId(obj.id, "inner.id");
    const method = expectEnum(obj.method, "inner.method", EVENT_METHODS);
    const paramsObj = expectObject(obj.params, "inner.params");
    expectKeys(paramsObj, "inner.params", ["item"]);
    const item = validateProjectedItem(paramsObj.item, "inner.params.item");
    const ts = expectInteger(obj.ts, "inner.ts");
    return { v: 1, id, kind: "evt", method, params: { item }, ts };
  }
  throw new ProtocolError("schema_invalid", { field: "inner.kind", rule: "enum" });
}

const PNG_MAGIC = Buffer.from("89504e470d0a1a0a", "hex");

function validateImageMagic(mediaType: ImageMediaType, bytes: Buffer, field: string): void {
  let ok = false;
  if (mediaType === "image/png") {
    ok = bytes.length >= PNG_MAGIC.length && constantTimeEqual(bytes.subarray(0, PNG_MAGIC.length), PNG_MAGIC);
  } else if (mediaType === "image/jpeg") {
    ok = bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
  } else if (mediaType === "image/gif") {
    const head = bytes.subarray(0, 6).toString("ascii");
    ok = bytes.length >= 6 && (head === "GIF87a" || head === "GIF89a");
  } else if (mediaType === "image/webp") {
    ok = bytes.length >= 12
      && bytes.subarray(0, 4).toString("ascii") === "RIFF"
      && bytes.subarray(8, 12).toString("ascii") === "WEBP";
  }
  if (!ok) {
    throw new ProtocolError("schema_invalid", { field, rule: "image_magic" });
  }
}

function validateWavPcm16Mono16k(bytes: Buffer, field: string): void {
  if (
    bytes.length < 12
    || bytes.subarray(0, 4).toString("ascii") !== "RIFF"
    || bytes.subarray(8, 12).toString("ascii") !== "WAVE"
  ) {
    throw new ProtocolError("schema_invalid", { field, rule: "wav_header" });
  }
  let offset = 12;
  let fmtSeen = false;
  let dataBytes = 0;
  let dataSeen = false;
  while (offset + 8 <= bytes.length) {
    const id = bytes.subarray(offset, offset + 4).toString("ascii");
    const size = bytes.readUInt32LE(offset + 4);
    const body = offset + 8;
    if (body + size > bytes.length) {
      throw new ProtocolError("schema_invalid", { field, rule: "wav_chunk_bounds" });
    }
    if (id === "fmt ") {
      if (size < 16) {
        throw new ProtocolError("schema_invalid", { field, rule: "wav_fmt_size" });
      }
      const audioFormat = bytes.readUInt16LE(body);
      const channels = bytes.readUInt16LE(body + 2);
      const sampleRate = bytes.readUInt32LE(body + 4);
      const blockAlign = bytes.readUInt16LE(body + 12);
      const bits = bytes.readUInt16LE(body + 14);
      if (
        audioFormat !== 1
        || channels !== LIMITS.AUDIO_CHANNELS
        || sampleRate !== LIMITS.AUDIO_SAMPLE_RATE
        || bits !== LIMITS.AUDIO_BITS_PER_SAMPLE
        || blockAlign !== 2
      ) {
        throw new ProtocolError("schema_invalid", { field, rule: "wav_format" });
      }
      fmtSeen = true;
    } else if (id === "data") {
      if (size % 2 !== 0) {
        throw new ProtocolError("schema_invalid", { field, rule: "wav_data_alignment" });
      }
      dataBytes += size;
      dataSeen = true;
    }
    offset = body + size + (size % 2);
  }
  if (!fmtSeen || !dataSeen) {
    throw new ProtocolError("schema_invalid", { field, rule: "wav_chunks" });
  }
  if (dataBytes > LIMITS.MAX_AUDIO_DATA_BYTES) {
    throw new ProtocolError("limit_exceeded", { field, rule: "audio_duration" });
  }
}

function validatePromptContent(value: unknown, field: string): PromptContent[] {
  const arr = expectArray(value, field, { min: 1, max: LIMITS.MAX_CONTENT_ITEMS });
  const items: PromptContent[] = [];
  let totalText = 0;
  let totalImage = 0;
  let imageCount = 0;
  let hasVisibleText = false;
  for (let i = 0; i < arr.length; i += 1) {
    const path = `${field}[${i}]`;
    const obj = expectObject(arr[i], path);
    if (obj.type === "text") {
      expectKeys(obj, path, ["type", "text"]);
      const text = expectString(obj.text, `${path}.text`, {
        minBytes: 0,
        maxBytes: LIMITS.MAX_TEXT_BYTES,
        tooLarge: true,
      });
      if (text.trim().length > 0) hasVisibleText = true;
      totalText += utf8ByteLength(text, `${path}.text`);
      if (totalText > LIMITS.MAX_TEXT_BYTES) {
        throw new ProtocolError("limit_exceeded", { field: `${field}.text`, rule: "max_total_text_bytes" });
      }
      const item: TextContent = { type: "text", text };
      items.push(item);
    } else if (obj.type === "image") {
      imageCount += 1;
      if (imageCount > LIMITS.MAX_IMAGES) {
        throw new ProtocolError("limit_exceeded", { field, rule: "max_images" });
      }
      expectKeys(obj, path, ["type", "mediaType", "data"], ["name"]);
      const mediaType = expectEnum(obj.mediaType, `${path}.mediaType`, IMAGE_MEDIA_TYPES);
      const b64 = expectString(obj.data, `${path}.data`, {
        minBytes: 4,
        maxBytes: 4 * Math.ceil(LIMITS.MAX_IMAGE_BYTES / 3) + 4,
        tooLarge: true,
      });
      const decoded = base64Decode(b64, { maxBytes: LIMITS.MAX_IMAGE_BYTES, minBytes: 1, field: `${path}.data` });
      validateImageMagic(mediaType, decoded, `${path}.data`);
      totalImage += decoded.length;
      if (totalImage > LIMITS.MAX_TOTAL_IMAGE_BYTES) {
        throw new ProtocolError("limit_exceeded", { field: `${field}.images`, rule: "max_total_image_bytes" });
      }
      let name: string | undefined;
      if (obj.name !== undefined) {
        name = expectString(obj.name, `${path}.name`, { minBytes: 1, maxBytes: 128 });
      }
      const item: ImageContent = name === undefined
        ? { type: "image", mediaType, data: b64 }
        : { type: "image", mediaType, data: b64, name };
      items.push(item);
    } else {
      throw new ProtocolError("schema_invalid", { field: `${path}.type`, rule: "enum" });
    }
  }
  // 与网关/真实 DSH 语义一致：至少一段非空白文本或一张图片。
  if (!hasVisibleText && imageCount === 0) {
    throw new ProtocolError("schema_invalid", { field, rule: "empty_prompt" });
  }
  return items;
}

export function validateRequestParams(
  method: BusinessMethod,
  value: unknown,
  path = "params",
): AnyRequestParams {
  const obj = expectObject(value, path);
  switch (method) {
    case "session.list": {
      expectKeys(obj, path, [], ["cursor", "archived", "query", "workspaceScope"]);
      const params: SessionListParams = {};
      if (obj.workspaceScope !== undefined) {
        params.workspaceScope = expectEnum(
          obj.workspaceScope,
          `${path}.workspaceScope`,
          SESSION_WORKSPACE_SCOPES,
        );
      }
      if (obj.cursor !== undefined) {
        params.cursor = expectString(obj.cursor, `${path}.cursor`, {
          minBytes: 1,
          maxBytes: LIMITS.MAX_CURSOR_BYTES,
          pattern: SAFE_REF_RE,
        });
      }
      if (obj.archived !== undefined) {
        params.archived = expectEnum(obj.archived, `${path}.archived`, SESSION_ARCHIVED_MODES);
      }
      if (obj.query !== undefined) {
        const query = expectString(obj.query, `${path}.query`, {
          minBytes: 0,
          maxBytes: LIMITS.MAX_QUERY_BYTES,
        });
        if (query.includes("\u0000")) {
          throw new ProtocolError("schema_invalid", { field: `${path}.query`, rule: "nul" });
        }
        params.query = query;
      }
      return params;
    }
    case "session.create": {
      expectKeys(obj, path, ["requestId"]);
      const requestId = expectId(obj.requestId, `${path}.requestId`);
      const params: SessionCreateParams = { requestId };
      return params;
    }
    case "session.history": {
      expectKeys(obj, path, ["sessionId"], ["beforeSeq", "limit"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const params: SessionHistoryParams = { sessionId };
      if (obj.beforeSeq !== undefined) {
        params.beforeSeq = expectInteger(obj.beforeSeq, `${path}.beforeSeq`, { min: 0 });
      }
      if (obj.limit !== undefined) {
        params.limit = expectInteger(obj.limit, `${path}.limit`, {
          min: 1,
          max: RATE_AND_DEDUPE.MAX_HISTORY_MESSAGES,
        });
      }
      return params;
    }
    case "session.prompt": {
      expectKeys(obj, path, ["sessionId", "requestId", "mode", "content"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const requestId = expectId(obj.requestId, `${path}.requestId`);
      expectLiteral(obj.mode, `${path}.mode`, "queue");
      const content = validatePromptContent(obj.content, `${path}.content`);
      const params: SessionPromptParams = { sessionId, requestId, mode: "queue", content };
      return params;
    }
    case "session.await": {
      expectKeys(obj, path, ["sessionId"], ["afterSeq", "timeoutMs"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const params: SessionAwaitParams = { sessionId };
      if (obj.afterSeq !== undefined) {
        params.afterSeq = expectInteger(obj.afterSeq, `${path}.afterSeq`, { min: 0 });
      }
      if (obj.timeoutMs !== undefined) {
        params.timeoutMs = expectInteger(obj.timeoutMs, `${path}.timeoutMs`, {
          min: 1,
          max: RATE_AND_DEDUPE.MAX_AWAIT_TIMEOUT_MS,
        });
      }
      return params;
    }
    case "voice.transcribe": {
      expectKeys(obj, path, ["mediaType", "data"], ["durationMs"]);
      expectLiteral(obj.mediaType, `${path}.mediaType`, "audio/wav");
      const b64 = expectString(obj.data, `${path}.data`, {
        minBytes: 4,
        maxBytes: 4 * Math.ceil(LIMITS.MAX_AUDIO_WAV_BYTES / 3) + 4,
        tooLarge: true,
      });
      const wav = base64Decode(b64, {
        maxBytes: LIMITS.MAX_AUDIO_WAV_BYTES,
        minBytes: 12,
        field: `${path}.data`,
      });
      validateWavPcm16Mono16k(wav, `${path}.data`);
      const params: VoiceTranscribeParams = { mediaType: "audio/wav", data: b64 };
      if (obj.durationMs !== undefined) {
        params.durationMs = expectInteger(obj.durationMs, `${path}.durationMs`, {
          min: 1,
          max: LIMITS.MAX_AUDIO_MS,
        });
      }
      return params;
    }
    case "attachments.get": {
      expectKeys(obj, path, ["sessionId", "attachmentRef"], ["maxBytes"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const attachmentRef = expectString(obj.attachmentRef, `${path}.attachmentRef`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
        pattern: SAFE_REF_RE,
      });
      const params: AttachmentsGetParams = { sessionId, attachmentRef };
      if (obj.maxBytes !== undefined) {
        params.maxBytes = expectInteger(obj.maxBytes, `${path}.maxBytes`, {
          min: 1,
          max: LIMITS.MAX_IMAGE_BYTES,
        });
      }
      return params;
    }
    case "session.archive": {
      expectKeys(obj, path, ["sessionId"], ["archived"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const params: SessionArchiveParams = { sessionId };
      if (obj.archived !== undefined) {
        params.archived = expectBoolean(obj.archived, `${path}.archived`);
      }
      return params;
    }
    case "session.attachments.list": {
      expectKeys(obj, path, ["sessionId"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const params: SessionAttachmentsListParams = { sessionId };
      return params;
    }
    case "session.pin":
    case "session.unpin": {
      expectKeys(obj, path, ["sessionId"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      return { sessionId };
    }
    case "session.pinSet": {
      expectKeys(obj, path, []);
      return {};
    }
  }
}

/**
 * 置顶会话 id 列表严格校验：字符串数组、每项合法 sessionId（≤128 字节、SESSION_ID_RE）、
 * 最多 MAX_PINNED_SESSIONS 项、唯一（重复拒绝）、顺序保留（最近钉住最前）。
 */
export function validatePinnedSessionIds(value: unknown, field: string): string[] {
  const arr = expectArray(value, field, { min: 0, max: LIMITS.MAX_PINNED_SESSIONS });
  const seen = new Set<string>();
  const ids: string[] = [];
  for (let i = 0; i < arr.length; i += 1) {
    const id = expectString(arr[i], `${field}[${i}]`, {
      minBytes: 1,
      maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
      pattern: SESSION_ID_RE,
    });
    if (seen.has(id)) {
      throw new ProtocolError("schema_invalid", { field, rule: "duplicate" });
    }
    seen.add(id);
    ids.push(id);
  }
  return ids;
}

/** session.attachments.list 单条图片引用（无图片字节）。 */
function validateSessionAttachmentImage(value: unknown, field: string): SessionAttachmentImage {
  const obj = expectObject(value, field);
  expectKeys(obj, field, ["seq", "attachmentRef", "mediaType"], ["width", "height", "size"]);
  const seq = expectInteger(obj.seq, `${field}.seq`, { min: 0 });
  const attachmentRef = expectString(obj.attachmentRef, `${field}.attachmentRef`, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
    pattern: SAFE_REF_RE,
  });
  const mediaType = expectEnum(obj.mediaType, `${field}.mediaType`, IMAGE_MEDIA_TYPES);
  const image: SessionAttachmentImage = { seq, attachmentRef, mediaType };
  if (obj.width !== undefined) {
    image.width = expectInteger(obj.width, `${field}.width`, { min: 0, max: 100_000 });
  }
  if (obj.height !== undefined) {
    image.height = expectInteger(obj.height, `${field}.height`, { min: 0, max: 100_000 });
  }
  if (obj.size !== undefined) {
    image.size = expectInteger(obj.size, `${field}.size`, { min: 0, max: LIMITS.MAX_IMAGE_BYTES });
  }
  return image;
}

function validateProjectedImage(value: unknown, field: string): ProjectedImage {
  const obj = expectObject(value, field);
  expectKeys(obj, field, ["attachmentRef", "mediaType"], ["width", "height", "size"]);
  const attachmentRef = expectString(obj.attachmentRef, `${field}.attachmentRef`, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
    pattern: SAFE_REF_RE,
  });
  const mediaType = expectEnum(obj.mediaType, `${field}.mediaType`, IMAGE_MEDIA_TYPES);
  const image: ProjectedImage = { attachmentRef, mediaType };
  if (obj.width !== undefined) {
    image.width = expectInteger(obj.width, `${field}.width`, { min: 0, max: 100_000 });
  }
  if (obj.height !== undefined) {
    image.height = expectInteger(obj.height, `${field}.height`, { min: 0, max: 100_000 });
  }
  if (obj.size !== undefined) {
    image.size = expectInteger(obj.size, `${field}.size`, { min: 0, max: LIMITS.MAX_IMAGE_BYTES });
  }
  return image;
}

export function validateProjectedItem(value: unknown, field = "item"): ProjectedItem {
  const obj = expectObject(value, field);
  const type = expectEnum(obj.type, `${field}.type`, ["message", "turn_end"] as const);
  if (type === "message") {
    expectKeys(obj, field, ["type", "seq", "role", "time", "text"], [
      "requestId",
      "truncated",
      "interrupted",
      "attachments",
      "images",
    ]);
    const seq = expectInteger(obj.seq, `${field}.seq`, { min: 0 });
    const role = expectEnum(obj.role, `${field}.role`, ["user", "assistant"] as const);
    const time = expectInteger(obj.time, `${field}.time`, { min: 0 });
    const text = expectString(obj.text, `${field}.text`, {
      minBytes: 0,
      maxBytes: LIMITS.MAX_PROJECTED_TEXT_BYTES,
    });
    const message: ProjectedMessage = { type: "message", seq, role, time, text };
    if (obj.requestId !== undefined) {
      message.requestId = expectId(obj.requestId, `${field}.requestId`);
    }
    if (obj.truncated !== undefined) {
      message.truncated = expectBoolean(obj.truncated, `${field}.truncated`);
    }
    if (obj.interrupted !== undefined) {
      message.interrupted = expectBoolean(obj.interrupted, `${field}.interrupted`);
    }
    if (obj.attachments !== undefined) {
      message.attachments = expectInteger(obj.attachments, `${field}.attachments`, {
        min: 0,
        max: LIMITS.MAX_IMAGES,
      });
    }
    if (obj.images !== undefined) {
      if (role !== "assistant") {
        throw new ProtocolError("schema_invalid", { field: `${field}.images`, rule: "images_assistant_only" });
      }
      const arr = expectArray(obj.images, `${field}.images`, { min: 0, max: LIMITS.MAX_IMAGES });
      message.images = arr.map((item, idx) => validateProjectedImage(item, `${field}.images[${idx}]`));
    }
    return message;
  }
  expectKeys(obj, field, ["type", "seq", "turn", "reason"]);
  const seq = expectInteger(obj.seq, `${field}.seq`, { min: 0 });
  const turn = expectInteger(obj.turn, `${field}.turn`, { min: 0 });
  const reason = expectEnum(obj.reason, `${field}.reason`, [
    "completed",
    "failed",
    "cancelled",
    "interrupted",
  ] as const);
  const turnEnd: ProjectedTurnEnd = { type: "turn_end", seq, turn, reason };
  return turnEnd;
}

function validateSessionSummary(value: unknown, field: string): SessionSummary {
  const obj = expectObject(value, field);
  expectKeys(obj, field, ["sessionId", "updatedAt", "running", "agentAvailable"], [
    "title",
    "archived",
    "workspaceId",
    "workspaceTitle",
    "workspacePath",
  ]);
  const sessionId = expectString(obj.sessionId, `${field}.sessionId`, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
    pattern: SESSION_ID_RE,
  });
  const updatedAt = expectInteger(obj.updatedAt, `${field}.updatedAt`, { min: 0 });
  const running = expectBoolean(obj.running, `${field}.running`);
  const agentAvailable = expectBoolean(obj.agentAvailable, `${field}.agentAvailable`);
  const summary: SessionSummary = { sessionId, updatedAt, running, agentAvailable };
  if (obj.title !== undefined) {
    summary.title = expectString(obj.title, `${field}.title`, {
      minBytes: 0,
      maxBytes: LIMITS.MAX_TITLE_BYTES,
    });
  }
  if (obj.archived !== undefined) {
    summary.archived = expectBoolean(obj.archived, `${field}.archived`);
  }
  if (obj.workspaceId !== undefined) {
    summary.workspaceId = expectString(obj.workspaceId, `${field}.workspaceId`, {
      minBytes: 1,
      maxBytes: LIMITS.MAX_WORKSPACE_ID_BYTES,
      pattern: SAFE_REF_RE,
    });
  }
  if (obj.workspaceTitle !== undefined) {
    summary.workspaceTitle = expectString(obj.workspaceTitle, `${field}.workspaceTitle`, {
      minBytes: 0,
      maxBytes: LIMITS.MAX_TITLE_BYTES,
    });
  }
  if (obj.workspacePath !== undefined) {
    const workspacePath = expectString(obj.workspacePath, `${field}.workspacePath`, {
      minBytes: 1,
      maxBytes: LIMITS.MAX_WORKSPACE_PATH_BYTES,
    });
    if (workspacePath.includes("\u0000")) {
      throw new ProtocolError("schema_invalid", { field: `${field}.workspacePath`, rule: "nul" });
    }
    summary.workspacePath = workspacePath;
  }
  return summary;
}

function validateCursorField(value: unknown, field: string): string {
  return expectString(value, field, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_CURSOR_BYTES,
    pattern: SAFE_REF_RE,
  });
}

export function validateResult<M extends BusinessMethod>(
  method: M,
  value: unknown,
  path = "result",
): ResultMap[M] {
  const obj = expectObject(value, path);
  let result: ResultMap[BusinessMethod];
  switch (method) {
    case "session.list": {
      expectKeys(obj, path, ["items", "nextCursor"], ["archiveSupported", "pinSupported"]);
      const arr = expectArray(obj.items, `${path}.items`, { min: 0, max: LIMITS.MAX_LIST_ITEMS });
      const items = arr.map((item, idx) => validateSessionSummary(item, `${path}.items[${idx}]`));
      const nextCursor = obj.nextCursor === null
        ? null
        : validateCursorField(obj.nextCursor, `${path}.nextCursor`);
      const list: SessionListResult = { items, nextCursor };
      if (obj.archiveSupported !== undefined) {
        list.archiveSupported = expectBoolean(obj.archiveSupported, `${path}.archiveSupported`);
      }
      if (obj.pinSupported !== undefined) {
        list.pinSupported = expectBoolean(obj.pinSupported, `${path}.pinSupported`);
      }
      result = list;
      break;
    }
    case "session.create": {
      expectKeys(obj, path, ["sessionId"], ["agentPreset"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const create: SessionCreateResult = { sessionId };
      if (obj.agentPreset !== undefined) {
        create.agentPreset = expectString(obj.agentPreset, `${path}.agentPreset`, {
          minBytes: 1,
          maxBytes: 64,
        });
      }
      result = create;
      break;
    }
    case "session.history": {
      expectKeys(obj, path, ["items", "hasMore"], ["nextCursor"]);
      const arr = expectArray(obj.items, `${path}.items`, { min: 0, max: LIMITS.MAX_PROJECTED_ITEMS });
      const hasMore = expectBoolean(obj.hasMore, `${path}.hasMore`);
      const history: SessionHistoryResult = {
        items: arr.map((item, idx) => validateProjectedItem(item, `${path}.items[${idx}]`)),
        hasMore,
      };
      if (obj.nextCursor !== undefined) {
        history.nextCursor = obj.nextCursor === null
          ? null
          : expectInteger(obj.nextCursor, `${path}.nextCursor`, { min: 0 });
      }
      result = history;
      break;
    }
    case "session.prompt": {
      expectKeys(obj, path, ["accepted", "requestId", "sessionId"]);
      expectLiteral(obj.accepted, `${path}.accepted`, true);
      const requestId = expectId(obj.requestId, `${path}.requestId`);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const prompt: SessionPromptResult = { accepted: true, requestId, sessionId };
      result = prompt;
      break;
    }
    case "session.await": {
      expectKeys(obj, path, ["status", "state", "items"], ["truncated"]);
      const status = expectEnum(obj.status, `${path}.status`, [
        "idle",
        "input-required",
        "timeout",
      ] as const);
      const state = expectString(obj.state, `${path}.state`, {
        minBytes: 1,
        maxBytes: 128,
        pattern: STATE_RE,
      });
      const arr = expectArray(obj.items, `${path}.items`, { min: 0, max: LIMITS.MAX_PROJECTED_ITEMS });
      const awaitResult: SessionAwaitResult = {
        status,
        state,
        items: arr.map((item, idx) => validateProjectedItem(item, `${path}.items[${idx}]`)),
      };
      if (obj.truncated !== undefined) {
        awaitResult.truncated = expectBoolean(obj.truncated, `${path}.truncated`);
      }
      result = awaitResult;
      break;
    }
    case "voice.transcribe": {
      expectKeys(obj, path, ["text"], ["language"]);
      const text = expectString(obj.text, `${path}.text`, { minBytes: 0, maxBytes: LIMITS.MAX_TEXT_BYTES, tooLarge: true });
      const transcribe: VoiceTranscribeResult = { text };
      if (obj.language !== undefined) {
        transcribe.language = expectString(obj.language, `${path}.language`, {
          minBytes: 1,
          maxBytes: LIMITS.MAX_LANGUAGE_BYTES,
          pattern: LANGUAGE_RE,
        });
      }
      result = transcribe;
      break;
    }
    case "attachments.get": {
      expectKeys(obj, path, ["attachmentRef", "mediaType", "data", "size"]);
      const attachmentRef = expectString(obj.attachmentRef, `${path}.attachmentRef`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
        pattern: SAFE_REF_RE,
      });
      const mediaType = expectEnum(obj.mediaType, `${path}.mediaType`, IMAGE_MEDIA_TYPES);
      const b64 = expectString(obj.data, `${path}.data`, {
        minBytes: 4,
        maxBytes: 4 * Math.ceil(LIMITS.MAX_IMAGE_BYTES / 3) + 4,
        tooLarge: true,
      });
      const decoded = base64Decode(b64, { maxBytes: LIMITS.MAX_IMAGE_BYTES, minBytes: 1, field: `${path}.data` });
      const size = expectInteger(obj.size, `${path}.size`, { min: 1, max: LIMITS.MAX_IMAGE_BYTES });
      if (size !== decoded.length) {
        throw new ProtocolError("schema_invalid", { field: `${path}.size`, rule: "matches_data" });
      }
      validateImageMagic(mediaType, decoded, `${path}.data`);
      const attachment: AttachmentsGetResult = { attachmentRef, mediaType, data: b64, size };
      result = attachment;
      break;
    }
    case "session.archive": {
      expectKeys(obj, path, ["sessionId", "archived"]);
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      });
      const archived = expectBoolean(obj.archived, `${path}.archived`);
      const archive: SessionArchiveResult = { sessionId, archived };
      result = archive;
      break;
    }
    case "session.attachments.list": {
      expectKeys(obj, path, ["images"]);
      const arr = expectArray(obj.images, `${path}.images`, {
        min: 0,
        max: LIMITS.MAX_ATTACHMENT_LIST_IMAGES,
      });
      const list: SessionAttachmentsListResult = {
        images: arr.map((item, idx) => validateSessionAttachmentImage(item, `${path}.images[${idx}]`)),
      };
      result = list;
      break;
    }
    case "session.pin":
    case "session.unpin":
    case "session.pinSet": {
      expectKeys(obj, path, ["pinnedSessionIds"]);
      result = {
        pinnedSessionIds: validatePinnedSessionIds(obj.pinnedSessionIds, `${path}.pinnedSessionIds`),
      };
      break;
    }
  }
  return result as ResultMap[M];
}

/** 桥接→网关控制面帧校验：严格键集、v:1、step 枚举、deviceId 为 16B base64url。 */
export function validateControlFrame(value: unknown, path = "frame"): ControlFrame {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["v", "t", "step", "deviceId"]);
  if (obj.v !== PROTOCOL_VERSION) {
    throw new ProtocolError("version_unsupported", { field: `${path}.v`, rule: "const" });
  }
  if (obj.t !== "ctrl") {
    throw new ProtocolError("schema_invalid", { field: `${path}.t`, rule: "const" });
  }
  const step = expectEnum(obj.step, `${path}.step`, [
    "device_connected",
    "device_disconnected",
  ] as const);
  const deviceId = expectId(obj.deviceId, `${path}.deviceId`);
  return { v: 1, t: "ctrl", step, deviceId };
}

export function validatePairingPayload(value: unknown, path = "payload"): PairingPayload {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["deviceId", "relayToken", "hostFingerprint", "deviceName"]);
  const deviceId = expectId(obj.deviceId, `${path}.deviceId`);
  if (typeof obj.relayToken !== "string") {
    throw new ProtocolError("pairing_payload_invalid", { field: `${path}.relayToken`, rule: "type_string" });
  }
  b64urlDecode(obj.relayToken, { bytes: CRYPTO.RELAY_TOKEN_BYTES, field: `${path}.relayToken` });
  if (typeof obj.hostFingerprint !== "string") {
    throw new ProtocolError("pairing_payload_invalid", { field: `${path}.hostFingerprint`, rule: "type_string" });
  }
  b64urlDecode(obj.hostFingerprint, { bytes: CRYPTO.FINGERPRINT_BYTES, field: `${path}.hostFingerprint` });
  const deviceName = expectDeviceName(obj.deviceName, `${path}.deviceName`);
  return {
    deviceId,
    relayToken: obj.relayToken,
    hostFingerprint: obj.hostFingerprint,
    deviceName,
  };
}

export function validateQrPayload(value: unknown): QrPayload {
  const obj = expectObject(value, "qr");
  expectKeys(obj, "qr", ["v", "relay", "pid", "offer", "hostPub", "hostFp", "exp"], ["requireLocalSasConfirm"]);
  if (obj.requireLocalSasConfirm !== undefined && typeof obj.requireLocalSasConfirm !== "boolean") {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.requireLocalSasConfirm", rule: "type_boolean" });
  }
  if (obj.v !== PROTOCOL_VERSION) {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.v", rule: "version" });
  }
  if (typeof obj.relay !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.relay", rule: "type_string" });
  }
  let url: URL;
  try {
    url = new URL(obj.relay);
  } catch {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.relay", rule: "url" });
  }
  if (
    url.protocol !== "wss:"
    || url.username !== ""
    || url.password !== ""
    || utf8ByteLength(obj.relay, "qr.relay") > LIMITS.MAX_RELAY_URL_BYTES
  ) {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.relay", rule: "wss_url" });
  }
  if (typeof obj.pid !== "string" || typeof obj.offer !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.pid", rule: "type_string" });
  }
  b64urlDecode(obj.pid, { bytes: CRYPTO.ID_BYTES, field: "qr.pid" });
  b64urlDecode(obj.offer, { bytes: CRYPTO.PAIRING_SECRET_BYTES, field: "qr.offer" });
  if (typeof obj.hostPub !== "string" || typeof obj.hostFp !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.hostPub", rule: "type_string" });
  }
  b64urlDecode(obj.hostPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: "qr.hostPub" });
  b64urlDecode(obj.hostFp, { bytes: CRYPTO.FINGERPRINT_BYTES, field: "qr.hostFp" });
  const exp = expectInteger(obj.exp, "qr.exp", { min: 1 });
  return {
    v: 1,
    relay: obj.relay,
    pid: obj.pid,
    offer: obj.offer,
    hostPub: obj.hostPub,
    hostFp: obj.hostFp,
    exp,
    ...(obj.requireLocalSasConfirm === true ? { requireLocalSasConfirm: true } : {}),
  };
}

// ---------------------------------------------------------------------------
// v2 邀请 / PAKE 帧校验
// ---------------------------------------------------------------------------

/** 归一化 8 位口令：只接受 8 个 ASCII 数字（允许中间的空格/连字符）。 */
export function normalizePakeCode(value: unknown, field = "code"): string {
  if (typeof value !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field, rule: "code_type" });
  }
  const digits = value.replace(/[ -]/g, "");
  if (!/^[0-9]{8}$/.test(digits)) {
    throw new ProtocolError("pairing_bad_qr", { field, rule: "code_format" });
  }
  return digits;
}

/** 展示格式：`XXXX XXXX`。 */
export function formatPakeCode(code: string): string {
  return `${code.slice(0, 4)} ${code.slice(4)}`;
}

function validateRelayUrl(value: unknown, field: string): string {
  if (typeof value !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field, rule: "type_string" });
  }
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new ProtocolError("pairing_bad_qr", { field, rule: "url" });
  }
  if (
    url.protocol !== "wss:"
    || url.username !== ""
    || url.password !== ""
    || utf8ByteLength(value, field) > LIMITS.MAX_RELAY_URL_BYTES
  ) {
    throw new ProtocolError("pairing_bad_qr", { field, rule: "wss_url" });
  }
  return value;
}

export function validatePakeMhf(value: unknown, path = "qr.pake.mhf"): PakeMhfParams {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["name", "N", "r", "p", "dkLen"]);
  expectLiteral(obj.name, `${path}.name`, "scrypt");
  expectLiteral(obj.N, `${path}.N`, PAKE.MHF_N);
  expectLiteral(obj.r, `${path}.r`, PAKE.MHF_R);
  expectLiteral(obj.p, `${path}.p`, PAKE.MHF_P);
  expectLiteral(obj.dkLen, `${path}.dkLen`, PAKE.MHF_DK_LEN);
  return { name: "scrypt", N: 16384, r: 8, p: 1, dkLen: 80 };
}

export function validatePakeParams(value: unknown, pid: string, path = "qr.pake"): PakeParams {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["suite", "salt", "idP", "idV", "mhf"]);
  if (typeof obj.suite !== "string" || obj.suite !== PAKE_SUITE) {
    throw new ProtocolError("suite_unsupported", { field: `${path}.suite`, rule: "suite" });
  }
  if (typeof obj.salt !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.salt`, rule: "type_string" });
  }
  b64urlDecode(obj.salt, { bytes: PAKE.SALT_BYTES, field: `${path}.salt` });
  const idP = PAKE.ID_PROVER_PREFIX + pid;
  const idV = PAKE.ID_VERIFIER_PREFIX + pid;
  if (obj.idP !== idP) {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.idP`, rule: "binding" });
  }
  if (obj.idV !== idV) {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.idV`, rule: "binding" });
  }
  const mhf = validatePakeMhf(obj.mhf, `${path}.mhf`);
  return { suite: PAKE_SUITE, salt: obj.salt, idP, idV, mhf };
}

/**
 * v2 PAKE 邀请校验（严格键集）。
 * `code` 可有可无（embedCode=false 时无）；存在时归一化为 8 位数字。
 */
export function validatePakeQrPayloadV2(value: unknown, path = "qr"): PakeQrPayloadV2 {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["v", "mode", "relay", "pid", "hostPub", "hostFp", "exp", "pake"], ["code", "requireLocalSasConfirm"]);
  if (obj.requireLocalSasConfirm !== undefined && typeof obj.requireLocalSasConfirm !== "boolean") {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.requireLocalSasConfirm`, rule: "type_boolean" });
  }
  if (obj.v !== 2) {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.v`, rule: "version" });
  }
  if (obj.mode !== "pake") {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.mode`, rule: "const" });
  }
  const relay = validateRelayUrl(obj.relay, `${path}.relay`);
  if (typeof obj.pid !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.pid`, rule: "type_string" });
  }
  b64urlDecode(obj.pid, { bytes: CRYPTO.ID_BYTES, field: `${path}.pid` });
  if (typeof obj.hostPub !== "string" || typeof obj.hostFp !== "string") {
    throw new ProtocolError("pairing_bad_qr", { field: `${path}.hostPub`, rule: "type_string" });
  }
  b64urlDecode(obj.hostPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: `${path}.hostPub` });
  b64urlDecode(obj.hostFp, { bytes: CRYPTO.FINGERPRINT_BYTES, field: `${path}.hostFp` });
  const exp = expectInteger(obj.exp, `${path}.exp`, { min: 1 });
  const pake = validatePakeParams(obj.pake, obj.pid, `${path}.pake`);
  const result: PakeQrPayloadV2 = {
    v: 2,
    mode: "pake",
    relay,
    pid: obj.pid,
    hostPub: obj.hostPub,
    hostFp: obj.hostFp,
    exp,
    pake,
  };
  if (obj.code !== undefined) {
    result.code = normalizePakeCode(obj.code, `${path}.code`);
  }
  if (obj.requireLocalSasConfirm === true) {
    result.requireLocalSasConfirm = true;
  }
  return result;
}

function expectSharePoint(value: unknown, field: string): string {
  if (typeof value !== "string") {
    throw new ProtocolError("schema_invalid", { field, rule: "type_string" });
  }
  const raw = b64urlDecode(value, { bytes: PAKE.SHARE_BYTES, field });
  if (raw[0] !== 0x04) {
    throw new ProtocolError("schema_invalid", { field, rule: "uncompressed_point" });
  }
  return value;
}

function expectConfirmMac(value: unknown, field: string): string {
  if (typeof value !== "string") {
    throw new ProtocolError("schema_invalid", { field, rule: "type_string" });
  }
  b64urlDecode(value, { bytes: PAKE.CONFIRM_BYTES, field });
  return value;
}

function expectPakeHeader(
  obj: Record<string, unknown>,
  path: string,
  step: "pake_start" | "pake_verify" | "pake_confirm" | "pake_error",
): string {
  if (obj.v !== 2) {
    throw new ProtocolError("schema_invalid", { field: `${path}.v`, rule: "const" });
  }
  expectLiteral(obj.t, `${path}.t`, "pair");
  expectLiteral(obj.step, `${path}.step`, step);
  return expectId(obj.pairingId, `${path}.pairingId`);
}

function expectPakeSuite(value: unknown, path: string): string {
  if (typeof value !== "string" || value !== PAKE_SUITE) {
    throw new ProtocolError("suite_unsupported", { field: `${path}.suite`, rule: "suite" });
  }
  return value;
}

export function validatePairPakeStart(value: unknown, path = "pair.pake_start"): PairPakeStart {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["v", "t", "step", "pairingId", "suite", "shareP"]);
  const pairingId = expectPakeHeader(obj, path, "pake_start");
  const suite = expectPakeSuite(obj.suite, path);
  const shareP = expectSharePoint(obj.shareP, `${path}.shareP`);
  return { v: 2, t: "pair", step: "pake_start", pairingId, suite, shareP };
}

export function validatePairPakeVerify(value: unknown, path = "pair.pake_verify"): PairPakeVerify {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["v", "t", "step", "pairingId", "suite", "shareV", "confirmV"]);
  const pairingId = expectPakeHeader(obj, path, "pake_verify");
  const suite = expectPakeSuite(obj.suite, path);
  const shareV = expectSharePoint(obj.shareV, `${path}.shareV`);
  const confirmV = expectConfirmMac(obj.confirmV, `${path}.confirmV`);
  return { v: 2, t: "pair", step: "pake_verify", pairingId, suite, shareV, confirmV };
}

export function validatePairPakeConfirm(value: unknown, path = "pair.pake_confirm"): PairPakeConfirm {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["v", "t", "step", "pairingId", "suite", "confirmP"]);
  const pairingId = expectPakeHeader(obj, path, "pake_confirm");
  const suite = expectPakeSuite(obj.suite, path);
  const confirmP = expectConfirmMac(obj.confirmP, `${path}.confirmP`);
  return { v: 2, t: "pair", step: "pake_confirm", pairingId, suite, confirmP };
}

export function validatePairPakeError(value: unknown, path = "pair.pake_error"): PairPakeError {
  const obj = expectObject(value, path);
  expectKeys(obj, path, ["v", "t", "step", "pairingId", "reason"], ["attemptsRemaining"]);
  const pairingId = expectPakeHeader(obj, path, "pake_error");
  const reason = expectEnum(obj.reason, `${path}.reason`, PAKE_ERROR_REASONS) as PakeErrorReason;
  const result: PairPakeError = { v: 2, t: "pair", step: "pake_error", pairingId, reason };
  if (obj.attemptsRemaining !== undefined) {
    result.attemptsRemaining = expectInteger(obj.attemptsRemaining, `${path}.attemptsRemaining`, { min: 0, max: 1000 });
  }
  return result;
}

/** 确保错误码集合被实际引用，防止 bundler tree-shake 掉常量表（也供测试）。 */
export const WIRE_ERROR_CODE_SET: ReadonlySet<WireErrorCode> = new Set(WIRE_ERROR_CODES);
export type AllRequestParamKeys = keyof RequestParamsMap;
export type AllEventMethods = EventMethod;
