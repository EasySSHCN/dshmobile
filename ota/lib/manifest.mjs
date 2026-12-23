// Unified DshMobile mobile OTA manifest schema + validator.
// Signature is NOT part of this JSON: manifest.json is signed as raw bytes and the
// signature lives in manifest.json.sig (see signing.mjs). That avoids JSON canonicalization
// ambiguity across Node/Kotlin/ArkTS.

import {
  ABI_BY_PLATFORM,
  CHANNELS,
  MAX_NOTES_LENGTH,
  MAX_PROTOCOL_VERSION,
  MAX_ROLLOUT_PERCENT,
  MAX_VERSION_CODE,
  MIN_ROLLOUT_PERCENT,
  PLATFORMS,
  PROTOCOL_RANGE_KEYS,
  PROTOCOL_RANGE_MAX_SPAN,
  SCHEMA_ID,
  SDK_FIELD_BY_PLATFORM,
  VARIANT_URL_PREFIX,
} from './constants.mjs';
import { compareVersions, isValidVersion, isValidVersionCode } from './version.mjs';

const ROOT_KEYS = ['schema', 'generatedAt', 'platforms'];
const PLATFORM_KEYS = ['appId', 'variants'];
const COMMON_VARIANT_KEYS = [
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
  'protocolRange',
];
const MAX_PACKAGE_SIZE = 8 * 1024 * 1024 * 1024; // 8 GiB defensive cap, well within safe integer
const APP_ID_RE = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/;
const SHA256_RE = /^[0-9a-f]{64}$/;
const TIMESTAMP_RE = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?Z$/;

export function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function err(errors, code, path, message) {
  errors.push({ code, path, message });
}

function checkExactKeys(obj, allowed, required, path, errors) {
  for (const key of Object.keys(obj)) {
    if (!allowed.includes(key)) {
      err(errors, 'unknown_field', path ? `${path}.${key}` : key, `unknown field "${key}"`);
    }
  }
  for (const key of required) {
    if (!Object.prototype.hasOwnProperty.call(obj, key)) {
      err(errors, 'missing_field', path ? `${path}.${key}` : key, `missing required field "${key}"`);
    }
  }
}

export function isValidTimestamp(value) {
  if (typeof value !== 'string') return false;
  const m = TIMESTAMP_RE.exec(value);
  if (m === null) return false;
  const year = Number(m[1]);
  const month = Number(m[2]);
  const day = Number(m[3]);
  const hour = Number(m[4]);
  const minute = Number(m[5]);
  const second = Number(m[6]);
  const ms = m[7] === undefined ? 0 : Number(m[7].padEnd(3, '0'));
  if (month < 1 || month > 12 || day < 1 || day > 31) return false;
  if (hour > 23 || minute > 59 || second > 59) return false;
  const d = new Date(Date.UTC(year, month - 1, day, hour, minute, second, ms));
  return (
    d.getUTCFullYear() === year &&
    d.getUTCMonth() === month - 1 &&
    d.getUTCDate() === day &&
    d.getUTCHours() === hour &&
    d.getUTCMinutes() === minute &&
    d.getUTCSeconds() === second &&
    d.getUTCMilliseconds() === ms
  );
}

export function isValidAppId(value) {
  return typeof value === 'string' && value.length <= 128 && APP_ID_RE.test(value);
}

export function validateVariantUrl(platform, url) {
  if (typeof url !== 'string') return 'url must be a string';
  if (url.length > 512) return 'url length invalid';
  if (!url.startsWith(VARIANT_URL_PREFIX)) return `url must start with ${VARIANT_URL_PREFIX}`;
  const rest = url.slice(VARIANT_URL_PREFIX.length);
  if (rest.length < 5) return 'url length invalid';
  if (rest.includes('..') || rest.includes('//') || rest.endsWith('/')) return 'url path traversal/invalid';
  if (!/^[A-Za-z0-9][A-Za-z0-9._/-]*$/.test(rest)) return 'url path contains invalid characters';
  const segments = rest.split('/');
  if (segments.some((s) => s.length === 0 || s === '.' || s === '..')) return 'url path segment invalid';
  if (segments[0] !== platform) return `url must be under files/${platform}/`;
  const base = segments[segments.length - 1];
  if (base === 'manifest.json' || base === 'manifest.json.sig') return 'variant url cannot point at manifest';
  const expectedExt = platform === 'android' ? '.apk' : '.hap';
  if (!base.endsWith(expectedExt)) return `url must end with ${expectedExt}`;
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(base)) return 'url basename invalid';
  return null;
}

