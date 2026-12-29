/**
 * P2 session-event inner codec (frozen wire shapes; additive, default OFF):
 *  - outbound: session.subscribe / session.event.ack / session.unsubscribe (minimal fields, fixed key order);
 *  - inbound : session.subscribed / session.events / session.event.acked / session.unsubscribed /
 *              session.events.gap (alias session.gap) / session.events.error (alias session.error).
 * Unknown extra fields are ignored on input (forward compatible); required fields are strict.
 * Errors: AppError('schema_invalid', detail) for shape errors; AppError('limit_exceeded', limit) when an
 * inbound batch exceeds the effective per-connection limit (mapped to gap(overflow) by the coordinator).
 */
import { AppError } from '../common/Errors';
import {
  Scope,
  SessionEvent,
  SessionInnerMessage,
  SessionSummary,
  Since
} from './ClientSessionStream';

const MAX_SAFE_INTEGER: number = 9007199254740991;
const MIN_SAFE_INTEGER: number = -9007199254740991;
const LEGACY_KINDS: string[] = ['req', 'res', 'evt'];
const WORKSPACE_SCOPES: string[] = ['all', 'phone', 'pc'];
const ARCHIVED_SCOPES: string[] = ['all', 'active', 'archived'];
const EVENT_TYPES: string[] = ['session.upsert', 'session.delete'];
const UNSUBSCRIBE_STATUSES: string[] = ['unsubscribed', 'no_subscription', 'revoked'];
const OUTBOUND_TYPES: string[] = ['session.subscribe', 'session.event.ack', 'session.unsubscribe'];

interface P2Discriminator {
  kind?: Object;
  t?: Object;
}

interface P2LimitsView {
  maxBatch?: Object;
  maxBytes?: Object;
  maxUnacked?: Object;
  leaseSec?: Object;
}

interface P2WatermarkView {
  streamRevision?: Object;
}

