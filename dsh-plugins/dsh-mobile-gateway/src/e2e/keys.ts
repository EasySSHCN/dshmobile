/**
 * DSH mobile companion protocol v1 crypto/encoding primitives (gateway side).
 *
 * The gateway is a standalone npm package and imports no runtime dependency
 * from the host repository; this module mirrors the companion protocol
 * package's `src/{constants,encoding,keys,errors}.ts` byte-for-byte (same
 * salt/info strings, transcript encoding and error map). Tests compare this
 * implementation against the companion protocol package's `vectors/v1.json`.
 */

import {
  createHash,
  createHmac,
  createPrivateKey,
  createPublicKey,
  diffieHellman,
  generateKeyPairSync,
  hkdfSync,
  randomBytes,
  timingSafeEqual,
  type KeyObject,
} from 'node:crypto'

export const PROTOCOL_VERSION = 1 as const
export const ENVELOPE_TYPE = 'e2e' as const
export const ALG_SUITE = 'x25519-hkdf-sha256-aes256gcm-v1' as const
export type Suite = typeof ALG_SUITE

/** Inner business method whitelist (§5.3 + §10.3). */
export const BUSINESS_METHODS = [
  'session.list',
  'session.create',
  'session.history',
  'session.prompt',
  'session.await',
  'voice.transcribe',
  'attachments.get',
  'session.archive',
  'session.attachments.list',
  'session.pin',
  'session.unpin',
  'session.pinSet',
] as const
export type BusinessMethod = (typeof BUSINESS_METHODS)[number]

export const EVENT_METHODS = ['session.events'] as const
export type EventMethod = (typeof EVENT_METHODS)[number]

export const IMAGE_MEDIA_TYPES = ['image/png', 'image/jpeg', 'image/webp', 'image/gif'] as const
export type ImageMediaType = (typeof IMAGE_MEDIA_TYPES)[number]

/** §5.5 error codes plus §5.2 `version_unsupported`. */
export const WIRE_ERROR_CODES = [
  'invalid_argument',
  'unauthenticated',
  'forbidden',
  'not_found',
  'conflict',
  'too_large',
  'rate_limited',
  'peer_offline',
  'timeout',
  'input-required',
  'voice_unavailable',
  'gateway_restarted',
  'internal',
  'version_unsupported',
] as const
export type WireErrorCode = (typeof WIRE_ERROR_CODES)[number]

export const WIRE_ERROR_RETRYABLE: Readonly<Record<WireErrorCode, boolean>> = {
  invalid_argument: false,
  unauthenticated: false,
  forbidden: false,
  not_found: false,
  conflict: false,
  too_large: false,
  rate_limited: true,
  peer_offline: true,
  timeout: true,
  'input-required': false,
  voice_unavailable: false,
  gateway_restarted: true,
  internal: true,
  version_unsupported: false,
}

/**
 * Only `conflict` may override its default retryable per instance
 * (Host agent-busy/writer-held => true; argument/idempotency conflict => false).
 */
export const WIRE_ERROR_RETRYABLE_OVERRIDABLE = ['conflict'] as const
export type RetryableOverridableCode = (typeof WIRE_ERROR_RETRYABLE_OVERRIDABLE)[number]

/** Fixed wire error catalogue; messages never echo payloads. */
export const WIRE_ERROR_MESSAGES: Readonly<Record<WireErrorCode, string>> = {
  invalid_argument: 'The request is invalid.',
  unauthenticated: 'Authentication failed.',
  forbidden: 'The action is not allowed.',
  not_found: 'The resource was not found.',
  conflict: 'The request conflicts with existing state.',
  too_large: 'The payload is too large.',
  rate_limited: 'Too many requests.',
  peer_offline: 'The peer is offline.',
  timeout: 'The request timed out.',
  'input-required': 'The session requires attention on the computer.',
  voice_unavailable: 'Voice transcription is unavailable on the computer.',
  gateway_restarted: 'The gateway restarted.',
  internal: 'Internal error.',
  version_unsupported: 'Unsupported protocol version.',
}

/**
 * 固定目录之外、允许随特定错误码上线的安全固定消息（仅 invalid_argument）。
 * 与协议包 constants.ts 的 WIRE_ERROR_SAFE_MESSAGES 保持一致。
 */
export const WIRE_ERROR_SAFE_MESSAGES: Readonly<Partial<Record<WireErrorCode, readonly string[]>>> = {
  invalid_argument: ['archived', 'pin_unsupported', 'unknown method'],
}

