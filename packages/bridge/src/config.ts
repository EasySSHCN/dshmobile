import { readFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { BRIDGE_VERSION } from './types.js';

/** F1 固定端口（2026-12-22 裁决）：LAN 直连监听默认端口——重启后不变，防火墙规则一次加好永久有效。 */
export const DEFAULT_LAN_LISTEN_PORT: number = 62308;

export interface BridgeQueueConfig {
  readonly maxFrames: number;
  readonly maxBytes: number;
  readonly ttlMs: number;
}

export interface BridgeConfig {
  readonly profileId?: string;
  readonly instanceFile?: string;
  readonly relayUrl?: string;
  readonly bridgeId?: string;
  readonly bridgeToken?: string;
  readonly maxFrameBytes?: number;
  readonly queue?: Partial<BridgeQueueConfig>;
  readonly heartbeatIntervalMs?: number;
  readonly heartbeatMissLimit?: number;
  readonly connectTimeoutMs?: number;
  readonly authTimeoutMs?: number;
  readonly backoffBaseMs?: number;
  readonly backoffMaxMs?: number;
  readonly backoffJitterRatio?: number;
  readonly discoveryRetryMs?: number;
  readonly discoveryWatchIntervalMs?: number;
  readonly commandPollMs?: number;
  readonly controlRetryMs?: number;
  readonly httpTimeoutMs?: number;
  readonly transportTimeoutMs?: number;
  readonly gatewayUnhealthyLimit?: number;
  readonly gatewayRetryMs?: number;
  readonly commandTtlMs?: number;
  readonly version?: string;
  // --- LAN direct connection (0.2.5 M2, design doc §5; F1 固定端口 2026-12-22) ---
  readonly lanEnable?: boolean;
  /** F1 固定端口：config.json `lanPort` 字段（lanListenPort 的别名，裁决口径）；显式 0 = 系统分配。 */
  readonly lanPort?: number;
  readonly lanListenPort?: number;
  readonly lanAdvertiseIps?: readonly string[];
  readonly lanAdvertiseIntervalMs?: number;
  readonly lanIdleTimeoutMs?: number;
  readonly lanCertDir?: string;
  /** A 根修（2026-12-23 裁定）：前期裁定 注册表快照落盘路径；缺省 = lanCertDir/device-registry.json。 */
  readonly registryStatePath?: string;
  // --- 0.3.0 M2 跨网打洞（设计稿 前期裁定：自建 STUN，gz relay 同机；公共 STUN 默认关） ---
  /** STUN 服务器主机（空 = 不探测、不发 srflx 候选；env DSH_MOBILE_STUN_HOST）。 */
  readonly stunHost?: string;
  readonly stunPort?: number;
  /** 打洞候选开关（stunHost 非空且本项 true 才发 srflx；env DSH_MOBILE_HOLEPUNCH_ENABLE）。 */
  readonly holepunchEnable?: boolean;
  readonly stunProbeTimeoutMs?: number;
  /**
   * R9-04 方案 D：显式端口映射开关（外部 62308/TCP → bridge 监听端口，静态映射/路由器配置）。
   * 仅当本项 true 时才用 relay 回传的 observedPublicIp 生成 srflx 候选（公网 IP + 62308）；
   * 缺省 false = 不广告 srflx、回退 RELAY。env DSH_MOBILE_PORT_MAPPING_ENABLE=1 开启。
   */
  readonly portMappingEnable?: boolean;
  /** I-01 显式三码下发开关（默认 false；env DSH_MOBILE_SESSION_ERROR_CODES_ENABLE 显式开启）。 */
  readonly sessionErrorCodesEnable?: boolean;
}

export interface ResolvedBridgeConfig {
  readonly profileId: string;
  readonly instanceFile: string;
  readonly relayUrl: string;
  readonly bridgeId: string;
  readonly bridgeToken: string;
  readonly maxFrameBytes: number;
  readonly queue: BridgeQueueConfig;
  readonly heartbeatIntervalMs: number;
  readonly heartbeatMissLimit: number;
  readonly connectTimeoutMs: number;
  readonly authTimeoutMs: number;
  readonly backoffBaseMs: number;
  readonly backoffMaxMs: number;
  readonly backoffJitterRatio: number;
  readonly discoveryRetryMs: number;
  readonly discoveryWatchIntervalMs: number;
  readonly commandPollMs: number;
  readonly controlRetryMs: number;
  readonly httpTimeoutMs: number;
  readonly transportTimeoutMs: number;
  readonly gatewayUnhealthyLimit: number;
  readonly gatewayRetryMs: number;
  readonly commandTtlMs: number;
  readonly version: string;
  readonly lanEnable: boolean;
  readonly lanListenPort: number;
  readonly lanAdvertiseIps: readonly string[];
  readonly lanAdvertiseIntervalMs: number;
  readonly lanIdleTimeoutMs: number;
  readonly lanCertDir: string;
  readonly registryStatePath: string;
  readonly stunHost: string;
  readonly stunPort: number;
  readonly holepunchEnable: boolean;
  readonly stunProbeTimeoutMs: number;
  readonly portMappingEnable: boolean;
  readonly sessionErrorCodesEnable: boolean;
}

function safeFilePart(value: string): string {
  const cleaned = value.replace(/[^A-Za-z0-9._-]/g, '_');
  return cleaned === '' || cleaned === '.' || cleaned === '..' ? 'default' : cleaned;
}

export function defaultInstanceFile(profileId: string, env: NodeJS.ProcessEnv = process.env): string {
  const localAppData = env.LOCALAPPDATA;
  if (typeof localAppData === 'string' && localAppData.trim() !== '') {
    return path.join(localAppData, 'dsh-mobile-gateway', 'instances', `${safeFilePart(profileId)}.json`);
  }
  if (process.platform === 'win32') {
    return path.join(os.homedir(), 'AppData', 'Local', 'dsh-mobile-gateway', 'instances', `${safeFilePart(profileId)}.json`);
  }
  const xdg = env.XDG_DATA_HOME;
  const base = typeof xdg === 'string' && xdg.trim() !== '' ? xdg : path.join(os.homedir(), '.local', 'share');
  return path.join(base, 'dsh-mobile-gateway', 'instances', `${safeFilePart(profileId)}.json`);
}

/**
 * Persisted self-signed LAN cert dir (fingerprint must survive restarts so the
 * phone-side hostFp pin stays valid). Mirrors defaultInstanceFile's base logic
 * under a bridge-owned data dir.
 */
export function defaultLanCertDir(profileId: string, env: NodeJS.ProcessEnv = process.env): string {
  const localAppData = env.LOCALAPPDATA;
  let base: string;
  if (typeof localAppData === 'string' && localAppData.trim() !== '') {
    base = localAppData;
  } else if (process.platform === 'win32') {
    base = path.join(os.homedir(), 'AppData', 'Local');
  } else {
    const xdg = env.XDG_DATA_HOME;
    base = typeof xdg === 'string' && xdg.trim() !== '' ? xdg : path.join(os.homedir(), '.local', 'share');
  }
  return path.join(base, 'dsh-mobile-bridge', 'lan-cert', safeFilePart(profileId));
}

function positive(value: unknown, fallback: number, max = Number.MAX_SAFE_INTEGER): number {
  return typeof value === 'number' && Number.isFinite(value) && value > 0
    ? Math.min(max, Math.floor(value))
    : fallback;
}

function positiveFraction(value: unknown, fallback: number): number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 && value <= 1 ? value : fallback;
}

