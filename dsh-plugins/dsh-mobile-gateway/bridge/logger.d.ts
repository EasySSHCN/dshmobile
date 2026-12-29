import type { BridgeLogEntry } from './types.js';
export type BridgeLogSink = (entry: BridgeLogEntry) => void;
/** Allowlist-only logger: no frames, tokens, pairing ids, method names or full paths. */
export declare function createBridgeLogger(sink: BridgeLogSink): (entry: BridgeLogEntry) => void;
export declare function stdoutLogSink(entry: BridgeLogEntry): void;
