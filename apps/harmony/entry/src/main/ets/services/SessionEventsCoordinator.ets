/**
 * P2 session-event coordinator (app layer, DEFAULT OFF).
 *
 * Lifecycle:
 *  - exists only while the local switch is on; the transport provider is non-null only while the
 *    active connection is a P2 dual-codec connection created from a new reconnect key (pairing or
 *    legacy connections get null -> fail-closed, no probe, no P2 frame);
 *  - capability is connection-scoped and starts Unknown (fail-closed: no P2 frame; one opt-in
 *    session.list probe per connection at most, only when the transport is ready);
 *  - the existing session.list polling continues unchanged and remains the reconciliation/fallback path;
 *  - scope is a client-side filter only; the global streamRevision is the single replay/ack cursor.
 *
 * The stream state machine advances synchronously (buildSubscribeRequest / buildAckRequest /
 * receiveInner); sealing is async (Harmony crypto primitives) and is delegated to the transport.
 */
import { errorCodeOf } from '../common/Errors';
import {
  ActionHint,
  BatchResult,
  ClientSessionStream,
  ClientView,
  E2eeOuterFrame,
  RealReceiveResult,
  SessionEvent,
  SessionEventsCapability,
  SessionEventsFeature,
  SessionEventsTransport,
  SessionInnerMessage,
  SessionSummary,
  StreamConfigOptions,
  SubscribeRequest,
  UnsubscribeRequest
} from '../model/ClientSessionStream';
import { P2InnerCodec } from '../model/P2InnerCodec';
import { P2CapabilityState, P2SessionListCursor, parseSessionListEventCursor } from '../model/P2Capability';
import { SessionListResult } from '../model/Protocol';

export const COORDINATOR_TICK_MS: number = 1000;

/** Injected timer port so the coordinator stays Kit-free and host-testable. */
export interface CoordinatorTimer {
  schedule(handler: () => void, delayMs: number): number;
  cancel(handle: number): void;
}

export interface SessionEventsCoordinatorCallbacks {
  /** Ask the owner to run one session.list refresh (with eventCursor) to obtain a snapshot. */
  onSnapshotRequired: () => void;
  /** Session events actually applied by the state machine (never stale/duplicate). */
  onSessionEventsApplied: (events: SessionEvent[]) => void;
}

export class SessionEventsCoordinator {
  readonly deviceId: string;
  private readonly transport: () => SessionEventsTransport | null;
  private readonly timer: CoordinatorTimer;
  private readonly baseConfig: StreamConfigOptions;
  private callbacks?: SessionEventsCoordinatorCallbacks;

  private enabled: boolean = false;
  private capabilityState: string = P2CapabilityState.UNKNOWN;
  private capability?: SessionEventsCapability;
  private probeUsed: boolean = false;
  private stream?: ClientSessionStream;
  private streamCaps?: SessionEventsCapability;
  private tickHandle: number = -1;
  private retryHandle: number = -1;
  private snapshotHandle: number = -1;
  private tickGeneration: number = 0;
  private connectionDown: boolean = false;
  private requestSeq: number = 0;

  constructor(deviceId: string, transport: () => SessionEventsTransport | null, timer: CoordinatorTimer,
    baseConfig: StreamConfigOptions = {}) {
    this.deviceId = deviceId;
    this.transport = transport;
    this.timer = timer;
    this.baseConfig = baseConfig;
  }

  setCallbacks(callbacks: SessionEventsCoordinatorCallbacks): void {
    this.callbacks = callbacks;
  }

  currentCapability(): string { return this.capabilityState; }
  isEnabled(): boolean { return this.enabled; }
  streamView(): ClientView | null { return this.stream !== undefined ? this.stream.view() : null; }

  private now(): number { return Date.now(); }

  /** True only when the local switch is on and the active connection exposes a ready P2 event transport. */
  private transportReady(): boolean {
    const t: SessionEventsTransport | null = this.transport();
    return t !== null && t.isReady();
  }

