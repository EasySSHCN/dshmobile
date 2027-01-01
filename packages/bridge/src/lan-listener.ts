/**
 * lan-listener.ts：bridge LAN 直连监听器（前期裁定/前期裁定/前期裁定 口径，方案 §5）。
 *
 * - 前期裁定：WebSocket（wss）监听 0.0.0.0:lanListenPort（F1 固定端口：缺省 62308，
 *   config.json lanPort/lanListenPort 或 env DSH_MOBILE_LAN_PORT 可覆盖；显式 0 = 系统分配）；
 * - 前期裁定：TLS 用 bridge 自签证书（lan-cert.ts）；token 永不出 TLS；
 *   手机侧以配对记录 hostFp pin 校验证书指纹（本文件只暴露指纹原料）；
 * - 前期裁定：bridge 本地持有 device 注册哈希副本（从 gateway 下发的
 *   device.register/device.revoke 命令同步），本地完成 device.hello 校验，
 *   复用 relay device 分支校验语义（hashRelayToken + safeEqualStrings，
 *   失败序列同 relay：error 帧 + 1008 关闭；10s 无首帧同 handshakeTimeout）；
 * - 认证通过后 ctrl/hs/e2e 帧原样转 loopback gateway（transport），响应帧
 *   原样回该直连连接——bridge 在 LAN 上扮演 relay 的 device 端点角色；
 * - 限制对齐 relay DEFAULT_LIMITS 语义：handshake 10s、idle 120s、
 *   heartbeat 25s×2、帧大小 maxFrameBytes；
 * - `lan` 信令帧不出现在直连通道（与 M1 LAN_DIRECT_ALLOWED_FRAME_TYPES 一致）。
 */
import https from 'node:https';
import type { AddressInfo } from 'node:net';
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { WebSocketServer, WebSocket, type RawData } from 'ws';
import { GatewayHttpClient } from './gateway.js';
import {
  buildDeviceSessionErrorFrame,
  firstMappedSessionError,
  type DeviceSessionErrorCode,
} from './session-errors.js';
import type { RegistryEntry } from './registry-store.js';
import type { LanCertMaterial } from './lan-cert.js';
import type { BridgeLogEntry, GatewayCommand } from './types.js';
import { safeId, safeToken } from './types.js';
import { createBridgeLogger, type BridgeLogSink } from './logger.js';

export const LAN_DIRECT_ALLOWED_FRAME_TYPES: readonly string[] = ['e2e', 'ctrl', 'hs'];
export const LAN_HANDSHAKE_TIMEOUT_MS = 10_000;
export const LAN_IDLE_TIMEOUT_MS = 120_000;
export const LAN_HEARTBEAT_INTERVAL_MS = 25_000;
export const LAN_HEARTBEAT_MISS_LIMIT = 2;

const BASE64URL_RE = /^[A-Za-z0-9_-]+$/;

/**
 * Wire error message catalog（与 packages/protocol/constants.ts 及 relay ERROR_MESSAGES 对齐：
 * 手机侧 validateRelayErrorFrame 强制要求 message 为非空且 ≤256B 的字符串；缺失会被记为
 * invalid_frame，掩盖真实错误码）。bridge 在 LAN 直连上作为 relay 的 device 端点同口径发 error 帧。
 */
const LAN_ERROR_MESSAGES: Readonly<Record<string, string>> = {
  invalid_argument: 'The request is invalid.',
  unauthenticated: 'Authentication failed.',
  forbidden: 'The action is not allowed.',
  not_found: 'The resource was not found.',
  unavailable: 'The service is unavailable.',
};

function lanErrorFrame(code: string): { readonly v: 1; readonly t: 'error'; readonly code: string; readonly message: string; readonly retryable: boolean } {
  return {
    v: 1,
    t: 'error',
    code,
    message: LAN_ERROR_MESSAGES[code] ?? 'The request failed.',
    retryable: false,
  };
}

