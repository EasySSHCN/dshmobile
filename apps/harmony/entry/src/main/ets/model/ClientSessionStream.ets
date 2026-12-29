// P2 0.4.0 Harmony ClientSessionStream (ArkTS) — port of tmp/p2-realtime-20261225/clients-shared
// (client-core.ts + real-protocol-client.ts) + harmony-client interface sketch into the product entry.
// Default OFF via SessionEventsFeature. Semantics: full authorized delivery; global streamRevision
// is the only replay/ack cursor; scope is a local filter only; client ack advances replay/GC; bridge ack
// is transport-only; epoch/gap require explicit snapshot+resubscribe; revoke hard-clears but keeps local UI.
// Host-compiled as TypeScript in test/run-client-session-stream-tests.mjs; ArkTS/hvigor compile NOT_RUN.

export interface Scope { workspaceScope: string; archived: string; workspaceId?: string }

export interface Since { eventEpoch: string; streamRevision: number }

export interface SessionSummary {
  sessionId: string;
  updatedAt: number;
  title?: string;
  running?: boolean;
  agentAvailable?: boolean;
  archived?: boolean;
  workspaceId?: string;
  workspaceTitle?: string;
  workspacePath?: string;
}

export interface SessionEvent {
  v: number;
  eventId: string;
  eventEpoch: string;
  streamRevision: number;
  sessionRevision: number;
  sessionId: string;
  type: string;
  session?: SessionSummary;
}

export interface LocalUiState {
  pinned?: boolean;
  manualOrder?: number;
  unread?: number;
  expanded?: boolean;
}

export interface Watermark { streamRevision: number }

export interface SubscribedLimits { maxBatch?: number; maxBytes?: number; maxUnacked?: number; leaseSec?: number }

export interface SubscribedMessage {
  v: number;
  t: string;
  subscriptionId: string;
  eventEpoch: string;
  scope?: Scope;
  /** Contract-draft compatibility only; when both present MUST equal streamRevision. */
  watermark?: Watermark;
  /** Canonical local wire : top-level streamRevision; replay is [] and events follow via session.events. */
  streamRevision?: number;
  replay?: SessionEvent[];
  replayPending?: boolean;
  limits?: SubscribedLimits;
}

export interface SessionEventsFrame {
  v: number;
  t: string;
  subscriptionId: string;
  eventEpoch: string;
  /** canonical wire field */
  deliveryId?: string;
  /** optional 0.4.x legacy alias; both present MUST be equal */
  batchId?: string;
  ackRequired?: boolean;
  events?: SessionEvent[];
}

export interface SubscribeRequest {
  v: number;
  t: string;
  requestId: string;
  scope: Scope;
  since: Since | null;
  maxBatch: number;
  ackMode: string;
}

export interface UnsubscribeRequest { v: number; t: string; requestId: string; subscriptionId: string }

export interface E2eeOuterFrame {
  v: number;
  t: string;
  to: string;
  seq: number;
  kid: string;
  n: string;
  ct: string;
}

/** Decrypted inner wire message (P2 session events methods + replies). */
export interface SessionInnerMessage {
  v: number;
  t: string;
  requestId?: string;
  subscriptionId?: string;
  eventEpoch?: string;
  scope?: Scope;
  since?: Since;
  streamRevision?: number;
  watermark?: Watermark;
  replay?: SessionEvent[];
  replayPending?: boolean;
  limits?: SubscribedLimits;
  deliveryId?: string;
  batchId?: string;
  ackRequired?: boolean;
  events?: SessionEvent[];
  throughStreamRevision?: number;
  status?: string;
  code?: string;
  reason?: string;
  retryAfterMs?: number;
}

/** Real E2EE channel port: outer {v:1,t:'e2e',to,seq,kid,n,ct}; open() returns null on tamper/wrong target/key/replay. */
export interface E2eeChannelPort {
  seal(to: string, inner: SessionInnerMessage): E2eeOuterFrame;
  open(frame: E2eeOuterFrame, expectedTo: string): SessionInnerMessage | null;
}

/**
 * Async P2 event transport used by the coordinator (Harmony crypto primitives are async, so sealing a
 * P2 inner returns a Promise of the outer envelope; sendOuterFrame serializes and sends over the active
 * transport). Implemented by SessionService; only non-null while a P2 dual-codec connection is active.
 */
export interface SessionEventsTransport {
  sealSessionInner(inner: SessionInnerMessage): Promise<E2eeOuterFrame | null>;
  sendOuterFrame(frame: E2eeOuterFrame): boolean;
  isReady(): boolean;
}

export interface ClientView {
  status: string;
  eventEpoch: string;
  streamRevision: number;
  ackedThrough: number;
  pendingAckThrough: number;
  subscriptionId: string | null;
  scope: Scope;
  needsSnapshot: boolean;
  replayPending: boolean;
  gapReason: string | null;
  revoked: boolean;
  fallbackPolling: boolean;
  eventStreamSupported: boolean;
  transportMode: string;
  reconnectAttempt: number;
  leaseUntilMs: number;
  sessions: SessionSummary[];
  localUi: Map<string, LocalUiState>;
  seenEventIds: number;
  lastError: string | null;
}

export interface BatchResult {
  status: string;
  applied?: number;
  duplicates?: number;
  staleSession?: number;
  throughStreamRevision?: number;
  reason?: string;
  expected?: number;
  got?: number;
  batchApplied?: boolean;
  needSnapshot?: boolean;
  eventEpoch?: string;
}

export interface SubscribedOutcome {
  status: string;
  replayed?: number;
  replayExpected?: boolean;
  replayPending?: boolean;
  eventEpoch?: string;
  reason?: string;
  needSnapshot?: boolean;
}

export interface AckOutcome { status: string; throughStreamRevision?: number; needSnapshot?: boolean }

export interface ActionHint {
  action: string;
  reason?: string;
  delayMs?: number;
  since?: Since;
  snapshotRequired?: boolean;
  throughStreamRevision?: number;
}

export interface RealReceiveResult {
  kind: string; // subscribed | events | gap | ack | error | invalid | unsubscribed
  /** session.unsubscribed status (unsubscribed | no_subscription | revoked). */
  status?: string;
  replayed?: number;
  replayExpected?: boolean;
  replayPending?: boolean;
  result?: BatchResult;
  eventsStatus?: string;
  applied?: number;
  batchApplied?: boolean;
  needSnapshot?: boolean;
  reason?: string;
  ackStatus?: string;
  throughStreamRevision?: number;
  code?: string;
  action?: ActionHint;
  detail?: string;
}

export interface BridgeAckOutcome {
  status: string;
  clientAckAdvanced: boolean;
  ackedThrough: number;
  pendingAckThrough: number;
  deliveryId: string;
}

