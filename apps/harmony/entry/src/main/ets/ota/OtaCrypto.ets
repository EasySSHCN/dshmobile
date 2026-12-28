/**
 * OtaCrypto：OTA 清单验签的编码/密钥文档/灰度桶纯逻辑（不依赖系统 Kit，主机可测）。
 *
 * 依据 p57 `ota/lib/signing.mjs`、`client-rules.mjs`：
 *  - `.sig` 是 64 字节 Ed25519 原始签名的标准 base64，恰好 88 个 ASCII 字符（末尾一个 '='），
 *    无空白/换行；解码必须严格（字符集、长度、canonical 重编码一致）。
 *  - 公钥文档字段 schema/algorithm/keyId/publicKey(raw 32B base64)/publicKeySpkiDerBase64 等；
 *    keyId = "dshmobile-ota-ed25519-" + sha256(rawPubKey).hex.slice(0,16)。
 *  - 灰度桶 bucket = uint32_be(sha256(utf8(installId))[0..3]) % 100（只依赖 installId）。
 *
 * Ed25519 验签本体在 services/OtaService.ets 用 CryptoArchitectureKit（Ed25519 自 API 11 支持），
 * 主机测试用 Node crypto 适配器注入；本文件只做严格编码与文档校验。
 */
import { base64Decode, base64Encode, bytesToHex, utf8Encode } from '../model/Protocol';
import { nobleSha256 } from '../crypto/NobleHashes';

export const OTA_SIGNATURE_BYTES: number = 64;
export const OTA_SIGNATURE_BASE64_LENGTH: number = 88;
export const OTA_PUBLIC_KEY_BYTES: number = 32;
export const OTA_KEY_ID_PREFIX: string = 'dshmobile-ota-ed25519-';
export const OTA_PUBKEY_SCHEMA_ID: string = 'dshmobile-ota-pubkey-v1';
/** Ed25519 X.509 SPKI DER 前缀（RFC 8410）：302a300506032b6570032100 + 32B raw。 */
export const OTA_ED25519_SPKI_PREFIX_HEX: string = '302a300506032b6570032100';

/** 公钥文档（与 p57 manifest-pubkey.json 同形；生产公钥已在 OtaTrustConfig 中 active 内置）。 */
export interface OtaPublicKeyDoc {
  schema: string;
  algorithm: string;
  keyId: string;
  publicKey: string;
  publicKeyEncoding?: string;
  publicKeySpkiDerBase64?: string;
  signatureEncoding?: string;
  signatureBytes?: number;
}

export interface OtaBase64Result {
  ok: boolean;
  reason: string;
  bytes: Uint8Array;
}

export interface OtaKeyDocResult {
  ok: boolean;
  errors: string[];
  raw: Uint8Array;
}

function failBase64(reason: string): OtaBase64Result {
  return { ok: false, reason: reason, bytes: new Uint8Array(0) };
}

function base64CharsetValid(text: string): boolean {
  for (let i: number = 0; i < text.length; i++) {
    const c: string = text.charAt(i);
    const isAlpha: boolean = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
    if (!(isAlpha || c === '+' || c === '/' || c === '=')) { return false; }
  }
  return true;
}

/**
 * 严格标准 base64：长度非空且 4 的倍数、仅标准字符、可解码、重编码逐字一致（拒绝非规范尾比特）、
 * 解码字节数必须等于 expectedBytes。失败原因：signature_encoding_invalid / signature_length_invalid。
 */
export function decodeStrictOtaBase64(text: string, expectedBytes: number): OtaBase64Result {
  if (typeof text !== 'string' || text.length === 0 || text.length % 4 !== 0 || !base64CharsetValid(text)) {
    return failBase64('signature_encoding_invalid');
  }
  let raw: Uint8Array;
  try {
    raw = base64Decode(text, false);
  } catch (e) {
    return failBase64('signature_encoding_invalid');
  }
  if (base64Encode(raw) !== text) {
    return failBase64('signature_encoding_invalid');
  }
  if (raw.length !== expectedBytes) {
    return failBase64('signature_length_invalid');
  }
  return { ok: true, reason: '', bytes: raw };
}

