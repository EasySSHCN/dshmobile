import { createCipheriv, createDecipheriv } from "node:crypto";
import { CRYPTO, LIMITS } from "./constants.js";
import {
  b64urlDecode,
  b64urlEncode,
  parseJsonBytes,
  randomBytesBuffer,
  utf8ByteLength,
} from "./encoding.js";
import {
  buildAadBytes,
  parseEnvelopeBytes,
  parseEnvelopeText,
  serializeEnvelope,
  serializeInnerMessage,
} from "./envelope.js";
import { ProtocolError } from "./errors.js";
import type { ConnectionKeyMaterial } from "./keys.js";
import {
  validateInnerMessage,
  validateKid,
  validateOuterEnvelope,
  validateRecipientHandle,
} from "./schema.js";
import type { InnerMessage, OuterEnvelope } from "./types.js";

export type AeadParams = {
  key: Uint8Array;
  nonce: Uint8Array;
  aad: Uint8Array;
};

function assertKey(key: Uint8Array): void {
  if (!(key instanceof Uint8Array) || key.length !== CRYPTO.KEY_BYTES) {
    throw new ProtocolError("key_invalid", { field: "key", rule: "aes256_length" });
  }
}

function assertNonce(nonce: Uint8Array): void {
  if (!(nonce instanceof Uint8Array) || nonce.length !== CRYPTO.NONCE_BYTES) {
    throw new ProtocolError("nonce_invalid", { field: "nonce", rule: "length" });
  }
}

function assertAad(aad: Uint8Array): void {
  if (!(aad instanceof Uint8Array)) {
    throw new ProtocolError("schema_invalid", { field: "aad", rule: "type_bytes" });
  }
}

/**
 * AES-256-GCM 加密：返回 `ciphertext || tag(16B)`。
 * nonce 12B / key 32B / AAD 为原始字节；不自行实现任何密码原语。
 */
export function seal(plaintext: Uint8Array, params: AeadParams): Buffer {
  if (!(plaintext instanceof Uint8Array)) {
    throw new ProtocolError("schema_invalid", { field: "plaintext", rule: "type_bytes" });
  }
  assertKey(params.key);
  assertNonce(params.nonce);
  assertAad(params.aad);
  try {
    const cipher = createCipheriv("aes-256-gcm", Buffer.from(params.key), Buffer.from(params.nonce), {
      authTagLength: CRYPTO.GCM_TAG_BYTES,
    });
    cipher.setAAD(Buffer.from(params.aad));
    const body = Buffer.concat([cipher.update(Buffer.from(plaintext)), cipher.final()]);
    return Buffer.concat([body, cipher.getAuthTag()]);
  } catch {
    throw new ProtocolError("key_invalid", { field: "seal", rule: "aes_gcm" });
  }
}

/** AES-256-GCM 解密；任何认证失败统一抛 `aead_auth_failed`（不泄露细节）。 */
export function open(ciphertext: Uint8Array, params: AeadParams): Buffer {
  if (!(ciphertext instanceof Uint8Array)) {
    throw new ProtocolError("aead_auth_failed", { field: "ciphertext", rule: "type_bytes" });
  }
  assertKey(params.key);
  assertNonce(params.nonce);
  assertAad(params.aad);
  if (ciphertext.length < CRYPTO.GCM_TAG_BYTES) {
    throw new ProtocolError("aead_auth_failed", { field: "ciphertext", rule: "short" });
  }
  const data = Buffer.from(ciphertext);
  const body = data.subarray(0, data.length - CRYPTO.GCM_TAG_BYTES);
  const tag = data.subarray(data.length - CRYPTO.GCM_TAG_BYTES);
  try {
    const decipher = createDecipheriv(
      "aes-256-gcm",
      Buffer.from(params.key),
      Buffer.from(params.nonce),
      { authTagLength: CRYPTO.GCM_TAG_BYTES },
    );
    decipher.setAAD(Buffer.from(params.aad));
    decipher.setAuthTag(tag);
    return Buffer.concat([decipher.update(body), decipher.final()]);
  } catch {
    throw new ProtocolError("aead_auth_failed", { field: "ciphertext", rule: "auth" });
  }
}

const MAX_COUNTER = (1n << 64n) - 1n;

export type NonceSequenceOptions = {
  /** 4 字节随机前缀；缺省用 CSPRNG。 */
  prefix?: Uint8Array;
  /** 8 字节大端计数器起始值（默认 0）。 */
  startCounter?: bigint;
  /** 已发送帧数（默认 0；便于恢复状态与测试帧上限）。 */
  framesEmitted?: number;
};

/**
 * 96 位 nonce = 4 字节前缀 + 8 字节大端计数器。
 * 每方向每密钥独立；计数器从 0 开始，每次 next() 后 +1。
 * 达到 2^31 帧或计数器耗尽时抛 `rekey_required`。
 */
export class NonceSequence {
  private readonly prefix: Buffer;
  private counter: bigint;
  private frames = 0;

