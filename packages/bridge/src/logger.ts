import type { BridgeLogEntry } from './types.js';

export type BridgeLogSink = (entry: BridgeLogEntry) => void;

/** Allowlist-only logger: no frames, tokens, pairing ids, method names or full paths. */
export function createBridgeLogger(sink: BridgeLogSink): (entry: BridgeLogEntry) => void {
  return (entry) => {
    const clean: BridgeLogEntry = {
      ts: new Date().toISOString(),
      component: 'bridge',
      event: entry.event.slice(0, 64),
      result: entry.result.slice(0, 64),
    };
    const view: { ts?: string; component?: 'bridge'; event: string; result: string; bytes?: number; connectionId?: string; routeId?: string; reason?: string } = clean;
    if (typeof entry.bytes === 'number' && Number.isFinite(entry.bytes) && entry.bytes >= 0) view.bytes = Math.floor(entry.bytes);
    if (typeof entry.connectionId === 'string' && entry.connectionId.length <= 128) view.connectionId = entry.connectionId;
    if (typeof entry.routeId === 'string' && entry.routeId.length <= 160) view.routeId = entry.routeId;
    // B 热修（2026-12-22）：归因字段白名单放行（unknown_device/token_mismatch/
    // invalid_hello 等枚举值，不含凭据/帧内容）。
    if (typeof entry.reason === 'string' && entry.reason.length <= 64) view.reason = entry.reason;
    sink(view);
  };
}

export function stdoutLogSink(entry: BridgeLogEntry): void {
  process.stdout.write(`${JSON.stringify(entry)}\n`);
}
