/**
 * OtaManifest：dshmobile-ota-v1 清单 schema 严格校验（纯逻辑，不依赖系统 Kit）。
 * 与 DshMobile/ota/lib/manifest.mjs 对齐：未知字段/缺字段/类型/范围/URL/重复/单调性均拒绝；
 * variant URL 强制 https://gz.trae.show/dsh-mobile/ota/mobile/files/<platform>/<file>
 * （与 p61 契约一致：旧无 files/ 占位 URL、错误平台目录一律 url_invalid）；
 * 主机测试读取 vectors/manifest-negative.json（43 条负例 + fixtures/manifests/*）。
 */
import { compareOtaVersions, isValidOtaVersion, isValidOtaVersionCode } from './OtaVersion';

export const OTA_SCHEMA_ID: string = 'dshmobile-ota-v1';
export const OTA_PLATFORMS: string[] = ['android', 'harmony'];
export const OTA_CHANNELS: string[] = ['stable', 'beta'];
export const OTA_ABI_BY_PLATFORM_ANDROID: string[] = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
export const OTA_ABI_BY_PLATFORM_HARMONY: string[] = ['arm64', 'x86_64'];
export const OTA_MAX_NOTES_LENGTH: number = 4000;
export const OTA_MAX_VERSION_CODE: number = 2100000000;
export const OTA_MAX_PROTOCOL_VERSION: number = 64;
export const OTA_PROTOCOL_RANGE_MAX_SPAN: number = 16;
export const OTA_MAX_PACKAGE_SIZE: number = 8589934592;
export const OTA_VARIANT_URL_PREFIX: string = 'https://gz.trae.show/dsh-mobile/ota/mobile/files/';

const OTA_ROOT_KEYS: string[] = ['schema', 'generatedAt', 'platforms'];
const OTA_PLATFORM_KEYS: string[] = ['appId', 'variants'];
const OTA_COMMON_VARIANT_KEYS: string[] = [
  'version',
  'versionCode',
  'url',
  'sha256',
  'size',
  'abi',
  'channel',
  'minVersion',
  'notes',
  'publishedAt',
  'rolloutPercent',
  'minGatewayVersion',
  'protocolRange'
];
const OTA_PROTOCOL_RANGE_KEYS: string[] = ['app', 'gateway'];

const OTA_APP_ID_RE: RegExp = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/;
const OTA_SHA256_RE: RegExp = /^[0-9a-f]{64}$/;
const OTA_TIMESTAMP_RE: RegExp = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?Z$/;
const OTA_URL_PATH_RE: RegExp = /^[A-Za-z0-9][A-Za-z0-9._/-]*$/;
const OTA_URL_BASE_RE: RegExp = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const OTA_NOTES_CONTROL_RE: RegExp = /[\u0000-\u0008\u000B\u000C\u000E-\u001F]/;

export interface OtaProtocolRange {
  app: number[];
  gateway: number[];
}

export interface OtaVariant {
  version: string;
  versionCode: number;
  url: string;
  sha256: string;
  size: number;
  abi: string;
  channel: string;
  minVersion: string;
  notes: string;
  publishedAt: string;
  rolloutPercent: number;
  minGatewayVersion: string;
  protocolRange: OtaProtocolRange;
  /** Harmony 专属（android 变体不得出现）。 */
  api?: number;
  /** Android 专属（harmony 变体不得出现）。 */
  minSdk?: number;
}

export interface OtaPlatformEntry {
  appId: string;
  variants: OtaVariant[];
}

export interface OtaPlatforms {
  android: OtaPlatformEntry;
  harmony: OtaPlatformEntry;
}

export interface OtaManifest {
  schema: string;
  generatedAt: string;
  platforms: OtaPlatforms;
}

export interface OtaSchemaError {
  code: string;
  path: string;
  message: string;
}

export interface OtaSchemaResult {
  ok: boolean;
  errors: OtaSchemaError[];
}

export interface OtaManifestOptions {
  expectedAppId?: string;
  requirePlatforms?: string[];
}

export function isPlainOtaObject(value: Object | undefined | null): boolean {
  return value !== null && value !== undefined && typeof value === 'object'
    && !Array.isArray(value as Object);
}

function hasOwnKey(obj: Object, key: string): boolean {
  return Object.keys(obj).indexOf(key) >= 0;
}

function pushError(errors: OtaSchemaError[], code: string, path: string, message: string): void {
  errors.push({ code: code, path: path, message: message });
}

