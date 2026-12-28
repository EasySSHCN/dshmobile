// M2 PC <-> phone version/protocol gate reference implementation.
// Reuses existing gateway /health `version` (0.2.1+), frame-level `v`, and
// `version_unsupported`; optional future gateway fields (`protocolRange`, `minAppVersionCode`)
// are supported when present but are not required for the 0.2.2 minimal gate.

import {
  APP_ID_BY_PLATFORM,
  DEFAULT_PROTOCOL_RANGE,
  MIN_GATEWAY_VERSION,
  PROTOCOL_RANGE_MAX_SPAN,
  MAX_PROTOCOL_VERSION,
  VERSION_BASELINE,
} from './constants.mjs';
import { COPY } from './copy.mjs';
import { failure } from './client-rules.mjs';
import { validateProtocolRange } from './manifest.mjs';
import { compareVersions, isValidVersion, isValidVersionCode } from './version.mjs';

export const PROTOCOL_V1 = 1;
export const PROTOCOL_V2 = 2;
// 0.2.x data/control frames are v1; relay pair role additionally accepts v2 (PAKE pairing).
export const DSHMOBILE_DATA_PROTOCOLS = Object.freeze([1]);
export const DSHMOBILE_PAIR_PROTOCOLS = Object.freeze([1, 2]);

// Compatibility declaration embedded in the 0.2.2 APP build (mirrors its own manifest variant).
// coordinator ruling: minGatewayVersion=0.2.1; protocolRange app/gateway=[1,2] (closed intervals).
export const DSHMOBILE_0_2_2_COMPAT = Object.freeze({
  minGatewayVersion: MIN_GATEWAY_VERSION,
  protocolRange: DEFAULT_PROTOCOL_RANGE,
});

// coordinator ruling baselines: Harmony 0.2.2/vc4, Android 0.2.2/vc2.
export const DSHMOBILE_RUNTIME_APPS = Object.freeze({
  harmony: Object.freeze({
    appId: APP_ID_BY_PLATFORM.harmony,
    version: VERSION_BASELINE.harmony.version,
    versionCode: VERSION_BASELINE.harmony.versionCode,
    protocolSupport: Object.freeze([1, 2]),
  }),
  android: Object.freeze({
    appId: APP_ID_BY_PLATFORM.android,
    version: VERSION_BASELINE.android.version,
    versionCode: VERSION_BASELINE.android.versionCode,
    protocolSupport: Object.freeze([1, 2]),
  }),
});
// Backwards-compatible default (Harmony baseline 0.2.2/vc4).
export const DSHMOBILE_RUNTIME_APP = DSHMOBILE_RUNTIME_APPS.harmony;

function isValidRange(range) {
  return (
    Array.isArray(range) &&
    range.length === 2 &&
    Number.isSafeInteger(range[0]) &&
    Number.isSafeInteger(range[1]) &&
    range[0] >= 1 &&
    range[1] <= MAX_PROTOCOL_VERSION &&
    range[0] <= range[1] &&
    range[1] - range[0] <= PROTOCOL_RANGE_MAX_SPAN
  );
}

export function intersectRanges(a, b) {
  if (!isValidRange(a) || !isValidRange(b)) return null;
  const min = Math.max(a[0], b[0]);
  const max = Math.min(a[1], b[1]);
  return min <= max ? [min, max] : null;
}

export function rangeIncludes(range, value) {
  if (!isValidRange(range) || !Number.isSafeInteger(value)) return false;
  return value >= range[0] && value <= range[1];
}

function blocked(reason, extra = {}) {
  const info = failure(reason);
  return {
    allowed: false,
    code: reason,
    reason,
    message: info.message,
    retryable: info.retryable,
    manualDownload: info.manualDownload,
    wireCode: reason.startsWith('PROTOCOL_') ? 'version_unsupported' : null,
    ...extra,
  };
}

function allowed(extra = {}) {
  return {
    allowed: true,
    code: 'OK',
    reason: null,
    message: null,
    retryable: false,
    manualDownload: false,
    wireCode: null,
    ...extra,
  };
}

/**
 * Pre-connect gate (health already fetched) and handshake planning.
 *
 * app:     { version, versionCode, protocolSupport: [min,max] } runtime capability
 * compat:  { minGatewayVersion, protocolRange: { app:[min,max], gateway:[min,max] } }
 *          compatibility declaration of the current APP build (embedded at build time or
 *          taken from the signed manifest variant whose versionCode === current).
 * gateway: { version, protocolRange?: [min,max]|null, minAppVersionCode?: number|null }
 * flow:    'data' | 'pair'
 */
