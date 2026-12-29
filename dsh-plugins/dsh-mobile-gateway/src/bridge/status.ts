import type { BridgeRunState, BridgeStatusSnapshot } from '../types.js'

/** Baseline snapshot used before the supervisor starts (and by route fallbacks). */
export function emptyBridgeSnapshot(
  state: BridgeRunState = 'disabled',
  now: number = Date.now(),
): BridgeStatusSnapshot {
  return {
    state,
    owner: null,
    pid: null,
    port: null,
    entry: null,
    configPath: null,
    nodePath: null,
    lanListening: null,
    relaySession: null,
    restarts: 0,
    lastExit: null,
    lastError: null,
    nextRetryAt: null,
    conflict: null,
    recentEvents: [],
    updatedAt: new Date(now).toISOString(),
  }
}