function checkExactOtaKeys(obj: Object, allowed: string[], required: string[], path: string,
  errors: OtaSchemaError[]): void {
  const keys: string[] = Object.keys(obj);
  for (let i: number = 0; i < keys.length; i++) {
    if (allowed.indexOf(keys[i]) < 0) {
      const keyPath: string = path.length > 0 ? path + '.' + keys[i] : keys[i];
      pushError(errors, 'unknown_field', keyPath, 'unknown field "' + keys[i] + '"');
    }
  }
  for (let j: number = 0; j < required.length; j++) {
    if (keys.indexOf(required[j]) < 0) {
      const keyPath2: string = path.length > 0 ? path + '.' + required[j] : required[j];
      pushError(errors, 'missing_field', keyPath2, 'missing required field "' + required[j] + '"');
    }
  }
}

function padMsString(raw: string): string {
  let s: string = raw;
  while (s.length < 3) { s += '0'; }
  return s;
}

export function isValidOtaTimestamp(value: string): boolean {
  if (typeof value !== 'string') { return false; }
  const m: RegExpExecArray | null = OTA_TIMESTAMP_RE.exec(value);
  if (m === null) { return false; }
  const year: number = Number(m[1]);
  const month: number = Number(m[2]);
  const day: number = Number(m[3]);
  const hour: number = Number(m[4]);
  const minute: number = Number(m[5]);
  const second: number = Number(m[6]);
  if (month < 1 || month > 12 || day < 1 || day > 31) { return false; }
  if (hour > 23 || minute > 59 || second > 59) { return false; }
  let ms: number = 0;
  if (m[7] !== undefined) { ms = Number(padMsString(m[7])); }
  const d: Date = new Date(Date.UTC(year, month - 1, day, hour, minute, second, ms));
  return d.getUTCFullYear() === year && d.getUTCMonth() === month - 1 && d.getUTCDate() === day
    && d.getUTCHours() === hour && d.getUTCMinutes() === minute && d.getUTCSeconds() === second
    && d.getUTCMilliseconds() === ms;
}

export function isValidOtaAppId(value: string): boolean {
  return typeof value === 'string' && value.length <= 128 && OTA_APP_ID_RE.test(value);
}

export function validateOtaVariantUrl(platform: string, url: string): string {
  if (typeof url !== 'string') { return 'url must be a string'; }
  if (url.length > 512) { return 'url length invalid'; }
  if (!url.startsWith(OTA_VARIANT_URL_PREFIX)) {
    return 'url must start with ' + OTA_VARIANT_URL_PREFIX;
  }
  const rest: string = url.substring(OTA_VARIANT_URL_PREFIX.length);
  if (rest.length < 5) { return 'url length invalid'; }
  if (rest.indexOf('..') >= 0 || rest.indexOf('//') >= 0 || rest.endsWith('/')) {
    return 'url path traversal/invalid';
  }
  if (!OTA_URL_PATH_RE.test(rest)) { return 'url path contains invalid characters'; }
  const segments: string[] = rest.split('/');
  for (let i: number = 0; i < segments.length; i++) {
    const seg: string = segments[i];
    if (seg.length === 0 || seg === '.' || seg === '..') { return 'url path segment invalid'; }
  }
  if (segments[0] !== platform) { return 'url must be under files/' + platform + '/'; }
  const base: string = segments[segments.length - 1];
  if (base === 'manifest.json' || base === 'manifest.json.sig') {
    return 'variant url cannot point at manifest';
  }
  const expectedExt: string = platform === 'android' ? '.apk' : '.hap';
  if (!base.endsWith(expectedExt)) { return 'url must end with ' + expectedExt; }
  if (!OTA_URL_BASE_RE.test(base)) { return 'url basename invalid'; }
  return '';
}

function validateRangeValue(value: Object, rangePath: string, errors: OtaSchemaError[]): void {
  if (!Array.isArray(value as Object)) {
    pushError(errors, 'protocol_range_invalid', rangePath, 'range must be [min, max]');
    return;
  }
  const arr: Object[] = value as Object[];
  if (arr.length !== 2) {
    pushError(errors, 'protocol_range_invalid', rangePath, 'range must be [min, max]');
    return;
  }
  const minRaw: Object = arr[0];
  const maxRaw: Object = arr[1];
  if (typeof minRaw !== 'number' || typeof maxRaw !== 'number'
    || !Number.isSafeInteger(minRaw as number) || !Number.isSafeInteger(maxRaw as number)) {
    pushError(errors, 'protocol_range_invalid', rangePath, 'range bounds must be integers');
    return;
  }
  const min: number = minRaw as number;
  const max: number = maxRaw as number;
  if (min < 1 || max > OTA_MAX_PROTOCOL_VERSION) {
    pushError(errors, 'protocol_range_invalid', rangePath,
      'bounds must be within 1..' + OTA_MAX_PROTOCOL_VERSION);
    return;
  }
  if (min > max) {
    pushError(errors, 'protocol_range_invalid', rangePath, 'min must be <= max');
    return;
  }
  if (max - min > OTA_PROTOCOL_RANGE_MAX_SPAN) {
    pushError(errors, 'protocol_range_invalid', rangePath,
      'range span must be <= ' + OTA_PROTOCOL_RANGE_MAX_SPAN);
  }
}

