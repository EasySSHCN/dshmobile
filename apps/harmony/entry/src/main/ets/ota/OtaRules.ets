/**
 * OtaRules：OTA 客户端规则（更新判定/灰度/自动检查/HTTP 错误/包校验/安装策略）纯逻辑。
 * 与 DshMobile/ota/lib/client-rules.mjs 对齐；主机测试读取 vectors/update-check.json、rollout.json、
 * auto-check.json、verify-errors.json 等。网络/验签由外部注入（OtaChecker/OtaService）。
 */
import { formatOtaCopy, otaCopyText } from './OtaCopy';
import { OtaManifest, OtaPlatformEntry, OtaSchemaError, OtaVariant, validateOtaManifest, OTA_MAX_NOTES_LENGTH } from './OtaManifest';
import { compareOtaVersions, isValidOtaVersion, isValidOtaVersionCode } from './OtaVersion';
import { rolloutBucket } from './OtaCrypto';
import { utf8Decode } from '../model/Protocol';

export const OTA_MANIFEST_URL: string = 'https://gz.trae.show/dsh-mobile/ota/mobile/manifest.json';
export const OTA_MANIFEST_SIG_URL: string = 'https://gz.trae.show/dsh-mobile/ota/mobile/manifest.json.sig';
/** 项目组 2026-12-23 裁定：官网下载页迁至 dshplug.cn（中转/OTA/relay/STUN 仍留 gz.trae.show）；2026-12-23 追加：下载目录按项目分 → /download/DshMobile/。 */
export const OTA_OFFICIAL_DOWNLOAD_PAGE_URL: string = 'https://dshplug.cn/download/DshMobile/';
export const OTA_DEFAULT_APP_ID: string = 'show.trae.dshmobile';
export const OTA_MAX_NOTES: number = OTA_MAX_NOTES_LENGTH;

export const OTA_AUTO_CHECK_FREQUENCIES: string[] = ['launch', 'daily', 'weekly', 'off'];
export const OTA_DEFAULT_STARTUP_CHECK_DELAY_MS: number = 3000;
export const OTA_DEFAULT_AUTO_CHECK: string = 'daily';
export const OTA_DAY_MS: number = 24 * 60 * 60 * 1000;
export const OTA_WEEK_MS: number = 7 * 24 * 60 * 60 * 1000;

export interface OtaReasonMeta {
  copyKey: string;
  retryable: boolean;
  manual: boolean;
}