  constructor(opts: NonceSequenceOptions = {}) {
    if (opts.prefix !== undefined) {
      if (!(opts.prefix instanceof Uint8Array) || opts.prefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new ProtocolError("nonce_invalid", { field: "noncePrefix", rule: "length" });
      }
      this.prefix = Buffer.from(opts.prefix);
    } else {
      this.prefix = randomBytesBuffer(CRYPTO.NONCE_PREFIX_BYTES);
    }
    const start = opts.startCounter ?? 0n;
    if (typeof start !== "bigint" || start < 0n || start > MAX_COUNTER) {
      throw new ProtocolError("nonce_invalid", { field: "startCounter", rule: "range" });
    }
    this.counter = start;
    const frames = opts.framesEmitted ?? 0;
    if (!Number.isSafeInteger(frames) || frames < 0 || frames > CRYPTO.MAX_FRAMES_PER_KEY) {
      throw new ProtocolError("nonce_invalid", { field: "framesEmitted", rule: "range" });
    }
    this.frames = frames;
  }

  next(): Buffer {
    if (this.frames >= CRYPTO.MAX_FRAMES_PER_KEY) {
      throw new ProtocolError("rekey_required", { field: "nonce", rule: "max_frames" });
    }
    if (this.counter > MAX_COUNTER) {
      throw new ProtocolError("rekey_required", { field: "nonce", rule: "counter_exhausted" });
    }
    const nonce = Buffer.alloc(CRYPTO.NONCE_BYTES);
    this.prefix.copy(nonce, 0);
    nonce.writeBigUInt64BE(this.counter, CRYPTO.NONCE_PREFIX_BYTES);
    this.counter += 1n;
    this.frames += 1;
    return nonce;
  }

  get framesEmitted(): number {
    return this.frames;
  }

  get nextCounter(): bigint {
    return this.counter;
  }

  get prefixBytes(): Buffer {
    return Buffer.from(this.prefix);
  }
}

/** 每方向独立的严格递增序号校验（§4.4）。 */
export class ReplayGuard {
  private lastSeq: number;

  constructor(startAfter = 0) {
    if (!Number.isSafeInteger(startAfter) || startAfter < 0) {
      throw new ProtocolError("schema_invalid", { field: "lastSeq", rule: "range" });
    }
    this.lastSeq = startAfter;
  }

  check(seq: number): void {
    if (
      typeof seq !== "number"
      || !Number.isSafeInteger(seq)
      || seq < 1
      || seq > CRYPTO.MAX_FRAME_SEQ
      || seq <= this.lastSeq
    ) {
      throw new ProtocolError("seq_replayed", { field: "seq", rule: "strictly_increasing" });
    }
  }

  /** 仅在认证与内层校验都通过后提交序号。 */
  commit(seq: number): void {
    this.check(seq);
    this.lastSeq = seq;
  }

  get lastAccepted(): number {
    return this.lastSeq;
  }

  reset(): void {
    this.lastSeq = 0;
  }
}

export type SessionChannelOptions = {
  sendKey: Uint8Array;
  recvKey: Uint8Array;
  sendKid: string;
  recvKid: string;
  sendNoncePrefix?: Uint8Array;
  createdAt?: number;
  now?: () => number;
};

export type OpenOptions = {
  expectedTo?: string;
};

export type SealedFrame = {
  envelope: OuterEnvelope;
  wire: string;
};

/**
 * 单向发送/接收通道：方向由其 sendKey/recvKey 决定。
 * 设备侧：sendKey=requestKey，recvKey=responseKey；主机侧相反。
 */
export class SessionChannel {
  private readonly sendKey: Buffer;
  private readonly recvKey: Buffer;
  private readonly sendKid: string;
  private readonly recvKid: string;
  private readonly nonceSeq: NonceSequence;
  private readonly recvGuard = new ReplayGuard();
  private readonly createdAt: number;
  private readonly now: () => number;
  private sendSeq: number = CRYPTO.SEQ_START;
  private sentFrames = 0;

  constructor(options: SessionChannelOptions) {
    assertKey(options.sendKey);
    assertKey(options.recvKey);
    this.sendKey = Buffer.from(options.sendKey);
    this.recvKey = Buffer.from(options.recvKey);
    this.sendKid = validateKid(options.sendKid, "sendKid");
    this.recvKid = validateKid(options.recvKid, "recvKid");
    this.nonceSeq = new NonceSequence(
      options.sendNoncePrefix === undefined ? {} : { prefix: options.sendNoncePrefix },
    );
    this.now = options.now ?? Date.now;
    this.createdAt = options.createdAt ?? this.now();
    if (!Number.isFinite(this.createdAt)) {
      throw new ProtocolError("schema_invalid", { field: "createdAt", rule: "number" });
    }
  }

  get sentFrameCount(): number {
    return this.sentFrames;
  }

  get lastAcceptedSeq(): number {
    return this.recvGuard.lastAccepted;
  }

