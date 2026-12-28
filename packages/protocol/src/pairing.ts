import { createHash, randomInt, scryptSync } from "node:crypto";
import { p256 } from "@cipherman/pake-js/spake2plus";
import {
  ALG_SUITE,
  CRYPTO,
  KDF_INFO,
  LIMITS,
  PAKE,
  PAKE_SUITE,
  type Suite,
} from "./constants.js";
import {
  b64urlDecode,
  b64urlEncode,
  concatBytes,
  constantTimeEqual,
  parseJsonText,
  randomBytesBuffer,
  randomId,
  utf8Encode,
} from "./encoding.js";
import { ProtocolError } from "./errors.js";
import {
  createDeviceChannel,
  createHostChannel,
  SessionChannel,
} from "./aead.js";
import {
  computeProof,
  deriveConnectionKeys,
  encodeTranscript,
  generateX25519KeyPair,
  hashRelayToken,
  hkdfSha256,
  hmacSha256,
  hostFingerprintFromPublicKey,
  verifyProof,
  verifyRelayToken,
  x25519PublicFromPrivate,
  type ConnectionKeyMaterial,
  type RawKeyPair,
} from "./keys.js";
import {
  expectDeviceName,
  expectEnum,
  expectId,
  expectInteger,
  expectKeys,
  expectLiteral,
  expectObject,
  expectString,
  normalizePakeCode,
  validateInnerMessage,
  validateKid,
  validatePairPakeConfirm,
  validatePairPakeError,
  validatePairPakeStart,
  validatePairPakeVerify,
  validatePairingPayload,
  validatePakeQrPayloadV2,
  validateQrPayload,
} from "./schema.js";
import type {
  HsDeviceHello,
  HsHostFinish,
  HsHostHello,
  InnerMessage,
  OuterEnvelope,
  PairCancel,
  PairConfirmPolicy,
  PairConfirmStatus,
  PairConfirmStatusState,
  PairDeviceConfirm,
  PairDeviceHello,
  PairHostHello,
  PairPoll,
  PairPakeConfirm,
  PairPakeError,
  PairPakeStart,
  PairPakeVerify,
  PairingPayload,
  PakeParams,
  PakeQrPayloadV2,
  QrPayload,
  QrPayloadAny,
} from "./types.js";

// ---------------------------------------------------------------------------
// 身份与设备注册表
// ---------------------------------------------------------------------------

export type HostIdentity = {
  keyPair: RawKeyPair;
  hostStaticPub: string;
  hostFingerprint: string;
};

export function hostIdentityFromKeyPair(keyPair: RawKeyPair): HostIdentity {
  const pair = assertKeyPair(keyPair, "host.keyPair");
  return {
    keyPair: pair,
    hostStaticPub: b64urlEncode(pair.publicKey),
    hostFingerprint: hostFingerprintFromPublicKey(pair.publicKey),
  };
}

export function createHostIdentity(): HostIdentity {
  return hostIdentityFromKeyPair(generateX25519KeyPair());
}

export type DeviceIdentity = {
  name: string;
  keyPair: RawKeyPair;
  deviceStaticPub: string;
};

export function deviceIdentityFromKeyPair(name: string, keyPair: RawKeyPair): DeviceIdentity {
  const deviceName = expectDeviceName(name, "deviceName");
  const pair = assertKeyPair(keyPair, "device.keyPair");
  return {
    name: deviceName,
    keyPair: pair,
    deviceStaticPub: b64urlEncode(pair.publicKey),
  };
}

export function createDeviceIdentity(name: string): DeviceIdentity {
  return deviceIdentityFromKeyPair(name, generateX25519KeyPair());
}

function assertKeyPair(pair: RawKeyPair, field: string): RawKeyPair {
  if (!(pair.privateKey instanceof Uint8Array) || !(pair.publicKey instanceof Uint8Array)) {
    throw new ProtocolError("key_invalid", { field, rule: "keypair" });
  }
  const derived = x25519PublicFromPrivate(pair.privateKey);
  if (!constantTimeEqual(derived, pair.publicKey)) {
    throw new ProtocolError("key_invalid", { field, rule: "public_mismatch" });
  }
  return { privateKey: Buffer.from(pair.privateKey), publicKey: Buffer.from(pair.publicKey) };
}

function assertKeyPairFromFactory(factory: () => RawKeyPair, field: string): RawKeyPair {
  return assertKeyPair(factory(), field);
}

function nonceFromFactory(factory: () => Uint8Array, bytes: number, field: string): Buffer {
  const value = factory();
  if (!(value instanceof Uint8Array) || value.length !== bytes) {
    throw new ProtocolError("nonce_invalid", { field, rule: "length" });
  }
  return Buffer.from(value);
}

export type DeviceStatus = "active" | "revoked";

export type DeviceRecord = {
  deviceId: string;
  deviceStaticPub: string;
  deviceName: string;
  relayTokenHash: string;
  pairedAt: number;
  status: DeviceStatus;
};

/** 手机侧配对记录（relayToken 属敏感项，调用方必须存 HUKS / Asset Store）。 */
export type PairedDeviceRecord = {
  deviceId: string;
  deviceName: string;
  hostFingerprint: string;
  hostStaticPub: string;
  relayUrl: string;
  relayToken: string;
  relayTokenHash: string;
  pairedAt: number;
};

/** 主机侧设备注册表：只保存 relay token 哈希，不保存明文 token。 */
export class DeviceRegistry {
  private readonly records = new Map<string, DeviceRecord>();

  add(record: DeviceRecord): void {
    if (this.records.has(record.deviceId)) {
      throw new ProtocolError("device_exists", { field: "deviceId", rule: "duplicate" });
    }
    this.records.set(record.deviceId, { ...record });
  }

  get(deviceId: string): DeviceRecord | undefined {
    const record = this.records.get(deviceId);
    return record === undefined ? undefined : { ...record };
  }

  requireActive(deviceId: string): DeviceRecord {
    const record = this.records.get(deviceId);
    if (record === undefined) {
      throw new ProtocolError("device_unknown", { field: "deviceId", rule: "exists" });
    }
    if (record.status !== "active") {
      throw new ProtocolError("device_revoked", { field: "deviceId", rule: "active" });
    }
    return { ...record };
  }

  revoke(deviceId: string): boolean {
    const record = this.records.get(deviceId);
    if (record === undefined) return false;
    record.status = "revoked";
    return true;
  }

  updateDeviceName(deviceId: string, name: string): void {
    const record = this.records.get(deviceId);
    if (record === undefined) {
      throw new ProtocolError("device_unknown", { field: "deviceId", rule: "exists" });
    }
    record.deviceName = expectDeviceName(name, "deviceName");
  }

  list(): DeviceRecord[] {
    return [...this.records.values()].map((record) => ({ ...record }));
  }

  findByRelayToken(token: string): DeviceRecord | null {
    for (const record of this.records.values()) {
      if (record.status === "active" && verifyRelayToken(token, record.relayTokenHash)) {
        return { ...record };
      }
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// 二维码载荷
// ---------------------------------------------------------------------------

export function encodeQrPayload(value: unknown): string {
  const qr = validateQrPayload(value);
  const computed = hostFingerprintFromPublicKey(
    b64urlDecode(qr.hostPub, { bytes: 32, field: "qr.hostPub" }),
  );
  if (computed !== qr.hostFp) {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.hostFp", rule: "fingerprint" });
  }
  return JSON.stringify({
    v: qr.v,
    relay: qr.relay,
    pid: qr.pid,
    offer: qr.offer,
    hostPub: qr.hostPub,
    hostFp: qr.hostFp,
    exp: qr.exp,
  });
}

export function parseQrPayload(text: string, nowMs: number): QrPayload {
  const value = parseJsonText(text, LIMITS.MAX_TEXT_BYTES, "qr");
  const qr = validateQrPayload(value);
  const computed = hostFingerprintFromPublicKey(
    b64urlDecode(qr.hostPub, { bytes: 32, field: "qr.hostPub" }),
  );
  if (computed !== qr.hostFp) {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.hostFp", rule: "fingerprint" });
  }
  if (qr.exp <= Math.floor(nowMs / 1000)) {
    throw new ProtocolError("pairing_expired", { field: "qr.exp", rule: "expired" });
  }
  return qr;
}

// ---------------------------------------------------------------------------
// v2 PAKE 邀请 / SPAKE2+ P-256 辅助（双方共用，ArkTS 端逐字节对齐）
// ---------------------------------------------------------------------------

/** 密码学随机 8 位口令（均匀，00000000–99999999）。 */
export function generatePakeCode(): string {
  return String(randomInt(0, PAKE.CODE_MODULUS)).padStart(PAKE.CODE_LENGTH, "0");
}

function u32be(value: number): Buffer {
  const out = Buffer.alloc(4);
  out.writeUInt32BE(value, 0);
  return out;
}

/**
 * 口令 → MHF 输入（应用层编码，不是新原语）：
 *   "dsh-mobile/v2|pake-pw|" || u32be(len(code)) || code || u32be(len(idP)) || idP || u32be(len(idV)) || idV
 */
export function buildPakeMhfInput(code: string, idP: string, idV: string): Buffer {
  const normalized = normalizePakeCode(code, "code");
  const codeBytes = Buffer.from(normalized, "ascii");
  const idPBytes = Buffer.from(idP, "utf8");
  const idVBytes = Buffer.from(idV, "utf8");
  return Buffer.concat([
    Buffer.from(PAKE.PW_DOMAIN, "ascii"),
    u32be(codeBytes.length),
    codeBytes,
    u32be(idPBytes.length),
    idPBytes,
    u32be(idVBytes.length),
    idVBytes,
  ]);
}

/** scrypt(P, salt, N=16384, r=8, p=1, dkLen=80)。 */
export function derivePakeMhf(
  code: string,
  salt: Uint8Array,
  idP: string,
  idV: string,
): Buffer {
  if (!(salt instanceof Uint8Array) || salt.length !== PAKE.SALT_BYTES) {
    throw new ProtocolError("schema_invalid", { field: "salt", rule: "length" });
  }
  const input = buildPakeMhfInput(code, idP, idV);
  return scryptSync(input, Buffer.from(salt), PAKE.MHF_DK_LEN, {
    N: PAKE.MHF_N,
    r: PAKE.MHF_R,
    p: PAKE.MHF_P,
    maxmem: PAKE.MHF_MAXMEM,
  });
}

export type PakeScalars = {
  w0: Buffer;
  w1: Buffer;
  mhfOutput: Buffer;
  /** L = w1 * G（65B 未压缩点）；verifier 保存 (w0, L)。 */
  L: Buffer;
};

/** 口令 + 盐 → scrypt → (w0, w1, L)。调用方负责清零 w1/mhfOutput。 */
export function derivePakeVerifierMaterial(
  code: string,
  salt: Uint8Array,
  idP: string,
  idV: string,
): PakeScalars {
  const mhfOutput = derivePakeMhf(code, salt, idP, idV);
  try {
    const { w0, w1 } = p256.deriveScalars(mhfOutput);
    const L = p256.registerVerifier(w1);
    return {
      w0: Buffer.from(w0),
      w1: Buffer.from(w1),
      mhfOutput,
      L: Buffer.from(L),
    };
  } catch (error) {
    mhfOutput.fill(0);
    if (error instanceof ProtocolError) throw error;
    throw new ProtocolError("pake_failed", { field: "code", rule: "derive" });
  }
}

/**
 * PAKE context（SPAKE2+ deriveKeys 的 context 字段）：域 + 字段按 4 字节大端长度前缀串联，
 * 绑定所有公开字段，防跨 offer/主机/relay 重放与身份混淆。
 */
export function buildPakeContext(params: {
  suite: string;
  relay: string;
  pid: string;
  hostPub: string;
  hostFp: string;
  exp: number;
  pake: PakeParams;
}): Buffer {
  return encodeTranscript(PAKE.CONTEXT_DOMAIN, [
    params.suite,
    params.relay,
    params.pid,
    params.hostPub,
    params.hostFp,
    String(params.exp),
    params.pake.salt,
    params.pake.idP,
    params.pake.idV,
    PAKE.MHF_CANONICAL,
  ]);
}

/** 从邀请构造 context（ArkTS/网关一致）。 */
export function buildPakeContextFromInvite(invite: PakeQrPayloadV2): Buffer {
  return buildPakeContext({
    suite: invite.pake.suite,
    relay: invite.relay,
    pid: invite.pid,
    hostPub: invite.hostPub,
    hostFp: invite.hostFp,
    exp: invite.exp,
    pake: invite.pake,
  });
}

/** pairingSecret = HKDF-SHA256(K_shared, salt=SHA-256(context), info="dsh-mobile/v2|pairing-secret", 16)。 */
export function derivePairingSecretFromPake(kShared: Uint8Array, context: Uint8Array): Buffer {
  const salt = createHash("sha256").update(Buffer.from(context)).digest();
  return hkdfSha256(
    Buffer.from(kShared),
    salt,
    Buffer.from(PAKE.PAIRING_SECRET_INFO, "utf8"),
    PAKE.PAIRING_SECRET_BYTES,
  );
}

/** 解析 v2 邀请（严格 schema + hostFp 校验 + 过期校验）。code 若存在已归一化。 */
export function parsePakeInvite(text: string, nowMs: number): PakeQrPayloadV2 {
  const value = parseJsonText(text, LIMITS.MAX_TEXT_BYTES, "qr");
  const invite = validatePakeQrPayloadV2(value);
  const computed = hostFingerprintFromPublicKey(
    b64urlDecode(invite.hostPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: "qr.hostPub" }),
  );
  if (computed !== invite.hostFp) {
    throw new ProtocolError("pairing_bad_qr", { field: "qr.hostFp", rule: "fingerprint" });
  }
  if (invite.exp <= Math.floor(nowMs / 1000)) {
    throw new ProtocolError("pairing_expired", { field: "qr.exp", rule: "expired" });
  }
  return invite;
}

/** 按 v 分支解析 v1/v2 邀请。 */
export function parseQrPayloadAny(text: string, nowMs: number): QrPayloadAny {
  const value = parseJsonText(text, LIMITS.MAX_TEXT_BYTES, "qr");
  if (typeof value === "object" && value !== null && !Array.isArray(value)) {
    const v = (value as Record<string, unknown>).v;
    if (v === 2) return parsePakeInvite(text, nowMs);
  }
  return parseQrPayload(text, nowMs);
}

function scrubBytes(...buffers: (Uint8Array | undefined)[]): void {
  for (const buffer of buffers) {
    if (buffer instanceof Uint8Array) buffer.fill(0);
  }
}

// ---------------------------------------------------------------------------
// 配对密钥调度
// ---------------------------------------------------------------------------

export type PairingKeySchedule = {
  /** 配对主密钥：HMAC-SHA256(offerSecret, "dsh-mobile/v1|pairing|master-key" || pairingMaster)。 */
  pairingMasterKey: Buffer;
  /** 中间 HKDF 输出（不直接使用，仅中间值）。 */
  pairingMaster: Buffer;
  hostProofKey: Buffer;
  deviceProofKey: Buffer;
  sas: string;
  /** device -> host */
  requestKey: Buffer;
  /** host -> device */
  responseKey: Buffer;
  kid: string;
};

/**
 * 配对密钥派生（规范补全点）：
 *   pairingMaster = HKDF-SHA256(mix, "dsh-mobile/v1|pairing-salt", "dsh-mobile/v1|pairing|master", 32)
 *   pairingMasterKey = HMAC-SHA256(key=offerSecret, data="dsh-mobile/v1|pairing|master-key" || pairingMaster)
 * 其余密钥 / SAS / kid 都从 pairingMasterKey 用 HKDF-SHA256 派生。
 */
export function derivePairingKeySchedule(
  mix: Uint8Array,
  offerSecret: Uint8Array,
): PairingKeySchedule {
  if (!(mix instanceof Uint8Array) || mix.length !== 96) {
    throw new ProtocolError("key_invalid", { field: "mix", rule: "length" });
  }
  if (!(offerSecret instanceof Uint8Array) || offerSecret.length !== CRYPTO.PAIRING_SECRET_BYTES) {
    throw new ProtocolError("key_invalid", { field: "offerSecret", rule: "length" });
  }
  const salt = utf8Encode(KDF_INFO.PAIRING_SALT, "salt");
  const pairingMaster = hkdfSha256(mix, salt, utf8Encode(KDF_INFO.PAIRING_MASTER, "info"), 32);
  const label = utf8Encode(KDF_INFO.PAIRING_MASTER_KEY, "label");
  const pairingMasterKey = hmacSha256(offerSecret, concatBytes(label, pairingMaster));
  const hostProofKey = hkdfSha256(
    pairingMasterKey,
    salt,
    utf8Encode(KDF_INFO.PAIRING_PROOF_KEY_HOST, "info"),
    32,
  );
  const deviceProofKey = hkdfSha256(
    pairingMasterKey,
    salt,
    utf8Encode(KDF_INFO.PAIRING_PROOF_KEY_DEVICE, "info"),
    32,
  );
  const sasBytes = hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_SAS, "info"), 4);
  const sas = String(sasBytes.readUInt32BE(0) % CRYPTO.SAS_MODULUS).padStart(CRYPTO.SAS_DIGITS, "0");
  const requestKey = hkdfSha256(
    pairingMasterKey,
    salt,
    utf8Encode(KDF_INFO.PAIRING_REQUEST_KEY, "info"),
    32,
  );
  const responseKey = hkdfSha256(
    pairingMasterKey,
    salt,
    utf8Encode(KDF_INFO.PAIRING_RESPONSE_KEY, "info"),
    32,
  );
  const kid = "p_" + b64urlEncode(
    hkdfSha256(pairingMasterKey, salt, utf8Encode(KDF_INFO.PAIRING_KID, "info"), KDF_INFO.KID_BYTES),
  );
  return {
    pairingMasterKey,
    pairingMaster,
    hostProofKey,
    deviceProofKey,
    sas,
    requestKey,
    responseKey,
    kid,
  };
}

