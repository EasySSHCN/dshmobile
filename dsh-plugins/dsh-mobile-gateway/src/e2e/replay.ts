/**
 * DSH mobile companion protocol v1 nonce / seq / replay / session channel.
 *
 * Mirrors the companion protocol package's `src/aead.ts`: 96-bit nonce =
 * 4-byte random prefix || 8-byte big-endian counter; strictly increasing
 * per-direction seq committed only after AEAD + inner schema validation;
 * forced rekey after 2^31 frames or 1 hour on the send side.
 */

import {
  CRYPTO,
  E2EError,
  LIMITS,
  b64urlDecode,
  b64urlEncode,
  randomBytesBuffer,
  utf8ByteLength,
  type ConnectionKeyMaterial,
} from './keys.js'
import {
  buildAadBytes,
  parseEnvelopeBytes,
  parseEnvelopeObject,
  parseEnvelopeText,
  parseInnerBytes,
  serializeEnvelope,
  serializeInnerMessage,
  validateInnerMessage,
  validateKid,
  validateRecipientHandle,
  open,
  seal,
  type InnerMessage,
  type OuterEnvelope,
} from './envelope.js'

const MAX_COUNTER = (1n << 64n) - 1n

export type NonceSequenceOptions = {
  prefix?: Uint8Array
  startCounter?: bigint
  framesEmitted?: number
}

export class NonceSequence {
  private readonly prefix: Buffer
  private counter: bigint
  private frames = 0

  constructor(opts: NonceSequenceOptions = {}) {
    if (opts.prefix !== undefined) {
      if (!(opts.prefix instanceof Uint8Array) || opts.prefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new E2EError('nonce_invalid', { field: 'noncePrefix', rule: 'length' })
      }
      this.prefix = Buffer.from(opts.prefix)
    } else {
      this.prefix = randomBytesBuffer(CRYPTO.NONCE_PREFIX_BYTES)
    }
    const start = opts.startCounter ?? 0n
    if (typeof start !== 'bigint' || start < 0n || start > MAX_COUNTER) {
      throw new E2EError('nonce_invalid', { field: 'startCounter', rule: 'range' })
    }
    this.counter = start
    const frames = opts.framesEmitted ?? 0
    if (!Number.isSafeInteger(frames) || frames < 0 || frames > CRYPTO.MAX_FRAMES_PER_KEY) {
      throw new E2EError('nonce_invalid', { field: 'framesEmitted', rule: 'range' })
    }
    this.frames = frames
  }

  next(): Buffer {
    if (this.frames >= CRYPTO.MAX_FRAMES_PER_KEY) {
      throw new E2EError('rekey_required', { field: 'nonce', rule: 'max_frames' })
    }
    if (this.counter > MAX_COUNTER) {
      throw new E2EError('rekey_required', { field: 'nonce', rule: 'counter_exhausted' })
    }
    const nonce = Buffer.alloc(CRYPTO.NONCE_BYTES)
    this.prefix.copy(nonce, 0)
    nonce.writeBigUInt64BE(this.counter, CRYPTO.NONCE_PREFIX_BYTES)
    this.counter += 1n
    this.frames += 1
    return nonce
  }

  get framesEmitted(): number {
    return this.frames
  }

  get nextCounter(): bigint {
    return this.counter
  }

  get prefixBytes(): Buffer {
    return Buffer.from(this.prefix)
  }
}

export class ReplayGuard {
  private lastSeq: number

  constructor(startAfter = 0) {
    if (!Number.isSafeInteger(startAfter) || startAfter < 0) {
      throw new E2EError('schema_invalid', { field: 'lastSeq', rule: 'range' })
    }
    this.lastSeq = startAfter
  }

  check(seq: number): void {
    if (
      typeof seq !== 'number'
      || !Number.isSafeInteger(seq)
      || seq < 1
      || seq > CRYPTO.MAX_FRAME_SEQ
      || seq <= this.lastSeq
    ) {
      throw new E2EError('seq_replayed', { field: 'seq', rule: 'strictly_increasing' })
    }
  }

  commit(seq: number): void {
    this.check(seq)
    this.lastSeq = seq
  }

  get lastAccepted(): number {
    return this.lastSeq
  }

  reset(): void {
    this.lastSeq = 0
  }
}

