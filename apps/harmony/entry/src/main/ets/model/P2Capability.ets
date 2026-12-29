/**
 * P2 capability gate (connection-scoped, fail-closed) + parser for the opt-in session.list event-cursor
 * response (request carries `eventCursor: true`). Nothing here sends anything; callers keep polling.
 *
 * Strict capability rules (no implicit defaults): v must be 1, maxBatchEvents in 1..64,
 * maxBatchBytes in 1024..65536; missing or invalid fields are always Unsupported.
 */
import { SessionEventsCapability, SessionEventsFeature } from './ClientSessionStream';
import { SessionListResult } from './Protocol';

export interface P2SessionListCursor {
  /** 'absent' | 'unsupported' | 'supported' */
  state: string;
  eventEpoch?: string;
  streamRevision?: number;
  capability?: SessionEventsCapability;
}

interface CapabilityFieldsView {
  v?: Object;
  maxBatchEvents?: Object;
  maxBatchBytes?: Object;
}

/** Connection capability tri-state used as a plain string to stay ArkTS-friendly. */
export class P2CapabilityState {
  static readonly UNKNOWN: string = 'unknown';
  static readonly UNSUPPORTED: string = 'unsupported';
  static readonly SUPPORTED: string = 'supported';
}

export function parseSessionListEventCursor(result: SessionListResult): P2SessionListCursor {
  const hasEpoch: boolean = result.eventEpoch !== undefined;
  const hasRevision: boolean = result.streamRevision !== undefined;
  const hasCapability: boolean = result.sessionEvents !== undefined;
  if (!hasEpoch && !hasRevision && !hasCapability) {
    return { state: 'absent' };
  }
  if (!hasEpoch || !hasRevision || !hasCapability) {
    return { state: 'unsupported' };
  }
  const epochRaw: Object = result.eventEpoch as Object;
  if (typeof epochRaw !== 'string' || epochRaw.length === 0) {
    return { state: 'unsupported' };
  }
  const revisionRaw: Object = result.streamRevision as Object;
  if (typeof revisionRaw !== 'number' || !Number.isSafeInteger(revisionRaw) || revisionRaw < -1) {
    return { state: 'unsupported' };
  }
  const capsRaw: Object = result.sessionEvents as Object;
  if (capsRaw === null || capsRaw === undefined || typeof capsRaw !== 'object' || Array.isArray(capsRaw)) {
    return { state: 'unsupported' };
  }
  const caps: CapabilityFieldsView = capsRaw as CapabilityFieldsView;
  const vRaw: Object | undefined = caps.v;
  const eventsRaw: Object | undefined = caps.maxBatchEvents;
  const bytesRaw: Object | undefined = caps.maxBatchBytes;
  if (typeof vRaw !== 'number' || vRaw !== SessionEventsFeature.SUPPORTED_VERSION) {
    return { state: 'unsupported' };
  }
  if (typeof eventsRaw !== 'number' || !Number.isSafeInteger(eventsRaw)
    || eventsRaw < 1 || eventsRaw > SessionEventsFeature.MAX_BATCH_EVENTS) {
    return { state: 'unsupported' };
  }
  if (typeof bytesRaw !== 'number' || !Number.isSafeInteger(bytesRaw)
    || bytesRaw < 1024 || bytesRaw > SessionEventsFeature.MAX_BATCH_BYTES) {
    return { state: 'unsupported' };
  }
  const capability: SessionEventsCapability = {
    v: vRaw,
    maxBatchEvents: eventsRaw,
    maxBatchBytes: bytesRaw
  };
  return {
    state: 'supported',
    eventEpoch: epochRaw,
    streamRevision: revisionRaw,
    capability: capability
  };
}
