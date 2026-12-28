/**
 * X25519 公钥编码转换（纯函数，无平台依赖，可被 host 测试原样复制为 .ts 复算）。
 *
 * 背景（CH-B 2026-12-19 window-01 P-01 真机证据）：
 *  - 线缆协议约定 X25519 公钥为 raw 32 字节的无填充 base64url（见 DshMobile/packages/protocol/README.md §3.5/§3.7）；
 *  - CryptoArchitectureKit 的 AsyKeyGenerator.convertKey(pubKey, priKey) 与 KeyAgreement 在底层按
 *    X.509 SubjectPublicKeyInfo（DER）解析公钥（HCF: ConvertAlg25519PubKey → d2i_PUBKEY），
 *    直接传 raw 32 字节会报 d2i_PUBKEY fail / asn1 too long；
 *  - HUKS 的 X25519/Ed25519 是例外：exportKeyItem 实际返回 raw 32B（Curve25519ToX509PublicKey 直接复制，
 *    见 DshMobile/docs/HUKS-X25519参数集修复-20261219.md），协商 updateSession 的 inData 也必须是 raw 32B
 *    （GetHksPubKeyInnerFormat → TranslateToInnerCurve25519Format 对非 32B 返回 -19）；SPKI DER 包装只用于
 *    CryptoArchitectureKit 的 convertKey（软路径），不要传给 HUKS。
 *
 * X25519 SubjectPublicKeyInfo（RFC 8410）固定前缀 12 字节 + raw 32 字节 = 44 字节 DER：
 *   30 2a 30 05 06 03 2b 65 6e 03 21 00
 *   即 SEQUENCE(42) { SEQUENCE(5){ OID 1.3.101.110 (id-X25519) }, BIT STRING(33){ 0x00, key } }
 *
 * 本模块只做编码/解码与长度、前缀校验，不做任何密码运算。
 */
import { AppError } from '../common/Errors';

export const X25519_RAW_PUB_KEY_BYTES: number = 32;
export const X25519_SPKI_DER_BYTES: number = 44;

/** X.509 SPKI DER 前缀（id-X25519: 1.3.101.110）。 */
export const X25519_SPKI_DER_PREFIX: number[] = [
  0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e, 0x03, 0x21, 0x00
];

/**
 * raw 32B X25519 公钥 → DER SubjectPublicKeyInfo（44B）。
 * 长度不为 32 时抛 AppError('key_invalid')。
 */
export function x25519RawPubToSpkiDer(rawPub: Uint8Array): Uint8Array {
  if (rawPub.length !== X25519_RAW_PUB_KEY_BYTES) {
    throw new AppError('key_invalid', 'x25519_pub_raw_length');
  }
  const out: Uint8Array = new Uint8Array(X25519_SPKI_DER_BYTES);
  out.set(X25519_SPKI_DER_PREFIX, 0);
  out.set(rawPub, X25519_SPKI_DER_PREFIX.length);
  return out;
}

/**
 * DER SubjectPublicKeyInfo（44B）→ raw 32B X25519 公钥。
 * 仅接受本模块定义的 X25519 SPKI（精确长度 44 + 固定前缀）；其它编码/长度抛 AppError('key_invalid')。
 */
export function x25519SpkiDerToRawPub(spkiDer: Uint8Array): Uint8Array {
  if (spkiDer.length !== X25519_SPKI_DER_BYTES) {
    throw new AppError('key_invalid', 'x25519_pub_spki_length');
  }
  for (let i: number = 0; i < X25519_SPKI_DER_PREFIX.length; i++) {
    if (spkiDer[i] !== X25519_SPKI_DER_PREFIX[i]) {
      throw new AppError('key_invalid', 'x25519_pub_spki_prefix');
    }
  }
  return spkiDer.slice(X25519_SPKI_DER_PREFIX.length);
}

/**
 * SDK / HUKS 导出的公钥字节 → raw 32B：
 *  - raw 32B：直接返回副本（兼容部分实现直接给 raw）；
 *  - SPKI DER 44B（X25519 固定前缀）：提取后 32B；
 *  - 其它长度/编码：抛 AppError('key_invalid')，不再使用“取末尾 32B”的宽松做法。
 */
export function x25519RawPubFromEncoded(encoded: Uint8Array): Uint8Array {
  if (encoded.length === X25519_RAW_PUB_KEY_BYTES) {
    return encoded.slice(0);
  }
  if (encoded.length === X25519_SPKI_DER_BYTES) {
    return x25519SpkiDerToRawPub(encoded);
  }
  throw new AppError('key_invalid', 'x25519_pub_encoding');
}
