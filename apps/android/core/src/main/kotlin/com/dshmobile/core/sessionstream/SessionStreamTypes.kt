// P2 0.4.0 ClientSessionStream shared types (Android side).
// Ported from tmp/p2-realtime-20261225/clients-shared/src/types.ts + android-client/AndroidSessionSubscription.kt
// Contract: CLIENT-SESSION-STREAM-CONTRACT.md §1–§8. Default OFF; no P0/P1 behavior change.
package com.dshmobile.core.sessionstream

import com.dshmobile.core.json.JsonObject

/** Client-side view filter only under (full authorized delivery); never resets the global cursor. */
data class StreamScope(
    val workspaceScope: String = "all",
    val archived: String = "all",
    val workspaceId: String? = null,
)

data class StreamSince(val eventEpoch: String, val streamRevision: Long)

data class StreamSessionSummary(
    val sessionId: String,
    val updatedAt: Long,
    val title: String? = null,
    val running: Boolean? = null,
    val agentAvailable: Boolean? = null,
    val archived: Boolean? = null,
    val workspaceId: String? = null,
    val workspaceTitle: String? = null,
    val workspacePath: String? = null,
)

data class StreamSessionEvent(
    val eventId: String,
    val eventEpoch: String,
    val streamRevision: Long,
    val sessionRevision: Long,
    val sessionId: String,
    val type: String,
    val v: Int = 1,
    val session: StreamSessionSummary? = null,
)

data class StreamSubscribed(
    val subscriptionId: String,
    val eventEpoch: String,
    val v: Int = 1,
    val t: String = "session.subscribed",
    /** Canonical local wire : top-level streamRevision; replay is [] and events follow via session.events. */
    val streamRevision: Long? = null,
    /** Contract-draft compatibility only; if both present MUST equal streamRevision. */
    val watermarkStreamRevision: Long? = null,
    val replay: List<StreamSessionEvent> = emptyList(),
    val replayPending: Boolean? = null,
    val leaseSec: Long? = null,
)

data class StreamEventsFrame(
    val subscriptionId: String,
    val eventEpoch: String,
    val events: List<StreamSessionEvent>,
    val v: Int = 1,
    val t: String = "session.events",
    /** canonical wire field */
    val deliveryId: String? = null,
    /** optional 0.4.x legacy alias; when both present MUST equal deliveryId */
    val batchId: String? = null,
)

data class StreamSubscribeRequest(
    val requestId: String,
    val scope: StreamScope,
    val since: StreamSince?,
    val maxBatch: Int = 64,
    val ackMode: String = "batch",
    val v: Int = 1,
    val t: String = "session.subscribe",
)

data class StreamUnsubscribeRequest(
    val requestId: String,
    val subscriptionId: String,
    val v: Int = 1,
    val t: String = "session.unsubscribe",
)

data class StreamAckRequest(
    val requestId: String,
    val subscriptionId: String,
    val eventEpoch: String,
    val throughStreamRevision: Long,
    val v: Int = 1,
    val t: String = "session.event.ack",
)

/** Local platform UI state: never overwritten by session events / snapshot / gap / delete / revoke. */
data class StreamLocalUiState(
    val pinned: Boolean? = null,
    val manualOrder: Int? = null,
    val unread: Int? = null,
    val expanded: Boolean? = null,
)

data class StreamConfig(
    val scope: StreamScope = StreamScope(),
    val maxBatch: Int = 64,
    /** Effective plaintext JSON byte cap for one inbound session.events frame (capability clamped). */
    val maxBatchBytes: Int = 65_536,
    val maxUnacked: Int = 128,
    val dedupeWindow: Int = 1024,
    val leaseMs: Long = 120_000,
    val ackTimeoutMs: Long = 30_000,
    val backoffBaseMs: Long = 1_000,
    val backoffMaxMs: Long = 60_000,
    val backoffJitter: Double = 0.2,
    val pollIntervalMs: Long = 15_000,
    val random: () -> Double = { Math.random() },
)

