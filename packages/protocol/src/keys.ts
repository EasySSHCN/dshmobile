import {
  createHash,
  createHmac,
  createPrivateKey,
  createPublicKey,
  diffieHellman,
  generateKeyPairSync,
  hkdfSync,
  type KeyObject,
} from "node:crypto";
import {
  CRYPTO,
  KDF_INFO,
} from "./constants.js";
import {
  b64urlDecode,
  b64urlEncode,
  concatBytes,
  constantTimeEqual,
  randomBytesBuffer,
  utf8Encode,
} from "./encoding.js";
import { ProtocolError } from "./errors.js";

/** 原始 32 字节 X25519 密钥对。 */
export type RawKeyPair = {
  privateKey: Buffer;
  publicKey: Buffer;
};

const X25519_SPKI_PREFIX = Buffer.from("302a300506032b656e032100", "hex");
const X25519_PKCS8_PREFIX = Buffer.from("302e020100300506032b656e04220420", "hex");

function keyBytes(input: Uint8Array, name: string): Buffer {
  if (!(input instanceof Uint8Array) || input.length !== CRYPTO.KEY_BYTES) {
    throw new ProtocolError("key_invalid", { field: name, rule: "x25519_length" });
  }
  return Buffer.from(input);
}

function publicKeyObject(raw: Uint8Array): KeyObject {
  const pub = keyBytes(raw, "publicKey");
  return createPublicKey({
    key: Buffer.concat([X25519_SPKI_PREFIX, pub]),
    format: "der",
    type: "spki",
  });
}

function privateKeyObject(raw: Uint8Array): KeyObject {
  const priv = keyBytes(raw, "privateKey");
  return createPrivateKey({
    key: Buffer.concat([X25519_PKCS8_PREFIX, priv]),
    format: "der",
    type: "pkcs8",
  });
}

function exportDer(key: KeyObject, type: "spki" | "pkcs8"): Buffer {
  const der = key.export({ format: "der", type });
  if (!Buffer.isBuffer(der)) {
    throw new ProtocolError("key_invalid", { field: "key", rule: "der_export" });
  }
  return Buffer.from(der);
}

/** 生成 X25519 密钥对（随机源为 Node crypto CSPRNG）。 */
export function generateX25519KeyPair(): RawKeyPair {
  const { publicKey, privateKey } = generateKeyPairSync("x25519");
  const pubDer = exportDer(publicKey, "spki");
  const privDer = exportDer(privateKey, "pkcs8");
  return {
    privateKey: Buffer.from(privDer.subarray(privDer.length - CRYPTO.KEY_BYTES)),
    publicKey: Buffer.from(pubDer.subarray(pubDer.length - CRYPTO.KEY_BYTES)),
  };
}

/** 由 32 字节 X25519 私钥推导公钥。 */
export function x25519PublicFromPrivate(privateKey: Uint8Array): Buffer {
  const pubDer = exportDer(createPublicKey(privateKeyObject(privateKey)), "spki");
  return Buffer.from(pubDer.subarray(pubDer.length - CRYPTO.KEY_BYTES));
}

/** X25519 ECDH；对全零共享秘密抛错（低阶点）。 */
export function x25519SharedSecret(privateKey: Uint8Array, publicKey: Uint8Array): Buffer {
  let shared: Buffer;
  try {
    shared = diffieHellman({
      privateKey: privateKeyObject(privateKey),
      publicKey: publicKeyObject(publicKey),
    });
  } catch {
    throw new ProtocolError("key_invalid", { field: "publicKey", rule: "x25519_dh" });
  }
  if (shared.length !== CRYPTO.KEY_BYTES) {
    throw new ProtocolError("key_invalid", { field: "shared", rule: "x25519_dh_length" });
  }
  let allZero = true;
  for (const byte of shared) {
    if (byte !== 0) {
      allZero = false;
      break;
    }
  }
  if (allZero) {
    throw new ProtocolError("key_invalid", { field: "shared", rule: "x25519_low_order" });
  }
  return Buffer.from(shared);
}