  /**
   * Whether the next session.list should carry `eventCursor: true`.
   * Unknown -> one probe per connection; Unsupported -> never again until reconnect;
   * Supported -> keep asking for the cursor so every poll can double as a snapshot.
   */
  wantsEventCursor(): boolean {
    if (!this.enabled || this.connectionDown || !this.transportReady()) {
      return false;
    }
    if (this.capabilityState === P2CapabilityState.SUPPORTED) {
      return true;
    }
    if (this.capabilityState === P2CapabilityState.UNSUPPORTED) {
      return false;
    }
    return !this.probeUsed;
  }

  /**
   * A schema_invalid response to the opt-in probe is cached as Unsupported for this connection;
   * returns true when the caller should retry the same session.list without eventCursor.
   */
  onSessionListError(code: string): boolean {
    if (!this.enabled || code !== 'schema_invalid') {
      return false;
    }
    if (this.capabilityState !== P2CapabilityState.UNKNOWN || this.probeUsed) {
      return false;
    }
    if (!this.transportReady()) {
      return false;
    }
    this.capabilityState = P2CapabilityState.UNSUPPORTED;
    this.capability = undefined;
    this.probeUsed = true;
    this.markUnsupported(this.now());
    return true;
  }

  /**
   * Consume the optional event-cursor fields of a session.list response sent with eventCursor:true.
   * Absent or invalid fields are cached as Unsupported until the next connection (fail-closed polling).
   */
  onSessionListResponse(result: SessionListResult, rows: SessionSummary[], usedEventCursor: boolean): void {
    if (!this.enabled || !usedEventCursor) {
      return;
    }
    const t: number = this.now();
    const parsed: P2SessionListCursor = parseSessionListEventCursor(result);
    if (parsed.state !== 'supported' || parsed.capability === undefined
      || parsed.eventEpoch === undefined || parsed.streamRevision === undefined) {
      this.capabilityState = P2CapabilityState.UNSUPPORTED;
      this.capability = undefined;
      this.probeUsed = true;
      this.markUnsupported(t);
      return;
    }
    const caps: SessionEventsCapability = parsed.capability;
    this.capabilityState = P2CapabilityState.SUPPORTED;
    this.capability = caps;
    this.probeUsed = true;
    const s: ClientSessionStream | null = this.ensureStream(caps);
    if (s === null) {
      return;
    }
    s.onCapability(true, t);
    const outcome: string = s.applySnapshot(parsed.eventEpoch, parsed.streamRevision, rows);
    if (outcome === 'snapshot_applied') {
      this.trySubscribe();
    }
  }

  private markUnsupported(t: number): void {
    this.cancelRetry();
    this.cancelSnapshot();
    this.cancelTick();
    if (this.stream !== undefined) {
      this.stream.onCapability(false, t);
    }
  }

  // ---- connection lifecycle ----

  onAuthenticated(): void {
    this.connectionDown = false;
    this.capabilityState = P2CapabilityState.UNKNOWN;
    this.capability = undefined;
    this.probeUsed = false;
    this.cancelRetry();
    this.cancelSnapshot();
  }

  onDisconnected(reason: string): void {
    if (this.connectionDown) {
      return;
    }
    this.connectionDown = true;
    this.capabilityState = P2CapabilityState.UNKNOWN;
    this.capability = undefined;
    this.probeUsed = false;
    this.cancelRetry();
    this.cancelSnapshot();
    const s: ClientSessionStream | undefined = this.stream;
    if (s === undefined) {
      return;
    }
    if (s.view().status === 'revoked') {
      return;
    }
    s.onDisconnect(this.now(), reason);
  }

  /** Runtime switch. Turning off sends one best-effort unsubscribe and drops the coordinator state. */
  setEnabled(value: boolean): void {
    if (this.enabled === value) {
      return;
    }
    this.enabled = value;
    if (!value) {
      this.resetState(true);
    }
  }

  dispose(sendUnsubscribe: boolean = true): void {
    this.enabled = false;
    this.resetState(sendUnsubscribe);
  }