export interface SessionEventsCapability { v: number; maxBatchEvents: number; maxBatchBytes: number }

export interface QueuePushResult { ok: boolean; reason?: string; size: number; dropped: number }

export interface StreamConfigOptions {
  scope?: Scope;
  maxBatch?: number;
  /** Effective plaintext-JSON byte cap for one session.events frame (capability-clamped; default 65536). */
  maxBatchBytes?: number;
  maxUnacked?: number;
  dedupeWindow?: number;
  leaseMs?: number;
  ackTimeoutMs?: number;
  backoffBaseMs?: number;
  backoffMaxMs?: number;
  backoffJitter?: number;
  pollIntervalMs?: number;
  random?: () => number;
}

function isRecord(v: Object | null | undefined): boolean {
  return v !== undefined && v !== null && typeof v === 'object';
}

function isNonNegInt(v: number | undefined): boolean {
  return v !== undefined && typeof v === 'number' && Number.isSafeInteger(v) && v >= 0;
}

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

const ACK_STATUSES: string[] = [
  'acked', 'duplicate_ack', 'invalid_ack', 'invalid_argument',
  'invalid_subscription', 'revoked', 'epoch_mismatch'
];
const UNSUBSCRIBE_STATUSES: string[] = ['unsubscribed', 'no_subscription', 'revoked'];
const MAX_RETRY_AFTER_MS: number = 86400000;

function copyScope(s: Scope): Scope {
  const out: Scope = { workspaceScope: s.workspaceScope, archived: s.archived };
  if (s.workspaceId !== undefined) out.workspaceId = s.workspaceId;
  return out;
}

function safeSession(s: SessionSummary | null | undefined): boolean {
  if (s === undefined || s === null) return false;
  if (typeof s.sessionId !== 'string' || s.sessionId.length === 0 || typeof s.updatedAt !== 'number'
    || !Number.isSafeInteger(s.updatedAt) || s.updatedAt < 0) return false;
  return true;
}

function validEventShape(e: SessionEvent | null | undefined): boolean {
  if (e === undefined || e === null) return false;
  if (typeof e.eventId !== 'string' || e.eventId.length === 0) return false;
  if (typeof e.eventEpoch !== 'string' || e.eventEpoch.length === 0) return false;
  if (typeof e.sessionId !== 'string' || e.sessionId.length === 0) return false;
  if (typeof e.v !== 'number' || e.v !== 1) return false;
  if (!isNonNegInt(e.streamRevision) || !isNonNegInt(e.sessionRevision)) return false;
  if (e.type === 'session.delete') return true;
  if (e.type !== 'session.upsert') return false;
  const session: SessionSummary | undefined = e.session;
  if (session === undefined || !safeSession(session)) return false;
  return session.sessionId === e.sessionId;
}

/** Explicit shallow copy of the SessionSummary contract fields (ArkTS: no object spread). */
function copySessionSummary(s: SessionSummary): SessionSummary {
  const out: SessionSummary = {
    sessionId: s.sessionId,
    updatedAt: s.updatedAt,
    title: s.title,
    running: s.running,
    agentAvailable: s.agentAvailable,
    archived: s.archived,
    workspaceId: s.workspaceId,
    workspaceTitle: s.workspaceTitle,
    workspacePath: s.workspacePath
  };
  return out;
}

/** Explicit shallow copy of the LocalUiState contract fields (ArkTS: no object spread). */
function copyLocalUiState(s: LocalUiState): LocalUiState {
  const out: LocalUiState = {
    pinned: s.pinned,
    manualOrder: s.manualOrder,
    unread: s.unread,
    expanded: s.expanded
  };
  return out;
}

export class ClientSessionStream {
  readonly deviceId: string;
  readonly target: string;
  readonly scope: Scope = { workspaceScope: 'all', archived: 'all' };
  readonly maxBatch: number = 64;
  readonly maxBatchBytes: number = 65536;
  readonly maxUnacked: number = 128;
  readonly dedupeWindow: number = 1024;
  readonly leaseMs: number = 120000;
  readonly ackTimeoutMs: number = 30000;
  readonly backoffBaseMs: number = 1000;
  readonly backoffMaxMs: number = 60000;
  readonly backoffJitter: number = 0.2;
  readonly pollIntervalMs: number = 15000;
  private readonly random: () => number = (): number => Math.random();

  private currentScope: Scope = { workspaceScope: 'all', archived: 'all' };
  private status: string = 'idle';
  private epoch: string = '';
  private streamRevision: number = -1;
  private ackedThrough: number = -1;
  private pendingAckThrough: number = -1;
  private subscriptionId: string | null = null;
  private serverWatermark: number = -1;
  private needsSnapshot: boolean = false;
  private replayPending: boolean = false;
  private gapReason: string | null = null;
  private revoked: boolean = false;
  private fallbackPolling: boolean = false;
  private eventStreamSupported: boolean = true;
  private transportMode: string = 'relay';
  private reconnectAttempt: number = 0;
  private subscribeAttempt: number = 0;
  private subscribeInFlight: boolean = false;
  private leaseUntilMs: number = 0;
  private lastAckSentAt: number = 0;
  private lastEventAt: number = 0;
  private ackTimedOut: boolean = false;
  private ackInFlightThrough: number | null = null;
  private ackInFlightRequestId: string | null = null;
  private nextPollAtMs: number = 0;
  private lastError: string | null = null;
  private lastDeliveryId: string | null = null;
  /** Events actually applied by the most recent receiveInner/onEvents call (never stale/duplicate). */
  private lastAppliedEvents: SessionEvent[] = [];

  private readonly sessions: Map<string, SessionSummary> = new Map<string, SessionSummary>();
  private readonly sessionRevisions: Map<string, number> = new Map<string, number>();
  private readonly seenSet: Set<string> = new Set<string>();
  private readonly seenOrder: string[] = [];
  private readonly localUi: Map<string, LocalUiState> = new Map<string, LocalUiState>();

  constructor(deviceId: string, options: StreamConfigOptions = {}) {
    this.deviceId = deviceId;
    this.target = `d:${deviceId}`;
    if (options.scope !== undefined) this.scope = copyScope(options.scope);
    if (options.maxBatch !== undefined) this.maxBatch = options.maxBatch;
    if (options.maxBatchBytes !== undefined) this.maxBatchBytes = options.maxBatchBytes;
    if (options.maxUnacked !== undefined) this.maxUnacked = options.maxUnacked;
    if (options.dedupeWindow !== undefined) this.dedupeWindow = options.dedupeWindow;
    if (options.leaseMs !== undefined) this.leaseMs = options.leaseMs;
    if (options.ackTimeoutMs !== undefined) this.ackTimeoutMs = options.ackTimeoutMs;
    if (options.backoffBaseMs !== undefined) this.backoffBaseMs = options.backoffBaseMs;
    if (options.backoffMaxMs !== undefined) this.backoffMaxMs = options.backoffMaxMs;
    if (options.backoffJitter !== undefined) this.backoffJitter = options.backoffJitter;
    if (options.pollIntervalMs !== undefined) this.pollIntervalMs = options.pollIntervalMs;
    if (options.random !== undefined) this.random = options.random;
    this.currentScope = copyScope(this.scope);
  }