type PairingTranscriptFields = {
  pairingId: string;
  hostStaticPub: string;
  hostEphPub: string;
  hostFp: string;
  deviceStaticPub: string;
  deviceEphPub: string;
  deviceName: string;
  clientNonce: string;
  serverNonce: string;
  exp: number;
};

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
  ]);
}

function reconnectTranscriptBytes(fields: {
  connId: string;
  hostStaticPub: string;
  hostEphPub: string;
  deviceId: string;
  deviceStaticPub: string;
  deviceEphPub: string;
  deviceName: string;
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
  ]);
}

// ---------------------------------------------------------------------------
// 配对消息严格校验
// ---------------------------------------------------------------------------

function expectSuite(value: unknown, field: string): Suite {
  if (value !== ALG_SUITE) {
    throw new ProtocolError("suite_unsupported", { field, rule: "suite" });
  }
  return ALG_SUITE;
}

function expectVersionOne(value: unknown, field: string): 1 {
  if (value !== 1) {
    throw new ProtocolError("version_unsupported", { field, rule: "const" });
  }
  return 1;
}

function keyField(value: unknown, field: string): string {
  if (typeof value !== "string") {
    throw new ProtocolError("schema_invalid", { field, rule: "type_string" });
  }
  b64urlDecode(value, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field });
  return value;
}

function b64Field(value: unknown, field: string, bytes: number): string {
  if (typeof value !== "string") {
    throw new ProtocolError("schema_invalid", { field, rule: "type_string" });
  }
  b64urlDecode(value, { bytes, field });
  return value;
}

function parsePairDeviceHello(value: unknown): PairDeviceHello {
  const obj = expectObject(value, "pair.device_hello");
  expectKeys(obj, "pair.device_hello", [
    "v",
    "t",
    "step",
    "suite",
    "pairingId",
    "deviceStaticPub",
    "deviceEphPub",
    "deviceName",
    "clientNonce",
  ]);
  expectVersionOne(obj.v, "pair.device_hello.v");
  expectLiteral(obj.t, "pair.device_hello.t", "pair");
  expectLiteral(obj.step, "pair.device_hello.step", "device_hello");
  const suite = expectSuite(obj.suite, "pair.device_hello.suite");
  const pairingId = expectId(obj.pairingId, "pair.device_hello.pairingId");
  const deviceStaticPub = keyField(obj.deviceStaticPub, "pair.device_hello.deviceStaticPub");
  const deviceEphPub = keyField(obj.deviceEphPub, "pair.device_hello.deviceEphPub");
  const deviceName = expectDeviceName(obj.deviceName, "pair.device_hello.deviceName");
  const clientNonce = b64Field(
    obj.clientNonce,
    "pair.device_hello.clientNonce",
    CRYPTO.CONNECTION_NONCE_BYTES,
  );
  return {
    v: 1,
    t: "pair",
    step: "device_hello",
    suite,
    pairingId,
    deviceStaticPub,
    deviceEphPub,
    deviceName,
    clientNonce,
  };
}

function parsePairHostHello(value: unknown): PairHostHello {
  const obj = expectObject(value, "pair.host_hello");
  expectKeys(obj, "pair.host_hello", [
    "v",
    "t",
    "step",
    "suite",
    "pairingId",
    "hostStaticPub",
    "hostEphPub",
    "hostFp",
    "serverNonce",
    "exp",
    "hostProof",
  ]);
  expectVersionOne(obj.v, "pair.host_hello.v");
  expectLiteral(obj.t, "pair.host_hello.t", "pair");
  expectLiteral(obj.step, "pair.host_hello.step", "host_hello");
  const suite = expectSuite(obj.suite, "pair.host_hello.suite");
  const pairingId = expectId(obj.pairingId, "pair.host_hello.pairingId");
  const hostStaticPub = keyField(obj.hostStaticPub, "pair.host_hello.hostStaticPub");
  const hostEphPub = keyField(obj.hostEphPub, "pair.host_hello.hostEphPub");
  const hostFp = b64Field(obj.hostFp, "pair.host_hello.hostFp", CRYPTO.FINGERPRINT_BYTES);
  const serverNonce = b64Field(
    obj.serverNonce,
    "pair.host_hello.serverNonce",
    CRYPTO.CONNECTION_NONCE_BYTES,
  );
  const exp = expectInteger(obj.exp, "pair.host_hello.exp", { min: 1 });
  const hostProof = b64Field(obj.hostProof, "pair.host_hello.hostProof", CRYPTO.PROOF_BYTES);
  return {
    v: 1,
    t: "pair",
    step: "host_hello",
    suite,
    pairingId,
    hostStaticPub,
    hostEphPub,
    hostFp,
    serverNonce,
    exp,
    hostProof,
  };
}

function parsePairDeviceConfirm(value: unknown): PairDeviceConfirm {
  const obj = expectObject(value, "pair.device_confirm");
  expectKeys(obj, "pair.device_confirm", ["v", "t", "step", "suite", "pairingId", "deviceProof"], ["confirmOrder"]);
  expectVersionOne(obj.v, "pair.device_confirm.v");
  expectLiteral(obj.t, "pair.device_confirm.t", "pair");
  expectLiteral(obj.step, "pair.device_confirm.step", "device_confirm");
  const suite = expectSuite(obj.suite, "pair.device_confirm.suite");
  const pairingId = expectId(obj.pairingId, "pair.device_confirm.pairingId");
  const deviceProof = b64Field(
    obj.deviceProof,
    "pair.device_confirm.deviceProof",
    CRYPTO.PROOF_BYTES,
  );
  const confirmOrder = obj.confirmOrder === undefined
    ? undefined
    : expectLiteral(obj.confirmOrder, "pair.device_confirm.confirmOrder", "any");
  return {
    v: 1,
    t: "pair",
    step: "device_confirm",
    suite,
    pairingId,
    deviceProof,
    ...(confirmOrder === undefined ? {} : { confirmOrder }),
  };
}

const CONFIRM_STATUS_STATES: readonly PairConfirmStatusState[] = [
  "awaiting_host_confirm",
  "awaiting_phone_confirm",
  "sas_confirmed",
  "completed",
  "canceled",
  "expired",
  "failed",
];

/** Validate `pair.confirm_policy` (host after host_hello). */
export function validatePairConfirmPolicy(value: unknown): PairConfirmPolicy {
  const obj = expectObject(value, "pair.confirm_policy");
  expectKeys(obj, "pair.confirm_policy", [
    "v",
    "t",
    "step",
    "pairingId",
    "order",
    "pollMs",
    "confirmWindowMs",
  ]);
  expectVersionOne(obj.v, "pair.confirm_policy.v");
  expectLiteral(obj.t, "pair.confirm_policy.t", "pair");
  expectLiteral(obj.step, "pair.confirm_policy.step", "confirm_policy");
  return {
    v: 1,
    t: "pair",
    step: "confirm_policy",
    pairingId: expectId(obj.pairingId, "pair.confirm_policy.pairingId"),
    order: expectLiteral(obj.order, "pair.confirm_policy.order", "any"),
    pollMs: expectInteger(obj.pollMs, "pair.confirm_policy.pollMs", { min: 1, max: 60000 }),
    confirmWindowMs: expectInteger(
      obj.confirmWindowMs,
      "pair.confirm_policy.confirmWindowMs",
      { min: 1, max: 300000 },
    ),
  };
}

/** Validate `pair.confirm_status` (read-only progress/final state). */
export function validatePairConfirmStatus(value: unknown): PairConfirmStatus {
  const obj = expectObject(value, "pair.confirm_status");
  expectKeys(obj, "pair.confirm_status", [
    "v",
    "t",
    "step",
    "pairingId",
    "state",
    "phoneConfirmed",
    "localSasConfirmed",
    "expiresAtMs",
    "confirmDeadlineAtMs",
  ], ["reason"]);
  expectVersionOne(obj.v, "pair.confirm_status.v");
  expectLiteral(obj.t, "pair.confirm_status.t", "pair");
  expectLiteral(obj.step, "pair.confirm_status.step", "confirm_status");
  if (typeof obj.phoneConfirmed !== "boolean") {
    throw new ProtocolError("schema_invalid", { field: "pair.confirm_status.phoneConfirmed", rule: "type_boolean" });
  }
  if (typeof obj.localSasConfirmed !== "boolean") {
    throw new ProtocolError("schema_invalid", { field: "pair.confirm_status.localSasConfirmed", rule: "type_boolean" });
  }
  const deadline = obj.confirmDeadlineAtMs === null
    ? null
    : expectInteger(obj.confirmDeadlineAtMs, "pair.confirm_status.confirmDeadlineAtMs", { min: 1 })
  const reason = obj.reason === undefined
    ? undefined
    : expectString(obj.reason, "pair.confirm_status.reason", { maxBytes: 64 })
  return {
    v: 1,
    t: "pair",
    step: "confirm_status",
    pairingId: expectId(obj.pairingId, "pair.confirm_status.pairingId"),
    state: expectEnum(obj.state, "pair.confirm_status.state", CONFIRM_STATUS_STATES),
    phoneConfirmed: obj.phoneConfirmed,
    localSasConfirmed: obj.localSasConfirmed,
    expiresAtMs: expectInteger(obj.expiresAtMs, "pair.confirm_status.expiresAtMs", { min: 1 }),
    confirmDeadlineAtMs: deadline === null ? null : deadline,
    ...(reason === undefined ? {} : { reason }),
  };
}

