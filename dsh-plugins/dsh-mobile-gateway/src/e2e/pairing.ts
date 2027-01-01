/**
 * DSH mobile companion protocol v1 pairing (QR path) + reconnect handshake, host side.
 *
 * Mirrors the companion protocol package's `src/pairing.ts` for the host role:
 * the gateway generates one-time QR offers, runs the pair state machine,
 * issues relay tokens (stores only the hash), and authenticates reconnects
 * with static X25519 identities plus fresh ephemeral ECDH.
 *
 * v2 short-code pairing: SPAKE2+ (RFC 9383, P-256) via ./pake.ts; the gateway
 * is the verifier (stores only w0 and L), derives a 16-byte pairingSecret on
 * confirmP verification and feeds it into the unchanged v1 key schedule. There
 * is no password-hash fallback.
 */

import {
  ALG_SUITE,
  CRYPTO,
  E2EError,
  KDF_INFO,
  LIMITS,
  b64urlDecode,
  b64urlEncode,
  computeProof,
  constantTimeEqual,
  deriveConnectionKeys,
  derivePairingKeySchedule,
  encodeTranscript,
  generateX25519KeyPair,
  hashRelayToken,
  hostFingerprintFromPublicKey,
  parseJsonText,
  randomBytesBuffer,
  randomId,
  verifyProof,
  x25519PublicFromPrivate,
  type ConnectionKeyMaterial,
  type PairingKeySchedule,
  type RawKeyPair,
} from './keys.js'
import {
  expectDeviceName,
  expectEnum,
  expectId,
  expectInteger,
  expectKeys,
  expectLiteral,
  expectObject,
  expectString,
  validateInnerMessage,
  validateKid,
  validateRecipientHandle,
} from './envelope.js'
import { SessionChannel } from './replay.js'
import {
  PAKE,
  PAKE_SUITE,
  buildPakeContextFromInvite,
  decodePakeShare,
  derivePakeVerifierMaterial,
  generatePakeCode,
  normalizePakeCode,
  pakeServerRespond,
  verifyPakeConfirm,
  type PakeParams,
  type PakeQrPayloadV2,
} from './pake.js'

// ---------------------------------------------------------------------------
// Identities and registry
// ---------------------------------------------------------------------------

export type HostIdentity = {
  keyPair: RawKeyPair
  hostStaticPub: string
  hostFingerprint: string
}

export type DeviceIdentity = {
  name: string
  keyPair: RawKeyPair
  deviceStaticPub: string
}

function assertKeyPair(pair: RawKeyPair, field: string): RawKeyPair {
  if (!(pair.privateKey instanceof Uint8Array) || !(pair.publicKey instanceof Uint8Array)) {
    throw new E2EError('key_invalid', { field, rule: 'keypair' })
  }
  const derived = x25519PublicFromPrivate(pair.privateKey)
  if (!constantTimeEqual(derived, pair.publicKey)) {
    throw new E2EError('key_invalid', { field, rule: 'public_mismatch' })
  }
  return { privateKey: Buffer.from(pair.privateKey), publicKey: Buffer.from(pair.publicKey) }
}

export function hostIdentityFromKeyPair(keyPair: RawKeyPair): HostIdentity {
  const pair = assertKeyPair(keyPair, 'host.keyPair')
  return {
    keyPair: pair,
    hostStaticPub: b64urlEncode(pair.publicKey),
    hostFingerprint: hostFingerprintFromPublicKey(pair.publicKey),
  }
}

export function createHostIdentity(): HostIdentity {
  return hostIdentityFromKeyPair(generateX25519KeyPair())
}

export function deviceIdentityFromKeyPair(name: string, keyPair: RawKeyPair): DeviceIdentity {
  const deviceName = expectDeviceName(name, 'deviceName')
  const pair = assertKeyPair(keyPair, 'device.keyPair')
  return { name: deviceName, keyPair: pair, deviceStaticPub: b64urlEncode(pair.publicKey) }
}

export function createDeviceIdentity(name: string): DeviceIdentity {
  return deviceIdentityFromKeyPair(name, generateX25519KeyPair())
}

export type DeviceStatus = 'active' | 'revoked'

export type DeviceRecord = {
  deviceId: string
  deviceStaticPub: string
  deviceName: string
  relayTokenHash: string
  pairedAt: number
  status: DeviceStatus
}

/** Persistence/registry port consumed by the pairing and reconnect state machines. */
export interface DeviceRegistryLike {
  get(deviceId: string): DeviceRecord | undefined
  requireActive(deviceId: string): DeviceRecord
  add(record: DeviceRecord): void
  revoke(deviceId: string): boolean
  updateDeviceName(deviceId: string, name: string): void
  list(): DeviceRecord[]
  findByRelayToken(token: string): DeviceRecord | null
}

/** In-memory registry (tests + reference); the gateway runtime uses DeviceStore. */
export class DeviceRegistry implements DeviceRegistryLike {
  private readonly records = new Map<string, DeviceRecord>()

  add(record: DeviceRecord): void {
    if (this.records.has(record.deviceId)) {
      throw new E2EError('device_exists', { field: 'deviceId', rule: 'duplicate' })
    }
    this.records.set(record.deviceId, { ...record })
  }

  get(deviceId: string): DeviceRecord | undefined {
    const record = this.records.get(deviceId)
    return record === undefined ? undefined : { ...record }
  }

  requireActive(deviceId: string): DeviceRecord {
    const record = this.records.get(deviceId)
    if (record === undefined) throw new E2EError('device_unknown', { field: 'deviceId', rule: 'exists' })
    if (record.status !== 'active') throw new E2EError('device_revoked', { field: 'deviceId', rule: 'active' })
    return { ...record }
  }

  revoke(deviceId: string): boolean {
    const record = this.records.get(deviceId)
    if (record === undefined) return false
    record.status = 'revoked'
    return true
  }

  updateDeviceName(deviceId: string, name: string): void {
    const record = this.records.get(deviceId)
    if (record === undefined) throw new E2EError('device_unknown', { field: 'deviceId', rule: 'exists' })
    record.deviceName = expectDeviceName(name, 'deviceName')
  }

  list(): DeviceRecord[] {
    return [...this.records.values()].map(record => ({ ...record }))
  }

  findByRelayToken(token: string): DeviceRecord | null {
    for (const record of this.records.values()) {
      if (record.status === 'active' && verifyRelayTokenSafe(token, record.relayTokenHash)) return { ...record }
    }
    return null
  }
}

function verifyRelayTokenSafe(token: string, hash: string): boolean {
  try {
    return constantTimeEqual(b64urlDecode(hashRelayToken(token), { bytes: 32, field: 'relayTokenHash' }), b64urlDecode(hash, { bytes: 32, field: 'relayTokenHash' }))
  } catch {
    return false
  }
}

// ---------------------------------------------------------------------------
// QR payload
// ---------------------------------------------------------------------------

export type QrPayload = {
  v: 1
  relay: string
  pid: string
  offer: string
  hostPub: string
  hostFp: string
  exp: number
  /**
   * Optional local-confirmation gate marker (A1). Present only when the offer
   * was created with requireLocalSasConfirm=true; older clients reject unknown
   * keys, so the field must stay opt-in.
   */
  requireLocalSasConfirm?: boolean
}

export type PairingPayload = {
  deviceId: string
  relayToken: string
  hostFingerprint: string
  deviceName: string
}

export function validateQrPayload(value: unknown): QrPayload {
  const obj = expectObject(value, 'qr')
  expectKeys(obj, 'qr', ['v', 'relay', 'pid', 'offer', 'hostPub', 'hostFp', 'exp'], ['requireLocalSasConfirm'])
  if (obj.v !== 1) throw new E2EError('pairing_bad_qr', { field: 'qr.v', rule: 'version' })
  if (obj.requireLocalSasConfirm !== undefined && typeof obj.requireLocalSasConfirm !== 'boolean') {
    throw new E2EError('pairing_bad_qr', { field: 'qr.requireLocalSasConfirm', rule: 'type_boolean' })
  }
  if (typeof obj.relay !== 'string') throw new E2EError('pairing_bad_qr', { field: 'qr.relay', rule: 'type_string' })
  let url: URL
  try {
    url = new URL(obj.relay)
  } catch {
    throw new E2EError('pairing_bad_qr', { field: 'qr.relay', rule: 'url' })
  }
  if (
    url.protocol !== 'wss:'
    || url.username !== ''
    || url.password !== ''
    || Buffer.byteLength(obj.relay, 'utf8') > LIMITS.MAX_RELAY_URL_BYTES
  ) {
    throw new E2EError('pairing_bad_qr', { field: 'qr.relay', rule: 'wss_url' })
  }
  if (typeof obj.pid !== 'string' || typeof obj.offer !== 'string') {
    throw new E2EError('pairing_bad_qr', { field: 'qr.pid', rule: 'type_string' })
  }
  b64urlDecode(obj.pid, { bytes: CRYPTO.ID_BYTES, field: 'qr.pid' })
  b64urlDecode(obj.offer, { bytes: CRYPTO.PAIRING_SECRET_BYTES, field: 'qr.offer' })
  if (typeof obj.hostPub !== 'string' || typeof obj.hostFp !== 'string') {
    throw new E2EError('pairing_bad_qr', { field: 'qr.hostPub', rule: 'type_string' })
  }
  b64urlDecode(obj.hostPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: 'qr.hostPub' })
  b64urlDecode(obj.hostFp, { bytes: CRYPTO.FINGERPRINT_BYTES, field: 'qr.hostFp' })
  const exp = expectInteger(obj.exp, 'qr.exp', { min: 1 })
  return {
    v: 1, relay: obj.relay, pid: obj.pid, offer: obj.offer, hostPub: obj.hostPub, hostFp: obj.hostFp, exp,
    ...(obj.requireLocalSasConfirm === true ? { requireLocalSasConfirm: true } : {}),
  }
}