  private resetState(sendUnsubscribe: boolean): void {
    if (sendUnsubscribe) {
      this.sendUnsubscribeBestEffort();
    }
    this.cancelTasks();
    this.stream = undefined;
    this.streamCaps = undefined;
    this.capabilityState = P2CapabilityState.UNKNOWN;
    this.capability = undefined;
    this.probeUsed = false;
    this.connectionDown = false;
  }

  // ---- inbound P2 inner ----

  onInner(inner: SessionInnerMessage, t: number = this.now()): RealReceiveResult {
    if (!this.enabled) {
      return { kind: 'invalid', detail: 'disabled' };
    }
    if (this.capabilityState !== P2CapabilityState.SUPPORTED || this.capability === undefined) {
      return { kind: 'invalid', detail: 'capability_unavailable' };
    }
    const s: ClientSessionStream | undefined = this.stream;
    if (s === undefined) {
      return { kind: 'invalid', detail: 'no_stream' };
    }
    const caps: SessionEventsCapability = this.capability;
    const effEvents: number = Math.min(caps.maxBatchEvents, SessionEventsFeature.MAX_BATCH_EVENTS);
    const effBytes: number = Math.min(caps.maxBatchBytes, SessionEventsFeature.MAX_BATCH_BYTES);
    try {
      P2InnerCodec.validateInbound(inner as Object, effEvents, effBytes);
    } catch (e) {
      const code: string = errorCodeOf(e as Error, '');
      if (code === 'limit_exceeded') {
        s.onGap('overflow', t);
        this.scheduleSnapshot(s);
        return { kind: 'gap', reason: 'overflow' };
      }
      return { kind: 'invalid', detail: code === 'schema_invalid' ? (e as Error).message : 'invalid_inner' };
    }
    const result: RealReceiveResult = s.receiveInner(inner, t);
    const applied: SessionEvent[] = s.consumeLastAppliedEvents();
    if (applied.length > 0 && this.callbacks !== undefined) {
      this.callbacks.onSessionEventsApplied(applied);
    }
    if (result.kind === 'events') {
      const b: BatchResult | undefined = result.result;
      const v: ClientView = s.view();
      if (b !== undefined && b.batchApplied === true && v.pendingAckThrough > v.ackedThrough) {
        this.tryAck();
      }
      if ((b !== undefined && b.needSnapshot === true)
        || result.eventsStatus === 'gap' || result.eventsStatus === 'epoch_mismatch') {
        this.scheduleSnapshot(s);
      }
    } else if (result.kind === 'subscribed') {
      const v: ClientView = s.view();
      if (v.pendingAckThrough > v.ackedThrough) {
        this.tryAck();
      }
    } else if (result.kind === 'gap') {
      this.scheduleSnapshot(s);
    } else if (result.kind === 'ack') {
      if (result.needSnapshot === true) {
        this.scheduleSnapshot(s);
      }
    } else if (result.kind === 'error') {
      this.handleStreamError(s, result.action);
    }
    return result;
  }

  private handleStreamError(s: ClientSessionStream, action: ActionHint | undefined): void {
    const name: string = action !== undefined ? action.action : '';
    if (name === 'poll_fallback') {
      this.capabilityState = P2CapabilityState.UNSUPPORTED;
      this.capability = undefined;
      this.probeUsed = true;
      this.cancelRetry();
      this.cancelSnapshot();
      this.cancelTick();
    } else if (name === 'snapshot_then_subscribe') {
      this.scheduleSnapshot(s);
    } else if (name === 'backoff_retry') {
      const delayMs: number = action !== undefined && action.delayMs !== undefined ? action.delayMs : s.backoffDelay(1);
      this.scheduleRetry(s, delayMs);
    }
  }

  // ---- outbound ----

  private trySubscribe(): void {
    if (!this.enabled || this.capabilityState !== P2CapabilityState.SUPPORTED) {
      return;
    }
    const s: ClientSessionStream | undefined = this.stream;
    if (s === undefined) {
      return;
    }
    const t: SessionEventsTransport | null = this.transport();
    if (t === null || !t.isReady()) {
      return;
    }
    const req: SubscribeRequest | null = s.buildSubscribeRequest(this.newRequestId());
    if (req === null) {
      return;
    }
    const inner: SessionInnerMessage = { v: 1, t: 'session.subscribe', scope: req.scope };
    if (req.since !== null && req.since !== undefined) {
      inner.since = req.since;
    }
    this.runSealAndSend(s, t, inner);
  }

