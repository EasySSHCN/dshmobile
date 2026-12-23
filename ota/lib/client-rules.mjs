// 阶段 shared client rules reference implementation (pure functions; no I/O, no network).
// Pipeline order: manifest signature -> parse/schema -> platform/appId/abi/minSdk|api ->
// versionCode strictly higher / minVersion -> channel -> rollout -> download/verify/install.

import { createHash } from 'node:crypto';
import {
  AUTO_CHECK_FREQUENCIES,
  AUTO_CHECK_INTERVAL_MS,
  CHANNELS,
  DEFAULT_APP_ID,
  DEFAULT_STARTUP_CHECK_DELAY_MS,
  DEFAULT_UPDATE_SETTINGS,
  PLATFORMS,
  SDK_FIELD_BY_PLATFORM,
  SIGNATURE_BYTES,
  SIGNATURE_BASE64_LENGTH,
} from './constants.mjs';
import { COPY, formatCopy } from './copy.mjs';
import { isPlainObject, validateManifest } from './manifest.mjs';
import { verifyBytes } from './signing.mjs';
import { compareVersions, isValidVersion, isValidVersionCode } from './version.mjs';

export const REASONS = Object.freeze({
  SIGNATURE_ENCODING_INVALID: { copy: 'signature_invalid', retryable: true, manual: true },
  SIGNATURE_INVALID: { copy: 'signature_invalid', retryable: true, manual: true },
  MANIFEST_PARSE_ERROR: { copy: 'manifest_invalid', retryable: true, manual: true },
  MANIFEST_SCHEMA_INVALID: { copy: 'manifest_schema_invalid', retryable: true, manual: true },
  SCHEMA_UNSUPPORTED: { copy: 'schema_unsupported', retryable: false, manual: true },
  APP_ID_MISMATCH: { copy: 'app_id_mismatch', retryable: false, manual: true },
  PLATFORM_UNSUPPORTED: { copy: 'platform_unsupported', retryable: false, manual: true },
  ABI_UNSUPPORTED: { copy: 'abi_unsupported', retryable: false, manual: true },
  NO_COMPATIBLE_VARIANT: { copy: 'no_compatible_variant', retryable: false, manual: true },
  SDK_UNSUPPORTED: { copy: 'sdk_unsupported', retryable: false, manual: true },
  API_UNSUPPORTED: { copy: 'api_unsupported', retryable: false, manual: true },
  CHANNEL_NOT_ALLOWED: { copy: 'channel_not_allowed', retryable: false, manual: true },
  ROLLOUT_DEFERRED: { copy: 'rollout_deferred', retryable: true, manual: true },
  DOWNGRADE_BLOCKED: { copy: 'downgrade_blocked', retryable: false, manual: true },
  MIN_VERSION_BLOCKED: { copy: 'min_version_blocked', retryable: false, manual: true },
  VERSION_LABEL_MISMATCH: { copy: 'version_label_mismatch', retryable: false, manual: true },
  NETWORK_ERROR: { copy: 'network_error', retryable: true, manual: true },
  TIMEOUT: { copy: 'timeout', retryable: true, manual: true },
  HTTP_ERROR: { copy: 'http_error', retryable: true, manual: true },
  HTTP_NOT_FOUND: { copy: 'http_not_found', retryable: true, manual: true },
  DOWNLOAD_FAILED: { copy: 'download_failed', retryable: true, manual: true },
  DOWNLOAD_CANCELLED: { copy: 'download_cancelled', retryable: true, manual: false },
  WIFI_REQUIRED: { copy: 'wifi_required', retryable: true, manual: true },
  INSUFFICIENT_STORAGE: { copy: 'insufficient_storage', retryable: true, manual: true },
  SIZE_MISMATCH: { copy: 'size_mismatch', retryable: true, manual: true },
  SHA256_MISMATCH: { copy: 'sha256_mismatch', retryable: true, manual: true },
  ANDROID_PACKAGE_NAME_MISMATCH: { copy: 'android_package_name_mismatch', retryable: false, manual: true },
  ANDROID_SIGNING_CERT_MISMATCH: { copy: 'android_signing_cert_mismatch', retryable: false, manual: true },
  ANDROID_VERSION_CODE_MISMATCH: { copy: 'android_version_code_mismatch', retryable: true, manual: true },
  ANDROID_VERSION_NAME_MISMATCH: { copy: 'android_version_name_mismatch', retryable: true, manual: true },
  INSTALL_PERMISSION_REQUIRED: { copy: 'install_permission_required', retryable: true, manual: true },
  INSTALLER_UNAVAILABLE: { copy: 'installer_unavailable', retryable: true, manual: true },
  INSTALL_CANCELLED: { copy: 'install_cancelled', retryable: true, manual: false },
  GATEWAY_VERSION_TOO_OLD: { copy: 'gateway_version_too_old', retryable: false, manual: false },
  GATEWAY_VERSION_UNAVAILABLE: { copy: 'gateway_version_unavailable', retryable: true, manual: false },
  APP_VERSION_TOO_OLD: { copy: 'app_version_too_old', retryable: false, manual: false },
  PROTOCOL_INCOMPATIBLE: { copy: 'protocol_incompatible', retryable: false, manual: false },
  PROTOCOL_GATEWAY_OLD: { copy: 'protocol_gateway_old', retryable: false, manual: false },
  PROTOCOL_APP_OLD: { copy: 'protocol_app_old', retryable: false, manual: false },
  UNKNOWN: { copy: 'check_failed', retryable: true, manual: true },
});