export function encodeQrPayload(value: unknown): string {
  const qr = validateQrPayload(value)
  const computed = hostFingerprintFromPublicKey(b64urlDecode(qr.hostPub, { bytes: 32, field: 'qr.hostPub' }))
  if (computed !== qr.hostFp) throw new E2EError('pairing_bad_qr', { field: 'qr.hostFp', rule: 'fingerprint' })
  return JSON.stringify({
    v: qr.v,
    relay: qr.relay,
    pid: qr.pid,
    offer: qr.offer,
    hostPub: qr.hostPub,
    hostFp: qr.hostFp,
    exp: qr.exp,
    ...(qr.requireLocalSasConfirm === true ? { requireLocalSasConfirm: true } : {}),
  })
}

export function parseQrPayload(text: string, nowMs: number): QrPayload {
  const value = parseJsonText(text, LIMITS.MAX_TEXT_BYTES, 'qr')
  const qr = validateQrPayload(value)
  const computed = hostFingerprintFromPublicKey(b64urlDecode(qr.hostPub, { bytes: 32, field: 'qr.hostPub' }))
  if (computed !== qr.hostFp) throw new E2EError('pairing_bad_qr', { field: 'qr.hostFp', rule: 'fingerprint' })
  if (qr.exp <= Math.floor(nowMs / 1000)) throw new E2EError('pairing_expired', { field: 'qr.exp', rule: 'expired' })
  return qr
}

// ---------------------------------------------------------------------------
// v2 PAKE frames (pair.pake_start / pake_verify / pake_confirm / pake_error)
// ---------------------------------------------------------------------------

export const PAKE_ERROR_REASONS = [
  'pake_confirm_failed',
  'pake_failed',
  'pairing_attempts_exhausted',
  'pairing_expired',
  'pairing_superseded',
  'pairing_not_found',
  'pairing_used',
  'pairing_state',
  'suite_unsupported',
  'schema_invalid',
  'pake_unavailable',
] as const
export type PakeErrorReason = (typeof PAKE_ERROR_REASONS)[number]

export type PairPakeStart = {
  v: 2
  t: 'pair'
  step: 'pake_start'
  pairingId: string
  suite: string
  shareP: string
}

export type PairPakeVerify = {
  v: 2
  t: 'pair'
  step: 'pake_verify'
  pairingId: string
  suite: string
  shareV: string
  confirmV: string
}

export type PairPakeConfirm = {
  v: 2
  t: 'pair'
  step: 'pake_confirm'
  pairingId: string
  suite: string
  confirmP: string
}

export type PairPakeError = {
  v: 2
  t: 'pair'
  step: 'pake_error'
  pairingId: string
  reason: PakeErrorReason
  attemptsRemaining?: number
}

function expectPakeHeader(
  obj: Record<string, unknown>,
  path: string,
  step: 'pake_start' | 'pake_verify' | 'pake_confirm' | 'pake_error',
): string {
  if (obj.v !== 2) throw new E2EError('schema_invalid', { field: `${path}.v`, rule: 'const' })
  expectLiteral(obj.t, `${path}.t`, 'pair')
  expectLiteral(obj.step, `${path}.step`, step)
  return expectId(obj.pairingId, `${path}.pairingId`)
}

function expectPakeSuite(value: unknown, path: string): string {
  if (typeof value !== 'string' || value !== PAKE_SUITE) {
    throw new E2EError('suite_unsupported', { field: `${path}.suite`, rule: 'suite' })
  }
  return value
}

function expectPakeConfirmMac(value: unknown, path: string): string {
  if (typeof value !== 'string') throw new E2EError('schema_invalid', { field: path, rule: 'type_string' })
  b64urlDecode(value, { bytes: PAKE.CONFIRM_BYTES, field: path })
  return value
}

export function validatePairPakeStart(value: unknown): PairPakeStart {
  const path = 'pair.pake_start'
  const obj = expectObject(value, path)
  expectKeys(obj, path, ['v', 't', 'step', 'pairingId', 'suite', 'shareP'])
  const pairingId = expectPakeHeader(obj, path, 'pake_start')
  const suite = expectPakeSuite(obj.suite, path)
  if (typeof obj.shareP !== 'string') throw new E2EError('schema_invalid', { field: `${path}.shareP`, rule: 'type_string' })
  decodePakeShare(obj.shareP, `${path}.shareP`)
  return { v: 2, t: 'pair', step: 'pake_start', pairingId, suite, shareP: obj.shareP }
}

export function validatePairPakeVerify(value: unknown): PairPakeVerify {
  const path = 'pair.pake_verify'
  const obj = expectObject(value, path)
  expectKeys(obj, path, ['v', 't', 'step', 'pairingId', 'suite', 'shareV', 'confirmV'])
  const pairingId = expectPakeHeader(obj, path, 'pake_verify')
  const suite = expectPakeSuite(obj.suite, path)
  if (typeof obj.shareV !== 'string') throw new E2EError('schema_invalid', { field: `${path}.shareV`, rule: 'type_string' })
  decodePakeShare(obj.shareV, `${path}.shareV`)
  const confirmV = expectPakeConfirmMac(obj.confirmV, `${path}.confirmV`)
  return { v: 2, t: 'pair', step: 'pake_verify', pairingId, suite, shareV: obj.shareV, confirmV }
}

export function validatePairPakeConfirm(value: unknown): PairPakeConfirm {
  const path = 'pair.pake_confirm'
  const obj = expectObject(value, path)
  expectKeys(obj, path, ['v', 't', 'step', 'pairingId', 'suite', 'confirmP'])
  const pairingId = expectPakeHeader(obj, path, 'pake_confirm')
  const suite = expectPakeSuite(obj.suite, path)
  const confirmP = expectPakeConfirmMac(obj.confirmP, `${path}.confirmP`)
  return { v: 2, t: 'pair', step: 'pake_confirm', pairingId, suite, confirmP }
}

export function validatePairPakeError(value: unknown): PairPakeError {
  const path = 'pair.pake_error'
  const obj = expectObject(value, path)
  expectKeys(obj, path, ['v', 't', 'step', 'pairingId', 'reason'], ['attemptsRemaining'])
  const pairingId = expectPakeHeader(obj, path, 'pake_error')
  const reason = expectEnum(obj.reason, `${path}.reason`, PAKE_ERROR_REASONS) as PakeErrorReason
  const result: PairPakeError = { v: 2, t: 'pair', step: 'pake_error', pairingId, reason }
  if (obj.attemptsRemaining !== undefined) {
    result.attemptsRemaining = expectInteger(obj.attemptsRemaining, `${path}.attemptsRemaining`, { min: 0, max: 1000 })
  }
  return result
}

// ---------------------------------------------------------------------------
// Transcripts + message validation
// ---------------------------------------------------------------------------

type PairingTranscriptFields = {
  pairingId: string
  hostStaticPub: string
  hostEphPub: string
  hostFp: string
  deviceStaticPub: string
  deviceEphPub: string
  deviceName: string
  clientNonce: string
  serverNonce: string
  exp: number
}

function pairingTranscriptBytes(fields: PairingTranscriptFields): Buffer {
  return encodeTranscript(KDF_INFO.PAIRING_TRANSCRIPT, [
    ALG_SUITE,
    fields.pairingId,
    fields.hostStaticPub,
    fields.hostEphPub,
    fields.hostFp,
    fields.deviceStaticPub,
    fields.deviceEphPub,
    fields.deviceName,
    fields.clientNonce,
    fields.serverNonce,
    String(fields.exp),
  ])
}

function reconnectTranscriptBytes(fields: {
  connId: string
  hostStaticPub: string
  hostEphPub: string
  deviceId: string
  deviceStaticPub: string
  deviceEphPub: string
  deviceName: string
}): Buffer {
  return encodeTranscript(KDF_INFO.RECONNECT_TRANSCRIPT, [
    ALG_SUITE,
    fields.connId,
    fields.hostStaticPub,
    fields.hostEphPub,
    fields.deviceId,
    fields.deviceStaticPub,
    fields.deviceEphPub,
    fields.deviceName,
  ])
}

function expectSuite(value: unknown, field: string): typeof ALG_SUITE {
  if (value !== ALG_SUITE) throw new E2EError('suite_unsupported', { field, rule: 'suite' })
  return ALG_SUITE
}

function expectVersionOne(value: unknown, field: string): 1 {
  if (value !== 1) throw new E2EError('version_unsupported', { field, rule: 'const' })
  return 1
}

function keyField(value: unknown, field: string): string {
  if (typeof value !== 'string') throw new E2EError('schema_invalid', { field, rule: 'type_string' })
  b64urlDecode(value, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field })
  return value
}

function b64Field(value: unknown, field: string, bytes: number): string {
  if (typeof value !== 'string') throw new E2EError('schema_invalid', { field, rule: 'type_string' })
  b64urlDecode(value, { bytes, field })
  return value
}

export type PairDeviceHello = {
  v: 1
  t: 'pair'
  step: 'device_hello'
  suite: typeof ALG_SUITE
  pairingId: string
  deviceStaticPub: string
  deviceEphPub: string
  deviceName: string
  clientNonce: string
  /** Optional phone-authoritative fast-pairing flag (reserved for phone 0.4.2+; older senders omit it). */
  fastPairing?: boolean
}

export type PairHostHello = {
  v: 1
  t: 'pair'
  step: 'host_hello'
  suite: typeof ALG_SUITE
  pairingId: string
  hostStaticPub: string
  hostEphPub: string
  hostFp: string
  serverNonce: string
  exp: number
  hostProof: string
}

export type PairDeviceConfirm = {
  v: 1
  t: 'pair'
  step: 'device_confirm'
  suite: typeof ALG_SUITE
  pairingId: string
  deviceProof: string
  confirmOrder?: 'any'
  /** Optional phone-authoritative fast-pairing flag (reserved for phone 0.4.2+). */
  fastPairing?: boolean
}