export function hkdfSha256(
  ikm: Uint8Array,
  salt: Uint8Array,
  info: string | Uint8Array,
  length: number,
): Buffer {
  if (!Number.isSafeInteger(length) || length <= 0 || length > 8160) {
    throw new ProtocolError("key_invalid", { field: "length", rule: "hkdf_length" });
  }
  const infoBytes = typeof info === "string" ? utf8Encode(info, "info") : Buffer.from(info);
  try {
    const out = hkdfSync("sha256", Buffer.from(ikm), Buffer.from(salt), infoBytes, length);
    if (out.byteLength !== length) {
      throw new Error("unexpected length");
    }
    return Buffer.from(out);
  } catch {
    throw new ProtocolError("key_invalid", { field: "ikm", rule: "hkdf" });
  }
}

export function hmacSha256(key: Uint8Array, data: Uint8Array): Buffer {
  if (!(key instanceof Uint8Array) || key.length === 0) {
    throw new ProtocolError("key_invalid", { field: "key", rule: "hmac_key" });
  }
  return createHmac("sha256", Buffer.from(key)).update(Buffer.from(data)).digest();
}

export function sha256(data: Uint8Array): Buffer {
  return createHash("sha256").update(Buffer.from(data)).digest();
}

/** 公钥指纹：SHA-256(pub) 截断前 16 字节，base64url 无填充。 */
export function hostFingerprintFromPublicKey(publicKey: Uint8Array): string {
  return b64urlEncode(sha256(keyBytes(publicKey, "publicKey")).subarray(0, CRYPTO.FINGERPRINT_BYTES));
}

export function hostFingerprintFromPublicKeyB64(publicKey: string): string {
  return hostFingerprintFromPublicKey(b64urlDecode(publicKey, { bytes: 32, field: "publicKey" }));
}

export type ConnectionKeyDerivationInput = {
  role: "host" | "device";
  staticPrivateKey: Uint8Array;
  ephemeralPrivateKey: Uint8Array;
  peerStaticPublicKey: Uint8Array;
  peerEphemeralPublicKey: Uint8Array;
};

export type ConnectionKeyMaterial = {
  role: "host" | "device";
  /** DH(e,e) || DH(s,e) || DH(e,s)，共 96 字节。 */
  mix: Buffer;
  master: Buffer;
  /** 请求方向密钥：device -> host。 */
  requestKey: Buffer;
  /** 响应方向密钥：host -> device。 */
  responseKey: Buffer;
  hostProofKey: Buffer;
  deviceProofKey: Buffer;
  kid: string;
};

/**
 * §4.2 连接密钥派生：
 *   ikm = DH(e,e) || DH(s,e) || DH(e,s)
 *   master = HKDF-SHA256(ikm, "dsh-mobile/v1|hkdf-salt", "dsh-mobile/v1|e2e|handshake", 32)
 *   requestKey  = HKDF-SHA256(master, salt, "dsh-mobile/v1|e2e|key|request", 32)
 *   responseKey = HKDF-SHA256(master, salt, "dsh-mobile/v1|e2e|key|response", 32)
 *   kid = "k_" + base64url(HKDF-SHA256(master, salt, "dsh-mobile/v1|e2e|kid", 9))
 *
 * 角色定义：
 *   host   : se = DH(hostStatic, deviceEph)，es = DH(hostEph, deviceStatic)
 *   device : se = DH(deviceEph, hostStatic)，es = DH(deviceStatic, hostEph)
 * 因此两端得到相同的 se / es 顺序。
 */