const OTA_REASON_TABLE: Map<string, OtaReasonMeta> = new Map<string, OtaReasonMeta>([
  ['SIGNATURE_ENCODING_INVALID', { copyKey: 'signature_invalid', retryable: true, manual: true }],
  ['SIGNATURE_INVALID', { copyKey: 'signature_invalid', retryable: true, manual: true }],
  ['MANIFEST_PARSE_ERROR', { copyKey: 'manifest_invalid', retryable: true, manual: true }],
  ['MANIFEST_SCHEMA_INVALID', { copyKey: 'manifest_schema_invalid', retryable: true, manual: true }],
  ['SCHEMA_UNSUPPORTED', { copyKey: 'schema_unsupported', retryable: false, manual: true }],
  ['APP_ID_MISMATCH', { copyKey: 'app_id_mismatch', retryable: false, manual: true }],
  ['PLATFORM_UNSUPPORTED', { copyKey: 'platform_unsupported', retryable: false, manual: true }],
  ['ABI_UNSUPPORTED', { copyKey: 'abi_unsupported', retryable: false, manual: true }],
  ['NO_COMPATIBLE_VARIANT', { copyKey: 'no_compatible_variant', retryable: false, manual: true }],
  ['SDK_UNSUPPORTED', { copyKey: 'sdk_unsupported', retryable: false, manual: true }],
  ['API_UNSUPPORTED', { copyKey: 'api_unsupported', retryable: false, manual: true }],
  ['CHANNEL_NOT_ALLOWED', { copyKey: 'channel_not_allowed', retryable: false, manual: true }],
  ['ROLLOUT_DEFERRED', { copyKey: 'rollout_deferred', retryable: true, manual: true }],
  ['DOWNGRADE_BLOCKED', { copyKey: 'downgrade_blocked', retryable: false, manual: true }],
  ['MIN_VERSION_BLOCKED', { copyKey: 'min_version_blocked', retryable: false, manual: true }],
  ['VERSION_LABEL_MISMATCH', { copyKey: 'version_label_mismatch', retryable: false, manual: true }],
  ['NETWORK_ERROR', { copyKey: 'network_error', retryable: true, manual: true }],
  ['TIMEOUT', { copyKey: 'timeout', retryable: true, manual: true }],
  ['HTTP_ERROR', { copyKey: 'http_error', retryable: true, manual: true }],
  ['HTTP_NOT_FOUND', { copyKey: 'http_not_found', retryable: true, manual: true }],
  ['DOWNLOAD_FAILED', { copyKey: 'download_failed', retryable: true, manual: true }],
  ['DOWNLOAD_CANCELLED', { copyKey: 'download_cancelled', retryable: true, manual: false }],
  ['WIFI_REQUIRED', { copyKey: 'wifi_required', retryable: true, manual: true }],
  ['INSUFFICIENT_STORAGE', { copyKey: 'insufficient_storage', retryable: true, manual: true }],
  ['SIZE_MISMATCH', { copyKey: 'size_mismatch', retryable: true, manual: true }],
  ['SHA256_MISMATCH', { copyKey: 'sha256_mismatch', retryable: true, manual: true }],
  ['ANDROID_PACKAGE_NAME_MISMATCH', { copyKey: 'android_package_name_mismatch', retryable: false, manual: true }],
  ['ANDROID_SIGNING_CERT_MISMATCH', { copyKey: 'android_signing_cert_mismatch', retryable: false, manual: true }],
  ['ANDROID_VERSION_CODE_MISMATCH', { copyKey: 'android_version_code_mismatch', retryable: true, manual: true }],
  ['ANDROID_VERSION_NAME_MISMATCH', { copyKey: 'android_version_name_mismatch', retryable: true, manual: true }],
  ['INSTALL_PERMISSION_REQUIRED', { copyKey: 'install_permission_required', retryable: true, manual: true }],
  ['INSTALLER_UNAVAILABLE', { copyKey: 'installer_unavailable', retryable: true, manual: true }],
  ['INSTALL_CANCELLED', { copyKey: 'install_cancelled', retryable: true, manual: false }],
  ['GATEWAY_VERSION_TOO_OLD', { copyKey: 'gateway_version_too_old', retryable: false, manual: false }],
  ['GATEWAY_VERSION_UNAVAILABLE', { copyKey: 'gateway_version_unavailable', retryable: true, manual: false }],
  ['APP_VERSION_TOO_OLD', { copyKey: 'app_version_too_old', retryable: false, manual: false }],
  ['PROTOCOL_INCOMPATIBLE', { copyKey: 'protocol_incompatible', retryable: false, manual: false }],
  ['PROTOCOL_GATEWAY_OLD', { copyKey: 'protocol_gateway_old', retryable: false, manual: false }],
  ['PROTOCOL_APP_OLD', { copyKey: 'protocol_app_old', retryable: false, manual: false }],
  ['PUBKEY_PENDING', { copyKey: 'pubkey_pending', retryable: true, manual: true }],
  ['UNKNOWN', { copyKey: 'check_failed', retryable: true, manual: true }]
]);

export interface OtaDeviceInput {
  platform: string;
  appId: string;
  currentVersion: string;
  currentVersionCode: number;
  abi: string;
  api?: number;
  minSdk?: number;
  installId?: string;
  betaEnabled?: boolean;
}