export function isAllowedWireErrorMessage(code: WireErrorCode, message: string): boolean {
  return message === WIRE_ERROR_MESSAGES[code]
    || (WIRE_ERROR_SAFE_MESSAGES[code]?.includes(message) ?? false)
}

export const LIMITS = {
  MAX_TEXT_BYTES: 32 * 1024,
  MAX_IMAGES: 4,
  MAX_IMAGE_BYTES: 4 * 1024 * 1024,
  MAX_TOTAL_IMAGE_BYTES: 8 * 1024 * 1024,
  MAX_PLAINTEXT_JSON_BYTES: 12 * 1024 * 1024,
  MAX_WSS_FRAME_BYTES: 16 * 1024 * 1024,
  MAX_AUDIO_MS: 60_000,
  AUDIO_SAMPLE_RATE: 16_000,
  AUDIO_CHANNELS: 1,
  AUDIO_BITS_PER_SAMPLE: 16,
  MAX_AUDIO_DATA_BYTES: 60 * 16_000 * 2,
  MAX_AUDIO_WAV_BYTES: 60 * 16_000 * 2 + 64 * 1024,
  MAX_CONTENT_ITEMS: 16,
  MAX_PROJECTED_ITEMS: 50,
  MAX_PROJECTED_TEXT_BYTES: 16 * 1024,
  MAX_DEVICE_NAME_BYTES: 64,
  MAX_LIST_ITEMS: 100,
  MAX_TITLE_BYTES: 256,
  MAX_WORKSPACE_ID_BYTES: 128,
  MAX_WORKSPACE_PATH_BYTES: 1024,
  MAX_QUERY_BYTES: 128,
  MAX_LANGUAGE_BYTES: 32,
  MAX_SESSION_ID_BYTES: 128,
  MAX_CURSOR_BYTES: 512,
  MAX_ATTACHMENT_REF_BYTES: 512,
  MAX_ATTACHMENT_LIST_IMAGES: 256,
  MAX_PINNED_SESSIONS: 1000,
  MAX_RELAY_URL_BYTES: 512,
  MAX_ERROR_MESSAGE_BYTES: 256,
  MAX_RETRY_AFTER_MS: 24 * 60 * 60 * 1000,
} as const

export const CRYPTO = {
  KEY_BYTES: 32,
  PUBLIC_KEY_BYTES: 32,
  NONCE_BYTES: 12,
  NONCE_PREFIX_BYTES: 4,
  NONCE_COUNTER_BYTES: 8,
  GCM_TAG_BYTES: 16,
  MAX_FRAMES_PER_KEY: 2 ** 31,
  REKEY_MAX_AGE_MS: 60 * 60 * 1000,
  SEQ_START: 1,
  MAX_FRAME_SEQ: Number.MAX_SAFE_INTEGER,
  ID_BYTES: 16,
  CONNECTION_NONCE_BYTES: 16,
  FINGERPRINT_BYTES: 16,
  PROOF_BYTES: 32,
  PAIRING_TTL_MS: 5 * 60 * 1000,
  PAIRING_MAX_ATTEMPTS: 5,
  PAIRING_SECRET_BYTES: 16,
  SAS_DIGITS: 6,
  SAS_MODULUS: 1_000_000,
  SHORT_CODE_LENGTH: 8,
  RELAY_TOKEN_BYTES: 32,
} as const

export const KDF_INFO = {
  SALT: 'dsh-mobile/v1|hkdf-salt',
  HANDSHAKE_MASTER: 'dsh-mobile/v1|e2e|handshake',
  REQUEST_KEY: 'dsh-mobile/v1|e2e|key|request',
  RESPONSE_KEY: 'dsh-mobile/v1|e2e|key|response',
  KID: 'dsh-mobile/v1|e2e|kid',
  HOST_PROOF_KEY: 'dsh-mobile/v1|e2e|auth|host',
  DEVICE_PROOF_KEY: 'dsh-mobile/v1|e2e|auth|device',
  KID_BYTES: 9,
  PAIRING_SALT: 'dsh-mobile/v1|pairing-salt',
  PAIRING_MASTER: 'dsh-mobile/v1|pairing|master',
  PAIRING_MASTER_KEY: 'dsh-mobile/v1|pairing|master-key',
  PAIRING_PROOF_KEY_HOST: 'dsh-mobile/v1|pairing|proof|host',
  PAIRING_PROOF_KEY_DEVICE: 'dsh-mobile/v1|pairing|proof|device',
  PAIRING_SAS: 'dsh-mobile/v1|pairing|sas',
  PAIRING_REQUEST_KEY: 'dsh-mobile/v1|pairing|key|request',
  PAIRING_RESPONSE_KEY: 'dsh-mobile/v1|pairing|key|response',
  PAIRING_KID: 'dsh-mobile/v1|pairing|kid',
  RELAY_TOKEN_HASH: 'dsh-mobile/v1|relay-token|',
  RECONNECT_TRANSCRIPT: 'dsh-mobile/v1|reconnect',
  PAIRING_TRANSCRIPT: 'dsh-mobile/v1|pairing',
} as const

