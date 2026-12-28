/**
 * TelemetryLogic: pure logic for opt-in anonymous usage statistics (DSHPlug API v1).
 *
 * No ArkUI/Kit dependency: host tests copy this file as .ts and execute it directly.
 * Privacy: only the whitelist fields from DSHPlug/App对接接口规范-20261223.md are ever built;
 * no hardware identifiers, location or behaviour data. The anonId is random (not hardware derived).
 */
import { bytesToHex } from './Protocol';

export const STATS_SCHEMA: number = 1;
export const STATS_APP: string = 'dshmobile';
export const STATS_PLATFORM: string = 'harmony';
export const STATS_CHANNEL_DEFAULT: string = 'unknown';
export const STATS_CHANNELS: string[] = ['official', 'github', 'gitee', 'npm', 'unknown'];
export const STATS_MIN_INTERVAL_MS: number = 24 * 60 * 60 * 1000;

export const DEFAULT_API_BASE_URL: string = 'https://dshplug.cn';
export const API_PATH_STATS_REPORT: string = '/api/v1/stats/report';
export const API_PATH_FEEDBACK_ATTACHMENTS: string = '/api/v1/feedback/attachments';
export const API_PATH_FEEDBACK: string = '/api/v1/feedback';
export const API_PATH_FEEDBACK_STATUS: string = '/api/v1/feedback/status';

/** Preferences keys (new keys, not part of the frozen 21-key list). */
export const STATS_ENABLED_KEY: string = 'usageStatsEnabled';
export const API_BASE_URL_KEY: string = 'apiBaseUrl';
export const ANON_ID_KEY: string = 'anonId';
export const STATS_LAST_ATTEMPT_AT_KEY: string = 'statsLastAttemptAt';
export const STATS_LAST_ATTEMPT_VERSION_KEY: string = 'statsLastAttemptVersion';

export interface StatsInput {
  anonId: string;
  version: string;
  build: string;
  os: string;
  lang: string;
  channel: string;
  ts: number;
}

export interface StatsPayload {
  schema: number;
  anonId: string;
  app: string;
  platform: string;
  version: string;
  build?: string;
  os?: string;
  lang?: string;
  channel?: string;
  ts?: number;
}

export interface ApiBaseUrlParse {
  ok: boolean;
  value: string;
}

export interface StatsMeta {
  lastAttemptAt: number;
  lastAttemptVersion: string;
}

/** 16..64 lowercase hex (no hardware derived identifiers). */
export function isValidAnonId(value: string): boolean {
  return typeof value === 'string' && /^[0-9a-f]{16,64}$/.test(value);
}

/** 16 random bytes -> 32 lowercase hex characters. */
export function makeAnonId(randomBytes: Uint8Array): string {
  if (randomBytes === null || randomBytes === undefined || randomBytes.length < 16) { return ''; }
  return bytesToHex(randomBytes.subarray(0, 16));
}

/** x.y.z with optional -/+ suffix (loose but rejects empty/whitespace). */
export function isValidAppVersion(value: string): boolean {
  return typeof value === 'string' && /^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z._-]+)?$/.test(value);
}

function isLoopbackHttp(value: string): boolean {
  const prefixes: string[] = ['http://127.0.0.1', 'http://localhost'];
  for (let i: number = 0; i < prefixes.length; i++) {
    const p: string = prefixes[i];
    if (value === p || value.startsWith(p + ':') || value.startsWith(p + '/')) { return true; }
  }
  return false;
}

/**
 * API base URL policy: https in general; http only for loopback test fixtures.
 * Empty/invalid values fall back to the production default.
 */
export function parseApiBaseUrl(raw: string | undefined | null): ApiBaseUrlParse {
  if (typeof raw !== 'string') { return { ok: false, value: DEFAULT_API_BASE_URL }; }
  let s: string = raw.trim();
  if (s.length === 0) { return { ok: false, value: DEFAULT_API_BASE_URL }; }
  while (s.length > 0 && s.charAt(s.length - 1) === '/') {
    s = s.substring(0, s.length - 1);
  }
  if (s.length === 0 || s.length > 200) { return { ok: false, value: DEFAULT_API_BASE_URL }; }
  if (/\s/.test(s) || s.indexOf('?') >= 0 || s.indexOf('#') >= 0) {
    return { ok: false, value: DEFAULT_API_BASE_URL };
  }
  if (!(s.startsWith('https://') || isLoopbackHttp(s))) {
    return { ok: false, value: DEFAULT_API_BASE_URL };
  }
  return { ok: true, value: s };
}

export function normalizeApiBaseUrl(raw: string | undefined | null): string {
  return parseApiBaseUrl(raw).value;
}