export interface OtaCheckResult {
  status: string;
  ok: boolean;
  reason: string;
  message: string;
  retryable: boolean;
  manualDownload: boolean;
  variant?: OtaVariant;
  bucket?: number;
  detailReason?: string;
  schemaErrors?: OtaSchemaError[];
  blockedByMinVersion?: string;
  rolloutPercent?: number;
  currentVersionCode?: number;
  manifestVersionCode?: number;
  manifest?: OtaManifest;
}

export interface OtaNetworkCheckResult {
  ok: boolean;
  reason: string;
  message: string;
  retryable: boolean;
  manualDownload: boolean;
}

export function otaReasonMeta(reason: string): OtaReasonMeta {
  const meta: OtaReasonMeta | undefined = OTA_REASON_TABLE.get(reason);
  return meta === undefined ? { copyKey: 'check_failed', retryable: true, manual: true } : meta;
}

export function formatOtaSize(bytes: number): string {
  if (typeof bytes !== 'number' || !Number.isFinite(bytes) || bytes < 0) { return String(bytes) + ' B'; }
  if (bytes >= 1024 * 1024) { return (bytes / (1024 * 1024)).toFixed(2) + ' MB'; }
  if (bytes >= 1024) { return (bytes / 1024).toFixed(1) + ' KB'; }
  return String(bytes) + ' B';
}

function failureBasics(reason: string, vars?: Map<string, string>): OtaCheckResult {
  const meta: OtaReasonMeta = otaReasonMeta(reason);
  return {
    status: 'CHECK_FAILED',
    ok: false,
    reason: reason,
    message: formatOtaCopy(meta.copyKey, vars),
    retryable: meta.retryable,
    manualDownload: meta.manual
  };
}

export function otaFailure(reason: string, vars?: Map<string, string>): OtaCheckResult {
  return failureBasics(reason, vars);
}

/** 解析 manifest 原始字节（验签通过后的步骤）：严格 UTF-8 + JSON + schema 校验。 */
export function parseOtaManifestBytes(manifestBytes: Uint8Array): OtaCheckResult {
  if (manifestBytes === null || manifestBytes === undefined || typeof manifestBytes.length !== 'number') {
    return otaFailure('MANIFEST_PARSE_ERROR');
  }
  let text: string;
  try {
    text = utf8Decode(manifestBytes);
  } catch (e) {
    return otaFailure('MANIFEST_PARSE_ERROR');
  }
  let manifestObj: Object;
  try {
    manifestObj = JSON.parse(text) as Object;
  } catch (e) {
    return otaFailure('MANIFEST_PARSE_ERROR');
  }
  const schema = validateOtaManifest(manifestObj);
  if (!schema.ok) {
    let unsupported: boolean = false;
    for (let i: number = 0; i < schema.errors.length; i++) {
      if (schema.errors[i].code === 'schema_unsupported') { unsupported = true; break; }
    }
    const reason: string = unsupported ? 'SCHEMA_UNSUPPORTED' : 'MANIFEST_SCHEMA_INVALID';
    const result: OtaCheckResult = otaFailure(reason);
    result.schemaErrors = schema.errors;
    return result;
  }
  return {
    status: 'VERIFIED',
    ok: true,
    reason: '',
    message: '',
    retryable: false,
    manualDownload: false,
    manifest: manifestObj as OtaManifest
  };
}

function pickVariant(variants: OtaVariant[], betaEnabled: boolean): OtaVariant {
  const allowedChannels: string[] = betaEnabled ? ['beta', 'stable'] : ['stable'];
  const sorted: OtaVariant[] = variants.slice();
  sorted.sort((a: OtaVariant, b: OtaVariant): number => {
    if (b.versionCode !== a.versionCode) { return b.versionCode - a.versionCode; }
    const vc: number = compareOtaVersions(b.version, a.version);
    if (vc !== 0) { return vc; }
    return allowedChannels.indexOf(a.channel) - allowedChannels.indexOf(b.channel);
  });
  return sorted[0];
}

function noCompatible(reason: string): OtaCheckResult {
  const r: OtaCheckResult = otaFailure(reason);
  r.status = 'NO_COMPATIBLE_VARIANT';
  return r;
}