export function validateProtocolRange(value, path, errors) {
  if (!isPlainObject(value)) {
    err(errors, 'protocol_range_invalid', path, 'protocolRange must be an object with app/gateway');
    return;
  }
  checkExactKeys(value, PROTOCOL_RANGE_KEYS, PROTOCOL_RANGE_KEYS, path, errors);
  for (const key of PROTOCOL_RANGE_KEYS) {
    if (!Object.prototype.hasOwnProperty.call(value, key)) continue;
    const range = value[key];
    const rangePath = `${path}.${key}`;
    if (!Array.isArray(range) || range.length !== 2) {
      err(errors, 'protocol_range_invalid', rangePath, 'range must be [min, max]');
      continue;
    }
    const [min, max] = range;
    if (!Number.isSafeInteger(min) || !Number.isSafeInteger(max)) {
      err(errors, 'protocol_range_invalid', rangePath, 'range bounds must be integers');
      continue;
    }
    if (min < 1 || max > MAX_PROTOCOL_VERSION) {
      err(errors, 'protocol_range_invalid', rangePath, `bounds must be within 1..${MAX_PROTOCOL_VERSION}`);
      continue;
    }
    if (min > max) {
      err(errors, 'protocol_range_invalid', rangePath, 'min must be <= max');
      continue;
    }
    if (max - min > PROTOCOL_RANGE_MAX_SPAN) {
      err(errors, 'protocol_range_invalid', rangePath, `range span must be <= ${PROTOCOL_RANGE_MAX_SPAN}`);
    }
  }
}

