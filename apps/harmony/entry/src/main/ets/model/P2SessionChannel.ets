/**
 * Dual-codec session channel for one connection (P2 additive; default OFF).
 *
 * The outer envelope (kid / to / seq / nonce / AAD / AES-GCM / replay guard / rekey age and frame checks
 * / plaintext and envelope size limits) is identical to the legacy SessionChannel; only the inner
 * serialization/validation is dispatched:
 *  - legacy inner (kind in req/res/evt): serialization/validation delegated verbatim to the legacy path
 *    (send: serializeInnerMessage only, exactly like the legacy channel; receive: validateInnerMessage);
 *  - P2 inner (string t): validateOutbound / validateInbound via P2InnerCodec;
 *  - both discriminator families or neither: schema_invalid, the sequence is not committed.
 *
 * One connection holds exactly one channel instance; callers must never create a second channel over
 * the same keys or switch channels mid-connection.
 */
import { AppError } from '../common/Errors';
import { Limits } from '../common/Limits';
import {
  ConnectionKeyMaterial,
  CryptoPrimitives,
  InnerMessage,
  NonceSequence,
  OuterEnvelope,
  ReplayGuard,
  SealedFrame,
  base64Decode,
  base64UrlEncode,
  buildAadString,
  isKid,
  isRecipientHandle,
  parseEnvelopeText,
  serializeEnvelope,
  serializeInnerMessage,
  utf8ByteLength,
  utf8Decode,
  utf8Encode,
  validateInnerMessage,
  validateOuterEnvelope
} from './Protocol';
import { E2eeOuterFrame, SessionInnerMessage } from './ClientSessionStream';
import { P2InnerCodec } from './P2InnerCodec';

export interface P2SessionChannelOptions {
  sendKey: Uint8Array;
  recvKey: Uint8Array;
  sendKid: string;
  recvKid: string;
  sendNoncePrefix?: Uint8Array;
  createdAt?: number;
  now?: () => number;
}

export interface DecodedInner {
  /** 'legacy' | 'p2' */
  family: string;
  legacy?: InnerMessage;
  p2?: SessionInnerMessage;
}

export class P2SessionChannel {
  private readonly crypto: CryptoPrimitives;
  private readonly sendKey: Uint8Array;
  private readonly recvKey: Uint8Array;
  private readonly sendKid: string;
  private readonly recvKid: string;
  private readonly nonceSeq: NonceSequence;
  private readonly recvGuard: ReplayGuard = new ReplayGuard();
  private readonly createdAt: number;
  private readonly now: () => number;
  private sendSeq: number = Limits.SEQ_START;
  private sentFrames: number = 0;
  /** Send queue: seq allocation and wire order are strictly serial for legacy and P2 frames alike. */
  private sendQueue: Promise<void> = Promise.resolve();

  constructor(crypto: CryptoPrimitives, options: P2SessionChannelOptions) {
    if (options.sendKey.length !== Limits.KEY_BYTES || options.recvKey.length !== Limits.KEY_BYTES) {
      throw new AppError('key_invalid', 'aes256_length');
    }
    if (!isKid(options.sendKid) || !isKid(options.recvKid)) {
      throw new AppError('schema_invalid', 'kid');
    }
    this.crypto = crypto;
    this.sendKey = options.sendKey;
    this.recvKey = options.recvKey;
    this.sendKid = options.sendKid;
    this.recvKid = options.recvKid;
    this.nonceSeq = new NonceSequence(crypto, options.sendNoncePrefix);
    this.now = options.now !== undefined ? options.now : () => Date.now();
    this.createdAt = options.createdAt !== undefined ? options.createdAt : this.now();
    if (!Number.isFinite(this.createdAt)) {
      throw new AppError('schema_invalid', 'createdAt');
    }
  }

  get sentFrameCount(): number { return this.sentFrames; }
  get lastAcceptedSeq(): number { return this.recvGuard.lastAccepted; }

