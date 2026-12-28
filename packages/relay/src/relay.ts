import { readFileSync } from 'node:fs';
import { createServer as createHttpServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { isIP } from 'node:net';
import { createServer as createHttpsServer, type Server as HttpsServer } from 'node:https';
import type { Duplex } from 'node:stream';
import { WebSocketServer, WebSocket, type RawData } from 'ws';
import { bridgeTokenHash, resolveRelayConfig, type RelayConfig, type ResolvedRelayConfig } from './config.js';
import {
  hashBridgeToken,
  hashRelayToken,
  isTokenHash,
  randomConnectionId,
  safeEqualStrings,
  shortRouteHash,
} from './crypto.js';
import { createRelayLogger, stdoutLogSink, type RelayLogSink } from './logger.js';
import { KeyedTokenBuckets, SlidingWindowLimiter, TokenBucket } from './rate-limit.js';
import { RelayStore } from './store.js';
import {
  deviceRouteId,
  isRecord,
  pairRouteId,
  parseJsonObject,
  RELAY_VERSION,
  safeId,
  safeTokenString,
  type DeviceRecord,
  type ErrorCode,
  type RelayErrorFrame,
  type RelayLogEntry,
  type RelayRole,
} from './types.js';

const ERROR_MESSAGES: Readonly<Record<ErrorCode, string>> = {
  invalid_argument: 'The request is invalid.',
  unauthenticated: 'Authentication failed.',
  forbidden: 'The action is not allowed.',
  not_found: 'The resource was not found.',
  conflict: 'The request conflicts with existing state.',
  too_large: 'The payload is too large.',
  rate_limited: 'Too many requests.',
  peer_offline: 'The peer is offline.',
  internal: 'Internal error.',
  version_unsupported: 'Unsupported protocol version.',
};

const RETRYABLE: Readonly<Record<ErrorCode, boolean>> = {
  invalid_argument: false,
  unauthenticated: false,
  forbidden: false,
  not_found: false,
  conflict: false,
  too_large: false,
  rate_limited: true,
  peer_offline: true,
  internal: true,
  version_unsupported: false,
};

interface Connection {
  readonly id: string;
  readonly role: RelayRole;
  readonly ws: WebSocket;
  readonly ip: string;
  readonly createdAt: number;
  readonly connBucket: TokenBucket;
  authed: boolean;
  closed: boolean;
  lastActivityAt: number;
  bridgeId?: string;
  deviceId?: string;
  pairingId?: string;
  bridgeConnId?: string;
  deviceBucket?: TokenBucket;
  handshakeTimer?: NodeJS.Timeout;
  heartbeatTimer?: NodeJS.Timeout;
  idleCloseTimer?: NodeJS.Timeout;
  awaitingPong: boolean;
  missedPongs: number;
}

interface PairOffer {
  readonly pairingId: string;
  readonly bridgeConnId: string;
  readonly bridgeId: string;
  readonly expiresAt: number;
}

interface PairBinding {
  readonly conn: Connection;
  readonly bridgeConnId: string;
  readonly bridgeId: string;
}

export interface RelayDeps {
  readonly log?: RelayLogSink;
  readonly now?: () => number;
}

export interface RelayAddress {
  readonly host: string;
  readonly port: number;
  readonly url: string;
  readonly healthUrl: string;
}

type AnyServer = Server | HttpsServer;

function rawDataToBuffer(data: RawData): Buffer {
  if (Buffer.isBuffer(data)) return data;
  if (Array.isArray(data)) return Buffer.concat(data);
  if (data instanceof ArrayBuffer) return Buffer.from(data);
  return Buffer.from(data as ArrayBuffer);
}

function writeUpgradeRejection(socket: Duplex, status: number, statusText: string, body: unknown, extraHeaders: Readonly<Record<string, string>> = {}): void {
  const payload = JSON.stringify(body);
  const headers: Record<string, string> = {
    'content-type': 'application/json; charset=utf-8',
    'content-length': String(Buffer.byteLength(payload)),
    'cache-control': 'no-store',
    connection: 'close',
    ...extraHeaders,
  };
  const lines = [`HTTP/1.1 ${String(status)} ${statusText}`];
  for (const [key, value] of Object.entries(headers)) lines.push(`${key}: ${value}`);
  const response = `${lines.join('\r\n')}\r\n\r\n${payload}`;
  try {
    socket.end(response);
  } catch {
    socket.destroy();
  }
}

function sendJson(ws: WebSocket, value: unknown): void {
  if (ws.readyState !== WebSocket.OPEN) return;
  try {
    ws.send(JSON.stringify(value));
  } catch {
    // The close/error handler performs cleanup.
  }
}

/**
 * Relay skeleton: HTTP /healthz + three WSS roles, in-memory routing/presence
 * and SQLite-persisted hashes/routes. It never stores or forwards when a peer
 * is offline, and it never parses the inner E2E payload.
 */
export class Relay {
  readonly config: ResolvedRelayConfig;
  private readonly store: RelayStore;
  private readonly log: (entry: RelayLogEntry) => void;
  private readonly now: () => number;
  private readonly wss: WebSocketServer;
  private readonly ipBuckets: KeyedTokenBuckets;
  private readonly pairAttempts: SlidingWindowLimiter;
  private readonly connections = new Map<string, Connection>();
  private readonly bridgeSockets = new Map<string, Connection>();
  private readonly deviceSockets = new Map<string, Connection>();
  private readonly deviceBuckets = new Map<string, TokenBucket>();
  private readonly pairOffers = new Map<string, PairOffer>();
  private readonly pairSockets = new Map<string, PairBinding>();
  private server: AnyServer | undefined;
  private sweepTimer: NodeJS.Timeout | undefined;
  private boundPort = 0;
  private started = false;
  private stopping = false;

  constructor(config: RelayConfig = {}, deps: RelayDeps = {}) {
    this.config = resolveRelayConfig(config);
    this.log = createRelayLogger(deps.log ?? stdoutLogSink);
    this.now = deps.now ?? Date.now;
    this.store = new RelayStore(this.config.storagePath);
    for (const bridge of this.config.bridges) {
      this.store.upsertBridge(bridge.bridgeId, bridgeTokenHash(bridge));
    }
    this.ipBuckets = new KeyedTokenBuckets(
      this.config.limits.ipConnectionRequestsPerMinute,
      60_000,
      this.config.limits.ipConnectionBurst,
    );
    this.pairAttempts = new SlidingWindowLimiter(
      this.config.limits.pairAttempts,
      this.config.limits.pairWindowMs,
    );
    const maxPayload = Math.min(64 * 1024 * 1024, this.config.limits.maxFrameBytes + 1024 * 1024);
    this.wss = new WebSocketServer({ noServer: true, maxPayload });
  }

  get port(): number {
    return this.boundPort;
  }

  get url(): string {
    return `${this.config.tls === undefined ? 'ws' : 'wss'}://${this.config.host === '0.0.0.0' ? '127.0.0.1' : this.config.host}:${String(this.boundPort)}`;
  }

  get healthUrl(): string {
    return `${this.config.tls === undefined ? 'http' : 'https'}://${this.config.host === '0.0.0.0' ? '127.0.0.1' : this.config.host}:${String(this.boundPort)}/healthz`;
  }

  async start(): Promise<RelayAddress> {
    if (this.started) {
      return { host: this.config.host, port: this.boundPort, url: this.url, healthUrl: this.healthUrl };
    }
    if (this.stopping) throw new Error('relay is stopping');
    const handler = (req: IncomingMessage, res: ServerResponse): void => this.handleHttp(req, res);
    if (this.config.tls !== undefined) {
      const key = readFileSync(this.config.tls.keyFile);
      const cert = readFileSync(this.config.tls.certFile);
      this.server = createHttpsServer({ key, cert }, handler);
    } else {
      this.server = createHttpServer(handler);
    }
    this.server.on('upgrade', (req: IncomingMessage, socket: Duplex, head: Buffer) => {
      this.handleUpgrade(req, socket, head);
    });
    await new Promise<void>((resolve, reject) => {
      const server = this.server;
      if (server === undefined) {
        reject(new Error('relay server was not created'));
        return;
      }
      const onError = (error: Error): void => {
        server.off('listening', onListening);
        reject(error);
      };
      const onListening = (): void => {
        server.off('error', onError);
        resolve();
      };
      server.once('error', onError);
      server.once('listening', onListening);
      server.listen(this.config.port, this.config.host);
    });
    const address = this.server.address();
    if (address === null || typeof address === 'string') throw new Error('relay did not obtain a TCP port');
    this.boundPort = address.port;
    this.started = true;
    const sweepMs = Math.max(20, Math.min(1000, Math.floor(this.config.limits.idleTimeoutMs / 4)));
    this.sweepTimer = setInterval(() => this.sweep(), sweepMs);
    this.sweepTimer.unref();
    this.log({ event: 'server_start', result: 'ok' });
    return { host: this.config.host, port: this.boundPort, url: this.url, healthUrl: this.healthUrl };
  }

  async stop(): Promise<void> {
    if (!this.started || this.server === undefined) {
      this.stopping = true;
      if (!this.storeClosed) {
        this.storeClosed = true;
        this.store.close();
      }
      return;
    }
    this.stopping = true;
    if (this.sweepTimer !== undefined) {
      clearInterval(this.sweepTimer);
      this.sweepTimer = undefined;
    }
    for (const conn of this.connections.values()) {
      if (conn.handshakeTimer !== undefined) clearTimeout(conn.handshakeTimer);
      if (conn.heartbeatTimer !== undefined) clearInterval(conn.heartbeatTimer);
      if (conn.idleCloseTimer !== undefined) clearTimeout(conn.idleCloseTimer);
      try {
        conn.ws.terminate();
      } catch {
        // Already closed.
      }
    }
    this.connections.clear();
    this.bridgeSockets.clear();
    this.deviceSockets.clear();
    this.pairOffers.clear();
    this.pairSockets.clear();
    await new Promise<void>((resolve) => {
      this.wss.close(() => resolve());
    });
    const server = this.server;
    server.closeAllConnections?.();
    await new Promise<void>((resolve) => {
      server.close(() => resolve());
    });
    this.server = undefined;
    this.started = false;
    if (!this.storeClosed) {
      this.storeClosed = true;
      this.store.close();
    }
    this.log({ event: 'server_stop', result: 'ok' });
  }

  private storeClosed = false;

  private handleHttp(req: IncomingMessage, res: ServerResponse): void {
    req.resume();
    let pathname: string;
    try {
      pathname = new URL(req.url ?? '/', 'http://127.0.0.1').pathname;
    } catch {
      this.sendHttp(res, 400, { error: { code: 'invalid_argument', message: ERROR_MESSAGES.invalid_argument } });
      return;
    }
    if (pathname === '/healthz') {
      if (req.method !== 'GET') {
        this.sendHttp(res, 405, { error: { code: 'invalid_argument', message: ERROR_MESSAGES.invalid_argument } }, { allow: 'GET' });
        return;
      }
      this.sendHttp(res, 200, { alive: true, version: this.config.version });
      return;
    }
    if (pathname === '/v1/ws/bridge' || pathname === '/v1/ws/device' || pathname === '/v1/ws/pair') {
      this.sendHttp(res, 426, { error: { code: 'invalid_argument', message: 'WebSocket upgrade required.' } }, { upgrade: 'websocket' });
      return;
    }
    this.sendHttp(res, 404, { error: { code: 'not_found', message: ERROR_MESSAGES.not_found } });
  }

  private sendHttp(res: ServerResponse, status: number, body: unknown, extraHeaders: Readonly<Record<string, string>> = {}): void {
    if (res.headersSent) {
      res.end();
      return;
    }
    const payload = JSON.stringify(body);
    res.writeHead(status, {
      'content-type': 'application/json; charset=utf-8',
      'content-length': String(Buffer.byteLength(payload)),
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
      ...extraHeaders,
    });
    res.end(payload);
  }

  private clientIp(req: IncomingMessage): string {
    let ip = req.socket.remoteAddress ?? 'unknown';
    if (ip.startsWith('::ffff:')) ip = ip.slice('::ffff:'.length);
    if (this.config.trustProxy) {
      const forwarded = req.headers['x-forwarded-for'];
      const raw = Array.isArray(forwarded) ? forwarded[0] : forwarded;
      if (typeof raw === 'string') {
        const first = raw.split(',')[0]?.trim() ?? '';
        if (first.length > 0 && first.length <= 64 && /^[0-9a-fA-F:.]+$/.test(first)) ip = first;
      }
    }
    return ip.length > 64 ? 'unknown' : ip;
  }

  private handleUpgrade(req: IncomingMessage, socket: Duplex, head: Buffer): void {
    if (this.stopping) {
      writeUpgradeRejection(socket, 503, 'Service Unavailable', { error: { code: 'internal', message: ERROR_MESSAGES.internal } });
      return;
    }
    let pathname: string;
    try {
      pathname = new URL(req.url ?? '/', 'http://127.0.0.1').pathname;
    } catch {
      writeUpgradeRejection(socket, 400, 'Bad Request', { error: { code: 'invalid_argument', message: ERROR_MESSAGES.invalid_argument } });
      return;
    }
    let role: RelayRole;
    if (pathname === '/v1/ws/bridge') role = 'bridge';
    else if (pathname === '/v1/ws/device') role = 'device';
    else if (pathname === '/v1/ws/pair') role = 'pair';
    else {
      writeUpgradeRejection(socket, 404, 'Not Found', { error: { code: 'not_found', message: ERROR_MESSAGES.not_found } });
      return;
    }
    const now = this.now();
    const ip = this.clientIp(req);
    if (role === 'pair') {
      const attempt = this.pairAttempts.tryTake(ip, now);
      if (!attempt.allowed) {
        this.log({ event: 'pair_attempt', result: 'rate_limited' });
        writeUpgradeRejection(
          socket,
          429,
          'Too Many Requests',
          { error: { code: 'rate_limited', message: ERROR_MESSAGES.rate_limited } },
          { 'retry-after': String(Math.max(1, Math.ceil(attempt.retryAfterMs / 1000))) },
        );
        return;
      }
    }
    const ipRate = this.ipBuckets.tryTake(ip, now);
    if (!ipRate.allowed) {
      this.log({ event: 'connection_ip', result: 'rate_limited' });
      writeUpgradeRejection(
        socket,
        429,
        'Too Many Requests',
        { error: { code: 'rate_limited', message: ERROR_MESSAGES.rate_limited } },
        { 'retry-after': String(Math.max(1, Math.ceil(ipRate.retryAfterMs / 1000))) },
      );
      return;
    }
    this.wss.handleUpgrade(req, socket, head, (ws) => {
      this.registerConnection(ws, role, ip);
    });
  }

  private registerConnection(ws: WebSocket, role: RelayRole, ip: string): void {
    const now = this.now();
    const conn: Connection = {
      id: randomConnectionId(),
      role,
      ws,
      ip,
      createdAt: now,
      connBucket: new TokenBucket(
        this.config.limits.connectionBurst,
        this.config.limits.connectionRequestsPerMinute / 60_000,
        now,
      ),
      authed: false,
      closed: false,
      lastActivityAt: now,
      awaitingPong: false,
      missedPongs: 0,
    };
    this.connections.set(conn.id, conn);
    conn.handshakeTimer = setTimeout(() => {
      if (!conn.authed && !conn.closed) {
        this.rejectAndClose(conn, 'unauthenticated', { closeCode: 1008 });
      }
    }, this.config.limits.handshakeTimeoutMs);
    conn.handshakeTimer.unref();

    if (this.config.limits.heartbeatIntervalMs > 0) {
      conn.heartbeatTimer = setInterval(() => this.heartbeat(conn), this.config.limits.heartbeatIntervalMs);
      conn.heartbeatTimer.unref();
    }

    ws.on('message', (data: RawData, isBinary: boolean) => {
      this.onMessage(conn, data, isBinary);
    });
    ws.on('pong', () => {
      conn.awaitingPong = false;
      conn.missedPongs = 0;
    });
    ws.on('close', () => {
      this.onClose(conn);
    });
    ws.on('error', () => {
      this.log({ event: 'socket_error', result: 'error', connectionId: conn.id });
    });
    this.log({ event: 'connection_open', result: role, connectionId: conn.id });
  }

  private heartbeat(conn: Connection): void {
    if (conn.closed || conn.ws.readyState !== WebSocket.OPEN) return;
    if (conn.awaitingPong) {
      conn.missedPongs += 1;
      if (conn.missedPongs >= 2) {
        this.log({ event: 'heartbeat', result: 'timeout', connectionId: conn.id });
        try {
          conn.ws.terminate();
        } catch {
          // Already closed.
        }
        return;
      }
    }
    conn.awaitingPong = true;
    try {
      conn.ws.ping();
    } catch {
      try {
        conn.ws.terminate();
      } catch {
        // Already closed.
      }
    }
  }

  private sweep(): void {
    const now = this.now();
    this.pairAttempts.cleanup(now);
    for (const [pairingId, offer] of this.pairOffers) {
      if (offer.expiresAt <= now) this.pairOffers.delete(pairingId);
    }
    for (const conn of this.connections.values()) {
      if (conn.closed || conn.ws.readyState !== WebSocket.OPEN) continue;
      if (!conn.authed) continue;
      if (now - conn.lastActivityAt > this.config.limits.idleTimeoutMs) {
        this.log({ event: 'idle_timeout', result: 'close', connectionId: conn.id });
        try {
          conn.ws.close(1001, 'idle timeout');
        } catch {
          // Ignore close races.
        }
        if (conn.idleCloseTimer === undefined) {
          conn.idleCloseTimer = setTimeout(() => {
            if (conn.ws.readyState !== WebSocket.CLOSED) {
              try {
                conn.ws.terminate();
              } catch {
                // Ignore close races.
              }
            }
          }, 1000);
          conn.idleCloseTimer.unref();
        }
      }
    }
  }

  private onMessage(conn: Connection, data: RawData, isBinary: boolean): void {
    if (conn.closed || conn.ws.readyState !== WebSocket.OPEN) return;
    const raw = rawDataToBuffer(data);
    const now = this.now();
    conn.lastActivityAt = now;
    if (raw.length > this.config.limits.maxFrameBytes) {
      this.log({ event: 'frame', result: 'too_large', connectionId: conn.id, bytes: raw.length });
      this.rejectAndClose(conn, 'too_large', { closeCode: 1009 });
      return;
    }
    if (!conn.authed) {
      this.handleHello(conn, raw, isBinary);
      return;
    }
    if (isBinary) {
      this.sendError(conn, 'invalid_argument', { closeCode: 1008 });
      return;
    }
    const bucket = conn.connBucket;
    if (!bucket.tryTake(now)) {
      this.sendError(conn, 'rate_limited', { retryAfterMs: bucket.retryAfterMs(now) });
      return;
    }
    const obj = parseJsonObject(raw);
    if (obj === null) {
      this.sendError(conn, 'invalid_argument');
      return;
    }
    if (conn.role === 'bridge') {
      this.handleBridgeFrame(conn, obj, raw);
    } else if (conn.role === 'device') {
      this.handleDeviceFrame(conn, obj, raw);
    } else {
      this.handlePairFrame(conn, obj, raw);
    }
  }

  private handleHello(conn: Connection, raw: Buffer, isBinary: boolean): void {
    if (isBinary) {
      this.rejectAndClose(conn, 'invalid_argument', { closeCode: 1008 });
      return;
    }
    const obj = parseJsonObject(raw);
    // v2 PAKE pair frames start with `v:2` (pake_start) and are routed by pairingId only;
    // bridge/device hellos stay v1-only.
    const versionOk = obj !== null && (obj.v === 1 || (obj.v === 2 && conn.role === 'pair'));
    if (obj === null || !versionOk || typeof obj.t !== 'string') {
      this.rejectAndClose(conn, 'invalid_argument', { closeCode: 1008 });
      return;
    }
    if (conn.role === 'bridge') {
      if (obj.t !== 'bridge.hello' || !safeId(obj.bridgeId) || !safeTokenString(obj.token)) {
        this.rejectAndClose(conn, 'unauthenticated', { closeCode: 1008 });
        return;
      }
      const record = this.store.getBridge(obj.bridgeId);
      if (record === null || !safeEqualStrings(hashBridgeToken(obj.token), record.tokenHash)) {
        this.log({ event: 'auth', result: 'unauthenticated', connectionId: conn.id });
        this.rejectAndClose(conn, 'unauthenticated', { closeCode: 1008 });
        return;
      }
      this.authenticateBridge(conn, obj.bridgeId);
      return;
    }
    if (conn.role === 'device') {
      if (obj.t !== 'device.hello' || !safeId(obj.deviceId) || !safeTokenString(obj.token)) {
        this.rejectAndClose(conn, 'unauthenticated', { closeCode: 1008 });
        return;
      }
      const record = this.store.getDevice(obj.deviceId);
      const hashed = hashRelayToken(obj.token);
      if (record === null || !hashed.ok || !safeEqualStrings(hashed.hash, record.tokenHash)) {
        this.log({ event: 'auth', result: 'unauthenticated', connectionId: conn.id });
        this.rejectAndClose(conn, 'unauthenticated', { closeCode: 1008 });
        return;
      }
      this.authenticateDevice(conn, record);
      return;
    }

    let pairingId: string | undefined;
    let forwardFirst: Buffer | null = null;
    if (obj.t === 'pair.hello') {
      if (!safeId(obj.pairingId)) {
        this.rejectAndClose(conn, 'invalid_argument', { closeCode: 1008 });
        return;
      }
      pairingId = obj.pairingId;
    } else if (obj.t === 'pair') {
      if (!safeId(obj.pairingId)) {
        this.rejectAndClose(conn, 'invalid_argument', { closeCode: 1008 });
        return;
      }
      pairingId = obj.pairingId;
      forwardFirst = raw;
    } else if (obj.t === 'e2e' && typeof obj.to === 'string' && obj.to.startsWith('pair:')) {
      const candidate = obj.to.slice('pair:'.length);
      if (!safeId(candidate)) {
        this.rejectAndClose(conn, 'invalid_argument', { closeCode: 1008 });
        return;
      }
      pairingId = candidate;
      forwardFirst = raw;
    } else {
      this.rejectAndClose(conn, 'invalid_argument', { closeCode: 1008 });
      return;
    }
    const now = this.now();
    const offer = this.pairOffers.get(pairingId);
    if (offer === undefined || offer.expiresAt <= now) {
      this.log({ event: 'pair_attach', result: 'not_found', connectionId: conn.id });
      this.rejectAndClose(conn, 'not_found', { closeCode: 1008 });
      return;
    }
    const bridgeConn = this.connections.get(offer.bridgeConnId);
    if (bridgeConn === undefined || bridgeConn.closed || bridgeConn.ws.readyState !== WebSocket.OPEN) {
      this.log({ event: 'pair_attach', result: 'peer_offline', connectionId: conn.id });
      this.rejectAndClose(conn, 'peer_offline', { closeCode: 1013 });
      return;
    }
    this.bindPair(conn, offer);
    if (forwardFirst !== null) {
      this.forwardToBridge(bridgeConn, forwardFirst, conn, `pair:${shortRouteHash(pairingId)}`);
    }
  }

  private authenticateBridge(conn: Connection, bridgeId: string): void {
    const existing = this.bridgeSockets.get(bridgeId);
    if (existing !== undefined && existing.id !== conn.id) {
      this.log({ event: 'auth', result: 'superseded', connectionId: existing.id });
      this.rejectAndClose(existing, 'conflict', { closeCode: 4000, ref: undefined });
    }
    conn.authed = true;
    conn.bridgeId = bridgeId;
    if (conn.handshakeTimer !== undefined) {
      clearTimeout(conn.handshakeTimer);
      conn.handshakeTimer = undefined;
    }
    this.bridgeSockets.set(bridgeId, conn);
    // Plan D (0.2.3): return the peer address observed for THIS authenticated bridge
    // connection only. IP only (no port): the candidate port comes from the explicit
    // 62308/TCP port mapping. Device/pair welcomes are unchanged.
    const observedPublicIp = isIP(conn.ip) !== 0 ? conn.ip : undefined;
    sendJson(conn.ws, {
      v: 1,
      t: 'bridge.welcome',
      connectionId: conn.id,
      ...(observedPublicIp === undefined ? {} : { observedPublicIp }),
    });
    this.log({ event: 'auth', result: 'ok', connectionId: conn.id, routeId: `b:${bridgeId}` });
  }

  private authenticateDevice(conn: Connection, record: DeviceRecord): void {
    const existing = this.deviceSockets.get(record.deviceId);
    if (existing !== undefined && existing.id !== conn.id) {
      this.log({ event: 'auth', result: 'superseded', connectionId: existing.id, routeId: deviceRouteId(record.deviceId) });
      this.rejectAndClose(existing, 'conflict', { closeCode: 4000 });
    }
    // Hello self-heal (coordinator approved 2026-12-22): if the recorded bridge is
    // offline AND exactly one other bridge is online, re-associate ownership.
    // Conservative: >=2 online bridges or an online recorded bridge => no-op.
    const healedBridgeId = this.trySelfHealOrphanDevice(conn, record);
    conn.authed = true;
    conn.deviceId = record.deviceId;
    conn.bridgeId = healedBridgeId ?? record.bridgeId;
    conn.deviceBucket = this.getDeviceBucket(record.deviceId);
    if (conn.handshakeTimer !== undefined) {
      clearTimeout(conn.handshakeTimer);
      conn.handshakeTimer = undefined;
    }
    this.deviceSockets.set(record.deviceId, conn);
    sendJson(conn.ws, { v: 1, t: 'device.welcome', deviceId: record.deviceId });
    this.log({ event: 'auth', result: 'ok', connectionId: conn.id, routeId: deviceRouteId(record.deviceId) });
  }

  /**
   * Re-associate an orphaned device record to the single online bridge.
   * Conditions are conservative and unambiguous by design:
   *  - recorded bridge still online (or no bridge online)  => no action;
   *  - >=2 other bridges online                            => no action (ambiguous);
   *  - exactly one other bridge online                     => re-associate.
   * Returns the new bridgeId on success, null when no action was taken.
   */
  private trySelfHealOrphanDevice(conn: Connection, record: DeviceRecord): string | null {
    const isOnline = (bridgeId: string): boolean => {
      const candidate = this.bridgeSockets.get(bridgeId);
      return candidate !== undefined && !candidate.closed && candidate.ws.readyState === WebSocket.OPEN;
    };
    if (isOnline(record.bridgeId)) return null;
    const onlineOther: string[] = [];
    for (const [bridgeId, candidate] of this.bridgeSockets) {
      if (bridgeId === record.bridgeId) continue;
      if (!candidate.closed && candidate.ws.readyState === WebSocket.OPEN) onlineOther.push(bridgeId);
    }
    if (onlineOther.length !== 1) return null;
    const newBridgeId = onlineOther[0] as string;
    if (!this.store.reassociateDevice(record.deviceId, newBridgeId, this.now())) return null;
    this.log({
      event: 'device_reassociate',
      result: 'ok',
      connectionId: conn.id,
      routeId: deviceRouteId(record.deviceId),
      oldBridgeId: record.bridgeId,
      newBridgeId,
    });
    return newBridgeId;
  }

  private bindPair(conn: Connection, offer: PairOffer): void {
    const existing = this.pairSockets.get(offer.pairingId);
    if (existing !== undefined && existing.conn.id !== conn.id) {
      this.rejectAndClose(existing.conn, 'conflict', { closeCode: 4000 });
    }
    conn.authed = true;
    conn.pairingId = offer.pairingId;
    conn.bridgeId = offer.bridgeId;
    conn.bridgeConnId = offer.bridgeConnId;
    if (conn.handshakeTimer !== undefined) {
      clearTimeout(conn.handshakeTimer);
      conn.handshakeTimer = undefined;
    }
    this.pairSockets.set(offer.pairingId, {
      conn,
      bridgeConnId: offer.bridgeConnId,
      bridgeId: offer.bridgeId,
    });
    this.log({
      event: 'pair_attach',
      result: 'ok',
      connectionId: conn.id,
      routeId: `pair:${shortRouteHash(offer.pairingId)}`,
    });
  }

  private getDeviceBucket(deviceId: string): TokenBucket {
    let bucket = this.deviceBuckets.get(deviceId);
    if (bucket === undefined) {
      bucket = new TokenBucket(
        this.config.limits.deviceBurst,
        this.config.limits.deviceRequestsPerMinute / 60_000,
        this.now(),
      );
      this.deviceBuckets.set(deviceId, bucket);
    }
    return bucket;
  }

  private handleBridgeFrame(conn: Connection, obj: Record<string, unknown>, raw: Buffer): void {
    const type = obj.t;
    if (type === 'pair.offer') {
      this.handlePairOffer(conn, obj);
      return;
    }
    if (type === 'device.register') {
      this.handleDeviceRegister(conn, obj);
      return;
    }
    if (type === 'device.revoke') {
      this.handleDeviceRevoke(conn, obj);
      return;
    }
    if (type === 'e2e' || type === 'pair' || type === 'lan' || type === 'bridge.route') {
      this.routeFromBridge(conn, obj, raw);
      return;
    }
    this.sendError(conn, 'invalid_argument');
  }

  private handlePairOffer(conn: Connection, obj: Record<string, unknown>): void {
    if (conn.bridgeId === undefined) return;
    if (!safeId(obj.pairingId)) {
      this.sendError(conn, 'invalid_argument');
      return;
    }
    const pairingId = obj.pairingId;
    const now = this.now();
    let ttlMs = this.config.limits.pairOfferTtlMs;
    if (typeof obj.ttlSeconds === 'number' && Number.isFinite(obj.ttlSeconds) && obj.ttlSeconds > 0) {
      ttlMs = Math.min(this.config.limits.pairOfferTtlMs, Math.max(1000, Math.floor(obj.ttlSeconds * 1000)));
    }
    const existing = this.pairOffers.get(pairingId);
    if (existing !== undefined && existing.expiresAt > now && existing.bridgeConnId !== conn.id) {
      this.sendError(conn, 'conflict', { ref: pairingId });
      this.log({ event: 'pair_offer', result: 'conflict', connectionId: conn.id, routeId: `pair:${shortRouteHash(pairingId)}` });
      return;
    }
    if (existing === undefined || existing.expiresAt <= now) {
      for (const [key, offer] of this.pairOffers) {
        if (offer.expiresAt <= now) this.pairOffers.delete(key);
      }
      if (this.pairOffers.size >= this.config.limits.maxPairOffers) {
        this.sendError(conn, 'rate_limited', { ref: pairingId });
        return;
      }
    }
    const offer: PairOffer = {
      pairingId,
      bridgeConnId: conn.id,
      bridgeId: conn.bridgeId,
      expiresAt: now + ttlMs,
    };
    this.pairOffers.set(pairingId, offer);
    sendJson(conn.ws, { v: 1, t: 'pair.offered', pairingId, expiresAt: offer.expiresAt });
    this.log({
      event: 'pair_offer',
      result: 'ok',
      connectionId: conn.id,
      routeId: `pair:${shortRouteHash(pairingId)}`,
    });
  }

  private handleDeviceRegister(conn: Connection, obj: Record<string, unknown>): void {
    if (conn.bridgeId === undefined) return;
    if (!safeId(obj.deviceId) || !isTokenHash(obj.tokenHash)) {
      this.sendError(conn, 'invalid_argument', { ref: safeId(obj.deviceId) ? obj.deviceId : undefined });
      return;
    }
    const deviceId = obj.deviceId;
    const tokenHash = obj.tokenHash;
    let metadata = '{}';
    if (obj.metadata !== undefined) {
      if (!isRecord(obj.metadata)) {
        this.sendError(conn, 'invalid_argument', { ref: deviceId });
        return;
      }
      try {
        metadata = JSON.stringify(obj.metadata);
      } catch {
        this.sendError(conn, 'invalid_argument', { ref: deviceId });
        return;
      }
      if (Buffer.byteLength(metadata, 'utf8') > 4096) {
        this.sendError(conn, 'too_large', { ref: deviceId });
        return;
      }
    }
    const existing = this.store.getDevice(deviceId);
    const result = this.store.upsertDevice({
      deviceId,
      bridgeId: conn.bridgeId,
      tokenHash,
      metadata,
      now: this.now(),
    });
    if (!result.ok) {
      this.sendError(conn, 'conflict', { ref: deviceId });
      this.log({ event: 'device_register', result: 'conflict', connectionId: conn.id, routeId: deviceRouteId(deviceId) });
      return;
    }
    if (existing !== null && existing.tokenHash !== tokenHash) {
      const online = this.deviceSockets.get(deviceId);
      if (online !== undefined) this.rejectAndClose(online, 'unauthenticated', { closeCode: 4001 });
      this.deviceBuckets.delete(deviceId);
    }
    if (safeId(obj.pairingId)) {
      const offer = this.pairOffers.get(obj.pairingId);
      if (offer !== undefined && offer.bridgeConnId === conn.id) this.pairOffers.delete(obj.pairingId);
    }
    sendJson(conn.ws, { v: 1, t: 'device.registered', deviceId });
    this.log({
      event: 'device_register',
      result: result.created ? 'created' : 'updated',
      connectionId: conn.id,
      routeId: deviceRouteId(deviceId),
    });
  }

  private handleDeviceRevoke(conn: Connection, obj: Record<string, unknown>): void {
    if (conn.bridgeId === undefined) return;
    if (!safeId(obj.deviceId)) {
      this.sendError(conn, 'invalid_argument');
      return;
    }
    const deviceId = obj.deviceId;
    const existing = this.store.getDevice(deviceId);
    if (existing !== null && existing.bridgeId !== conn.bridgeId) {
      this.sendError(conn, 'not_found', { ref: deviceId });
      return;
    }
    const removed = this.store.revokeDevice(deviceId);
    const online = this.deviceSockets.get(deviceId);
    if (online !== undefined) this.rejectAndClose(online, 'unauthenticated', { closeCode: 4001 });
    this.deviceBuckets.delete(deviceId);
    sendJson(conn.ws, { v: 1, t: 'device.revoked', deviceId });
    this.log({
      event: 'device_revoke',
      result: removed ? 'ok' : 'absent',
      connectionId: conn.id,
      routeId: deviceRouteId(deviceId),
    });
  }

  private routeFromBridge(conn: Connection, obj: Record<string, unknown>, raw: Buffer): void {
    if (conn.bridgeId === undefined) return;
    const type = obj.t;
    if (type === 'e2e') {
      const to = obj.to;
      if (typeof to !== 'string') {
        this.sendError(conn, 'invalid_argument');
        return;
      }
      if (to.startsWith('d:')) {
        const deviceId = to.slice(2);
        if (!safeId(deviceId)) {
          this.sendError(conn, 'invalid_argument');
          return;
        }
        const record = this.store.getDevice(deviceId);
        if (record === null || record.bridgeId !== conn.bridgeId) {
          this.sendError(conn, 'not_found');
          this.log({ event: 'route', result: 'not_found', connectionId: conn.id });
          return;
        }
        const target = this.deviceSockets.get(deviceId);
        if (target === undefined || target.closed || target.ws.readyState !== WebSocket.OPEN) {
          this.sendError(conn, 'peer_offline');
          this.log({ event: 'route', result: 'peer_offline', connectionId: conn.id, routeId: deviceRouteId(deviceId) });
          return;
        }
        if (!this.sendRaw(target.ws, raw)) {
          this.sendError(conn, 'peer_offline');
          return;
        }
        this.log({ event: 'forward', result: 'ok', connectionId: conn.id, routeId: deviceRouteId(deviceId), bytes: raw.length });
        return;
      }
      if (to.startsWith('pair:')) {
        this.routeBridgeToPair(conn, to.slice('pair:'.length), raw);
        return;
      }
      this.sendError(conn, 'not_found');
      return;
    }
    if (type === 'pair') {
      if (!safeId(obj.pairingId)) {
        this.sendError(conn, 'invalid_argument');
        return;
      }
      this.routeBridgeToPair(conn, obj.pairingId, raw);
      return;
    }
    if (type === 'lan') {
      // design-approved direct-connect gain negotiation (design 20261222 / M2 lan-offer
      // contract): route-less broadcast frame. The relay forwards the frame
      // byte-for-byte to every online device registered to this bridge and
      // never parses the payload. Old relays reject this type as
      // invalid_argument (no-op for the main link), and old phones safely
      // drop the frame on receipt.
      let targetCount = 0;
      for (const [deviceId, target] of this.deviceSockets) {
        if (target.closed || target.ws.readyState !== WebSocket.OPEN) continue;
        const record = this.store.getDevice(deviceId);
        if (record === null || record.bridgeId !== conn.bridgeId) continue;
        if (this.sendRaw(target.ws, raw)) targetCount += 1;
      }
      this.log({
        event: 'lan_broadcast',
        result: targetCount > 0 ? 'ok' : 'absent',
        connectionId: conn.id,
        bytes: raw.length,
      });
      return;
    }
    if (type === 'bridge.route') {
      // Routing wrapper for gateway frames that have no `to`/pairingId field
      // (reconnect handshake `hs` / `ctrl` frames). The inner frame is forwarded
      // byte-for-byte to the selected device or pair socket.
      if (typeof obj.to !== 'string' || typeof obj.frame !== 'string') {
        this.sendError(conn, 'invalid_argument');
        return;
      }
      const inner = Buffer.from(obj.frame, 'utf8');
      if (inner.length > this.config.limits.maxFrameBytes) {
        this.sendError(conn, 'too_large');
        return;
      }
      if (obj.to.startsWith('d:')) {
        const deviceId = obj.to.slice(2);
        if (!safeId(deviceId)) {
          this.sendError(conn, 'invalid_argument');
          return;
        }
        const record = this.store.getDevice(deviceId);
        if (record === null || record.bridgeId !== conn.bridgeId) {
          this.sendError(conn, 'not_found');
          this.log({ event: 'route', result: 'not_found', connectionId: conn.id });
          return;
        }
        const target = this.deviceSockets.get(deviceId);
        if (target === undefined || target.closed || target.ws.readyState !== WebSocket.OPEN) {
          this.sendError(conn, 'peer_offline');
          this.log({ event: 'route', result: 'peer_offline', connectionId: conn.id, routeId: deviceRouteId(deviceId) });
          return;
        }
        if (!this.sendRaw(target.ws, inner)) {
          this.sendError(conn, 'peer_offline');
          return;
        }
        this.log({ event: 'forward', result: 'ok', connectionId: conn.id, routeId: deviceRouteId(deviceId), bytes: inner.length });
        return;
      }
      if (obj.to.startsWith('pair:')) {
        this.routeBridgeToPair(conn, obj.to.slice('pair:'.length), inner);
        return;
      }
      this.sendError(conn, 'not_found');
      return;
    }
    this.sendError(conn, 'invalid_argument');
  }

  private routeBridgeToPair(conn: Connection, pairingId: string, raw: Buffer): void {
    if (!safeId(pairingId)) {
      this.sendError(conn, 'invalid_argument');
      return;
    }
    const binding = this.pairSockets.get(pairingId);
    if (binding === undefined) {
      const offer = this.pairOffers.get(pairingId);
      if (offer !== undefined && offer.bridgeConnId === conn.id) {
        this.sendError(conn, 'peer_offline');
      } else {
        this.sendError(conn, 'not_found');
      }
      return;
    }
    if (binding.bridgeConnId !== conn.id) {
      this.sendError(conn, 'not_found');
      return;
    }
    if (!this.sendRaw(binding.conn.ws, raw)) {
      this.sendError(conn, 'peer_offline');
      return;
    }
    this.log({
      event: 'forward',
      result: 'ok',
      connectionId: conn.id,
      routeId: `pair:${shortRouteHash(pairingId)}`,
      bytes: raw.length,
    });
  }

  private handleDeviceFrame(conn: Connection, obj: Record<string, unknown>, raw: Buffer): void {
    if (conn.deviceId === undefined) return;
    const now = this.now();
    const deviceBucket = conn.deviceBucket ?? this.getDeviceBucket(conn.deviceId);
    if (!deviceBucket.tryTake(now)) {
      this.sendError(conn, 'rate_limited', { retryAfterMs: deviceBucket.retryAfterMs(now) });
      this.log({ event: 'device_frame', result: 'rate_limited', connectionId: conn.id, routeId: deviceRouteId(conn.deviceId) });
      return;
    }
    const ownRoute = deviceRouteId(conn.deviceId);
    if (obj.t === 'e2e') {
      if (obj.to !== ownRoute) {
        this.sendError(conn, 'not_found');
        this.log({ event: 'device_frame', result: 'not_found', connectionId: conn.id, routeId: ownRoute });
        return;
      }
    } else if (obj.t === 'ctrl' || obj.t === 'hs') {
      // Device-originated reconnect handshake/control frames have no `to`; bind
      // them to the authenticated device connection and reject impersonation.
      if (obj.deviceId !== conn.deviceId) {
        this.sendError(conn, 'not_found');
        this.log({ event: 'device_frame', result: 'not_found', connectionId: conn.id, routeId: ownRoute });
        return;
      }
    } else {
      this.sendError(conn, 'invalid_argument');
      return;
    }
    const record = this.store.getDevice(conn.deviceId);
    if (record === null) {
      this.rejectAndClose(conn, 'unauthenticated', { closeCode: 4001 });
      return;
    }
    const bridgeConn = this.bridgeSockets.get(record.bridgeId);
    if (bridgeConn === undefined || bridgeConn.closed || bridgeConn.ws.readyState !== WebSocket.OPEN) {
      this.sendError(conn, 'peer_offline');
      this.log({ event: 'device_frame', result: 'peer_offline', connectionId: conn.id, routeId: ownRoute });
      return;
    }
    if (!this.sendRaw(bridgeConn.ws, raw)) {
      this.sendError(conn, 'peer_offline');
      return;
    }
    this.log({ event: 'forward', result: 'ok', connectionId: conn.id, routeId: ownRoute, bytes: raw.length });
  }

  private handlePairFrame(conn: Connection, obj: Record<string, unknown>, raw: Buffer): void {
    if (conn.pairingId === undefined || conn.bridgeConnId === undefined) return;
    if (obj.t === 'pair') {
      if (obj.pairingId !== conn.pairingId) {
        this.sendError(conn, 'not_found');
        return;
      }
    } else if (obj.t === 'e2e') {
      if (obj.to !== pairRouteId(conn.pairingId)) {
        this.sendError(conn, 'not_found');
        return;
      }
    } else {
      this.sendError(conn, 'invalid_argument');
      return;
    }
    const bridgeConn = this.connections.get(conn.bridgeConnId);
    if (bridgeConn === undefined || bridgeConn.closed || bridgeConn.ws.readyState !== WebSocket.OPEN) {
      this.sendError(conn, 'peer_offline', { closeCode: 1013 });
      this.log({ event: 'pair_frame', result: 'peer_offline', connectionId: conn.id });
      return;
    }
    if (!this.sendRaw(bridgeConn.ws, raw)) {
      this.sendError(conn, 'peer_offline', { closeCode: 1013 });
      return;
    }
    this.log({
      event: 'forward',
      result: 'ok',
      connectionId: conn.id,
      routeId: `pair:${shortRouteHash(conn.pairingId)}`,
      bytes: raw.length,
    });
  }

  private forwardToBridge(bridgeConn: Connection, raw: Buffer, from: Connection, routeId: string): void {
    if (!this.sendRaw(bridgeConn.ws, raw)) {
      this.sendError(from, 'peer_offline', { closeCode: 1013 });
      return;
    }
    this.log({ event: 'forward', result: 'ok', connectionId: from.id, routeId, bytes: raw.length });
  }

  private sendRaw(ws: WebSocket, raw: Buffer): boolean {
    if (ws.readyState !== WebSocket.OPEN) return false;
    try {
      ws.send(raw, { binary: false });
      return true;
    } catch {
      return false;
    }
  }

  private sendError(conn: Connection, code: ErrorCode, options: { readonly ref?: string | undefined; readonly retryAfterMs?: number; readonly closeCode?: number } = {}): void {
    const frame: RelayErrorFrame = {
      v: 1,
      t: 'error',
      code,
      message: ERROR_MESSAGES[code],
      retryable: RETRYABLE[code],
      ...(options.ref === undefined ? {} : { ref: options.ref }),
      ...(options.retryAfterMs === undefined ? {} : { retryAfterMs: options.retryAfterMs }),
    };
    sendJson(conn.ws, frame);
    this.log({ event: 'reject', result: code, connectionId: conn.id });
    if (options.closeCode !== undefined) {
      try {
        conn.ws.close(options.closeCode, code);
      } catch {
        // Ignore close races.
      }
    }
  }

  private rejectAndClose(conn: Connection, code: ErrorCode, options: { readonly ref?: string | undefined; readonly closeCode?: number } = {}): void {
    if (conn.closed) return;
    const closeCode = options.closeCode ?? 1008;
    const frame: RelayErrorFrame = {
      v: 1,
      t: 'error',
      code,
      message: ERROR_MESSAGES[code],
      retryable: RETRYABLE[code],
      ...(options.ref === undefined ? {} : { ref: options.ref }),
    };
    if (conn.ws.readyState === WebSocket.OPEN) {
      try {
        conn.ws.send(JSON.stringify(frame), () => {
          try {
            conn.ws.close(closeCode, code);
          } catch {
            // Ignore close races.
          }
        });
      } catch {
        try {
          conn.ws.terminate();
        } catch {
          // Ignore close races.
        }
      }
    } else {
      try {
        conn.ws.terminate();
      } catch {
        // Ignore close races.
      }
    }
    this.log({ event: 'reject', result: code, connectionId: conn.id });
  }

  private onClose(conn: Connection): void {
    if (conn.closed) return;
    conn.closed = true;
    if (conn.handshakeTimer !== undefined) {
      clearTimeout(conn.handshakeTimer);
      conn.handshakeTimer = undefined;
    }
    if (conn.heartbeatTimer !== undefined) {
      clearInterval(conn.heartbeatTimer);
      conn.heartbeatTimer = undefined;
    }
    if (conn.idleCloseTimer !== undefined) {
      clearTimeout(conn.idleCloseTimer);
      conn.idleCloseTimer = undefined;
    }
    this.connections.delete(conn.id);
    if (conn.role === 'bridge' && conn.bridgeId !== undefined) {
      if (this.bridgeSockets.get(conn.bridgeId)?.id === conn.id) this.bridgeSockets.delete(conn.bridgeId);
      for (const [pairingId, offer] of this.pairOffers) {
        if (offer.bridgeConnId === conn.id) this.pairOffers.delete(pairingId);
      }
      for (const [pairingId, binding] of this.pairSockets) {
        if (binding.bridgeConnId === conn.id) {
          this.pairSockets.delete(pairingId);
          this.rejectAndClose(binding.conn, 'peer_offline', { closeCode: 1013 });
        }
      }
    }
    if (conn.role === 'device' && conn.deviceId !== undefined) {
      if (this.deviceSockets.get(conn.deviceId)?.id === conn.id) this.deviceSockets.delete(conn.deviceId);
    }
    if (conn.role === 'pair' && conn.pairingId !== undefined) {
      if (this.pairSockets.get(conn.pairingId)?.conn.id === conn.id) this.pairSockets.delete(conn.pairingId);
    }
    this.log({ event: 'connection_close', result: 'closed', connectionId: conn.id });
  }
}