export function validateVariant(platform, variant, index, errors, pathPrefix = '') {
  const path = `${pathPrefix}platforms.${platform}.variants[${index}]`;
  if (!isPlainObject(variant)) {
    err(errors, 'variant_not_object', path, 'variant must be an object');
    return;
  }
  const sdkField = SDK_FIELD_BY_PLATFORM[platform];
  const allowed = [...COMMON_VARIANT_KEYS, sdkField];
  const required = [...COMMON_VARIANT_KEYS, sdkField];
  checkExactKeys(variant, allowed, required, path, errors);
  const has = (key) => Object.prototype.hasOwnProperty.call(variant, key);

  if (has('version') && !isValidVersion(variant.version)) {
    err(errors, 'version_invalid', `${path}.version`, 'version must be MAJOR.MINOR.PATCH without leading zeros');
  }
  if (has('versionCode') && !isValidVersionCode(variant.versionCode)) {
    err(
      errors,
      'version_code_invalid',
      `${path}.versionCode`,
      `versionCode must be an integer in 1..${MAX_VERSION_CODE}`,
    );
  }
  if (has('url')) {
    const urlError = validateVariantUrl(platform, variant.url);
    if (urlError !== null) err(errors, 'url_invalid', `${path}.url`, urlError);
  }
  if (has('sha256') && (typeof variant.sha256 !== 'string' || !SHA256_RE.test(variant.sha256))) {
    err(errors, 'sha256_invalid', `${path}.sha256`, 'sha256 must be 64 lowercase hex characters');
  }
  if (has('size') && (!Number.isSafeInteger(variant.size) || variant.size <= 0 || variant.size > MAX_PACKAGE_SIZE)) {
    err(errors, 'size_invalid', `${path}.size`, 'size must be a positive safe integer');
  }
  if (has('abi') && (typeof variant.abi !== 'string' || !ABI_BY_PLATFORM[platform].includes(variant.abi))) {
    err(errors, 'abi_invalid', `${path}.abi`, `abi must be one of ${ABI_BY_PLATFORM[platform].join(', ')}`);
  }
  if (has(sdkField)) {
    const value = variant[sdkField];
    if (!Number.isSafeInteger(value) || value < 1 || value > 100000) {
      err(errors, sdkField === 'minSdk' ? 'min_sdk_invalid' : 'api_invalid', `${path}.${sdkField}`, `${sdkField} must be a positive integer`);
    }
  }
  if (has('channel') && (typeof variant.channel !== 'string' || !CHANNELS.includes(variant.channel))) {
    err(errors, 'channel_invalid', `${path}.channel`, `channel must be one of ${CHANNELS.join(', ')}`);
  }
  if (has('minVersion') && !isValidVersion(variant.minVersion)) {
    err(errors, 'min_version_invalid', `${path}.minVersion`, 'minVersion must be MAJOR.MINOR.PATCH');
  }
  if (has('notes')) {
    const notes = variant.notes;
    if (typeof notes !== 'string' || notes.trim().length === 0 || notes.length > MAX_NOTES_LENGTH) {
      err(errors, 'notes_invalid', `${path}.notes`, `notes must be a non-empty string of at most ${MAX_NOTES_LENGTH} chars`);
    } else if (/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/.test(notes)) {
      err(errors, 'notes_invalid', `${path}.notes`, 'notes contains disallowed control characters');
    }
  }
  if (has('publishedAt') && !isValidTimestamp(variant.publishedAt)) {
    err(errors, 'timestamp_invalid', `${path}.publishedAt`, 'publishedAt must be an ISO-8601 UTC timestamp ending in Z');
  }
  if (has('rolloutPercent')) {
    const p = variant.rolloutPercent;
    if (!Number.isSafeInteger(p) || p < MIN_ROLLOUT_PERCENT || p > MAX_ROLLOUT_PERCENT) {
      err(errors, 'rollout_invalid', `${path}.rolloutPercent`, `rolloutPercent must be an integer in ${MIN_ROLLOUT_PERCENT}..${MAX_ROLLOUT_PERCENT}`);
    }
  }
  if (has('minGatewayVersion') && !isValidVersion(variant.minGatewayVersion)) {
    err(errors, 'min_gateway_version_invalid', `${path}.minGatewayVersion`, 'minGatewayVersion must be MAJOR.MINOR.PATCH');
  }
  if (has('protocolRange')) {
    validateProtocolRange(variant.protocolRange, `${path}.protocolRange`, errors);
  }
  // Explicitly catch wrong-platform SDK field as unknown_field with a clearer path.
  const otherSdk = platform === 'android' ? 'api' : 'minSdk';
  if (has(otherSdk)) {
    // already reported as unknown_field by checkExactKeys; kept for documentation clarity
  }
}