  private addSeen(id: string): void {
    if (this.seenSet.has(id)) return;
    this.seenSet.add(id);
    this.seenOrder.push(id);
    while (this.seenOrder.length > this.dedupeWindow) {
      const oldId: string | undefined = this.seenOrder.shift();
      if (oldId !== undefined) this.seenSet.delete(oldId);
    }
  }

  private renewLease(now: number): void {
    if (this.subscriptionId !== null) this.leaseUntilMs = now + this.leaseMs;
  }

  private since(): Since | undefined {
    if (this.epoch.length === 0) return undefined;
    return { eventEpoch: this.epoch, streamRevision: this.streamRevision };
  }

  private enterGap(reason: string, needSnapshot: boolean): void {
    this.gapReason = reason;
    this.needsSnapshot = needSnapshot;
    this.replayPending = false;
    this.subscriptionId = null;
    this.leaseUntilMs = 0;
    this.subscribeInFlight = false;
    this.ackInFlightThrough = null;
    this.ackInFlightRequestId = null;
    this.status = this.fallbackPolling ? 'polling_fallback' : 'recovering';
  }

  private clearSubscription(): void {
    this.subscriptionId = null;
    this.leaseUntilMs = 0;
    this.subscribeInFlight = false;
    this.ackInFlightThrough = null;
    this.ackInFlightRequestId = null;
  }

  /** Explicit snapshot after session.list(opt-in cursor). Epoch change resets epoch-scoped state; local UI kept. */
  applySnapshot(epoch: string, streamRevision: number, rows: SessionSummary[], force: boolean = false): string {
    if (this.revoked) return 'revoked';
    if (typeof epoch !== 'string' || epoch.length === 0 || !Number.isSafeInteger(streamRevision) || streamRevision < -1) {
      return 'invalid_argument';
    }
    if (this.epoch === epoch && streamRevision < this.streamRevision && !force) return 'stale_snapshot';
    this.epoch = epoch;
    this.streamRevision = streamRevision;
    this.ackedThrough = streamRevision;
    this.pendingAckThrough = streamRevision;
    this.serverWatermark = streamRevision;
    this.sessions.clear();
    for (const row of rows) {
      if (safeSession(row)) this.sessions.set(row.sessionId, copySessionSummary(row));
    }
    this.sessionRevisions.clear();
    this.seenSet.clear();
    this.seenOrder.length = 0;
    this.clearSubscription();
    this.subscribeAttempt = 0;
    this.reconnectAttempt = 0;
    this.needsSnapshot = false;
    this.replayPending = false;
    this.gapReason = null;
    this.lastError = null;
    this.ackTimedOut = false;
    this.lastEventAt = 0;
    this.lastAckSentAt = 0;
    this.status = this.fallbackPolling ? 'polling_fallback' : 'snapshot_ready';
    return 'snapshot_applied';
  }

  /** scope is a client-side UI filter only; no cursor/subscription reset. */
  setScopeFilter(scope: Scope): boolean {
    this.currentScope = copyScope(scope);
    return true;
  }

  getVisibleSessions(scope: Scope = this.currentScope): SessionSummary[] {
    const out: SessionSummary[] = [];
    this.sessions.forEach((s: SessionSummary) => {
      if (scope.archived === 'active' && s.archived === true) return;
      if (scope.archived === 'archived' && s.archived !== true) return;
      if (scope.workspaceId !== undefined && s.workspaceId !== scope.workspaceId) return;
      if (scope.workspaceId === undefined && scope.workspaceScope === 'phone' && s.workspaceId !== 'phone') return;
      if (scope.workspaceId === undefined && scope.workspaceScope === 'pc' && s.workspaceId === 'phone') return;
      out.push(s);
    });
    return out;
  }

  setLocalUi(sessionId: string, state: LocalUiState): void {
    const cur: LocalUiState = this.localUi.get(sessionId) ?? {};
    const next: LocalUiState = {
      pinned: state.pinned !== undefined ? state.pinned : cur.pinned,
      manualOrder: state.manualOrder !== undefined ? state.manualOrder : cur.manualOrder,
      unread: state.unread !== undefined ? state.unread : cur.unread,
      expanded: state.expanded !== undefined ? state.expanded : cur.expanded,
    };
    this.localUi.set(sessionId, next);
  }

  /** Single active subscription; refuses while needsSnapshot, polling fallback, active, or in-flight. */
  buildSubscribeRequest(requestId: string): SubscribeRequest | null {
    if (typeof requestId !== 'string' || requestId.length === 0) return null;
    if (this.revoked || this.fallbackPolling || !this.eventStreamSupported) return null;
    if (this.needsSnapshot || this.status === 'auth_blocked' || this.status === 'idle' || this.status === 'polling_fallback') {
      return null;
    }
    if (this.subscriptionId !== null || this.subscribeInFlight) return null;
    if (this.epoch.length === 0 || this.streamRevision < -1) return null;
    this.subscribeInFlight = true;
    this.subscribeAttempt += 1;
    this.status = 'subscribing';
    const since: Since | undefined = this.since();
    return {
      v: 1, t: 'session.subscribe', requestId: requestId, scope: copyScope(this.currentScope),
      since: since === undefined ? null : since, maxBatch: this.maxBatch, ackMode: 'batch',
    };
  }

  buildUnsubscribeRequest(requestId: string): UnsubscribeRequest | null {
    if (this.revoked || this.subscriptionId === null || typeof requestId !== 'string' || requestId.length === 0) return null;
    return { v: 1, t: 'session.unsubscribe', requestId: requestId, subscriptionId: this.subscriptionId };
  }

  onUnsubscribed(): ActionHint {
    this.clearSubscription();
    this.replayPending = false;
    if (this.revoked) return { action: 'revoked' };
    this.status = this.needsSnapshot ? 'recovering' : 'snapshot_ready';
    return { action: 'idle' };
  }

