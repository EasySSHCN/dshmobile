import type { RelayLogEntry } from './types.js';

export type RelayLogSink = (entry: RelayLogEntry) => void;

/**
 * Structured log sink. Only the allowlisted routing fields leave the process;
 * callers cannot accidentally attach payloads, tokens, or method names.
 */
export function createRelayLogger(sink: RelayLogSink): (entry: RelayLogEntry) => void {
  return (entry) => {
    const clean: RelayLogEntry = {
      ts: new Date().toISOString(),
      component: 'relay',
      event: entry.event.slice(0, 64),
      result: entry.result.slice(0, 64),
    };
    const view: { ts?: string; component?: 'relay'; event: string; result: string; bytes?: number; connectionId?: string; routeId?: string; oldBridgeId?: string; newBridgeId?: string; deviceId?: string } = clean;
    if (typeof entry.bytes === 'number' && Number.isFinite(entry.bytes) && entry.bytes >= 0) {
      view.bytes = Math.floor(entry.bytes);
    }
    if (typeof entry.connectionId === 'string' && entry.connectionId.length <= 128) {
      view.connectionId = entry.connectionId;
    }
    if (typeof entry.routeId === 'string' && entry.routeId.length <= 160) {
      view.routeId = entry.routeId;
    }
    for (const field of ['oldBridgeId', 'newBridgeId', 'deviceId'] as const) {
      const value = entry[field];
      if (typeof value === 'string' && value.length <= 128) view[field] = value;
    }
    sink(view);
  };
}

export function stdoutLogSink(entry: RelayLogEntry): void {
  process.stdout.write(`${JSON.stringify(entry)}\n`);
}