export function evaluateOtaUpdate(manifest: OtaManifest, device: OtaDeviceInput): OtaCheckResult {
  if (manifest === null || manifest === undefined || typeof manifest !== 'object' || device === null || device === undefined) {
    return otaFailure('UNKNOWN');
  }
  const schema = validateOtaManifest(manifest as Object);
  if (!schema.ok) {
    const r: OtaCheckResult = otaFailure('MANIFEST_SCHEMA_INVALID');
    r.schemaErrors = schema.errors;
    return r;
  }
  if (typeof device.platform !== 'string' || (device.platform !== 'android' && device.platform !== 'harmony')) {
    return otaFailure('PLATFORM_UNSUPPORTED');
  }
  if (!isValidOtaVersion(device.currentVersion) || !isValidOtaVersionCode(device.currentVersionCode)) {
    return otaFailure('UNKNOWN');
  }
  let platformEntry: OtaPlatformEntry | undefined = undefined;
  if (device.platform === 'harmony') {
    platformEntry = manifest.platforms.harmony;
  } else {
    platformEntry = manifest.platforms.android;
  }
  if (platformEntry === null || platformEntry === undefined || typeof platformEntry !== 'object') {
    return otaFailure('PLATFORM_UNSUPPORTED');
  }
  if (platformEntry.appId !== device.appId) {
    return otaFailure('APP_ID_MISMATCH');
  }
  const variants: OtaVariant[] = platformEntry.variants;
  if (!Array.isArray(variants) || variants.length === 0) {
    return noCompatible('NO_COMPATIBLE_VARIANT');
  }
  const abiVariants: OtaVariant[] = variants.filter((v: OtaVariant): boolean => v.abi === device.abi);
  if (abiVariants.length === 0) {
    return noCompatible('ABI_UNSUPPORTED');
  }
  // 系统版本门：Harmony 用 api（device.api），Android 用 minSdk（device.minSdk）。
  let sdkVariants: OtaVariant[] = [];
  if (device.platform === 'harmony') {
    const api: number | undefined = device.api;
    if (api === undefined || typeof api !== 'number' || !Number.isSafeInteger(api) || api < 1) {
      return noCompatible('API_UNSUPPORTED');
    }
    sdkVariants = abiVariants.filter((v: OtaVariant): boolean => v.api !== undefined && api >= v.api);
    if (sdkVariants.length === 0) { return noCompatible('API_UNSUPPORTED'); }
  } else {
    const minSdk: number | undefined = device.minSdk;
    if (minSdk === undefined || typeof minSdk !== 'number' || !Number.isSafeInteger(minSdk) || minSdk < 1) {
      return noCompatible('SDK_UNSUPPORTED');
    }
    sdkVariants = abiVariants.filter((v: OtaVariant): boolean => v.minSdk !== undefined && minSdk >= v.minSdk);
    if (sdkVariants.length === 0) { return noCompatible('SDK_UNSUPPORTED'); }
  }
  const betaEnabled: boolean = device.betaEnabled === true;
  const allowedChannels: string[] = betaEnabled ? ['beta', 'stable'] : ['stable'];
  const channelVariants: OtaVariant[] = sdkVariants.filter((v: OtaVariant): boolean =>
    allowedChannels.indexOf(v.channel) >= 0);
  if (channelVariants.length === 0) {
    const r: OtaCheckResult = otaFailure('CHANNEL_NOT_ALLOWED');
    r.status = 'CHANNEL_NOT_ALLOWED';
    return r;
  }
  const variant: OtaVariant = pickVariant(channelVariants, betaEnabled);
  const currentVersionCode: number = device.currentVersionCode;
  const currentVersion: string = device.currentVersion;

  if (variant.versionCode > currentVersionCode) {
    if (compareOtaVersions(currentVersion, variant.minVersion) < 0) {
      const r: OtaCheckResult = otaFailure('MIN_VERSION_BLOCKED');
      r.status = 'MIN_VERSION_BLOCKED';
      r.variant = variant;
      r.blockedByMinVersion = variant.minVersion;
      return r;
    }
    let bucket: number | undefined = undefined;
    if (typeof device.installId === 'string' && device.installId.length > 0) {
      try {
        bucket = rolloutBucket(device.installId);
      } catch (e) {
        bucket = undefined;
      }
    }
    if (variant.rolloutPercent < 100) {
      if (bucket === undefined || bucket >= variant.rolloutPercent) {
        const r: OtaCheckResult = otaFailure('ROLLOUT_DEFERRED');
        r.status = 'ROLLOUT_DEFERRED';
        r.variant = variant;
        if (bucket !== undefined) { r.bucket = bucket; }
        r.rolloutPercent = variant.rolloutPercent;
        return r;
      }
    }
    const vars: Map<string, string> = new Map<string, string>();
    vars.set('version', variant.version);
    vars.set('size', formatOtaSize(variant.size));
    const okResult: OtaCheckResult = {
      status: 'UPDATE_AVAILABLE',
      ok: true,
      reason: '',
      message: formatOtaCopy('update_available_message', vars),
      retryable: true,
      manualDownload: true,
      variant: variant,
      rolloutPercent: variant.rolloutPercent
    };
    if (bucket !== undefined) { okResult.bucket = bucket; }
    return okResult;
  }
  if (variant.versionCode === currentVersionCode) {
    if (variant.version === currentVersion) {
      return {
        status: 'UP_TO_DATE',
        ok: true,
        reason: '',
        message: otaCopyText('up_to_date'),
        retryable: false,
        manualDownload: false,
        variant: variant
      };
    }
    const r: OtaCheckResult = otaFailure('VERSION_LABEL_MISMATCH');
    r.variant = variant;
    return r;
  }
  const down: OtaCheckResult = otaFailure('DOWNGRADE_BLOCKED');
  down.status = 'DOWNGRADE_BLOCKED';
  down.variant = variant;
  down.currentVersionCode = currentVersionCode;
  down.manifestVersionCode = variant.versionCode;
  return down;
}