  onSubscribed(msg: SubscribedMessage, now: number = Date.now()): SubscribedOutcome {
    this.lastAppliedEvents = [];
    if (this.revoked) return { status: 'revoked' };
    if (!isRecord(msg) || msg.v !== 1 || msg.t !== 'session.subscribed'
      || typeof msg.subscriptionId !== 'string' || msg.subscriptionId.length === 0
      || typeof msg.eventEpoch !== 'string' || msg.eventEpoch.length === 0) return { status: 'invalid_argument' };
    const wm: number | undefined = msg.watermark !== undefined ? msg.watermark.streamRevision : undefined;
    const top: number | undefined = msg.streamRevision;
    if ((wm !== undefined && !Number.isSafeInteger(wm)) || (top !== undefined && !Number.isSafeInteger(top))) {
      return { status: 'invalid_argument' };
    }
    if (wm !== undefined && top !== undefined && wm !== top) {
      return { status: 'invalid_argument', reason: 'watermark_mismatch' };
    }
    const latest: number | undefined = wm !== undefined ? wm : top;
    if (latest === undefined || !Number.isSafeInteger(latest) || latest < -1) return { status: 'invalid_argument' };
    if (this.epoch.length === 0) return { status: 'snapshot_required', needSnapshot: true };
    if (msg.eventEpoch !== this.epoch) {
      this.enterGap('epoch_changed', true);
      return { status: 'epoch_mismatch', eventEpoch: msg.eventEpoch, needSnapshot: true };
    }
    if (this.needsSnapshot) return { status: 'snapshot_required', needSnapshot: true };
    if (latest < this.streamRevision) {
      this.enterGap('invalid_revision', true);
      return { status: 'gap', reason: 'invalid_revision', needSnapshot: true };
    }
    this.subscriptionId = msg.subscriptionId;
    this.serverWatermark = latest;
    this.status = 'live';
    this.needsSnapshot = false;
    this.gapReason = null;
    this.subscribeInFlight = false;
    this.reconnectAttempt = 0;
    const leaseSec: number | undefined = msg.limits !== undefined ? msg.limits.leaseSec : undefined;
    this.leaseUntilMs = now + (leaseSec !== undefined && Number.isFinite(leaseSec) && leaseSec > 0 ? leaseSec * 1000 : this.leaseMs);
    this.lastEventAt = now;
    let replayed: number = 0;
    if (Array.isArray(msg.replay) && msg.replay.length > 0) {
      const r: BatchResult = this.applyEvents(msg.replay, now);
      if (r.status !== 'applied' && r.status !== 'stale_session' && r.status !== 'duplicate' && r.status !== 'stale_revision') {
        this.enterGap(r.status === 'gap' ? (r.reason !== undefined ? r.reason : 'invalid_batch') : 'invalid_batch', true);
        if (r.status === 'epoch_mismatch') return { status: 'epoch_mismatch', eventEpoch: this.epoch };
        return {
          status: r.status === 'invalid_event' ? 'invalid_event' : 'gap',
          reason: r.reason !== undefined ? r.reason : r.status, needSnapshot: true,
        };
      }
      replayed = r.applied !== undefined ? r.applied : 0;
    }
    this.replayPending = msg.replayPending === true || (msg.replayPending !== false && this.streamRevision < this.serverWatermark);
    return {
      status: 'subscribed', replayed: replayed,
      replayExpected: this.replayPending || this.streamRevision < this.serverWatermark,
      replayPending: this.replayPending,
    };
  }

  onEvents(frame: SessionEventsFrame, now: number = Date.now()): BatchResult {
    this.lastAppliedEvents = [];
    if (this.revoked) return { status: 'revoked' };
    if (!isRecord(frame) || frame.v !== 1 || frame.t !== 'session.events' || typeof frame.subscriptionId !== 'string'
      || typeof frame.eventEpoch !== 'string' || !Array.isArray(frame.events)) {
      return { status: 'invalid_batch', reason: 'invalid_frame' };
    }
    if (this.subscriptionId === null || this.status !== 'live') return { status: 'not_subscribed' };
    if (frame.subscriptionId !== this.subscriptionId) return { status: 'stale_subscription' };
    if (frame.eventEpoch !== this.epoch) return { status: 'epoch_mismatch', eventEpoch: String(frame.eventEpoch) };
    if (frame.deliveryId !== undefined && typeof frame.deliveryId !== 'string') {
      return { status: 'invalid_batch', reason: 'invalid_deliveryId', batchApplied: false };
    }
    if (frame.batchId !== undefined && typeof frame.batchId !== 'string') {
      return { status: 'invalid_batch', reason: 'invalid_batchId', batchApplied: false };
    }
    if (frame.deliveryId !== undefined && frame.batchId !== undefined && frame.deliveryId !== frame.batchId) {
      return { status: 'invalid_batch', reason: 'deliveryId_batchId_mismatch', batchApplied: false };
    }
    const events: SessionEvent[] = Array.isArray(frame.events) ? frame.events : [];
    if (events.length > this.maxBatch) {
      this.enterGap('overflow', true);
      return {
        status: 'gap', reason: 'overflow', batchApplied: false, needSnapshot: true,
        expected: this.streamRevision + 1, got: this.streamRevision + events.length + 1,
      };
    }
    const canonicalDeliveryId: string | undefined = frame.deliveryId !== undefined ? frame.deliveryId : frame.batchId;
    if (canonicalDeliveryId !== undefined) this.lastDeliveryId = canonicalDeliveryId;
    return this.applyEvents(events, now);
  }

