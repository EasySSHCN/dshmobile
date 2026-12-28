/**
 * OtaChecker：清单验签→解析/schema→更新规则→网关兼容门的纯逻辑编排（依赖注入验签，主机可测）。
 * 顺序与 p57 client-rules 一致：严格 .sig 编码 → Ed25519 验签（注入）→ UTF-8/JSON/schema →
 * 平台/appId/ABI/api/渠道/versionCode/minVersion/rollout → 网关 minGatewayVersion/protocolRange 兼容门。
 * 任何失败都返回 CHECK_FAILED / blocked 等非 UP_TO_DATE 状态；网络层（services/OtaService.ets）不在此文件。
 */
import { OtaPublicKeyDoc, decodeOtaSignature, decodeStrictOtaBase64, validateOtaPublicKeyDocument, OtaBase64Result, OtaKeyDocResult } from './OtaCrypto';
import { OtaCheckResult, OtaDeviceInput, evaluateOtaUpdate, parseOtaManifestBytes, otaFailure } from './OtaRules';
import { OtaVariant } from './OtaManifest';
import { OtaGateApp, OtaGateCompat, OtaGateGateway, OtaGateResult, evaluateOtaProtocolGate } from './OtaProtocolGate';

/** 验签端口：Harmony 用 CryptoArchitectureKit（services/OtaService.ets），主机测试用 Node crypto。 */
export interface OtaVerifyPort {
  verify(manifestBytes: Uint8Array, signature: Uint8Array, publicKey: OtaPublicKeyDoc): Promise<boolean>;
}

export interface OtaGatewayInfo {
  /** 已知的网关版本（health.version）；当前 APP 运行时未接入 health，默认空串表示未知。 */
  version: string;
  protocolRange?: number[];
  minAppVersionCode?: number;
  /** 当前会话握手/帧错误是否观察到 version_unsupported（现有 AppStore/SessionService 可取）。 */
  versionUnsupportedObserved: boolean;
}

export interface OtaCheckInput {
  manifestBytes: Uint8Array;
  signatureBase64: string;
  publicKey?: OtaPublicKeyDoc;
  device: OtaDeviceInput;
  gateway?: OtaGatewayInfo;
  verifier: OtaVerifyPort;
}

export interface OtaSignatureVerifyOutcome {
  ok: boolean;
  status: string;
  reason: string;
  detailReason: string;
  manifestBytes?: Uint8Array;
}

/** 仅做 .sig 编码 + Ed25519 验签（不改动 manifest 字节）。 */
export async function verifyOtaManifestSignature(manifestBytes: Uint8Array, signatureBase64: string,
  publicKey: OtaPublicKeyDoc, verifier: OtaVerifyPort): Promise<OtaSignatureVerifyOutcome> {
  const docCheck: OtaKeyDocResult = validateOtaPublicKeyDocument(publicKey);
  if (!docCheck.ok) {
    return { ok: false, status: 'CHECK_FAILED', reason: 'SIGNATURE_INVALID', detailReason: 'public_key_invalid' };
  }
  const sig: OtaBase64Result = decodeOtaSignature(signatureBase64);
  if (!sig.ok) {
    if (sig.reason === 'signature_encoding_invalid') {
      return { ok: false, status: 'CHECK_FAILED', reason: 'SIGNATURE_ENCODING_INVALID', detailReason: sig.reason };
    }
    return { ok: false, status: 'CHECK_FAILED', reason: 'SIGNATURE_INVALID', detailReason: sig.reason };
  }
  let verified: boolean = false;
  try {
    verified = await verifier.verify(manifestBytes, sig.bytes, publicKey);
  } catch (e) {
    verified = false;
  }
  if (!verified) {
    return { ok: false, status: 'CHECK_FAILED', reason: 'SIGNATURE_INVALID', detailReason: 'signature_invalid' };
  }
  return { ok: true, status: 'VERIFIED', reason: '', detailReason: '', manifestBytes: manifestBytes };
}

export interface OtaParseOutcome {
  ok: boolean;
  status: string;
  reason: string;
  detailReason: string;
  manifestBytes?: Uint8Array;
  manifest?: Object;
}

/** 复用 parseOtaManifestBytes 结果，保持与 p57 verifyAndParseManifest 相同的返回形状。 */
export function otaResultToParseOutcome(result: OtaCheckResult): OtaParseOutcome {
  if (result.ok && result.status === 'VERIFIED') {
    return {
      ok: true,
      status: 'VERIFIED',
      reason: '',
      detailReason: '',
      manifest: result.manifest as Object
    };
  }
  return { ok: false, status: result.status, reason: result.reason, detailReason: result.detailReason === undefined ? '' : result.detailReason };
}