/**
 * Relay token hash — byte-for-byte aligned with relay/src/crypto.ts
 * hashRelayToken (base64url(SHA-256("dsh-mobile/v1|relay-token|" || raw))).
 * design-approved minimal copy (no SQLite, no relay imports).
 */
export function hashRelayToken(token: string): { readonly ok: true; readonly hash: string } | { readonly ok: false } {
  if (!BASE64URL_RE.test(token)) return { ok: false };
  const raw = Buffer.from(token, 'base64url');
  if (raw.length !== 32) return { ok: false };
  if (raw.toString('base64url') !== token) return { ok: false };
  const hash = createHash('sha256')
    .update('dsh-mobile/v1|relay-token|', 'utf8')
    .update(raw)
    .digest('base64url');
  return { ok: true, hash };
}

export function safeEqualStrings(a: string, b: string): boolean {
  const left = Buffer.from(a, 'utf8');
  const right = Buffer.from(b, 'utf8');
  if (left.length !== right.length) return false;
  return timingSafeEqual(left, right);
}

function rawDataToBuffer(data: RawData): Buffer {
  if (Buffer.isBuffer(data)) return data;
  if (Array.isArray(data)) return Buffer.concat(data);
  return Buffer.from(data as ArrayBuffer);
}

function parseJsonObject(text: string): Record<string, unknown> | null {
  try {
    const parsed: unknown = JSON.parse(text);
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return null;
    return parsed as Record<string, unknown>;
  } catch {
    return null;
  }
}

/**
 * TEMP observability helper（在役 0.3.0 hot-patch 回源，2027-01-01 lan-flap 根修）：
 * 粗粒度 peer 归类，只输出枚举、绝不输出原始 IP（私网 IPv4 → 'private'）。
 * 2027-01-01 实测：loopback 探针噪声（supervisor probeTcp）与手机真连的区分
 * 全靠此字段（peer:loopback vs peer:private）。
 */
function privatePeerTag(remoteAddress: string | undefined): string {
  if (typeof remoteAddress !== 'string' || remoteAddress.length === 0) return 'unknown';
  let addr = remoteAddress;
  if (addr.startsWith('::ffff:')) addr = addr.slice(7);
  if (addr === '127.0.0.1' || addr === '::1') return 'loopback';
  if (/^10\./.test(addr) || /^192\.168\./.test(addr) || /^172\.(1[6-9]|2\d|3[01])\./.test(addr)) {
    return 'private';
  }
  if (addr.includes(':')) return 'ipv6';
  return 'other';
}

/**
 * TEMP observability helper（在役 0.3.0 hot-patch 回源）：TLS 握手失败固定枚举
 * 归因，绝不输出原始错误文本/错误码。
 */
function tlsFailureReason(err: unknown): string {
  const code = (typeof err === 'object' && err !== null && typeof (err as { code?: unknown }).code === 'string')
    ? (err as { code: string }).code
    : '';
  switch (code) {
    case 'ERR_SSL_TLSV1_ALERT_UNKNOWN_CA': return 'alert_unknown_ca';
    case 'ERR_SSL_TLSV1_ALERT_BAD_CERTIFICATE': return 'alert_bad_certificate';
    case 'ERR_SSL_TLSV1_ALERT_CERTIFICATE_UNKNOWN': return 'alert_certificate_unknown';
    case 'ERR_SSL_SSLV3_ALERT_HANDSHAKE_FAILURE': return 'alert_handshake_failure';
    case 'ERR_SSL_TLSV1_ALERT_DECRYPT_ERROR': return 'alert_decrypt_error';
    case 'ERR_SSL_TLSV1_ALERT_PROTOCOL_VERSION': return 'alert_protocol_version';
    case 'ERR_SSL_TLSV1_ALERT_INTERNAL_ERROR': return 'alert_internal_error';
    case 'ERR_SSL_WRONG_VERSION_NUMBER': return 'wrong_version_number';
    case 'ERR_SSL_NO_SHARED_CIPHER': return 'no_shared_cipher';
    case 'ERR_SSL_HTTP_REQUEST': return 'plaintext_http_or_non_tls';
    case 'ERR_SSL_UNKNOWN_PROTOCOL': return 'unknown_protocol';
    case 'ECONNRESET': return 'econnreset';
    case 'ETIMEDOUT': return 'etimedout';
    case 'EPIPE': return 'epipe';
    default: return 'other';
  }
}