data class StreamView(
    val status: String,
    val eventEpoch: String,
    val streamRevision: Long,
    val ackedThrough: Long,
    val pendingAckThrough: Long,
    val subscriptionId: String?,
    val scope: StreamScope,
    val needsSnapshot: Boolean,
    val replayPending: Boolean,
    val gapReason: String?,
    val revoked: Boolean,
    val fallbackPolling: Boolean,
    val eventStreamSupported: Boolean,
    val transportMode: String,
    val reconnectAttempt: Int,
    val leaseUntilMs: Long,
    val sessions: List<StreamSessionSummary>,
    val localUi: Map<String, StreamLocalUiState>,
    val seenEventIds: Int,
    val lastError: String?,
)

data class SnapshotOutcome(val status: String, val epochChanged: Boolean = false)

data class ScopeOutcome(
    val status: String = "ok",
    val localOnly: Boolean = true,
    val resubscribeRequired: Boolean = false,
)

data class SubscribedOutcome(
    val status: String,
    val replayed: Int? = null,
    val replayExpected: Boolean? = null,
    val replayPending: Boolean? = null,
    val eventEpoch: String? = null,
    val reason: String? = null,
    val needSnapshot: Boolean? = null,
)

data class BatchResult(
    val status: String,
    val applied: Int? = null,
    val duplicates: Int? = null,
    val staleSession: Int? = null,
    val throughStreamRevision: Long? = null,
    val reason: String? = null,
    val expected: Long? = null,
    val got: Long? = null,
    val batchApplied: Boolean? = null,
    val needSnapshot: Boolean? = null,
    val eventEpoch: String? = null,
)

data class AckOutcome(
    val status: String,
    val throughStreamRevision: Long? = null,
    val needSnapshot: Boolean? = null,
)

data class ActionHint(
    val action: String,
    val reason: String? = null,
    val delayMs: Long? = null,
    val since: StreamSince? = null,
    val snapshotRequired: Boolean? = null,
    val throughStreamRevision: Long? = null,
)

data class RevokeOutcome(
    val status: String = "revoked",
    val cleared: Boolean = true,
    val clientAckAdvanced: Boolean = false,
)

data class KeepaliveOutcome(val status: String, val leaseUntilMs: Long? = null)

data class BridgeAckOutcome(
    val status: String = "bridge_acked",
    val clientAckAdvanced: Boolean = false,
    val ackedThrough: Long,
    val pendingAckThrough: Long,
    val deliveryId: String,
)

data class TransportModeOutcome(val mode: String, val cursorPreserved: Boolean = true)

/** Real E2EE channel port: outer frame {v:1,t:'e2e',to,seq,kid,n,ct}; open() returns null on tamper/wrong target/key/replay. */
interface E2eeChannelPort {
    fun seal(to: String, inner: JsonObject): JsonObject
    fun open(frame: JsonObject, expectedTo: String): JsonObject?
}

sealed interface RealReceiveResult {
    data class Subscribed(
        val replayed: Int,
        val replayExpected: Boolean,
        val replayPending: Boolean,
    ) : RealReceiveResult

    data class Events(val result: BatchResult) : RealReceiveResult
    data class Gap(val reason: String) : RealReceiveResult
    data class Ack(val result: AckOutcome) : RealReceiveResult
    data class Error(val code: String, val action: ActionHint?) : RealReceiveResult

    /** session.unsubscribed received: status is unsubscribed / no_subscription / revoked. */
    data class Unsubscribed(val status: String) : RealReceiveResult
    data class Invalid(val detail: String?) : RealReceiveResult
}

/** Client-side bounded inbound queue: backpressure never silently drops existing items. */
class BoundedClientQueue<T>(val maxItems: Int) {
    data class PushResult(val ok: Boolean, val reason: String?, val size: Int, val dropped: Int)

    private val items = ArrayDeque<T>()

    init {
        require(maxItems > 0) { "maxItems must be positive integer" }
    }

    val size: Int get() = items.size

    fun push(item: T): PushResult {
        if (items.size >= maxItems) return PushResult(false, "backpressure", items.size, 0)
        items.addLast(item)
        return PushResult(true, null, items.size, 0)
    }

    fun drain(): List<T> {
        val out = items.toList()
        items.clear()
        return out
    }

    fun clear(): List<T> = drain()
}