export function validateOtaProtocolRange(value: Object, path: string, errors: OtaSchemaError[]): void {
  if (!isPlainOtaObject(value)) {
    pushError(errors, 'protocol_range_invalid', path, 'protocolRange must be an object with app/gateway');
    return;
  }
  checkExactOtaKeys(value, OTA_PROTOCOL_RANGE_KEYS, OTA_PROTOCOL_RANGE_KEYS, path, errors);
  const raw: OtaProtocolRange = value as OtaProtocolRange;
  if (hasOwnKey(value, 'app')) {
    validateRangeValue(raw.app as Object, path + '.app', errors);
  }
  if (hasOwnKey(value, 'gateway')) {
    validateRangeValue(raw.gateway as Object, path + '.gateway', errors);
  }
}

function validateVariant(platform: string, variantObj: Object, index: number, errors: OtaSchemaError[]): void {
  const path: string = 'platforms.' + platform + '.variants[' + index + ']';
  if (!isPlainOtaObject(variantObj)) {
    pushError(errors, 'variant_not_object', path, 'variant must be an object');
    return;
  }
  const sdkField: string = platform === 'android' ? 'minSdk' : 'api';
  const allowed: string[] = OTA_COMMON_VARIANT_KEYS.slice();
  allowed.push(sdkField);
  const required: string[] = allowed.slice();
  checkExactOtaKeys(variantObj, allowed, required, path, errors);
  const v: OtaVariant = variantObj as OtaVariant;

  if (hasOwnKey(variantObj, 'version') && !isValidOtaVersion(v.version)) {
    pushError(errors, 'version_invalid', path + '.version', 'version must be MAJOR.MINOR.PATCH without leading zeros');
  }
  if (hasOwnKey(variantObj, 'versionCode') && !isValidOtaVersionCode(v.versionCode)) {
    pushError(errors, 'version_code_invalid', path + '.versionCode',
      'versionCode must be an integer in 1..' + OTA_MAX_VERSION_CODE);
  }
  if (hasOwnKey(variantObj, 'url')) {
    const urlError: string = validateOtaVariantUrl(platform, v.url);
    if (urlError.length > 0) { pushError(errors, 'url_invalid', path + '.url', urlError); }
  }
  if (hasOwnKey(variantObj, 'sha256')
    && (typeof v.sha256 !== 'string' || !OTA_SHA256_RE.test(v.sha256))) {
    pushError(errors, 'sha256_invalid', path + '.sha256', 'sha256 must be 64 lowercase hex characters');
  }
  if (hasOwnKey(variantObj, 'size')
    && (typeof v.size !== 'number' || !Number.isSafeInteger(v.size) || v.size <= 0
      || v.size > OTA_MAX_PACKAGE_SIZE)) {
    pushError(errors, 'size_invalid', path + '.size', 'size must be a positive safe integer');
  }
  if (hasOwnKey(variantObj, 'abi')) {
    const allowedAbis: string[] = platform === 'android' ? OTA_ABI_BY_PLATFORM_ANDROID : OTA_ABI_BY_PLATFORM_HARMONY;
    if (typeof v.abi !== 'string' || allowedAbis.indexOf(v.abi) < 0) {
      pushError(errors, 'abi_invalid', path + '.abi', 'abi must be one of ' + allowedAbis.join(', '));
    }
  }
  if (hasOwnKey(variantObj, sdkField)) {
    const sdkRaw: Object = platform === 'android' ? (v.minSdk as Object) : (v.api as Object);
    if (typeof sdkRaw !== 'number' || !Number.isSafeInteger(sdkRaw as number)
      || (sdkRaw as number) < 1 || (sdkRaw as number) > 100000) {
      const code: string = platform === 'android' ? 'min_sdk_invalid' : 'api_invalid';
      pushError(errors, code, path + '.' + sdkField, sdkField + ' must be a positive integer');
    }
  }
  if (hasOwnKey(variantObj, 'channel')
    && (typeof v.channel !== 'string' || OTA_CHANNELS.indexOf(v.channel) < 0)) {
    pushError(errors, 'channel_invalid', path + '.channel', 'channel must be one of ' + OTA_CHANNELS.join(', '));
  }
  if (hasOwnKey(variantObj, 'minVersion') && !isValidOtaVersion(v.minVersion)) {
    pushError(errors, 'min_version_invalid', path + '.minVersion', 'minVersion must be MAJOR.MINOR.PATCH');
  }
  if (hasOwnKey(variantObj, 'notes')) {
    const notes: string = v.notes;
    if (typeof notes !== 'string' || notes.trim().length === 0 || notes.length > OTA_MAX_NOTES_LENGTH) {
      pushError(errors, 'notes_invalid', path + '.notes',
        'notes must be a non-empty string of at most ' + OTA_MAX_NOTES_LENGTH + ' chars');
    } else if (OTA_NOTES_CONTROL_RE.test(notes)) {
      pushError(errors, 'notes_invalid', path + '.notes', 'notes contains disallowed control characters');
    }
  }
  if (hasOwnKey(variantObj, 'publishedAt') && !isValidOtaTimestamp(v.publishedAt)) {
    pushError(errors, 'timestamp_invalid', path + '.publishedAt',
      'publishedAt must be an ISO-8601 UTC timestamp ending in Z');
  }
  if (hasOwnKey(variantObj, 'rolloutPercent')) {
    const p: number = v.rolloutPercent;
    if (typeof p !== 'number' || !Number.isSafeInteger(p) || p < 0 || p > 100) {
      pushError(errors, 'rollout_invalid', path + '.rolloutPercent',
        'rolloutPercent must be an integer in 0..100');
    }
  }
  if (hasOwnKey(variantObj, 'minGatewayVersion') && !isValidOtaVersion(v.minGatewayVersion)) {
    pushError(errors, 'min_gateway_version_invalid', path + '.minGatewayVersion',
      'minGatewayVersion must be MAJOR.MINOR.PATCH');
  }
  if (hasOwnKey(variantObj, 'protocolRange')) {
    validateOtaProtocolRange(v.protocolRange as Object, path + '.protocolRange', errors);
  }
}