/** design-approved: bridge-local copy of the relay device registry (deviceId -> tokenHash). */
export class LanDeviceRegistry {
  private readonly devices = new Map<string, string>();

  register(deviceId: string, tokenHash: string): void {
    this.devices.set(deviceId, tokenHash);
  }

  revoke(deviceId: string): void {
    this.devices.delete(deviceId);
  }

  get(deviceId: string): string | undefined {
    return this.devices.get(deviceId);
  }

  get size(): number {
    return this.devices.size;
  }

  clear(): void {
    this.devices.clear();
  }

  /** A 根修：条目导出（落盘持久化输入；注册表副本本身就是 gateway 命令的镜像）。 */
  entries(): RegistryEntry[] {
    const out: RegistryEntry[] = [];
    for (const [deviceId, tokenHash] of this.devices) {
      out.push({ deviceId, tokenHash });
    }
    return out;
  }
}

export interface LanListenerOptions {
  readonly cert: LanCertMaterial;
  readonly bindHost?: string;
  readonly bindPort?: number; // 0 = system assigned
  readonly maxFrameBytes?: number;
  readonly handshakeTimeoutMs?: number;
  readonly idleTimeoutMs?: number;
  readonly heartbeatIntervalMs?: number;
  readonly heartbeatMissLimit?: number;
  readonly log?: BridgeLogSink;
  readonly now?: () => number;
  /** I-01 显式三码开关（默认 false；关闭时保持旧行为）。 */
  readonly sessionErrorCodesEnable?: boolean;
}

export interface LanListenerDeps {
  /** Current authenticated relay-session gateway client (loopback). */
  readonly gatewayProvider: () => GatewayHttpClient | undefined;
  /** Called when a device connection reaches the authenticated state. */
  readonly onDeviceAuthenticated?: (deviceId: string, connectionId: string) => void;
  /** I-01: gateway HTTP unauthorized while forwarding an authenticated connection. */
  readonly onGatewayUnauthorized?: () => void;
  /** I-01 M-1：桥侧 gateway_restarted 通知周期号（新认证连接据此补发一次，不被全局闸门吞掉）。 */
  readonly currentGatewayRestartEpoch?: () => number;
}

interface LanConnection {
  readonly id: string;
  readonly ws: WebSocket;
  authenticated: boolean;
  deviceId?: string;
  /** I-01：该连接最近一次收到 gateway_restarted 的桥侧通知周期号（按连接去重）。 */
  restartNotifiedEpoch?: number;
  closed: boolean;
  lastActivity: number;
  awaitingPong: boolean;
  missedPongs: number;
  /**
   * Serial tail for hs/ctrl frames (M2 收口): hs 三步顺序依赖不可并发，
   * ctrl 伴随 hs 同链串行；e2e 帧不进此链（数据面保持并发）。
   */
  serialTail: Promise<void>;
}

/**
 * LAN direct-connection listener. Owns one HTTPS+WebSocketServer; after
 * design-approved local authentication each connection is treated as "a device connection
 * from the relay" and forwarded byte-for-byte to the loopback gateway.
 */
