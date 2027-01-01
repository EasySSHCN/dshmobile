/**
 * DSH mobile companion protocol v1 envelope / inner-message schema / AES-256-GCM.
 *
 * Mirrors the companion protocol package's `src/{schema,envelope,aead}.ts` for the
 * gateway side: same strict key whitelists, same AAD, same canonical JSON
 * field order, same fixed error catalogue and same limits.
 */

import { createCipheriv, createDecipheriv } from 'node:crypto'
import {
  AAD_PREFIX,
  BUSINESS_METHODS,
  CRYPTO,
  ENVELOPE_TYPE,
  EVENT_METHODS,
  IMAGE_MEDIA_TYPES,
  LIMITS,
  PROTOCOL_VERSION,
  RATE_AND_DEDUPE,
  WIRE_ERROR_CODES,
  WIRE_ERROR_MESSAGES,
  WIRE_ERROR_RETRYABLE,
  base64Decode,
  b64urlDecode,
  constantTimeEqual,
  parseJsonBytes,
  parseJsonText,
  utf8ByteLength,
  utf8Encode,
  isAllowedWireErrorMessage,
  type BusinessMethod,
  type ImageMediaType,
  type WireError,
  E2EError,
} from './keys.js'

export type JsonValue =
  | string
  | number
  | boolean
  | null
  | JsonValue[]
  | { [key: string]: JsonValue }

export type OuterEnvelope = {
  v: 1
  t: 'e2e'
  to: string
  seq: number
  kid: string
  n: string
  ct: string
}

export type PromptContent =
  | { type: 'text'; text: string }
  | { type: 'image'; mediaType: ImageMediaType; data: string; name?: string }

export type InnerRequest = {
  v: 1
  id: string
  kind: 'req'
  method: BusinessMethod
  params: Record<string, unknown>
  ts: number
}

export type InnerResponseSuccess = {
  v: 1
  id: string
  kind: 'res'
  ok: true
  result: JsonValue
  ts: number
}

export type InnerResponseFailure = {
  v: 1
  id: string
  kind: 'res'
  ok: false
  error: WireError
  ts: number
}

export type InnerResponse = InnerResponseSuccess | InnerResponseFailure

export type ProjectedImage = {
  attachmentRef: string
  mediaType: ImageMediaType
  width?: number
  height?: number
  size?: number
}

export type ProjectedMessage = {
  type: 'message'
  seq: number
  role: 'user' | 'assistant'
  time: number
  text: string
  requestId?: string
  /** 0.3.0 opt-in (session.history includeSource); user messages only. */
  source?: 'phone' | 'pc'
  truncated?: boolean
  interrupted?: boolean
  attachments?: number
  images?: ProjectedImage[]
}

export type ProjectedTurnEnd = {
  type: 'turn_end'
  seq: number
  turn: number
  reason: 'completed' | 'failed' | 'cancelled' | 'interrupted'
}

export type ProjectedItem = ProjectedMessage | ProjectedTurnEnd

export type InnerEvent = {
  v: 1
  id: string
  kind: 'evt'
  method: 'session.events'
  params: { item: ProjectedItem }
  ts: number
}

export type InnerMessage = InnerRequest | InnerResponse | InnerEvent

/** Bridge→gateway control-plane frame (device online/offline), not an inner message. */
export type ControlFrame = {
  v: 1
  t: 'ctrl'
  step: 'device_connected' | 'device_disconnected'
  deviceId: string
}

const KID_RE = /^[A-Za-z0-9_-]{1,64}$/
const RECIPIENT_RE = /^(?:d|pair):[A-Za-z0-9_-]{22}$/
const SESSION_ID_RE = /^[A-Za-z0-9_.:-]{1,128}$/
const SAFE_REF_RE = /^[A-Za-z0-9_.:-]{1,512}$/
const STATE_RE = /^[A-Za-z0-9_.:-]{1,128}$/
const LANGUAGE_RE = /^[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8}){0,4}$/
const SESSION_ARCHIVED_MODES = ['all', 'active', 'archived', 'none'] as const
const SESSION_WORKSPACE_SCOPES = ['all', 'phone', 'pc'] as const
const PNG_MAGIC = Buffer.from('89504e470d0a1a0a', 'hex')

// ---------------------------------------------------------------------------
// Primitive expectations (strict, unknown keys rejected)
// ---------------------------------------------------------------------------

export function expectObject(value: unknown, field: string): Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    throw new E2EError('schema_invalid', { field, rule: 'type_object' })
  }
  const proto = Object.getPrototypeOf(value) as unknown
  if (proto !== Object.prototype && proto !== null) {
    throw new E2EError('schema_invalid', { field, rule: 'plain_object' })
  }
  return value as Record<string, unknown>
}

export function expectKeys(
  obj: Record<string, unknown>,
  field: string,
  required: readonly string[],
  optional: readonly string[] = [],
): void {
  const allowed = new Set<string>([...required, ...optional])
  for (const key of Object.keys(obj)) {
    if (!allowed.has(key)) {
      throw new E2EError('schema_invalid', {
        field: field.length > 0 ? `${field}.${key}` : key,
        rule: 'unknown_field',
      })
    }
  }
  for (const key of required) {
    if (!Object.prototype.hasOwnProperty.call(obj, key)) {
      throw new E2EError('schema_invalid', {
        field: field.length > 0 ? `${field}.${key}` : key,
        rule: 'required',
      })
    }
  }
}

export type StringRule = {
  minBytes?: number
  maxBytes: number
  pattern?: RegExp
  tooLarge?: boolean
}

export function expectString(value: unknown, field: string, rule: StringRule): string {
  if (typeof value !== 'string') {
    throw new E2EError('schema_invalid', { field, rule: 'type_string' })
  }
  const bytes = utf8Encode(value, field).length
  if (bytes > rule.maxBytes) {
    if (rule.tooLarge === true) throw new E2EError('limit_exceeded', { field, rule: 'string_length' })
    throw new E2EError('schema_invalid', { field, rule: 'string_length' })
  }
  if (bytes < (rule.minBytes ?? 0)) {
    throw new E2EError('schema_invalid', { field, rule: 'string_length' })
  }
  if (rule.pattern !== undefined && !rule.pattern.test(value)) {
    throw new E2EError('schema_invalid', { field, rule: 'pattern' })
  }
  return value
}