export type PairConfirmPolicy = {
  v: 1
  t: 'pair'
  step: 'confirm_policy'
  pairingId: string
  order: 'any'
  pollMs: number
  confirmWindowMs: number
}

export type PairConfirmStatusState =
  | 'awaiting_host_confirm'
  | 'awaiting_phone_confirm'
  | 'sas_confirmed'
  | 'completed'
  | 'canceled'
  | 'expired'
  | 'failed'

export type PairConfirmStatus = {
  v: 1
  t: 'pair'
  step: 'confirm_status'
  pairingId: string
  state: PairConfirmStatusState
  phoneConfirmed: boolean
  localSasConfirmed: boolean
  expiresAtMs: number
  confirmDeadlineAtMs: number | null
  reason?: string
}

export type PairPoll = {
  v: 1
  t: 'pair'
  step: 'poll'
  pairingId: string
}

export type PairCancel = {
  v: 1
  t: 'pair'
  step: 'cancel'
  pairingId: string
  deviceProof: string
}

/** Order-agnostic confirmation contract constants (design DSMP1-03 v3.1). */
export const PAIR_CONFIRM_WINDOW_MS = 180_000
export const PAIR_CONFIRM_POLL_MS = 1_000

export type HsHostHello = {
  v: 1
  t: 'hs'
  step: 'host_hello'
  suite: typeof ALG_SUITE
  connId: string
  hostStaticPub: string
  hostEphPub: string
  hostFp: string
}

export type HsDeviceHello = {
  v: 1
  t: 'hs'
  step: 'device_hello'
  suite: typeof ALG_SUITE
  connId: string
  deviceId: string
  deviceStaticPub: string
  deviceEphPub: string
  deviceName: string
  deviceProof: string
}

export type HsHostFinish = {
  v: 1
  t: 'hs'
  step: 'finish'
  suite: typeof ALG_SUITE
  connId: string
  kid: string
  hostProof: string
}

function parsePairDeviceHello(value: unknown): PairDeviceHello {
  const obj = expectObject(value, 'pair.device_hello')
  expectKeys(obj, 'pair.device_hello', ['v', 't', 'step', 'suite', 'pairingId', 'deviceStaticPub', 'deviceEphPub', 'deviceName', 'clientNonce'], ['fastPairing'])
  expectVersionOne(obj.v, 'pair.device_hello.v')
  expectLiteral(obj.t, 'pair.device_hello.t', 'pair')
  expectLiteral(obj.step, 'pair.device_hello.step', 'device_hello')
  return {
    v: 1,
    t: 'pair',
    step: 'device_hello',
    suite: expectSuite(obj.suite, 'pair.device_hello.suite'),
    pairingId: expectId(obj.pairingId, 'pair.device_hello.pairingId'),
    deviceStaticPub: keyField(obj.deviceStaticPub, 'pair.device_hello.deviceStaticPub'),
    deviceEphPub: keyField(obj.deviceEphPub, 'pair.device_hello.deviceEphPub'),
    deviceName: expectDeviceName(obj.deviceName, 'pair.device_hello.deviceName'),
    clientNonce: b64Field(obj.clientNonce, 'pair.device_hello.clientNonce', CRYPTO.CONNECTION_NONCE_BYTES),
  }
}

function parsePairHostHello(value: unknown): PairHostHello {
  const obj = expectObject(value, 'pair.host_hello')
  expectKeys(obj, 'pair.host_hello', ['v', 't', 'step', 'suite', 'pairingId', 'hostStaticPub', 'hostEphPub', 'hostFp', 'serverNonce', 'exp', 'hostProof'])
  expectVersionOne(obj.v, 'pair.host_hello.v')
  expectLiteral(obj.t, 'pair.host_hello.t', 'pair')
  expectLiteral(obj.step, 'pair.host_hello.step', 'host_hello')
  return {
    v: 1,
    t: 'pair',
    step: 'host_hello',
    suite: expectSuite(obj.suite, 'pair.host_hello.suite'),
    pairingId: expectId(obj.pairingId, 'pair.host_hello.pairingId'),
    hostStaticPub: keyField(obj.hostStaticPub, 'pair.host_hello.hostStaticPub'),
    hostEphPub: keyField(obj.hostEphPub, 'pair.host_hello.hostEphPub'),
    hostFp: b64Field(obj.hostFp, 'pair.host_hello.hostFp', CRYPTO.FINGERPRINT_BYTES),
    serverNonce: b64Field(obj.serverNonce, 'pair.host_hello.serverNonce', CRYPTO.CONNECTION_NONCE_BYTES),
    exp: expectInteger(obj.exp, 'pair.host_hello.exp', { min: 1 }),
    hostProof: b64Field(obj.hostProof, 'pair.host_hello.hostProof', CRYPTO.PROOF_BYTES),
  }
}

function parsePairDeviceConfirm(value: unknown): PairDeviceConfirm {
  const obj = expectObject(value, 'pair.device_confirm')
  expectKeys(obj, 'pair.device_confirm', ['v', 't', 'step', 'suite', 'pairingId', 'deviceProof'], ['confirmOrder', 'fastPairing'])
  expectVersionOne(obj.v, 'pair.device_confirm.v')
  expectLiteral(obj.t, 'pair.device_confirm.t', 'pair')
  expectLiteral(obj.step, 'pair.device_confirm.step', 'device_confirm')
  const confirmOrder = obj.confirmOrder === undefined
    ? undefined
    : expectLiteral(obj.confirmOrder, 'pair.device_confirm.confirmOrder', 'any')
  return {
    v: 1,
    t: 'pair',
    step: 'device_confirm',
    suite: expectSuite(obj.suite, 'pair.device_confirm.suite'),
    pairingId: expectId(obj.pairingId, 'pair.device_confirm.pairingId'),
    deviceProof: b64Field(obj.deviceProof, 'pair.device_confirm.deviceProof', CRYPTO.PROOF_BYTES),
    ...(confirmOrder === undefined ? {} : { confirmOrder }),
  }
}

function parsePairPoll(value: unknown): PairPoll {
  const obj = expectObject(value, 'pair.poll')
  expectKeys(obj, 'pair.poll', ['v', 't', 'step', 'pairingId'])
  expectVersionOne(obj.v, 'pair.poll.v')
  expectLiteral(obj.t, 'pair.poll.t', 'pair')
  expectLiteral(obj.step, 'pair.poll.step', 'poll')
  return {
    v: 1,
    t: 'pair',
    step: 'poll',
    pairingId: expectId(obj.pairingId, 'pair.poll.pairingId'),
  }
}

function parsePairCancel(value: unknown): PairCancel {
  const obj = expectObject(value, 'pair.cancel')
  expectKeys(obj, 'pair.cancel', ['v', 't', 'step', 'pairingId', 'deviceProof'])
  expectVersionOne(obj.v, 'pair.cancel.v')
  expectLiteral(obj.t, 'pair.cancel.t', 'pair')
  expectLiteral(obj.step, 'pair.cancel.step', 'cancel')
  return {
    v: 1,
    t: 'pair',
    step: 'cancel',
    pairingId: expectId(obj.pairingId, 'pair.cancel.pairingId'),
    deviceProof: b64Field(obj.deviceProof, 'pair.cancel.deviceProof', CRYPTO.PROOF_BYTES),
  }
}

function parseHsHostHello(value: unknown): HsHostHello {
  const obj = expectObject(value, 'hs.host_hello')
  expectKeys(obj, 'hs.host_hello', ['v', 't', 'step', 'suite', 'connId', 'hostStaticPub', 'hostEphPub', 'hostFp'])
  expectVersionOne(obj.v, 'hs.host_hello.v')
  expectLiteral(obj.t, 'hs.host_hello.t', 'hs')
  expectLiteral(obj.step, 'hs.host_hello.step', 'host_hello')
  return {
    v: 1,
    t: 'hs',
    step: 'host_hello',
    suite: expectSuite(obj.suite, 'hs.host_hello.suite'),
    connId: expectId(obj.connId, 'hs.host_hello.connId'),
    hostStaticPub: keyField(obj.hostStaticPub, 'hs.host_hello.hostStaticPub'),
    hostEphPub: keyField(obj.hostEphPub, 'hs.host_hello.hostEphPub'),
    hostFp: b64Field(obj.hostFp, 'hs.host_hello.hostFp', CRYPTO.FINGERPRINT_BYTES),
  }
}

function parseHsDeviceHello(value: unknown): HsDeviceHello {
  const obj = expectObject(value, 'hs.device_hello')
  expectKeys(obj, 'hs.device_hello', ['v', 't', 'step', 'suite', 'connId', 'deviceId', 'deviceStaticPub', 'deviceEphPub', 'deviceName', 'deviceProof'])
  expectVersionOne(obj.v, 'hs.device_hello.v')
  expectLiteral(obj.t, 'hs.device_hello.t', 'hs')
  expectLiteral(obj.step, 'hs.device_hello.step', 'device_hello')
  return {
    v: 1,
    t: 'hs',
    step: 'device_hello',
    suite: expectSuite(obj.suite, 'hs.device_hello.suite'),
    connId: expectId(obj.connId, 'hs.device_hello.connId'),
    deviceId: expectId(obj.deviceId, 'hs.device_hello.deviceId'),
    deviceStaticPub: keyField(obj.deviceStaticPub, 'hs.device_hello.deviceStaticPub'),
    deviceEphPub: keyField(obj.deviceEphPub, 'hs.device_hello.deviceEphPub'),
    deviceName: expectDeviceName(obj.deviceName, 'hs.device_hello.deviceName'),
    deviceProof: b64Field(obj.deviceProof, 'hs.device_hello.deviceProof', CRYPTO.PROOF_BYTES),
  }
}

