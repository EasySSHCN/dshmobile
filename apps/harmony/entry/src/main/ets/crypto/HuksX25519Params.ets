/**
 * HUKS X25519 密钥协商参数集与错误码映射（纯函数，无平台依赖，可被 host 测试原样复制为 .ts 复算）。
 *
 * 依据（OpenHarmony 官方《Key Agreement (ArkTS)》X25519 样例 + security_huks 源码）：
 *  - 官方 X25519 样例的 properties：
 *      ALGORITHM=HUKS_ALG_X25519、PURPOSE=HUKS_KEY_PURPOSE_AGREE、KEY_SIZE=HUKS_CURVE25519_KEY_SIZE_256、
 *      DIGEST=HUKS_DIGEST_NONE、PADDING=HUKS_PADDING_NONE、BLOCK_MODE=HUKS_MODE_CBC、
 *      DERIVED_AGREED_KEY_STORAGE_FLAG=HUKS_STORAGE_ONLY_USED_IN_HUKS；
 *    该样例 initSession 与 updateSession 使用同一套完整 properties，update 的 inData 为对端 HUKS 导出的
 *    公钥（exportKeyItem.outData）。HUKS 对 X25519/Ed25519 的导出实现是 raw 32B
 *    （security_huks utils/crypto_adapter/hks_client_service_adapter.c Curve25519ToX509PublicKey 直接复制 32B）。
 *  - 本轮需要“导出共享秘密”而非在 HUKS 内托管派生密钥：按官方文档表格
 *    （生成时未设 DERIVED flag + 协商时设 HUKS_STORAGE_KEY_EXPORT_ALLOWED → 返回调用方），
 *    把 DERIVED_AGREED_KEY_STORAGE_FLAG 设为 HUKS_STORAGE_KEY_EXPORT_ALLOWED；
 *    其余属性与官方 X25519 样例保持一致。
 *  - finishSession 按官方文档 DH 导出模式样例传空 { properties: [], inData: [] }，outData 即 32B 共享秘密。
 *
 * 真机证据（CH-B window-02，2026-12-19）：
 *  - updateSession 返回 -19（HksClientUpdate: HksParamSet send fail, ret = -19）。
 *  - security_huks 公共头 hks_error_code.h：-19 = HKS_ERROR_INVALID_KEY_INFO。
 *  - HksCoreAgreeThreeStageUpdate → GetHksPubKeyInnerFormat（ALGORITHM=X25519）→
 *    TranslateToInnerCurve25519Format：`if (key->size != HKS_KEY_BYTES(HKS_CURVE25519_KEY_SIZE_256))` 返回
 *    HKS_ERROR_INVALID_KEY_INFO(-19)。即 update 的 inData 必须是 raw 32B；上一版传入的 44B SPKI DER
 *    正好触发该分支。-19 并非参数集缺 tag 所致（HksCoreUpdate 的 AGREE 处理器不使用 update paramSet）。
 */

import { AppError } from '../common/Errors';

export const HUKS_ALG_X25519: number = 101;
export const HUKS_KEY_PURPOSE_AGREE: number = 256;
export const HUKS_CURVE25519_KEY_SIZE_256: number = 256;
export const HUKS_DIGEST_NONE: number = 0;
export const HUKS_PADDING_NONE: number = 0;
export const HUKS_MODE_CBC: number = 2;
export const HUKS_STORAGE_ONLY_USED_IN_HUKS: number = 2;
export const HUKS_STORAGE_KEY_EXPORT_ALLOWED: number = 3;

/** d.ts：HUKS_TAG_TYPE_UINT = 2 << 28；各 tag = 0x20000000 | 序号。 */
export const HUKS_TAG_NUMBER_ALGORITHM: number = 0x20000001;
export const HUKS_TAG_NUMBER_PURPOSE: number = 0x20000002;
export const HUKS_TAG_NUMBER_KEY_SIZE: number = 0x20000003;
export const HUKS_TAG_NUMBER_DIGEST: number = 0x20000004;
export const HUKS_TAG_NUMBER_PADDING: number = 0x20000005;
export const HUKS_TAG_NUMBER_BLOCK_MODE: number = 0x20000006;
export const HUKS_TAG_NUMBER_DERIVED_AGREED_KEY_STORAGE_FLAG: number = 0x2000001d;