/** Validate read-only `pair.poll`. */
export function validatePairPoll(value: unknown): PairPoll {
  const obj = expectObject(value, "pair.poll");
  expectKeys(obj, "pair.poll", ["v", "t", "step", "pairingId"]);
  expectVersionOne(obj.v, "pair.poll.v");
  expectLiteral(obj.t, "pair.poll.t", "pair");
  expectLiteral(obj.step, "pair.poll.step", "poll");
  return {
    v: 1,
    t: "pair",
    step: "poll",
    pairingId: expectId(obj.pairingId, "pair.poll.pairingId"),
  };
}

/** Validate transcript-bound phone cancellation frame. */
export function validatePairCancel(value: unknown): PairCancel {
  const obj = expectObject(value, "pair.cancel");
  expectKeys(obj, "pair.cancel", ["v", "t", "step", "pairingId", "deviceProof"]);
  expectVersionOne(obj.v, "pair.cancel.v");
  expectLiteral(obj.t, "pair.cancel.t", "pair");
  expectLiteral(obj.step, "pair.cancel.step", "cancel");
  return {
    v: 1,
    t: "pair",
    step: "cancel",
    pairingId: expectId(obj.pairingId, "pair.cancel.pairingId"),
    deviceProof: b64Field(obj.deviceProof, "pair.cancel.deviceProof", CRYPTO.PROOF_BYTES),
  };
}

function parseHsHostHello(value: unknown): HsHostHello {
  const obj = expectObject(value, "hs.host_hello");
  expectKeys(obj, "hs.host_hello", [
    "v",
    "t",
    "step",
    "suite",
    "connId",
    "hostStaticPub",
    "hostEphPub",
    "hostFp",
  ]);
  expectVersionOne(obj.v, "hs.host_hello.v");
  expectLiteral(obj.t, "hs.host_hello.t", "hs");
  expectLiteral(obj.step, "hs.host_hello.step", "host_hello");
  const suite = expectSuite(obj.suite, "hs.host_hello.suite");
  const connId = expectId(obj.connId, "hs.host_hello.connId");
  const hostStaticPub = keyField(obj.hostStaticPub, "hs.host_hello.hostStaticPub");
  const hostEphPub = keyField(obj.hostEphPub, "hs.host_hello.hostEphPub");
  const hostFp = b64Field(obj.hostFp, "hs.host_hello.hostFp", CRYPTO.FINGERPRINT_BYTES);
  return {
    v: 1,
    t: "hs",
    step: "host_hello",
    suite,
    connId,
    hostStaticPub,
    hostEphPub,
    hostFp,
  };
}

function parseHsDeviceHello(value: unknown): HsDeviceHello {
  const obj = expectObject(value, "hs.device_hello");
  expectKeys(obj, "hs.device_hello", [
    "v",
    "t",
    "step",
    "suite",
    "connId",
    "deviceId",
    "deviceStaticPub",
    "deviceEphPub",
    "deviceName",
    "deviceProof",
  ]);
  expectVersionOne(obj.v, "hs.device_hello.v");
  expectLiteral(obj.t, "hs.device_hello.t", "hs");
  expectLiteral(obj.step, "hs.device_hello.step", "device_hello");
  const suite = expectSuite(obj.suite, "hs.device_hello.suite");
  const connId = expectId(obj.connId, "hs.device_hello.connId");
  const deviceId = expectId(obj.deviceId, "hs.device_hello.deviceId");
  const deviceStaticPub = keyField(obj.deviceStaticPub, "hs.device_hello.deviceStaticPub");
  const deviceEphPub = keyField(obj.deviceEphPub, "hs.device_hello.deviceEphPub");
  const deviceName = expectDeviceName(obj.deviceName, "hs.device_hello.deviceName");
  const deviceProof = b64Field(obj.deviceProof, "hs.device_hello.deviceProof", CRYPTO.PROOF_BYTES);
  return {
    v: 1,
    t: "hs",
    step: "device_hello",
    suite,
    connId,
    deviceId,
    deviceStaticPub,
    deviceEphPub,
    deviceName,
    deviceProof,
  };
}

function parseHsHostFinish(value: unknown): HsHostFinish {
  const obj = expectObject(value, "hs.finish");
  expectKeys(obj, "hs.finish", ["v", "t", "step", "suite", "connId", "kid", "hostProof"]);
  expectVersionOne(obj.v, "hs.finish.v");
  expectLiteral(obj.t, "hs.finish.t", "hs");
  expectLiteral(obj.step, "hs.finish.step", "finish");
  const suite = expectSuite(obj.suite, "hs.finish.suite");
  const connId = expectId(obj.connId, "hs.finish.connId");
  const kid = validateKid(obj.kid, "hs.finish.kid");
  const hostProof = b64Field(obj.hostProof, "hs.finish.hostProof", CRYPTO.PROOF_BYTES);
  return { v: 1, t: "hs", step: "finish", suite, connId, kid, hostProof };
}

// ---------------------------------------------------------------------------
// 配对主机状态机
// ---------------------------------------------------------------------------

export type PairingHostOptions = {
  now?: () => number;
  ttlMs?: number;
  maxAttempts?: number;
  hostEphemeralKeyPairFactory?: () => RawKeyPair;
  serverNonceFactory?: () => Uint8Array;
  pairingIdFactory?: () => string;
  offerSecretFactory?: () => Uint8Array;
  deviceIdFactory?: () => string;
  relayTokenFactory?: () => Uint8Array;
  innerIdFactory?: () => string;
  pairingChannelNoncePrefix?: Uint8Array;
  pairingChannelCreatedAt?: number;
  /** v2：口令生成器（默认 crypto.randomInt(0, 10^8)）；仅测试注入固定值。 */
  pakeCodeFactory?: () => string;
  /** v2：盐生成器（16B）。 */
  pakeSaltFactory?: () => Uint8Array;
  /** v2：MHF 注入（默认 scryptSync）；仅测试用于加速。 */
  pakeMhf?: (code: string, salt: Uint8Array, idP: string, idV: string) => Buffer;
  /** v2：pake_start 后等待 confirmP 的最长时间（默认 30s）；超时允许新的 pake_start（仍计一次尝试）。 */
  pakePendingTimeoutMs?: number;
};

type HostPairingPhase =
  | "offered"
  | "pake_offered"
  | "pake_awaiting_confirm"
  | "pake_verified"
  | "awaiting_device_confirm"
  | "awaiting_sas"
  | "sas_confirmed"
  | "completed"
  | "expired"
  | "burned"
  | "superseded"
  | "canceled";

export const PAIR_CONFIRM_WINDOW_MS = 180_000;
export const PAIR_CONFIRM_POLL_MS = 1_000;
/** Gateway card ticket contract, aligned for cross-layer tests (protocol host itself has no card UI). */
export const PAIRING_CARD_TTL_MS = 120_000;

export type PairingOfferStatus = {
  readonly pairingId: string;
  readonly state: HostPairingPhase;
  readonly expiresAtMs: number;
  readonly requireLocalSasConfirm: boolean;
  readonly localSasConfirmed: boolean;
  readonly phoneConfirmed: boolean;
  readonly peerOrderAgnostic: boolean;
  readonly legacyPhoneBlocked: boolean;
  readonly confirmDeadlineAtMs: number | null;
  readonly cancelReason: string | null;
  readonly sas: string | null;
};

export function isTerminalPairingPhase(state: HostPairingPhase): boolean {
  return state === "completed"
    || state === "expired"
    || state === "burned"
    || state === "superseded"
    || state === "canceled";
}

function confirmStatusState(state: HostPairingPhase): PairConfirmStatusState {
  switch (state) {
    case "awaiting_device_confirm":
      return "awaiting_phone_confirm";
    case "awaiting_sas":
      return "awaiting_host_confirm";
    case "sas_confirmed":
      return "sas_confirmed";
    case "completed":
      return "completed";
    case "canceled":
      return "canceled";
    case "expired":
      return "expired";
    case "burned":
    case "superseded":
      return "failed";
    default:
      return "failed";
  }
}

export function buildPairConfirmPolicy(status: PairingOfferStatus): PairConfirmPolicy | null {
  if (!status.requireLocalSasConfirm || isTerminalPairingPhase(status.state)) return null;
  return {
    v: 1,
    t: "pair",
    step: "confirm_policy",
    pairingId: status.pairingId,
    order: "any",
    pollMs: PAIR_CONFIRM_POLL_MS,
    confirmWindowMs: PAIR_CONFIRM_WINDOW_MS,
  };
}

export function toPairConfirmStatus(status: PairingOfferStatus): PairConfirmStatus {
  let reason: string | undefined;
  if (status.state === "completed") reason = "used";
  else if (status.state === "expired") reason = "expired";
  else if (status.state === "burned") reason = "attempts_exhausted";
  else if (status.state === "superseded") reason = "superseded";
  else if (status.state === "canceled") reason = status.cancelReason ?? "canceled";
  else if (status.state === "offered" || status.state.startsWith("pake_")) reason = "not_ready";
  return {
    v: 1,
    t: "pair",
    step: "confirm_status",
    pairingId: status.pairingId,
    state: confirmStatusState(status.state),
    phoneConfirmed: status.phoneConfirmed,
    localSasConfirmed: status.localSasConfirmed,
    expiresAtMs: status.expiresAtMs,
    confirmDeadlineAtMs: status.confirmDeadlineAtMs,
    ...(reason === undefined ? {} : { reason }),
  };
}

type HostPakeState = {
  salt: Buffer;
  idP: string;
  idV: string;
  w0: Buffer;
  L: Buffer;
  context: Buffer;
  pending?: {
    shareP: Buffer;
    shareV: Buffer;
    confirmPExpected: Buffer;
    pairingSecret: Buffer;
    startedAtMs: number;
  };
};

type HostOfferState = {
  pairingId: string;
  mode: "qr" | "pake";
  offerSecret: Buffer;
  qr: QrPayload | PakeQrPayloadV2;
  expiresAtMs: number;
  state: HostPairingPhase;
  attempts: number;
  pake?: HostPakeState;
  deviceHello?: PairDeviceHello;
  hostHello?: PairHostHello;
  hostEphemeral?: RawKeyPair;
  transcript?: Buffer;
  keys?: PairingKeySchedule;
  sas?: string;
  deviceId?: string;
  requireLocalSasConfirm?: boolean;
  localSasConfirmed?: boolean;
  phoneConfirmed?: boolean;
  peerOrderAgnostic?: boolean;
  legacyPhoneBlocked?: boolean;
  confirmDeadlineAtMs?: number;
  cancelReason?: string;
};

export type PairingHostCreateResult = {
  qr: QrPayload;
  qrText: string;
  expiresAtMs: number;
};

export type PairingPinCreateResult = {
  qr: PakeQrPayloadV2;
  qrText: string;
  expiresAtMs: number;
  /** 8 位数字（未归一化展示）；embedCode=false 时不在邀请 JSON 里，但本地管理响应仍需展示。 */
  code: string;
  embedCode: boolean;
  pairingId: string;
};

/**
 * 配对主机状态机（二维码路径完整实现；短口令 PAKE 未实现，createPinOffer 明确抛错）。
 * 状态：offered → awaiting_device_confirm → awaiting_sas → sas_confirmed → completed
 * 旁支：expired（TTL）/ burned（尝试次数耗尽）。
 */
export class PairingHost {
  private readonly identity: HostIdentity;
  private readonly registry: DeviceRegistry;
  private readonly now: () => number;
  private readonly ttlMs: number;
  private readonly maxAttempts: number;
  private readonly hostEphemeralKeyPairFactory: () => RawKeyPair;
  private readonly serverNonceFactory: () => Uint8Array;
  private readonly pairingIdFactory: () => string;
  private readonly offerSecretFactory: () => Uint8Array;
  private readonly deviceIdFactory: () => string;
  private readonly relayTokenFactory: () => Uint8Array;
  private readonly innerIdFactory: () => string;
  private readonly pairingChannelNoncePrefix: Buffer | undefined;
  private readonly pairingChannelCreatedAt: number | undefined;
  private readonly pakeCodeFactory: () => string;
  private readonly pakeSaltFactory: () => Uint8Array;
  private readonly pakeMhf: (code: string, salt: Uint8Array, idP: string, idV: string) => Buffer;
  private readonly pakePendingTimeoutMs: number;
  private readonly offers = new Map<string, HostOfferState>();