/** 验签 + 解析（p57 verifyAndParseManifest 对齐；签名/编码失败不解析 JSON）。 */
export async function verifyAndParseOtaManifest(manifestBytes: Uint8Array, signatureBase64: string,
  publicKey: OtaPublicKeyDoc, verifier: OtaVerifyPort): Promise<OtaParseOutcome> {
  const sigOutcome: OtaSignatureVerifyOutcome =
    await verifyOtaManifestSignature(manifestBytes, signatureBase64, publicKey, verifier);
  if (!sigOutcome.ok) {
    return { ok: false, status: sigOutcome.status, reason: sigOutcome.reason, detailReason: sigOutcome.detailReason };
  }
  const parsed: OtaCheckResult = parseOtaManifestBytes(manifestBytes);
  return otaResultToParseOutcome(parsed);
}

/**
 * 网关兼容门（更新候选 variant 的 minGatewayVersion/protocolRange vs 当前网关）：
 *  - 网关版本已知：用 p57 evaluateProtocolGate（flow=data）判定新版本声明的兼容窗口；
 *  - 网关版本未知：若已观察到握手 version_unsupported → 阻止并提示协议不兼容；否则不阻止
 *    （不伪造“不兼容”；当前 AppStore 不抓取网关 health，详见实现说明）。
 */
export function evaluateOtaGatewayCompatibility(variant: OtaVariant,
  gateway: OtaGatewayInfo | undefined): OtaCheckResult | undefined {
  if (gateway === undefined || gateway === null) { return undefined; }
  if (typeof gateway.version !== 'string' || gateway.version.length === 0) {
    if (gateway.versionUnsupportedObserved === true) {
      return otaFailure('PROTOCOL_INCOMPATIBLE');
    }
    return undefined;
  }
  const app: OtaGateApp = {
    version: variant.version,
    versionCode: variant.versionCode,
    protocolSupport: variant.protocolRange.app
  };
  const compat: OtaGateCompat = {
    minGatewayVersion: variant.minGatewayVersion,
    protocolRange: variant.protocolRange
  };
  const gw: OtaGateGateway = { version: gateway.version };
  if (gateway.protocolRange !== undefined) { gw.protocolRange = gateway.protocolRange; }
  if (gateway.minAppVersionCode !== undefined) { gw.minAppVersionCode = gateway.minAppVersionCode; }
  const gate: OtaGateResult = evaluateOtaProtocolGate(app, compat, gw, 'data');
  if (!gate.allowed) {
    const r: OtaCheckResult = otaFailure(gate.code);
    r.detailReason = 'protocol_gate:' + gate.code;
    return r;
  }
  return undefined;
}

/** 完整检查（不含网络）：输入已下载的 manifest 原始字节 + .sig + 注入的验签器。 */
export async function runOtaCheck(input: OtaCheckInput): Promise<OtaCheckResult> {
  if (input.publicKey === undefined || input.publicKey === null) {
    return otaFailure('PUBKEY_PENDING');
  }
  const sigOutcome: OtaSignatureVerifyOutcome = await verifyOtaManifestSignature(
    input.manifestBytes, input.signatureBase64, input.publicKey, input.verifier);
  if (!sigOutcome.ok) {
    const r: OtaCheckResult = otaFailure(sigOutcome.reason);
    r.detailReason = sigOutcome.detailReason;
    return r;
  }
  const parsed: OtaCheckResult = parseOtaManifestBytes(input.manifestBytes);
  if (!parsed.ok) { return parsed; }
  const manifest = parsed.manifest;
  if (manifest === undefined) { return otaFailure('MANIFEST_PARSE_ERROR'); }
  const evaluated: OtaCheckResult = evaluateOtaUpdate(manifest, input.device);
  if (evaluated.status !== 'UPDATE_AVAILABLE' || evaluated.variant === undefined) {
    return evaluated;
  }
  const gateBlocked: OtaCheckResult | undefined =
    evaluateOtaGatewayCompatibility(evaluated.variant, input.gateway);
  if (gateBlocked !== undefined) { return gateBlocked; }
  return evaluated;
}

/** 测试辅助：严格解码公钥 raw（不用于业务）。 */
export function otaDecodeRawPublicKeyBase64(pubBase64: string): OtaBase64Result {
  return decodeStrictOtaBase64(pubBase64, 32);
}