/** UTF-8 byte length of a JS string (surrogate pairs count as 4 bytes). */
function utf8Length(text: string): number {
  let bytes: number = 0;
  for (let i = 0; i < text.length; i++) {
    const c: number = text.charCodeAt(i);
    if (c < 0x80) {
      bytes += 1;
    } else if (c < 0x800) {
      bytes += 2;
    } else if (c >= 0xd800 && c <= 0xdbff) {
      bytes += 4;
      i += 1;
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

function requireOnlyAllowedKeys(obj: Object, allowed: string[], path: string): void {
  const keys: string[] = Object.keys(obj);
  for (let i = 0; i < keys.length; i++) {
    if (allowed.indexOf(keys[i]) < 0) {
      throw new AppError('schema_invalid', path + '.unexpected_key');
    }
  }
}

function requireText(value: Object | undefined, path: string): string {
  if (typeof value !== 'string' || value.length === 0) {
    throw new AppError('schema_invalid', path);
  }
  return value;
}

function optionalText(value: Object | undefined, path: string): string | null {
  if (value === undefined || value === null) {
    return null;
  }
  if (typeof value !== 'string') {
    throw new AppError('schema_invalid', path);
  }
  return value;
}

function optionalIdText(value: Object | undefined, path: string): string | null {
  if (value === undefined || value === null) {
    return null;
  }
  if (typeof value !== 'string' || value.length === 0) {
    throw new AppError('schema_invalid', path);
  }
  return value;
}

function requireIntRange(value: Object | undefined, path: string, min: number, max: number): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < min || value > max) {
    throw new AppError('schema_invalid', path);
  }
  return value;
}

function optionalBool(value: Object | undefined, path: string): void {
  if (value !== undefined && value !== null && typeof value !== 'boolean') {
    throw new AppError('schema_invalid', path);
  }
}

function optionalSafeInt(value: Object | undefined, path: string, min: number, max: number): number | null {
  if (value === undefined || value === null) {
    return null;
  }
  return requireIntRange(value, path, min, max);
}

export class P2InnerCodec {
  static readonly MAX_BATCH_EVENTS: number = 64;
  static readonly MAX_BATCH_BYTES: number = 65536;
  static readonly MAX_RETRY_AFTER_MS: number = 86400000;
  static readonly MIN_BATCH_BYTES: number = 1024;

  /** 'legacy' | 'p2'; both discriminator families or neither -> schema_invalid. */
  static classify(inner: Object): string {
    if (inner === null || inner === undefined || typeof inner !== 'object' || Array.isArray(inner)) {
      throw new AppError('schema_invalid', 'inner');
    }
    const rec: P2Discriminator = inner as P2Discriminator;
    const kind: Object | undefined = rec.kind;
    const t: Object | undefined = rec.t;
    const legacyKind: boolean = typeof kind === 'string' && LEGACY_KINDS.indexOf(kind) >= 0;
    const p2: boolean = typeof t === 'string';
    if (legacyKind && p2) {
      throw new AppError('schema_invalid', 'both_kind_and_t');
    }
    if (legacyKind) {
      return 'legacy';
    }
    if (p2) {
      return 'p2';
    }
    throw new AppError('schema_invalid', 'missing_discriminator');
  }

  /** True for the three outbound-family types a dual-codec channel may receive from its peer. */
  static isOutboundType(type: string): boolean {
    return OUTBOUND_TYPES.indexOf(type) >= 0;
  }

  /**
   * Validate a raw outbound message and normalize it to the minimal frozen shape (fixed field order).
   * Extra fields (requestId / maxBatch / ackMode / eventEpoch / eventIds / subscriptionId on unsubscribe)
   * are rejected. The outbound path never includes a legacy inner field.
   */
  static validateOutbound(inner: SessionInnerMessage): SessionInnerMessage {
    if (inner === null || inner === undefined || typeof inner !== 'object' || Array.isArray(inner)) {
      throw new AppError('schema_invalid', 'inner');
    }
    if (inner.v !== 1) {
      throw new AppError('schema_invalid', 'v');
    }
    if (typeof inner.t !== 'string' || inner.t.length === 0) {
      throw new AppError('schema_invalid', 't');
    }
    const type: string = inner.t;
    if (type === 'session.subscribe') {
      requireOnlyAllowedKeys(inner, ['v', 't', 'scope', 'since'], 'subscribe');
      const scope: Scope | undefined = inner.scope;
      if (scope === undefined || scope === null || typeof scope !== 'object' || Array.isArray(scope)) {
        throw new AppError('schema_invalid', 'scope');
      }
      requireOnlyAllowedKeys(scope, ['workspaceScope', 'archived', 'workspaceId'], 'scope');
      if (typeof scope.workspaceScope !== 'string' || WORKSPACE_SCOPES.indexOf(scope.workspaceScope) < 0) {
        throw new AppError('schema_invalid', 'scope.workspaceScope');
      }
      if (typeof scope.archived !== 'string' || ARCHIVED_SCOPES.indexOf(scope.archived) < 0) {
        throw new AppError('schema_invalid', 'scope.archived');
      }
      const outScope: Scope = { workspaceScope: scope.workspaceScope, archived: scope.archived };
      if (scope.workspaceId !== undefined) {
        if (typeof scope.workspaceId !== 'string' || scope.workspaceId.length === 0) {
          throw new AppError('schema_invalid', 'scope.workspaceId');
        }
        outScope.workspaceId = scope.workspaceId;
      }
      const out: SessionInnerMessage = { v: 1, t: 'session.subscribe', scope: outScope };
      const sinceRaw: Since | undefined = inner.since;
      if (sinceRaw !== undefined && sinceRaw !== null) {
        if (typeof sinceRaw !== 'object' || Array.isArray(sinceRaw)) {
          throw new AppError('schema_invalid', 'since');
        }
        requireOnlyAllowedKeys(sinceRaw, ['eventEpoch', 'streamRevision'], 'since');
        if (typeof sinceRaw.eventEpoch !== 'string' || sinceRaw.eventEpoch.length === 0) {
          throw new AppError('schema_invalid', 'since.eventEpoch');
        }
        const revision: number = requireIntRange(sinceRaw.streamRevision, 'since.streamRevision', -1, MAX_SAFE_INTEGER);
        out.since = { eventEpoch: sinceRaw.eventEpoch, streamRevision: revision };
      }
      return out;
    }
    if (type === 'session.event.ack') {
      requireOnlyAllowedKeys(inner, ['v', 't', 'subscriptionId', 'throughStreamRevision'], 'ack');
      const subId: string = requireText(inner.subscriptionId, 'subscriptionId');
      const through: number = requireIntRange(inner.throughStreamRevision, 'throughStreamRevision', 0, MAX_SAFE_INTEGER);
      return { v: 1, t: 'session.event.ack', subscriptionId: subId, throughStreamRevision: through };
    }
    if (type === 'session.unsubscribe') {
      requireOnlyAllowedKeys(inner, ['v', 't'], 'unsubscribe');
      return { v: 1, t: 'session.unsubscribe' };
    }
    throw new AppError('schema_invalid', 'unknown_outbound_t');
  }

  /**
   * Strict inbound decode with effective per-connection batch limits.
   * Structural errors throw schema_invalid; batch overflow throws limit_exceeded (not applied, not acked).
   * Returns the validated message unchanged (extra unknown fields are tolerated).
   */
  static validateInbound(inner: Object, effMaxBatchEvents: number, effMaxBatchBytes: number): SessionInnerMessage {
    if (!Number.isSafeInteger(effMaxBatchEvents) || effMaxBatchEvents < 1
      || effMaxBatchEvents > P2InnerCodec.MAX_BATCH_EVENTS) {
      throw new AppError('schema_invalid', 'eff_max_batch_events');
    }
    if (!Number.isSafeInteger(effMaxBatchBytes) || effMaxBatchBytes < P2InnerCodec.MIN_BATCH_BYTES
      || effMaxBatchBytes > P2InnerCodec.MAX_BATCH_BYTES) {
      throw new AppError('schema_invalid', 'eff_max_batch_bytes');
    }
    if (inner === null || inner === undefined || typeof inner !== 'object' || Array.isArray(inner)) {
      throw new AppError('schema_invalid', 'inner');
    }
    const msg: SessionInnerMessage = inner as SessionInnerMessage;
    if (msg.v !== 1) {
      throw new AppError('schema_invalid', 'v');
    }
    if (typeof msg.t !== 'string' || msg.t.length === 0) {
      throw new AppError('schema_invalid', 't');
    }
    const type: string = msg.t;
    if (type === 'session.subscribed') {
      P2InnerCodec.validateSubscribed(msg);
      return msg;
    }
    if (type === 'session.events') {
      P2InnerCodec.validateEvents(msg, inner, effMaxBatchEvents, effMaxBatchBytes);
      return msg;
    }
    if (type === 'session.event.acked') {
      requireText(msg.status, 'status');
      return msg;
    }
    if (type === 'session.unsubscribed') {
      const status: string = requireText(msg.status, 'status');
      if (UNSUBSCRIBE_STATUSES.indexOf(status) < 0) {
        throw new AppError('schema_invalid', 'status_enum');
      }
      return msg;
    }
    if (type === 'session.events.gap' || type === 'session.gap') {
      requireText(msg.reason, 'reason');
      optionalText(msg.eventEpoch, 'eventEpoch');
      return msg;
    }
    if (type === 'session.events.error' || type === 'session.error') {
      requireText(msg.code, 'code');
      const retryRaw: Object | undefined = msg.retryAfterMs as Object | undefined;
      if (retryRaw !== undefined && retryRaw !== null) {
        if (typeof retryRaw !== 'number' || !Number.isSafeInteger(retryRaw)) {
          throw new AppError('schema_invalid', 'retryAfterMs_type');
        }
        // Out-of-range values are treated as absent (retryAfterMs is a tolerance field).
      }
      return msg;
    }
    if (type === 'session.subscribe' || type === 'session.event.ack' || type === 'session.unsubscribe') {
      P2InnerCodec.validateOutbound(msg);
      return msg;
    }
    throw new AppError('schema_invalid', 'unknown_inner_t');
  }

  private static validateSubscribed(msg: SessionInnerMessage): void {
    requireText(msg.subscriptionId, 'subscriptionId');
    requireText(msg.eventEpoch, 'eventEpoch');
    const revision: number = requireIntRange(msg.streamRevision, 'streamRevision', -1, MAX_SAFE_INTEGER);
    if (!Array.isArray(msg.replay)) {
      throw new AppError('schema_invalid', 'replay');
    }
    const replay: Object[] = msg.replay as Object[];
    for (let i = 0; i < replay.length; i++) {
      P2InnerCodec.parseEvent(replay[i], 'replay[' + i + ']');
    }
    optionalBool(msg.replayPending, 'replayPending');
    if (msg.scope !== undefined && msg.scope !== null
      && (typeof msg.scope !== 'object' || Array.isArray(msg.scope))) {
      throw new AppError('schema_invalid', 'scope_type');
    }
    if (msg.watermark !== undefined && msg.watermark !== null) {
      if (typeof msg.watermark !== 'object' || Array.isArray(msg.watermark)) {
        throw new AppError('schema_invalid', 'watermark_type');
      }
      const w: P2WatermarkView = msg.watermark as P2WatermarkView;
      const wr: number = requireIntRange(w.streamRevision, 'watermark.streamRevision', MIN_SAFE_INTEGER, MAX_SAFE_INTEGER);
      if (wr !== revision) {
        throw new AppError('schema_invalid', 'watermark_mismatch');
      }
    }
    if (msg.limits !== undefined && msg.limits !== null) {
      if (typeof msg.limits !== 'object' || Array.isArray(msg.limits)) {
        throw new AppError('schema_invalid', 'limits_type');
      }
      const l: P2LimitsView = msg.limits as P2LimitsView;
      optionalSafeInt(l.maxBatch, 'limits.maxBatch', 0, MAX_SAFE_INTEGER);
      optionalSafeInt(l.maxBytes, 'limits.maxBytes', 0, MAX_SAFE_INTEGER);
      optionalSafeInt(l.maxUnacked, 'limits.maxUnacked', 0, MAX_SAFE_INTEGER);
      optionalSafeInt(l.leaseSec, 'limits.leaseSec', 0, MAX_SAFE_INTEGER);
    }
  }

  private static validateEvents(msg: SessionInnerMessage, rawInner: Object,
    effMaxBatchEvents: number, effMaxBatchBytes: number): void {
    requireText(msg.subscriptionId, 'subscriptionId');
    requireText(msg.eventEpoch, 'eventEpoch');
    const deliveryId: string | null = optionalIdText(msg.deliveryId, 'deliveryId');
    const batchId: string | null = optionalIdText(msg.batchId, 'batchId');
    if (deliveryId === null && batchId === null) {
      throw new AppError('schema_invalid', 'missing_deliveryId');
    }
    if (deliveryId !== null && batchId !== null && deliveryId !== batchId) {
      throw new AppError('schema_invalid', 'deliveryId_batchId_mismatch');
    }
    optionalBool(msg.ackRequired, 'ackRequired');
    if (!Array.isArray(msg.events)) {
      throw new AppError('schema_invalid', 'events');
    }
    const events: Object[] = msg.events as Object[];
    if (events.length > effMaxBatchEvents) {
      throw new AppError('limit_exceeded', 'max_batch_events');
    }
    if (utf8Length(JSON.stringify(rawInner)) > effMaxBatchBytes) {
      throw new AppError('limit_exceeded', 'max_batch_bytes');
    }
    for (let i = 0; i < events.length; i++) {
      P2InnerCodec.parseEvent(events[i], 'events[' + i + ']');
    }
  }

  /** Strict session event element (session.upsert carries the full summary; session.delete has no session). */
  static parseEvent(raw: Object, path: string): void {
    if (raw === null || raw === undefined || typeof raw !== 'object' || Array.isArray(raw)) {
      throw new AppError('schema_invalid', path);
    }
    const e: SessionEvent = raw as SessionEvent;
    if (e.v !== 1) {
      throw new AppError('schema_invalid', path + '.v');
    }
    if (typeof e.eventId !== 'string' || e.eventId.length === 0) {
      throw new AppError('schema_invalid', path + '.eventId');
    }
    if (typeof e.eventEpoch !== 'string' || e.eventEpoch.length === 0) {
      throw new AppError('schema_invalid', path + '.eventEpoch');
    }
    requireIntRange(e.streamRevision, path + '.streamRevision', 0, MAX_SAFE_INTEGER);
    requireIntRange(e.sessionRevision, path + '.sessionRevision', 0, MAX_SAFE_INTEGER);
    if (typeof e.sessionId !== 'string' || e.sessionId.length === 0) {
      throw new AppError('schema_invalid', path + '.sessionId');
    }
    if (typeof e.type !== 'string' || EVENT_TYPES.indexOf(e.type) < 0) {
      throw new AppError('schema_invalid', path + '.type');
    }
    if (e.type === 'session.upsert') {
      const s: SessionSummary | undefined = e.session;
      if (s === undefined || s === null || typeof s !== 'object' || Array.isArray(s)) {
        throw new AppError('schema_invalid', path + '.session');
      }
      if (typeof s.sessionId !== 'string' || s.sessionId.length === 0) {
        throw new AppError('schema_invalid', path + '.session.sessionId');
      }
      if (s.sessionId !== e.sessionId) {
        throw new AppError('schema_invalid', path + '.session.sessionId');
      }
      requireIntRange(s.updatedAt, path + '.session.updatedAt', 0, MAX_SAFE_INTEGER);
      optionalText(s.title, path + '.session.title');
      optionalBool(s.running, path + '.session.running');
      optionalBool(s.agentAvailable, path + '.session.agentAvailable');
      optionalBool(s.archived, path + '.session.archived');
      optionalText(s.workspaceId, path + '.session.workspaceId');
      optionalText(s.workspaceTitle, path + '.session.workspaceTitle');
      optionalText(s.workspacePath, path + '.session.workspacePath');
    }
  }
}