export class LanListener {
  private readonly cert: LanCertMaterial;
  private readonly bindHost: string;
  private readonly bindPort: number;
  private readonly maxFrameBytes: number;
  private readonly handshakeTimeoutMs: number;
  private readonly idleTimeoutMs: number;
  private readonly heartbeatIntervalMs: number;
  private readonly heartbeatMissLimit: number;
  private readonly log: (entry: BridgeLogEntry) => void;
  private readonly now: () => number;
  private readonly deps: LanListenerDeps;
  private readonly sessionErrorCodesEnable: boolean;
  private readonly registry = new LanDeviceRegistry();
  private readonly connections = new Map<string, LanConnection>();
  private httpsServer?: https.Server;
  private wss?: WebSocketServer;
  private heartbeatTimer?: NodeJS.Timeout;
  private idleTimer?: NodeJS.Timeout;
  private stopping = false;
  private boundPort = 0;
  // TEMP observability counters（在役 0.3.0 hot-patch 回源；不改协议/认证语义）
  private tcpAcceptCount = 0;
  private tlsHandshakeOkCount = 0;
  private tlsHandshakeFailCount = 0;

  constructor(options: LanListenerOptions, deps: LanListenerDeps) {
    this.cert = options.cert;
    this.bindHost = options.bindHost ?? '0.0.0.0';
    this.bindPort = options.bindPort ?? 0;
    this.maxFrameBytes = options.maxFrameBytes ?? 16 * 1024 * 1024;
    this.handshakeTimeoutMs = options.handshakeTimeoutMs ?? LAN_HANDSHAKE_TIMEOUT_MS;
    this.idleTimeoutMs = options.idleTimeoutMs ?? LAN_IDLE_TIMEOUT_MS;
    this.heartbeatIntervalMs = options.heartbeatIntervalMs ?? LAN_HEARTBEAT_INTERVAL_MS;
    this.heartbeatMissLimit = options.heartbeatMissLimit ?? LAN_HEARTBEAT_MISS_LIMIT;
    this.log = createBridgeLogger(options.log ?? (() => undefined));
    this.now = options.now ?? Date.now;
    this.deps = deps;
    this.sessionErrorCodesEnable = options.sessionErrorCodesEnable === true;
  }

  get port(): number {
    return this.boundPort;
  }

  /** Number of devices in the design-approved registry copy (advertise guard input). */
  get deviceRegistrySize(): number {
    return this.registry.size;
  }

  /** SHA-256 hex of the serving certificate DER (phone-side hostFp pin input). */
  get certificateFingerprint(): string {
    return this.cert.fingerprintHex;
  }

  get authenticatedDeviceCount(): number {
    let count = 0;
    for (const conn of this.connections.values()) {
      if (conn.authenticated && !conn.closed) count += 1;
    }
    return count;
  }