export const AAD_PREFIX = 'dsh-mobile/v1|e2e' as const

export const RATE_AND_DEDUPE = {
  DEVICE_REQUESTS_PER_MINUTE: 60,
  DEVICE_BURST: 10,
  PAIRING_ATTEMPTS_PER_IP: 5,
  PAIRING_WINDOW_MS: 5 * 60 * 1000,
  IDEMPOTENCY_TTL_MS: 24 * 60 * 60 * 1000,
  PROCESSED_MSG_ID_TTL_MS: 10 * 60 * 1000,
  CREATE_IDEMPOTENCY_TTL_MS: 5 * 60 * 1000,
  DEFAULT_AWAIT_TIMEOUT_MS: 20_000,
  MAX_AWAIT_TIMEOUT_MS: 60_000,
  MAX_HISTORY_MESSAGES: 50,
  DEFAULT_HISTORY_LIMIT: 50,
} as const

/** Internal protocol failure codes (not wire codes; mapped via `toWireError`). */
export type E2EFailureCode =
  | 'invalid_json'
  | 'schema_invalid'
  | 'base64_invalid'
  | 'key_invalid'
  | 'nonce_invalid'
  | 'limit_exceeded'
  | 'aead_auth_failed'
  | 'seq_replayed'
  | 'kid_mismatch'
  | 'recipient_mismatch'
  | 'rekey_required'
  | 'version_unsupported'
  | 'suite_unsupported'
  | 'pairing_unknown'
  | 'pairing_expired'
  | 'pairing_used'
  | 'pairing_bad_proof'
  | 'pairing_attempts_exhausted'
  | 'pairing_state'
  | 'pairing_bad_qr'
  | 'pairing_sas_not_confirmed'
  | 'pairing_payload_invalid'
  | 'pairing_superseded'
  | 'pairing_busy'
  | 'pairing_rate_limited'
  | 'pake_unavailable'
  | 'pake_failed'
  | 'device_unknown'
  | 'device_revoked'
  | 'device_key_mismatch'
  | 'device_name_changed'
  | 'device_exists'
  | 'host_fingerprint_mismatch'
  | 'host_proof_invalid'
  | 'device_proof_invalid'
  | 'handshake_state'
  | 'relay_token_invalid'

const FAILURE_MESSAGES: Readonly<Record<E2EFailureCode, string>> = {
  invalid_json: 'Invalid JSON.',
  schema_invalid: 'Schema validation failed.',
  base64_invalid: 'Invalid encoding.',
  key_invalid: 'Invalid key material.',
  nonce_invalid: 'Invalid nonce.',
  limit_exceeded: 'Limit exceeded.',
  aead_auth_failed: 'Message authentication failed.',
  seq_replayed: 'Sequence number rejected.',
  kid_mismatch: 'Key identifier mismatch.',
  recipient_mismatch: 'Recipient mismatch.',
  rekey_required: 'Re-keying is required.',
  version_unsupported: 'Unsupported protocol version.',
  suite_unsupported: 'Unsupported algorithm suite.',
  pairing_unknown: 'Pairing offer not found.',
  pairing_expired: 'Pairing offer expired.',
  pairing_used: 'Pairing offer already used.',
  pairing_bad_proof: 'Pairing proof verification failed.',
  pairing_attempts_exhausted: 'Pairing attempts exhausted.',
  pairing_state: 'Invalid pairing state transition.',
  pairing_bad_qr: 'Invalid pairing QR payload.',
  pairing_sas_not_confirmed: 'SAS confirmation is required.',
  pairing_payload_invalid: 'Invalid pairing payload.',
  pairing_superseded: 'Pairing offer was superseded.',
  pairing_busy: 'Another pairing offer is active.',
  pairing_rate_limited: 'Too many pairing requests.',
  pake_unavailable: 'pairing pin unavailable',
  pake_failed: 'PAKE exchange failed.',
  device_unknown: 'Unknown device.',
  device_revoked: 'Device revoked.',
  device_key_mismatch: 'Device key mismatch.',
  device_name_changed: 'Device name changed.',
  device_exists: 'Device already registered.',
  host_fingerprint_mismatch: 'Host fingerprint mismatch.',
  host_proof_invalid: 'Host proof verification failed.',
  device_proof_invalid: 'Device proof verification failed.',
  handshake_state: 'Invalid handshake state transition.',
  relay_token_invalid: 'Invalid relay token.',
}