  constructor(identity: HostIdentity, registry: DeviceRegistry, options: PairingHostOptions = {}) {
    this.identity = identity;
    this.registry = registry;
    this.now = options.now ?? Date.now;
    this.ttlMs = options.ttlMs ?? CRYPTO.PAIRING_TTL_MS;
    this.maxAttempts = options.maxAttempts ?? CRYPTO.PAIRING_MAX_ATTEMPTS;
    if (!Number.isSafeInteger(this.ttlMs) || this.ttlMs <= 0) {
      throw new ProtocolError("schema_invalid", { field: "ttlMs", rule: "positive" });
    }
    if (!Number.isSafeInteger(this.maxAttempts) || this.maxAttempts <= 0) {
      throw new ProtocolError("schema_invalid", { field: "maxAttempts", rule: "positive" });
    }
    this.hostEphemeralKeyPairFactory = options.hostEphemeralKeyPairFactory ?? generateX25519KeyPair;
    this.serverNonceFactory = options.serverNonceFactory ?? (() => randomBytesBuffer(16));
    this.pairingIdFactory = options.pairingIdFactory ?? randomId;
    this.offerSecretFactory = options.offerSecretFactory ?? (() => randomBytesBuffer(16));
    this.deviceIdFactory = options.deviceIdFactory ?? randomId;
    this.relayTokenFactory = options.relayTokenFactory ?? (() => randomBytesBuffer(32));
    this.innerIdFactory = options.innerIdFactory ?? randomId;
    if (options.pairingChannelNoncePrefix !== undefined) {
      if (options.pairingChannelNoncePrefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new ProtocolError("nonce_invalid", { field: "pairingChannelNoncePrefix", rule: "length" });
      }
      this.pairingChannelNoncePrefix = Buffer.from(options.pairingChannelNoncePrefix);
    } else {
      this.pairingChannelNoncePrefix = undefined;
    }
    this.pairingChannelCreatedAt = options.pairingChannelCreatedAt;
    this.pakeCodeFactory = options.pakeCodeFactory ?? generatePakeCode;
    this.pakeSaltFactory = options.pakeSaltFactory ?? (() => randomBytesBuffer(PAKE.SALT_BYTES));
    this.pakeMhf = options.pakeMhf ?? derivePakeMhf;
    this.pakePendingTimeoutMs = options.pakePendingTimeoutMs ?? 30_000;
  }

  /** 创建一次性二维码配对 offer（TTL 5 分钟，仅一次）。 */
  createQrOffer(input: { relay: string; requireLocalSasConfirm?: boolean }): PairingHostCreateResult {
    const nowMs = this.now();
    const expiresAtMs = nowMs + this.ttlMs;
    const exp = Math.floor(expiresAtMs / 1000);
    if (exp <= Math.floor(nowMs / 1000)) {
      throw new ProtocolError("schema_invalid", { field: "ttlMs", rule: "too_short" });
    }
    let pairingId = "";
    for (let i = 0; i < 4; i += 1) {
      const candidate = this.pairingIdFactory();
      expectId(candidate, "pairingId");
      if (!this.offers.has(candidate)) {
        pairingId = candidate;
        break;
      }
    }
    if (pairingId === "") {
      throw new ProtocolError("pairing_state", { field: "pairingId", rule: "collision" });
    }
    const offerRaw = this.offerSecretFactory();
    if (!(offerRaw instanceof Uint8Array) || offerRaw.length !== CRYPTO.PAIRING_SECRET_BYTES) {
      throw new ProtocolError("key_invalid", { field: "offerSecret", rule: "length" });
    }
    const offerSecret = Buffer.from(offerRaw);
    const requireLocalSasConfirm = input.requireLocalSasConfirm === true;
    const qr: QrPayload = {
      v: 1,
      relay: input.relay,
      pid: pairingId,
      offer: b64urlEncode(offerSecret),
      hostPub: this.identity.hostStaticPub,
      hostFp: this.identity.hostFingerprint,
      exp,
      ...(requireLocalSasConfirm ? { requireLocalSasConfirm: true } : {}),
    };
    const qrText = encodeQrPayload(qr);
    const state: HostOfferState = {
      pairingId,
      mode: "qr",
      offerSecret,
      qr,
      expiresAtMs,
      state: "offered",
      attempts: 0,
      requireLocalSasConfirm,
      localSasConfirmed: false,
      phoneConfirmed: false,
      peerOrderAgnostic: false,
      legacyPhoneBlocked: false,
    };
    this.offers.set(pairingId, state);
    return { qr, qrText, expiresAtMs };
  }

  /**
   * v2 PAKE 邀请（8 位口令 + SPAKE2+ P-256）。
   * 网关保存 (w0, L)，不保存 w1/口令；口令仅存在于返回值/邀请 JSON（由本地管理端展示）。
   * replace=true（默认）时作废所有进行中的 v2 offer；replace=false 且已有进行中 v2 offer → pairing_busy。
   */
  createPinOffer(input: {
    relay: string;
    embedCode?: boolean;
    replace?: boolean;
    ttlMs?: number;
    requireLocalSasConfirm?: boolean;
  }): PairingPinCreateResult {
    this.prune();
    const replace = input.replace !== false;
    const activePake = this.activePakeOffers();
    if (!replace && activePake.length > 0) {
      throw new ProtocolError("pairing_busy", { field: "replace", rule: "active_offer" });
    }
    if (replace) {
      for (const existing of activePake) this.supersedeOffer(existing);
    }
    const embedCode = input.embedCode !== false;
    const ttlMs = input.ttlMs ?? this.ttlMs;
    if (!Number.isSafeInteger(ttlMs) || ttlMs <= 0) {
      throw new ProtocolError("schema_invalid", { field: "ttlMs", rule: "positive" });
    }
    const nowMs = this.now();
    const expiresAtMs = nowMs + ttlMs;
    const exp = Math.floor(expiresAtMs / 1000);
    if (exp <= Math.floor(nowMs / 1000)) {
      throw new ProtocolError("schema_invalid", { field: "ttlMs", rule: "too_short" });
    }
    let pairingId = "";
    for (let i = 0; i < 4; i += 1) {
      const candidate = this.pairingIdFactory();
      expectId(candidate, "pairingId");
      if (!this.offers.has(candidate)) {
        pairingId = candidate;
        break;
      }
    }
    if (pairingId === "") {
      throw new ProtocolError("pairing_state", { field: "pairingId", rule: "collision" });
    }
    const saltRaw = this.pakeSaltFactory();
    if (!(saltRaw instanceof Uint8Array) || saltRaw.length !== PAKE.SALT_BYTES) {
      throw new ProtocolError("key_invalid", { field: "salt", rule: "length" });
    }
    const salt = Buffer.from(saltRaw);
    const code = normalizePakeCode(this.pakeCodeFactory(), "code");
    const idP = PAKE.ID_PROVER_PREFIX + pairingId;
    const idV = PAKE.ID_VERIFIER_PREFIX + pairingId;
    let w0: Buffer;
    let w1: Buffer;
    let L: Buffer;
    try {
      const mhfOutput = this.pakeMhf(code, salt, idP, idV);
      const scalars = p256.deriveScalars(mhfOutput);
      w0 = Buffer.from(scalars.w0);
      w1 = Buffer.from(scalars.w1);
      L = Buffer.from(p256.registerVerifier(w1));
      scrubBytes(mhfOutput);
    } catch (error) {
      if (error instanceof ProtocolError) throw error;
      throw new ProtocolError("pake_failed", { field: "code", rule: "derive" });
    }
    scrubBytes(w1);
    const pake: PakeParams = {
      suite: PAKE_SUITE,
      salt: b64urlEncode(salt),
      idP,
      idV,
      mhf: { name: "scrypt", N: 16384, r: 8, p: 1, dkLen: 80 },
    };
    const requireLocalSasConfirm = input.requireLocalSasConfirm === true;
    const qr: PakeQrPayloadV2 = {
      v: 2,
      mode: "pake",
      relay: input.relay,
      pid: pairingId,
      hostPub: this.identity.hostStaticPub,
      hostFp: this.identity.hostFingerprint,
      exp,
      pake,
      ...(embedCode ? { code } : {}),
      ...(requireLocalSasConfirm ? { requireLocalSasConfirm: true } : {}),
    };
    const qrText = JSON.stringify(qr);
    const context = buildPakeContextFromInvite(qr);
    this.offers.set(pairingId, {
      pairingId,
      mode: "pake",
      offerSecret: Buffer.alloc(0),
      qr,
      expiresAtMs,
      state: "pake_offered",
      attempts: 0,
      pake: { salt, idP, idV, w0, L, context },
      requireLocalSasConfirm,
      localSasConfirmed: false,
      phoneConfirmed: false,
      peerOrderAgnostic: false,
      legacyPhoneBlocked: false,
    });
    return { qr, qrText, expiresAtMs, code, embedCode, pairingId };
  }

  getOfferState(pairingId: string): HostPairingPhase | undefined {
    return this.offers.get(pairingId)?.state;
  }

  getSas(pairingId: string): string | undefined {
    const offer = this.offers.get(pairingId);
    if (offer === undefined || this.isTerminal(offer.state) || this.now() >= offer.expiresAtMs) return undefined;
    return offer.sas;
  }

  private isTerminal(state: HostPairingPhase): boolean {
    return isTerminalPairingPhase(state);
  }

  private statusFor(offer: HostOfferState): PairingOfferStatus {
    const requireLocalSasConfirm = offer.requireLocalSasConfirm === true;
    const sasReady = offer.state === "awaiting_device_confirm" || offer.state === "awaiting_sas";
    return {
      pairingId: offer.pairingId,
      state: offer.state,
      expiresAtMs: offer.expiresAtMs,
      requireLocalSasConfirm,
      localSasConfirmed: offer.localSasConfirmed === true,
      phoneConfirmed: offer.phoneConfirmed === true,
      peerOrderAgnostic: offer.peerOrderAgnostic === true,
      legacyPhoneBlocked: offer.legacyPhoneBlocked === true,
      confirmDeadlineAtMs: offer.confirmDeadlineAtMs ?? null,
      cancelReason: offer.cancelReason ?? null,
      sas: requireLocalSasConfirm && sasReady && offer.sas !== undefined ? offer.sas : null,
    };
  }

  /** Display-only status (terminal offers returned; no SAS after terminal). */
  getOfferDisplayStatus(pairingId: string): PairingOfferStatus {
    const offer = this.offers.get(pairingId);
    if (offer === undefined) {
      throw new ProtocolError("pairing_unknown", { field: "pairingId", rule: "exists" });
    }
    if (!this.isTerminal(offer.state)) {
      const expiredByWindow = offer.requireLocalSasConfirm === true
        && offer.confirmDeadlineAtMs !== undefined
        && this.now() >= offer.confirmDeadlineAtMs
        && !(offer.phoneConfirmed === true && offer.localSasConfirmed === true);
      if (this.now() >= offer.expiresAtMs || expiredByWindow) {
        offer.state = "expired";
        this.clearOfferSecrets(offer);
      }
    }
    return this.statusFor(offer);
  }

  /** Active status with legacy terminal errors (A1 compatibility). */
  getOfferStatus(pairingId: string): PairingOfferStatus {
    const status = this.getOfferDisplayStatus(pairingId);
    if (status.state === "superseded") {
      throw new ProtocolError("pairing_superseded", { field: "pairingId", rule: "superseded" });
    }
    if (status.state === "completed") {
      throw new ProtocolError("pairing_used", { field: "pairingId", rule: "single_use" });
    }
    if (status.state === "burned") {
      throw new ProtocolError("pairing_attempts_exhausted", { field: "pairingId", rule: "attempts" });
    }
    if (status.state === "expired") {
      throw new ProtocolError("pairing_expired", { field: "pairingId", rule: "ttl" });
    }
    if (status.state === "canceled") {
      throw new ProtocolError("pairing_state", { field: "pairingId", rule: "canceled" });
    }
    return status;
  }

  private clearOfferSecrets(offer: HostOfferState): void {
    offer.sas = undefined;
    offer.localSasConfirmed = false;
    offer.phoneConfirmed = false;
    offer.keys = undefined;
    offer.transcript = undefined;
    offer.hostEphemeral = undefined;
    if (offer.offerSecret.length > 0) {
      offer.offerSecret.fill(0);
      offer.offerSecret = Buffer.alloc(0);
    }
    this.clearPakeSecrets(offer);
  }

  /** v2：剩余尝试次数（未知 offer 返回 undefined）。 */
  getAttemptsRemaining(pairingId: string): number | undefined {
    const offer = this.offers.get(pairingId);
    if (offer === undefined) return undefined;
    return Math.max(0, this.maxAttempts - offer.attempts);
  }

  /** v2：当前进行中 v2 offer 的最早过期时间（毫秒）；无则 undefined（pairing_busy 响应）。 */
  getActivePakeExpiresAt(): number | undefined {
    const active = this.activePakeOffers();
    if (active.length === 0) return undefined;
    return Math.min(...active.map(offer => offer.expiresAtMs));
  }

  private activePakeOffers(): HostOfferState[] {
    const active: HostOfferState[] = [];
    for (const offer of this.offers.values()) {
      if (offer.mode !== "pake") continue;
      if (offer.state === "pake_offered" || offer.state === "pake_awaiting_confirm" || offer.state === "pake_verified") {
        active.push(offer);
      }
    }
    return active;
  }

  private supersedeOffer(offer: HostOfferState): void {
    offer.state = "superseded";
    offer.sas = undefined;
    offer.localSasConfirmed = false;
    offer.phoneConfirmed = false;
    offer.offerSecret.fill(0);
    offer.offerSecret = Buffer.alloc(0);
    if (offer.pake !== undefined) {
      scrubBytes(offer.pake.w0, offer.pake.L, offer.pake.context, offer.pake.salt);
      if (offer.pake.pending !== undefined) {
        scrubBytes(
          offer.pake.pending.shareP,
          offer.pake.pending.shareV,
          offer.pake.pending.confirmPExpected,
          offer.pake.pending.pairingSecret,
        );
      }
      offer.pake.pending = undefined;
      offer.pake = undefined;
    }
  }