export type SessionChannelOptions = {
  sendKey: Uint8Array
  recvKey: Uint8Array
  sendKid: string
  recvKid: string
  sendNoncePrefix?: Uint8Array
  createdAt?: number
  now?: () => number
}

export type OpenOptions = {
  expectedTo?: string
}

export type SealedFrame = {
  envelope: OuterEnvelope
  wire: string
}

/**
 * One connection's bidirectional channel. The host uses sendKey=responseKey,
 * recvKey=requestKey; the device uses the reverse.
 */
export class SessionChannel {
  private readonly sendKey: Buffer
  private readonly recvKey: Buffer
  private readonly sendKid: string
  private readonly recvKid: string
  private readonly nonceSeq: NonceSequence
  private readonly recvGuard = new ReplayGuard()
  private readonly createdAt: number
  private readonly now: () => number
  private sendSeq: number = CRYPTO.SEQ_START
  private sentFrames = 0

  constructor(options: SessionChannelOptions) {
    this.sendKey = Buffer.from(options.sendKey)
    this.recvKey = Buffer.from(options.recvKey)
    if (this.sendKey.length !== CRYPTO.KEY_BYTES || this.recvKey.length !== CRYPTO.KEY_BYTES) {
      throw new E2EError('key_invalid', { field: 'key', rule: 'aes256_length' })
    }
    this.sendKid = validateKid(options.sendKid, 'sendKid')
    this.recvKid = validateKid(options.recvKid, 'recvKid')
    this.nonceSeq = new NonceSequence(
      options.sendNoncePrefix === undefined ? {} : { prefix: options.sendNoncePrefix },
    )
    this.now = options.now ?? Date.now
    this.createdAt = options.createdAt ?? this.now()
    if (!Number.isFinite(this.createdAt)) {
      throw new E2EError('schema_invalid', { field: 'createdAt', rule: 'number' })
    }
  }

  get sentFrameCount(): number {
    return this.sentFrames
  }

  get lastAcceptedSeq(): number {
    return this.recvGuard.lastAccepted
  }

  get sendKID(): string {
    return this.sendKid
  }

  get recvKID(): string {
    return this.recvKid
  }

  get createdTime(): number {
    return this.createdAt
  }

  /** True once this channel must not send another frame (age or frame budget). */
  isRekeyRequired(at: number = this.now()): boolean {
    return this.nonceSeq.framesEmitted >= CRYPTO.MAX_FRAMES_PER_KEY
      || this.sentFrames >= CRYPTO.MAX_FRAMES_PER_KEY
      || at - this.createdAt >= CRYPTO.REKEY_MAX_AGE_MS
  }

  private assertFresh(): void {
    if (
      this.nonceSeq.framesEmitted >= CRYPTO.MAX_FRAMES_PER_KEY
      || this.sentFrames >= CRYPTO.MAX_FRAMES_PER_KEY
    ) {
      throw new E2EError('rekey_required', { field: 'session', rule: 'max_frames' })
    }
    if (this.now() - this.createdAt >= CRYPTO.REKEY_MAX_AGE_MS) {
      throw new E2EError('rekey_required', { field: 'session', rule: 'max_age' })
    }
  }

  encryptInner(inner: unknown, to: string): SealedFrame {
    this.assertFresh()
    const recipient = validateRecipientHandle(to, 'to')
    const serialized = serializeInnerMessage(inner)
    if (this.sendSeq > CRYPTO.MAX_FRAME_SEQ) {
      throw new E2EError('rekey_required', { field: 'seq', rule: 'exhausted' })
    }
    const seq = this.sendSeq
    const nonce = this.nonceSeq.next()
    const n = b64urlEncode(nonce)
    const aad = buildAadBytes({ to: recipient, seq, kid: this.sendKid, n })
    const ct = seal(serialized.bytes, { key: this.sendKey, nonce, aad })
    const envelope: OuterEnvelope = {
      v: 1,
      t: 'e2e',
      to: recipient,
      seq,
      kid: this.sendKid,
      n,
      ct: b64urlEncode(ct),
    }
    const wire = serializeEnvelope(envelope)
    if (utf8ByteLength(wire, 'envelope') > LIMITS.MAX_WSS_FRAME_BYTES) {
      throw new E2EError('limit_exceeded', { field: 'envelope', rule: 'max_wss_frame' })
    }
    this.sendSeq = seq + 1
    this.sentFrames += 1
    return { envelope, wire }
  }