export interface OtaAutoCheckInput {
  nowMs: number;
  launchedAtMs: number;
  lastCheckAtMs?: number;
  frequency: string;
  startupDelayMs: number;
  checkedThisLaunch: boolean;
}

export function autoCheckIntervalMs(frequency: string): number {
  if (frequency === 'launch') { return 0; }
  if (frequency === 'daily') { return OTA_DAY_MS; }
  if (frequency === 'weekly') { return OTA_WEEK_MS; }
  return -1;
}

export function isOtaAutoCheckDue(input: OtaAutoCheckInput): boolean {
  const frequency: string = input.frequency;
  if (OTA_AUTO_CHECK_FREQUENCIES.indexOf(frequency) < 0) {
    throw new RangeError('invalid auto-check frequency: ' + String(frequency));
  }
  if (frequency === 'off') { return false; }
  if (!Number.isFinite(input.nowMs) || !Number.isFinite(input.launchedAtMs)) {
    throw new TypeError('nowMs and launchedAtMs must be finite numbers');
  }
  if (input.nowMs - input.launchedAtMs < input.startupDelayMs) { return false; }
  if (frequency === 'launch') { return input.checkedThisLaunch !== true; }
  const interval: number = autoCheckIntervalMs(frequency);
  if (input.lastCheckAtMs === undefined || input.lastCheckAtMs === null) { return true; }
  if (!Number.isFinite(input.lastCheckAtMs)) { return true; }
  const elapsed: number = input.nowMs - input.lastCheckAtMs;
  // 墙钟回拨不得永久抑制检查。
  if (elapsed < 0) { return true; }
  return elapsed >= interval;
}