  private assertFresh(): void {
    if (
      this.nonceSeq.framesEmitted >= CRYPTO.MAX_FRAMES_PER_KEY
      || this.sentFrames >= CRYPTO.MAX_FRAMES_PER_KEY
    ) {
      throw new ProtocolError("rekey_required", { field: "session", rule: "max_frames" });
    }
    if (this.now() - this.createdAt >= CRYPTO.REKEY_MAX_AGE_MS) {
      throw new ProtocolError("rekey_required", { field: "session", rule: "max_age" });
    }
  }

  /** 加密一条内层消息为外层信封。 */
  encryptInner(inner: unknown, to: string): SealedFrame {
    this.assertFresh();
    const recipient = validateRecipientHandle(to, "to");
    const serialized = serializeInnerMessage(inner);
    if (this.sendSeq > CRYPTO.MAX_FRAME_SEQ) {
      throw new ProtocolError("rekey_required", { field: "seq", rule: "exhausted" });
    }
    const seq = this.sendSeq;
    const nonce = this.nonceSeq.next();
    const n = b64urlEncode(nonce);
    const aad = buildAadBytes({ to: recipient, seq, kid: this.sendKid, n });
    const ct = seal(serialized.bytes, { key: this.sendKey, nonce, aad });
    const envelope = validateOuterEnvelope({
      v: 1,
      t: "e2e",
      to: recipient,
      seq,
      kid: this.sendKid,
      n,
      ct: b64urlEncode(ct),
    });
    const wire = serializeEnvelope(envelope);
    if (utf8ByteLength(wire, "envelope") > LIMITS.MAX_WSS_FRAME_BYTES) {
      throw new ProtocolError("limit_exceeded", { field: "envelope", rule: "max_wss_frame" });
    }
    this.sendSeq = seq + 1;
    this.sentFrames += 1;
    return { envelope, wire };
  }

  /** 解析并解密线缆帧（JSON 文本或 UTF-8 字节）。 */
  decryptWire(wire: string | Uint8Array, opts: OpenOptions = {}): InnerMessage {
    const envelope = typeof wire === "string" ? parseEnvelopeText(wire) : parseEnvelopeBytes(wire);
    return this.decryptEnvelope(envelope, opts);
  }

  /** 解密已解析的外层信封；校验 kid、to、seq，认证通过后才提交 seq。 */
  decryptEnvelope(value: unknown, opts: OpenOptions = {}): InnerMessage {
    const env = validateOuterEnvelope(value);
    if (env.kid !== this.recvKid) {
      throw new ProtocolError("kid_mismatch", { field: "envelope.kid", rule: "expected_kid" });
    }
    if (opts.expectedTo !== undefined && env.to !== opts.expectedTo) {
      throw new ProtocolError("recipient_mismatch", { field: "envelope.to", rule: "expected_to" });
    }
    this.recvGuard.check(env.seq);
    const nonce = b64urlDecode(env.n, { bytes: CRYPTO.NONCE_BYTES, field: "envelope.n" });
    const ct = b64urlDecode(env.ct, { field: "envelope.ct" });
    if (ct.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES + CRYPTO.GCM_TAG_BYTES) {
      throw new ProtocolError("limit_exceeded", { field: "envelope.ct", rule: "max_plaintext_json" });
    }
    const aad = buildAadBytes(env);
    const plaintext = open(ct, { key: this.recvKey, nonce, aad });
    if (plaintext.length > LIMITS.MAX_PLAINTEXT_JSON_BYTES) {
      throw new ProtocolError("limit_exceeded", { field: "inner", rule: "max_plaintext_json" });
    }
    const inner = validateInnerMessage(
      parseJsonBytes(plaintext, LIMITS.MAX_PLAINTEXT_JSON_BYTES, "inner"),
    );
    this.recvGuard.commit(env.seq);
    return inner;
  }
}

export type ChannelCreateOptions = {
  sendNoncePrefix?: Uint8Array;
  createdAt?: number;
  now?: () => number;
};

export function createDeviceChannel(
  material: ConnectionKeyMaterial,
  opts: ChannelCreateOptions = {},
): SessionChannel {
  if (material.role !== "device") {
    throw new ProtocolError("key_invalid", { field: "role", rule: "channel_role" });
  }
  return new SessionChannel({
    sendKey: material.requestKey,
    recvKey: material.responseKey,
    sendKid: material.kid,
    recvKid: material.kid,
    ...opts,
  });
}

export function createHostChannel(
  material: ConnectionKeyMaterial,
  opts: ChannelCreateOptions = {},
): SessionChannel {
  if (material.role !== "host") {
    throw new ProtocolError("key_invalid", { field: "role", rule: "channel_role" });
  }
  return new SessionChannel({
    sendKey: material.responseKey,
    recvKey: material.requestKey,
    sendKid: material.kid,
    recvKid: material.kid,
    ...opts,
  });
}