  private tryAck(): void {
    if (!this.enabled || this.capabilityState !== P2CapabilityState.SUPPORTED) {
      return;
    }
    const s: ClientSessionStream | undefined = this.stream;
    if (s === undefined) {
      return;
    }
    const t: SessionEventsTransport | null = this.transport();
    if (t === null || !t.isReady()) {
      return;
    }
    const req: SessionInnerMessage | null = s.buildAckRequest(this.newRequestId(), null, this.now());
    if (req === null) {
      return;
    }
    const inner: SessionInnerMessage = {
      v: 1, t: 'session.event.ack', subscriptionId: req.subscriptionId,
      throughStreamRevision: req.throughStreamRevision
    };
    this.runSealAndSend(s, t, inner);
  }

  private runSealAndSend(s: ClientSessionStream, t: SessionEventsTransport, inner: SessionInnerMessage): void {
    let pending: Promise<E2eeOuterFrame | null>;
    try {
      pending = t.sealSessionInner(inner);
    } catch (e) {
      this.onSendFailure(s, 'seal_failed');
      return;
    }
    pending.then((frame: E2eeOuterFrame | null) => {
      if (frame === null) {
        this.onSendFailure(s, 'seal_failed');
        return;
      }
      let ok: boolean = false;
      try {
        ok = t.sendOuterFrame(frame);
      } catch (e) {
        ok = false;
      }
      if (!ok) {
        this.onSendFailure(s, 'send_failed');
      }
    }).catch((e: Error) => {
      this.onSendFailure(s, 'seal_failed');
    });
  }

  private onSendFailure(s: ClientSessionStream, reason: string): void {
    if (!this.enabled) {
      return;
    }
    if (s.view().status !== 'revoked') {
      s.onDisconnect(this.now(), reason);
    }
    const attempt: number = Math.max(1, s.view().reconnectAttempt);
    this.scheduleRetry(s, s.backoffDelay(attempt));
  }

  private sendUnsubscribeBestEffort(): void {
    const s: ClientSessionStream | undefined = this.stream;
    if (s === undefined) {
      return;
    }
    const req: UnsubscribeRequest | null = s.buildUnsubscribeRequest(this.newRequestId());
    if (req === null) {
      return;
    }
    const t: SessionEventsTransport | null = this.transport();
    if (t === null || !t.isReady()) {
      return;
    }
    const inner: SessionInnerMessage = { v: 1, t: 'session.unsubscribe' };
    try {
      const pending: Promise<E2eeOuterFrame | null> = t.sealSessionInner(inner);
      pending.then((frame: E2eeOuterFrame | null) => {
        if (frame !== null) {
          try {
            t.sendOuterFrame(frame);
          } catch (e) {
            // best effort only
          }
        }
      }).catch((e: Error) => {
        // best effort only
      });
    } catch (e) {
      // best effort only
    }
  }

  // ---- stream / timers ----

  private ensureStream(caps: SessionEventsCapability): ClientSessionStream | null {
    const cur: ClientSessionStream | undefined = this.stream;
    const sc: SessionEventsCapability | undefined = this.streamCaps;
    if (cur !== undefined && sc !== undefined && sc.v === caps.v
      && sc.maxBatchEvents === caps.maxBatchEvents && sc.maxBatchBytes === caps.maxBatchBytes) {
      this.ensureTick();
      return cur;
    }
    const effEvents: number = Math.min(caps.maxBatchEvents, SessionEventsFeature.MAX_BATCH_EVENTS);
    const effBytes: number = Math.min(caps.maxBatchBytes, SessionEventsFeature.MAX_BATCH_BYTES);
    const options: StreamConfigOptions = this.buildOptions(effEvents, effBytes);
    const created: ClientSessionStream | null =
      SessionEventsFeature.open(this.deviceId, caps, true, options);
    if (created === null) {
      return null;
    }
    this.cancelRetry();
    this.cancelSnapshot();
    this.stream = created;
    this.streamCaps = caps;
    this.ensureTick();
    return created;
  }