  private liveOffer(pairingId: string): HostOfferState {
    const offer = this.offers.get(pairingId);
    if (offer === undefined) {
      throw new ProtocolError("pairing_unknown", { field: "pairingId", rule: "exists" });
    }
    if (offer.state === "superseded") {
      throw new ProtocolError("pairing_superseded", { field: "pairingId", rule: "superseded" });
    }
    if (offer.state === "completed") {
      throw new ProtocolError("pairing_used", { field: "pairingId", rule: "single_use" });
    }
    if (offer.state === "burned") {
      throw new ProtocolError("pairing_attempts_exhausted", { field: "pairingId", rule: "attempts" });
    }
    if (offer.state === "canceled") {
      throw new ProtocolError("pairing_state", { field: "pairingId", rule: "canceled" });
    }
    const expiredByWindow = offer.requireLocalSasConfirm === true
      && offer.confirmDeadlineAtMs !== undefined
      && this.now() >= offer.confirmDeadlineAtMs
      && !(offer.phoneConfirmed === true && offer.localSasConfirmed === true);
    if (offer.state === "expired" || this.now() >= offer.expiresAtMs || expiredByWindow) {
      offer.state = "expired";
      this.clearOfferSecrets(offer);
      throw new ProtocolError("pairing_expired", { field: "pairingId", rule: "ttl" });
    }
    return offer;
  }

  /**
   * v2：处理 pair.pake_start → 生成 shareV/confirmV（prover=手机，verifier=网关）。
   * 每次合法 schema 的 pake_start 计 1 次尝试（即便 shareP 非法/派生失败）；schema 错误不计。
   */
  handlePakeStart(input: unknown): { message: PairPakeVerify } {
    const msg = validatePairPakeStart(input);
    const offer = this.liveOffer(msg.pairingId);
    if (offer.mode !== "pake" || offer.pake === undefined) {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_pake_offer" });
    }
    if (offer.state === "pake_awaiting_confirm") {
      // 未收到 confirmP 的 pending 超过等待窗口后允许重新开始（仍计一次尝试，避免 DoS 永久占位）。
      const pending = offer.pake.pending;
      if (pending !== undefined && this.now() - pending.startedAtMs >= this.pakePendingTimeoutMs) {
        scrubBytes(pending.shareP, pending.shareV, pending.confirmPExpected, pending.pairingSecret);
        offer.pake.pending = undefined;
        offer.state = "pake_offered";
      }
    }
    if (offer.state !== "pake_offered") {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_pake_offered" });
    }
    offer.attempts += 1;
    if (offer.attempts > this.maxAttempts) {
      offer.state = "burned";
      this.clearPakeSecrets(offer);
      throw new ProtocolError("pairing_attempts_exhausted", { field: "pairingId", rule: "attempts" });
    }
    const shareP = b64urlDecode(msg.shareP, { bytes: PAKE.SHARE_BYTES, field: "pair.pake_start.shareP" });
    let zBytes: Uint8Array | undefined;
    let vBytes: Uint8Array | undefined;
    let yBytes: Uint8Array | undefined;
    let kMain: Uint8Array | undefined;
    let kConfirmP: Uint8Array | undefined;
    let kConfirmV: Uint8Array | undefined;
    let kShared: Uint8Array | undefined;
    try {
      const responded = p256.serverRespond({ w0: offer.pake.w0, L: offer.pake.L, shareP });
      yBytes = responded.y;
      zBytes = responded.Z;
      vBytes = responded.V;
      const keys = p256.deriveKeys({
        context: offer.pake.context,
        idProver: Buffer.from(offer.pake.idP, "utf8"),
        idVerifier: Buffer.from(offer.pake.idV, "utf8"),
        w0: offer.pake.w0,
        shareP,
        shareV: responded.shareV,
        Z: responded.Z,
        V: responded.V,
      });
      kMain = keys.K_main;
      kConfirmP = keys.K_confirmP;
      kConfirmV = keys.K_confirmV;
      kShared = keys.K_shared;
      const pairingSecret = derivePairingSecretFromPake(keys.K_shared, offer.pake.context);
      const confirmPExpected = Buffer.from(keys.confirmP);
      const confirmV = Buffer.from(keys.confirmV);
      const shareV = Buffer.from(responded.shareV);
      offer.pake.pending = {
        shareP: Buffer.from(shareP),
        shareV,
        confirmPExpected,
        pairingSecret,
        startedAtMs: this.now(),
      };
      offer.state = "pake_awaiting_confirm";
      return {
        message: {
          v: 2,
          t: "pair",
          step: "pake_verify",
          pairingId: offer.pairingId,
          suite: PAKE_SUITE,
          shareV: b64urlEncode(shareV),
          confirmV: b64urlEncode(confirmV),
        },
      };
    } catch (error) {
      if (error instanceof ProtocolError) throw error;
      // Invalid point/identity/wrong w0 etc. Counted as an attempt; keep state for retry unless burned.
      offer.pake.pending = undefined;
      throw new ProtocolError("pake_failed", { field: "shareP", rule: "pake" });
    } finally {
      scrubBytes(zBytes, vBytes, yBytes, kMain, kConfirmP, kConfirmV, kShared);
    }
  }

  /**
   * v2：校验 pair.pake_confirm 的 confirmP（常量时间）；成功后派生 16B pairingSecret
   * 写入 offer.offerSecret（仅内存），状态 pake_verified，允许 device_hello。
   */
  handlePakeConfirm(input: unknown): void {
    const msg = validatePairPakeConfirm(input);
    const offer = this.liveOffer(msg.pairingId);
    if (offer.mode !== "pake" || offer.pake === undefined || offer.pake.pending === undefined) {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_pake_pending" });
    }
    if (offer.state !== "pake_awaiting_confirm") {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_pake_awaiting_confirm" });
    }
    const pending = offer.pake.pending;
    offer.pake.pending = undefined;
    const received = b64urlDecode(msg.confirmP, { bytes: PAKE.CONFIRM_BYTES, field: "pair.pake_confirm.confirmP" });
    const verified = p256.verifyConfirmation(pending.confirmPExpected, received);
    if (!verified) {
      scrubBytes(pending.shareP, pending.shareV, pending.confirmPExpected, pending.pairingSecret);
      if (offer.attempts >= this.maxAttempts) {
        offer.state = "burned";
        this.clearPakeSecrets(offer);
        throw new ProtocolError("pairing_attempts_exhausted", { field: "pairingId", rule: "attempts" });
      }
      offer.state = "pake_offered";
      throw new ProtocolError("pairing_bad_proof", { field: "pair.pake_confirm.confirmP", rule: "mac" });
    }
    offer.offerSecret = Buffer.from(pending.pairingSecret);
    offer.state = "pake_verified";
    scrubBytes(pending.shareP, pending.shareV, pending.confirmPExpected, pending.pairingSecret);
    if (offer.pake !== undefined) {
      scrubBytes(offer.pake.w0, offer.pake.L, offer.pake.context, offer.pake.salt);
    }
  }

  private clearPakeSecrets(offer: HostOfferState): void {
    if (offer.pake === undefined) return;
    scrubBytes(offer.pake.w0, offer.pake.L, offer.pake.context, offer.pake.salt);
    if (offer.pake.pending !== undefined) {
      scrubBytes(
        offer.pake.pending.shareP,
        offer.pake.pending.shareV,
        offer.pake.pending.confirmPExpected,
        offer.pake.pending.pairingSecret,
      );
    }
    offer.pake.pending = undefined;
  }

  /** 丢弃旧的终态 offer（保留 10 分钟用于 superseded/expired 回复）。 */
  prune(): void {
    const nowMs = this.now();
    const terminal = new Set<HostPairingPhase>(["completed", "expired", "burned", "superseded", "canceled"]);
    for (const [pid, offer] of this.offers) {
      if (terminal.has(offer.state) && nowMs - offer.expiresAtMs > 10 * 60 * 1000) {
        this.offers.delete(pid);
      }
    }
    if (this.offers.size > 256) {
      for (const [pid, offer] of this.offers) {
        if (this.offers.size <= 128) break;
        if (terminal.has(offer.state)) this.offers.delete(pid);
      }
    }
  }

  private consumeAttempt(offer: HostOfferState): void {
    offer.attempts += 1;
    if (offer.attempts > this.maxAttempts) {
      offer.state = "burned";
      throw new ProtocolError("pairing_attempts_exhausted", { field: "pairingId", rule: "attempts" });
    }
  }

  /** 处理 device_hello，生成主机临时密钥并回复 host_hello（含 HMAC 证明）。 */
  handleDeviceHello(input: unknown): { message: PairHostHello } {
    const msg = parsePairDeviceHello(input);
    const offer = this.liveOffer(msg.pairingId);
    const allowed = offer.mode === "pake" ? offer.state === "pake_verified" : offer.state === "offered";
    if (!allowed) {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_offered" });
    }
    // v2 PAKE 尝试已在 pake_start 计数；device_hello 不再额外扣减。
    if (offer.mode !== "pake") this.consumeAttempt(offer);
    const hostEphemeral = assertKeyPairFromFactory(
      this.hostEphemeralKeyPairFactory,
      "hostEphemeralKeyPair",
    );
    const serverNonce = b64urlEncode(
      nonceFromFactory(this.serverNonceFactory, CRYPTO.CONNECTION_NONCE_BYTES, "serverNonce"),
    );
    const material = deriveConnectionKeys({
      role: "host",
      staticPrivateKey: this.identity.keyPair.privateKey,
      ephemeralPrivateKey: hostEphemeral.privateKey,
      peerStaticPublicKey: b64urlDecode(msg.deviceStaticPub, {
        bytes: CRYPTO.PUBLIC_KEY_BYTES,
        field: "deviceStaticPub",
      }),
      peerEphemeralPublicKey: b64urlDecode(msg.deviceEphPub, {
        bytes: CRYPTO.PUBLIC_KEY_BYTES,
        field: "deviceEphPub",
      }),
    });
    const keys = derivePairingKeySchedule(material.mix, offer.offerSecret);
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
    });
    const hostProof = computeProof(keys.hostProofKey, transcript);
    const message: PairHostHello = {
      v: 1,
      t: "pair",
      step: "host_hello",
      suite: ALG_SUITE,
      pairingId: offer.pairingId,
      hostStaticPub: this.identity.hostStaticPub,
      hostEphPub: b64urlEncode(hostEphemeral.publicKey),
      hostFp: this.identity.hostFingerprint,
      serverNonce,
      exp: offer.qr.exp,
      hostProof,
    };
    offer.deviceHello = msg;
    offer.hostEphemeral = hostEphemeral;
    offer.hostHello = message;
    offer.transcript = transcript;
    offer.keys = keys;
    offer.sas = keys.sas;
    offer.phoneConfirmed = false;
    offer.legacyPhoneBlocked = false;
    offer.confirmDeadlineAtMs = offer.requireLocalSasConfirm === true
      ? Math.min(offer.expiresAtMs, this.now() + PAIR_CONFIRM_WINDOW_MS)
      : offer.expiresAtMs;
    offer.state = "awaiting_device_confirm";
    return { message };
  }

  /** 校验 device_confirm 的 HMAC 证明；支持 协议决策-03 的无序首确认与幂等重试。 */
  handleDeviceConfirm(input: unknown): { sas: string } {
    const msg = parsePairDeviceConfirm(input);
    const offer = this.liveOffer(msg.pairingId);
    if (offer.keys === undefined || offer.transcript === undefined) {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_device_confirm" });
    }
    if (offer.state !== "awaiting_device_confirm"
      && offer.state !== "awaiting_sas"
      && offer.state !== "sas_confirmed") {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_device_confirm" });
    }
    if (offer.requireLocalSasConfirm === true
      && offer.localSasConfirmed !== true
      && msg.confirmOrder !== "any") {
      offer.legacyPhoneBlocked = true;
      throw new ProtocolError("pairing_sas_not_confirmed", { field: "pairingId", rule: "local_confirm" });
    }
    if (!verifyProof(offer.keys.deviceProofKey, offer.transcript, msg.deviceProof)) {
      this.consumeAttempt(offer);
      throw new ProtocolError("pairing_bad_proof", { field: "deviceProof", rule: "hmac" });
    }
    offer.sas = offer.keys.sas;
    offer.phoneConfirmed = true;
    if (msg.confirmOrder === "any") offer.peerOrderAgnostic = true;
    if (offer.state === "awaiting_device_confirm") offer.state = "awaiting_sas";
    return { sas: offer.sas };
  }

  /** A1 本机确认；SAS 不一致使 offer 失效（协议决策-03）。 */
  confirmLocalSas(pairingId: string, sas: string): PairingOfferStatus {
    const offer = this.liveOffer(pairingId);
    if (offer.requireLocalSasConfirm !== true) {
      throw new ProtocolError("pairing_state", { field: "requireLocalSasConfirm", rule: "disabled" });
    }
    if (offer.state !== "awaiting_device_confirm"
      && offer.state !== "awaiting_sas"
      && offer.state !== "sas_confirmed") {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_awaiting_device_confirm" });
    }
    if (offer.sas === undefined) {
      throw new ProtocolError("pairing_state", { field: "sas", rule: "not_ready" });
    }
    if (typeof sas !== "string" || !/^[0-9]{6}$/.test(sas)) {
      throw new ProtocolError("pairing_state", { field: "sas", rule: "format" });
    }
    if (!constantTimeEqual(Buffer.from(sas, "ascii"), Buffer.from(offer.sas, "ascii"))) {
      offer.state = "canceled";
      offer.cancelReason = "sas_mismatch";
      this.clearOfferSecrets(offer);
      throw new ProtocolError("pairing_state", { field: "sas", rule: "mismatch" });
    }
    offer.localSasConfirmed = true;
    if (offer.phoneConfirmed === true && offer.state === "awaiting_sas") {
      offer.state = "sas_confirmed";
    }
    return this.getOfferStatus(pairingId);
  }

  markPeerOrderAgnostic(pairingId: string): void {
    const offer = this.liveOffer(pairingId);
    if (!this.isTerminal(offer.state)) offer.peerOrderAgnostic = true;
  }

  markLegacyPhoneBlocked(pairingId: string): void {
    const offer = this.liveOffer(pairingId);
    if (!this.isTerminal(offer.state)) offer.legacyPhoneBlocked = true;
  }

  /** Read-only pair.poll: retransmit policy when applicable, return display status. */
  handlePairPoll(input: unknown): { policy: PairConfirmPolicy | null; status: PairConfirmStatus } {
    const msg = validatePairPoll(input);
    const status = this.getOfferDisplayStatus(msg.pairingId);
    if (!this.isTerminal(status.state)) {
      const offer = this.offers.get(msg.pairingId);
      if (offer !== undefined) offer.peerOrderAgnostic = true;
    }
    return { policy: buildPairConfirmPolicy(status), status: toPairConfirmStatus(status) };
  }

  /** Phone-originated transcript-bound cancel. */
  handlePairCancel(input: unknown): PairConfirmStatus {
    const msg = validatePairCancel(input);
    const offer = this.liveOffer(msg.pairingId);
    if (offer.keys === undefined || offer.transcript === undefined) {
      throw new ProtocolError("pairing_state", { field: "step", rule: "expected_device_hello" });
    }
    if (!verifyProof(offer.keys.deviceProofKey, offer.transcript, msg.deviceProof)) {
      throw new ProtocolError("pairing_bad_proof", { field: "deviceProof", rule: "hmac" });
    }
    offer.state = "canceled";
    offer.cancelReason = "user_phone";
    this.clearOfferSecrets(offer);
    return toPairConfirmStatus(this.getOfferDisplayStatus(offer.pairingId));
  }

  /** PC/card-originated cancel. */
  cancelLocal(pairingId: string, reason: string): PairingOfferStatus {
    const offer = this.liveOffer(pairingId);
    offer.state = "canceled";
    offer.cancelReason = reason;
    this.clearOfferSecrets(offer);
    return this.getOfferDisplayStatus(offer.pairingId);
  }

  /** 主机侧用户确认 SAS 一致。 */
  confirmSas(pairingId: string): void {
    const offer = this.liveOffer(pairingId);
    if (offer.state === "sas_confirmed") return;
    if (offer.state !== "awaiting_sas") {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_awaiting_sas" });
    }
    offer.state = "sas_confirmed";
  }

  /** 生成并加密下发配对载荷；完成后 offer 作废（仅一次）。 */
  finish(pairingId: string): {
    envelope: OuterEnvelope;
    wire: string;
    deviceId: string;
    deviceName: string;
  } {
    const offer = this.liveOffer(pairingId);
    if (offer.requireLocalSasConfirm === true
      && !(offer.phoneConfirmed === true && offer.localSasConfirmed === true)) {
      throw new ProtocolError("pairing_sas_not_confirmed", { field: "state", rule: "both_sides" });
    }
    if (offer.state === "sas_confirmed") {
      // ok
    } else if (offer.state === "awaiting_sas" || offer.state === "awaiting_device_confirm" || offer.state === "offered") {
      throw new ProtocolError("pairing_sas_not_confirmed", { field: "state", rule: "sas" });
    } else {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_sas_confirmed" });
    }
    if (
      offer.keys === undefined
      || offer.deviceHello === undefined
      || offer.hostHello === undefined
    ) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "missing_handshake" });
    }
    const deviceId = this.deviceIdFactory();
    expectId(deviceId, "deviceId");
    if (this.registry.get(deviceId) !== undefined) {
      throw new ProtocolError("device_exists", { field: "deviceId", rule: "duplicate" });
    }
    const tokenRaw = this.relayTokenFactory();
    if (!(tokenRaw instanceof Uint8Array) || tokenRaw.length !== CRYPTO.RELAY_TOKEN_BYTES) {
      throw new ProtocolError("relay_token_invalid", { field: "relayToken", rule: "length" });
    }
    const relayToken = b64urlEncode(tokenRaw);
    const relayTokenHash = hashRelayToken(tokenRaw);
    const payload: PairingPayload = {
      deviceId,
      relayToken,
      hostFingerprint: this.identity.hostFingerprint,
      deviceName: offer.deviceHello.deviceName,
    };
    const inner = validateInnerMessage({
      v: 1,
      id: this.innerIdFactory(),
      kind: "res",
      ok: true,
      result: payload,
      ts: this.now(),
    });
    const nowMs = this.now();
    const channel = new SessionChannel({
      sendKey: offer.keys.responseKey,
      recvKey: offer.keys.requestKey,
      sendKid: offer.keys.kid,
      recvKid: offer.keys.kid,
      ...(this.pairingChannelNoncePrefix === undefined
        ? {}
        : { sendNoncePrefix: this.pairingChannelNoncePrefix }),
      createdAt: this.pairingChannelCreatedAt ?? nowMs,
      now: this.now,
    });
    const sealed = channel.encryptInner(inner, `pair:${offer.pairingId}`);
    const record: DeviceRecord = {
      deviceId,
      deviceStaticPub: offer.deviceHello.deviceStaticPub,
      deviceName: offer.deviceHello.deviceName,
      relayTokenHash,
      pairedAt: nowMs,
      status: "active",
    };
    this.registry.add(record);
    offer.deviceId = deviceId;
    offer.state = "completed";
    offer.sas = undefined;
    offer.localSasConfirmed = false;
    offer.phoneConfirmed = false;
    offer.keys = undefined;
    offer.offerSecret = Buffer.alloc(0);
    offer.hostEphemeral = undefined;
    offer.transcript = undefined;
    this.clearPakeSecrets(offer);
    offer.pake = undefined;
    return {
      envelope: sealed.envelope,
      wire: sealed.wire,
      deviceId,
      deviceName: record.deviceName,
    };
  }
}