/** 校验 `.sig` 文本（严格 88 字符）并解出 64B 原始签名；与 p57 verifyBytes 的编码判定一致。 */
export function decodeOtaSignature(sigBase64: string): OtaBase64Result {
  if (typeof sigBase64 !== 'string') {
    return failBase64('signature_encoding_invalid');
  }
  if (sigBase64.length !== OTA_SIGNATURE_BASE64_LENGTH) {
    let reason: string = 'signature_encoding_invalid';
    if (base64CharsetValid(sigBase64) && sigBase64.length % 4 === 0) {
      reason = 'signature_length_invalid';
    }
    return failBase64(reason);
  }
  return decodeStrictOtaBase64(sigBase64, OTA_SIGNATURE_BYTES);
}

/** 32B raw 公钥 base64 → SPKI DER（44B）base64。 */
export function otaSpkiDerBase64FromRaw(rawBase64: string): string {
  const rawResult: OtaBase64Result = decodeStrictOtaBase64(rawBase64, OTA_PUBLIC_KEY_BYTES);
  const out: Uint8Array = new Uint8Array(12 + OTA_PUBLIC_KEY_BYTES);
  const prefix: number[] = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00];
  for (let i: number = 0; i < prefix.length; i++) { out[i] = prefix[i]; }
  if (rawResult.ok) { out.set(rawResult.bytes, 12); }
  return base64Encode(out);
}

export function otaKeyIdFromRawPublicKey(raw: Uint8Array): string {
  const digest: Uint8Array = nobleSha256(raw);
  return OTA_KEY_ID_PREFIX + bytesToHex(digest).substring(0, 16);
}

/** 校验公钥文档（p57 validatePublicKeyDocument 子集）：字段、raw 32B、SPKI 一致、keyId 指纹一致。 */
export function validateOtaPublicKeyDocument(doc: OtaPublicKeyDoc): OtaKeyDocResult {
  const errors: string[] = [];
  if (doc === null || doc === undefined || typeof doc !== 'object') {
    return { ok: false, errors: ['pubkey_not_object'], raw: new Uint8Array(0) };
  }
  if (doc.schema !== OTA_PUBKEY_SCHEMA_ID) { errors.push('pubkey_schema_invalid'); }
  if (doc.algorithm !== 'Ed25519') { errors.push('pubkey_algorithm_invalid'); }
  if (doc.signatureEncoding !== undefined && doc.signatureEncoding !== 'base64') {
    errors.push('pubkey_sig_encoding_invalid');
  }
  if (doc.signatureBytes !== undefined && doc.signatureBytes !== OTA_SIGNATURE_BYTES) {
    errors.push('pubkey_sig_bytes_invalid');
  }
  if (typeof doc.keyId !== 'string' || !doc.keyId.startsWith(OTA_KEY_ID_PREFIX)) {
    errors.push('pubkey_keyid_invalid');
  }
  const rawResult: OtaBase64Result = decodeStrictOtaBase64(doc.publicKey, OTA_PUBLIC_KEY_BYTES);
  if (!rawResult.ok) {
    errors.push('pubkey_invalid');
    return { ok: false, errors: errors, raw: new Uint8Array(0) };
  }
  const expectedKeyId: string = otaKeyIdFromRawPublicKey(rawResult.bytes);
  if (typeof doc.keyId === 'string' && doc.keyId !== expectedKeyId) {
    errors.push('pubkey_keyid_mismatch');
  }
  if (doc.publicKeySpkiDerBase64 !== undefined) {
    let spkiOk: boolean = false;
    try {
      const spki: Uint8Array = base64Decode(doc.publicKeySpkiDerBase64, false);
      const prefixHex: string = bytesToHex(spki.subarray(0, 12));
      spkiOk = spki.length === 12 + OTA_PUBLIC_KEY_BYTES
        && prefixHex === OTA_ED25519_SPKI_PREFIX_HEX
        && bytesToHex(spki.subarray(12)) === bytesToHex(rawResult.bytes);
    } catch (e) {
      spkiOk = false;
    }
    if (!spkiOk) { errors.push('pubkey_spki_mismatch'); }
  }
  return { ok: errors.length === 0, errors: errors, raw: rawResult.bytes };
}

/** 灰度桶：sha256(utf8(installId)) 前 4 字节按大端 uint32 取模 100。 */
export function rolloutBucket(installId: string): number {
  if (typeof installId !== 'string' || installId.length === 0) {
    throw new Error('installId must be a non-empty string');
  }
  const digest: Uint8Array = nobleSha256(utf8Encode(installId));
  const value: number = digest[0] * 16777216 + digest[1] * 65536 + digest[2] * 256 + digest[3];
  return value % 100;
}