export function expectInteger(
  value: unknown,
  field: string,
  rule: { min?: number; max?: number } = {},
): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new E2EError('schema_invalid', { field, rule: 'type_integer' })
  }
  if (value < (rule.min ?? 0) || value > (rule.max ?? Number.MAX_SAFE_INTEGER)) {
    throw new E2EError('schema_invalid', { field, rule: 'integer_range' })
  }
  return value
}

export function expectBoolean(value: unknown, field: string): boolean {
  if (typeof value !== 'boolean') {
    throw new E2EError('schema_invalid', { field, rule: 'type_boolean' })
  }
  return value
}

export function expectArray(value: unknown, field: string, rule: { min?: number; max: number }): unknown[] {
  if (!Array.isArray(value)) {
    throw new E2EError('schema_invalid', { field, rule: 'type_array' })
  }
  if (value.length < (rule.min ?? 0) || value.length > rule.max) {
    throw new E2EError('schema_invalid', { field, rule: 'array_length' })
  }
  return value
}

export function expectEnum<T extends string>(value: unknown, field: string, allowed: readonly T[]): T {
  const list: readonly string[] = allowed
  if (typeof value !== 'string' || !list.includes(value)) {
    throw new E2EError('schema_invalid', { field, rule: 'enum' })
  }
  return value as T
}

export function expectLiteral<T extends string | boolean | number>(value: unknown, field: string, expected: T): T {
  if (value !== expected) {
    throw new E2EError('schema_invalid', { field, rule: 'const' })
  }
  return expected
}

export function expectId(value: unknown, field: string): string {
  const text = expectString(value, field, { minBytes: 1, maxBytes: 64 })
  b64urlDecode(text, { bytes: CRYPTO.ID_BYTES, field })
  return text
}

export function expectDeviceName(value: unknown, field: string): string {
  return expectString(value, field, { minBytes: 1, maxBytes: LIMITS.MAX_DEVICE_NAME_BYTES })
}

export function validateKid(value: unknown, field = 'kid'): string {
  return expectString(value, field, { minBytes: 1, maxBytes: 64, pattern: KID_RE })
}

export function validateRecipientHandle(to: unknown, field = 'envelope.to'): string {
  return expectString(to, field, { minBytes: 4, maxBytes: 64, pattern: RECIPIENT_RE })
}

export function validateJsonValue(value: unknown, field: string, depth = 0): JsonValue {
  if (depth > 64) throw new E2EError('schema_invalid', { field, rule: 'json_depth' })
  if (value === null) return null
  if (typeof value === 'string') {
    utf8Encode(value, field)
    return value
  }
  if (typeof value === 'boolean') return value
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) throw new E2EError('schema_invalid', { field, rule: 'json_number' })
    return value
  }
  if (Array.isArray(value)) {
    const out: JsonValue[] = []
    for (let i = 0; i < value.length; i += 1) {
      out.push(validateJsonValue(value[i], `${field}[${i}]`, depth + 1))
    }
    return out
  }
  if (typeof value === 'object') {
    const obj = expectObject(value, field)
    const out: { [key: string]: JsonValue } = {}
    for (const key of Object.keys(obj)) {
      utf8Encode(key, field)
      out[key] = validateJsonValue(obj[key], `${field}.${key}`, depth + 1)
    }
    return out
  }
  throw new E2EError('schema_invalid', { field, rule: 'json_value' })
}

// ---------------------------------------------------------------------------
// Outer envelope / AAD / canonical serialization
// ---------------------------------------------------------------------------

export type AadFields = { to: string; seq: number; kid: string; n: string }

export function buildAadString(fields: AadFields): string {
  return `${AAD_PREFIX}|${fields.to}|${fields.seq}|${fields.kid}|${fields.n}`
}

export function buildAadBytes(fields: AadFields): Buffer {
  return utf8Encode(buildAadString(fields), 'aad')
}

export function validateOuterEnvelope(value: unknown): OuterEnvelope {
  const obj = expectObject(value, 'envelope')
  expectKeys(obj, 'envelope', ['v', 't', 'to', 'seq', 'kid', 'n', 'ct'])
  if (obj.v !== PROTOCOL_VERSION) {
    throw new E2EError('version_unsupported', { field: 'envelope.v', rule: 'const' })
  }
  if (obj.t !== ENVELOPE_TYPE) {
    throw new E2EError('schema_invalid', { field: 'envelope.t', rule: 'const' })
  }
  const to = validateRecipientHandle(obj.to, 'envelope.to')
  const seq = expectInteger(obj.seq, 'envelope.seq', { min: 1, max: CRYPTO.MAX_FRAME_SEQ })
  const kid = validateKid(obj.kid, 'envelope.kid')
  const n = expectString(obj.n, 'envelope.n', { minBytes: 1, maxBytes: 64 })
  b64urlDecode(n, { bytes: CRYPTO.NONCE_BYTES, field: 'envelope.n' })
  const ctText = expectString(obj.ct, 'envelope.ct', { minBytes: 1, maxBytes: LIMITS.MAX_WSS_FRAME_BYTES })
  const ct = b64urlDecode(ctText, { field: 'envelope.ct' })
  if (ct.length < CRYPTO.GCM_TAG_BYTES + 1 || ct.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES + CRYPTO.GCM_TAG_BYTES) {
    throw new E2EError('limit_exceeded', { field: 'envelope.ct', rule: 'ciphertext_length' })
  }
  return { v: 1, t: 'e2e', to, seq, kid, n, ct: ctText }
}