function parseHsHostFinish(value: unknown): HsHostFinish {
  const obj = expectObject(value, 'hs.finish')
  expectKeys(obj, 'hs.finish', ['v', 't', 'step', 'suite', 'connId', 'kid', 'hostProof'])
  expectVersionOne(obj.v, 'hs.finish.v')
  expectLiteral(obj.t, 'hs.finish.t', 'hs')
  expectLiteral(obj.step, 'hs.finish.step', 'finish')
  return {
    v: 1,
    t: 'hs',
    step: 'finish',
    suite: expectSuite(obj.suite, 'hs.finish.suite'),
    connId: expectId(obj.connId, 'hs.finish.connId'),
    kid: validateKid(obj.kid, 'hs.finish.kid'),
    hostProof: b64Field(obj.hostProof, 'hs.finish.hostProof', CRYPTO.PROOF_BYTES),
  }
}

// ---------------------------------------------------------------------------
// PairingHost (QR path)
// ---------------------------------------------------------------------------

export type PairingHostOptions = {
  now?: () => number
  ttlMs?: number
  maxAttempts?: number
  hostEphemeralKeyPairFactory?: () => RawKeyPair
  serverNonceFactory?: () => Uint8Array
  pairingIdFactory?: () => string
  offerSecretFactory?: () => Uint8Array
  deviceIdFactory?: () => string
  relayTokenFactory?: () => Uint8Array
  innerIdFactory?: () => string
  pairingChannelNoncePrefix?: Uint8Array
  pairingChannelCreatedAt?: number
  /** v2: 8-digit code factory (default crypto.randomInt); tests only inject fixed values. */
  pakeCodeFactory?: () => string
  /** v2: 16-byte salt factory. */
  pakeSaltFactory?: () => Uint8Array
  /** v2: max wait for pake_confirm before a new pake_start is accepted (default 30s). */
  pakePendingTimeoutMs?: number
}

export type HostPairingPhase =
  | 'offered'
  | 'pake_offered'
  | 'pake_awaiting_confirm'
  | 'pake_verified'
  | 'awaiting_device_confirm'
  | 'awaiting_sas'
  | 'sas_confirmed'
  | 'completed'
  | 'expired'
  | 'burned'
  | 'superseded'
  | 'canceled'

type HostPakeState = {
  salt: Buffer
  idP: string
  idV: string
  w0: Buffer
  L: Buffer
  context: Buffer
  pending?: {
    shareP: Buffer
    shareV: Buffer
    confirmPExpected: Buffer
    pairingSecret: Buffer
    startedAtMs: number
  }
}

type HostOfferState = {
  pairingId: string
  mode: 'qr' | 'pake'
  offerSecret: Buffer
  qr: QrPayload | PakeQrPayloadV2
  expiresAtMs: number
  state: HostPairingPhase
  attempts: number
  pake?: HostPakeState
  deviceHello?: PairDeviceHello
  hostHello?: PairHostHello
  hostEphemeral?: RawKeyPair
  transcript?: Buffer
  keys?: PairingKeySchedule
  sas?: string
  deviceId?: string
  /** A1 local confirmation gate: SAS stays in memory until the PC operator confirms. */
  requireLocalSasConfirm?: boolean
  localSasConfirmed?: boolean
  /**
   * Fast-pairing branch (0.2.6): the invite was created with fastPairing=true.
   * The PC confirmation wait is skipped entirely: the phone's device_confirm
   * finalizes the pairing (legacy auto-confirm chain). A display-only card may
   * still be issued (status page, never a confirm gate).
   */
  fastPairing?: boolean
  /** Order-agnostic confirmation state (DSMP1-03). */
  phoneConfirmed?: boolean
  peerOrderAgnostic?: boolean
  legacyPhoneBlocked?: boolean
  confirmDeadlineAtMs?: number
  cancelReason?: string
  lastPollAtMs?: number
}

export type PairingOfferStatus = {
  readonly pairingId: string
  readonly state: HostPairingPhase
  readonly expiresAtMs: number
  readonly requireLocalSasConfirm: boolean
  /** 0.2.6: invite created with fastPairing=true (display-only card, no PC confirm gate). */
  readonly fastPairing: boolean
  readonly localSasConfirmed: boolean
  readonly phoneConfirmed: boolean
  readonly peerOrderAgnostic: boolean
  readonly legacyPhoneBlocked: boolean
  readonly confirmDeadlineAtMs: number | null
  readonly cancelReason: string | null
  /** Only exposed for gate-enabled active offers in awaiting_device_confirm/awaiting_sas. */
  readonly sas: string | null
}

export function isTerminalPairingPhase(state: HostPairingPhase): boolean {
  return state === 'completed'
    || state === 'expired'
    || state === 'burned'
    || state === 'superseded'
    || state === 'canceled'
}

function confirmStatusState(state: HostPairingPhase): PairConfirmStatusState {
  switch (state) {
    case 'awaiting_device_confirm':
      return 'awaiting_phone_confirm'
    case 'awaiting_sas':
      return 'awaiting_host_confirm'
    case 'sas_confirmed':
      return 'sas_confirmed'
    case 'completed':
      return 'completed'
    case 'canceled':
      return 'canceled'
    case 'expired':
      return 'expired'
    case 'burned':
    case 'superseded':
      return 'failed'
    default:
      return 'failed'
  }
}

export function buildPairConfirmPolicy(status: PairingOfferStatus): PairConfirmPolicy | null {
  if (!status.requireLocalSasConfirm || isTerminalPairingPhase(status.state)) return null
  return {
    v: 1,
    t: 'pair',
    step: 'confirm_policy',
    pairingId: status.pairingId,
    order: 'any',
    pollMs: PAIR_CONFIRM_POLL_MS,
    confirmWindowMs: PAIR_CONFIRM_WINDOW_MS,
  }
}

export function toPairConfirmStatus(status: PairingOfferStatus): PairConfirmStatus {
  let reason: string | undefined
  if (status.state === 'completed') reason = 'used'
  else if (status.state === 'expired') reason = 'expired'
  else if (status.state === 'burned') reason = 'attempts_exhausted'
  else if (status.state === 'superseded') reason = 'superseded'
  else if (status.state === 'canceled') reason = status.cancelReason ?? 'canceled'
  else if (status.state === 'offered' || status.state.startsWith('pake_')) reason = 'not_ready'
  return {
    v: 1,
    t: 'pair',
    step: 'confirm_status',
    pairingId: status.pairingId,
    state: confirmStatusState(status.state),
    phoneConfirmed: status.phoneConfirmed,
    localSasConfirmed: status.localSasConfirmed,
    expiresAtMs: status.expiresAtMs,
    confirmDeadlineAtMs: status.confirmDeadlineAtMs,
    ...(reason === undefined ? {} : { reason }),
  }
}

export type PairingHostCreateResult = {
  qr: QrPayload
  qrText: string
  expiresAtMs: number
}

export type PairingPinCreateResult = {
  qr: PakeQrPayloadV2
  qrText: string
  expiresAtMs: number
  code: string
  embedCode: boolean
  pairingId: string
}

export type PairingHostFinishResult = {
  envelope: { v: 1; t: 'e2e'; to: string; seq: number; kid: string; n: string; ct: string }
  wire: string
  deviceId: string
  deviceName: string
  relayTokenHash: string
}

function assertKeyPairFromFactory(factory: () => RawKeyPair, field: string): RawKeyPair {
  return assertKeyPair(factory(), field)
}

function nonceFromFactory(factory: () => Uint8Array, bytes: number, field: string): Buffer {
  const value = factory()
  if (!(value instanceof Uint8Array) || value.length !== bytes) {
    throw new E2EError('nonce_invalid', { field, rule: 'length' })
  }
  return Buffer.from(value)
}

export class PairingHost {
  private readonly identity: HostIdentity
  private readonly registry: DeviceRegistryLike
  private readonly now: () => number
  private readonly ttlMs: number
  private readonly maxAttempts: number
  private readonly hostEphemeralKeyPairFactory: () => RawKeyPair
  private readonly serverNonceFactory: () => Uint8Array
  private readonly pairingIdFactory: () => string
  private readonly offerSecretFactory: () => Uint8Array
  private readonly deviceIdFactory: () => string
  private readonly relayTokenFactory: () => Uint8Array
  private readonly innerIdFactory: () => string
  private readonly pairingChannelNoncePrefix: Buffer | undefined
  private readonly pairingChannelCreatedAt: number | undefined
  private readonly pakeCodeFactory: () => string
  private readonly pakeSaltFactory: () => Uint8Array
  private readonly pakePendingTimeoutMs: number
  private readonly offers = new Map<string, HostOfferState>()

  constructor(identity: HostIdentity, registry: DeviceRegistryLike, options: PairingHostOptions = {}) {
    this.identity = identity
    this.registry = registry
    this.now = options.now ?? Date.now
    this.ttlMs = options.ttlMs ?? CRYPTO.PAIRING_TTL_MS
    this.maxAttempts = options.maxAttempts ?? CRYPTO.PAIRING_MAX_ATTEMPTS
    if (!Number.isSafeInteger(this.ttlMs) || this.ttlMs <= 0) {
      throw new E2EError('schema_invalid', { field: 'ttlMs', rule: 'positive' })
    }
    if (!Number.isSafeInteger(this.maxAttempts) || this.maxAttempts <= 0) {
      throw new E2EError('schema_invalid', { field: 'maxAttempts', rule: 'positive' })
    }
    this.hostEphemeralKeyPairFactory = options.hostEphemeralKeyPairFactory ?? generateX25519KeyPair
    this.serverNonceFactory = options.serverNonceFactory ?? (() => randomBytesBuffer(16))
    this.pairingIdFactory = options.pairingIdFactory ?? randomId
    this.offerSecretFactory = options.offerSecretFactory ?? (() => randomBytesBuffer(16))
    this.deviceIdFactory = options.deviceIdFactory ?? randomId
    this.relayTokenFactory = options.relayTokenFactory ?? (() => randomBytesBuffer(32))
    this.innerIdFactory = options.innerIdFactory ?? randomId
    if (options.pairingChannelNoncePrefix !== undefined) {
      if (options.pairingChannelNoncePrefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new E2EError('nonce_invalid', { field: 'pairingChannelNoncePrefix', rule: 'length' })
      }
      this.pairingChannelNoncePrefix = Buffer.from(options.pairingChannelNoncePrefix)
    }
    this.pairingChannelCreatedAt = options.pairingChannelCreatedAt
    this.pakeCodeFactory = options.pakeCodeFactory ?? generatePakeCode
    this.pakeSaltFactory = options.pakeSaltFactory ?? (() => randomBytesBuffer(PAKE.SALT_BYTES))
    this.pakePendingTimeoutMs = options.pakePendingTimeoutMs ?? 30_000
  }