  private applyEvents(events: SessionEvent[], now: number): BatchResult {
    if (this.revoked) return { status: 'revoked' };
    if (!Array.isArray(events)) return { status: 'invalid_batch', reason: 'events_not_array' };
    let shadowStream: number = this.streamRevision;
    const shadowSession: Map<string, number> = new Map<string, number>(this.sessionRevisions);
    const shadowSeen: Set<string> = new Set<string>(this.seenSet);
    const applicable: SessionEvent[] = [];
    const newSeenIds: string[] = [];
    let duplicates: number = 0;
    let staleSession: number = 0;
    for (const raw of events) {
      if (!validEventShape(raw)) {
        return { status: 'invalid_event', reason: 'invalid_shape', batchApplied: false, needSnapshot: true };
      }
      if (raw.eventEpoch !== this.epoch) {
        return { status: 'epoch_mismatch', eventEpoch: raw.eventEpoch, batchApplied: false };
      }
      const id: string = raw.eventId;
      if (shadowSeen.has(id) || raw.streamRevision <= shadowStream) {
        duplicates += 1;
        continue;
      }
      if (raw.streamRevision !== shadowStream + 1) {
        this.enterGap('stream_gap', true);
        return {
          status: 'gap', reason: 'stream_gap', batchApplied: false, needSnapshot: true,
          expected: shadowStream + 1, got: raw.streamRevision, duplicates: duplicates, staleSession: staleSession,
        };
      }
      const lastSessionRev: number | undefined = shadowSession.get(raw.sessionId);
      const baseRev: number = lastSessionRev !== undefined ? lastSessionRev : -1;
      if (raw.sessionRevision <= baseRev) {
        // New global revision but stale session state: consume global cursor, do not overwrite session.
        staleSession += 1;
        shadowStream = raw.streamRevision;
        shadowSeen.add(id);
        newSeenIds.push(id);
        continue;
      }
      applicable.push(raw);
      shadowStream = raw.streamRevision;
      shadowSession.set(raw.sessionId, raw.sessionRevision);
      shadowSeen.add(id);
      newSeenIds.push(id);
    }
    if (applicable.length === 0 && staleSession === 0) {
      return {
        status: duplicates > 0 ? 'duplicate' : 'stale_revision', applied: 0, duplicates: duplicates,
        staleSession: 0, throughStreamRevision: this.streamRevision, batchApplied: false,
      };
    }
    if (shadowStream - this.ackedThrough > this.maxUnacked) {
      this.enterGap('slow_consumer', true);
      return {
        status: 'gap', reason: 'slow_consumer', batchApplied: false, needSnapshot: true,
        expected: this.streamRevision + 1, got: shadowStream, duplicates: duplicates, staleSession: staleSession,
      };
    }
    for (const e of applicable) {
      if (e.type === 'session.delete') {
        this.sessions.delete(e.sessionId);
      } else if (e.session !== undefined) {
        this.sessions.set(e.sessionId, copySessionSummary(e.session));
      }
    }
    this.lastAppliedEvents = applicable.slice(0);
    for (const id of newSeenIds) this.addSeen(id);
    this.sessionRevisions.clear();
    shadowSession.forEach((rev: number, id: string) => { this.sessionRevisions.set(id, rev); });
    this.streamRevision = shadowStream;
    this.serverWatermark = Math.max(this.serverWatermark, shadowStream);
    if (this.streamRevision >= this.serverWatermark) this.replayPending = false;
    this.pendingAckThrough = Math.max(this.pendingAckThrough, shadowStream);
    this.lastEventAt = now;
    this.renewLease(now);
    this.ackTimedOut = false;
    if (applicable.length === 0) {
      return {
        status: 'stale_session', applied: 0, duplicates: duplicates, staleSession: staleSession,
        throughStreamRevision: shadowStream, batchApplied: true,
      };
    }
    return {
      status: 'applied', applied: applicable.length, duplicates: duplicates, staleSession: staleSession,
      throughStreamRevision: shadowStream, batchApplied: true,
    };
  }

  /** Client ack (application-level) is authoritative; onBridgeDeliveryAcked never advances these cursors. */
  buildAckRequest(requestId: string, through: number | null = null, now: number = Date.now()): SessionInnerMessage | null {
    if (this.revoked || this.subscriptionId === null || this.epoch.length === 0) return null;
    const rev: number = through !== null ? through : this.pendingAckThrough;
    if (!isNonNegInt(rev) || rev <= this.ackedThrough || rev > this.streamRevision || rev > this.pendingAckThrough) return null;
    if (typeof requestId !== 'string' || requestId.length === 0) return null;
    this.ackInFlightThrough = rev;
    this.ackInFlightRequestId = requestId;
    this.lastAckSentAt = now;
    this.ackTimedOut = false;
    this.renewLease(now);
    return {
      v: 1, t: 'session.event.ack', subscriptionId: this.subscriptionId, eventEpoch: this.epoch,
      requestId: requestId, throughStreamRevision: rev,
    };
  }

  onAckResult(status: string, requestId: string | null = null, now: number = 0): AckOutcome {
    if (this.revoked) return { status: 'revoked' };
    if (typeof status !== 'string' || status.length === 0) return { status: 'invalid_argument' };
    if (requestId !== null && this.ackInFlightRequestId !== null && requestId !== this.ackInFlightRequestId) {
      return { status: 'invalid_argument' };
    }
    const sent: number | null = this.ackInFlightThrough;
    if (sent === null) {
      return { status: status === 'duplicate_ack' ? 'duplicate_ack' : 'invalid_argument' };
    }
    if (status === 'acked' || status === 'duplicate_ack') {
      this.ackedThrough = Math.max(this.ackedThrough, sent);
      this.ackInFlightThrough = null;
      this.ackInFlightRequestId = null;
      this.ackTimedOut = false;
      if (now > 0) this.renewLease(now);
      return { status: status, throughStreamRevision: this.ackedThrough };
    }
    this.ackInFlightThrough = null;
    this.ackInFlightRequestId = null;
    if (status === 'revoked') {
      this.onRevoke();
      return { status: 'revoked' };
    }
    if (status === 'invalid_ack' || status === 'epoch_mismatch' || status === 'invalid_subscription') {
      const reason: string = status === 'epoch_mismatch' ? 'epoch_changed'
        : status === 'invalid_subscription' ? 'no_subscription' : 'invalid_revision';
      this.enterGap(reason, true);
      return { status: status, needSnapshot: true };
    }
    return { status: status };
  }

  /** Bridge ack is transport-level only (release bridge/loopback queue), never client ack/replay GC. */
  onBridgeDeliveryAcked(deliveryId: string): BridgeAckOutcome {
    return {
      status: 'bridge_acked', clientAckAdvanced: false, ackedThrough: this.ackedThrough,
      pendingAckThrough: this.pendingAckThrough, deliveryId: deliveryId,
    };
  }

  onGap(reason: string, now: number = Date.now()): ActionHint {
    if (this.revoked) return { action: 'revoked' };
    this.enterGap(reason, true);
    return { action: 'snapshot_then_subscribe', reason: reason, snapshotRequired: true };
  }

