import { loopbackHttpRequest } from './http.js';
import type { GatewayTransportError } from './session-errors.js';
import { isRecord, parseJsonObject, safeId, type GatewayCommand } from './types.js';

export type GatewayFailureReason =
  | 'unauthorized'
  | 'unavailable'
  | 'http_error'
  | 'network_error'
  | 'invalid_response';

export interface CommandsResult {
  readonly ok: boolean;
  readonly commands: readonly GatewayCommand[];
  readonly status?: number;
  readonly reason?: GatewayFailureReason;
}

export interface AckResult {
  readonly ok: boolean;
  readonly acked: readonly number[];
  readonly unknown: readonly number[];
  readonly status?: number;
  readonly reason?: GatewayFailureReason;
}

export interface TransportResult {
  readonly ok: boolean;
  readonly frames: readonly string[];
  readonly errors: number;
  /** Validated gateway error entries for this single-frame transport call (never logged raw). */
  readonly errorDetails: readonly GatewayTransportError[];
  readonly status?: number;
  readonly reason?: GatewayFailureReason;
}

export interface GatewayClientOptions {
  readonly port: number;
  readonly bridgeToken: string;
  readonly httpTimeoutMs: number;
  readonly transportTimeoutMs: number;
  readonly maxFrameBytes: number;
}

const TOKEN_HASH_RE = /^[A-Za-z0-9_-]{43}$/;

function statusFailure(status: number): GatewayFailureReason {
  if (status === 401 || status === 403) return 'unauthorized';
  if (status === 404 || status === 405) return 'unavailable';
  return 'http_error';
}

function parseCommand(value: unknown): GatewayCommand | null {
  if (!isRecord(value)) return null;
  if (typeof value.seq !== 'number' || !Number.isSafeInteger(value.seq) || value.seq <= 0) return null;
  const seq = value.seq;
  const type = value.type;
  const createdAt = typeof value.createdAt === 'number' && Number.isFinite(value.createdAt) ? value.createdAt : undefined;
  const expiresAt = typeof value.expiresAt === 'number' && Number.isFinite(value.expiresAt) ? value.expiresAt : undefined;
  const common = {
    seq,
    ...(createdAt === undefined ? {} : { createdAt }),
    ...(expiresAt === undefined ? {} : { expiresAt }),
  };
  if (type === 'pair.offer') {
    if (!safeId(value.pairingId)) return null;
    const exp = typeof value.exp === 'number' && Number.isFinite(value.exp) && value.exp > 0 ? value.exp : undefined;
    return {
      ...common,
      type,
      pairingId: value.pairingId,
      ...(exp === undefined ? {} : { exp }),
    };
  }
  if (type === 'device.register') {
    if (!safeId(value.deviceId)) return null;
    if (typeof value.relayTokenHash !== 'string' || !TOKEN_HASH_RE.test(value.relayTokenHash)) return null;
    if (value.deviceName !== undefined && (typeof value.deviceName !== 'string' || value.deviceName.length > 128)) return null;
    return {
      ...common,
      type,
      deviceId: value.deviceId,
      relayTokenHash: value.relayTokenHash,
      ...(typeof value.deviceName === 'string' ? { deviceName: value.deviceName } : {}),
    };
  }
  if (type === 'device.revoke') {
    if (!safeId(value.deviceId)) return null;
    return { ...common, type, deviceId: value.deviceId };
  }
  return null;
}

function parseTransportErrors(value: unknown): GatewayTransportError[] {
  if (!Array.isArray(value)) return [];
  const out: GatewayTransportError[] = [];
  for (const item of value) {
    if (out.length >= 1024) break;
    if (!isRecord(item)) continue;
    const index = item.index;
    if (typeof index !== 'number' || !Number.isSafeInteger(index) || index < 0) continue;
    if (typeof item.code !== 'string' || !/^[a-z_]{1,32}$/.test(item.code)) continue;
    let reason: string | undefined;
    if (item.reason !== undefined) {
      if (typeof item.reason !== 'string' || !/^[a-z_]{1,32}$/.test(item.reason)) continue;
      reason = item.reason;
    }
    out.push({ index, code: item.code, ...(reason === undefined ? {} : { reason }) });
  }
  return out;
}

function parseOutboundFrames(body: Buffer): {
  readonly ok: true;
  readonly frames: string[];
  readonly errors: number;
  readonly errorDetails: GatewayTransportError[];
} | { readonly ok: false } {
  if (body.length === 0) return { ok: true, frames: [], errors: 0, errorDetails: [] };
  const parsed = parseJsonObject(body.toString('utf8'));
  if (parsed === null || parsed.v !== 1) return { ok: false };
  if (!Array.isArray(parsed.frames)) return { ok: false };
  const errors = Array.isArray(parsed.errors) ? parsed.errors.length : 0;
  const errorDetails = parseTransportErrors(parsed.errors);
  const frames: string[] = [];
  for (const item of parsed.frames) {
    if (typeof item === 'string') {
      frames.push(item);
    } else if (isRecord(item)) {
      try {
        frames.push(JSON.stringify(item));
      } catch {
        return { ok: false };
      }
    } else {
      return { ok: false };
    }
  }
  return { ok: true, frames, errors, errorDetails };
}

/** Length-bounded loopback client for the gateway's transport/control routes. */
export class GatewayHttpClient {
  private readonly options: GatewayClientOptions;