  decryptWire(wire: string | Uint8Array, opts: OpenOptions = {}): InnerMessage {
    const envelope = typeof wire === 'string' ? parseEnvelopeText(wire) : parseEnvelopeBytes(wire)
    return this.decryptEnvelope(envelope, opts)
  }

  /** Validate kid/to/seq, decrypt, validate inner schema, then commit seq. */
  decryptEnvelope(value: unknown, opts: OpenOptions = {}): InnerMessage {
    const env = parseEnvelopeObject(value)
    if (env.kid !== this.recvKid) {
      throw new E2EError('kid_mismatch', { field: 'envelope.kid', rule: 'expected_kid' })
    }
    if (opts.expectedTo !== undefined && env.to !== opts.expectedTo) {
      throw new E2EError('recipient_mismatch', { field: 'envelope.to', rule: 'expected_to' })
    }
    this.recvGuard.check(env.seq)
    const nonce = b64urlDecode(env.n, { bytes: CRYPTO.NONCE_BYTES, field: 'envelope.n' })
    const ct = b64urlDecode(env.ct, { field: 'envelope.ct' })
    if (ct.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES + CRYPTO.GCM_TAG_BYTES) {
      throw new E2EError('limit_exceeded', { field: 'envelope.ct', rule: 'max_plaintext_json' })
    }
    const aad = buildAadBytes(env)
    const plaintext = open(ct, { key: this.recvKey, nonce, aad })
    if (plaintext.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES) {
      throw new E2EError('limit_exceeded', { field: 'inner', rule: 'max_plaintext_json' })
    }
    const inner = parseInnerBytes(plaintext)
    // Re-validate explicitly so a future parse shortcut cannot skip schema checks.
    validateInnerMessage(inner)
    this.recvGuard.commit(env.seq)
    return inner
  }
}

export type ChannelCreateOptions = {
  sendNoncePrefix?: Uint8Array
  createdAt?: number
  now?: () => number
}

export function createHostChannel(material: ConnectionKeyMaterial, opts: ChannelCreateOptions = {}): SessionChannel {
  if (material.role !== 'host') {
    throw new E2EError('key_invalid', { field: 'role', rule: 'channel_role' })
  }
  return new SessionChannel({
    sendKey: material.responseKey,
    recvKey: material.requestKey,
    sendKid: material.kid,
    recvKid: material.kid,
    ...opts,
  })
}

export function createDeviceChannel(material: ConnectionKeyMaterial, opts: ChannelCreateOptions = {}): SessionChannel {
  if (material.role !== 'device') {
    throw new E2EError('key_invalid', { field: 'role', rule: 'channel_role' })
  }
  return new SessionChannel({
    sendKey: material.requestKey,
    recvKey: material.responseKey,
    sendKid: material.kid,
    recvKid: material.kid,
    ...opts,
  })
}

/**
 * Inner message-id dedupe (protocol §4.4: keep processed msgIds for 10 minutes).
 * A fresh encrypted request with a re-used inner id is treated as a replay.
 */
export class ProcessedMessageGuard {
  private readonly entries = new Map<string, number>()
  private readonly ttlMs: number
  private readonly maxEntries: number
  private readonly now: () => number

  constructor(options: { ttlMs?: number; maxEntries?: number; now?: () => number } = {}) {
    this.ttlMs = options.ttlMs ?? 10 * 60 * 1000
    this.maxEntries = options.maxEntries ?? 10_000
    this.now = options.now ?? Date.now
  }

  /** Returns true when the id is new and now remembered; false for a replay. */
  checkAndRemember(deviceId: string, innerId: string): boolean {
    const at = this.now()
    this.prune(at)
    const key = `${deviceId}\u0000${innerId}`
    if (this.entries.has(key)) return false
    this.entries.set(key, at + this.ttlMs)
    if (this.entries.size > this.maxEntries) {
      const oldest = this.entries.keys().next()
      if (oldest.done !== true) this.entries.delete(oldest.value)
    }
    return true
  }

  prune(at: number = this.now()): void {
    for (const [key, expiresAt] of this.entries) {
      if (expiresAt <= at) this.entries.delete(key)
    }
  }

  clear(): void {
    this.entries.clear()
  }

  get size(): number {
    return this.entries.size
  }
}