  async start(): Promise<void> {
    if (this.wss !== undefined) return;
    this.stopping = false;
    const httpsServer = https.createServer({
      key: this.cert.keyPem,
      cert: this.cert.certPem,
    });
    const wss = new WebSocketServer({
      server: httpsServer,
      maxPayload: this.maxFrameBytes + 1024,
      perMessageDeflate: false,
    });
    wss.on('connection', (ws) => this.onConnection(ws));
    // TEMP observability（在役 0.3.0 hot-patch 回源）：TCP accept / TLS 握手 /
    // WS upgrade 三层结果分事件记录（固定事件+枚举 reason，不含原始 IP）。
    httpsServer.on('connection', (socket) => {
      this.tcpAcceptCount += 1;
      this.log({
        event: 'lan_tcp',
        result: 'accept',
        routeId: `peer:${privatePeerTag(socket.remoteAddress)}#n${String(this.tcpAcceptCount)}`,
      });
    });
    httpsServer.on('secureConnection', () => {
      this.tlsHandshakeOkCount += 1;
      this.log({ event: 'lan_tls', result: 'handshake_ok', routeId: `n${String(this.tlsHandshakeOkCount)}` });
    });
    httpsServer.on('tlsClientError', (err) => {
      this.tlsHandshakeFailCount += 1;
      this.log({
        event: 'lan_tls',
        result: 'handshake_failed',
        reason: tlsFailureReason(err),
        routeId: `n${String(this.tlsHandshakeFailCount)}`,
      });
    });
    wss.on('wsClientError', () => {
      this.log({ event: 'lan_ws', result: 'upgrade_failed' });
    });
    wss.on('connection', () => {
      this.log({ event: 'lan_ws', result: 'upgraded' });
    });
    await new Promise<void>((resolve, reject) => {
      httpsServer.once('error', reject);
      httpsServer.listen(this.bindPort, this.bindHost, () => {
        httpsServer.removeListener('error', reject);
        resolve();
      });
    });
    const address = httpsServer.address() as AddressInfo | null;
    this.boundPort = address?.port ?? 0;
    this.httpsServer = httpsServer;
    this.wss = wss;
    if (this.heartbeatIntervalMs > 0) {
      this.heartbeatTimer = setInterval(() => this.heartbeatAll(), this.heartbeatIntervalMs);
      this.heartbeatTimer.unref();
    }
    this.idleTimer = setInterval(() => this.enforceIdle(), Math.min(5_000, Math.max(1, Math.floor(this.idleTimeoutMs / 4))));
    this.idleTimer.unref();
    this.log({ event: 'lan_listener', result: 'listening' });
  }

  async stop(): Promise<void> {
    if (this.wss === undefined && this.httpsServer === undefined) return;
    this.stopping = true;
    if (this.heartbeatTimer !== undefined) clearInterval(this.heartbeatTimer);
    if (this.idleTimer !== undefined) clearInterval(this.idleTimer);
    this.heartbeatTimer = undefined;
    this.idleTimer = undefined;
    for (const conn of this.connections.values()) this.closeConnection(conn, 1001, 'server_stopping');
    this.connections.clear();
    const wss = this.wss;
    const server = this.httpsServer;
    this.wss = undefined;
    this.httpsServer = undefined;
    this.boundPort = 0;
    await new Promise<void>((resolve) => {
      wss?.close(() => resolve());
      if (wss === undefined) resolve();
    });
    await new Promise<void>((resolve) => {
      server?.closeAllConnections();
      server?.close(() => resolve());
      if (server === undefined) resolve();
    });
    this.log({ event: 'lan_listener', result: 'stopped' });
  }

  /** Drop the whole design-approved registry copy (gateway instance changed). */
  clearRegistry(): void {
    this.registry.clear();
  }

  /** A 根修（2026-12-23 裁定）：注册表快照导出（落盘持久化输入）。 */
  registryEntries(): readonly RegistryEntry[] {
    return this.registry.entries();
  }

  /** A 根修：注册表快照回载（bridge 启动发现同 gateway 实例时水合；条目已在落盘侧校验形状）。 */
  loadRegistryEntries(entries: readonly RegistryEntry[]): number {
    let count = 0;
    for (const entry of entries) {
      if (typeof entry.deviceId !== 'string' || typeof entry.tokenHash !== 'string') continue;
      this.registry.register(entry.deviceId, entry.tokenHash);
      count += 1;
    }
    if (count > 0) {
      this.log({ event: 'lan_listener', result: 'registry_hydrated', routeId: `n${String(count)}` });
    }
    return count;
  }

  /** Sync the design-approved registry copy from gateway-issued device commands. */
  applyCommand(command: GatewayCommand): 'registered' | 'revoked' | 'ignored' {
    if (command.type === 'device.register' && safeId(command.deviceId) && typeof command.relayTokenHash === 'string') {
      this.registry.register(command.deviceId, command.relayTokenHash);
      return 'registered';
    }
    if (command.type === 'device.revoke' && safeId(command.deviceId)) {
      const deviceId = command.deviceId;
      this.registry.revoke(deviceId);
      for (const conn of this.connections.values()) {
        if (conn.deviceId === deviceId && !conn.closed) {
          this.rejectAndClose(conn, 'forbidden', 1008);
        }
      }
      return 'revoked';
    }
    return 'ignored';
  }