function wireCodeFor(code: E2EFailureCode): WireErrorCode {
  switch (code) {
    case 'invalid_json':
    case 'schema_invalid':
    case 'base64_invalid':
    case 'key_invalid':
    case 'pairing_bad_qr':
    case 'pairing_state':
    case 'pake_unavailable':
    case 'pake_failed':
    case 'nonce_invalid':
      return 'invalid_argument'
    case 'pairing_rate_limited':
      return 'rate_limited'
    case 'limit_exceeded':
      return 'too_large'
    case 'aead_auth_failed':
    case 'seq_replayed':
    case 'kid_mismatch':
    case 'recipient_mismatch':
    case 'rekey_required':
    case 'pairing_unknown':
    case 'pairing_expired':
    case 'pairing_used':
    case 'pairing_bad_proof':
    case 'pairing_payload_invalid':
    case 'device_unknown':
    case 'device_revoked':
    case 'device_key_mismatch':
    case 'host_fingerprint_mismatch':
    case 'host_proof_invalid':
    case 'device_proof_invalid':
    case 'relay_token_invalid':
      return 'unauthenticated'
    case 'pairing_attempts_exhausted':
    case 'pairing_sas_not_confirmed':
    case 'device_name_changed':
      return 'forbidden'
    case 'pairing_superseded':
    case 'pairing_busy':
    case 'device_exists':
    case 'handshake_state':
      return 'conflict'
    case 'version_unsupported':
    case 'suite_unsupported':
      return 'version_unsupported'
  }
}

export class E2EError extends Error {
  readonly code: E2EFailureCode
  readonly wireCode: WireErrorCode
  readonly field: string | undefined
  readonly rule: string | undefined

  constructor(code: E2EFailureCode, opts?: { readonly field?: string; readonly rule?: string }) {
    super(FAILURE_MESSAGES[code])
    this.name = 'E2EError'
    this.code = code
    this.wireCode = wireCodeFor(code)
    this.field = opts?.field
    this.rule = opts?.rule
  }
}

export function isE2EError(value: unknown): value is E2EError {
  return value instanceof E2EError
}

export type WireError = {
  code: WireErrorCode
  message: string
  retryable: boolean
  retryAfterMs?: number
}

export function makeWireError(
  code: WireErrorCode,
  opts: { readonly retryable?: boolean; readonly retryAfterMs?: number; readonly message?: string } = {},
): WireError {
  const retryable = code === 'conflict' && opts.retryable !== undefined
    ? opts.retryable
    : WIRE_ERROR_RETRYABLE[code]
  const message = opts.message !== undefined && isAllowedWireErrorMessage(code, opts.message)
    ? opts.message
    : WIRE_ERROR_MESSAGES[code]
  const error: WireError = { code, message, retryable }
  if (
    opts.retryAfterMs !== undefined
    && Number.isSafeInteger(opts.retryAfterMs)
    && opts.retryAfterMs >= 1
    && opts.retryAfterMs <= LIMITS.MAX_RETRY_AFTER_MS
  ) {
    error.retryAfterMs = opts.retryAfterMs
  }
  return error
}

/** Map any error to the fixed wire error object (never echoes messages). */
export function toWireError(error: unknown): WireError {
  if (error instanceof E2EError) return makeWireError(error.wireCode)
  return makeWireError('internal')
}

// ---------------------------------------------------------------------------
// Encoding helpers
// ---------------------------------------------------------------------------

function isBase64UrlCode(code: number): boolean {
  return (code >= 48 && code <= 57)
    || (code >= 65 && code <= 90)
    || (code >= 97 && code <= 122)
    || code === 45
    || code === 95
}