  constructor(options: GatewayClientOptions) {
    this.options = options;
  }

  private authHeaders(): Record<string, string> {
    return { authorization: `Bearer ${this.options.bridgeToken}` };
  }

  async fetchCommands(): Promise<CommandsResult> {
    let res;
    try {
      res = await loopbackHttpRequest({
        port: this.options.port,
        path: '/dsh-mobile/v1/bridge/commands',
        method: 'GET',
        headers: this.authHeaders(),
        timeoutMs: this.options.httpTimeoutMs,
        maxResponseBytes: 256 * 1024,
      });
    } catch {
      return { ok: false, commands: [], reason: 'network_error' };
    }
    if (res.status === 401 || res.status === 403) return { ok: false, commands: [], status: res.status, reason: 'unauthorized' };
    if (res.status === 204) return { ok: true, commands: [], status: 204 };
    if (res.status !== 200) return { ok: false, commands: [], status: res.status, reason: statusFailure(res.status) };
    const parsed = parseJsonObject(res.body.toString('utf8'));
    if (parsed === null || !Array.isArray(parsed.commands)) {
      return { ok: false, commands: [], status: res.status, reason: 'invalid_response' };
    }
    const commands: GatewayCommand[] = [];
    for (const item of parsed.commands) {
      const command = parseCommand(item);
      if (command !== null) commands.push(command);
    }
    return { ok: true, commands, status: res.status };
  }

  async ack(seqs: readonly number[]): Promise<AckResult> {
    // The gateway's /bridge/ack accepts only `seq` or `seqs` keys (unknown keys are rejected).
    const body = Buffer.from(JSON.stringify({ seqs: [...seqs] }), 'utf8');
    let res;
    try {
      res = await loopbackHttpRequest({
        port: this.options.port,
        path: '/dsh-mobile/v1/bridge/ack',
        method: 'POST',
        headers: this.authHeaders(),
        body,
        timeoutMs: this.options.httpTimeoutMs,
        maxResponseBytes: 64 * 1024,
      });
    } catch {
      return { ok: false, acked: [], unknown: [], reason: 'network_error' };
    }
    if (res.status !== 200) {
      return { ok: false, acked: [], unknown: [], status: res.status, reason: statusFailure(res.status) };
    }
    const parsed = parseJsonObject(res.body.toString('utf8'));
    const acked = parsed?.acked;
    const unknown = parsed?.unknown;
    if (
      parsed === null
      || parsed.v !== 1
      || !Array.isArray(acked)
      || !Array.isArray(unknown)
      || !acked.every((value): value is number => typeof value === 'number')
      || !unknown.every((value): value is number => typeof value === 'number')
    ) {
      return { ok: false, acked: [], unknown: [], status: res.status, reason: 'invalid_response' };
    }
    const done = seqs.every((seq) => acked.includes(seq) || unknown.includes(seq));
    return {
      ok: done,
      acked,
      unknown,
      status: res.status,
      ...(done ? {} : { reason: 'invalid_response' as const }),
    };
  }

  /**
   * Submit one outer frame in the gateway's documented JSON array wrapper.
   * The frame string inside `frames[0]` is exactly what the relay delivered;
   * the gateway returns outer response frames (objects or strings) to send back.
   */
  async transport(raw: Buffer, meta: { readonly connectionId?: string } = {}): Promise<TransportResult> {
    const headers: Record<string, string> = { ...this.authHeaders() };
    if (meta.connectionId !== undefined) headers['x-dsh-mobile-connection-id'] = meta.connectionId;
    const requestBody = Buffer.from(
      JSON.stringify({
        frames: [raw.toString('utf8')],
      }),
      'utf8',
    );
    let res;
    try {
      res = await loopbackHttpRequest({
        port: this.options.port,
        path: '/dsh-mobile/v1/transport',
        method: 'POST',
        headers,
        body: requestBody,
        timeoutMs: this.options.transportTimeoutMs,
        maxResponseBytes: Math.min(64 * 1024 * 1024, this.options.maxFrameBytes + 4 * 1024 * 1024),
      });
    } catch {
      return { ok: false, frames: [], errors: 0, errorDetails: [], reason: 'network_error' };
    }
    if (res.status === 401 || res.status === 403) return { ok: false, frames: [], errors: 0, errorDetails: [], status: res.status, reason: 'unauthorized' };
    if (res.status === 404 || res.status === 405) return { ok: false, frames: [], errors: 0, errorDetails: [], status: res.status, reason: 'unavailable' };
    if (res.status === 413) return { ok: false, frames: [], errors: 0, errorDetails: [], status: res.status, reason: 'http_error' };
    if (res.status === 204) return { ok: true, frames: [], errors: 0, errorDetails: [], status: 204 };
    if (res.status !== 200) return { ok: false, frames: [], errors: 0, errorDetails: [], status: res.status, reason: 'http_error' };
    const frames = parseOutboundFrames(res.body);
    if (!frames.ok) return { ok: false, frames: [], errors: 0, errorDetails: [], status: res.status, reason: 'invalid_response' };
    for (const frame of frames.frames) {
      if (Buffer.byteLength(frame, 'utf8') > this.options.maxFrameBytes) {
        return { ok: false, frames: [], errors: 0, errorDetails: [], status: res.status, reason: 'invalid_response' };
      }
    }
    return { ok: true, frames: frames.frames, errors: frames.errors, errorDetails: frames.errorDetails, status: res.status };
  }
}


