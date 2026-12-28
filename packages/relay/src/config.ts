import { readFileSync } from 'node:fs';
import path from 'node:path';
import { hashBridgeToken, isTokenHash } from './crypto.js';
import { RELAY_VERSION } from './types.js';

export interface RelayLimitsConfig {
  readonly maxFrameBytes: number;
  readonly pairAttempts: number;
  readonly pairWindowMs: number;
  readonly deviceRequestsPerMinute: number;
  readonly deviceBurst: number;
  readonly connectionRequestsPerMinute: number;
  readonly connectionBurst: number;
  readonly ipConnectionRequestsPerMinute: number;
  readonly ipConnectionBurst: number;
  readonly idleTimeoutMs: number;
  readonly heartbeatIntervalMs: number;
  readonly handshakeTimeoutMs: number;
  readonly pairOfferTtlMs: number;
  readonly maxPairOffers: number;
}

export interface RelayBridgeSeed {
  readonly bridgeId: string;
  readonly token?: string;
  readonly tokenHash?: string;
}

export interface RelayTlsConfig {
  readonly keyFile: string;
  readonly certFile: string;
}

export interface RelayConfig {
  readonly host?: string;
  readonly port?: number;
  readonly storagePath?: string;
  readonly bridges?: readonly RelayBridgeSeed[];
  readonly tls?: RelayTlsConfig;
  readonly trustProxy?: boolean;
  readonly limits?: Partial<RelayLimitsConfig>;
  readonly version?: string;
}

export interface ResolvedRelayConfig {
  readonly host: string;
  readonly port: number;
  readonly storagePath: string;
  readonly bridges: readonly RelayBridgeSeed[];
  readonly tls: RelayTlsConfig | undefined;
  readonly trustProxy: boolean;
  readonly limits: RelayLimitsConfig;
  readonly version: string;
}

export const DEFAULT_RELAY_PORT = 8787;
export const DEFAULT_RELAY_HOST = '127.0.0.1';

export const DEFAULT_LIMITS: RelayLimitsConfig = {
  maxFrameBytes: 16 * 1024 * 1024,
  pairAttempts: 5,
  pairWindowMs: 5 * 60 * 1000,
  deviceRequestsPerMinute: 60,
  deviceBurst: 10,
  connectionRequestsPerMinute: 120,
  connectionBurst: 20,
  ipConnectionRequestsPerMinute: 300,
  ipConnectionBurst: 60,
  idleTimeoutMs: 120 * 1000,
  heartbeatIntervalMs: 25 * 1000,
  handshakeTimeoutMs: 10 * 1000,
  pairOfferTtlMs: 5 * 60 * 1000,
  maxPairOffers: 4096,
};

function readPositive(value: unknown, fallback: number, max = Number.MAX_SAFE_INTEGER): number {
  return typeof value === 'number' && Number.isFinite(value) && value > 0
    ? Math.min(max, Math.floor(value))
    : fallback;
}

function readNonNegative(value: unknown, fallback: number, max = Number.MAX_SAFE_INTEGER): number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
    ? Math.min(max, Math.floor(value))
    : fallback;
}

function readString(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() !== '' ? value.trim() : undefined;
}

function parseBool(value: unknown, fallback: boolean): boolean {
  if (typeof value === 'boolean') return value;
  if (typeof value === 'string') {
    const lower = value.trim().toLowerCase();
    if (lower === '1' || lower === 'true' || lower === 'yes') return true;
    if (lower === '0' || lower === 'false' || lower === 'no') return false;
  }
  return fallback;
}