function isBase64Code(code: number): boolean {
  return (code >= 48 && code <= 57)
    || (code >= 65 && code <= 90)
    || (code >= 97 && code <= 122)
    || code === 43
    || code === 47
}

function isWellFormedString(input: string): boolean {
  for (let i = 0; i < input.length; i += 1) {
    const c = input.charCodeAt(i)
    if (c >= 0xd800 && c <= 0xdbff) {
      const next = input.charCodeAt(i + 1)
      if (!(next >= 0xdc00 && next <= 0xdfff)) return false
      i += 1
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      return false
    }
  }
  return true
}

export function utf8Encode(input: string, field = 'value'): Buffer {
  if (!isWellFormedString(input)) {
    throw new E2EError('schema_invalid', { field, rule: 'well_formed_unicode' })
  }
  return Buffer.from(input, 'utf8')
}

export function utf8ByteLength(input: string, field = 'value'): number {
  return utf8Encode(input, field).length
}

export function bytesToUtf8Strict(bytes: Uint8Array): string {
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes)
  } catch {
    throw new E2EError('invalid_json', { rule: 'utf8' })
  }
}

export function parseJsonBytes(bytes: Uint8Array, maxBytes: number, field = 'payload'): unknown {
  if (bytes.length > maxBytes) {
    throw new E2EError('limit_exceeded', { field, rule: 'max_bytes' })
  }
  const text = bytesToUtf8Strict(bytes)
  try {
    return JSON.parse(text) as unknown
  } catch {
    throw new E2EError('invalid_json', { field, rule: 'json' })
  }
}

export function parseJsonText(text: string, maxBytes: number, field = 'payload'): unknown {
  return parseJsonBytes(utf8Encode(text, field), maxBytes, field)
}

export function b64urlEncode(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString('base64url')
}

export type B64UrlDecodeOptions = {
  bytes?: number
  allowEmpty?: boolean
  field?: string
}

export function b64urlDecode(input: string, opts: B64UrlDecodeOptions = {}): Buffer {
  const field = opts.field ?? 'value'
  if (typeof input !== 'string') {
    throw new E2EError('base64_invalid', { field, rule: 'type' })
  }
  if (input.length === 0) {
    if (opts.allowEmpty === true) return Buffer.alloc(0)
    throw new E2EError('base64_invalid', { field, rule: 'empty' })
  }
  if (input.length % 4 === 1) {
    throw new E2EError('base64_invalid', { field, rule: 'base64url' })
  }
  for (let i = 0; i < input.length; i += 1) {
    if (!isBase64UrlCode(input.charCodeAt(i))) {
      throw new E2EError('base64_invalid', { field, rule: 'base64url' })
    }
  }
  const padded = input + '='.repeat((4 - (input.length % 4)) % 4)
  const decoded = Buffer.from(padded, 'base64url')
  if (b64urlEncode(decoded) !== input) {
    throw new E2EError('base64_invalid', { field, rule: 'canonical' })
  }
  if (opts.bytes !== undefined && decoded.length !== opts.bytes) {
    throw new E2EError('base64_invalid', { field, rule: 'length' })
  }
  return decoded
}

export function base64Encode(bytes: Uint8Array): string {
  return Buffer.from(bytes).toString('base64')
}

export type Base64DecodeOptions = {
  maxBytes?: number
  minBytes?: number
  field?: string
}

/** Strict standard base64 (with `=` padding), for image/audio payloads. */
export function base64Decode(input: string, opts: Base64DecodeOptions = {}): Buffer {
  const field = opts.field ?? 'data'
  if (typeof input !== 'string' || input.length === 0) {
    throw new E2EError('base64_invalid', { field, rule: 'empty' })
  }
  if (input.length % 4 !== 0) {
    throw new E2EError('base64_invalid', { field, rule: 'base64' })
  }
  for (let i = 0; i < input.length; i += 1) {
    const code = input.charCodeAt(i)
    if (!isBase64Code(code) && code !== 61) {
      throw new E2EError('base64_invalid', { field, rule: 'base64' })
    }
  }
  if (opts.maxBytes !== undefined && input.length > 4 * Math.ceil(opts.maxBytes / 3) + 4) {
    throw new E2EError('limit_exceeded', { field, rule: 'max_bytes' })
  }
  const decoded = Buffer.from(input, 'base64')
  if (base64Encode(decoded) !== input) {
    throw new E2EError('base64_invalid', { field, rule: 'canonical' })
  }
  if (opts.maxBytes !== undefined && decoded.length > opts.maxBytes) {
    throw new E2EError('limit_exceeded', { field, rule: 'max_bytes' })
  }
  if (opts.minBytes !== undefined && decoded.length < opts.minBytes) {
    throw new E2EError('base64_invalid', { field, rule: 'min_bytes' })
  }
  return decoded
}