  private assertFresh(): void {
    if (this.nonceSeq.framesEmitted >= Limits.MAX_FRAMES_PER_KEY || this.sentFrames >= Limits.MAX_FRAMES_PER_KEY) {
      throw new AppError('rekey_required', 'session max_frames');
    }
    if (this.now() - this.createdAt >= Limits.REKEY_MAX_AGE_MS) {
      throw new AppError('rekey_required', 'session max_age');
    }
  }

  /**
   * Legacy inner outbound. Byte-for-byte equivalent to the legacy SessionChannel.encryptInner,
   * including its validation boundary: only serializeInnerMessage is applied (size limit + JSON
   * stringify); validateInnerMessage is a receive-side check and is NOT added here.
   */
  async encryptLegacy(inner: InnerMessage, to: string): Promise<SealedFrame> {
    const previous: Promise<void> = this.sendQueue;
    let release: () => void = () => {};
    this.sendQueue = new Promise<void>((resolve: () => void) => { release = resolve; });
    await previous;
    try {
      return await this.sealSerial((): string => serializeInnerMessage(inner), to);
    } finally {
      release();
    }
  }

  /** P2 inner outbound: minimal frozen shape is validated before the outer path (no seq consumed on error). */
  async encryptP2(inner: SessionInnerMessage, to: string): Promise<SealedFrame> {
    const normalized: SessionInnerMessage = P2InnerCodec.validateOutbound(inner);
    const json: string = JSON.stringify(normalized);
    if (utf8ByteLength(json) > Limits.MAX_PLAINTEXT_JSON_BYTES) {
      throw new AppError('too_large', 'The payload is too large.');
    }
    const previous: Promise<void> = this.sendQueue;
    let release: () => void = () => {};
    this.sendQueue = new Promise<void>((resolve: () => void) => { release = resolve; });
    await previous;
    try {
      return await this.sealSerial((): string => json, to);
    } finally {
      release();
    }
  }

  private async sealSerial(buildJson: () => string, to: string): Promise<SealedFrame> {
    this.assertFresh();
    if (!isRecipientHandle(to)) {
      throw new AppError('schema_invalid', 'to');
    }
    const json: string = buildJson();
    const plaintext: Uint8Array = utf8Encode(json);
    if (this.sendSeq > Limits.MAX_FRAME_SEQ) {
      throw new AppError('rekey_required', 'seq exhausted');
    }
    const seq: number = this.sendSeq;
    const nonce: Uint8Array = this.nonceSeq.next();
    const n: string = base64UrlEncode(nonce);
    const aad: Uint8Array = utf8Encode(buildAadString(to, seq, this.sendKid, n));
    const ct: Uint8Array = await this.crypto.aesGcmSeal(this.sendKey, nonce, aad, plaintext);
    const envelope: OuterEnvelope = {
      v: 1, t: 'e2e', to: to, seq: seq, kid: this.sendKid, n: n, ct: base64UrlEncode(ct)
    };
    validateOuterEnvelope(envelope);
    const wire: string = serializeEnvelope(envelope);
    this.sendSeq = seq + 1;
    this.sentFrames += 1;
    return { envelope: envelope, wire: wire };
  }

