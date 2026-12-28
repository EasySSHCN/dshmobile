// DshMobile OTA M1/M2 shared constants (reference implementation for Harmony/Android ports).
// No third-party dependencies. Node >= 24.

export const SCHEMA_ID = 'dshmobile-ota-v1';
export const PUBKEY_SCHEMA_ID = 'dshmobile-ota-pubkey-v1';
export const VECTORS_SCHEMA_ID = 'dshmobile-ota-vectors-v1';

export const PLATFORMS = Object.freeze(['android', 'harmony']);
export const CHANNELS = Object.freeze(['stable', 'beta']);

// coordinator ruling (2026-12-20 sync): existing gz.trae.show domain, manifest at
// /dsh-mobile/ota/mobile/manifest.json(.sig), packages under files/<platform>/<file>.
export const OTA_BASE_URL = 'https://gz.trae.show/dsh-mobile/ota/mobile/';
export const MANIFEST_URL = `${OTA_BASE_URL}manifest.json`;
export const MANIFEST_SIG_URL = `${OTA_BASE_URL}manifest.json.sig`;
// Package directory template: https://gz.trae.show/dsh-mobile/ota/mobile/files/<platform>/<file>
export const PACKAGE_BASE_URL = `${OTA_BASE_URL}files/`;
export const PACKAGE_URL_TEMPLATE = `${PACKAGE_BASE_URL}<platform>/<file>`;
export function packageUrl(platform, fileName) {
  return `${PACKAGE_BASE_URL}${platform}/${fileName}`;
}
// Official manual download page (coordinator ruling; currently 404, must not be advertised as live).
export const OFFICIAL_DOWNLOAD_PAGE_URL = 'https://gz.trae.show/dsh-mobile/download/';

// Android keeps com.dshmobile.app (legacy default / Android package id).
export const DEFAULT_APP_ID = 'com.dshmobile.app';
// 2026-12-20 coordinator: Harmony final bundleName is show.trae.dshmobile (AGC AppID 6917624981131577259);
// Android keeps com.dshmobile.app. Manifests carry a per-platform appId that clients check against
// their own bundle/package id, so generation/verification defaults must be per platform.
export const APP_ID_BY_PLATFORM = Object.freeze({
  android: 'com.dshmobile.app',
  harmony: 'show.trae.dshmobile',
});
export function defaultAppIdForPlatform(platform) {
  return APP_ID_BY_PLATFORM[platform] ?? DEFAULT_APP_ID;
}
export const DEFAULT_PRIVATE_KEY_PATH = 'DshMobile/secrets/ota-manifest-ed25519.key';
export const DEFAULT_PUBKEY_PATH = 'DshMobile/ota/mobile/manifest-pubkey.json';

// coordinator ruling: 0.2.2 version baseline per platform, protocol gate minimums.
export const VERSION_BASELINE = Object.freeze({
  harmony: Object.freeze({ version: '0.2.2', versionCode: 4 }),
  android: Object.freeze({ version: '0.2.2', versionCode: 2 }),
});
export const MIN_GATEWAY_VERSION = '0.2.1';
export const DEFAULT_PROTOCOL_RANGE = Object.freeze({
  app: Object.freeze([1, 2]),
  gateway: Object.freeze([1, 2]),
});

// Production public key identity (official/final key material). coordinator approved adopting
// keyId dshmobile-ota-ed25519-90a9f0ec18d96bf4 on 2026-12-20 20:52; the public key document
// is active and embedded in both Android and Harmony OtaTrustConfig. The private key stays
// offline-controlled and is never read/printed by tooling beyond signing.
export const PRODUCTION_PUBKEY_STATUS_PENDING = 'pending-lb-confirmation';
export const PRODUCTION_PUBKEY_STATUS_ACTIVE = 'active';
export const PRODUCTION_PUBKEY_STATUSES = Object.freeze([
  PRODUCTION_PUBKEY_STATUS_ACTIVE,
  PRODUCTION_PUBKEY_STATUS_PENDING,
]);
export const PRODUCTION_KEY_ID = 'dshmobile-ota-ed25519-90a9f0ec18d96bf4';
export const PRODUCTION_PUBKEY_RAW_BASE64 = 'AJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94=';
export const PRODUCTION_PUBKEY_SPKI_BASE64 = 'MCowBQYDK2VwAyEAAJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94=';
export const PRODUCTION_PUBKEY_STATUS = PRODUCTION_PUBKEY_STATUS_ACTIVE;

// Variant URL rules: exact package prefix + files/<platform>/ + extension,
// no query/fragment/traversal. Old placeholder URLs without files/<platform>/ are rejected.
export const VARIANT_URL_PREFIX = PACKAGE_BASE_URL;

export const ABI_BY_PLATFORM = Object.freeze({
  android: Object.freeze(['arm64-v8a', 'armeabi-v7a', 'x86_64']),
  harmony: Object.freeze(['arm64', 'x86_64']),
});

// Platform-specific system floor field name.
// android -> minSdk (integer), harmony -> api (integer).
export const SDK_FIELD_BY_PLATFORM = Object.freeze({
  android: 'minSdk',
  harmony: 'api',
});

export const MAX_NOTES_LENGTH = 4000;
export const MAX_ROLLOUT_PERCENT = 100;
export const MIN_ROLLOUT_PERCENT = 0;
export const MAX_VERSION_CODE = 2_100_000_000;
export const MAX_PROTOCOL_VERSION = 64;
export const PROTOCOL_RANGE_KEYS = Object.freeze(['app', 'gateway']);
export const PROTOCOL_RANGE_MAX_SPAN = 16;

// Ed25519 signature over raw manifest bytes, encoded as strict base64.
// 64 raw bytes -> 88 base64 chars (ends with '='), no whitespace / no trailing newline.
export const SIGNATURE_ALGORITHM = 'Ed25519';
export const SIGNATURE_ENCODING = 'base64';
export const SIGNATURE_BYTES = 64;
export const SIGNATURE_BASE64_LENGTH = 88;
export const PUBLIC_KEY_BYTES = 32;
export const PUBLIC_KEY_ENCODING = 'raw-base64';

// DER SubjectPublicKeyInfo prefix for Ed25519 (RFC 8410): 302a300506032b6570032100 + 32 raw bytes.
export const ED25519_SPKI_DER_PREFIX_HEX = '302a300506032b6570032100';

export const KEY_ID_PREFIX = 'dshmobile-ota-ed25519-';

// Auto-check defaults (owner ruling: default once per day, changeable in settings).
export const AUTO_CHECK_FREQUENCIES = Object.freeze(['launch', 'daily', 'weekly', 'off']);
export const AUTO_CHECK_INTERVAL_MS = Object.freeze({
  launch: 0,
  daily: 24 * 60 * 60 * 1000,
  weekly: 7 * 24 * 60 * 60 * 1000,
  off: null,
});
export const DEFAULT_STARTUP_CHECK_DELAY_MS = 3000;
export const DEFAULT_UPDATE_SETTINGS = Object.freeze({
  autoCheck: 'daily',
  startupDelayMs: DEFAULT_STARTUP_CHECK_DELAY_MS,
  wifiOnly: true,
  betaChannel: false,
});