export function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false
  return timingSafeEqual(Buffer.from(a), Buffer.from(b))
}

export function randomBytesBuffer(length: number): Buffer {
  return randomBytes(length)
}

export function randomId(): string {
  return b64urlEncode(randomBytes(16))
}

export function concatBytes(...parts: readonly Uint8Array[]): Buffer {
  return Buffer.concat(parts.map(part => Buffer.from(part)))
}

// ---------------------------------------------------------------------------
// X25519 / HKDF / HMAC
// ---------------------------------------------------------------------------

export type RawKeyPair = {
  privateKey: Buffer
  publicKey: Buffer
}

const X25519_SPKI_PREFIX = Buffer.from('302a300506032b656e032100', 'hex')
const X25519_PKCS8_PREFIX = Buffer.from('302e020100300506032b656e04220420', 'hex')

function keyBytes(input: Uint8Array, name: string): Buffer {
  if (!(input instanceof Uint8Array) || input.length !== CRYPTO.KEY_BYTES) {
    throw new E2EError('key_invalid', { field: name, rule: 'x25519_length' })
  }
  return Buffer.from(input)
}

function publicKeyObject(raw: Uint8Array): KeyObject {
  const pub = keyBytes(raw, 'publicKey')
  return createPublicKey({
    key: Buffer.concat([X25519_SPKI_PREFIX, pub]),
    format: 'der',
    type: 'spki',
  })
}

function privateKeyObject(raw: Uint8Array): KeyObject {
  const priv = keyBytes(raw, 'privateKey')
  return createPrivateKey({
    key: Buffer.concat([X25519_PKCS8_PREFIX, priv]),
    format: 'der',
    type: 'pkcs8',
  })
}

function exportDer(key: KeyObject, type: 'spki' | 'pkcs8'): Buffer {
  const der = key.export({ format: 'der', type })
  if (!Buffer.isBuffer(der)) {
    throw new E2EError('key_invalid', { field: 'key', rule: 'der_export' })
  }
  return Buffer.from(der)
}

export function generateX25519KeyPair(): RawKeyPair {
  const { publicKey, privateKey } = generateKeyPairSync('x25519')
  const pubDer = exportDer(publicKey, 'spki')
  const privDer = exportDer(privateKey, 'pkcs8')
  return {
    privateKey: Buffer.from(privDer.subarray(privDer.length - CRYPTO.KEY_BYTES)),
    publicKey: Buffer.from(pubDer.subarray(pubDer.length - CRYPTO.KEY_BYTES)),
  }
}

export function x25519PublicFromPrivate(privateKey: Uint8Array): Buffer {
  const pubDer = exportDer(createPublicKey(privateKeyObject(privateKey)), 'spki')
  return Buffer.from(pubDer.subarray(pubDer.length - CRYPTO.KEY_BYTES))
}

/** X25519 ECDH; rejects all-zero shared secrets (low-order points). */
export function x25519SharedSecret(privateKey: Uint8Array, publicKey: Uint8Array): Buffer {
  let shared: Buffer
  try {
    shared = diffieHellman({
      privateKey: privateKeyObject(privateKey),
      publicKey: publicKeyObject(publicKey),
    })
  } catch {
    throw new E2EError('key_invalid', { field: 'publicKey', rule: 'x25519_dh' })
  }
  if (shared.length !== CRYPTO.KEY_BYTES) {
    throw new E2EError('key_invalid', { field: 'shared', rule: 'x25519_dh_length' })
  }
  let allZero = true
  for (const byte of shared) {
    if (byte !== 0) {
      allZero = false
      break
    }
  }
  if (allZero) {
    throw new E2EError('key_invalid', { field: 'shared', rule: 'x25519_low_order' })
  }
  return Buffer.from(shared)
}