// ---------------------------------------------------------------------------
// 配对设备状态机
// ---------------------------------------------------------------------------

export type PairingDeviceOptions = {
  now?: () => number;
  ephemeralKeyPair?: RawKeyPair;
  clientNonce?: Uint8Array;
  pairingChannelNoncePrefix?: Uint8Array;
  pairingChannelCreatedAt?: number;
};

export type PairingDeviceFinishResult = {
  channel: SessionChannel;
  payload: PairingPayload;
  record: PairedDeviceRecord;
  pairingMasterKey: Buffer;
};

export class PairingDevice {
  private readonly qr: QrPayload;
  private readonly identity: DeviceIdentity;
  private readonly now: () => number;
  private readonly injectedEphemeral: RawKeyPair | undefined;
  private readonly injectedClientNonce: Buffer | undefined;
  private readonly pairingChannelNoncePrefix: Buffer | undefined;
  private readonly pairingChannelCreatedAt: number | undefined;
  private state: "created" | "hello_sent" | "awaiting_sas" | "sas_confirmed" | "completed" | "failed" =
    "created";
  private ephemeral: RawKeyPair | undefined;
  private deviceHello: PairDeviceHello | undefined;
  private hostHello: PairHostHello | undefined;
  private transcript: Buffer | undefined;
  private keys: PairingKeySchedule | undefined;

  constructor(qr: QrPayload, identity: DeviceIdentity, options: PairingDeviceOptions = {}) {
    this.qr = validateQrPayload(qr);
    if (this.qr.hostFp !== hostFingerprintFromPublicKey(b64urlDecode(this.qr.hostPub, {
      bytes: CRYPTO.PUBLIC_KEY_BYTES,
      field: "qr.hostPub",
    }))) {
      throw new ProtocolError("pairing_bad_qr", { field: "qr.hostFp", rule: "fingerprint" });
    }
    this.identity = identity;
    this.now = options.now ?? Date.now;
    if (options.ephemeralKeyPair !== undefined) {
      this.injectedEphemeral = assertKeyPair(options.ephemeralKeyPair, "deviceEphemeralKeyPair");
    } else {
      this.injectedEphemeral = undefined;
    }
    if (options.clientNonce !== undefined) {
      if (options.clientNonce.length !== CRYPTO.CONNECTION_NONCE_BYTES) {
        throw new ProtocolError("nonce_invalid", { field: "clientNonce", rule: "length" });
      }
      this.injectedClientNonce = Buffer.from(options.clientNonce);
    } else {
      this.injectedClientNonce = undefined;
    }
    if (options.pairingChannelNoncePrefix !== undefined) {
      if (options.pairingChannelNoncePrefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new ProtocolError("nonce_invalid", { field: "pairingChannelNoncePrefix", rule: "length" });
      }
      this.pairingChannelNoncePrefix = Buffer.from(options.pairingChannelNoncePrefix);
    } else {
      this.pairingChannelNoncePrefix = undefined;
    }
    this.pairingChannelCreatedAt = options.pairingChannelCreatedAt;
  }

  getState(): string {
    return this.state;
  }

  /** 生成 device_hello（首条消息）。 */
  buildDeviceHello(): PairDeviceHello {
    if (this.state !== "created") {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_created" });
    }
    if (this.qr.exp <= Math.floor(this.now() / 1000)) {
      throw new ProtocolError("pairing_expired", { field: "qr.exp", rule: "expired" });
    }
    const ephemeral = this.injectedEphemeral ?? generateX25519KeyPair();
    const nonceRaw = this.injectedClientNonce ?? randomBytesBuffer(CRYPTO.CONNECTION_NONCE_BYTES);
    const clientNonce = b64urlEncode(nonceRaw);
    const message: PairDeviceHello = {
      v: 1,
      t: "pair",
      step: "device_hello",
      suite: ALG_SUITE,
      pairingId: this.qr.pid,
      deviceStaticPub: this.identity.deviceStaticPub,
      deviceEphPub: b64urlEncode(ephemeral.publicKey),
      deviceName: this.identity.name,
      clientNonce,
    };
    this.ephemeral = ephemeral;
    this.deviceHello = message;
    this.state = "hello_sent";
    return message;
  }