function readString(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() !== '' ? value.trim() : undefined;
}

function validateRelayUrl(raw: string): string {
  const url = new URL(raw);
  if (url.protocol !== 'ws:' && url.protocol !== 'wss:') throw new Error('bridge config: relayUrl must use ws or wss');
  if (url.username !== '' || url.password !== '') throw new Error('bridge config: relayUrl must not contain credentials');
  if (url.search !== '' || url.hash !== '') throw new Error('bridge config: relayUrl must not contain query or fragment');
  return url.toString();
}

/**
 * F1 固定端口归一（2026-12-22 裁决）：
 * - 缺省（未配置）→ DEFAULT_LAN_LISTEN_PORT（62308，重启后端口不变）；
 * - 显式 0 → 0（系统分配，测试/临时实例用）；
 * - 显式合法端口 → 原值；非法（负数/非有限/超界）→ 回退默认 62308。
 */
function normalizeLanListenPort(value: unknown): number {
  if (value === 0) return 0;
  if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0 || value > 65535) {
    return DEFAULT_LAN_LISTEN_PORT;
  }
  return Math.floor(value);
}

/** 显式端口映射开关：缺省 false（保守；没有映射就不广告 srflx）。 */
function readPortMappingEnable(value: unknown, env: NodeJS.ProcessEnv): boolean {
  if (typeof value === 'boolean') return value;
  const raw = readString(value) ?? readString(env.DSH_MOBILE_PORT_MAPPING_ENABLE);
  return raw === '1' || raw === 'true' || raw === 'yes';
}