export function serializeEnvelope(value: unknown): string {
  const env = validateOuterEnvelope(value)
  const json = JSON.stringify({
    v: env.v,
    t: env.t,
    to: env.to,
    seq: env.seq,
    kid: env.kid,
    n: env.n,
    ct: env.ct,
  })
  if (utf8ByteLength(json, 'envelope') > LIMITS.MAX_WSS_FRAME_BYTES) {
    throw new E2EError('limit_exceeded', { field: 'envelope', rule: 'max_wss_frame' })
  }
  return json
}

export function parseEnvelopeBytes(bytes: Uint8Array): OuterEnvelope {
  return validateOuterEnvelope(parseJsonBytes(bytes, LIMITS.MAX_WSS_FRAME_BYTES, 'envelope'))
}

export function parseEnvelopeText(text: string): OuterEnvelope {
  return validateOuterEnvelope(parseJsonText(text, LIMITS.MAX_WSS_FRAME_BYTES, 'envelope'))
}

/** Validate an already-parsed object and enforce the 16 MiB wire ceiling. */
export function parseEnvelopeObject(value: unknown): OuterEnvelope {
  const env = validateOuterEnvelope(value)
  if (utf8ByteLength(serializeEnvelope(env), 'envelope') > LIMITS.MAX_WSS_FRAME_BYTES) {
    throw new E2EError('limit_exceeded', { field: 'envelope', rule: 'max_wss_frame' })
  }
  return env
}

// ---------------------------------------------------------------------------
// Inner message schema (mirrors protocol schema.ts)
// ---------------------------------------------------------------------------

export function validateWireError(value: unknown): WireError {
  const obj = expectObject(value, 'error')
  expectKeys(obj, 'error', ['code', 'message', 'retryable'], ['retryAfterMs'])
  const code = expectEnum(obj.code, 'error.code', WIRE_ERROR_CODES)
  const message = expectString(obj.message, 'error.message', { minBytes: 1, maxBytes: LIMITS.MAX_ERROR_MESSAGE_BYTES })
  if (!isAllowedWireErrorMessage(code, message)) {
    throw new E2EError('schema_invalid', { field: 'error.message', rule: 'catalog' })
  }
  const retryable = expectBoolean(obj.retryable, 'error.retryable')
  // Only conflict may override its default retryable per instance.
  if (code !== 'conflict' && retryable !== WIRE_ERROR_RETRYABLE[code]) {
    throw new E2EError('schema_invalid', { field: 'error.retryable', rule: 'catalog' })
  }
  const error: WireError = { code, message, retryable }
  if (obj.retryAfterMs !== undefined) {
    error.retryAfterMs = expectInteger(obj.retryAfterMs, 'error.retryAfterMs', {
      min: 1,
      max: LIMITS.MAX_RETRY_AFTER_MS,
    })
  }
  return error
}

function validateImageMagic(mediaType: ImageMediaType, bytes: Buffer, field: string): void {
  let ok = false
  if (mediaType === 'image/png') {
    ok = bytes.length >= PNG_MAGIC.length && constantTimeEqual(bytes.subarray(0, PNG_MAGIC.length), PNG_MAGIC)
  } else if (mediaType === 'image/jpeg') {
    ok = bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff
  } else if (mediaType === 'image/gif') {
    const head = bytes.subarray(0, 6).toString('ascii')
    ok = bytes.length >= 6 && (head === 'GIF87a' || head === 'GIF89a')
  } else if (mediaType === 'image/webp') {
    ok = bytes.length >= 12
      && bytes.subarray(0, 4).toString('ascii') === 'RIFF'
      && bytes.subarray(8, 12).toString('ascii') === 'WEBP'
  }
  if (!ok) throw new E2EError('schema_invalid', { field, rule: 'image_magic' })
}

/** Protocol §4.5 WAV validation: RIFF/WAVE, PCM(1), mono, 16kHz, 16-bit, ≤60s. */
export function validateWavPcm16Mono16k(bytes: Uint8Array, field = 'data'): void {
  const buf = Buffer.from(bytes)
  if (
    buf.length < 12
    || buf.subarray(0, 4).toString('ascii') !== 'RIFF'
    || buf.subarray(8, 12).toString('ascii') !== 'WAVE'
  ) {
    throw new E2EError('schema_invalid', { field, rule: 'wav_header' })
  }
  let offset = 12
  let fmtSeen = false
  let dataBytes = 0
  let dataSeen = false
  while (offset + 8 <= buf.length) {
    const id = buf.subarray(offset, offset + 4).toString('ascii')
    const size = buf.readUInt32LE(offset + 4)
    const body = offset + 8
    if (body + size > buf.length) throw new E2EError('schema_invalid', { field, rule: 'wav_chunk_bounds' })
    if (id === 'fmt ') {
      if (size < 16) throw new E2EError('schema_invalid', { field, rule: 'wav_fmt_size' })
      const audioFormat = buf.readUInt16LE(body)
      const channels = buf.readUInt16LE(body + 2)
      const sampleRate = buf.readUInt32LE(body + 4)
      const blockAlign = buf.readUInt16LE(body + 12)
      const bits = buf.readUInt16LE(body + 14)
      if (
        audioFormat !== 1
        || channels !== LIMITS.AUDIO_CHANNELS
        || sampleRate !== LIMITS.AUDIO_SAMPLE_RATE
        || bits !== LIMITS.AUDIO_BITS_PER_SAMPLE
        || blockAlign !== 2
      ) {
        throw new E2EError('schema_invalid', { field, rule: 'wav_format' })
      }
      fmtSeen = true
    } else if (id === 'data') {
      if (size % 2 !== 0) throw new E2EError('schema_invalid', { field, rule: 'wav_data_alignment' })
      dataBytes += size
      dataSeen = true
    }
    offset = body + size + (size % 2)
  }
  if (!fmtSeen || !dataSeen) throw new E2EError('schema_invalid', { field, rule: 'wav_chunks' })
  if (dataBytes > LIMITS.MAX_AUDIO_DATA_BYTES) {
    throw new E2EError('limit_exceeded', { field, rule: 'audio_duration' })
  }
}