  createQrOffer(input: { relay: string; requireLocalSasConfirm?: boolean; fastPairing?: boolean }): PairingHostCreateResult {
    this.prune()
    const nowMs = this.now()
    const expiresAtMs = nowMs + this.ttlMs
    const exp = Math.floor(expiresAtMs / 1000)
    if (exp <= Math.floor(nowMs / 1000)) {
      throw new E2EError('schema_invalid', { field: 'ttlMs', rule: 'too_short' })
    }
    let pairingId = ''
    for (let i = 0; i < 4; i += 1) {
      const candidate = this.pairingIdFactory()
      expectId(candidate, 'pairingId')
      if (!this.offers.has(candidate)) {
        pairingId = candidate
        break
      }
    }
    if (pairingId === '') throw new E2EError('pairing_state', { field: 'pairingId', rule: 'collision' })
    const offerRaw = this.offerSecretFactory()
    if (!(offerRaw instanceof Uint8Array) || offerRaw.length !== CRYPTO.PAIRING_SECRET_BYTES) {
      throw new E2EError('key_invalid', { field: 'offerSecret', rule: 'length' })
    }
    const offerSecret = Buffer.from(offerRaw)
    const requireLocalSasConfirm = input.requireLocalSasConfirm === true
    const fastPairing = input.fastPairing === true
    const qr: QrPayload = {
      v: 1,
      relay: input.relay,
      pid: pairingId,
      offer: b64urlEncode(offerSecret),
      hostPub: this.identity.hostStaticPub,
      hostFp: this.identity.hostFingerprint,
      exp,
      ...(requireLocalSasConfirm ? { requireLocalSasConfirm: true } : {}),
    }
    const qrText = encodeQrPayload(qr)
    this.offers.set(pairingId, {
      pairingId,
      mode: 'qr',
      offerSecret,
      qr,
      expiresAtMs,
      state: 'offered',
      attempts: 0,
      requireLocalSasConfirm,
      fastPairing,
      localSasConfirmed: false,
    })
    return { qr, qrText, expiresAtMs }
  }

  /**
   * v2 PAKE invite (8-digit code + SPAKE2+ P-256).
   * Gateway stores (w0, L), never w1/code. `replace` defaults to true (one active v2 offer).
   */
  createPinOffer(input: {
    relay: string
    embedCode?: boolean
    replace?: boolean
    ttlMs?: number
    requireLocalSasConfirm?: boolean
    fastPairing?: boolean
  }): PairingPinCreateResult {
    this.prune()
    const replace = input.replace !== false
    const activePake = this.activePakeOffers()
    if (!replace && activePake.length > 0) {
      throw new E2EError('pairing_busy', { field: 'replace', rule: 'active_offer' })
    }
    if (replace) {
      for (const existing of activePake) this.supersedeOffer(existing)
    }
    const embedCode = input.embedCode !== false
    const ttlMs = input.ttlMs ?? this.ttlMs
    if (!Number.isSafeInteger(ttlMs) || ttlMs <= 0) {
      throw new E2EError('schema_invalid', { field: 'ttlMs', rule: 'positive' })
    }
    const nowMs = this.now()
    const expiresAtMs = nowMs + ttlMs
    const exp = Math.floor(expiresAtMs / 1000)
    if (exp <= Math.floor(nowMs / 1000)) {
      throw new E2EError('schema_invalid', { field: 'ttlMs', rule: 'too_short' })
    }
    let pairingId = ''
    for (let i = 0; i < 4; i += 1) {
      const candidate = this.pairingIdFactory()
      expectId(candidate, 'pairingId')
      if (!this.offers.has(candidate)) {
        pairingId = candidate
        break
      }
    }
    if (pairingId === '') throw new E2EError('pairing_state', { field: 'pairingId', rule: 'collision' })
    const saltRaw = this.pakeSaltFactory()
    if (!(saltRaw instanceof Uint8Array) || saltRaw.length !== PAKE.SALT_BYTES) {
      throw new E2EError('key_invalid', { field: 'salt', rule: 'length' })
    }
    const salt = Buffer.from(saltRaw)
    const code = normalizePakeCode(this.pakeCodeFactory(), 'code')
    const idP = PAKE.ID_PROVER_PREFIX + pairingId
    const idV = PAKE.ID_VERIFIER_PREFIX + pairingId
    let w0: Buffer
    let L: Buffer
    let w1: Buffer | undefined
    try {
      const material = derivePakeVerifierMaterial(code, salt, idP, idV)
      w0 = material.w0
      w1 = material.w1
      L = material.L
    } catch (error) {
      if (error instanceof E2EError) throw error
      throw new E2EError('pake_failed', { field: 'code', rule: 'derive' })
    } finally {
      if (w1 !== undefined) w1.fill(0)
    }
    const pake: PakeParams = {
      suite: PAKE_SUITE,
      salt: b64urlEncode(salt),
      idP,
      idV,
      mhf: { name: 'scrypt', N: 16384, r: 8, p: 1, dkLen: 80 },
    }
    const requireLocalSasConfirm = input.requireLocalSasConfirm === true
    const fastPairing = input.fastPairing === true
    const qr: PakeQrPayloadV2 = {
      v: 2,
      mode: 'pake',
      relay: input.relay,
      pid: pairingId,
      hostPub: this.identity.hostStaticPub,
      hostFp: this.identity.hostFingerprint,
      exp,
      pake,
      ...(embedCode ? { code } : {}),
      ...(requireLocalSasConfirm ? { requireLocalSasConfirm: true } : {}),
    }
    const qrText = JSON.stringify(qr)
    let context: Buffer
    try {
      context = buildPakeContextFromInvite(qr)
    } catch (error) {
      w0.fill(0)
      L.fill(0)
      if (error instanceof E2EError) throw error
      throw new E2EError('pake_failed', { field: 'pake', rule: 'context' })
    }
    this.offers.set(pairingId, {
      pairingId,
      mode: 'pake',
      offerSecret: Buffer.alloc(0),
      qr,
      expiresAtMs,
      state: 'pake_offered',
      attempts: 0,
      pake: { salt, idP, idV, w0, L, context },
      requireLocalSasConfirm,
      fastPairing,
      localSasConfirmed: false,
    })
    return { qr, qrText, expiresAtMs, code, embedCode, pairingId }
  }

  getOfferState(pairingId: string): HostPairingPhase | undefined {
    return this.offers.get(pairingId)?.state
  }

  /** Active-only SAS accessor (terminal/expired offers never return a SAS). */
  getSas(pairingId: string): string | undefined {
    const offer = this.offers.get(pairingId)
    if (offer === undefined || this.isTerminal(offer.state) || this.now() >= offer.expiresAtMs) return undefined
    return offer.sas
  }

  private isTerminal(state: HostPairingPhase): boolean {
    return isTerminalPairingPhase(state)
  }

  private statusFor(offer: HostOfferState): PairingOfferStatus {
    const requireLocalSasConfirm = offer.requireLocalSasConfirm === true
    const sasReady = offer.state === 'awaiting_device_confirm' || offer.state === 'awaiting_sas'
    return {
      pairingId: offer.pairingId,
      state: offer.state,
      expiresAtMs: offer.expiresAtMs,
      requireLocalSasConfirm,
      fastPairing: offer.fastPairing === true,
      localSasConfirmed: offer.localSasConfirmed === true,
      phoneConfirmed: offer.phoneConfirmed === true,
      peerOrderAgnostic: offer.peerOrderAgnostic === true,
      legacyPhoneBlocked: offer.legacyPhoneBlocked === true,
      confirmDeadlineAtMs: offer.confirmDeadlineAtMs ?? null,
      cancelReason: offer.cancelReason ?? null,
      // Fast-pairing display cards read the SAS too (display-only; the card
      // page never confirms and cardStatus masks it back to null).
      sas: (requireLocalSasConfirm || offer.fastPairing === true) && sasReady && offer.sas !== undefined ? offer.sas : null,
    }
  }

  /** Display-only status: terminal offers are returned instead of throwing. */
  getOfferDisplayStatus(pairingId: string): PairingOfferStatus {
    const offer = this.offers.get(pairingId)
    if (offer === undefined) throw new E2EError('pairing_unknown', { field: 'pairingId', rule: 'exists' })
    if (!this.isTerminal(offer.state)) {
      if (this.now() >= offer.expiresAtMs
        || (offer.requireLocalSasConfirm === true
          && offer.fastPairing !== true
          && offer.confirmDeadlineAtMs !== undefined
          && this.now() >= offer.confirmDeadlineAtMs
          && !(offer.phoneConfirmed === true && offer.localSasConfirmed === true))) {
        offer.state = 'expired'
        this.clearOfferSecrets(offer)
      }
    }
    return this.statusFor(offer)
  }