  onError(code: string, now: number = 0, retryAfterMs: number | null = null): ActionHint {
    if (this.revoked) return { action: 'revoked' };
    this.lastError = code;
    if (code === 'unsupported' || code === 'session_events_disabled') {
      this.eventStreamSupported = false;
      this.fallbackPolling = true;
      this.clearSubscription();
      this.needsSnapshot = false;
      this.replayPending = false;
      this.gapReason = null;
      this.status = 'polling_fallback';
      this.nextPollAtMs = now + this.pollIntervalMs;
      return { action: 'poll_fallback', reason: code, delayMs: this.pollIntervalMs };
    }
    if (code === 'unauthenticated' || code === 'forbidden') {
      this.clearSubscription();
      this.replayPending = false;
      this.status = 'auth_blocked';
      return { action: 'reauth', reason: code, snapshotRequired: false };
    }
    if (code === 'invalid_argument' || code === 'not_found') {
      this.enterGap('no_subscription', true);
      return { action: 'snapshot_then_subscribe', reason: code, snapshotRequired: true };
    }
    if (code === 'limit_exceeded' || code === 'rate_limited') {
      this.clearSubscription();
      this.status = 'recovering';
      this.needsSnapshot = false;
      // retryAfterMs cleaning: only a positive safe integer in 1..86400000 is honored; otherwise backoff.
      const cleanRetry: number | null = retryAfterMs !== null && typeof retryAfterMs === 'number'
        && Number.isSafeInteger(retryAfterMs) && retryAfterMs >= 1 && retryAfterMs <= MAX_RETRY_AFTER_MS ? retryAfterMs : null;
      const delayMs: number = cleanRetry !== null ? cleanRetry : this.backoffDelay(1);
      const since: Since | undefined = this.since();
      const hint: ActionHint = { action: 'backoff_retry', reason: code, delayMs: delayMs, snapshotRequired: false };
      if (since !== undefined) hint.since = since;
      return hint;
    }
    if (code === 'invalid_revision' || code === 'resync_required' || code === 'gap') {
      const reason: string = code === 'invalid_revision' ? 'invalid_revision' : 'stream_gap';
      this.enterGap(reason, true);
      return { action: 'snapshot_then_subscribe', reason: code, snapshotRequired: true };
    }
    if (code === 'revoked') {
      this.onRevoke();
      return { action: 'revoked', reason: code };
    }
    return { action: 'ignore', reason: code };
  }

  onCapability(available: boolean, now: number = 0): ActionHint {
    if (this.revoked) return { action: 'revoked' };
    if (!available) {
      const was: boolean = this.fallbackPolling;
      this.eventStreamSupported = false;
      this.fallbackPolling = true;
      this.clearSubscription();
      this.replayPending = false;
      this.status = 'polling_fallback';
      this.nextPollAtMs = now + this.pollIntervalMs;
      return {
        action: 'poll_fallback', reason: was ? 'already_fallback' : 'capability_missing',
        delayMs: this.pollIntervalMs,
      };
    }
    this.eventStreamSupported = true;
    if (this.fallbackPolling) {
      this.fallbackPolling = false;
      this.needsSnapshot = true;
      this.replayPending = false;
      this.gapReason = null;
      this.status = 'recovering';
      return { action: 'snapshot_then_subscribe', reason: 'capability_reenabled', snapshotRequired: true };
    }
    return { action: 'none' };
  }

  pollDue(now: number): boolean {
    if (!this.fallbackPolling || this.status !== 'polling_fallback') return false;
    if (now < this.nextPollAtMs) return false;
    this.nextPollAtMs = now + this.pollIntervalMs;
    return true;
  }

  tick(now: number): ActionHint {
    if (this.revoked) return { action: 'revoked' };
    if (this.status === 'live' && this.subscriptionId !== null && this.leaseUntilMs > 0 && now > this.leaseUntilMs) {
      this.clearSubscription();
      this.status = 'recovering';
      this.needsSnapshot = false;
      this.gapReason = 'lease_expired';
      const since: Since | undefined = this.since();
      const hint: ActionHint = { action: 'resubscribe', reason: 'lease_expired', snapshotRequired: false };
      if (since !== undefined) hint.since = since;
      return hint;
    }
    if (this.status === 'live' && this.pendingAckThrough > this.ackedThrough) {
      const baseline: number = this.ackInFlightThrough !== null ? this.lastAckSentAt : this.lastEventAt;
      if (!this.ackTimedOut && now - baseline > this.ackTimeoutMs) {
        this.ackTimedOut = true;
        this.ackInFlightThrough = null;
        this.ackInFlightRequestId = null;
        return { action: 'ack_timeout', throughStreamRevision: this.pendingAckThrough, reason: 'ack_timeout' };
      }
    }
    return { action: 'none' };
  }

  keepalive(now: number): string {
    if (this.revoked || this.status !== 'live' || this.subscriptionId === null) return 'not_live';
    this.leaseUntilMs = now + this.leaseMs;
    return 'alive';
  }

  /** Ordinary network disconnect: retain sessions/cursor/dedupe/local UI; reconnect with since (no snapshot). */
  onDisconnect(now: number = Date.now(), reason: string = 'transport_down'): ActionHint {
    if (this.revoked) return { action: 'revoked' };
    this.clearSubscription();
    if (this.fallbackPolling || this.status === 'polling_fallback') {
      this.status = 'polling_fallback';
      this.nextPollAtMs = now + this.pollIntervalMs;
      return { action: 'poll_only', reason: reason, delayMs: this.pollIntervalMs, snapshotRequired: false };
    }
    if (this.status === 'auth_blocked') return { action: 'reauth', reason: reason };
    this.status = 'recovering';
    this.reconnectAttempt += 1;
    const delayMs: number = this.backoffDelay(this.reconnectAttempt);
    const since: Since | undefined = this.since();
    const hint: ActionHint = {
      action: this.needsSnapshot ? 'snapshot_then_subscribe' : 'reconnect',
      reason: reason, delayMs: delayMs, snapshotRequired: this.needsSnapshot,
    };
    if (since !== undefined) hint.since = since;
    return hint;
  }

  backoffDelay(attempt: number): number {
    const n: number = Math.max(1, Math.floor(attempt));
    const raw: number = Math.min(this.backoffMaxMs, this.backoffBaseMs * Math.pow(2, n - 1));
    const factor: number = 1 + this.backoffJitter * (2 * this.random() - 1);
    return Math.max(0, Math.min(this.backoffMaxMs, Math.round(raw * factor)));
  }

  onRevoke(): void {
    this.revoked = true;
    this.status = 'revoked';
    this.subscriptionId = null;
    this.clearSubscription();
    this.sessions.clear();
    this.sessionRevisions.clear();
    this.seenSet.clear();
    this.seenOrder.length = 0;
    this.ackedThrough = -1;
    this.pendingAckThrough = -1;
    this.lastAppliedEvents = [];
    this.gapReason = 'revoked';
    this.needsSnapshot = true;
    this.replayPending = false;
    this.lastError = 'revoked';
    this.lastDeliveryId = null;
  }

  /** New pairing/authorization record: old cursors/queues/device state must not be reused. */
  resetForNewPairing(): void {
    this.status = 'idle';
    this.epoch = '';
    this.streamRevision = -1;
    this.ackedThrough = -1;
    this.pendingAckThrough = -1;
    this.serverWatermark = -1;
    this.needsSnapshot = false;
    this.replayPending = false;
    this.gapReason = null;
    this.revoked = false;
    this.fallbackPolling = false;
    this.eventStreamSupported = true;
    this.reconnectAttempt = 0;
    this.subscribeAttempt = 0;
    this.lastError = null;
    this.ackTimedOut = false;
    this.lastDeliveryId = null;
    this.lastAppliedEvents = [];
    this.clearSubscription();
    this.sessions.clear();
    this.sessionRevisions.clear();
    this.seenSet.clear();
    this.seenOrder.length = 0;
    this.localUi.clear();
  }