export function validateManifest(manifest, options = {}) {
  const errors = [];
  if (!isPlainObject(manifest)) {
    err(errors, 'manifest_not_object', '', 'manifest must be a JSON object');
    return { ok: false, errors };
  }
  checkExactKeys(manifest, ROOT_KEYS, ROOT_KEYS, '', errors);

  if (Object.prototype.hasOwnProperty.call(manifest, 'schema') && manifest.schema !== SCHEMA_ID) {
    err(errors, 'schema_unsupported', 'schema', `schema must be "${SCHEMA_ID}"`);
  }
  if (Object.prototype.hasOwnProperty.call(manifest, 'generatedAt') && !isValidTimestamp(manifest.generatedAt)) {
    err(errors, 'timestamp_invalid', 'generatedAt', 'generatedAt must be an ISO-8601 UTC timestamp ending in Z');
  }
  if (!Object.prototype.hasOwnProperty.call(manifest, 'platforms') || !isPlainObject(manifest.platforms)) {
    if (Object.prototype.hasOwnProperty.call(manifest, 'platforms')) {
      err(errors, 'platforms_invalid', 'platforms', 'platforms must be an object');
    }
    return { ok: false, errors };
  }
  const platforms = manifest.platforms;
  checkExactKeys(platforms, PLATFORMS, PLATFORMS, 'platforms', errors);

  for (const platform of PLATFORMS) {
    if (!Object.prototype.hasOwnProperty.call(platforms, platform)) continue;
    const p = platforms[platform];
    const ppath = `platforms.${platform}`;
    if (!isPlainObject(p)) {
      err(errors, 'platform_invalid', ppath, 'platform entry must be an object');
      continue;
    }
    checkExactKeys(p, PLATFORM_KEYS, PLATFORM_KEYS, ppath, errors);
    if (Object.prototype.hasOwnProperty.call(p, 'appId') && !isValidAppId(p.appId)) {
      err(errors, 'app_id_invalid', `${ppath}.appId`, 'appId must be a dotted application identifier');
    }
    if (Object.prototype.hasOwnProperty.call(p, 'variants')) {
      if (!Array.isArray(p.variants)) {
        err(errors, 'variants_not_array', `${ppath}.variants`, 'variants must be an array');
        continue;
      }
      p.variants.forEach((variant, index) => validateVariant(platform, variant, index, errors));
      if (Array.isArray(options.requirePlatforms) && options.requirePlatforms.includes(platform) && p.variants.length === 0) {
        err(errors, 'variants_empty', `${ppath}.variants`, `platform ${platform} must have at least one variant`);
      }
      // Uniqueness + version/versionCode ordering inside each (abi, channel) group.
      const groups = new Map();
      for (const variant of p.variants) {
        if (!isPlainObject(variant) || typeof variant.abi !== 'string' || typeof variant.channel !== 'string') continue;
        const key = `${variant.abi}|${variant.channel}`;
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(variant);
      }
      for (const [key, list] of groups) {
        const seenCodes = new Set();
        const seenVersions = new Set();
        for (const v of list) {
          if (typeof v.versionCode !== 'number' || typeof v.version !== 'string') continue;
          if (seenCodes.has(v.versionCode) || seenVersions.has(v.version)) {
            err(errors, 'duplicate_variant', `${ppath}.variants`, `duplicate version/versionCode in group ${key}`);
          }
          seenCodes.add(v.versionCode);
          seenVersions.add(v.version);
        }
        const ordered = [...list].sort((a, b) => (a.versionCode ?? 0) - (b.versionCode ?? 0));
        for (let i = 1; i < ordered.length; i += 1) {
          const prev = ordered[i - 1];
          const cur = ordered[i];
          if (isValidVersion(prev.version) && isValidVersion(cur.version) && compareVersions(cur.version, prev.version) <= 0) {
            err(
              errors,
              'variant_version_order',
              `${ppath}.variants`,
              `group ${key}: version must strictly increase with versionCode (${prev.version}/${prev.versionCode} -> ${cur.version}/${cur.versionCode})`,
            );
          }
        }
      }
    }
  }

  const expectedAppId = options.expectedAppId;
  if (typeof expectedAppId === 'string') {
    for (const platform of PLATFORMS) {
      const p = platforms[platform];
      if (isPlainObject(p) && typeof p.appId === 'string' && p.appId !== expectedAppId) {
        err(errors, 'app_id_mismatch', `platforms.${platform}.appId`, `appId must be ${expectedAppId}`);
      }
    }
  }
  if (isPlainObject(options.expectedAppIds)) {
    for (const platform of PLATFORMS) {
      const expected = options.expectedAppIds[platform];
      const p = platforms[platform];
      if (typeof expected === 'string' && isPlainObject(p) && typeof p.appId === 'string' && p.appId !== expected) {
        err(errors, 'app_id_mismatch', `platforms.${platform}.appId`, `appId must be ${expected}`);
      }
    }
  }

  return { ok: errors.length === 0, errors };
}

export function getPlatformEntry(manifest, platform) {
  if (!isPlainObject(manifest) || !isPlainObject(manifest.platforms)) return null;
  const entry = manifest.platforms[platform];
  return isPlainObject(entry) ? entry : null;
}