  /**
   * A1 read-only status. The SAS is only returned for gate-enabled, active
   * offers in awaiting_device_confirm/awaiting_sas. Expired/terminal offers
   * throw (unknown -> pairing_unknown, terminal -> specific error).
   */
  getOfferStatus(pairingId: string): PairingOfferStatus {
    const status = this.getOfferDisplayStatus(pairingId)
    if (status.state === 'superseded') throw new E2EError('pairing_superseded', { field: 'pairingId', rule: 'superseded' })
    if (status.state === 'completed') throw new E2EError('pairing_used', { field: 'pairingId', rule: 'single_use' })
    if (status.state === 'burned') throw new E2EError('pairing_attempts_exhausted', { field: 'pairingId', rule: 'attempts' })
    if (status.state === 'expired') throw new E2EError('pairing_expired', { field: 'pairingId', rule: 'ttl' })
    if (status.state === 'canceled') throw new E2EError('pairing_state', { field: 'pairingId', rule: 'canceled' })
    return status
  }

  /**
   * A1 local confirmation: compare the operator-entered SAS in constant time
   * and set localSasConfirmed without advancing the protocol state. Does not
   * consume device_confirm attempts.
   */
  confirmLocalSas(pairingId: string, sas: string): PairingOfferStatus {
    const offer = this.liveOffer(pairingId)
    if (offer.requireLocalSasConfirm !== true) {
      throw new E2EError('pairing_state', { field: 'requireLocalSasConfirm', rule: 'disabled' })
    }
    if (offer.state !== 'awaiting_device_confirm'
      && offer.state !== 'awaiting_sas'
      && offer.state !== 'sas_confirmed') {
      throw new E2EError('pairing_state', { field: 'state', rule: 'expected_awaiting_device_confirm' })
    }
    if (offer.sas === undefined) {
      throw new E2EError('pairing_state', { field: 'sas', rule: 'not_ready' })
    }
    if (typeof sas !== 'string' || !/^[0-9]{6}$/.test(sas)) {
      throw new E2EError('pairing_state', { field: 'sas', rule: 'format' })
    }
    if (!constantTimeEqual(Buffer.from(sas, 'ascii'), Buffer.from(offer.sas, 'ascii'))) {
      // DSMP1-03: a SAS mismatch invalidates the offer; the operator must
      // generate a new invitation instead of retrying the same card/offer.
      offer.state = 'canceled'
      offer.cancelReason = 'sas_mismatch'
      this.clearOfferSecrets(offer)
      throw new E2EError('pairing_state', { field: 'sas', rule: 'mismatch' })
    }
    offer.localSasConfirmed = true
    if (offer.phoneConfirmed === true && offer.state === 'awaiting_sas') {
      offer.state = 'sas_confirmed'
    }
    return this.getOfferStatus(pairingId)
  }

  private clearOfferSecrets(offer: HostOfferState): void {
    offer.sas = undefined
    offer.localSasConfirmed = false
    offer.phoneConfirmed = false
    offer.keys = undefined
    offer.transcript = undefined
    offer.hostEphemeral = undefined
    offer.offerSecret.fill(0)
    offer.offerSecret = Buffer.alloc(0)
    this.clearPakeSecrets(offer)
    offer.pake = undefined
  }

  /** v2: remaining attempts (undefined for unknown offers). */
  getAttemptsRemaining(pairingId: string): number | undefined {
    const offer = this.offers.get(pairingId)
    if (offer === undefined) return undefined
    return Math.max(0, this.maxAttempts - offer.attempts)
  }

  /** v2: earliest expiry (ms) among active pake offers; undefined when none. */
  getActivePakeExpiresAt(): number | undefined {
    const active = this.activePakeOffers()
    if (active.length === 0) return undefined
    return Math.min(...active.map(offer => offer.expiresAtMs))
  }

  private activePakeOffers(): HostOfferState[] {
    const active: HostOfferState[] = []
    for (const offer of this.offers.values()) {
      if (offer.mode !== 'pake') continue
      if (offer.state === 'pake_offered' || offer.state === 'pake_awaiting_confirm' || offer.state === 'pake_verified') {
        active.push(offer)
      }
    }
    return active
  }

  private supersedeOffer(offer: HostOfferState): void {
    offer.state = 'superseded'
    offer.sas = undefined
    offer.localSasConfirmed = false
    offer.offerSecret.fill(0)
    offer.offerSecret = Buffer.alloc(0)
    if (offer.pake !== undefined) {
      offer.pake.w0.fill(0)
      offer.pake.L.fill(0)
      offer.pake.context.fill(0)
      offer.pake.salt.fill(0)
      if (offer.pake.pending !== undefined) {
        offer.pake.pending.shareP.fill(0)
        offer.pake.pending.shareV.fill(0)
        offer.pake.pending.confirmPExpected.fill(0)
        offer.pake.pending.pairingSecret.fill(0)
      }
      offer.pake.pending = undefined
      offer.pake = undefined
    }
  }

  private liveOffer(pairingId: string): HostOfferState {
    const offer = this.offers.get(pairingId)
    if (offer === undefined) throw new E2EError('pairing_unknown', { field: 'pairingId', rule: 'exists' })
    if (offer.state === 'superseded') throw new E2EError('pairing_superseded', { field: 'pairingId', rule: 'superseded' })
    if (offer.state === 'completed') throw new E2EError('pairing_used', { field: 'pairingId', rule: 'single_use' })
    if (offer.state === 'burned') throw new E2EError('pairing_attempts_exhausted', { field: 'pairingId', rule: 'attempts' })
    if (offer.state === 'canceled') throw new E2EError('pairing_state', { field: 'pairingId', rule: 'canceled' })
    if (offer.state === 'expired' || this.now() >= offer.expiresAtMs
      || (offer.requireLocalSasConfirm === true
        && offer.fastPairing !== true
        && offer.confirmDeadlineAtMs !== undefined
        && this.now() >= offer.confirmDeadlineAtMs
        && !(offer.phoneConfirmed === true && offer.localSasConfirmed === true))) {
      offer.state = 'expired'
      this.clearOfferSecrets(offer)
      throw new E2EError('pairing_expired', { field: 'pairingId', rule: 'ttl' })
    }
    return offer
  }

  private consumeAttempt(offer: HostOfferState): void {
    offer.attempts += 1
    if (offer.attempts > this.maxAttempts) {
      offer.state = 'burned'
      this.clearOfferSecrets(offer)
      throw new E2EError('pairing_attempts_exhausted', { field: 'pairingId', rule: 'attempts' })
    }
  }

  /** v2: pair.pake_start → pair.pake_verify (shareV + confirmV). */
  handlePakeStart(input: unknown): { message: PairPakeVerify } {
    const msg = validatePairPakeStart(input)
    const offer = this.liveOffer(msg.pairingId)
    if (offer.mode !== 'pake' || offer.pake === undefined) {
      throw new E2EError('pairing_state', { field: 'step', rule: 'expected_pake_offer' })
    }
    if (offer.state === 'pake_awaiting_confirm') {
      const pending = offer.pake.pending
      if (pending !== undefined && this.now() - pending.startedAtMs >= this.pakePendingTimeoutMs) {
        pending.shareP.fill(0)
        pending.shareV.fill(0)
        pending.confirmPExpected.fill(0)
        pending.pairingSecret.fill(0)
        offer.pake.pending = undefined
        offer.state = 'pake_offered'
      }
    }
    if (offer.state !== 'pake_offered') {
      throw new E2EError('pairing_state', { field: 'step', rule: 'expected_pake_offered' })
    }
    offer.attempts += 1
    if (offer.attempts > this.maxAttempts) {
      offer.state = 'burned'
      this.clearPakeSecrets(offer)
      throw new E2EError('pairing_attempts_exhausted', { field: 'pairingId', rule: 'attempts' })
    }
    const shareP = decodePakeShare(msg.shareP, 'pair.pake_start.shareP')
    try {
      const responded = pakeServerRespond({
        w0: offer.pake.w0,
        L: offer.pake.L,
        shareP,
        context: offer.pake.context,
        idP: offer.pake.idP,
        idV: offer.pake.idV,
      })
      offer.pake.pending = {
        shareP: Buffer.from(shareP),
        shareV: Buffer.from(responded.shareV),
        confirmPExpected: responded.pending.expectedConfirmP,
        pairingSecret: responded.pending.pairingSecret,
        startedAtMs: this.now(),
      }
      offer.state = 'pake_awaiting_confirm'
      return {
        message: {
          v: 2,
          t: 'pair',
          step: 'pake_verify',
          pairingId: offer.pairingId,
          suite: PAKE_SUITE,
          shareV: b64urlEncode(responded.shareV),
          confirmV: b64urlEncode(responded.confirmV),
        },
      }
    } catch (error) {
      if (error instanceof E2EError) throw error
      offer.pake.pending = undefined
      throw new E2EError('pake_failed', { field: 'shareP', rule: 'pake' })
    }
  }

  /** v2: verify pair.pake_confirm (constant-time) → 16B pairingSecret into offerSecret. */
  handlePakeConfirm(input: unknown): void {
    const msg = validatePairPakeConfirm(input)
    const offer = this.liveOffer(msg.pairingId)
    if (offer.mode !== 'pake' || offer.pake === undefined || offer.pake.pending === undefined) {
      throw new E2EError('pairing_state', { field: 'step', rule: 'expected_pake_pending' })
    }
    if (offer.state !== 'pake_awaiting_confirm') {
      throw new E2EError('pairing_state', { field: 'step', rule: 'expected_pake_awaiting_confirm' })
    }
    const pending = offer.pake.pending
    offer.pake.pending = undefined
    const received = b64urlDecode(msg.confirmP, { bytes: PAKE.CONFIRM_BYTES, field: 'pair.pake_confirm.confirmP' })
    const verified = verifyPakeConfirm(pending.confirmPExpected, received)
    if (!verified) {
      pending.shareP.fill(0)
      pending.shareV.fill(0)
      pending.confirmPExpected.fill(0)
      pending.pairingSecret.fill(0)
      if (offer.attempts >= this.maxAttempts) {
        offer.state = 'burned'
        this.clearOfferSecrets(offer)
        throw new E2EError('pairing_attempts_exhausted', { field: 'pairingId', rule: 'attempts' })
      }
      offer.state = 'pake_offered'
      throw new E2EError('pairing_bad_proof', { field: 'pair.pake_confirm.confirmP', rule: 'mac' })
    }
    offer.offerSecret = Buffer.from(pending.pairingSecret)
    offer.state = 'pake_verified'
    pending.shareP.fill(0)
    pending.shareV.fill(0)
    pending.confirmPExpected.fill(0)
    pending.pairingSecret.fill(0)
    if (offer.pake !== undefined) {
      offer.pake.w0.fill(0)
      offer.pake.L.fill(0)
      offer.pake.context.fill(0)
      offer.pake.salt.fill(0)
    }
  }

