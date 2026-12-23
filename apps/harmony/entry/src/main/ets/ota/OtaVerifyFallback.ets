/**
 * OtaVerifyFallback：OTA Ed25519 验签「主路径 + raw 32B 回退」纯逻辑编排（不依赖系统 Kit，主机可测）。
 *
 * 依据 P0 根因报告（docs/P0-OTA签名校验失败-根因定位-20261221.md）与 测试设备 窗-02 实证
 * （Curve25519 系 HUKS/cryptoFramework 拒 44B SPKI、须 raw 32B，ret=-19）：
 *  - 主路径（primary）：cryptoFramework AsyKeyGenerator('Ed25519').convertKey({data: 44B SPKI DER})
 *    → createVerify('Ed25519') → init/update/verify；真机可能失败。
 *  - 回退（fallback）：HUKS 以 raw 32B 公钥 importKeyItem 后三阶段 verify（init/update/finish）。
 *  - 两路径任一 verify=true 即通过；阶段级结果（stage/retCode）全部上抛供 diag 与调用方观测，
 *    不静默吞异常（保守总语义不变：失败仍判 false）。
 */

export interface OtaCryptoStepResult {
  ok: boolean;
  /** 失败（或成功）所在阶段：convert_key / init / update / verify / huks_import / huks_init / huks_update / huks_finish。 */
  stage: string;
  /** 数值错误码文本（BusinessError.code / HUKS ret）；无码传空串。 */
  retCode: string;
}

export interface OtaCryptoPrimaryPort {
  /** 44B SPKI DER 主路径验签（cryptoFramework）。任何异常转为 ok=false + 阶段/码，不抛出。 */
  verifyPrimary(manifestBytes: Uint8Array, signature: Uint8Array, spkiDer: Uint8Array,
    rawKey: Uint8Array): Promise<OtaCryptoStepResult>;
}

export interface OtaCryptoFallbackPort {
  /** raw 32B 公钥 HUKS 回退验签。任何异常转为 ok=false + 阶段/码，不抛出。 */
  verifyFallback(manifestBytes: Uint8Array, signature: Uint8Array, rawKey: Uint8Array): Promise<OtaCryptoStepResult>;
}

export type OtaVerifyPath = 'primary_ok' | 'fallback_ok' | 'both_fail';

export interface OtaVerifyDiagnostics {
  ok: boolean;
  path: OtaVerifyPath;
  primary: OtaCryptoStepResult;
  /** 主路径成功时回退未执行，为 undefined。 */
  fallback: OtaCryptoStepResult | undefined;
}

const FAIL_EMPTY: OtaCryptoStepResult = { ok: false, stage: 'none', retCode: '' };

function firstFail(a: OtaCryptoStepResult, b: OtaCryptoStepResult): OtaCryptoStepResult {
  if (!a.ok) { return a; }
  return b;
}

/**
 * 确定性编排：主路径 → 失败则回退 → 两路径任一 ok 即通过。
 * 每阶段结果进返回结构（可观测哪环失败）；不吞异常（由端口实现收敛为结果对象）。
 */
export async function runOtaVerifyWithFallback(manifestBytes: Uint8Array, signature: Uint8Array,
  spkiDer: Uint8Array, rawKey: Uint8Array, primary: OtaCryptoPrimaryPort,
  fallback: OtaCryptoFallbackPort): Promise<OtaVerifyDiagnostics> {
  let primaryResult: OtaCryptoStepResult = FAIL_EMPTY;
  try {
    primaryResult = await primary.verifyPrimary(manifestBytes, signature, spkiDer, rawKey);
  } catch (e) {
    primaryResult = { ok: false, stage: 'primary_uncaught', retCode: '' };
  }
  if (primaryResult.ok === true) {
    return { ok: true, path: 'primary_ok', primary: primaryResult, fallback: undefined };
  }
  let fallbackResult: OtaCryptoStepResult = FAIL_EMPTY;
  try {
    fallbackResult = await fallback.verifyFallback(manifestBytes, signature, rawKey);
  } catch (e) {
    fallbackResult = { ok: false, stage: 'fallback_uncaught', retCode: '' };
  }
  if (fallbackResult.ok === true) {
    return { ok: true, path: 'fallback_ok', primary: primaryResult, fallback: fallbackResult };
  }
  return { ok: false, path: 'both_fail', primary: primaryResult, fallback: fallbackResult };
}

/** 诊断结果压缩文本（不含密钥/签名内容）：阶段级失败环 + ret 码。 */
export function otaVerifyDiagText(d: OtaVerifyDiagnostics): string {
  let out: string = 'primary:' + (d.primary.ok ? 'ok' : d.primary.stage + '(' + d.primary.retCode + ')');
  if (d.path === 'primary_ok') { return out; }
  if (d.fallback !== undefined && d.fallback !== null) {
    out += ',fallback:' + (d.fallback.ok ? 'ok' : d.fallback.stage + '(' + d.fallback.retCode + ')');
  }
  return out;
}