export function isOtaDownloadAllowedOnNetwork(wifiOnly: boolean, networkType: string): OtaNetworkCheckResult {
  if (networkType === 'none') {
    const meta: OtaReasonMeta = otaReasonMeta('NETWORK_ERROR');
    return {
      ok: false, reason: 'NETWORK_ERROR', message: formatOtaCopy(meta.copyKey),
      retryable: meta.retryable, manualDownload: meta.manual
    };
  }
  if (wifiOnly && networkType !== 'wifi') {
    const meta2: OtaReasonMeta = otaReasonMeta('WIFI_REQUIRED');
    return {
      ok: false, reason: 'WIFI_REQUIRED', message: formatOtaCopy(meta2.copyKey),
      retryable: meta2.retryable, manualDownload: meta2.manual
    };
  }
  return { ok: true, reason: '', message: '', retryable: false, manualDownload: false };
}

export function otaHttpFailureFromStatus(status: number): OtaCheckResult {
  if (status === 404) { return otaFailure('HTTP_NOT_FOUND'); }
  const vars: Map<string, string> = new Map<string, string>();
  vars.set('status', String(status));
  return otaFailure('HTTP_ERROR', vars);
}

export interface OtaPackageVerifyResult {
  ok: boolean;
  reason: string;
  message: string;
  retryable: boolean;
  manualDownload: boolean;
}

/** 阶段A不下载安装包；此函数为后续下载器保留，按 阶段 verifyDownloadedPackage 对齐。 */
export function verifyOtaDownloadedPackage(actualSize: number, actualSha256: string,
  variant: OtaVariant): OtaPackageVerifyResult {
  if (actualSize !== variant.size) {
    const r: OtaCheckResult = otaFailure('SIZE_MISMATCH');
    return { ok: false, reason: r.reason, message: r.message, retryable: r.retryable, manualDownload: r.manualDownload };
  }
  if (typeof actualSha256 !== 'string' || actualSha256.toLowerCase() !== variant.sha256) {
    const r2: OtaCheckResult = otaFailure('SHA256_MISMATCH');
    return { ok: false, reason: r2.reason, message: r2.message, retryable: r2.retryable, manualDownload: r2.manualDownload };
  }
  return { ok: true, reason: '', message: '', retryable: false, manualDownload: false };
}

export interface OtaInstallPolicy {
  platform: string;
  kind: string;
  reserved: boolean;
  requiresDownload: boolean;
  requiresUserConfirmation: boolean;
  silentInstall: boolean;
  forceRestart: boolean;
  downgradeAllowed: boolean;
}

/**
 * 安装策略（阶段 getInstallPolicy 对齐）：
 *  - Harmony 阶段A（默认）：不下载/不调系统安装器；只提示新版并跳官网，由用户经系统确认侧载；
 *  - Harmony 上架后（harmonyMarketListed=true，当前不启用）：预留 AppGallery updateManager 分支
 *    （kind 仅作纯逻辑占位；本任务不调用任何 updateManager 能力）；
 *  - Android：FileProvider + 系统安装器（参考实现保留，Harmony 端不使用）。
 */
export function getOtaInstallPolicy(platform: string, harmonyMarketListed: boolean): OtaInstallPolicy {
  if (platform !== 'android' && platform !== 'harmony') {
    throw new TypeError('unsupported platform: ' + String(platform));
  }
  if (platform === 'android') {
    return {
      platform: platform, kind: 'android_file_provider_system_installer', reserved: false,
      requiresDownload: true, requiresUserConfirmation: true, silentInstall: false, forceRestart: false,
      downgradeAllowed: false
    };
  }
  if (harmonyMarketListed) {
    return {
      platform: platform, kind: 'harmony_appgallery_update_manager', reserved: true,
      requiresDownload: false, requiresUserConfirmation: true, silentInstall: false, forceRestart: false,
      downgradeAllowed: false
    };
  }
  return {
    platform: platform, kind: 'harmony_official_redirect_stage_a', reserved: false,
    requiresDownload: false, requiresUserConfirmation: true, silentInstall: false, forceRestart: false,
    downgradeAllowed: false
  };
}