  private clearPakeSecrets(offer: HostOfferState): void {
    if (offer.pake === undefined) return
    offer.pake.w0.fill(0)
    offer.pake.L.fill(0)
    offer.pake.context.fill(0)
    offer.pake.salt.fill(0)
    if (offer.pake.pending !== undefined) {
      offer.pake.pending.shareP.fill(0)
      offer.pake.pending.shareV.fill(0)
      offer.pake.pending.confirmPExpected.fill(0)
      offer.pake.pending.pairingSecret.fill(0)
    }
    offer.pake.pending = undefined
  }

  handleDeviceHello(input: unknown): { message: PairHostHello } {
    const msg = parsePairDeviceHello(input)
    const offer = this.liveOffer(msg.pairingId)
    const allowed = offer.mode === 'pake' ? offer.state === 'pake_verified' : offer.state === 'offered'
    if (!allowed) throw new E2EError('pairing_state', { field: 'step', rule: 'expected_offered' })
    if (offer.mode !== 'pake') this.consumeAttempt(offer)
    const hostEphemeral = assertKeyPairFromFactory(this.hostEphemeralKeyPairFactory, 'hostEphemeralKeyPair')
    const serverNonce = b64urlEncode(nonceFromFactory(this.serverNonceFactory, CRYPTO.CONNECTION_NONCE_BYTES, 'serverNonce'))
    const material = deriveConnectionKeys({
      role: 'host',
      staticPrivateKey: this.identity.keyPair.privateKey,
      ephemeralPrivateKey: hostEphemeral.privateKey,
      peerStaticPublicKey: b64urlDecode(msg.deviceStaticPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: 'deviceStaticPub' }),
      peerEphemeralPublicKey: b64urlDecode(msg.deviceEphPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: 'deviceEphPub' }),
    })
    const keys = derivePairingKeySchedule(material.mix, offer.offerSecret)
    const transcript = pairingTranscriptBytes({
      pairingId: offer.pairingId,
      hostStaticPub: this.identity.hostStaticPub,
      hostEphPub: b64urlEncode(hostEphemeral.publicKey),
      hostFp: this.identity.hostFingerprint,
      deviceStaticPub: msg.deviceStaticPub,
      deviceEphPub: msg.deviceEphPub,
      deviceName: msg.deviceName,
      clientNonce: msg.clientNonce,
      serverNonce,
      exp: offer.qr.exp,
    })
    const hostProof = computeProof(keys.hostProofKey, transcript)
    const message: PairHostHello = {
      v: 1,
      t: 'pair',
      step: 'host_hello',
      suite: ALG_SUITE,
      pairingId: offer.pairingId,
      hostStaticPub: this.identity.hostStaticPub,
      hostEphPub: b64urlEncode(hostEphemeral.publicKey),
      hostFp: this.identity.hostFingerprint,
      serverNonce,
      exp: offer.qr.exp,
      hostProof,
    }
    offer.deviceHello = msg
    offer.hostEphemeral = hostEphemeral
    offer.hostHello = message
    offer.transcript = transcript
    offer.keys = keys
    // 0.2.6: the phone-authoritative fastPairing flag (phone 0.4.2+) switches
    // the offer to the zero-click branch regardless of the PC-side pre-marker.
    if (msg.fastPairing === true) offer.fastPairing = true
    // A1: expose the derived SAS to the local PC card before device_confirm.
    offer.sas = keys.sas
    offer.phoneConfirmed = false
    offer.legacyPhoneBlocked = false
    offer.confirmDeadlineAtMs = offer.requireLocalSasConfirm === true
      ? Math.min(offer.expiresAtMs, this.now() + PAIR_CONFIRM_WINDOW_MS)
      : offer.expiresAtMs
    offer.state = 'awaiting_device_confirm'
    return { message }
  }

  handleDeviceConfirm(input: unknown): { sas: string } {
    const msg = parsePairDeviceConfirm(input)
    const offer = this.liveOffer(msg.pairingId)
    if (offer.keys === undefined || offer.transcript === undefined) {
      throw new E2EError('pairing_state', { field: 'step', rule: 'expected_device_confirm' })
    }
    // DSMP1-03: accept the same proof while the phone-first flow waits for
    // the PC; repeated frames are idempotent and do not consume attempts.
    if (offer.state !== 'awaiting_device_confirm'
      && offer.state !== 'awaiting_sas'
      && offer.state !== 'sas_confirmed') {
      throw new E2EError('pairing_state', { field: 'step', rule: 'expected_device_confirm' })
    }
    // 0.2.6: phone-authoritative fastPairing flag switches to the zero-click branch.
    if (msg.fastPairing === true) offer.fastPairing = true
    if (offer.requireLocalSasConfirm === true
      && offer.localSasConfirmed !== true
      && offer.fastPairing !== true
      && msg.confirmOrder !== 'any') {
      offer.legacyPhoneBlocked = true
      throw new E2EError('pairing_sas_not_confirmed', { field: 'pairingId', rule: 'local_confirm' })
    }
    if (!verifyProof(offer.keys.deviceProofKey, offer.transcript, msg.deviceProof)) {
      this.consumeAttempt(offer)
      throw new E2EError('pairing_bad_proof', { field: 'deviceProof', rule: 'hmac' })
    }
    offer.phoneConfirmed = true
    offer.sas = offer.keys.sas
    if (msg.confirmOrder === 'any') offer.peerOrderAgnostic = true
    if (offer.state === 'awaiting_device_confirm') offer.state = 'awaiting_sas'
    return { sas: offer.sas }
  }

  confirmSas(pairingId: string): void {
    const offer = this.liveOffer(pairingId)
    if (offer.state === 'sas_confirmed') return
    if (offer.state !== 'awaiting_sas') {
      throw new E2EError('pairing_state', { field: 'state', rule: 'expected_awaiting_sas' })
    }
    offer.state = 'sas_confirmed'
  }

  /** Mark that the peer proved it understands the order-agnostic contract. */
  markPeerOrderAgnostic(pairingId: string): void {
    const offer = this.liveOffer(pairingId)
    if (this.isTerminal(offer.state)) return
    offer.peerOrderAgnostic = true
  }

  /** Record that an old phone attempted a phone-first confirm (PC guidance only). */
  markLegacyPhoneBlocked(pairingId: string): void {
    const offer = this.liveOffer(pairingId)
    if (this.isTerminal(offer.state)) return
    offer.legacyPhoneBlocked = true
  }

  /**
   * Read-only pair.poll: retransmit confirm_policy when applicable and return
   * display status. Never advances state, consumes attempts, exposes SAS, or
   * extends the confirmation deadline.
   */
  handlePairPoll(input: unknown): { policy: PairConfirmPolicy | null; status: PairConfirmStatus } {
    const msg = parsePairPoll(input)
    const status = this.getOfferDisplayStatus(msg.pairingId)
    if (!this.isTerminal(status.state)) {
      const offer = this.offers.get(msg.pairingId)
      if (offer !== undefined) {
        const nowMs = this.now()
        if (offer.lastPollAtMs === undefined || nowMs - offer.lastPollAtMs >= 5_000) {
          offer.lastPollAtMs = nowMs
          offer.peerOrderAgnostic = true
        }
      }
    }
    return {
      policy: buildPairConfirmPolicy(status),
      status: toPairConfirmStatus(status),
    }
  }

  /** Phone-originated cancel; the proof is transcript-bound and may be built before confirm. */
  handlePairCancel(input: unknown): PairConfirmStatus {
    const msg = parsePairCancel(input)
    const offer = this.liveOffer(msg.pairingId)
    if (offer.keys === undefined || offer.transcript === undefined) {
      throw new E2EError('pairing_state', { field: 'step', rule: 'expected_device_hello' })
    }
    if (!verifyProof(offer.keys.deviceProofKey, offer.transcript, msg.deviceProof)) {
      throw new E2EError('pairing_bad_proof', { field: 'deviceProof', rule: 'hmac' })
    }
    offer.state = 'canceled'
    offer.cancelReason = 'user_phone'
    this.clearOfferSecrets(offer)
    return toPairConfirmStatus(this.getOfferDisplayStatus(offer.pairingId))
  }

  /** PC/card-originated cancel (no phone proof required). */
  cancelLocal(pairingId: string, reason: string): PairingOfferStatus {
    const offer = this.liveOffer(pairingId)
    offer.state = 'canceled'
    offer.cancelReason = reason
    this.clearOfferSecrets(offer)
    return this.getOfferDisplayStatus(offer.pairingId)
  }

  /** Build and encrypt the pairing payload; the plaintext token is returned only inside `wire`. */
  finish(pairingId: string): PairingHostFinishResult {
    const offer = this.liveOffer(pairingId)
    if (offer.requireLocalSasConfirm === true
      && offer.fastPairing !== true
      && !(offer.phoneConfirmed === true && offer.localSasConfirmed === true)) {
      throw new E2EError('pairing_sas_not_confirmed', { field: 'state', rule: 'both_sides' })
    }
    if (offer.state !== 'sas_confirmed') {
      if (offer.state === 'awaiting_sas' || offer.state === 'awaiting_device_confirm' || offer.state === 'offered') {
        throw new E2EError('pairing_sas_not_confirmed', { field: 'state', rule: 'sas' })
      }
      throw new E2EError('pairing_state', { field: 'state', rule: 'expected_sas_confirmed' })
    }
    if (offer.keys === undefined || offer.deviceHello === undefined || offer.hostHello === undefined) {
      throw new E2EError('pairing_state', { field: 'state', rule: 'missing_handshake' })
    }
    const deviceId = this.deviceIdFactory()
    expectId(deviceId, 'deviceId')
    if (this.registry.get(deviceId) !== undefined) {
      throw new E2EError('device_exists', { field: 'deviceId', rule: 'duplicate' })
    }
    const tokenRaw = this.relayTokenFactory()
    if (!(tokenRaw instanceof Uint8Array) || tokenRaw.length !== CRYPTO.RELAY_TOKEN_BYTES) {
      throw new E2EError('relay_token_invalid', { field: 'relayToken', rule: 'length' })
    }
    const relayToken = b64urlEncode(tokenRaw)
    const relayTokenHash = hashRelayToken(tokenRaw)
    const payload: PairingPayload = {
      deviceId,
      relayToken,
      hostFingerprint: this.identity.hostFingerprint,
      deviceName: offer.deviceHello.deviceName,
    }
    const nowMs = this.now()
    const inner = validateInnerMessage({
      v: 1,
      id: this.innerIdFactory(),
      kind: 'res',
      ok: true,
      result: payload,
      ts: nowMs,
    })
    const channel = new SessionChannel({
      sendKey: offer.keys.responseKey,
      recvKey: offer.keys.requestKey,
      sendKid: offer.keys.kid,
      recvKid: offer.keys.kid,
      ...(this.pairingChannelNoncePrefix === undefined ? {} : { sendNoncePrefix: this.pairingChannelNoncePrefix }),
      createdAt: this.pairingChannelCreatedAt ?? nowMs,
      now: this.now,
    })
    const sealed = channel.encryptInner(inner, validateRecipientHandle(`pair:${offer.pairingId}`, 'to'))
    const record: DeviceRecord = {
      deviceId,
      deviceStaticPub: offer.deviceHello.deviceStaticPub,
      deviceName: offer.deviceHello.deviceName,
      relayTokenHash,
      pairedAt: nowMs,
      status: 'active',
    }
    this.registry.add(record)
    offer.deviceId = deviceId
    offer.state = 'completed'
    offer.sas = undefined
    offer.localSasConfirmed = false
    offer.phoneConfirmed = false
    offer.keys = undefined
    offer.offerSecret = Buffer.alloc(0)
    offer.hostEphemeral = undefined
    offer.transcript = undefined
    this.clearPakeSecrets(offer)
    offer.pake = undefined
    return {
      envelope: sealed.envelope,
      wire: sealed.wire,
      deviceId,
      deviceName: record.deviceName,
      relayTokenHash,
    }
  }

  /** Drop old terminal offers; bounded memory for long-running hosts. */
  prune(): void {
    const nowMs = this.now()
    const terminal = new Set<HostPairingPhase>(['completed', 'expired', 'burned', 'superseded', 'canceled'])
    for (const [pid, offer] of this.offers) {
      if (terminal.has(offer.state)) {
        // Never keep SAS / handshake material in terminal offers.
        offer.sas = undefined
        offer.localSasConfirmed = false
        offer.phoneConfirmed = false
        offer.keys = undefined
        offer.transcript = undefined
        offer.hostEphemeral = undefined
      }
      if (terminal.has(offer.state) && nowMs - offer.expiresAtMs > 10 * 60 * 1000) {
        this.offers.delete(pid)
      }
    }
    if (this.offers.size > 256) {
      for (const [pid, offer] of this.offers) {
        if (this.offers.size <= 128) break
        if (terminal.has(offer.state)) this.offers.delete(pid)
      }
    }
  }
}