  private onConnection(ws: WebSocket): void {
    if (this.stopping) {
      try { ws.close(1001, 'server_stopping'); } catch { /* ignore */ }
      return;
    }
    const conn: LanConnection = {
      id: `lan_${randomBytes(9).toString('base64url')}`,
      ws,
      authenticated: false,
      closed: false,
      lastActivity: this.now(),
      awaitingPong: false,
      missedPongs: 0,
      serialTail: Promise.resolve(),
    };
    this.connections.set(conn.id, conn);
    const handshakeTimer = setTimeout(() => {
      if (!conn.closed && !conn.authenticated) {
        this.log({ event: 'lan_auth', result: 'handshake_timeout', connectionId: conn.id });
        this.rejectAndClose(conn, 'unauthenticated', 1008);
      }
    }, this.handshakeTimeoutMs);
    handshakeTimer.unref();
    ws.on('message', (data: RawData, isBinary: boolean) => {
      clearTimeout(handshakeTimer);
      this.onMessage(conn, data, isBinary);
    });
    ws.on('pong', () => {
      conn.awaitingPong = false;
      conn.missedPongs = 0;
    });
    ws.on('close', () => {
      clearTimeout(handshakeTimer);
      conn.closed = true;
      this.connections.delete(conn.id);
    });
    ws.on('error', () => {
      this.log({ event: 'lan_socket', result: 'error', connectionId: conn.id });
      conn.closed = true;
      this.connections.delete(conn.id);
    });
  }

  private heartbeatAll(): void {
    const nowMs = this.now();
    for (const conn of this.connections.values()) {
      if (conn.closed || conn.ws.readyState !== WebSocket.OPEN) continue;
      if (conn.awaitingPong) {
        conn.missedPongs += 1;
        if (conn.missedPongs >= this.heartbeatMissLimit) {
          this.log({ event: 'lan_heartbeat', result: 'timeout', connectionId: conn.id });
          this.closeConnection(conn, 1001, 'heartbeat_timeout');
          continue;
        }
      }
      conn.awaitingPong = true;
      conn.lastActivity = nowMs;
      try {
        conn.ws.ping();
      } catch {
        this.closeConnection(conn, 1001, 'heartbeat_failed');
      }
    }
  }

  private enforceIdle(): void {
    const nowMs = this.now();
    for (const conn of this.connections.values()) {
      if (conn.closed) continue;
      if (nowMs - conn.lastActivity > this.idleTimeoutMs) {
        this.log({ event: 'lan_idle', result: 'timeout', connectionId: conn.id });
        this.closeConnection(conn, 1001, 'idle_timeout');
      }
    }
  }

  private closeConnection(conn: LanConnection, code: number, reason: string): void {
    if (conn.closed) return;
    conn.closed = true;
    this.connections.delete(conn.id);
    try {
      conn.ws.close(code, reason);
    } catch {
      try { conn.ws.terminate(); } catch { /* ignore */ }
    }
  }

  private rejectAndClose(conn: LanConnection, code: string, closeCode: number): void {
    if (conn.closed) return;
    const frame = lanErrorFrame(code);
    if (conn.ws.readyState === WebSocket.OPEN) {
      try {
        conn.ws.send(JSON.stringify(frame), () => {
          try { conn.ws.close(closeCode, code); } catch { try { conn.ws.terminate(); } catch { /* ignore */ } }
        });
        conn.closed = true;
        this.connections.delete(conn.id);
        return;
      } catch {
        // fall through to terminate
      }
    }
    try { conn.ws.terminate(); } catch { /* ignore */ }
    conn.closed = true;
    this.connections.delete(conn.id);
  }