function validatePromptContent(value: unknown, field: string): PromptContent[] {
  const arr = expectArray(value, field, { min: 1, max: LIMITS.MAX_CONTENT_ITEMS })
  const items: PromptContent[] = []
  let totalText = 0
  let totalImage = 0
  let imageCount = 0
  let hasVisibleText = false
  for (let i = 0; i < arr.length; i += 1) {
    const path = `${field}[${i}]`
    const obj = expectObject(arr[i], path)
    if (obj.type === 'text') {
      expectKeys(obj, path, ['type', 'text'])
      const text = expectString(obj.text, `${path}.text`, {
        minBytes: 0,
        maxBytes: LIMITS.MAX_TEXT_BYTES,
        tooLarge: true,
      })
      if (text.trim().length > 0) hasVisibleText = true
      totalText += utf8ByteLength(text, `${path}.text`)
      if (totalText > LIMITS.MAX_TEXT_BYTES) {
        throw new E2EError('limit_exceeded', { field: `${field}.text`, rule: 'max_total_text_bytes' })
      }
      items.push({ type: 'text', text })
    } else if (obj.type === 'image') {
      imageCount += 1
      if (imageCount > LIMITS.MAX_IMAGES) throw new E2EError('limit_exceeded', { field, rule: 'max_images' })
      expectKeys(obj, path, ['type', 'mediaType', 'data'], ['name'])
      const mediaType = expectEnum(obj.mediaType, `${path}.mediaType`, IMAGE_MEDIA_TYPES)
      const b64 = expectString(obj.data, `${path}.data`, {
        minBytes: 4,
        maxBytes: 4 * Math.ceil(LIMITS.MAX_IMAGE_BYTES / 3) + 4,
        tooLarge: true,
      })
      const decoded = base64Decode(b64, { maxBytes: LIMITS.MAX_IMAGE_BYTES, minBytes: 1, field: `${path}.data` })
      validateImageMagic(mediaType, decoded, `${path}.data`)
      totalImage += decoded.length
      if (totalImage > LIMITS.MAX_TOTAL_IMAGE_BYTES) {
        throw new E2EError('limit_exceeded', { field: `${field}.images`, rule: 'max_total_image_bytes' })
      }
      if (obj.name !== undefined) {
        const name = expectString(obj.name, `${path}.name`, { minBytes: 1, maxBytes: 128 })
        items.push({ type: 'image', mediaType, data: b64, name })
      } else {
        items.push({ type: 'image', mediaType, data: b64 })
      }
    } else {
      throw new E2EError('schema_invalid', { field: `${path}.type`, rule: 'enum' })
    }
  }
  // At least one non-whitespace text part or one image, matching the Host semantics.
  if (!hasVisibleText && imageCount === 0) {
    throw new E2EError('schema_invalid', { field, rule: 'empty_prompt' })
  }
  return items
}