  /** 校验 host_hello 的指纹与 HMAC 证明，派生出 SAS。 */
  receiveHostHello(input: unknown): { sas: string } {
    if (this.state !== "hello_sent" || this.ephemeral === undefined || this.deviceHello === undefined) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_hello_sent" });
    }
    const msg = parsePairHostHello(input);
    if (msg.pairingId !== this.qr.pid) {
      this.state = "failed";
      throw new ProtocolError("pairing_bad_proof", { field: "host_hello.pairingId", rule: "binding" });
    }
    if (msg.hostStaticPub !== this.qr.hostPub || msg.hostFp !== this.qr.hostFp) {
      this.state = "failed";
      throw new ProtocolError("host_fingerprint_mismatch", { field: "host_hello.hostFp", rule: "pinned" });
    }
    if (msg.exp !== this.qr.exp) {
      this.state = "failed";
      throw new ProtocolError("pairing_bad_proof", { field: "host_hello.exp", rule: "binding" });
    }
    if (this.qr.exp <= Math.floor(this.now() / 1000)) {
      this.state = "failed";
      throw new ProtocolError("pairing_expired", { field: "qr.exp", rule: "expired" });
    }
    const hostStaticRaw = b64urlDecode(msg.hostStaticPub, {
      bytes: CRYPTO.PUBLIC_KEY_BYTES,
      field: "host_hello.hostStaticPub",
    });
    if (hostFingerprintFromPublicKey(hostStaticRaw) !== this.qr.hostFp) {
      this.state = "failed";
      throw new ProtocolError("host_fingerprint_mismatch", { field: "host_hello.hostStaticPub", rule: "pinned" });
    }
    const hostEphRaw = b64urlDecode(msg.hostEphPub, {
      bytes: CRYPTO.PUBLIC_KEY_BYTES,
      field: "host_hello.hostEphPub",
    });
    const material = deriveConnectionKeys({
      role: "device",
      staticPrivateKey: this.identity.keyPair.privateKey,
      ephemeralPrivateKey: this.ephemeral.privateKey,
      peerStaticPublicKey: hostStaticRaw,
      peerEphemeralPublicKey: hostEphRaw,
    });
    const offerSecret = b64urlDecode(this.qr.offer, {
      bytes: CRYPTO.PAIRING_SECRET_BYTES,
      field: "qr.offer",
    });
    const keys = derivePairingKeySchedule(material.mix, offerSecret);
    const transcript = pairingTranscriptBytes({
      pairingId: this.qr.pid,
      hostStaticPub: msg.hostStaticPub,
      hostEphPub: msg.hostEphPub,
      hostFp: msg.hostFp,
      deviceStaticPub: this.identity.deviceStaticPub,
      deviceEphPub: this.deviceHello.deviceEphPub,
      deviceName: this.identity.name,
      clientNonce: this.deviceHello.clientNonce,
      serverNonce: msg.serverNonce,
      exp: this.qr.exp,
    });
    if (!verifyProof(keys.hostProofKey, transcript, msg.hostProof)) {
      this.state = "failed";
      throw new ProtocolError("pairing_bad_proof", { field: "host_hello.hostProof", rule: "hmac" });
    }
    this.hostHello = msg;
    this.keys = keys;
    this.transcript = transcript;
    this.state = "awaiting_sas";
    return { sas: keys.sas };
  }

  /** 设备侧用户确认 SAS 一致，返回 device_confirm（含设备 HMAC 证明）。 */
  confirmSas(confirmOrder?: "any"): PairDeviceConfirm {
    if (this.state !== "awaiting_sas" || this.keys === undefined || this.transcript === undefined) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_awaiting_sas" });
    }
    const deviceProof = computeProof(this.keys.deviceProofKey, this.transcript);
    const message: PairDeviceConfirm = {
      v: 1,
      t: "pair",
      step: "device_confirm",
      suite: ALG_SUITE,
      pairingId: this.qr.pid,
      deviceProof,
      ...(confirmOrder === "any" ? { confirmOrder: "any" as const } : {}),
    };
    this.state = "sas_confirmed";
    return message;
  }

  /** Validate host confirm_policy; returns it for the caller's capability state. */
  receiveConfirmPolicy(input: unknown): PairConfirmPolicy {
    const msg = validatePairConfirmPolicy(input);
    if (msg.pairingId !== this.qr.pid) {
      throw new ProtocolError("pairing_state", { field: "confirm_policy.pairingId", rule: "binding" });
    }
    return msg;
  }

  /** Validate order-agnostic progress/failure status; no state transition is implied. */
  receiveConfirmStatus(input: unknown): PairConfirmStatus {
    const msg = validatePairConfirmStatus(input);
    if (msg.pairingId !== this.qr.pid) {
      throw new ProtocolError("pairing_state", { field: "confirm_status.pairingId", rule: "binding" });
    }
    return msg;
  }

  /** Read-only keepalive/probe frame; valid once host_hello derived the keys. */
  buildPollFrame(): PairPoll {
    if (this.keys === undefined || this.transcript === undefined) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_host_hello" });
    }
    return { v: 1, t: "pair", step: "poll", pairingId: this.qr.pid };
  }

  /** Transcript-bound cancel frame (does not change local state; caller closes). */
  buildCancelFrame(): PairCancel {
    if (this.state !== "awaiting_sas" && this.state !== "sas_confirmed") {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_sas_stage" });
    }
    if (this.keys === undefined || this.transcript === undefined) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_host_hello" });
    }
    return {
      v: 1,
      t: "pair",
      step: "cancel",
      pairingId: this.qr.pid,
      deviceProof: computeProof(this.keys.deviceProofKey, this.transcript),
    };
  }

  /** 解密主机 finish 信封，校验载荷并返回设备记录（relayToken 只在此处交给调用方存储）。 */
  receiveFinish(input: unknown): PairingDeviceFinishResult {
    if (
      this.state !== "sas_confirmed"
      || this.keys === undefined
      || this.transcript === undefined
      || this.hostHello === undefined
    ) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_sas_confirmed" });
    }
    const channel = new SessionChannel({
      sendKey: this.keys.requestKey,
      recvKey: this.keys.responseKey,
      sendKid: this.keys.kid,
      recvKid: this.keys.kid,
      ...(this.pairingChannelNoncePrefix === undefined
        ? {}
        : { sendNoncePrefix: this.pairingChannelNoncePrefix }),
      createdAt: this.pairingChannelCreatedAt ?? this.now(),
      now: this.now,
    });
    let inner: InnerMessage;
    try {
      if (typeof input === "string" || input instanceof Uint8Array) {
        inner = channel.decryptWire(input, { expectedTo: `pair:${this.qr.pid}` });
      } else {
        inner = channel.decryptEnvelope(input, { expectedTo: `pair:${this.qr.pid}` });
      }
    } catch (error) {
      this.state = "failed";
      throw error;
    }
    if (inner.kind !== "res" || inner.ok !== true) {
      this.state = "failed";
      throw new ProtocolError("pairing_payload_invalid", { field: "finish", rule: "response" });
    }
    const payload = validatePairingPayload(inner.result);
    if (payload.hostFingerprint !== this.qr.hostFp) {
      this.state = "failed";
      throw new ProtocolError("pairing_payload_invalid", {
        field: "result.hostFingerprint",
        rule: "pinned",
      });
    }
    if (payload.deviceName !== this.identity.name) {
      this.state = "failed";
      throw new ProtocolError("pairing_payload_invalid", {
        field: "result.deviceName",
        rule: "requested_name",
      });
    }
    if (payload.hostFingerprint !== this.hostHello.hostFp) {
      this.state = "failed";
      throw new ProtocolError("pairing_payload_invalid", {
        field: "result.hostFingerprint",
        rule: "host_hello",
      });
    }
    const record: PairedDeviceRecord = {
      deviceId: payload.deviceId,
      deviceName: payload.deviceName,
      hostFingerprint: payload.hostFingerprint,
      hostStaticPub: this.qr.hostPub,
      relayUrl: this.qr.relay,
      relayToken: payload.relayToken,
      relayTokenHash: hashRelayToken(payload.relayToken),
      pairedAt: this.now(),
    };
    this.state = "completed";
    return {
      channel,
      payload,
      record,
      pairingMasterKey: Buffer.from(this.keys.pairingMasterKey),
    };
  }
}

// ---------------------------------------------------------------------------
// v2 配对设备（prover：手机/ArkTS 参考实现）
// ---------------------------------------------------------------------------

export type PairingDeviceV2Options = PairingDeviceOptions & {
  /** embedCode=false 时由调用方传入用户输入的 8 位口令。 */
  code?: string;
  /** 仅测试/向量：固定 prover 临时标量 x（生产必须使用随机 clientStart）。 */
  xScalar?: bigint;
};

/**
 * v2 PAKE 设备状态机（prover）：
 * created → pake_start_sent → pake_verified → pake_confirmed → (转 v1 PairingDevice 完成 device_hello/SAS/finish)
 * PAKE 成功后把派生 16B pairingSecret 灌入 v1 `PairingDevice` 的 offerSecret 位置（合成 v1 QR 仅本地使用）。
 */
export class PairingDeviceV2 {
  private readonly invite: PakeQrPayloadV2;
  private readonly identity: DeviceIdentity;
  private readonly now: () => number;
  private readonly xScalar: bigint | undefined;
  private readonly v1Options: PairingDeviceOptions;
  private state:
    | "created"
    | "pake_start_sent"
    | "pake_verified"
    | "pake_confirmed"
    | "failed" = "created";
  private readonly w0: Buffer;
  private readonly w1: Buffer;
  private readonly context: Buffer;
  private readonly idP: string;
  private readonly idV: string;
  private x: Buffer | undefined;
  private shareP: Buffer | undefined;
  private confirmP: Buffer | undefined;
  private pairingSecret: Buffer | undefined;

  constructor(
    inviteValue: unknown,
    identity: DeviceIdentity,
    options: PairingDeviceV2Options = {},
  ) {
    this.invite = validatePakeQrPayloadV2(inviteValue);
    const computed = hostFingerprintFromPublicKey(
      b64urlDecode(this.invite.hostPub, {
        bytes: CRYPTO.PUBLIC_KEY_BYTES,
        field: "qr.hostPub",
      }),
    );
    if (computed !== this.invite.hostFp) {
      throw new ProtocolError("pairing_bad_qr", { field: "qr.hostFp", rule: "fingerprint" });
    }
    this.identity = identity;
    this.now = options.now ?? Date.now;
    this.xScalar = options.xScalar;
    const codeSource = options.code ?? this.invite.code;
    if (codeSource === undefined) {
      throw new ProtocolError("pairing_bad_qr", { field: "code", rule: "required" });
    }
    if (this.invite.exp <= Math.floor(this.now() / 1000)) {
      throw new ProtocolError("pairing_expired", { field: "qr.exp", rule: "expired" });
    }
    const code = normalizePakeCode(codeSource, "code");
    const salt = b64urlDecode(this.invite.pake.salt, {
      bytes: PAKE.SALT_BYTES,
      field: "qr.pake.salt",
    });
    const mhfOutput = derivePakeMhf(code, salt, this.invite.pake.idP, this.invite.pake.idV);
    try {
      const scalars = p256.deriveScalars(mhfOutput);
      this.w0 = Buffer.from(scalars.w0);
      this.w1 = Buffer.from(scalars.w1);
    } catch (error) {
      if (error instanceof ProtocolError) throw error;
      throw new ProtocolError("pake_failed", { field: "code", rule: "derive" });
    } finally {
      scrubBytes(mhfOutput);
    }
    this.idP = this.invite.pake.idP;
    this.idV = this.invite.pake.idV;
    this.context = buildPakeContextFromInvite(this.invite);
    this.v1Options = {
      ...(options.now === undefined ? {} : { now: options.now }),
      ...(options.ephemeralKeyPair === undefined ? {} : { ephemeralKeyPair: options.ephemeralKeyPair }),
      ...(options.clientNonce === undefined ? {} : { clientNonce: options.clientNonce }),
      ...(options.pairingChannelNoncePrefix === undefined
        ? {}
        : { pairingChannelNoncePrefix: options.pairingChannelNoncePrefix }),
      ...(options.pairingChannelCreatedAt === undefined
        ? {}
        : { pairingChannelCreatedAt: options.pairingChannelCreatedAt }),
    };
  }

  getState(): string {
    return this.state;
  }

  /** prover → verifier：pair.pake_start（shareP = x*G + w0*M）。 */
  buildPakeStart(): PairPakeStart {
    if (this.state !== "created") {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_created" });
    }
    if (this.invite.exp <= Math.floor(this.now() / 1000)) {
      this.state = "failed";
      throw new ProtocolError("pairing_expired", { field: "qr.exp", rule: "expired" });
    }
    let shareP: Buffer;
    try {
      const started = this.xScalar === undefined
        ? p256.clientStart(this.w0)
        : p256.__clientStartWithScalar(this.w0, this.xScalar);
      this.x = Buffer.from(started.x);
      this.shareP = Buffer.from(started.shareP);
      shareP = this.shareP;
    } catch (error) {
      if (error instanceof ProtocolError) throw error;
      this.state = "failed";
      throw new ProtocolError("pake_failed", { field: "code", rule: "client_start" });
    }
    this.state = "pake_start_sent";
    return {
      v: 2,
      t: "pair",
      step: "pake_start",
      pairingId: this.invite.pid,
      suite: PAKE_SUITE,
      shareP: b64urlEncode(shareP),
    };
  }

  /** 校验 pair.pake_verify：计算 Z/V/K 并常量时间校验 confirmV；失败立即中止。 */
  receivePakeVerify(input: unknown): { ok: true } {
    if (this.state !== "pake_start_sent" || this.x === undefined || this.shareP === undefined) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_pake_start_sent" });
    }
    const msg = validatePairPakeVerify(input);
    if (msg.pairingId !== this.invite.pid) {
      this.state = "failed";
      throw new ProtocolError("pairing_bad_proof", { field: "pair.pake_verify.pairingId", rule: "binding" });
    }
    if (this.invite.exp <= Math.floor(this.now() / 1000)) {
      this.state = "failed";
      throw new ProtocolError("pairing_expired", { field: "qr.exp", rule: "expired" });
    }
    const shareV = b64urlDecode(msg.shareV, { bytes: PAKE.SHARE_BYTES, field: "pair.pake_verify.shareV" });
    const receivedConfirmV = b64urlDecode(msg.confirmV, {
      bytes: PAKE.CONFIRM_BYTES,
      field: "pair.pake_verify.confirmV",
    });
    let zBytes: Uint8Array | undefined;
    let vBytes: Uint8Array | undefined;
    let kMain: Uint8Array | undefined;
    let kConfirmP: Uint8Array | undefined;
    let kConfirmV: Uint8Array | undefined;
    let kShared: Uint8Array | undefined;
    try {
      const finished = p256.clientFinish({
        w0: this.w0,
        w1: this.w1,
        x: this.x,
        shareV,
      });
      zBytes = finished.Z;
      vBytes = finished.V;
      const keys = p256.deriveKeys({
        context: this.context,
        idProver: Buffer.from(this.idP, "utf8"),
        idVerifier: Buffer.from(this.idV, "utf8"),
        w0: this.w0,
        shareP: this.shareP,
        shareV,
        Z: finished.Z,
        V: finished.V,
      });
      kMain = keys.K_main;
      kConfirmP = keys.K_confirmP;
      kConfirmV = keys.K_confirmV;
      kShared = keys.K_shared;
      const expectedConfirmV = Buffer.from(keys.confirmV);
      const verified = p256.verifyConfirmation(expectedConfirmV, receivedConfirmV);
      scrubBytes(expectedConfirmV);
      if (!verified) {
        this.state = "failed";
        throw new ProtocolError("pairing_bad_proof", { field: "pair.pake_verify.confirmV", rule: "mac" });
      }
      this.confirmP = Buffer.from(keys.confirmP);
      this.pairingSecret = derivePairingSecretFromPake(keys.K_shared, this.context);
      this.state = "pake_verified";
      return { ok: true };
    } catch (error) {
      if (error instanceof ProtocolError) throw error;
      this.state = "failed";
      throw new ProtocolError("pake_failed", { field: "pair.pake_verify", rule: "pake" });
    } finally {
      scrubBytes(zBytes, vBytes, kMain, kConfirmP, kConfirmV, kShared, shareV, receivedConfirmV);
    }
  }

  /** prover → verifier：pair.pake_confirm（confirmP）。 */
  buildPakeConfirm(): PairPakeConfirm {
    if (this.state !== "pake_verified" || this.confirmP === undefined) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_pake_verified" });
    }
    const confirmP = this.confirmP;
    this.confirmP = undefined;
    this.state = "pake_confirmed";
    return {
      v: 2,
      t: "pair",
      step: "pake_confirm",
      pairingId: this.invite.pid,
      suite: PAKE_SUITE,
      confirmP: b64urlEncode(confirmP),
    };
  }

  /** 校验并返回 host 的 pair.pake_error；收到即把状态置 failed。 */
  receivePakeError(input: unknown): PairPakeError {
    const msg = validatePairPakeError(input);
    if (msg.pairingId === this.invite.pid) this.state = "failed";
    return msg;
  }

  /**
   * PAKE 成功且已发送/待发送 pake_confirm 后，返回 v1 兼容的 PairingDevice
   * （合成 v1 QR 的 offer = b64url(pairingSecret)，仅内存，不发送）。
   */
  createV1HandshakeDevice(): PairingDevice {
    if (this.state !== "pake_confirmed" || this.pairingSecret === undefined) {
      throw new ProtocolError("pairing_state", { field: "state", rule: "expected_pake_confirmed" });
    }
    const synthetic: QrPayload = {
      v: 1,
      relay: this.invite.relay,
      pid: this.invite.pid,
      offer: b64urlEncode(this.pairingSecret),
      hostPub: this.invite.hostPub,
      hostFp: this.invite.hostFp,
      exp: this.invite.exp,
    };
    return new PairingDevice(synthetic, this.identity, this.v1Options);
  }
}