export function resolveRelayConfig(config: RelayConfig = {}): ResolvedRelayConfig {
  const rawLimits = config.limits ?? {};
  const limits: RelayLimitsConfig = {
    maxFrameBytes: readPositive(rawLimits.maxFrameBytes, DEFAULT_LIMITS.maxFrameBytes, 64 * 1024 * 1024),
    pairAttempts: readPositive(rawLimits.pairAttempts, DEFAULT_LIMITS.pairAttempts, 1000),
    pairWindowMs: readPositive(rawLimits.pairWindowMs, DEFAULT_LIMITS.pairWindowMs, 24 * 60 * 60 * 1000),
    deviceRequestsPerMinute: readPositive(rawLimits.deviceRequestsPerMinute, DEFAULT_LIMITS.deviceRequestsPerMinute, 1_000_000),
    deviceBurst: readPositive(rawLimits.deviceBurst, DEFAULT_LIMITS.deviceBurst, 100_000),
    connectionRequestsPerMinute: readPositive(rawLimits.connectionRequestsPerMinute, DEFAULT_LIMITS.connectionRequestsPerMinute, 1_000_000),
    connectionBurst: readPositive(rawLimits.connectionBurst, DEFAULT_LIMITS.connectionBurst, 100_000),
    ipConnectionRequestsPerMinute: readPositive(rawLimits.ipConnectionRequestsPerMinute, DEFAULT_LIMITS.ipConnectionRequestsPerMinute, 1_000_000),
    ipConnectionBurst: readPositive(rawLimits.ipConnectionBurst, DEFAULT_LIMITS.ipConnectionBurst, 100_000),
    idleTimeoutMs: readPositive(rawLimits.idleTimeoutMs, DEFAULT_LIMITS.idleTimeoutMs, 24 * 60 * 60 * 1000),
    heartbeatIntervalMs: readNonNegative(rawLimits.heartbeatIntervalMs, DEFAULT_LIMITS.heartbeatIntervalMs, 24 * 60 * 60 * 1000),
    handshakeTimeoutMs: readPositive(rawLimits.handshakeTimeoutMs, DEFAULT_LIMITS.handshakeTimeoutMs, 10 * 60 * 1000),
    pairOfferTtlMs: readPositive(rawLimits.pairOfferTtlMs, DEFAULT_LIMITS.pairOfferTtlMs, 24 * 60 * 60 * 1000),
    maxPairOffers: readPositive(rawLimits.maxPairOffers, DEFAULT_LIMITS.maxPairOffers, 1_000_000),
  };
  const rawBridges = Array.isArray(config.bridges) ? config.bridges : [];
  const bridges: RelayBridgeSeed[] = [];
  for (const raw of rawBridges) {
    if (typeof raw !== 'object' || raw === null) continue;
    const candidate = raw as RelayBridgeSeed;
    const bridgeId = readString(candidate.bridgeId);
    if (bridgeId === undefined || !/^[A-Za-z0-9_-]{4,128}$/.test(bridgeId)) {
      throw new Error('relay config: invalid bridgeId');
    }
    const token = readString(candidate.token);
    const tokenHash = readString(candidate.tokenHash);
    if (token === undefined && !isTokenHash(tokenHash)) {
      throw new Error('relay config: bridge needs token or tokenHash');
    }
    bridges.push({
      bridgeId,
      ...(token === undefined ? {} : { token }),
      ...(tokenHash === undefined ? {} : { tokenHash }),
    });
  }
  const tls = config.tls !== undefined
    && readString(config.tls.keyFile) !== undefined
    && readString(config.tls.certFile) !== undefined
    ? { keyFile: path.resolve(config.tls.keyFile), certFile: path.resolve(config.tls.certFile) }
    : undefined;
  return {
    host: readString(config.host) ?? DEFAULT_RELAY_HOST,
    port: typeof config.port === 'number' && Number.isInteger(config.port) && config.port >= 0 && config.port <= 65535
      ? config.port
      : DEFAULT_RELAY_PORT,
    storagePath: path.resolve(readString(config.storagePath) ?? path.join(process.cwd(), 'data', 'relay.db')),
    bridges,
    tls,
    trustProxy: parseBool(config.trustProxy, false),
    limits,
    version: readString(config.version) ?? RELAY_VERSION,
  };
}

export function bridgeTokenHash(seed: RelayBridgeSeed): string {
  if (seed.token !== undefined) return hashBridgeToken(seed.token);
  if (seed.tokenHash !== undefined) return seed.tokenHash;
  throw new Error('relay config: bridge seed has no token');
}

/** Load JSON config (if provided) and apply environment overrides. */
export function loadRelayConfig(filePath?: string, env: NodeJS.ProcessEnv = process.env): ResolvedRelayConfig {
  let raw: Record<string, unknown> = {};
  if (filePath !== undefined) {
    const parsed: unknown = JSON.parse(readFileSync(filePath, 'utf8'));
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
      throw new Error('relay config: root must be a JSON object');
    }
    raw = parsed as Record<string, unknown>;
  }
  const envHost = readString(env.RELAY_HOST);
  const envPort = env.RELAY_PORT !== undefined && env.RELAY_PORT.trim() !== '' ? Number(env.RELAY_PORT) : undefined;
  const envStorage = readString(env.RELAY_DB_PATH);
  const envBridgeId = readString(env.RELAY_BRIDGE_ID);
  const envBridgeToken = readString(env.RELAY_BRIDGE_TOKEN);
  const envTlsKey = readString(env.RELAY_TLS_KEY_FILE);
  const envTlsCert = readString(env.RELAY_TLS_CERT_FILE);
  const merged: RelayConfig = {
    host: envHost ?? (raw.host as string | undefined),
    port: envPort ?? (raw.port as number | undefined),
    storagePath: envStorage ?? (raw.storagePath as string | undefined),
    bridges: envBridgeId !== undefined && envBridgeToken !== undefined
      ? [{ bridgeId: envBridgeId, token: envBridgeToken }]
      : (raw.bridges as RelayBridgeSeed[] | undefined),
    tls: envTlsKey !== undefined && envTlsCert !== undefined
      ? { keyFile: envTlsKey, certFile: envTlsCert }
      : (raw.tls as RelayTlsConfig | undefined),
    trustProxy: env.RELAY_TRUST_PROXY !== undefined
      ? parseBool(env.RELAY_TRUST_PROXY, false)
      : (raw.trustProxy as boolean | undefined),
    limits: raw.limits as Partial<RelayLimitsConfig> | undefined,
    version: raw.version as string | undefined,
  };
  return resolveRelayConfig(merged);
}