export function hkdfSha256(
  ikm: Uint8Array,
  salt: Uint8Array,
  info: string | Uint8Array,
  length: number,
): Buffer {
  if (!Number.isSafeInteger(length) || length <= 0 || length > 8160) {
    throw new E2EError('key_invalid', { field: 'length', rule: 'hkdf_length' })
  }
  const infoBytes = typeof info === 'string' ? utf8Encode(info, 'info') : Buffer.from(info)
  try {
    const out = hkdfSync('sha256', Buffer.from(ikm), Buffer.from(salt), infoBytes, length)
    if (out.byteLength !== length) throw new Error('unexpected length')
    return Buffer.from(out)
  } catch {
    throw new E2EError('key_invalid', { field: 'ikm', rule: 'hkdf' })
  }
}

export function hmacSha256(key: Uint8Array, data: Uint8Array): Buffer {
  if (!(key instanceof Uint8Array) || key.length === 0) {
    throw new E2EError('key_invalid', { field: 'key', rule: 'hmac_key' })
  }
  return createHmac('sha256', Buffer.from(key)).update(Buffer.from(data)).digest()
}

export function sha256(data: Uint8Array): Buffer {
  return createHash('sha256').update(Buffer.from(data)).digest()
}

export function hostFingerprintFromPublicKey(publicKey: Uint8Array): string {
  return b64urlEncode(sha256(keyBytes(publicKey, 'publicKey')).subarray(0, CRYPTO.FINGERPRINT_BYTES))
}

export function hostFingerprintFromPublicKeyB64(publicKey: string): string {
  return hostFingerprintFromPublicKey(b64urlDecode(publicKey, { bytes: 32, field: 'publicKey' }))
}

export type ConnectionKeyDerivationInput = {
  role: 'host' | 'device'
  staticPrivateKey: Uint8Array
  ephemeralPrivateKey: Uint8Array
  peerStaticPublicKey: Uint8Array
  peerEphemeralPublicKey: Uint8Array
}

export type ConnectionKeyMaterial = {
  role: 'host' | 'device'
  mix: Buffer
  master: Buffer
  requestKey: Buffer
  responseKey: Buffer
  hostProofKey: Buffer
  deviceProofKey: Buffer
  kid: string
}

/** §4.2 connection key derivation; host and device derive identical keys. */
export function deriveConnectionKeys(input: ConnectionKeyDerivationInput): ConnectionKeyMaterial {
  const ee = x25519SharedSecret(input.ephemeralPrivateKey, input.peerEphemeralPublicKey)
  let se: Buffer
  let es: Buffer
  if (input.role === 'host') {
    se = x25519SharedSecret(input.staticPrivateKey, input.peerEphemeralPublicKey)
    es = x25519SharedSecret(input.ephemeralPrivateKey, input.peerStaticPublicKey)
  } else {
    se = x25519SharedSecret(input.ephemeralPrivateKey, input.peerStaticPublicKey)
    es = x25519SharedSecret(input.staticPrivateKey, input.peerEphemeralPublicKey)
  }
  const mix = concatBytes(ee, se, es)
  const salt = utf8Encode(KDF_INFO.SALT, 'salt')
  const master = hkdfSha256(mix, salt, utf8Encode(KDF_INFO.HANDSHAKE_MASTER, 'info'), 32)
  const requestKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.REQUEST_KEY, 'info'), 32)
  const responseKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.RESPONSE_KEY, 'info'), 32)
  const hostProofKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.HOST_PROOF_KEY, 'info'), 32)
  const deviceProofKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.DEVICE_PROOF_KEY, 'info'), 32)
  const kid = 'k_' + b64urlEncode(hkdfSha256(master, salt, utf8Encode(KDF_INFO.KID, 'info'), KDF_INFO.KID_BYTES))
  return { role: input.role, mix, master, requestKey, responseKey, hostProofKey, deviceProofKey, kid }
}

export function encodeTranscript(domain: string, fields: readonly string[]): Buffer {
  const parts: Buffer[] = []
  for (const field of [domain, ...fields]) {
    const bytes = utf8Encode(field, 'transcript')
    if (bytes.length > 0xffffffff) {
      throw new E2EError('limit_exceeded', { field: 'transcript', rule: 'length' })
    }
    const len = Buffer.alloc(4)
    len.writeUInt32BE(bytes.length, 0)
    parts.push(len, bytes)
  }
  return Buffer.concat(parts)
}

export function computeProof(proofKey: Uint8Array, transcript: Uint8Array): string {
  return b64urlEncode(hmacSha256(proofKey, transcript))
}

