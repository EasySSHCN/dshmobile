/**
 * OtaProtocolGate：PC↔手机版本/协议门（纯逻辑，与 DshMobile/ota/lib/protocol-gate.mjs 对齐）。
 * 复用现有网关 /health version（0.2.1+）、帧 v、version_unsupported；可选未来字段
 * protocolRange/minAppVersionCode 在存在时参与判定，缺失时使用 APP/清单声明的兼容窗口。
 * 0.2.x 数据/控制帧仅 v1；pair 角色 v2=PAKE、v1=旧扫码。最小门不改 gateway。
 * 主机测试读取 vectors/protocol-gate.json（14 矩阵 + 4 握手）。
 */
import { OtaProtocolRange, validateOtaProtocolRange, OtaSchemaError } from './OtaManifest';
import { compareOtaVersions, isValidOtaVersion, isValidOtaVersionCode } from './OtaVersion';
import { OtaReasonMeta, otaFailure, otaReasonMeta } from './OtaRules';
import { otaCopyText } from './OtaCopy';

export const OTA_PROTOCOL_V1: number = 1;
export const OTA_PROTOCOL_V2: number = 2;
export const OTA_DSHMOBILE_DATA_PROTOCOLS: number[] = [1];
export const OTA_DSHMOBILE_PAIR_PROTOCOLS: number[] = [1, 2];
export const OTA_GATEWAY_MIN_VERSION_0_2_2: string = '0.2.1';

export interface OtaGateApp {
  version: string;
  versionCode: number;
  protocolSupport: number[];
}

export interface OtaGateCompat {
  minGatewayVersion: string;
  protocolRange: OtaProtocolRange;
}

export interface OtaGateGateway {
  version?: string;
  protocolRange?: number[];
  minAppVersionCode?: number;
}

export interface OtaGateResult {
  handled: boolean;
  retryWith: number;
  allowed: boolean;
  code: string;
  reason: string;
  message: string;
  retryable: boolean;
  manualDownload: boolean;
  wireCode: string;
  selectedProtocol: number;
  pairingMode: string;
  degraded: boolean;
  notice: string;
  commonRange?: number[];
  effectiveAppRange?: number[];
  gatewayRange?: number[];
  gatewayVersion?: string;
  minGatewayVersion?: string;
  appVersionCode?: number;
  minAppVersionCode?: number;
}

function isValidOtaRange(range: number[] | undefined): boolean {
  if (range === undefined || range === null || !Array.isArray(range)) { return false; }
  if (range.length !== 2) { return false; }
  const min: number = range[0];
  const max: number = range[1];
  if (typeof min !== 'number' || typeof max !== 'number'
    || !Number.isSafeInteger(min) || !Number.isSafeInteger(max)) { return false; }
  return min >= 1 && max <= 64 && min <= max && max - min <= 16;
}

export function intersectOtaRanges(a: number[] | undefined, b: number[] | undefined): number[] | undefined {
  if (!isValidOtaRange(a) || !isValidOtaRange(b)) { return undefined; }
  const arrA: number[] = a as number[];
  const arrB: number[] = b as number[];
  const min: number = Math.max(arrA[0], arrB[0]);
  const max: number = Math.min(arrA[1], arrB[1]);
  return min <= max ? [min, max] : undefined;
}

export function rangeIncludesOtaProtocol(range: number[] | undefined, value: number): boolean {
  if (!isValidOtaRange(range) || !Number.isSafeInteger(value)) { return false; }
  const arr: number[] = range as number[];
  return value >= arr[0] && value <= arr[1];
}

function baseGateResult(): OtaGateResult {
  return {
    handled: false,
    retryWith: 0,
    allowed: false,
    code: '',
    reason: '',
    message: '',
    retryable: false,
    manualDownload: false,
    wireCode: '',
    selectedProtocol: 0,
    pairingMode: '',
    degraded: false,
    notice: ''
  };
}

function blockedGate(reason: string): OtaGateResult {
  const r: OtaGateResult = baseGateResult();
  const info = otaFailure(reason);
  const meta: OtaReasonMeta = otaReasonMeta(reason);
  r.allowed = false;
  r.code = reason;
  r.reason = reason;
  r.message = info.message;
  r.retryable = meta.retryable;
  r.manualDownload = meta.manual;
  r.wireCode = reason.startsWith('PROTOCOL_') ? 'version_unsupported' : '';
  return r;
}

function allowedGate(): OtaGateResult {
  const r: OtaGateResult = baseGateResult();
  r.allowed = true;
  r.code = 'OK';
  return r;
}

function attachRanges(r: OtaGateResult, commonRange: number[] | undefined,
  effectiveAppRange: number[] | undefined, gatewayRange: number[] | undefined): OtaGateResult {
  if (commonRange !== undefined) { r.commonRange = commonRange; }
  if (effectiveAppRange !== undefined) { r.effectiveAppRange = effectiveAppRange; }
  if (gatewayRange !== undefined) { r.gatewayRange = gatewayRange; }
  return r;
}