  private buildOptions(effEvents: number, effBytes: number): StreamConfigOptions {
    const base: StreamConfigOptions = this.baseConfig;
    const options: StreamConfigOptions = {};
    if (base.scope !== undefined) { options.scope = base.scope; }
    if (base.maxUnacked !== undefined) { options.maxUnacked = base.maxUnacked; }
    if (base.dedupeWindow !== undefined) { options.dedupeWindow = base.dedupeWindow; }
    if (base.leaseMs !== undefined) { options.leaseMs = base.leaseMs; }
    if (base.ackTimeoutMs !== undefined) { options.ackTimeoutMs = base.ackTimeoutMs; }
    if (base.backoffBaseMs !== undefined) { options.backoffBaseMs = base.backoffBaseMs; }
    if (base.backoffMaxMs !== undefined) { options.backoffMaxMs = base.backoffMaxMs; }
    if (base.backoffJitter !== undefined) { options.backoffJitter = base.backoffJitter; }
    if (base.pollIntervalMs !== undefined) { options.pollIntervalMs = base.pollIntervalMs; }
    if (base.random !== undefined) { options.random = base.random; }
    options.maxBatch = effEvents;
    options.maxBatchBytes = effBytes;
    return options;
  }

  private scheduleSnapshot(s: ClientSessionStream): void {
    if (this.snapshotHandle >= 0 || !this.enabled) {
      return;
    }
    const delay: number = s.backoffDelay(1);
    this.snapshotHandle = this.timer.schedule(() => {
      this.snapshotHandle = -1;
      if (this.enabled && this.callbacks !== undefined) {
        this.callbacks.onSnapshotRequired();
      }
    }, delay);
  }

  private scheduleRetry(s: ClientSessionStream, delayMs: number): void {
    if (this.retryHandle >= 0 || !this.enabled) {
      return;
    }
    const delay: number = delayMs > 0 ? delayMs : 0;
    this.retryHandle = this.timer.schedule(() => {
      this.retryHandle = -1;
      if (this.enabled && this.capabilityState === P2CapabilityState.SUPPORTED) {
        this.trySubscribe();
      }
    }, delay);
  }

  private ensureTick(): void {
    if (this.tickHandle >= 0 || this.stream === undefined || !this.enabled) {
      return;
    }
    const generation: number = this.tickGeneration;
    this.tickHandle = this.timer.schedule(() => {
      this.onTick(generation);
    }, COORDINATOR_TICK_MS);
  }

  private onTick(generation: number): void {
    if (generation !== this.tickGeneration) {
      return;
    }
    this.tickHandle = -1;
    const s: ClientSessionStream | undefined = this.stream;
    if (this.enabled && s !== undefined) {
      const hint: ActionHint = s.tick(this.now());
      if (hint.action === 'resubscribe') {
        this.trySubscribe();
      } else if (hint.action === 'ack_timeout') {
        this.tryAck();
      }
      if (this.enabled && this.stream !== undefined) {
        this.ensureTick();
      }
    }
  }

  private cancelRetry(): void {
    if (this.retryHandle >= 0) {
      this.timer.cancel(this.retryHandle);
      this.retryHandle = -1;
    }
  }

  private cancelSnapshot(): void {
    if (this.snapshotHandle >= 0) {
      this.timer.cancel(this.snapshotHandle);
      this.snapshotHandle = -1;
    }
  }

  private cancelTick(): void {
    this.tickGeneration += 1;
    if (this.tickHandle >= 0) {
      this.timer.cancel(this.tickHandle);
      this.tickHandle = -1;
    }
  }

  private cancelTasks(): void {
    this.cancelRetry();
    this.cancelSnapshot();
    this.cancelTick();
  }

  private newRequestId(): string {
    this.requestSeq += 1;
    return 'p2-' + this.requestSeq.toString(36);
  }
}