export function evaluateProtocolGate({ app, compat, gateway, flow = 'data' } = {}) {
  if (flow !== 'data' && flow !== 'pair') throw new TypeError(`unsupported flow: ${String(flow)}`);
  const rangeErrors = [];
  if (!app || typeof app !== 'object' || !isValidVersion(app.version) || !isValidVersionCode(app.versionCode) || !isValidRange(app.protocolSupport)) {
    return blocked('PROTOCOL_INCOMPATIBLE');
  }
  if (!compat || typeof compat !== 'object' || !isValidVersion(compat.minGatewayVersion) || !compat.protocolRange) {
    return blocked('PROTOCOL_INCOMPATIBLE');
  }
  validateProtocolRange(compat.protocolRange, 'protocolRange', rangeErrors);
  if (rangeErrors.length > 0) return blocked('PROTOCOL_INCOMPATIBLE');

  // 1) Gateway version present? (health.version exists on current gateways; fail conservatively if absent.)
  if (!gateway || typeof gateway !== 'object' || !isValidVersion(gateway.version)) {
    return blocked('GATEWAY_VERSION_UNAVAILABLE');
  }
  // 2) APP requires minimum gateway semver.
  if (compareVersions(gateway.version, compat.minGatewayVersion) < 0) {
    return blocked('GATEWAY_VERSION_TOO_OLD', { gatewayVersion: gateway.version, minGatewayVersion: compat.minGatewayVersion });
  }
  // 3) Optional gateway floor for the APP version (additive future field).
  if (gateway.minAppVersionCode !== undefined && gateway.minAppVersionCode !== null) {
    if (!isValidVersionCode(gateway.minAppVersionCode)) return blocked('PROTOCOL_INCOMPATIBLE');
    if (app.versionCode < gateway.minAppVersionCode) {
      return blocked('APP_VERSION_TOO_OLD', { appVersionCode: app.versionCode, minAppVersionCode: gateway.minAppVersionCode });
    }
  }

  // 4) Protocol range intersection. Current gateway does not declare protocolRange, so the
  // signed manifest's compatibility window is used as the expected gateway support; an
  // actual mismatch is still caught at handshake via version_unsupported.
  const effectiveAppRange = intersectRanges(app.protocolSupport, compat.protocolRange.app);
  if (effectiveAppRange === null) return blocked('PROTOCOL_INCOMPATIBLE');
  let gatewayRange;
  if (gateway.protocolRange !== undefined && gateway.protocolRange !== null) {
    if (!isValidRange(gateway.protocolRange)) return blocked('PROTOCOL_INCOMPATIBLE');
    gatewayRange = gateway.protocolRange;
  } else {
    gatewayRange = compat.protocolRange.gateway;
  }
  const commonRange = intersectRanges(effectiveAppRange, gatewayRange);
  if (commonRange === null) {
    if (gatewayRange[1] < effectiveAppRange[0]) {
      return blocked('PROTOCOL_GATEWAY_OLD', { effectiveAppRange, gatewayRange, commonRange: null });
    }
    if (effectiveAppRange[1] < gatewayRange[0]) {
      return blocked('PROTOCOL_APP_OLD', { effectiveAppRange, gatewayRange, commonRange: null });
    }
    return blocked('PROTOCOL_INCOMPATIBLE', { effectiveAppRange, gatewayRange, commonRange: null });
  }

  if (flow === 'pair') {
    // 0.2.x: v2 is PAKE pairing; v1 is legacy QR pairing.
    if (rangeIncludes(commonRange, PROTOCOL_V2)) {
      return allowed({
        selectedProtocol: PROTOCOL_V2,
        pairingMode: 'pake_v2',
        degraded: false,
        notice: null,
        commonRange,
        effectiveAppRange,
        gatewayRange,
      });
    }
    if (rangeIncludes(commonRange, PROTOCOL_V1)) {
      return allowed({
        selectedProtocol: PROTOCOL_V1,
        pairingMode: 'legacy_v1_qr',
        degraded: true,
        notice: COPY.pairing_degraded,
        commonRange,
        effectiveAppRange,
        gatewayRange,
      });
    }
    return blocked('PROTOCOL_INCOMPATIBLE', { commonRange });
  }

  // data flow: 0.2.x data/control frames require v1 (v2 data frames are not defined yet).
  if (!rangeIncludes(commonRange, PROTOCOL_V1)) {
    return blocked('PROTOCOL_INCOMPATIBLE', { commonRange, effectiveAppRange, gatewayRange });
  }
  return allowed({
    selectedProtocol: PROTOCOL_V1,
    pairingMode: null,
    degraded: false,
    notice: null,
    commonRange,
    effectiveAppRange,
    gatewayRange,
  });
}

/**
 * Handshake-time failure mapping: gateway/relay answered `version_unsupported`.
 * Pair flow v2 may fall back to v1 legacy QR when v1 is in the common range; otherwise block.
 */
export function handleHandshakeRejection({ errorCode, commonRange, flow, attemptedVersion } = {}) {
  if (errorCode !== 'version_unsupported') return { handled: false };
  if (flow === 'pair' && attemptedVersion === PROTOCOL_V2 && rangeIncludes(commonRange, PROTOCOL_V1)) {
    return {
      handled: true,
      allowed: false,
      code: 'DEGRADE_TO_V1',
      reason: 'DEGRADE_TO_V1',
      wireCode: 'version_unsupported',
      retryWith: PROTOCOL_V1,
      degraded: true,
      message: COPY.pairing_degraded,
    };
  }
  return {
    handled: true,
    ...blocked('PROTOCOL_INCOMPATIBLE'),
    wireCode: 'version_unsupported',
  };
}