export function formatSize(bytes) {
  if (!Number.isFinite(bytes) || bytes < 0) return `${bytes} B`;
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
  if (bytes >= 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${bytes} B`;
}

export function failure(reason, vars = {}, extra = {}) {
  const meta = REASONS[reason] ?? REASONS.UNKNOWN;
  return {
    ok: false,
    reason,
    message: formatCopy(meta.copy, vars),
    retryable: meta.retryable,
    manualDownload: meta.manual,
    ...extra,
  };
}

function checkFailure(reason, vars = {}, extra = {}) {
  return { status: 'CHECK_FAILED', ok: false, ...failure(reason, vars, extra) };
}

export function rolloutBucket(installId) {
  if (typeof installId !== 'string' || installId.length === 0) {
    throw new TypeError('installId must be a non-empty string');
  }
  const digest = createHash('sha256').update(Buffer.from(installId, 'utf8')).digest();
  return digest.readUInt32BE(0) % 100;
}

export function verifyAndParseManifest({ manifestBytes, signatureBase64, publicKey }) {
  if (!manifestBytes || typeof manifestBytes.length !== 'number') {
    return checkFailure('MANIFEST_PARSE_ERROR');
  }
  const bytes = Buffer.isBuffer(manifestBytes) ? manifestBytes : Buffer.from(manifestBytes);
  const sigResult = verifyBytes(bytes, signatureBase64, publicKey);
  if (!sigResult.ok) {
    const reason = sigResult.reason === 'signature_encoding_invalid' ? 'SIGNATURE_ENCODING_INVALID' : 'SIGNATURE_INVALID';
    return checkFailure(reason, {}, { detailReason: sigResult.reason });
  }
  let manifest;
  try {
    const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    manifest = JSON.parse(text);
  } catch {
    return checkFailure('MANIFEST_PARSE_ERROR');
  }
  const schema = validateManifest(manifest);
  if (!schema.ok) {
    const unsupported = schema.errors.some((e) => e.code === 'schema_unsupported');
    return checkFailure(unsupported ? 'SCHEMA_UNSUPPORTED' : 'MANIFEST_SCHEMA_INVALID', {}, { schemaErrors: schema.errors });
  }
  return { ok: true, status: 'VERIFIED', manifest };
}

function pickVariant(variants, betaEnabled) {
  const allowedChannels = betaEnabled ? ['beta', 'stable'] : ['stable'];
  return [...variants].sort((a, b) => {
    if (b.versionCode !== a.versionCode) return b.versionCode - a.versionCode;
    const vc = compareVersions(b.version, a.version);
    if (vc !== 0) return vc;
    return allowedChannels.indexOf(a.channel) - allowedChannels.indexOf(b.channel);
  })[0];
}

export function evaluateUpdate({ manifest, device }) {
  if (!isPlainObject(manifest) || !isPlainObject(device)) return checkFailure('UNKNOWN');
  const schema = validateManifest(manifest);
  if (!schema.ok) return checkFailure('MANIFEST_SCHEMA_INVALID', {}, { schemaErrors: schema.errors });
  if (!PLATFORMS.includes(device.platform)) return checkFailure('PLATFORM_UNSUPPORTED');
  if (!isValidVersion(device.currentVersion) || !isValidVersionCode(device.currentVersionCode)) {
    return checkFailure('UNKNOWN');
  }
  const platformEntry = manifest.platforms[device.platform];
  if (!isPlainObject(platformEntry)) return checkFailure('PLATFORM_UNSUPPORTED');
  if (platformEntry.appId !== device.appId) return checkFailure('APP_ID_MISMATCH');

  const variants = platformEntry.variants;
  if (!Array.isArray(variants) || variants.length === 0) {
    return { status: 'NO_COMPATIBLE_VARIANT', ok: false, ...failure('NO_COMPATIBLE_VARIANT'), variant: null };
  }

  const abiVariants = variants.filter((v) => v.abi === device.abi);
  if (abiVariants.length === 0) {
    return { status: 'NO_COMPATIBLE_VARIANT', ok: false, ...failure('ABI_UNSUPPORTED'), variant: null };
  }

  const sdkField = SDK_FIELD_BY_PLATFORM[device.platform];
  const deviceSdk = device[sdkField];
  if (!Number.isSafeInteger(deviceSdk) || deviceSdk < 1) {
    return {
      status: 'NO_COMPATIBLE_VARIANT',
      ok: false,
      ...failure(sdkField === 'minSdk' ? 'SDK_UNSUPPORTED' : 'API_UNSUPPORTED'),
      variant: null,
    };
  }
  const sdkVariants = abiVariants.filter((v) => deviceSdk >= v[sdkField]);
  if (sdkVariants.length === 0) {
    return {
      status: 'NO_COMPATIBLE_VARIANT',
      ok: false,
      ...failure(sdkField === 'minSdk' ? 'SDK_UNSUPPORTED' : 'API_UNSUPPORTED'),
      variant: null,
    };
  }

  const betaEnabled = device.betaEnabled === true;
  const allowedChannels = betaEnabled ? CHANNELS : ['stable'];
  const channelVariants = sdkVariants.filter((v) => allowedChannels.includes(v.channel));
  if (channelVariants.length === 0) {
    return { status: 'CHANNEL_NOT_ALLOWED', ok: false, ...failure('CHANNEL_NOT_ALLOWED'), variant: null };
  }

  const variant = pickVariant(channelVariants, betaEnabled);
  const currentVersionCode = device.currentVersionCode;
  const currentVersion = device.currentVersion;

  if (variant.versionCode > currentVersionCode) {
    if (compareVersions(currentVersion, variant.minVersion) < 0) {
      return {
        status: 'MIN_VERSION_BLOCKED',
        ok: false,
        ...failure('MIN_VERSION_BLOCKED'),
        variant,
        blockedBy: { minVersion: variant.minVersion },
      };
    }
    let bucket = null;
    if (typeof device.installId === 'string' && device.installId.length > 0) {
      bucket = rolloutBucket(device.installId);
    }
    if (variant.rolloutPercent < 100) {
      if (bucket === null || bucket >= variant.rolloutPercent) {
        return {
          status: 'ROLLOUT_DEFERRED',
          ok: false,
          ...failure('ROLLOUT_DEFERRED'),
          variant,
          bucket,
          rolloutPercent: variant.rolloutPercent,
        };
      }
    }
    return {
      status: 'UPDATE_AVAILABLE',
      ok: true,
      reason: null,
      variant,
      bucket,
      rolloutPercent: variant.rolloutPercent,
      message: formatCopy('update_available_message', { version: variant.version, size: formatSize(variant.size) }),
      retryable: true,
      manualDownload: true,
    };
  }
  if (variant.versionCode === currentVersionCode) {
    if (variant.version === currentVersion) {
      return {
        status: 'UP_TO_DATE',
        ok: true,
        reason: null,
        variant,
        message: COPY.up_to_date,
        retryable: false,
        manualDownload: false,
      };
    }
    return {
      ...checkFailure('VERSION_LABEL_MISMATCH'),
      variant,
    };
  }
  return {
    status: 'DOWNGRADE_BLOCKED',
    ok: false,
    ...failure('DOWNGRADE_BLOCKED'),
    variant,
    currentVersionCode,
    manifestVersionCode: variant.versionCode,
  };
}

export function checkUpdate({ manifestBytes, signatureBase64, publicKey, device }) {
  const verified = verifyAndParseManifest({ manifestBytes, signatureBase64, publicKey });
  if (!verified.ok) return verified;
  return evaluateUpdate({ manifest: verified.manifest, device });
}

export function verifyDownloadedPackage({ actualSize, actualSha256, variant }) {
  if (actualSize !== variant.size) {
    return { ok: false, ...failure('SIZE_MISMATCH'), actualSize, expectedSize: variant.size };
  }
  if (typeof actualSha256 !== 'string' || actualSha256.toLowerCase() !== variant.sha256) {
    return { ok: false, ...failure('SHA256_MISMATCH') };
  }
  return { ok: true };
}

export function normalizeCertFingerprint(value) {
  if (typeof value !== 'string') return null;
  const normalized = value.replace(/[:\s]/g, '').toLowerCase();
  return /^[0-9a-f]{64}$/.test(normalized) ? normalized : null;
}

export function verifyAndroidPackage({ variant, expected, actual }) {
  if (!isPlainObject(expected) || !isPlainObject(actual)) return { ok: false, ...failure('UNKNOWN') };
  if (actual.packageName !== expected.packageName) {
    return { ok: false, ...failure('ANDROID_PACKAGE_NAME_MISMATCH') };
  }
  if (actual.packageName !== DEFAULT_APP_ID) {
    return { ok: false, ...failure('ANDROID_PACKAGE_NAME_MISMATCH') };
  }
  const expectedFp = normalizeCertFingerprint(expected.signingCertSha256);
  const actualFp = normalizeCertFingerprint(actual.signingCertSha256);
  if (expectedFp === null || actualFp === null || expectedFp !== actualFp) {
    return { ok: false, ...failure('ANDROID_SIGNING_CERT_MISMATCH') };
  }
  if (actual.versionCode !== variant.versionCode) {
    return { ok: false, ...failure('ANDROID_VERSION_CODE_MISMATCH') };
  }
  if (actual.versionName !== variant.version) {
    return { ok: false, ...failure('ANDROID_VERSION_NAME_MISMATCH') };
  }
  return { ok: true };
}

export function getInstallPolicy({ platform, variant, harmonyMarketListed = false } = {}) {
  if (!PLATFORMS.includes(platform)) throw new TypeError(`unsupported platform: ${String(platform)}`);
  if (!isPlainObject(variant)) throw new TypeError('variant required');
  if (platform === 'android') {
    return {
      platform,
      kind: 'android_file_provider_system_installer',
      requiresDownload: true,
      requiresUserConfirmation: true,
      silentInstall: false,
      forceRestart: false,
      steps: [
        'download_to_app_private_dir',
        'verify_size_and_sha256',
        'verify_apk_package_name_signing_cert_version',
        'request_unknown_sources_permission_if_needed',
        'expose_file_via_file_provider',
        'start_system_installer',
        'await_user_confirmation',
        'return_without_forced_restart',
      ],
      manualFallback: 'official_download',
    };
  }
  if (harmonyMarketListed) {
    return {
      platform,
      kind: 'harmony_appgallery_update_manager',
      reserved: true,
      requiresDownload: false,
      requiresUserConfirmation: true,
      silentInstall: false,
      forceRestart: false,
      steps: [
        'updateManager.checkAppUpdate',
        'updateManager.showUpdateDialog',
        'system_market_handles_install',
      ],
      note: 'requires AppGallery listing + release signing; reserved for post-listing phase',
    };
  }
  return {
    platform,
    kind: 'harmony_official_redirect_stage_a',
    reservedUpdateManagerBranch: true,
    requiresDownload: false,
    requiresUserConfirmation: true,
    silentInstall: false,
    forceRestart: false,
    steps: [
      'show_update_available_dialog',
      'open_official_download_page_or_variant_url',
      'user_downloads_and_installs_with_system_confirmation',
    ],
    manualFallback: 'official_download',
  };
}

export function isAutoCheckDue({
  nowMs,
  launchedAtMs,
  lastCheckAtMs = null,
  frequency = DEFAULT_UPDATE_SETTINGS.autoCheck,
  startupDelayMs = DEFAULT_STARTUP_CHECK_DELAY_MS,
  checkedThisLaunch = false,
} = {}) {
  if (!AUTO_CHECK_FREQUENCIES.includes(frequency)) throw new RangeError(`invalid auto-check frequency: ${String(frequency)}`);
  if (frequency === 'off') return false;
  if (!Number.isFinite(nowMs) || !Number.isFinite(launchedAtMs)) throw new TypeError('nowMs and launchedAtMs must be finite numbers');
  if (nowMs - launchedAtMs < startupDelayMs) return false;
  if (frequency === 'launch') return checkedThisLaunch !== true;
  const interval = AUTO_CHECK_INTERVAL_MS[frequency];
  if (lastCheckAtMs === null || lastCheckAtMs === undefined) return true;
  if (!Number.isFinite(lastCheckAtMs)) return true;
  const elapsed = nowMs - lastCheckAtMs;
  // A wall-clock rollback must not suppress checks forever.
  if (elapsed < 0) return true;
  return elapsed >= interval;
}

export function isDownloadAllowedOnNetwork({ wifiOnly = DEFAULT_UPDATE_SETTINGS.wifiOnly, networkType } = {}) {
  if (networkType === 'none') return { ok: false, ...failure('NETWORK_ERROR') };
  if (wifiOnly && networkType !== 'wifi') return { ok: false, ...failure('WIFI_REQUIRED') };
  return { ok: true };
}

export function httpErrorFromStatus(status) {
  if (status === 404) return checkFailure('HTTP_NOT_FOUND');
  return checkFailure('HTTP_ERROR', { status });
}

export const UPDATE_SETTINGS_DEFAULTS = DEFAULT_UPDATE_SETTINGS;
export const UI_COPY = COPY;

export { COPY, formatCopy, SIGNATURE_BASE64_LENGTH, SIGNATURE_BYTES };