// ---------------------------------------------------------------------------
// ReconnectHost
// ---------------------------------------------------------------------------

export type ReconnectHostOptions = {
  ephemeralKeyPairFactory?: () => RawKeyPair
  connIdFactory?: () => string
  now?: () => number
  sendNoncePrefix?: Uint8Array
  createdAt?: number
  allowDeviceNameChange?: (deviceId: string, newName: string) => boolean
}

export type ReconnectHostResult = {
  message: HsHostFinish
  channel: SessionChannel
  material: ConnectionKeyMaterial
  device: DeviceRecord
  nameChanged: boolean
}

export class ReconnectHost {
  private readonly identity: HostIdentity
  private readonly registry: DeviceRegistryLike
  private readonly now: () => number
  private readonly ephemeralKeyPairFactory: () => RawKeyPair
  private readonly connIdFactory: () => string
  private readonly sendNoncePrefix: Buffer | undefined
  private readonly createdAt: number | undefined
  private readonly allowDeviceNameChange: ((deviceId: string, newName: string) => boolean) | undefined
  private state: 'idle' | 'hello_sent' | 'finish_sent' | 'failed' = 'idle'
  private connId: string | undefined
  private hostEphemeral: RawKeyPair | undefined

  constructor(identity: HostIdentity, registry: DeviceRegistryLike, options: ReconnectHostOptions = {}) {
    this.identity = identity
    this.registry = registry
    this.now = options.now ?? Date.now
    this.ephemeralKeyPairFactory = options.ephemeralKeyPairFactory ?? generateX25519KeyPair
    this.connIdFactory = options.connIdFactory ?? randomId
    if (options.sendNoncePrefix !== undefined) {
      if (options.sendNoncePrefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new E2EError('nonce_invalid', { field: 'sendNoncePrefix', rule: 'length' })
      }
      this.sendNoncePrefix = Buffer.from(options.sendNoncePrefix)
    }
    this.createdAt = options.createdAt
    this.allowDeviceNameChange = options.allowDeviceNameChange
  }

  getState(): string {
    return this.state
  }

  getConnId(): string | undefined {
    return this.connId
  }

  start(): HsHostHello {
    if (this.state !== 'idle') throw new E2EError('handshake_state', { field: 'state', rule: 'expected_idle' })
    const hostEphemeral = assertKeyPairFromFactory(this.ephemeralKeyPairFactory, 'hostEphemeralKeyPair')
    const connId = this.connIdFactory()
    expectId(connId, 'connId')
    const message: HsHostHello = {
      v: 1,
      t: 'hs',
      step: 'host_hello',
      suite: ALG_SUITE,
      connId,
      hostStaticPub: this.identity.hostStaticPub,
      hostEphPub: b64urlEncode(hostEphemeral.publicKey),
      hostFp: this.identity.hostFingerprint,
    }
    this.hostEphemeral = hostEphemeral
    this.connId = connId
    this.state = 'hello_sent'
    return message
  }

  onDeviceHello(input: unknown): ReconnectHostResult {
    if (this.state !== 'hello_sent' || this.hostEphemeral === undefined || this.connId === undefined) {
      throw new E2EError('handshake_state', { field: 'state', rule: 'expected_hello_sent' })
    }
    const msg = parseHsDeviceHello(input)
    if (msg.connId !== this.connId) {
      this.state = 'failed'
      throw new E2EError('device_proof_invalid', { field: 'connId', rule: 'binding' })
    }
    let record: DeviceRecord
    try {
      record = this.registry.requireActive(msg.deviceId)
    } catch (error) {
      this.state = 'failed'
      throw error
    }
    if (record.deviceStaticPub !== msg.deviceStaticPub) {
      this.state = 'failed'
      throw new E2EError('device_key_mismatch', { field: 'deviceStaticPub', rule: 'registered' })
    }
    let nameChanged = false
    if (record.deviceName !== msg.deviceName) {
      const allowed = this.allowDeviceNameChange?.(msg.deviceId, msg.deviceName) ?? false
      if (!allowed) {
        this.state = 'failed'
        throw new E2EError('device_name_changed', { field: 'deviceName', rule: 'registered' })
      }
      this.registry.updateDeviceName(msg.deviceId, msg.deviceName)
      nameChanged = true
    }
    const material = deriveConnectionKeys({
      role: 'host',
      staticPrivateKey: this.identity.keyPair.privateKey,
      ephemeralPrivateKey: this.hostEphemeral.privateKey,
      peerStaticPublicKey: b64urlDecode(msg.deviceStaticPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: 'deviceStaticPub' }),
      peerEphemeralPublicKey: b64urlDecode(msg.deviceEphPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: 'deviceEphPub' }),
    })
    const transcript = reconnectTranscriptBytes({
      connId: this.connId,
      hostStaticPub: this.identity.hostStaticPub,
      hostEphPub: b64urlEncode(this.hostEphemeral.publicKey),
      deviceId: msg.deviceId,
      deviceStaticPub: msg.deviceStaticPub,
      deviceEphPub: msg.deviceEphPub,
      deviceName: msg.deviceName,
    })
    if (!verifyProof(material.deviceProofKey, transcript, msg.deviceProof)) {
      this.state = 'failed'
      throw new E2EError('device_proof_invalid', { field: 'deviceProof', rule: 'hmac' })
    }
    const hostProof = computeProof(material.hostProofKey, transcript)
    const channel = new SessionChannel({
      sendKey: material.responseKey,
      recvKey: material.requestKey,
      sendKid: material.kid,
      recvKid: material.kid,
      ...(this.sendNoncePrefix === undefined ? {} : { sendNoncePrefix: this.sendNoncePrefix }),
      createdAt: this.createdAt ?? this.now(),
      now: this.now,
    })
    const message: HsHostFinish = {
      v: 1,
      t: 'hs',
      step: 'finish',
      suite: ALG_SUITE,
      connId: this.connId,
      kid: material.kid,
      hostProof,
    }
    this.state = 'finish_sent'
    return {
      message,
      channel,
      material,
      device: this.registry.get(msg.deviceId) ?? record,
      nameChanged,
    }
  }
}

export { parseHsHostHello, parsePairHostHello, parseHsHostFinish }