  async decryptEnvelope(env: OuterEnvelope, expectedTo?: string): Promise<DecodedInner> {
    validateOuterEnvelope(env);
    if (env.kid !== this.recvKid) {
      throw new AppError('kid_mismatch', 'kid expected_kid');
    }
    if (expectedTo !== undefined && env.to !== expectedTo) {
      throw new AppError('recipient_mismatch', 'to expected_to');
    }
    this.recvGuard.check(env.seq);
    const nonce: Uint8Array = base64Decode(env.n, true);
    const ct: Uint8Array = base64Decode(env.ct, true);
    if (ct.length > Limits.MAX_PLAINTEXT_JSON_BYTES + Limits.GCM_TAG_BYTES) {
      throw new AppError('too_large', 'The payload is too large.');
    }
    const aad: Uint8Array = utf8Encode(buildAadString(env.to, env.seq, env.kid, env.n));
    const plaintext: Uint8Array = await this.crypto.aesGcmOpen(this.recvKey, nonce, aad, ct);
    if (plaintext.length > Limits.MAX_PLAINTEXT_JSON_BYTES) {
      throw new AppError('too_large', 'The payload is too large.');
    }
    let raw: Object;
    try {
      raw = JSON.parse(utf8Decode(plaintext)) as Object;
    } catch (e) {
      throw new AppError('schema_invalid', 'inner_json');
    }
    if (raw === null || raw === undefined || typeof raw !== 'object' || Array.isArray(raw)) {
      throw new AppError('schema_invalid', 'inner');
    }
    const family: string = P2InnerCodec.classify(raw);
    let decoded: DecodedInner;
    if (family === 'legacy') {
      const inner: InnerMessage = validateInnerMessage(raw as InnerMessage);
      decoded = { family: 'legacy', legacy: inner };
    } else {
      const p2: SessionInnerMessage = raw as SessionInnerMessage;
      // A dual-codec channel may be the receiving side of either direction: outbound-family shapes are
      // validated with the outbound rules, inbound-family shapes with the global inbound caps. The
      // capability-scoped limits are enforced again by the coordinator before the state machine consumes it.
      const t: Object = p2.t as Object;
      const type: string = typeof t === 'string' ? t : '';
      if (P2InnerCodec.isOutboundType(type)) {
        P2InnerCodec.validateOutbound(p2);
      } else {
        P2InnerCodec.validateInbound(p2 as Object, P2InnerCodec.MAX_BATCH_EVENTS, P2InnerCodec.MAX_BATCH_BYTES);
      }
      decoded = { family: 'p2', p2: p2 };
    }
    this.recvGuard.commit(env.seq);
    return decoded;
  }

  async decryptWire(text: string, expectedTo?: string): Promise<DecodedInner> {
    return this.decryptEnvelope(parseEnvelopeText(text), expectedTo);
  }

  /** P2-family frame already addressed to this channel: returns the inner for family 'p2', null for legacy. */
  async openP2(frame: E2eeOuterFrame, expectedTo: string): Promise<SessionInnerMessage | null> {
    // Explicit one-to-one envelope conversion (ArkTS: E2eeOuterFrame and OuterEnvelope are distinct nominal types).
    const env: OuterEnvelope = {
      v: frame.v, t: frame.t, to: frame.to, seq: frame.seq, kid: frame.kid, n: frame.n, ct: frame.ct
    };
    const decoded: DecodedInner = await this.decryptEnvelope(env, expectedTo);
    if (decoded.family === 'p2' && decoded.p2 !== undefined) {
      return decoded.p2;
    }
    return null;
  }

  async sealP2(inner: SessionInnerMessage, to: string): Promise<E2eeOuterFrame> {
    const sealed: SealedFrame = await this.encryptP2(inner, to);
    return sealed.envelope;
  }
}

export function createP2DeviceChannel(crypto: CryptoPrimitives, material: ConnectionKeyMaterial,
  prefix?: Uint8Array, createdAt?: number, now?: () => number): P2SessionChannel {
  if (material.role !== 'device') {
    throw new AppError('key_invalid', 'channel_role');
  }
  const opts: P2SessionChannelOptions = {
    sendKey: material.requestKey,
    recvKey: material.responseKey,
    sendKid: material.kid,
    recvKid: material.kid
  };
  if (prefix !== undefined) { opts.sendNoncePrefix = prefix; }
  if (createdAt !== undefined) { opts.createdAt = createdAt; }
  if (now !== undefined) { opts.now = now; }
  return new P2SessionChannel(crypto, opts);
}