function validatePlatformEntry(platform: string, entryObj: Object, options: OtaManifestOptions,
  errors: OtaSchemaError[]): void {
  const ppath: string = 'platforms.' + platform;
  if (!isPlainOtaObject(entryObj)) {
    pushError(errors, 'platform_invalid', ppath, 'platform entry must be an object');
    return;
  }
  checkExactOtaKeys(entryObj, OTA_PLATFORM_KEYS, OTA_PLATFORM_KEYS, ppath, errors);
  const entry: OtaPlatformEntry = entryObj as OtaPlatformEntry;
  if (hasOwnKey(entryObj, 'appId') && !isValidOtaAppId(entry.appId)) {
    pushError(errors, 'app_id_invalid', ppath + '.appId', 'appId must be a dotted application identifier');
  }
  if (!hasOwnKey(entryObj, 'variants')) { return; }
  if (!Array.isArray(entry.variants as Object)) {
    pushError(errors, 'variants_not_array', ppath + '.variants', 'variants must be an array');
    return;
  }
  const variants: Object[] = entry.variants as Object[];
  for (let index: number = 0; index < variants.length; index++) {
    validateVariant(platform, variants[index], index, errors);
  }
  const requirePlatforms: string[] = options.requirePlatforms === undefined ? [] : options.requirePlatforms;
  if (requirePlatforms.indexOf(platform) >= 0 && variants.length === 0) {
    pushError(errors, 'variants_empty', ppath + '.variants',
      'platform ' + platform + ' must have at least one variant');
  }
  // 同 (abi, channel) 分组内 version/versionCode 唯一且 version 随 versionCode 严格递增。
  const groups: Map<string, OtaVariant[]> = new Map<string, OtaVariant[]>();
  for (let i: number = 0; i < variants.length; i++) {
    const cand: Object = variants[i];
    if (!isPlainOtaObject(cand)) { continue; }
    const cv: OtaVariant = cand as OtaVariant;
    if (typeof cv.abi !== 'string' || typeof cv.channel !== 'string') { continue; }
    const key: string = cv.abi + '|' + cv.channel;
    let list: OtaVariant[] | undefined = groups.get(key);
    if (list === undefined) {
      list = [];
      groups.set(key, list);
    }
    list.push(cv);
  }
  groups.forEach((list: OtaVariant[], key: string) => {
    const seenCodes: Set<number> = new Set<number>();
    const seenVersions: Set<string> = new Set<string>();
    for (let i: number = 0; i < list.length; i++) {
      const item: OtaVariant = list[i];
      if (typeof item.versionCode !== 'number' || typeof item.version !== 'string') { continue; }
      if (seenCodes.has(item.versionCode) || seenVersions.has(item.version)) {
        pushError(errors, 'duplicate_variant', ppath + '.variants',
          'duplicate version/versionCode in group ' + key);
      }
      seenCodes.add(item.versionCode);
      seenVersions.add(item.version);
    }
    const ordered: OtaVariant[] = list.slice();
    ordered.sort((a: OtaVariant, b: OtaVariant): number => a.versionCode - b.versionCode);
    for (let i: number = 1; i < ordered.length; i++) {
      const prev: OtaVariant = ordered[i - 1];
      const cur: OtaVariant = ordered[i];
      if (isValidOtaVersion(prev.version) && isValidOtaVersion(cur.version)
        && compareOtaVersions(cur.version, prev.version) <= 0) {
        pushError(errors, 'variant_version_order', ppath + '.variants',
          'group ' + key + ': version must strictly increase with versionCode');
      }
    }
  });
}