/** I-01 显式三码开关：缺省 false（关闭时保持旧行为；env 须显式 1/true/yes 开启）。 */
function readSessionErrorCodesEnable(value: unknown, env: NodeJS.ProcessEnv): boolean {
  if (typeof value === 'boolean') return value;
  const raw = readString(value) ?? readString(env.DSH_MOBILE_SESSION_ERROR_CODES_ENABLE);
  return raw === '1' || raw === 'true' || raw === 'yes';
}

function readPortFromEnv(raw: string | undefined): number | undefined {
  if (typeof raw !== 'string' || raw.trim() === '') return undefined;
  const parsed = Number.parseInt(raw.trim(), 10);
  return Number.isFinite(parsed) ? parsed : undefined;
}

export function resolveBridgeConfig(config: BridgeConfig = {}, env: NodeJS.ProcessEnv = process.env): ResolvedBridgeConfig {
  const profileId = readString(config.profileId) ?? readString(env.DSH_MOBILE_PROFILE_ID) ?? 'default';
  const instanceFile = path.resolve(
    readString(config.instanceFile)
      ?? readString(env.DSH_MOBILE_INSTANCE_FILE)
      ?? defaultInstanceFile(profileId, env),
  );
  const rawRelayUrl = readString(config.relayUrl) ?? readString(env.DSH_MOBILE_RELAY_URL) ?? 'ws://127.0.0.1:8787';
  const relayUrl = validateRelayUrl(rawRelayUrl);
  const bridgeId = readString(config.bridgeId) ?? readString(env.DSH_MOBILE_BRIDGE_ID) ?? '';
  const bridgeToken = readString(config.bridgeToken) ?? readString(env.DSH_MOBILE_BRIDGE_TOKEN) ?? '';
  const rawQueue = config.queue ?? {};
  const maxFrameBytes = positive(config.maxFrameBytes, 16 * 1024 * 1024, 64 * 1024 * 1024);
  const lanEnableRaw = config.lanEnable ?? readString(env.DSH_MOBILE_LAN_ENABLE);
  const lanEnable = typeof lanEnableRaw === 'boolean'
    ? lanEnableRaw
    : !(lanEnableRaw === '0' || lanEnableRaw === 'false' || lanEnableRaw === 'no');
  const lanAdvertiseIpsRaw = config.lanAdvertiseIps ?? readString(env.DSH_MOBILE_LAN_ADVERTISE_IPS);
  const lanAdvertiseIps = Array.isArray(lanAdvertiseIpsRaw)
    ? lanAdvertiseIpsRaw.filter((item): item is string => typeof item === 'string' && item.trim() !== '')
    : typeof lanAdvertiseIpsRaw === 'string'
      ? lanAdvertiseIpsRaw.split(',').map((item) => item.trim()).filter((item) => item !== '')
      : [];
  const holepunchRaw = config.holepunchEnable ?? readString(env.DSH_MOBILE_HOLEPUNCH_ENABLE);
  const holepunchEnable = typeof holepunchRaw === 'boolean'
    ? holepunchRaw
    : !(holepunchRaw === '0' || holepunchRaw === 'false' || holepunchRaw === 'no');
  return {
    profileId,
    instanceFile,
    relayUrl,
    bridgeId,
    bridgeToken,
    maxFrameBytes,
    queue: {
      maxFrames: positive(rawQueue.maxFrames, 256, 100_000),
      // Default budget must fit at least one maximum-size frame: the protocol
      // allows a 16MiB outer frame (e.g. a valid multi-image prompt).
      maxBytes: positive(rawQueue.maxBytes, maxFrameBytes, 256 * 1024 * 1024),
      ttlMs: positive(rawQueue.ttlMs, 10_000, 24 * 60 * 60 * 1000),
    },
    heartbeatIntervalMs: positive(config.heartbeatIntervalMs, 25_000, 24 * 60 * 60 * 1000),
    heartbeatMissLimit: positive(config.heartbeatMissLimit, 2, 100),
    connectTimeoutMs: positive(config.connectTimeoutMs, 10_000, 10 * 60 * 1000),
    authTimeoutMs: positive(config.authTimeoutMs, 10_000, 10 * 60 * 1000),
    backoffBaseMs: positive(config.backoffBaseMs, 1000, 10 * 60 * 1000),
    backoffMaxMs: positive(config.backoffMaxMs, 30_000, 24 * 60 * 60 * 1000),
    backoffJitterRatio: positiveFraction(config.backoffJitterRatio, 0.2),
    discoveryRetryMs: positive(config.discoveryRetryMs, 1000, 10 * 60 * 1000),
    discoveryWatchIntervalMs: positive(config.discoveryWatchIntervalMs, 5000, 24 * 60 * 60 * 1000),
    commandPollMs: positive(config.commandPollMs, 1000, 10 * 60 * 1000),
    controlRetryMs: positive(config.controlRetryMs, 1000, 10 * 60 * 1000),
    // The DSH Host's event loop can stall ~4.8s on first provider load (measured
    // in the headless e2e run). Control/health requests must ride that out:
    // 20s = ~4x the observed stall. /transport is heavier (it may await a Host
    // dispatch), so its default stays above the control timeout.
    httpTimeoutMs: positive(config.httpTimeoutMs, 20_000, 10 * 60 * 1000),
    transportTimeoutMs: positive(config.transportTimeoutMs, 30_000, 10 * 60 * 1000),
    // Consecutive `health_unreachable` probes tolerated before the watchdog
    // treats the gateway as dead (`gateway_invalid`). Non-transient discovery
    // failures (PID gone, port closed, instance changed, health mismatch)
    // still invalidate on the first check.
    gatewayUnhealthyLimit: positive(config.gatewayUnhealthyLimit, 2, 100),
    gatewayRetryMs: positive(config.gatewayRetryMs, 250, 10 * 60 * 1000),
    commandTtlMs: positive(config.commandTtlMs, 300_000, 24 * 60 * 60 * 1000),
    version: readString(config.version) ?? BRIDGE_VERSION,
    lanEnable,
    // F1 固定端口（2026-12-22）：config.lanListenPort → config.lanPort（裁决字段名）→ env → 默认 62308。
    lanListenPort: normalizeLanListenPort(
      config.lanListenPort
      ?? config.lanPort
      ?? readPortFromEnv(env.DSH_MOBILE_LAN_PORT),
    ),
    lanAdvertiseIps,
    lanAdvertiseIntervalMs: positive(config.lanAdvertiseIntervalMs, 30_000, 10 * 60 * 1000),
    lanIdleTimeoutMs: positive(config.lanIdleTimeoutMs, 120_000, 24 * 60 * 60 * 1000),
    lanCertDir: path.resolve(
      readString(config.lanCertDir) ?? readString(env.DSH_MOBILE_LAN_CERT_DIR) ?? defaultLanCertDir(profileId, env),
    ),
    // A 根修：注册表快照缺省落在 lanCertDir 同目录（bridge 自有数据目录，重启存活）。
    registryStatePath: path.resolve(
      readString(config.registryStatePath) ?? path.join(
        path.resolve(readString(config.lanCertDir) ?? readString(env.DSH_MOBILE_LAN_CERT_DIR) ?? defaultLanCertDir(profileId, env)),
        'device-registry.json',
      ),
    ),
    // 0.3.0 M2 跨网打洞：stunHost 非空且 holepunchEnable 才做 STUN 探测并发 srflx 候选。
    stunHost: readString(config.stunHost) ?? readString(env.DSH_MOBILE_STUN_HOST) ?? '',
    stunPort: positive(config.stunPort ?? Number.parseInt(env.DSH_MOBILE_STUN_PORT ?? '', 10), 3478, 65535),
    holepunchEnable,
    stunProbeTimeoutMs: positive(config.stunProbeTimeoutMs, 3_000, 30_000),
    portMappingEnable: readPortMappingEnable(config.portMappingEnable, env),
    sessionErrorCodesEnable: readSessionErrorCodesEnable(config.sessionErrorCodesEnable, env),
  };
}

/** Load JSON config (if provided) and apply environment overrides. */
export function loadBridgeConfig(filePath?: string, env: NodeJS.ProcessEnv = process.env): ResolvedBridgeConfig {
  let raw: Record<string, unknown> = {};
  if (filePath !== undefined) {
    // Strip a UTF-8 BOM if present: configs written by PowerShell default encodings
    // may carry EF BB BF, which JSON.parse rejects with an opaque SyntaxError.
    const text = readFileSync(filePath, 'utf8').replace(/^\uFEFF/, '');
    const parsed: unknown = JSON.parse(text);
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
      throw new Error('bridge config: root must be a JSON object');
    }
    raw = parsed as Record<string, unknown>;
  }
  return resolveBridgeConfig(raw as BridgeConfig, env);
}