export function verifyProof(proofKey: Uint8Array, transcript: Uint8Array, proofB64: string): boolean {
  let provided: Buffer
  try {
    provided = b64urlDecode(proofB64, { bytes: CRYPTO.PROOF_BYTES, field: 'proof' })
  } catch {
    return false
  }
  return constantTimeEqual(provided, hmacSha256(proofKey, transcript))
}

export type PairingKeySchedule = {
  pairingMasterKey: Buffer
  pairingMaster: Buffer
  hostProofKey: Buffer
  deviceProofKey: Buffer
  sas: string
  requestKey: Buffer
  responseKey: Buffer
  kid: string
}

export function derivePairingKeySchedule(mix: Uint8Array, offerSecret: Uint8Array): PairingKeySchedule {
  if (!(mix instanceof Uint8Array) || mix.length !== 96) {
    throw new E2EError('key_invalid', { field: 'mix', rule: 'length' })
  }
  if (!(offerSecret instanceof Uint8Array) || offerSecret.length !== CRYPTO.PAIRING_SECRET_BYTES) {
    throw new E2EError('key_invalid', { field: 'offerSecret', rule: 'length' })
  }
  const salt = utf8Encode(KDF_INFO.PAIRING_SALT, 'salt')
  const pairingMaster = hkdfSha256(mix, salt, utf8Encode(KDF_INFO.PAIRING_MASTER, 'info'), 32)
  const label = utf8Encode(KDF_INFO.PAIRING_MASTER_KEY, 'label')
  const pairingMasterKey = hmacSha256(offerSecret, concatBytes(label, pairingMaster))
  const hostProofKey = hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_PROOF_KEY_HOST, 'info'), 32)
  const deviceProofKey = hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_PROOF_KEY_DEVICE, 'info'), 32)
  const sasBytes = hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_SAS, 'info'), 4)
  const sas = String(sasBytes.readUInt32BE(0) % CRYPTO.SAS_MODULUS).padStart(CRYPTO.SAS_DIGITS, '0')
  const requestKey = hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_REQUEST_KEY, 'info'), 32)
  const responseKey = hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_RESPONSE_KEY, 'info'), 32)
  const kid = 'p_' + b64urlEncode(
    hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_KID, 'info'), KDF_INFO.KID_BYTES),
  )
  return { pairingMasterKey, pairingMaster, hostProofKey, deviceProofKey, sas, requestKey, responseKey, kid }
}

export function generateRelayToken(
  bytesFactory: () => Uint8Array = () => randomBytesBuffer(CRYPTO.RELAY_TOKEN_BYTES),
): string {
  const raw = bytesFactory()
  if (!(raw instanceof Uint8Array) || raw.length !== CRYPTO.RELAY_TOKEN_BYTES) {
    throw new E2EError('relay_token_invalid', { field: 'relayToken', rule: 'length' })
  }
  return b64urlEncode(raw)
}

export function decodeRelayToken(token: string): Buffer {
  try {
    return b64urlDecode(token, { bytes: CRYPTO.RELAY_TOKEN_BYTES, field: 'relayToken' })
  } catch {
    throw new E2EError('relay_token_invalid', { field: 'relayToken', rule: 'base64url' })
  }
}

/** base64url(SHA-256("dsh-mobile/v1|relay-token|" || tokenRaw)). Only this hash is stored. */
export function hashRelayToken(token: string | Uint8Array): string {
  const raw = typeof token === 'string'
    ? decodeRelayToken(token)
    : (() => {
        if (!(token instanceof Uint8Array) || token.length !== CRYPTO.RELAY_TOKEN_BYTES) {
          throw new E2EError('relay_token_invalid', { field: 'relayToken', rule: 'length' })
        }
        return Buffer.from(token)
      })()
  const domain = utf8Encode(KDF_INFO.RELAY_TOKEN_HASH, 'domain')
  return b64urlEncode(sha256(concatBytes(domain, raw)))
}

function decodeRelayTokenHash(hash: string): Buffer {
  return b64urlDecode(hash, { bytes: 32, field: 'relayTokenHash' })
}

export function verifyRelayToken(token: string | Uint8Array, expectedHash: string): boolean {
  try {
    return constantTimeEqual(decodeRelayTokenHash(hashRelayToken(token)), decodeRelayTokenHash(expectedHash))
  } catch {
    return false
  }
}