/** Accept only the enum values from the spec; everything else becomes unknown. */
export function normalizeStatsChannel(value: string): string {
  if (typeof value === 'string' && STATS_CHANNELS.indexOf(value) >= 0) { return value; }
  return STATS_CHANNEL_DEFAULT;
}

function clampText(value: string, max: number): string {
  if (typeof value !== 'string') { return ''; }
  const s: string = value.trim();
  if (s.length <= max) { return s; }
  return s.substring(0, max);
}

/**
 * deviceInfo.osFullName -> main version only ("HarmonyOS 6"), bounded to 40 chars.
 * Never includes build numbers or device identifiers.
 */
export function harmonyOsMajorLabel(fullName: string): string {
  if (typeof fullName !== 'string') { return ''; }
  const s: string = fullName.trim();
  if (s.length === 0) { return ''; }
  const m: RegExpMatchArray | null = s.match(/([0-9]+)/);
  if (m === null || m.length < 2) { return clampText(s, 40); }
  return clampText('HarmonyOS ' + m[1], 40);
}

/** Build the whitelist-only stats payload (optional empty fields are omitted). */
export function buildStatsPayload(input: StatsInput): StatsPayload {
  const payload: StatsPayload = {
    schema: STATS_SCHEMA,
    anonId: input.anonId,
    app: STATS_APP,
    platform: STATS_PLATFORM,
    version: clampText(input.version, 32)
  };
  const build: string = clampText(input.build, 32);
  if (build.length > 0) { payload.build = build; }
  const os: string = clampText(input.os, 40);
  if (os.length > 0) { payload.os = os; }
  const lang: string = clampText(input.lang, 16);
  if (lang.length > 0) { payload.lang = lang; }
  const channel: string = normalizeStatsChannel(input.channel);
  payload.channel = channel;
  if (typeof input.ts === 'number' && Number.isFinite(input.ts) && input.ts > 0) {
    payload.ts = Math.floor(input.ts);
  }
  return payload;
}

/** Field whitelist validation (used by tests and defensive checks; server enforces the same). */
export function isWhitelistedStatsPayload(payload: StatsPayload): boolean {
  const allowed: string[] = ['schema', 'anonId', 'app', 'platform', 'version', 'build', 'os', 'lang', 'channel', 'ts'];
  const keys: string[] = Object.keys(payload);
  for (let i: number = 0; i < keys.length; i++) {
    if (allowed.indexOf(keys[i]) < 0) { return false; }
  }
  if (payload.schema !== STATS_SCHEMA || !isValidAnonId(payload.anonId)) { return false; }
  if (payload.app !== STATS_APP || payload.platform !== STATS_PLATFORM) { return false; }
  if (!isValidAppVersion(payload.version)) { return false; }
  if (payload.build !== undefined && payload.build.length > 32) { return false; }
  if (payload.os !== undefined && payload.os.length > 40) { return false; }
  if (payload.lang !== undefined && payload.lang.length > 16) { return false; }
  if (payload.channel !== undefined && STATS_CHANNELS.indexOf(payload.channel) < 0) { return false; }
  return true;
}

/**
 * 24h debounce rules:
 *  - disabled or debug/QA build: never report;
 *  - version changed (and a previous attempt version is recorded): report immediately once;
 *  - first attempt (lastAttemptAt <= 0): due;
 *  - otherwise at most one attempt per 24h (clock skew backwards stays conservative).
 */
export function shouldReportStats(enabled: boolean, isDebugBuild: boolean, lastAttemptAt: number,
  lastAttemptVersion: string, currentVersion: string, nowMs: number): boolean {
  if (enabled !== true || isDebugBuild === true) { return false; }
  if (typeof currentVersion !== 'string' || currentVersion.length === 0) { return false; }
  if (typeof lastAttemptVersion === 'string' && lastAttemptVersion.length > 0
    && lastAttemptVersion !== currentVersion) {
    return true;
  }
  if (typeof lastAttemptAt !== 'number' || !Number.isFinite(lastAttemptAt) || lastAttemptAt <= 0) {
    return true;
  }
  if (typeof nowMs !== 'number' || !Number.isFinite(nowMs)) { return false; }
  if (nowMs < lastAttemptAt) { return false; }
  return nowMs - lastAttemptAt >= STATS_MIN_INTERVAL_MS;
}

export function statsMetaFromPrefs(lastAttemptAt: number, lastAttemptVersion: string): StatsMeta {
  const at: number = (typeof lastAttemptAt === 'number' && Number.isFinite(lastAttemptAt) && lastAttemptAt > 0)
    ? Math.floor(lastAttemptAt) : 0;
  const version: string = typeof lastAttemptVersion === 'string' ? lastAttemptVersion : '';
  return { lastAttemptAt: at, lastAttemptVersion: version };
}