export function deriveConnectionKeys(input: ConnectionKeyDerivationInput): ConnectionKeyMaterial {
  const ee = x25519SharedSecret(input.ephemeralPrivateKey, input.peerEphemeralPublicKey);
  let se: Buffer;
  let es: Buffer;
  if (input.role === "host") {
    se = x25519SharedSecret(input.staticPrivateKey, input.peerEphemeralPublicKey);
    es = x25519SharedSecret(input.ephemeralPrivateKey, input.peerStaticPublicKey);
  } else {
    se = x25519SharedSecret(input.ephemeralPrivateKey, input.peerStaticPublicKey);
    es = x25519SharedSecret(input.staticPrivateKey, input.peerEphemeralPublicKey);
  }
  const mix = concatBytes(ee, se, es);
  const salt = utf8Encode(KDF_INFO.SALT, "salt");
  const master = hkdfSha256(mix, salt, utf8Encode(KDF_INFO.HANDSHAKE_MASTER, "info"), 32);
  const requestKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.REQUEST_KEY, "info"), 32);
  const responseKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.RESPONSE_KEY, "info"), 32);
  const hostProofKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.HOST_PROOF_KEY, "info"), 32);
  const deviceProofKey = hkdfSha256(master, salt, utf8Encode(KDF_INFO.DEVICE_PROOF_KEY, "info"), 32);
  const kid = "k_" + b64urlEncode(
    hkdfSha256(master, salt, utf8Encode(KDF_INFO.KID, "info"), KDF_INFO.KID_BYTES),
  );
  return {
    role: input.role,
    mix,
    master,
    requestKey,
    responseKey,
    hostProofKey,
    deviceProofKey,
    kid,
  };
}

/**
 * 握手 transcript 编码：域 + 字段按顺序做 4 字节大端长度前缀 + UTF-8 字节。
 * 跨语言可复算，不依赖 JSON 键顺序或转义差异。
 */
export function encodeTranscript(domain: string, fields: readonly string[]): Buffer {
  const parts: Buffer[] = [];
  for (const field of [domain, ...fields]) {
    const bytes = utf8Encode(field, "transcript");
    if (bytes.length > 0xffffffff) {
      throw new ProtocolError("limit_exceeded", { field: "transcript", rule: "length" });
    }
    const len = Buffer.alloc(4);
    len.writeUInt32BE(bytes.length, 0);
    parts.push(len, bytes);
  }
  return Buffer.concat(parts);
}

export function computeProof(proofKey: Uint8Array, transcript: Uint8Array): string {
  return b64urlEncode(hmacSha256(proofKey, transcript));
}

export function verifyProof(
  proofKey: Uint8Array,
  transcript: Uint8Array,
  proofB64: string,
): boolean {
  let provided: Buffer;
  try {
    provided = b64urlDecode(proofB64, { bytes: CRYPTO.PROOF_BYTES, field: "proof" });
  } catch {
    return false;
  }
  const expected = hmacSha256(proofKey, transcript);
  return constantTimeEqual(provided, expected);
}

export function generateRelayToken(bytesFactory: () => Uint8Array = () => randomBytesBuffer(CRYPTO.RELAY_TOKEN_BYTES)): string {
  const raw = bytesFactory();
  if (!(raw instanceof Uint8Array) || raw.length !== CRYPTO.RELAY_TOKEN_BYTES) {
    throw new ProtocolError("relay_token_invalid", { field: "relayToken", rule: "length" });
  }
  return b64urlEncode(raw);
}

export function decodeRelayToken(token: string): Buffer {
  try {
    return b64urlDecode(token, { bytes: CRYPTO.RELAY_TOKEN_BYTES, field: "relayToken" });
  } catch {
    throw new ProtocolError("relay_token_invalid", { field: "relayToken", rule: "base64url" });
  }
}

/** 中继/注册表只保存这个哈希。格式：base64url(SHA-256("dsh-mobile/v1|relay-token|" || tokenRaw))。 */
export function hashRelayToken(token: string | Uint8Array): string {
  const raw = typeof token === "string" ? decodeRelayToken(token) : (() => {
    if (!(token instanceof Uint8Array) || token.length !== CRYPTO.RELAY_TOKEN_BYTES) {
      throw new ProtocolError("relay_token_invalid", { field: "relayToken", rule: "length" });
    }
    return Buffer.from(token);
  })();
  const domain = utf8Encode(KDF_INFO.RELAY_TOKEN_HASH, "domain");
  return b64urlEncode(sha256(concatBytes(domain, raw)));
}

export function verifyRelayToken(token: string | Uint8Array, expectedHash: string): boolean {
  try {
    const computed = decodeRelayTokenHash(hashRelayToken(token));
    const expected = decodeRelayTokenHash(expectedHash);
    return constantTimeEqual(computed, expected);
  } catch {
    return false;
  }
}

function decodeRelayTokenHash(hash: string): Buffer {
  return b64urlDecode(hash, { bytes: 32, field: "relayTokenHash" });
}