// ---------------------------------------------------------------------------
// 重连握手（静态身份 + 临时 ECDH 双向认证）
// ---------------------------------------------------------------------------

export type ReconnectHostOptions = {
  ephemeralKeyPairFactory?: () => RawKeyPair;
  connIdFactory?: () => string;
  now?: () => number;
  sendNoncePrefix?: Uint8Array;
  createdAt?: number;
  allowDeviceNameChange?: (deviceId: string, newName: string) => boolean;
};

export type ReconnectHostResult = {
  message: HsHostFinish;
  channel: SessionChannel;
  material: ConnectionKeyMaterial;
  device: DeviceRecord;
  nameChanged: boolean;
};

export class ReconnectHost {
  private readonly identity: HostIdentity;
  private readonly registry: DeviceRegistry;
  private readonly now: () => number;
  private readonly ephemeralKeyPairFactory: () => RawKeyPair;
  private readonly connIdFactory: () => string;
  private readonly sendNoncePrefix: Buffer | undefined;
  private readonly createdAt: number | undefined;
  private readonly allowDeviceNameChange: ((deviceId: string, newName: string) => boolean) | undefined;
  private state: "idle" | "hello_sent" | "finish_sent" | "failed" = "idle";
  private connId: string | undefined;
  private hostEphemeral: RawKeyPair | undefined;

  constructor(identity: HostIdentity, registry: DeviceRegistry, options: ReconnectHostOptions = {}) {
    this.identity = identity;
    this.registry = registry;
    this.now = options.now ?? Date.now;
    this.ephemeralKeyPairFactory = options.ephemeralKeyPairFactory ?? generateX25519KeyPair;
    this.connIdFactory = options.connIdFactory ?? randomId;
    if (options.sendNoncePrefix !== undefined) {
      if (options.sendNoncePrefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new ProtocolError("nonce_invalid", { field: "sendNoncePrefix", rule: "length" });
      }
      this.sendNoncePrefix = Buffer.from(options.sendNoncePrefix);
    } else {
      this.sendNoncePrefix = undefined;
    }
    this.createdAt = options.createdAt;
    this.allowDeviceNameChange = options.allowDeviceNameChange;
  }

  getState(): string {
    return this.state;
  }

  /** 主机发送 host_hello（每次连接生成新临时密钥）。 */
  start(): HsHostHello {
    if (this.state !== "idle") {
      throw new ProtocolError("handshake_state", { field: "state", rule: "expected_idle" });
    }
    const hostEphemeral = assertKeyPairFromFactory(this.ephemeralKeyPairFactory, "hostEphemeralKeyPair");
    const connId = this.connIdFactory();
    expectId(connId, "connId");
    const message: HsHostHello = {
      v: 1,
      t: "hs",
      step: "host_hello",
      suite: ALG_SUITE,
      connId,
      hostStaticPub: this.identity.hostStaticPub,
      hostEphPub: b64urlEncode(hostEphemeral.publicKey),
      hostFp: this.identity.hostFingerprint,
    };
    this.hostEphemeral = hostEphemeral;
    this.connId = connId;
    this.state = "hello_sent";
    return message;
  }

  /** 校验设备身份 / 设备静态公钥 / 名字 / HMAC 证明；成功则派生新连接密钥。 */
  onDeviceHello(input: unknown): ReconnectHostResult {
    if (this.state !== "hello_sent" || this.hostEphemeral === undefined || this.connId === undefined) {
      throw new ProtocolError("handshake_state", { field: "state", rule: "expected_hello_sent" });
    }
    const msg = parseHsDeviceHello(input);
    if (msg.connId !== this.connId) {
      this.state = "failed";
      throw new ProtocolError("device_proof_invalid", { field: "connId", rule: "binding" });
    }
    let record: DeviceRecord;
    try {
      record = this.registry.requireActive(msg.deviceId);
    } catch (error) {
      this.state = "failed";
      throw error;
    }
    if (record.deviceStaticPub !== msg.deviceStaticPub) {
      this.state = "failed";
      throw new ProtocolError("device_key_mismatch", { field: "deviceStaticPub", rule: "registered" });
    }
    let nameChanged = false;
    if (record.deviceName !== msg.deviceName) {
      const allowed = this.allowDeviceNameChange?.(msg.deviceId, msg.deviceName) ?? false;
      if (!allowed) {
        this.state = "failed";
        throw new ProtocolError("device_name_changed", { field: "deviceName", rule: "registered" });
      }
      this.registry.updateDeviceName(msg.deviceId, msg.deviceName);
      nameChanged = true;
    }
    const material = deriveConnectionKeys({
      role: "host",
      staticPrivateKey: this.identity.keyPair.privateKey,
      ephemeralPrivateKey: this.hostEphemeral.privateKey,
      peerStaticPublicKey: b64urlDecode(msg.deviceStaticPub, {
        bytes: CRYPTO.PUBLIC_KEY_BYTES,
        field: "deviceStaticPub",
      }),
      peerEphemeralPublicKey: b64urlDecode(msg.deviceEphPub, {
        bytes: CRYPTO.PUBLIC_KEY_BYTES,
        field: "deviceEphPub",
      }),
    });
    const transcript = reconnectTranscriptBytes({
      connId: this.connId,
      hostStaticPub: this.identity.hostStaticPub,
      hostEphPub: b64urlEncode(this.hostEphemeral.publicKey),
      deviceId: msg.deviceId,
      deviceStaticPub: msg.deviceStaticPub,
      deviceEphPub: msg.deviceEphPub,
      deviceName: msg.deviceName,
    });
    if (!verifyProof(material.deviceProofKey, transcript, msg.deviceProof)) {
      this.state = "failed";
      throw new ProtocolError("device_proof_invalid", { field: "deviceProof", rule: "hmac" });
    }
    const hostProof = computeProof(material.hostProofKey, transcript);
    const channel = createHostChannel(material, {
      ...(this.sendNoncePrefix === undefined ? {} : { sendNoncePrefix: this.sendNoncePrefix }),
      createdAt: this.createdAt ?? this.now(),
      now: this.now,
    });
    const message: HsHostFinish = {
      v: 1,
      t: "hs",
      step: "finish",
      suite: ALG_SUITE,
      connId: this.connId,
      kid: material.kid,
      hostProof,
    };
    this.state = "finish_sent";
    return {
      message,
      channel,
      material,
      device: this.registry.get(msg.deviceId) ?? record,
      nameChanged,
    };
  }
}

export type ReconnectDeviceOptions = {
  now?: () => number;
  ephemeralKeyPair?: RawKeyPair;
  sendNoncePrefix?: Uint8Array;
  createdAt?: number;
};

export type ReconnectDeviceResult = {
  channel: SessionChannel;
  material: ConnectionKeyMaterial;
  hostFingerprint: string;
};

export class ReconnectDevice {
  private readonly identity: DeviceIdentity;
  private readonly record: PairedDeviceRecord;
  private readonly now: () => number;
  private readonly injectedEphemeral: RawKeyPair | undefined;
  private readonly sendNoncePrefix: Buffer | undefined;
  private readonly createdAt: number | undefined;
  private state: "idle" | "sent_device_hello" | "authenticated" | "failed" = "idle";
  private connId: string | undefined;
  private transcript: Buffer | undefined;
  private material: ConnectionKeyMaterial | undefined;

  constructor(identity: DeviceIdentity, record: PairedDeviceRecord, options: ReconnectDeviceOptions = {}) {
    expectId(record.deviceId, "record.deviceId");
    b64urlDecode(record.hostFingerprint, {
      bytes: CRYPTO.FINGERPRINT_BYTES,
      field: "record.hostFingerprint",
    });
    const hostPubRaw = b64urlDecode(record.hostStaticPub, {
      bytes: CRYPTO.PUBLIC_KEY_BYTES,
      field: "record.hostStaticPub",
    });
    if (hostFingerprintFromPublicKey(hostPubRaw) !== record.hostFingerprint) {
      throw new ProtocolError("host_fingerprint_mismatch", { field: "record.hostFingerprint", rule: "pub" });
    }
    if (record.deviceName !== identity.name) {
      throw new ProtocolError("device_name_changed", { field: "record.deviceName", rule: "identity" });
    }
    this.identity = identity;
    this.record = record;
    this.now = options.now ?? Date.now;
    if (options.ephemeralKeyPair !== undefined) {
      this.injectedEphemeral = assertKeyPair(options.ephemeralKeyPair, "deviceEphemeralKeyPair");
    } else {
      this.injectedEphemeral = undefined;
    }
    if (options.sendNoncePrefix !== undefined) {
      if (options.sendNoncePrefix.length !== CRYPTO.NONCE_PREFIX_BYTES) {
        throw new ProtocolError("nonce_invalid", { field: "sendNoncePrefix", rule: "length" });
      }
      this.sendNoncePrefix = Buffer.from(options.sendNoncePrefix);
    } else {
      this.sendNoncePrefix = undefined;
    }
    this.createdAt = options.createdAt;
  }

  getState(): string {
    return this.state;
  }

  /** 校验主机指纹并生成 device_hello（含 HMAC 证明）。 */
  onHostHello(input: unknown): HsDeviceHello {
    if (this.state !== "idle") {
      throw new ProtocolError("handshake_state", { field: "state", rule: "expected_idle" });
    }
    const msg = parseHsHostHello(input);
    if (msg.hostStaticPub !== this.record.hostStaticPub || msg.hostFp !== this.record.hostFingerprint) {
      this.state = "failed";
      throw new ProtocolError("host_fingerprint_mismatch", { field: "host_hello.hostFp", rule: "pinned" });
    }
    const hostStaticRaw = b64urlDecode(msg.hostStaticPub, {
      bytes: CRYPTO.PUBLIC_KEY_BYTES,
      field: "host_hello.hostStaticPub",
    });
    if (hostFingerprintFromPublicKey(hostStaticRaw) !== this.record.hostFingerprint) {
      this.state = "failed";
      throw new ProtocolError("host_fingerprint_mismatch", { field: "host_hello.hostStaticPub", rule: "pinned" });
    }
    const hostEphRaw = b64urlDecode(msg.hostEphPub, {
      bytes: CRYPTO.PUBLIC_KEY_BYTES,
      field: "host_hello.hostEphPub",
    });
    const ephemeral = this.injectedEphemeral ?? generateX25519KeyPair();
    const material = deriveConnectionKeys({
      role: "device",
      staticPrivateKey: this.identity.keyPair.privateKey,
      ephemeralPrivateKey: ephemeral.privateKey,
      peerStaticPublicKey: hostStaticRaw,
      peerEphemeralPublicKey: hostEphRaw,
    });
    const transcript = reconnectTranscriptBytes({
      connId: msg.connId,
      hostStaticPub: msg.hostStaticPub,
      hostEphPub: msg.hostEphPub,
      deviceId: this.record.deviceId,
      deviceStaticPub: this.identity.deviceStaticPub,
      deviceEphPub: b64urlEncode(ephemeral.publicKey),
      deviceName: this.identity.name,
    });
    const deviceProof = computeProof(material.deviceProofKey, transcript);
    const message: HsDeviceHello = {
      v: 1,
      t: "hs",
      step: "device_hello",
      suite: ALG_SUITE,
      connId: msg.connId,
      deviceId: this.record.deviceId,
      deviceStaticPub: this.identity.deviceStaticPub,
      deviceEphPub: b64urlEncode(ephemeral.publicKey),
      deviceName: this.identity.name,
      deviceProof,
    };
    this.connId = msg.connId;
    this.transcript = transcript;
    this.material = material;
    this.state = "sent_device_hello";
    return message;
  }

  /** 校验主机 finish 证明，派生并返回新的会话通道（请求/响应方向密钥）。 */
  onHostFinish(input: unknown): ReconnectDeviceResult {
    if (
      this.state !== "sent_device_hello"
      || this.material === undefined
      || this.transcript === undefined
      || this.connId === undefined
    ) {
      throw new ProtocolError("handshake_state", { field: "state", rule: "expected_sent_device_hello" });
    }
    const msg = parseHsHostFinish(input);
    if (msg.connId !== this.connId) {
      this.state = "failed";
      throw new ProtocolError("host_proof_invalid", { field: "connId", rule: "binding" });
    }
    if (msg.kid !== this.material.kid) {
      this.state = "failed";
      throw new ProtocolError("kid_mismatch", { field: "kid", rule: "derived" });
    }
    if (!verifyProof(this.material.hostProofKey, this.transcript, msg.hostProof)) {
      this.state = "failed";
      throw new ProtocolError("host_proof_invalid", { field: "hostProof", rule: "hmac" });
    }
    const channel = createDeviceChannel(this.material, {
      ...(this.sendNoncePrefix === undefined ? {} : { sendNoncePrefix: this.sendNoncePrefix }),
      createdAt: this.createdAt ?? this.now(),
      now: this.now,
    });
    this.state = "authenticated";
    return { channel, material: this.material, hostFingerprint: this.record.hostFingerprint };
  }
}