  private onMessage(conn: LanConnection, data: RawData, isBinary: boolean): void {
    if (conn.closed) return;
    conn.lastActivity = this.now();
    const raw = rawDataToBuffer(data);
    if (raw.length > this.maxFrameBytes) {
      this.log({ event: 'lan_frame', result: 'too_large', connectionId: conn.id, bytes: raw.length });
      return;
    }
    if (isBinary) {
      this.log({ event: 'lan_frame', result: 'binary_ignored', connectionId: conn.id, bytes: raw.length });
      return;
    }
    const obj = parseJsonObject(raw.toString('utf8'));
    if (obj === null) {
      this.rejectAndClose(conn, 'invalid_argument', 1008);
      return;
    }
    if (!conn.authenticated) {
      this.authenticate(conn, obj);
      return;
    }
    this.onApplicationFrame(conn, obj, raw);
  }

  /** design-approved: relay device-branch hello validation, local against the hash copy. */
  private authenticate(conn: LanConnection, obj: Record<string, unknown>): void {
    if (obj.v !== 1 || obj.t !== 'device.hello' || !safeId(obj.deviceId) || !safeToken(obj.token)) {
      this.log({ event: 'lan_auth', result: 'unauthenticated', connectionId: conn.id, reason: 'invalid_hello' });
      this.rejectAndClose(conn, 'unauthenticated', 1008);
      return;
    }
    const deviceId = obj.deviceId as string;
    const token = obj.token as string;
    const recordHash = this.registry.get(deviceId);
    const hashed = hashRelayToken(token);
    if (recordHash === undefined) {
      // B 热修（2026-12-22）：归因区分——注册表无此设备（bridge 重启未重水合等）。
      this.log({ event: 'lan_auth', result: 'unauthenticated', connectionId: conn.id, reason: 'unknown_device' });
      this.rejectAndClose(conn, 'unauthenticated', 1008);
      return;
    }
    if (!hashed.ok || !safeEqualStrings(hashed.hash, recordHash)) {
      // B 热修（2026-12-22）：设备在册但 token 校验不过（重发配对/吊销后旧 token）。
      this.log({ event: 'lan_auth', result: 'unauthenticated', connectionId: conn.id, reason: 'token_mismatch' });
      this.rejectAndClose(conn, 'unauthenticated', 1008);
      return;
    }
    conn.authenticated = true;
    conn.deviceId = deviceId;
    this.log({ event: 'lan_auth', result: 'ok', connectionId: conn.id });
    try {
      conn.ws.send(JSON.stringify({ v: 1, t: 'device.welcome', deviceId }));
    } catch {
      this.closeConnection(conn, 1011, 'welcome_send_failed');
      return;
    }
    this.deps.onDeviceAuthenticated?.(deviceId, conn.id);
  }

  /**
   * M2 收口：hs/ctrl 逐连接串行队列（参照 relay BoundedFrameQueue 先例的
   * FIFO 语义；hs 三步顺序依赖不可并发，ctrl 与 hs 同链串行防止 hs 乱序竞态）；
   * e2e 为数据面，保持并发（不进串行链）。
   */
  private onApplicationFrame(conn: LanConnection, obj: Record<string, unknown>, raw: Buffer): void {
    const type = obj.t;
    if (type === 'hs' || type === 'ctrl') {
      const tail = conn.serialTail
        .then(() => this.forwardApplicationFrame(conn, obj, raw))
        .catch(() => undefined); // forwardApplicationFrame 自吞异常；防串行链断裂
      conn.serialTail = tail;
      void tail;
      return;
    }
    // e2e（及白名单内其它类型）并发处理。
    void this.forwardApplicationFrame(conn, obj, raw);
  }