  setTransportMode(mode: string): string {
    this.transportMode = mode;
    return mode;
  }

  getLastDeliveryId(): string | null {
    return this.lastDeliveryId;
  }

  view(): ClientView {
    const sessions: SessionSummary[] = [];
    this.sessions.forEach((s: SessionSummary) => { sessions.push(copySessionSummary(s)); });
    const ui: Map<string, LocalUiState> = new Map<string, LocalUiState>();
    this.localUi.forEach((state: LocalUiState, id: string) => { ui.set(id, copyLocalUiState(state)); });
    return {
      status: this.status, eventEpoch: this.epoch, streamRevision: this.streamRevision,
      ackedThrough: this.ackedThrough, pendingAckThrough: this.pendingAckThrough,
      subscriptionId: this.subscriptionId, scope: copyScope(this.currentScope),
      needsSnapshot: this.needsSnapshot, replayPending: this.replayPending, gapReason: this.gapReason,
      revoked: this.revoked, fallbackPolling: this.fallbackPolling,
      eventStreamSupported: this.eventStreamSupported, transportMode: this.transportMode,
      reconnectAttempt: this.reconnectAttempt, leaseUntilMs: this.leaseUntilMs,
      sessions: sessions, localUi: ui, seenEventIds: this.seenSet.size, lastError: this.lastError,
    };
  }

  // ---- real channel: sealSubscribe / sealAck / receiveEncrypted / receiveInner ----

  sealSubscribe(channel: E2eeChannelPort, requestId: string, now: number = 0): E2eeOuterFrame | null {
    const req: SubscribeRequest | null = this.buildSubscribeRequest(requestId);
    if (req === null) return null;
    const inner: SessionInnerMessage = { v: 1, t: 'session.subscribe', scope: req.scope };
    if (req.since !== null) inner.since = req.since;
    return channel.seal(this.target, inner);
  }

  sealAck(channel: E2eeChannelPort, requestId: string, through: number | null = null, now: number = 0): E2eeOuterFrame | null {
    const req: SessionInnerMessage | null = this.buildAckRequest(requestId, through, now);
    if (req === null) return null;
    const inner: SessionInnerMessage = {
      v: 1, t: 'session.event.ack', subscriptionId: req.subscriptionId,
      throughStreamRevision: req.throughStreamRevision,
    };
    return channel.seal(this.target, inner);
  }

  sealUnsubscribe(channel: E2eeChannelPort, requestId: string): E2eeOuterFrame | null {
    const req: UnsubscribeRequest | null = this.buildUnsubscribeRequest(requestId);
    if (req === null) return null;
    // Frozen minimal outbound shape: only {v, t}; no requestId / subscriptionId on the wire.
    return channel.seal(this.target, { v: 1, t: 'session.unsubscribe' });
  }

  receiveEncrypted(channel: E2eeChannelPort, frame: E2eeOuterFrame, now: number = 0): RealReceiveResult {
    let inner: SessionInnerMessage | null;
    try {
      inner = channel.open(frame, this.target);
    } catch (e) {
      return { kind: 'invalid', detail: 'open_failed' };
    }
    if (inner === null) return { kind: 'invalid', detail: 'decrypt_or_replay_rejected' };
    return this.receiveInner(inner, now);
  }