export function validateRequestParams(
  method: BusinessMethod,
  value: unknown,
  path = 'params',
): Record<string, unknown> {
  const obj = expectObject(value, path)
  switch (method) {
    case 'session.list': {
      expectKeys(obj, path, [], ['cursor', 'archived', 'query', 'workspaceScope'])
      const params: Record<string, unknown> = {}
      if (obj.workspaceScope !== undefined) {
        params.workspaceScope = expectEnum(
          obj.workspaceScope,
          `${path}.workspaceScope`,
          SESSION_WORKSPACE_SCOPES,
        )
      }
      if (obj.cursor !== undefined) {
        params.cursor = expectString(obj.cursor, `${path}.cursor`, {
          minBytes: 1,
          maxBytes: LIMITS.MAX_CURSOR_BYTES,
          pattern: SAFE_REF_RE,
        })
      }
      if (obj.archived !== undefined) {
        params.archived = expectEnum(obj.archived, `${path}.archived`, SESSION_ARCHIVED_MODES)
      }
      if (obj.query !== undefined) {
        const query = expectString(obj.query, `${path}.query`, {
          minBytes: 0,
          maxBytes: LIMITS.MAX_QUERY_BYTES,
        })
        if (query.includes('\u0000')) {
          throw new E2EError('schema_invalid', { field: `${path}.query`, rule: 'nul' })
        }
        params.query = query
      }
      return params
    }
    case 'session.create': {
      expectKeys(obj, path, ['requestId'])
      return { requestId: expectId(obj.requestId, `${path}.requestId`) }
    }
    case 'session.history': {
      expectKeys(obj, path, ['sessionId'], ['beforeSeq', 'limit', 'includeSource'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      const params: Record<string, unknown> = { sessionId }
      if (obj.beforeSeq !== undefined) params.beforeSeq = expectInteger(obj.beforeSeq, `${path}.beforeSeq`, { min: 0 })
      if (obj.limit !== undefined) {
        params.limit = expectInteger(obj.limit, `${path}.limit`, {
          min: 1,
          max: RATE_AND_DEDUPE.MAX_HISTORY_MESSAGES,
        })
      }
      // 0.3.0 opt-in : boolean true or the string "1";
      // normalized to boolean before dispatch. Any other value fails closed.
      if (obj.includeSource !== undefined) {
        if (obj.includeSource === true || obj.includeSource === '1') params.includeSource = true
        else throw new E2EError('schema_invalid', { field: `${path}.includeSource`, rule: 'enum' })
      }
      return params
    }
    case 'session.prompt': {
      expectKeys(obj, path, ['sessionId', 'requestId', 'mode', 'content'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      const requestId = expectId(obj.requestId, `${path}.requestId`)
      expectLiteral(obj.mode, `${path}.mode`, 'queue')
      const content = validatePromptContent(obj.content, `${path}.content`)
      return { sessionId, requestId, mode: 'queue', content }
    }
    case 'session.await': {
      expectKeys(obj, path, ['sessionId'], ['afterSeq', 'timeoutMs'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      const params: Record<string, unknown> = { sessionId }
      if (obj.afterSeq !== undefined) params.afterSeq = expectInteger(obj.afterSeq, `${path}.afterSeq`, { min: 0 })
      if (obj.timeoutMs !== undefined) {
        params.timeoutMs = expectInteger(obj.timeoutMs, `${path}.timeoutMs`, {
          min: 1,
          max: RATE_AND_DEDUPE.MAX_AWAIT_TIMEOUT_MS,
        })
      }
      return params
    }
    case 'voice.transcribe': {
      expectKeys(obj, path, ['mediaType', 'data'], ['durationMs'])
      expectLiteral(obj.mediaType, `${path}.mediaType`, 'audio/wav')
      const b64 = expectString(obj.data, `${path}.data`, {
        minBytes: 4,
        maxBytes: 4 * Math.ceil(LIMITS.MAX_AUDIO_WAV_BYTES / 3) + 4,
        tooLarge: true,
      })
      const wav = base64Decode(b64, {
        maxBytes: LIMITS.MAX_AUDIO_WAV_BYTES,
        minBytes: 12,
        field: `${path}.data`,
      })
      validateWavPcm16Mono16k(wav, `${path}.data`)
      const params: Record<string, unknown> = { mediaType: 'audio/wav', data: b64 }
      if (obj.durationMs !== undefined) {
        params.durationMs = expectInteger(obj.durationMs, `${path}.durationMs`, {
          min: 1,
          max: LIMITS.MAX_AUDIO_MS,
        })
      }
      return params
    }
    case 'attachments.get': {
      expectKeys(obj, path, ['sessionId', 'attachmentRef'], ['maxBytes'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      const attachmentRef = expectString(obj.attachmentRef, `${path}.attachmentRef`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
        pattern: SAFE_REF_RE,
      })
      const params: Record<string, unknown> = { sessionId, attachmentRef }
      if (obj.maxBytes !== undefined) {
        params.maxBytes = expectInteger(obj.maxBytes, `${path}.maxBytes`, {
          min: 1,
          max: LIMITS.MAX_IMAGE_BYTES,
        })
      }
      return params
    }
    case 'session.archive': {
      expectKeys(obj, path, ['sessionId'], ['archived'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      const params: Record<string, unknown> = { sessionId }
      if (obj.archived !== undefined) {
        params.archived = expectBoolean(obj.archived, `${path}.archived`)
      }
      return params
    }
    case 'session.attachments.list': {
      expectKeys(obj, path, ['sessionId'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      return { sessionId }
    }
    case 'session.pin':
    case 'session.unpin': {
      expectKeys(obj, path, ['sessionId'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      return { sessionId }
    }
    case 'session.pinSet': {
      expectKeys(obj, path, [])
      return {}
    }
  }
}

/**
 * Pinned session id list: string array, each valid sessionId (≤128 bytes, SESSION_ID_RE),
 * ≤ MAX_PINNED_SESSIONS entries, unique (duplicates rejected), order preserved.
 */
export function validatePinnedSessionIds(value: unknown, field: string): string[] {
  const arr = expectArray(value, field, { min: 0, max: LIMITS.MAX_PINNED_SESSIONS })
  const seen = new Set<string>()
  const ids: string[] = []
  for (let i = 0; i < arr.length; i += 1) {
    const id = expectString(arr[i], `${field}[${i}]`, {
      minBytes: 1,
      maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
      pattern: SESSION_ID_RE,
    })
    if (seen.has(id)) {
      throw new E2EError('schema_invalid', { field, rule: 'duplicate' })
    }
    seen.add(id)
    ids.push(id)
  }
  return ids
}

/** session.attachments.list single image reference (no image bytes). */
function validateSessionAttachmentImage(value: unknown, field: string): Record<string, JsonValue> {
  const obj = expectObject(value, field)
  expectKeys(obj, field, ['seq', 'attachmentRef', 'mediaType'], ['width', 'height', 'size'])
  const seq = expectInteger(obj.seq, `${field}.seq`, { min: 0 })
  const attachmentRef = expectString(obj.attachmentRef, `${field}.attachmentRef`, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
    pattern: SAFE_REF_RE,
  })
  const mediaType = expectEnum(obj.mediaType, `${field}.mediaType`, IMAGE_MEDIA_TYPES)
  const image: Record<string, JsonValue> = { seq, attachmentRef, mediaType }
  if (obj.width !== undefined) image.width = expectInteger(obj.width, `${field}.width`, { min: 0, max: 100_000 })
  if (obj.height !== undefined) image.height = expectInteger(obj.height, `${field}.height`, { min: 0, max: 100_000 })
  if (obj.size !== undefined) image.size = expectInteger(obj.size, `${field}.size`, { min: 0, max: LIMITS.MAX_IMAGE_BYTES })
  return image
}

function validateProjectedImage(value: unknown, field: string): ProjectedImage {
  const obj = expectObject(value, field)
  expectKeys(obj, field, ['attachmentRef', 'mediaType'], ['width', 'height', 'size'])
  const attachmentRef = expectString(obj.attachmentRef, `${field}.attachmentRef`, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
    pattern: SAFE_REF_RE,
  })
  const mediaType = expectEnum(obj.mediaType, `${field}.mediaType`, IMAGE_MEDIA_TYPES)
  const image: ProjectedImage = { attachmentRef, mediaType }
  if (obj.width !== undefined) image.width = expectInteger(obj.width, `${field}.width`, { min: 0, max: 100_000 })
  if (obj.height !== undefined) image.height = expectInteger(obj.height, `${field}.height`, { min: 0, max: 100_000 })
  if (obj.size !== undefined) image.size = expectInteger(obj.size, `${field}.size`, { min: 0, max: LIMITS.MAX_IMAGE_BYTES })
  return image
}

export function validateProjectedItem(value: unknown, field = 'item'): ProjectedItem {
  const obj = expectObject(value, field)
  const type = expectEnum(obj.type, `${field}.type`, ['message', 'turn_end'] as const)
  if (type === 'message') {
    expectKeys(obj, field, ['type', 'seq', 'role', 'time', 'text'], [
      'requestId',
      'source',
      'truncated',
      'interrupted',
      'attachments',
      'images',
    ])
    const seq = expectInteger(obj.seq, `${field}.seq`, { min: 0 })
    const role = expectEnum(obj.role, `${field}.role`, ['user', 'assistant'] as const)
    const time = expectInteger(obj.time, `${field}.time`, { min: 0 })
    const text = expectString(obj.text, `${field}.text`, {
      minBytes: 0,
      maxBytes: LIMITS.MAX_PROJECTED_TEXT_BYTES,
    })
    const message: ProjectedMessage = { type: 'message', seq, role, time, text }
    if (obj.requestId !== undefined) message.requestId = expectId(obj.requestId, `${field}.requestId`)
    if (obj.source !== undefined) {
      if (role !== 'user') {
        throw new E2EError('schema_invalid', { field: `${field}.source`, rule: 'source_user_only' })
      }
      message.source = expectEnum(obj.source, `${field}.source`, ['phone', 'pc'] as const)
    }
    if (obj.truncated !== undefined) message.truncated = expectBoolean(obj.truncated, `${field}.truncated`)
    if (obj.interrupted !== undefined) message.interrupted = expectBoolean(obj.interrupted, `${field}.interrupted`)
    if (obj.attachments !== undefined) {
      message.attachments = expectInteger(obj.attachments, `${field}.attachments`, { min: 0, max: LIMITS.MAX_IMAGES })
    }
    if (obj.images !== undefined) {
      if (role !== 'assistant') {
        throw new E2EError('schema_invalid', { field: `${field}.images`, rule: 'images_assistant_only' })
      }
      const arr = expectArray(obj.images, `${field}.images`, { min: 0, max: LIMITS.MAX_IMAGES })
      message.images = arr.map((item, idx) => validateProjectedImage(item, `${field}.images[${idx}]`))
    }
    return message
  }
  expectKeys(obj, field, ['type', 'seq', 'turn', 'reason'])
  const seq = expectInteger(obj.seq, `${field}.seq`, { min: 0 })
  const turn = expectInteger(obj.turn, `${field}.turn`, { min: 0 })
  const reason = expectEnum(obj.reason, `${field}.reason`, ['completed', 'failed', 'cancelled', 'interrupted'] as const)
  return { type: 'turn_end', seq, turn, reason }
}

export function validateInnerMessage(value: unknown): InnerMessage {
  const obj = expectObject(value, 'inner')
  if (obj.v !== PROTOCOL_VERSION) {
    throw new E2EError('version_unsupported', { field: 'inner.v', rule: 'const' })
  }
  const kind = obj.kind
  if (kind === 'req') {
    expectKeys(obj, 'inner', ['v', 'id', 'kind', 'method', 'params', 'ts'])
    const id = expectId(obj.id, 'inner.id')
    const method = expectEnum(obj.method, 'inner.method', BUSINESS_METHODS)
    const params = validateRequestParams(method, obj.params, 'inner.params')
    const ts = expectInteger(obj.ts, 'inner.ts')
    return { v: 1, id, kind: 'req', method, params, ts }
  }
  if (kind === 'res') {
    if (typeof obj.ok !== 'boolean') throw new E2EError('schema_invalid', { field: 'inner.ok', rule: 'type_boolean' })
    const id = expectId(obj.id, 'inner.id')
    const ts = expectInteger(obj.ts, 'inner.ts')
    if (obj.ok) {
      expectKeys(obj, 'inner', ['v', 'id', 'kind', 'ok', 'result', 'ts'])
      return { v: 1, id, kind: 'res', ok: true, result: validateJsonValue(obj.result, 'inner.result'), ts }
    }
    expectKeys(obj, 'inner', ['v', 'id', 'kind', 'ok', 'error', 'ts'])
    return { v: 1, id, kind: 'res', ok: false, error: validateWireError(obj.error), ts }
  }
  if (kind === 'evt') {
    expectKeys(obj, 'inner', ['v', 'id', 'kind', 'method', 'params', 'ts'])
    const id = expectId(obj.id, 'inner.id')
    const method = expectEnum(obj.method, 'inner.method', EVENT_METHODS)
    const paramsObj = expectObject(obj.params, 'inner.params')
    expectKeys(paramsObj, 'inner.params', ['item'])
    const item = validateProjectedItem(paramsObj.item, 'inner.params.item')
    const ts = expectInteger(obj.ts, 'inner.ts')
    return { v: 1, id, kind: 'evt', method, params: { item }, ts }
  }
  throw new E2EError('schema_invalid', { field: 'inner.kind', rule: 'enum' })
}

function validateSessionSummary(value: unknown, field: string): JsonValue {
  const obj = expectObject(value, field)
  expectKeys(obj, field, ['sessionId', 'updatedAt', 'running', 'agentAvailable'], [
    'title',
    'archived',
    'workspaceId',
    'workspaceTitle',
    'workspacePath',
  ])
  const sessionId = expectString(obj.sessionId, `${field}.sessionId`, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
    pattern: SESSION_ID_RE,
  })
  const updatedAt = expectInteger(obj.updatedAt, `${field}.updatedAt`, { min: 0 })
  const running = expectBoolean(obj.running, `${field}.running`)
  const agentAvailable = expectBoolean(obj.agentAvailable, `${field}.agentAvailable`)
  const summary: Record<string, JsonValue> = { sessionId, updatedAt, running, agentAvailable }
  if (obj.title !== undefined) {
    summary.title = expectString(obj.title, `${field}.title`, { minBytes: 0, maxBytes: LIMITS.MAX_TITLE_BYTES })
  }
  if (obj.archived !== undefined) {
    summary.archived = expectBoolean(obj.archived, `${field}.archived`)
  }
  if (obj.workspaceId !== undefined) {
    summary.workspaceId = expectString(obj.workspaceId, `${field}.workspaceId`, {
      minBytes: 1,
      maxBytes: LIMITS.MAX_WORKSPACE_ID_BYTES,
      pattern: SAFE_REF_RE,
    })
  }
  if (obj.workspaceTitle !== undefined) {
    summary.workspaceTitle = expectString(obj.workspaceTitle, `${field}.workspaceTitle`, {
      minBytes: 0,
      maxBytes: LIMITS.MAX_TITLE_BYTES,
    })
  }
  if (obj.workspacePath !== undefined) {
    const workspacePath = expectString(obj.workspacePath, `${field}.workspacePath`, {
      minBytes: 1,
      maxBytes: LIMITS.MAX_WORKSPACE_PATH_BYTES,
    })
    if (workspacePath.includes('\u0000')) {
      throw new E2EError('schema_invalid', { field: `${field}.workspacePath`, rule: 'nul' })
    }
    summary.workspacePath = workspacePath
  }
  return summary
}

function validateCursorField(value: unknown, field: string): string {
  return expectString(value, field, {
    minBytes: 1,
    maxBytes: LIMITS.MAX_CURSOR_BYTES,
    pattern: SAFE_REF_RE,
  })
}

/** Validate one business result against the protocol result contract. */
export function validateResult(method: BusinessMethod, value: unknown, path = 'result'): JsonValue {
  const obj = expectObject(value, path)
  switch (method) {
    case 'session.list': {
      expectKeys(obj, path, ['items', 'nextCursor'], ['archiveSupported', 'pinSupported'])
      const arr = expectArray(obj.items, `${path}.items`, { min: 0, max: LIMITS.MAX_LIST_ITEMS })
      const items = arr.map((item, idx) => validateSessionSummary(item, `${path}.items[${idx}]`))
      const nextCursor = obj.nextCursor === null ? null : validateCursorField(obj.nextCursor, `${path}.nextCursor`)
      const result: Record<string, JsonValue> = { items, nextCursor }
      if (obj.archiveSupported !== undefined) {
        result.archiveSupported = expectBoolean(obj.archiveSupported, `${path}.archiveSupported`)
      }
      if (obj.pinSupported !== undefined) {
        result.pinSupported = expectBoolean(obj.pinSupported, `${path}.pinSupported`)
      }
      return result
    }
    case 'session.archive': {
      expectKeys(obj, path, ['sessionId', 'archived'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      const archived = expectBoolean(obj.archived, `${path}.archived`)
      return { sessionId, archived }
    }
    case 'session.create': {
      expectKeys(obj, path, ['sessionId'], ['agentPreset'])
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      const result: Record<string, JsonValue> = { sessionId }
      if (obj.agentPreset !== undefined) {
        result.agentPreset = expectString(obj.agentPreset, `${path}.agentPreset`, { minBytes: 1, maxBytes: 64 })
      }
      return result
    }
    case 'session.history': {
      expectKeys(obj, path, ['items', 'hasMore'], ['nextCursor'])
      const arr = expectArray(obj.items, `${path}.items`, { min: 0, max: LIMITS.MAX_PROJECTED_ITEMS })
      const hasMore = expectBoolean(obj.hasMore, `${path}.hasMore`)
      const result: Record<string, JsonValue> = {
        items: arr.map((item, idx) => validateProjectedItem(item, `${path}.items[${idx}]`)) as unknown as JsonValue,
        hasMore,
      }
      if (obj.nextCursor !== undefined) {
        result.nextCursor = obj.nextCursor === null ? null : expectInteger(obj.nextCursor, `${path}.nextCursor`, { min: 0 })
      }
      return result
    }
    case 'session.prompt': {
      expectKeys(obj, path, ['accepted', 'requestId', 'sessionId'])
      expectLiteral(obj.accepted, `${path}.accepted`, true)
      const requestId = expectId(obj.requestId, `${path}.requestId`)
      const sessionId = expectString(obj.sessionId, `${path}.sessionId`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_SESSION_ID_BYTES,
        pattern: SESSION_ID_RE,
      })
      return { accepted: true, requestId, sessionId }
    }
    case 'session.await': {
      expectKeys(obj, path, ['status', 'state', 'items'], ['truncated'])
      const status = expectEnum(obj.status, `${path}.status`, ['idle', 'input-required', 'timeout'] as const)
      const state = expectString(obj.state, `${path}.state`, { minBytes: 1, maxBytes: 128, pattern: STATE_RE })
      const arr = expectArray(obj.items, `${path}.items`, { min: 0, max: LIMITS.MAX_PROJECTED_ITEMS })
      const result: Record<string, JsonValue> = {
        status,
        state,
        items: arr.map((item, idx) => validateProjectedItem(item, `${path}.items[${idx}]`)) as unknown as JsonValue,
      }
      if (obj.truncated !== undefined) result.truncated = expectBoolean(obj.truncated, `${path}.truncated`)
      return result
    }
    case 'voice.transcribe': {
      expectKeys(obj, path, ['text'], ['language'])
      const text = expectString(obj.text, `${path}.text`, { minBytes: 0, maxBytes: LIMITS.MAX_TEXT_BYTES, tooLarge: true })
      const result: Record<string, JsonValue> = { text }
      if (obj.language !== undefined) {
        result.language = expectString(obj.language, `${path}.language`, {
          minBytes: 1,
          maxBytes: LIMITS.MAX_LANGUAGE_BYTES,
          pattern: LANGUAGE_RE,
        })
      }
      return result
    }
    case 'attachments.get': {
      expectKeys(obj, path, ['attachmentRef', 'mediaType', 'data', 'size'])
      const attachmentRef = expectString(obj.attachmentRef, `${path}.attachmentRef`, {
        minBytes: 1,
        maxBytes: LIMITS.MAX_ATTACHMENT_REF_BYTES,
        pattern: SAFE_REF_RE,
      })
      const mediaType = expectEnum(obj.mediaType, `${path}.mediaType`, IMAGE_MEDIA_TYPES)
      const b64 = expectString(obj.data, `${path}.data`, {
        minBytes: 4,
        maxBytes: 4 * Math.ceil(LIMITS.MAX_IMAGE_BYTES / 3) + 4,
        tooLarge: true,
      })
      const decoded = base64Decode(b64, { maxBytes: LIMITS.MAX_IMAGE_BYTES, minBytes: 1, field: `${path}.data` })
      const size = expectInteger(obj.size, `${path}.size`, { min: 1, max: LIMITS.MAX_IMAGE_BYTES })
      if (size !== decoded.length) {
        throw new E2EError('schema_invalid', { field: `${path}.size`, rule: 'matches_data' })
      }
      validateImageMagic(mediaType, decoded, `${path}.data`)
      return { attachmentRef, mediaType, data: b64, size }
    }
    case 'session.attachments.list': {
      expectKeys(obj, path, ['images'])
      const arr = expectArray(obj.images, `${path}.images`, {
        min: 0,
        max: LIMITS.MAX_ATTACHMENT_LIST_IMAGES,
      })
      const images = arr.map((item, idx) => validateSessionAttachmentImage(item, `${path}.images[${idx}]`))
      return { images: images as unknown as JsonValue }
    }
    case 'session.pin':
    case 'session.unpin':
    case 'session.pinSet': {
      expectKeys(obj, path, ['pinnedSessionIds'])
      return {
        pinnedSessionIds: validatePinnedSessionIds(obj.pinnedSessionIds, `${path}.pinnedSessionIds`),
      }
    }
  }
}

/** Validate a bridge→gateway control-plane frame (strict key set, v:1, step enum, 16B id). */
export function validateControlFrame(value: unknown, path = 'frame'): ControlFrame {
  const obj = expectObject(value, path)
  expectKeys(obj, path, ['v', 't', 'step', 'deviceId'])
  if (obj.v !== PROTOCOL_VERSION) {
    throw new E2EError('version_unsupported', { field: `${path}.v`, rule: 'const' })
  }
  if (obj.t !== 'ctrl') {
    throw new E2EError('schema_invalid', { field: `${path}.t`, rule: 'const' })
  }
  const step = expectEnum(obj.step, `${path}.step`, ['device_connected', 'device_disconnected'] as const)
  const deviceId = expectId(obj.deviceId, `${path}.deviceId`)
  return { v: 1, t: 'ctrl', step, deviceId }
}

export function serializeInnerMessage(value: unknown): { inner: InnerMessage; json: string; bytes: Buffer } {
  const inner = validateInnerMessage(value)
  const json = JSON.stringify(inner)
  const bytes = utf8Encode(json, 'inner')
  if (bytes.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES) {
    throw new E2EError('limit_exceeded', { field: 'inner', rule: 'max_plaintext_json' })
  }
  return { inner, json, bytes }
}

export function parseInnerBytes(bytes: Uint8Array): InnerMessage {
  return validateInnerMessage(parseJsonBytes(bytes, LIMITS.MAX_PLAINTEXT_JSON_BYTES, 'inner'))
}

export function parseInnerText(text: string): InnerMessage {
  return validateInnerMessage(parseJsonText(text, LIMITS.MAX_PLAINTEXT_JSON_BYTES, 'inner'))
}

// ---------------------------------------------------------------------------
// AES-256-GCM
// ---------------------------------------------------------------------------

export type AeadParams = {
  key: Uint8Array
  nonce: Uint8Array
  aad: Uint8Array
}

function assertKey(key: Uint8Array): void {
  if (!(key instanceof Uint8Array) || key.length !== CRYPTO.KEY_BYTES) {
    throw new E2EError('key_invalid', { field: 'key', rule: 'aes256_length' })
  }
}

function assertNonce(nonce: Uint8Array): void {
  if (!(nonce instanceof Uint8Array) || nonce.length !== CRYPTO.NONCE_BYTES) {
    throw new E2EError('nonce_invalid', { field: 'nonce', rule: 'length' })
  }
}

function assertAad(aad: Uint8Array): void {
  if (!(aad instanceof Uint8Array)) throw new E2EError('schema_invalid', { field: 'aad', rule: 'type_bytes' })
}

/** AES-256-GCM seal -> `ciphertext || tag(16B)`. */
export function seal(plaintext: Uint8Array, params: AeadParams): Buffer {
  if (!(plaintext instanceof Uint8Array)) {
    throw new E2EError('schema_invalid', { field: 'plaintext', rule: 'type_bytes' })
  }
  assertKey(params.key)
  assertNonce(params.nonce)
  assertAad(params.aad)
  try {
    const cipher = createCipheriv('aes-256-gcm', Buffer.from(params.key), Buffer.from(params.nonce), {
      authTagLength: CRYPTO.GCM_TAG_BYTES,
    })
    cipher.setAAD(Buffer.from(params.aad))
    const body = Buffer.concat([cipher.update(Buffer.from(plaintext)), cipher.final()])
    return Buffer.concat([body, cipher.getAuthTag()])
  } catch {
    throw new E2EError('key_invalid', { field: 'seal', rule: 'aes_gcm' })
  }
}

/** AES-256-GCM open; all authentication failures collapse to `aead_auth_failed`. */
export function open(ciphertext: Uint8Array, params: AeadParams): Buffer {
  if (!(ciphertext instanceof Uint8Array)) {
    throw new E2EError('aead_auth_failed', { field: 'ciphertext', rule: 'type_bytes' })
  }
  assertKey(params.key)
  assertNonce(params.nonce)
  assertAad(params.aad)
  if (ciphertext.length < CRYPTO.GCM_TAG_BYTES) {
    throw new E2EError('aead_auth_failed', { field: 'ciphertext', rule: 'short' })
  }
  const data = Buffer.from(ciphertext)
  const body = data.subarray(0, data.length - CRYPTO.GCM_TAG_BYTES)
  const tag = data.subarray(data.length - CRYPTO.GCM_TAG_BYTES)
  try {
    const decipher = createDecipheriv('aes-256-gcm', Buffer.from(params.key), Buffer.from(params.nonce), {
      authTagLength: CRYPTO.GCM_TAG_BYTES,
    })
    decipher.setAAD(Buffer.from(params.aad))
    decipher.setAuthTag(tag)
    return Buffer.concat([decipher.update(body), decipher.final()])
  } catch {
    throw new E2EError('aead_auth_failed', { field: 'ciphertext', rule: 'auth' })
  }
}