export function evaluateOtaProtocolGate(app: OtaGateApp, compat: OtaGateCompat,
  gateway: OtaGateGateway, flow: string): OtaGateResult {
  if (flow !== 'data' && flow !== 'pair') {
    throw new TypeError('unsupported flow: ' + String(flow));
  }
  if (app === null || app === undefined || typeof app !== 'object'
    || !isValidOtaVersion(app.version) || !isValidOtaVersionCode(app.versionCode)
    || !isValidOtaRange(app.protocolSupport)) {
    return blockedGate('PROTOCOL_INCOMPATIBLE');
  }
  if (compat === null || compat === undefined || typeof compat !== 'object'
    || !isValidOtaVersion(compat.minGatewayVersion) || compat.protocolRange === undefined
    || compat.protocolRange === null) {
    return blockedGate('PROTOCOL_INCOMPATIBLE');
  }
  const rangeErrors: OtaSchemaError[] = [];
  validateOtaProtocolRange(compat.protocolRange as Object, 'protocolRange', rangeErrors);
  if (rangeErrors.length > 0) { return blockedGate('PROTOCOL_INCOMPATIBLE'); }
  if (gateway === null || gateway === undefined || typeof gateway !== 'object'
    || typeof gateway.version !== 'string' || !isValidOtaVersion(gateway.version)) {
    return blockedGate('GATEWAY_VERSION_UNAVAILABLE');
  }
  const gatewayVersion: string = gateway.version;
  if (compareOtaVersions(gatewayVersion, compat.minGatewayVersion) < 0) {
    const r: OtaGateResult = blockedGate('GATEWAY_VERSION_TOO_OLD');
    r.gatewayVersion = gatewayVersion;
    r.minGatewayVersion = compat.minGatewayVersion;
    return r;
  }
  if (gateway.minAppVersionCode !== undefined && gateway.minAppVersionCode !== null) {
    if (!isValidOtaVersionCode(gateway.minAppVersionCode)) {
      return blockedGate('PROTOCOL_INCOMPATIBLE');
    }
    if (app.versionCode < gateway.minAppVersionCode) {
      const r: OtaGateResult = blockedGate('APP_VERSION_TOO_OLD');
      r.appVersionCode = app.versionCode;
      r.minAppVersionCode = gateway.minAppVersionCode;
      return r;
    }
  }
  const effectiveAppRange: number[] | undefined =
    intersectOtaRanges(app.protocolSupport, compat.protocolRange.app);
  if (effectiveAppRange === undefined) { return blockedGate('PROTOCOL_INCOMPATIBLE'); }
  let gatewayRange: number[] | undefined;
  if (gateway.protocolRange !== undefined && gateway.protocolRange !== null) {
    if (!isValidOtaRange(gateway.protocolRange)) { return blockedGate('PROTOCOL_INCOMPATIBLE'); }
    gatewayRange = gateway.protocolRange;
  } else {
    gatewayRange = compat.protocolRange.gateway;
  }
  const commonRange: number[] | undefined = intersectOtaRanges(effectiveAppRange, gatewayRange);
  if (commonRange === undefined) {
    const gw: number[] = gatewayRange as number[];
    const appRange: number[] = effectiveAppRange;
    let r: OtaGateResult;
    if (gw[1] < appRange[0]) {
      r = blockedGate('PROTOCOL_GATEWAY_OLD');
    } else if (appRange[1] < gw[0]) {
      r = blockedGate('PROTOCOL_APP_OLD');
    } else {
      r = blockedGate('PROTOCOL_INCOMPATIBLE');
    }
    return attachRanges(r, undefined, effectiveAppRange, gatewayRange);
  }
  if (flow === 'pair') {
    if (rangeIncludesOtaProtocol(commonRange, OTA_PROTOCOL_V2)) {
      const r: OtaGateResult = attachRanges(allowedGate(), commonRange, effectiveAppRange, gatewayRange);
      r.selectedProtocol = OTA_PROTOCOL_V2;
      r.pairingMode = 'pake_v2';
      r.degraded = false;
      r.notice = '';
      return r;
    }
    if (rangeIncludesOtaProtocol(commonRange, OTA_PROTOCOL_V1)) {
      const r2: OtaGateResult = attachRanges(allowedGate(), commonRange, effectiveAppRange, gatewayRange);
      r2.selectedProtocol = OTA_PROTOCOL_V1;
      r2.pairingMode = 'legacy_v1_qr';
      r2.degraded = true;
      r2.notice = otaCopyText('pairing_degraded');
      return r2;
    }
    const r3: OtaGateResult = blockedGate('PROTOCOL_INCOMPATIBLE');
    return attachRanges(r3, commonRange, effectiveAppRange, gatewayRange);
  }
  if (!rangeIncludesOtaProtocol(commonRange, OTA_PROTOCOL_V1)) {
    const r4: OtaGateResult = blockedGate('PROTOCOL_INCOMPATIBLE');
    return attachRanges(r4, commonRange, effectiveAppRange, gatewayRange);
  }
  const r5: OtaGateResult = attachRanges(allowedGate(), commonRange, effectiveAppRange, gatewayRange);
  r5.selectedProtocol = OTA_PROTOCOL_V1;
  return r5;
}

/** 握手期：网关/relay 返回 version_unsupported 时的降级映射（pair v2→v1 若 common 含 1）。 */
export function handleOtaHandshakeRejection(errorCode: string, commonRange: number[] | undefined,
  flow: string, attemptedVersion: number): OtaGateResult {
  if (errorCode !== 'version_unsupported') { return baseGateResult(); }
  if (flow === 'pair' && attemptedVersion === OTA_PROTOCOL_V2
    && rangeIncludesOtaProtocol(commonRange, OTA_PROTOCOL_V1)) {
    const r: OtaGateResult = baseGateResult();
    r.handled = true;
    r.allowed = false;
    r.code = 'DEGRADE_TO_V1';
    r.reason = 'DEGRADE_TO_V1';
    r.wireCode = 'version_unsupported';
    r.retryWith = OTA_PROTOCOL_V1;
    r.degraded = true;
    r.message = otaCopyText('pairing_degraded');
    return r;
  }
  const r2: OtaGateResult = blockedGate('PROTOCOL_INCOMPATIBLE');
  r2.handled = true;
  r2.wireCode = 'version_unsupported';
  return r2;
}