  /** Map decrypted inner message (real local prototype shape) to the shared client state machine. */
  receiveInner(inner: SessionInnerMessage, now: number = 0): RealReceiveResult {
    this.lastAppliedEvents = [];
    if (!isRecord(inner) || inner.v !== 1 || typeof inner.t !== 'string') {
      return { kind: 'invalid', detail: 'invalid_inner' };
    }
    const t: string = inner.t;
    if (t === 'session.subscribed') {
      if (typeof inner.subscriptionId !== 'string' || inner.subscriptionId.length === 0
        || typeof inner.eventEpoch !== 'string' || inner.eventEpoch.length === 0
        || typeof inner.streamRevision !== 'number' || !Number.isSafeInteger(inner.streamRevision)
        || inner.streamRevision < -1 || !Array.isArray(inner.replay)) {
        return { kind: 'invalid', detail: 'invalid_subscribed' };
      }
      const subId: string = inner.subscriptionId;
      const evEpoch: string = inner.eventEpoch;
      const streamRev: number = inner.streamRevision;
      const replayEvents: SessionEvent[] = inner.replay;
      if (inner.watermark !== undefined) {
        const w: Watermark = inner.watermark;
        if (!isRecord(w) || typeof w.streamRevision !== 'number' || w.streamRevision !== streamRev) {
          return { kind: 'invalid', detail: 'watermark_mismatch' };
        }
      }
      const msg: SubscribedMessage = {
        v: 1, t: 'session.subscribed', subscriptionId: subId, eventEpoch: evEpoch,
        streamRevision: streamRev, replay: replayEvents,
        replayPending: typeof inner.replayPending === 'boolean' ? inner.replayPending : undefined,
      };
      if (inner.scope !== undefined) msg.scope = inner.scope;
      if (inner.watermark !== undefined) msg.watermark = inner.watermark;
      if (inner.limits !== undefined) msg.limits = inner.limits;
      const r: SubscribedOutcome = this.onSubscribed(msg, now);
      if (r.status === 'subscribed') {
        return {
          kind: 'subscribed', replayed: r.replayed !== undefined ? r.replayed : 0,
          replayExpected: r.replayExpected, replayPending: r.replayPending,
        };
      }
      if (r.status === 'gap' || r.status === 'epoch_mismatch' || r.status === 'snapshot_required') {
        return { kind: 'gap', reason: r.reason !== undefined ? r.reason : r.status };
      }
      if (r.status === 'revoked') return { kind: 'error', code: 'revoked' };
      return { kind: 'invalid', detail: r.status };
    }
    if (t === 'session.events') {
      if (typeof inner.subscriptionId !== 'string' || inner.subscriptionId.length === 0
        || typeof inner.eventEpoch !== 'string' || inner.eventEpoch.length === 0 || !Array.isArray(inner.events)) {
        return { kind: 'invalid', detail: 'invalid_events_frame' };
      }
      // Effective plaintext JSON byte cap (capability-clamped config): oversize -> gap(overflow), not applied, not acked.
      if (utf8Length(JSON.stringify(inner)) > this.maxBatchBytes) {
        this.enterGap('overflow', true);
        const overflowResult: BatchResult = {
          status: 'gap', reason: 'overflow', batchApplied: false, needSnapshot: true,
          expected: this.streamRevision + 1, got: this.streamRevision + inner.events.length + 1,
        };
        return {
          kind: 'events', result: overflowResult, eventsStatus: 'gap', applied: 0,
          batchApplied: false, needSnapshot: true, reason: 'overflow',
        };
      }
      if (inner.deliveryId !== undefined && typeof inner.deliveryId !== 'string') {
        return { kind: 'invalid', detail: 'invalid_deliveryId' };
      }
      if (inner.batchId !== undefined && typeof inner.batchId !== 'string') {
        return { kind: 'invalid', detail: 'invalid_batchId' };
      }
      if (inner.deliveryId !== undefined && inner.deliveryId.length === 0) {
        return { kind: 'invalid', detail: 'invalid_deliveryId' };
      }
      if (inner.batchId !== undefined && inner.batchId.length === 0) {
        return { kind: 'invalid', detail: 'invalid_batchId' };
      }
      // F3: at least one delivery identifier is required; batchId is accepted only as a 0.4.x alias when alone.
      if (inner.deliveryId === undefined && inner.batchId === undefined) {
        return { kind: 'invalid', detail: 'missing_deliveryId' };
      }
      if (inner.deliveryId !== undefined && inner.batchId !== undefined && inner.deliveryId !== inner.batchId) {
        return { kind: 'invalid', detail: 'deliveryId_batchId_mismatch' };
      }
      const evSubId: string = inner.subscriptionId;
      const evEpoch: string = inner.eventEpoch;
      const evList: SessionEvent[] = inner.events;
      const frame: SessionEventsFrame = {
        v: 1, t: 'session.events', subscriptionId: evSubId, eventEpoch: evEpoch, events: evList,
      };
      if (inner.deliveryId !== undefined) frame.deliveryId = inner.deliveryId;
      if (inner.batchId !== undefined) frame.batchId = inner.batchId;
      const result: BatchResult = this.onEvents(frame, now);
      return {
        kind: 'events', result: result, eventsStatus: result.status,
        applied: result.applied, batchApplied: result.batchApplied,
        needSnapshot: result.needSnapshot, reason: result.reason,
      };
    }
    if (t === 'session.events.gap' || t === 'session.gap') {
      const reason: string = typeof inner.reason === 'string' ? inner.reason : 'stream_gap';
      this.onGap(reason, now);
      return { kind: 'gap', reason: reason };
    }
    if (t === 'session.event.acked') {
      const status: string = typeof inner.status === 'string' ? inner.status : 'invalid_argument';
      // Unknown ack status is treated as invalid_argument: the ack watermark never advances.
      if (ACK_STATUSES.indexOf(status) < 0) {
        return { kind: 'ack', ackStatus: 'invalid_argument' };
      }
      const ack: AckOutcome = this.onAckResult(status, null, now);
      return {
        kind: 'ack', ackStatus: ack.status, throughStreamRevision: ack.throughStreamRevision,
        needSnapshot: ack.needSnapshot,
      };
    }
    if (t === 'session.unsubscribed') {
      if (typeof inner.status !== 'string' || UNSUBSCRIBE_STATUSES.indexOf(inner.status) < 0) {
        return { kind: 'invalid', detail: 'invalid_unsubscribed' };
      }
      const unsubStatus: string = inner.status;
      if (unsubStatus === 'revoked') {
        this.onRevoke();
      } else {
        this.onUnsubscribed();
      }
      return { kind: 'unsubscribed', status: unsubStatus };
    }
    if (t === 'session.events.error' || t === 'session.error') {
      const code: string = typeof inner.code === 'string' ? inner.code : 'unsupported';
      const retryAfter: number | null = typeof inner.retryAfterMs === 'number' ? inner.retryAfterMs : null;
      const action: ActionHint = this.onError(code, now, retryAfter);
      return { kind: 'error', code: code, action: action };
    }
    return { kind: 'invalid', detail: 'unknown_inner_t' };
  }

  /** Events actually applied by the most recent receiveInner/onEvents call (never stale/duplicate). */
  consumeLastAppliedEvents(): SessionEvent[] {
    const out: SessionEvent[] = this.lastAppliedEvents.slice(0);
    this.lastAppliedEvents = [];
    return out;
  }
}

/** Feature gate: session events are DEFAULT OFF; callers keep the existing polling behavior unless enabled. */
export class SessionEventsFeature {
  static readonly FLAG_DEFAULT_ENABLED: boolean = false;
  static readonly SUPPORTED_VERSION: number = 1;
  static readonly MAX_BATCH_EVENTS: number = 64;
  static readonly MAX_BATCH_BYTES: number = 65536;

  /**
   * U5 strict fail-closed: flag on AND v === 1 AND maxBatchEvents is an integer in 1..64 AND
   * maxBatchBytes is an integer in 1024..65536. Missing/invalid limits are never replaced by defaults.
   */
  static shouldEnable(capability: SessionEventsCapability | null, flagEnabled: boolean = SessionEventsFeature.FLAG_DEFAULT_ENABLED): boolean {
    if (!flagEnabled || capability === null) return false;
    if (capability.v !== SessionEventsFeature.SUPPORTED_VERSION) return false;
    const events: number = capability.maxBatchEvents;
    const bytes: number = capability.maxBatchBytes;
    if (!Number.isSafeInteger(events) || events < 1 || events > SessionEventsFeature.MAX_BATCH_EVENTS) return false;
    if (!Number.isSafeInteger(bytes) || bytes < 1024 || bytes > SessionEventsFeature.MAX_BATCH_BYTES) return false;
    return true;
  }

  static open(deviceId: string, capability: SessionEventsCapability | null, flagEnabled: boolean = SessionEventsFeature.FLAG_DEFAULT_ENABLED,
    options: StreamConfigOptions = {}): ClientSessionStream | null {
    if (!SessionEventsFeature.shouldEnable(capability, flagEnabled)) return null;
    return new ClientSessionStream(deviceId, options);
  }
}

/** Client-side bounded inbound queue: backpressure never silently drops existing items. */
export class BoundedClientQueue<T> {
  private readonly items: T[] = [];
  readonly maxItems: number;

  constructor(maxItems: number) {
    if (!Number.isSafeInteger(maxItems) || maxItems <= 0) throw new Error('maxItems must be positive integer');
    this.maxItems = maxItems;
  }

  get size(): number { return this.items.length; }

  push(item: T): QueuePushResult {
    if (this.items.length >= this.maxItems) {
      return { ok: false, reason: 'backpressure', size: this.items.length, dropped: 0 };
    }
    this.items.push(item);
    return { ok: true, size: this.items.length, dropped: 0 };
  }

  drain(): T[] {
    const out: T[] = this.items.slice(0);
    this.items.length = 0;
    return out;
  }

  clear(): T[] { return this.drain(); }
}