  private async forwardApplicationFrame(conn: LanConnection, obj: Record<string, unknown>, raw: Buffer): Promise<void> {
    const type = obj.t;
    if (typeof type !== 'string' || !LAN_DIRECT_ALLOWED_FRAME_TYPES.includes(type)) {
      // `lan` and any other signalling type never rides the direct channel.
      this.log({ event: 'lan_frame', result: 'type_rejected', connectionId: conn.id });
      this.sendError(conn, 'invalid_argument');
      return;
    }
    const gateway = this.deps.gatewayProvider();
    if (gateway === undefined) {
      this.log({ event: 'lan_forward', result: 'gateway_offline', connectionId: conn.id, bytes: raw.length });
      this.sendError(conn, 'unavailable');
      return;
    }
    let result;
    try {
      result = await gateway.transport(raw, { connectionId: conn.id });
    } catch {
      this.sendError(conn, 'unavailable');
      return;
    }
    if (conn.closed) return;
    if (result.ok) {
      this.log({
        event: 'lan_forward',
        result: result.errors > 0 ? 'partial' : 'ok',
        connectionId: conn.id,
        bytes: raw.length,
        ...(conn.deviceId === undefined ? {} : { routeId: `d:${conn.deviceId}` }),
      });
      for (const frame of result.frames) {
        if (conn.closed) return;
        try {
          conn.ws.send(frame);
        } catch {
          this.closeConnection(conn, 1011, 'send_failed');
          return;
        }
      }
      if (this.sessionErrorCodesEnable) {
        const code = firstMappedSessionError(result.errorDetails);
        if (code !== undefined) this.sendSessionError(conn, code);
      }
      return;
    }
    if (result.reason === 'unauthorized') {
      if (
        this.sessionErrorCodesEnable
        && conn.authenticated
        && conn.deviceId !== undefined
        && safeId(conn.deviceId)
      ) {
        // 桥侧全局通知负责已有连接；这里再按当前连接/周期补发，确保全局闸门已置位后
        // 新认证的连接首次遇到 401/403 也一定收到固定 gateway_restarted（不被吞掉）。
        if (this.deps.onGatewayUnauthorized !== undefined) {
          this.deps.onGatewayUnauthorized();
        }
        const epoch = this.deps.currentGatewayRestartEpoch?.() ?? 0;
        this.sendSessionError(conn, 'gateway_restarted', epoch);
        return;
      }
      this.rejectAndClose(conn, 'unauthenticated', 1008);
      return;
    }
    this.sendError(conn, 'unavailable');
  }

  /** I-01：仅向已认证（且 deviceId 合法）的 LAN 连接发固定 gateway_restarted；同连接同周期去重。 */
  notifyGatewayRestarted(epoch: number = 0): number {
    if (!this.sessionErrorCodesEnable) return 0;
    let sent = 0;
    for (const conn of this.connections.values()) {
      if (this.sendSessionError(conn, 'gateway_restarted', epoch)) sent += 1;
    }
    return sent;
  }

  /** I-01：固定三码 error 帧，直接发到已认证 LAN 连接；不含任何会话/实例/标识信息。 */
  private sendSessionError(conn: LanConnection, code: DeviceSessionErrorCode, epoch?: number): boolean {
    if (conn.closed || !conn.authenticated) return false;
    if (conn.deviceId === undefined || !safeId(conn.deviceId)) return false;
    if (code === 'gateway_restarted' && epoch !== undefined && conn.restartNotifiedEpoch === epoch) return false;
    if (conn.ws.readyState !== WebSocket.OPEN) return false;
    try {
      conn.ws.send(JSON.stringify(buildDeviceSessionErrorFrame(code)));
      if (code === 'gateway_restarted' && epoch !== undefined) conn.restartNotifiedEpoch = epoch;
      return true;
    } catch {
      return false;
    }
  }

  private sendError(conn: LanConnection, code: string): void {
    if (conn.closed || conn.ws.readyState !== WebSocket.OPEN) return;
    try {
      conn.ws.send(JSON.stringify(lanErrorFrame(code)));
    } catch { /* ignore */ }
  }
}