export function validateOtaManifest(manifest: Object, options?: OtaManifestOptions): OtaSchemaResult {
  const errors: OtaSchemaError[] = [];
  const opts: OtaManifestOptions = options === undefined ? {} : options;
  if (!isPlainOtaObject(manifest)) {
    pushError(errors, 'manifest_not_object', '', 'manifest must be a JSON object');
    return { ok: false, errors: errors };
  }
  checkExactOtaKeys(manifest, OTA_ROOT_KEYS, OTA_ROOT_KEYS, '', errors);
  const m: OtaManifest = manifest as OtaManifest;
  if (hasOwnKey(manifest, 'schema') && m.schema !== OTA_SCHEMA_ID) {
    pushError(errors, 'schema_unsupported', 'schema', 'schema must be "' + OTA_SCHEMA_ID + '"');
  }
  if (hasOwnKey(manifest, 'generatedAt') && !isValidOtaTimestamp(m.generatedAt)) {
    pushError(errors, 'timestamp_invalid', 'generatedAt', 'generatedAt must be an ISO-8601 UTC timestamp ending in Z');
  }
  if (!hasOwnKey(manifest, 'platforms')) {
    return { ok: false, errors: errors };
  }
  if (!isPlainOtaObject(m.platforms as Object)) {
    pushError(errors, 'platforms_invalid', 'platforms', 'platforms must be an object');
    return { ok: false, errors: errors };
  }
  const platformsObj: Object = m.platforms as Object;
  checkExactOtaKeys(platformsObj, OTA_PLATFORMS, OTA_PLATFORMS, 'platforms', errors);
  for (let i: number = 0; i < OTA_PLATFORMS.length; i++) {
    const platform: string = OTA_PLATFORMS[i];
    if (!hasOwnKey(platformsObj, platform)) { continue; }
    const entryObj: Object = platform === 'android'
      ? (m.platforms.android as Object) : (m.platforms.harmony as Object);
    validatePlatformEntry(platform, entryObj, opts, errors);
  }
  if (typeof opts.expectedAppId === 'string') {
    for (let i: number = 0; i < OTA_PLATFORMS.length; i++) {
      const platform: string = OTA_PLATFORMS[i];
      if (!hasOwnKey(platformsObj, platform)) { continue; }
      const entryObj: Object = platform === 'android'
        ? (m.platforms.android as Object) : (m.platforms.harmony as Object);
      if (!isPlainOtaObject(entryObj)) { continue; }
      const entry: OtaPlatformEntry = entryObj as OtaPlatformEntry;
      if (typeof entry.appId === 'string' && entry.appId !== opts.expectedAppId) {
        pushError(errors, 'app_id_mismatch', 'platforms.' + platform + '.appId',
          'appId must be ' + opts.expectedAppId);
      }
    }
  }
  return { ok: errors.length === 0, errors: errors };
}

export function getOtaPlatformEntry(manifest: OtaManifest, platform: string): OtaPlatformEntry | undefined {
  if (manifest === null || manifest === undefined || manifest.platforms === undefined) { return undefined; }
  if (platform === 'android') { return manifest.platforms.android; }
  if (platform === 'harmony') { return manifest.platforms.harmony; }
  return undefined;
}
