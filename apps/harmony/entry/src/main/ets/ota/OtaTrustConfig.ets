/**
 * OtaTrustConfig：OTA 清单验签信任配置（构建期内置点）。
 *
 * 当前状态（0.2.2；项目组 2026-12-20 20:52 已批准采用 keyId dshmobile-ota-ed25519-90a9f0ec18d96bf4）：
 *  - ota/mobile/manifest-pubkey.json 状态为 active；本配置内置同一生产公钥文档
 *    （raw/SPKI/keyId 与公钥文档一致），信任状态为 active。
 *  - 不内置任何测试公钥或私钥字面量；测试/内部验证通过 host 测试注入 test-fixtures/vectors 公钥，
 *    不与生产清单混用。
 *  - 本配置只表示验签信任。Harmony release 证书/Profile 仍待 项目组 签发，最终 release HAP 与正式
 *    OTA manifest 待 release HAP 产出后生成；不得用 debug 候选（C6475A5F）冒充 release。
 */
import { OtaPublicKeyDoc } from './OtaCrypto';

export const OTA_TRUST_STATUS_PENDING: string = 'pending-lb-confirmation';
export const OTA_TRUST_STATUS_ACTIVE: string = 'active';
export const OTA_EXPECTED_KEY_ID: string = 'dshmobile-ota-ed25519-90a9f0ec18d96bf4';

export const OTA_EMBEDDED_TRUST_STATUS: string = OTA_TRUST_STATUS_ACTIVE;

/** 生产公钥（Ed25519 raw 32B base64；与 ota/mobile/manifest-pubkey.json 一致）。 */
const OTA_EMBEDDED_PUBLIC_KEY_RAW: string = 'AJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94=';
/** 生产公钥 SPKI DER base64（RFC 8410：302a300506032b6570032100 + 32B raw）。 */
const OTA_EMBEDDED_PUBLIC_KEY_SPKI: string = 'MCowBQYDK2VwAyEAAJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94=';

/** 内置生产公钥文档（字段与 manifest-pubkey.json 同形）。 */
export const OTA_EMBEDDED_PUBKEY: OtaPublicKeyDoc | undefined = {
  schema: 'dshmobile-ota-pubkey-v1',
  algorithm: 'Ed25519',
  keyId: OTA_EXPECTED_KEY_ID,
  publicKey: OTA_EMBEDDED_PUBLIC_KEY_RAW,
  publicKeyEncoding: 'raw-base64',
  publicKeySpkiDerBase64: OTA_EMBEDDED_PUBLIC_KEY_SPKI,
  signatureEncoding: 'base64',
  signatureBytes: 64,
};

export function isOtaTrustPending(): boolean {
  return OTA_EMBEDDED_TRUST_STATUS !== OTA_TRUST_STATUS_ACTIVE || OTA_EMBEDDED_PUBKEY === undefined;
}