export const HUKS_X25519_PEER_PUB_BYTES: number = 32;
export const HUKS_X25519_SHARED_SECRET_BYTES: number = 32;

/** 公共头 hks_error_code.h：HKS_ERROR_INVALID_KEY_INFO = -19。 */
export const HUKS_ERROR_INVALID_KEY_INFO: number = -19;
export const HUKS_ERROR_INVALID_PUBLIC_KEY: number = -17;
export const HUKS_ERROR_INVALID_PRIVATE_KEY: number = -18;
export const HUKS_ERROR_NOT_EXIST: number = -13;
export const HUKS_ERROR_PARAM_NOT_EXIST: number = -30;
export const HUKS_ERROR_INVALID_ARGUMENT: number = -3;
export const HUKS_ERR_CODE_EXTERNAL_ERROR: number = 12000012;
export const HUKS_ERR_CODE_INVALID_ARGUMENT: number = 12000018;

export type HuksX25519ParamKey =
  'algorithm' | 'purpose' | 'keySize' | 'digest' | 'padding' | 'blockMode' | 'derivedAgreedKeyStorageFlag';

export interface HuksParamSpec {
  key: HuksX25519ParamKey;
  value: number;
}

/**
 * 构造 initSession 与 updateSession 共用的完整 properties（官方 X25519 样例属性 + 导出模式 DERIVED flag）。
 * exportSharedSecret=false 时省略 DERIVED flag（仅用于 host 测试对照；APP 协商固定走导出模式）。
 */
export function huksX25519AgreeProperties(exportSharedSecret: boolean): HuksParamSpec[] {
  const props: HuksParamSpec[] = [
    { key: 'algorithm', value: HUKS_ALG_X25519 },
    { key: 'purpose', value: HUKS_KEY_PURPOSE_AGREE },
    { key: 'keySize', value: HUKS_CURVE25519_KEY_SIZE_256 },
    { key: 'digest', value: HUKS_DIGEST_NONE },
    { key: 'padding', value: HUKS_PADDING_NONE },
    { key: 'blockMode', value: HUKS_MODE_CBC }
  ];
  if (exportSharedSecret) {
    props.push({ key: 'derivedAgreedKeyStorageFlag', value: HUKS_STORAGE_KEY_EXPORT_ALLOWED });
  }
  return props;
}

/**
 * HUKS updateSession 的 inData：只接受 raw 32B X25519 公钥（拒绝 44B SPKI DER）。
 * 不合法长度抛 AppError('key_invalid')，不携带任何密钥字节。
 */
export function huksX25519PeerPublicKeyBytes(peerPublicKey: Uint8Array): Uint8Array {
  if (peerPublicKey.length !== HUKS_X25519_PEER_PUB_BYTES) {
    throw new AppError('key_invalid', 'huks_peer_pub_not_raw32');
  }
  return peerPublicKey.slice(0);
}

/** 把 HUKS 错误码映射为安全的诊断标签（不含密钥/敏感值）。 */
export function classifyHuksAgreeError(code: number): string {
  if (code === HUKS_ERROR_INVALID_KEY_INFO) { return 'invalid_key_info'; }
  if (code === HUKS_ERROR_INVALID_PUBLIC_KEY) { return 'invalid_public_key'; }
  if (code === HUKS_ERROR_INVALID_PRIVATE_KEY) { return 'invalid_private_key'; }
  if (code === HUKS_ERROR_NOT_EXIST) { return 'key_not_exist'; }
  if (code === HUKS_ERROR_PARAM_NOT_EXIST) { return 'param_not_exist'; }
  if (code === HUKS_ERROR_INVALID_ARGUMENT || code === HUKS_ERR_CODE_INVALID_ARGUMENT) { return 'invalid_argument'; }
  if (code === HUKS_ERR_CODE_EXTERNAL_ERROR) { return 'external_error'; }
  return 'unknown';
}
