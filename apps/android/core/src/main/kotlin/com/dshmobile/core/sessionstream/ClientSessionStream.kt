// P2 0.4.0 ClientSessionStream (Android) — port of clients-shared/src/client-core.ts +
// real-protocol-client.ts into the product :core module. Default OFF via SessionEventsFeature.
// Semantics: full authorized delivery; global streamRevision is the only replay/ack cursor;
// scope is a client-side filter only; client ack advances replay/GC; bridge ack is transport-only;
// epoch/gap require explicit snapshot+resubscribe; revoke hard-clears but keeps local UI.
package com.dshmobile.core.sessionstream

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject

class ClientSessionStream(
    private val deviceId: String,
    partial: StreamConfig = StreamConfig(),
) {
    val config: StreamConfig = StreamConfig(
        scope = partial.scope,
        maxBatch = partial.maxBatch,
        maxBatchBytes = partial.maxBatchBytes,
        maxUnacked = partial.maxUnacked,
        dedupeWindow = partial.dedupeWindow,
        leaseMs = partial.leaseMs,
        ackTimeoutMs = partial.ackTimeoutMs,
        backoffBaseMs = partial.backoffBaseMs,
        backoffMaxMs = partial.backoffMaxMs,
        backoffJitter = partial.backoffJitter,
        pollIntervalMs = partial.pollIntervalMs,
        random = partial.random,
    )

    private val target: String = "d:$deviceId"

    private var status: String = "idle"
    private var epoch: String = ""
    private var streamRevision: Long = -1
    private var ackedThrough: Long = -1
    private var pendingAckThrough: Long = -1
    private var subscriptionId: String? = null
    private var serverWatermark: Long = -1
    private var needsSnapshot: Boolean = false
    private var replayPending: Boolean = false
    private var gapReason: String? = null
    private var revoked: Boolean = false
    private var fallbackPolling: Boolean = false
    private var eventStreamSupported: Boolean = true
    private var transportMode: String = "relay"
    private var reconnectAttempt: Int = 0
    private var subscribeAttempt: Int = 0
    private var subscribeInFlight: Boolean = false
    private var leaseUntilMs: Long = 0
    private var lastAckSentAt: Long = 0
    private var lastEventAt: Long = 0
    private var ackTimedOut: Boolean = false
    private var ackInFlightThrough: Long? = null
    private var ackInFlightRequestId: String? = null
    private var nextPollAtMs: Long = 0
    private var lastError: String? = null
    private var lastDeliveryId: String? = null
    private var scope: StreamScope = partial.scope

    private val sessions = LinkedHashMap<String, StreamSessionSummary>()
    private val sessionRevisions = HashMap<String, Long>()
    private val seenSet = HashSet<String>()
    private val seenOrder = ArrayDeque<String>()
    private val localUi = LinkedHashMap<String, StreamLocalUiState>()
    /** Events applied by the most recent receive call (stale/duplicate events are never included). */
    private val appliedEvents = ArrayList<StreamSessionEvent>()

    private fun copyScope(s: StreamScope): StreamScope = s.copy()

    private fun addSeen(id: String) {
        if (seenSet.contains(id)) return
        seenSet.add(id)
        seenOrder.addLast(id)
        while (seenOrder.size > config.dedupeWindow) {
            val old = seenOrder.removeFirst()
            seenSet.remove(old)
        }
    }

    private fun renewLease(now: Long) {
        if (subscriptionId != null) leaseUntilMs = now + config.leaseMs
    }

    private fun since(): StreamSince? =
        if (epoch.isEmpty()) null else StreamSince(eventEpoch = epoch, streamRevision = streamRevision)

    private fun enterGap(reason: String, needSnapshot: Boolean) {
        gapReason = reason
        needsSnapshot = needSnapshot
        replayPending = false
        subscriptionId = null
        leaseUntilMs = 0
        subscribeInFlight = false
        ackInFlightThrough = null
        ackInFlightRequestId = null
        status = if (fallbackPolling) "polling_fallback" else "recovering"
    }

    private fun clearSubscription() {
        subscriptionId = null
        leaseUntilMs = 0
        subscribeInFlight = false
        ackInFlightThrough = null
        ackInFlightRequestId = null
    }

    // ---- snapshot / scope / local UI ----

    /** Explicit snapshot after session.list(opt-in cursor). Epoch change resets epoch-scoped state; local UI preserved. */
    @Synchronized
    fun applySnapshot(
        epoch: String,
        streamRevision: Long,
        rows: List<StreamSessionSummary>,
        force: Boolean = false,
    ): SnapshotOutcome {
        if (revoked) return SnapshotOutcome("revoked")
        if (epoch.isEmpty() || streamRevision < -1) return SnapshotOutcome("invalid_argument")
        if (this.epoch == epoch && streamRevision < this.streamRevision && !force) {
            return SnapshotOutcome("stale_snapshot")
        }
        val epochChanged = this.epoch.isNotEmpty() && this.epoch != epoch
        this.epoch = epoch
        this.streamRevision = streamRevision
        this.ackedThrough = streamRevision
        this.pendingAckThrough = streamRevision
        this.serverWatermark = streamRevision
        sessions.clear()
        for (row in rows) {
            if (safeSession(row)) sessions[row.sessionId] = row.copy()
        }
        sessionRevisions.clear()
        seenSet.clear()
        seenOrder.clear()
        clearSubscription()
        subscribeAttempt = 0
        reconnectAttempt = 0
        needsSnapshot = false
        replayPending = false
        gapReason = null
        lastError = null
        ackTimedOut = false
        lastEventAt = 0
        lastAckSentAt = 0
        status = if (fallbackPolling) "polling_fallback" else "snapshot_ready"
        return SnapshotOutcome("snapshot_applied", epochChanged)
    }

    /** scope is client-side UI filter only; no cursor/subscription reset. */
    @Synchronized
    fun setScopeFilter(scope: StreamScope): ScopeOutcome {
        this.scope = copyScope(scope)
        return ScopeOutcome()
    }

    @Synchronized
    fun getVisibleSessions(scope: StreamScope = this.scope): List<StreamSessionSummary> {
        val out = ArrayList<StreamSessionSummary>()
        for (s in sessions.values) {
            if (scope.archived == "active" && s.archived == true) continue
            if (scope.archived == "archived" && s.archived != true) continue
            if (scope.workspaceId != null && s.workspaceId != scope.workspaceId) continue
            if (scope.workspaceId == null && scope.workspaceScope == "phone" && s.workspaceId != "phone") continue
            if (scope.workspaceId == null && scope.workspaceScope == "pc" && s.workspaceId == "phone") continue
            out.add(s)
        }
        return out
    }

    @Synchronized
    fun setLocalUi(sessionId: String, state: StreamLocalUiState) {
        val cur = localUi[sessionId] ?: StreamLocalUiState()
        localUi[sessionId] = StreamLocalUiState(
            pinned = state.pinned ?: cur.pinned,
            manualOrder = state.manualOrder ?: cur.manualOrder,
            unread = state.unread ?: cur.unread,
            expanded = state.expanded ?: cur.expanded,
        )
    }

    // ---- subscribe ----

    /** Single active subscription; refuses while needsSnapshot, polling fallback, active, or in-flight (anti-storm). */
    @Synchronized
    fun buildSubscribeRequest(requestId: String): StreamSubscribeRequest? {
        if (requestId.isEmpty()) return null
        if (revoked || fallbackPolling || !eventStreamSupported) return null
        if (needsSnapshot || status == "auth_blocked" || status == "idle" || status == "polling_fallback") return null
        if (subscriptionId != null || subscribeInFlight) return null
        if (epoch.isEmpty() || streamRevision < -1) return null
        subscribeInFlight = true
        subscribeAttempt += 1
        status = "subscribing"
        return StreamSubscribeRequest(
            requestId = requestId,
            scope = copyScope(scope),
            since = since(),
            maxBatch = config.maxBatch,
            ackMode = "batch",
        )
    }

    @Synchronized
    fun buildUnsubscribeRequest(requestId: String): StreamUnsubscribeRequest? {
        if (revoked || subscriptionId == null || requestId.isEmpty()) return null
        return StreamUnsubscribeRequest(requestId = requestId, subscriptionId = subscriptionId!!)
    }

    @Synchronized
    fun onUnsubscribed(): ActionHint {
        clearSubscription()
        replayPending = false
        if (revoked) return ActionHint(action = "revoked")
        status = if (needsSnapshot) "recovering" else "snapshot_ready"
        return ActionHint(action = "idle")
    }

    @Synchronized
    fun onSubscribed(msg: StreamSubscribed, now: Long = System.currentTimeMillis()): SubscribedOutcome {
        appliedEvents.clear()
        if (revoked) return SubscribedOutcome("revoked")
        if (msg.v != 1 || msg.t != "session.subscribed" || msg.subscriptionId.isEmpty() || msg.eventEpoch.isEmpty()) {
            return SubscribedOutcome("invalid_argument")
        }
        val wm = msg.watermarkStreamRevision
        val top = msg.streamRevision
        if (wm != null && top != null && wm != top) {
            return SubscribedOutcome("invalid_argument", reason = "watermark_mismatch")
        }
        val latest = wm ?: top
        if (latest == null || latest < -1) return SubscribedOutcome("invalid_argument")
        val serverLatest = latest
        if (epoch.isEmpty()) return SubscribedOutcome("snapshot_required", needSnapshot = true)
        if (msg.eventEpoch != epoch) {
            enterGap("epoch_changed", true)
            return SubscribedOutcome("epoch_mismatch", eventEpoch = msg.eventEpoch, needSnapshot = true)
        }
        if (needsSnapshot) return SubscribedOutcome("snapshot_required", needSnapshot = true)
        if (serverLatest < streamRevision) {
            enterGap("invalid_revision", true)
            return SubscribedOutcome("gap", reason = "invalid_revision", needSnapshot = true)
        }
        subscriptionId = msg.subscriptionId
        serverWatermark = serverLatest
        status = "live"
        needsSnapshot = false
        gapReason = null
        subscribeInFlight = false
        reconnectAttempt = 0
        val leaseSec = msg.leaseSec
        leaseUntilMs = now + if (leaseSec != null && leaseSec > 0) leaseSec * 1000 else config.leaseMs
        lastEventAt = now
        var replayed = 0
        if (msg.replay.isNotEmpty()) {
            val r = applyEvents(msg.replay, now)
            if (r.status != "applied" && r.status != "stale_session" && r.status != "duplicate" && r.status != "stale_revision") {
                enterGap(if (r.status == "gap") r.reason ?: "invalid_batch" else "invalid_batch", true)
                return if (r.status == "epoch_mismatch") {
                    SubscribedOutcome("epoch_mismatch", eventEpoch = this.epoch)
                } else {
                    SubscribedOutcome(
                        status = if (r.status == "invalid_event") "invalid_event" else "gap",
                        reason = r.reason ?: r.status,
                        needSnapshot = true,
                    )
                }
            }
            replayed = r.applied ?: 0
        }
        // subscribed.replay is empty; replayPending=true means events arrive via bounded session.events batches.
        replayPending = msg.replayPending == true || (msg.replayPending != false && streamRevision < serverWatermark)
        return SubscribedOutcome(
            status = "subscribed",
            replayed = replayed,
            replayExpected = replayPending || streamRevision < serverWatermark,
            replayPending = replayPending,
        )
    }

    // ---- events ----

    @Synchronized
    fun onEvents(frame: StreamEventsFrame, now: Long = System.currentTimeMillis()): BatchResult {
        appliedEvents.clear()
        if (revoked) return BatchResult("revoked")
        if (frame.v != 1 || frame.t != "session.events") return BatchResult("invalid_batch", reason = "invalid_frame")
        if (subscriptionId == null || status != "live") return BatchResult("not_subscribed")
        if (frame.subscriptionId != subscriptionId) return BatchResult("stale_subscription")
        if (frame.eventEpoch != epoch) return BatchResult("epoch_mismatch", eventEpoch = frame.eventEpoch)
        if (frame.deliveryId != null && frame.batchId != null && frame.deliveryId != frame.batchId) {
            return BatchResult("invalid_batch", reason = "deliveryId_batchId_mismatch", batchApplied = false)
        }
        if (frame.events.size > config.maxBatch) {
            enterGap("overflow", true)
            return BatchResult(
                status = "gap", reason = "overflow", batchApplied = false, needSnapshot = true,
                expected = streamRevision + 1, got = streamRevision + frame.events.size + 1,
            )
        }
        val canonicalDeliveryId = frame.deliveryId ?: frame.batchId
        if (canonicalDeliveryId != null) lastDeliveryId = canonicalDeliveryId
        return applyEvents(frame.events, now)
    }

    private fun applyEvents(events: List<StreamSessionEvent>, now: Long): BatchResult {
        if (revoked) return BatchResult("revoked")
        var shadowStream = streamRevision
        val shadowSession = HashMap(sessionRevisions)
        val shadowSeen = HashSet(seenSet)
        val applicable = ArrayList<StreamSessionEvent>()
        val newSeenIds = ArrayList<String>()
        var duplicates = 0
        var staleSession = 0
        for (raw in events) {
            if (!validEventShape(raw)) {
                return BatchResult("invalid_event", reason = "invalid_shape", batchApplied = false, needSnapshot = true)
            }
            if (raw.eventEpoch != epoch) {
                return BatchResult("epoch_mismatch", eventEpoch = raw.eventEpoch, batchApplied = false)
            }
            val id = raw.eventId
            if (shadowSeen.contains(id) || raw.streamRevision <= shadowStream) {
                duplicates += 1
                continue
            }
            if (raw.streamRevision != shadowStream + 1) {
                enterGap("stream_gap", true)
                return BatchResult(
                    status = "gap", reason = "stream_gap", batchApplied = false, needSnapshot = true,
                    expected = shadowStream + 1, got = raw.streamRevision,
                    duplicates = duplicates, staleSession = staleSession,
                )
            }
            val lastSessionRev = shadowSession[raw.sessionId] ?: -1L
            if (raw.sessionRevision <= lastSessionRev) {
                // New global revision but stale session state: consume global cursor, do not overwrite session.
                staleSession += 1
                shadowStream = raw.streamRevision
                shadowSeen.add(id)
                newSeenIds.add(id)
                continue
            }
            applicable.add(raw)
            shadowStream = raw.streamRevision
            shadowSession[raw.sessionId] = raw.sessionRevision
            shadowSeen.add(id)
            newSeenIds.add(id)
        }
        if (applicable.isEmpty() && staleSession == 0) {
            return BatchResult(
                status = if (duplicates > 0) "duplicate" else "stale_revision",
                applied = 0, duplicates = duplicates, staleSession = 0,
                throughStreamRevision = streamRevision, batchApplied = false,
            )
        }
        if (shadowStream - ackedThrough > config.maxUnacked) {
            enterGap("slow_consumer", true)
            return BatchResult(
                status = "gap", reason = "slow_consumer", batchApplied = false, needSnapshot = true,
                expected = streamRevision + 1, got = shadowStream, duplicates = duplicates, staleSession = staleSession,
            )
        }
        for (e in applicable) {
            if (e.type == "session.delete") {
                sessions.remove(e.sessionId)
            } else {
                val s = e.session
                if (s != null) sessions[e.sessionId] = s.copy()
            }
        }
        appliedEvents.addAll(applicable)
        for (id in newSeenIds) addSeen(id)
        sessionRevisions.clear()
        sessionRevisions.putAll(shadowSession)
        streamRevision = shadowStream
        serverWatermark = maxOf(serverWatermark, shadowStream)
        if (streamRevision >= serverWatermark) replayPending = false
        pendingAckThrough = maxOf(pendingAckThrough, shadowStream)
        lastEventAt = now
        renewLease(now)
        ackTimedOut = false
        if (applicable.isEmpty()) {
            return BatchResult(
                status = "stale_session", applied = 0, duplicates = duplicates, staleSession = staleSession,
                throughStreamRevision = shadowStream, batchApplied = true,
            )
        }
        return BatchResult(
            status = "applied", applied = applicable.size, duplicates = duplicates, staleSession = staleSession,
            throughStreamRevision = shadowStream, batchApplied = true,
        )
    }

    // ---- ack ----

    /** Client ack (application-level) is the authority; onBridgeDeliveryAcked never advances these cursors. */
    @Synchronized
    fun buildAckRequest(
        requestId: String,
        through: Long? = null,
        now: Long = System.currentTimeMillis(),
    ): StreamAckRequest? {
        if (revoked || subscriptionId == null || epoch.isEmpty()) return null
        val rev = through ?: pendingAckThrough
        if (rev < 0 || rev <= ackedThrough || rev > streamRevision || rev > pendingAckThrough) return null
        if (requestId.isEmpty()) return null
        ackInFlightThrough = rev
        ackInFlightRequestId = requestId
        lastAckSentAt = now
        ackTimedOut = false
        renewLease(now)
        return StreamAckRequest(
            requestId = requestId, subscriptionId = subscriptionId!!, eventEpoch = epoch,
            throughStreamRevision = rev,
        )
    }

    @Synchronized
    fun onAckResult(result: String, requestId: String? = null, now: Long = 0): AckOutcome {
        if (revoked) return AckOutcome("revoked")
        if (result.isEmpty()) return AckOutcome("invalid_argument")
        if (requestId != null && ackInFlightRequestId != null && requestId != ackInFlightRequestId) {
            return AckOutcome("invalid_argument")
        }
        val sent = ackInFlightThrough
            ?: return AckOutcome(if (result == "duplicate_ack") "duplicate_ack" else "invalid_argument")
        if (result == "acked" || result == "duplicate_ack") {
            ackedThrough = maxOf(ackedThrough, sent)
            ackInFlightThrough = null
            ackInFlightRequestId = null
            ackTimedOut = false
            if (now > 0) renewLease(now)
            return AckOutcome(result, throughStreamRevision = ackedThrough)
        }
        ackInFlightThrough = null
        ackInFlightRequestId = null
        if (result == "revoked") {
            onRevoke()
            return AckOutcome("revoked")
        }
        if (result == "invalid_ack" || result == "epoch_mismatch" || result == "invalid_subscription") {
            val reason = when (result) {
                "epoch_mismatch" -> "epoch_changed"
                "invalid_subscription" -> "no_subscription"
                else -> "invalid_revision"
            }
            enterGap(reason, true)
            return AckOutcome(result, needSnapshot = true)
        }
        return AckOutcome(result)
    }

    /** Bridge ack is transport-level only (release bridge/loopback queue), never client ack/replay GC. */
    @Synchronized
    fun onBridgeDeliveryAcked(deliveryId: String): BridgeAckOutcome =
        BridgeAckOutcome(
            ackedThrough = ackedThrough, pendingAckThrough = pendingAckThrough, deliveryId = deliveryId,
        )

    // ---- gap / error / capability ----

    @Synchronized
    fun onGap(reason: String, @Suppress("UNUSED_PARAMETER") now: Long = System.currentTimeMillis()): ActionHint {
        if (revoked) return ActionHint(action = "revoked")
        enterGap(reason, true)
        return ActionHint(action = "snapshot_then_subscribe", reason = reason, snapshotRequired = true, since = null)
    }

    @Synchronized
    fun onError(code: String, now: Long = 0, retryAfterMs: Long? = null): ActionHint {
        if (revoked) return ActionHint(action = "revoked")
        lastError = code
        when (code) {
            "unsupported", "session_events_disabled" -> {
                eventStreamSupported = false
                fallbackPolling = true
                clearSubscription()
                needsSnapshot = false
                replayPending = false
                gapReason = null
                status = "polling_fallback"
                nextPollAtMs = now + config.pollIntervalMs
                return ActionHint(action = "poll_fallback", reason = code, delayMs = config.pollIntervalMs)
            }
            "unauthenticated", "forbidden" -> {
                clearSubscription()
                replayPending = false
                status = "auth_blocked"
                return ActionHint(action = "reauth", reason = code, snapshotRequired = false)
            }
            "invalid_argument", "not_found" -> {
                enterGap("no_subscription", true)
                return ActionHint(action = "snapshot_then_subscribe", reason = code, snapshotRequired = true)
            }
            "limit_exceeded", "rate_limited" -> {
                clearSubscription()
                status = "recovering"
                needsSnapshot = false
                // Only a positive safe integer in 1..86_400_000 is honored; anything else -> backoff.
                val cleanRetry = retryAfterMs?.takeIf { it in 1..86_400_000L }
                val delayMs = cleanRetry ?: backoffDelay(1)
                return ActionHint(
                    action = "backoff_retry", reason = code, delayMs = delayMs,
                    snapshotRequired = false, since = since(),
                )
            }
            "invalid_revision", "resync_required", "gap" -> {
                val reason = if (code == "invalid_revision") "invalid_revision" else "stream_gap"
                enterGap(reason, true)
                return ActionHint(action = "snapshot_then_subscribe", reason = code, snapshotRequired = true)
            }
            "revoked" -> {
                onRevoke()
                return ActionHint(action = "revoked", reason = code)
            }
            else -> return ActionHint(action = "ignore", reason = code)
        }
    }

    @Synchronized
    fun onCapability(available: Boolean, now: Long = 0): ActionHint {
        if (revoked) return ActionHint(action = "revoked")
        if (!available) {
            val was = fallbackPolling
            eventStreamSupported = false
            fallbackPolling = true
            clearSubscription()
            replayPending = false
            status = "polling_fallback"
            nextPollAtMs = now + config.pollIntervalMs
            return ActionHint(
                action = "poll_fallback", reason = if (was) "already_fallback" else "capability_missing",
                delayMs = config.pollIntervalMs,
            )
        }
        eventStreamSupported = true
        if (fallbackPolling) {
            fallbackPolling = false
            needsSnapshot = true
            replayPending = false
            gapReason = null
            status = "recovering"
            return ActionHint(action = "snapshot_then_subscribe", reason = "capability_reenabled", snapshotRequired = true)
        }
        return ActionHint(action = "none")
    }

    @Synchronized
    fun pollDue(now: Long): Boolean {
        if (!fallbackPolling || status != "polling_fallback") return false
        if (now < nextPollAtMs) return false
        nextPollAtMs = now + config.pollIntervalMs
        return true
    }

    @Synchronized
    fun tick(now: Long): ActionHint {
        if (revoked) return ActionHint(action = "revoked")
        if (status == "live" && subscriptionId != null && leaseUntilMs > 0 && now > leaseUntilMs) {
            clearSubscription()
            status = "recovering"
            needsSnapshot = false
            gapReason = "lease_expired"
            return ActionHint(action = "resubscribe", reason = "lease_expired", since = since(), snapshotRequired = false)
        }
        if (status == "live" && pendingAckThrough > ackedThrough) {
            val baseline = if (ackInFlightThrough != null) lastAckSentAt else lastEventAt
            if (!ackTimedOut && now - baseline > config.ackTimeoutMs) {
                ackTimedOut = true
                ackInFlightThrough = null
                ackInFlightRequestId = null
                return ActionHint(
                    action = "ack_timeout", throughStreamRevision = pendingAckThrough, reason = "ack_timeout",
                )
            }
        }
        return ActionHint(action = "none")
    }

    @Synchronized
    fun keepalive(now: Long): KeepaliveOutcome {
        if (revoked || status != "live" || subscriptionId == null) return KeepaliveOutcome("not_live")
        leaseUntilMs = now + config.leaseMs
        return KeepaliveOutcome("alive", leaseUntilMs = leaseUntilMs)
    }

    /** Ordinary network disconnect: retain sessions/cursor/dedupe/local UI; reconnect with since (no snapshot). */
    @Synchronized
    fun onDisconnect(now: Long = System.currentTimeMillis(), reason: String = "transport_down"): ActionHint {
        if (revoked) return ActionHint(action = "revoked")
        clearSubscription()
        if (fallbackPolling || status == "polling_fallback") {
            status = "polling_fallback"
            nextPollAtMs = now + config.pollIntervalMs
            return ActionHint(action = "poll_only", reason = reason, delayMs = config.pollIntervalMs, snapshotRequired = false)
        }
        if (status == "auth_blocked") return ActionHint(action = "reauth", reason = reason)
        status = "recovering"
        reconnectAttempt += 1
        val delayMs = backoffDelay(reconnectAttempt)
        return ActionHint(
            action = if (needsSnapshot) "snapshot_then_subscribe" else "reconnect",
            reason = reason, delayMs = delayMs, since = since(), snapshotRequired = needsSnapshot,
        )
    }

    fun backoffDelay(attempt: Int): Long {
        val n = maxOf(1, attempt)
        val raw = minOf(config.backoffMaxMs.toDouble(), config.backoffBaseMs * Math.pow(2.0, (n - 1).toDouble()))
        val factor = 1 + config.backoffJitter * (2 * config.random() - 1)
        return maxOf(0L, minOf(config.backoffMaxMs, Math.round(raw * factor)))
    }

    @Synchronized
    fun onRevoke(): RevokeOutcome {
        revoked = true
        status = "revoked"
        subscriptionId = null
        clearSubscription()
        sessions.clear()
        sessionRevisions.clear()
        seenSet.clear()
        seenOrder.clear()
        ackedThrough = -1
        pendingAckThrough = -1
        gapReason = "revoked"
        needsSnapshot = true
        replayPending = false
        lastError = "revoked"
        lastDeliveryId = null
        return RevokeOutcome()
    }

    /** New pairing/authorization record: old cursors/queues/device state must not be reused. */
    @Synchronized
    fun resetForNewPairing() {
        status = "idle"
        epoch = ""
        streamRevision = -1
        ackedThrough = -1
        pendingAckThrough = -1
        serverWatermark = -1
        needsSnapshot = false
        replayPending = false
        gapReason = null
        revoked = false
        fallbackPolling = false
        eventStreamSupported = true
        reconnectAttempt = 0
        subscribeAttempt = 0
        lastError = null
        ackTimedOut = false
        lastDeliveryId = null
        clearSubscription()
        sessions.clear()
        sessionRevisions.clear()
        seenSet.clear()
        seenOrder.clear()
        localUi.clear()
    }

    @Synchronized
    fun setTransportMode(mode: String): TransportModeOutcome {
        transportMode = mode
        return TransportModeOutcome(mode)
    }

    @Synchronized
    fun getLastDeliveryId(): String? = lastDeliveryId

    /** Events applied by the most recent receive call; stale/duplicate events are excluded. */
    @Synchronized
    fun consumeLastAppliedEvents(): List<StreamSessionEvent> {
        val out = appliedEvents.toList()
        appliedEvents.clear()
        return out
    }

    @Synchronized
    fun view(): StreamView = StreamView(
        status = status,
        eventEpoch = epoch,
        streamRevision = streamRevision,
        ackedThrough = ackedThrough,
        pendingAckThrough = pendingAckThrough,
        subscriptionId = subscriptionId,
        scope = copyScope(scope),
        needsSnapshot = needsSnapshot,
        replayPending = replayPending,
        gapReason = gapReason,
        revoked = revoked,
        fallbackPolling = fallbackPolling,
        eventStreamSupported = eventStreamSupported,
        transportMode = transportMode,
        reconnectAttempt = reconnectAttempt,
        leaseUntilMs = leaseUntilMs,
        sessions = sessions.values.map { it.copy() },
        localUi = localUi.mapValues { it.value.copy() },
        seenEventIds = seenSet.size,
        lastError = lastError,
    )

    // ---- real channel: sealSubscribe / sealAck / receiveEncrypted / receiveInner ----

    @Synchronized
    fun sealSubscribe(channel: E2eeChannelPort, requestId: String, @Suppress("UNUSED_PARAMETER") now: Long = 0): JsonObject? {
        val req = buildSubscribeRequest(requestId) ?: return null
        val inner = jsonObject {
            put("v", 1)
            put("t", "session.subscribe")
            put("scope", scopeToJson(req.scope))
            val s = req.since
            if (s != null) {
                put("since", jsonObject {
                    put("eventEpoch", s.eventEpoch)
                    put("streamRevision", s.streamRevision)
                })
            }
        }
        return channel.seal(target, inner)
    }

    @Synchronized
    fun sealAck(channel: E2eeChannelPort, requestId: String, through: Long? = null, now: Long = 0): JsonObject? {
        val req = buildAckRequest(requestId, through, now) ?: return null
        val inner = jsonObject {
            put("v", 1)
            put("t", "session.event.ack")
            put("subscriptionId", req.subscriptionId)
            put("throughStreamRevision", req.throughStreamRevision)
        }
        return channel.seal(target, inner)
    }

    @Synchronized
    fun sealUnsubscribe(channel: E2eeChannelPort, requestId: String): JsonObject? {
        buildUnsubscribeRequest(requestId) ?: return null
        // Minimal frozen outbound shape: {v:1,t:'session.unsubscribe'} (no subscriptionId).
        val inner = jsonObject {
            put("v", 1)
            put("t", "session.unsubscribe")
        }
        return channel.seal(target, inner)
    }

    @Synchronized
    fun receiveEncrypted(channel: E2eeChannelPort, frame: JsonObject, now: Long = 0): RealReceiveResult {
        val inner = try {
            channel.open(frame, target)
        } catch (e: Exception) {
            return RealReceiveResult.Invalid("open_failed")
        }
        if (inner == null) return RealReceiveResult.Invalid("decrypt_or_replay_rejected")
        return receiveInner(inner, now)
    }

    /** Map decrypted inner message (real local protocol shape) to the shared client state machine. */
    @Synchronized
    fun receiveInner(inner: JsonObject, now: Long = 0): RealReceiveResult {
        appliedEvents.clear()
        if (inner.intOrNull("v") != 1) return RealReceiveResult.Invalid("invalid_inner")
        val t = inner.stringOrNull("t") ?: return RealReceiveResult.Invalid("invalid_inner")
        when (t) {
            "session.subscribed" -> {
                val subscriptionId = inner.stringOrNull("subscriptionId")
                val eventEpoch = inner.stringOrNull("eventEpoch")
                val streamRev = inner.longOrNull("streamRevision")
                val replay = inner["replay"] as? JsonArray
                if (subscriptionId == null || eventEpoch == null || streamRev == null || replay == null) {
                    return RealReceiveResult.Invalid("invalid_subscribed")
                }
                var watermarkRevision: Long? = null
                val watermark = inner["watermark"]
                if (watermark != null) {
                    val w = watermark as? JsonObject
                    val wr = w?.longOrNull("streamRevision")
                    if (wr == null || wr != streamRev) return RealReceiveResult.Invalid("watermark_mismatch")
                    watermarkRevision = wr
                }
                val limits = inner["limits"] as? JsonObject
                val leaseSec = limits?.longOrNull("leaseSec")
                val msg = StreamSubscribed(
                    subscriptionId = subscriptionId,
                    eventEpoch = eventEpoch,
                    streamRevision = streamRev,
                    watermarkStreamRevision = watermarkRevision,
                    replay = replay.items.map { parseEvent(it) ?: invalidMarker() },
                    replayPending = inner.boolOrNull("replayPending"),
                    leaseSec = leaseSec,
                )
                val r = onSubscribed(msg, now)
                return when (r.status) {
                    "subscribed" -> RealReceiveResult.Subscribed(
                        replayed = r.replayed ?: 0,
                        replayExpected = r.replayExpected ?: false,
                        replayPending = r.replayPending ?: false,
                    )
                    "gap", "epoch_mismatch", "snapshot_required" -> RealReceiveResult.Gap(r.reason ?: r.status)
                    "revoked" -> RealReceiveResult.Error("revoked", null)
                    else -> RealReceiveResult.Invalid(r.status)
                }
            }
            "session.events" -> {
                val subscriptionId = inner.stringOrNull("subscriptionId")
                val eventEpoch = inner.stringOrNull("eventEpoch")
                val events = inner["events"] as? JsonArray
                if (subscriptionId == null || eventEpoch == null || events == null) {
                    return RealReceiveResult.Invalid("invalid_events_frame")
                }
                // Effective plaintext JSON byte cap (capability-clamped config); oversize -> gap(overflow), not applied, not acked.
                val plainBytes = MiniJson.stringify(inner).toByteArray(Charsets.UTF_8).size
                if (plainBytes > config.maxBatchBytes) {
                    enterGap("overflow", true)
                    return RealReceiveResult.Events(
                        BatchResult(
                            status = "gap", reason = "overflow", batchApplied = false, needSnapshot = true,
                            expected = streamRevision + 1, got = streamRevision + events.items.size + 1,
                        ),
                    )
                }
                val dv = inner["deliveryId"]
                if (dv != null && dv !is JsonString) return RealReceiveResult.Invalid("invalid_deliveryId")
                val bv = inner["batchId"]
                if (bv != null && bv !is JsonString) return RealReceiveResult.Invalid("invalid_batchId")
                val deliveryId = (dv as? JsonString)?.value
                val batchId = (bv as? JsonString)?.value
                if (deliveryId != null && deliveryId.isEmpty()) return RealReceiveResult.Invalid("invalid_deliveryId")
                if (batchId != null && batchId.isEmpty()) return RealReceiveResult.Invalid("invalid_batchId")
                // Canonical deliveryId is required; batchId is accepted only as a 0.4.x alias when alone.
                if (deliveryId == null && batchId == null) return RealReceiveResult.Invalid("invalid_deliveryId")
                if (deliveryId != null && batchId != null && deliveryId != batchId) {
                    return RealReceiveResult.Invalid("deliveryId_batchId_mismatch")
                }
                val frame = StreamEventsFrame(
                    subscriptionId = subscriptionId, eventEpoch = eventEpoch,
                    events = events.items.map { parseEvent(it) ?: invalidMarker() },
                    deliveryId = deliveryId, batchId = batchId,
                )
                return RealReceiveResult.Events(onEvents(frame, now))
            }
            "session.events.gap", "session.gap" -> {
                val reason = inner.stringOrNull("reason") ?: "stream_gap"
                onGap(reason, now)
                return RealReceiveResult.Gap(reason)
            }
            "session.event.acked" -> {
                val status = inner.stringOrNull("status") ?: "invalid_argument"
                // Unknown status is treated as invalid_argument: no ack watermark advance.
                if (status !in ACK_STATUSES) return RealReceiveResult.Ack(AckOutcome("invalid_argument"))
                return RealReceiveResult.Ack(onAckResult(status, null, now))
            }
            "session.unsubscribed" -> {
                val status = inner.stringOrNull("status") ?: return RealReceiveResult.Invalid("invalid_unsubscribed")
                if (status !in UNSUBSCRIBE_STATUSES) return RealReceiveResult.Invalid("invalid_unsubscribed")
                if (status == "revoked") onRevoke() else onUnsubscribed()
                return RealReceiveResult.Unsubscribed(status)
            }
            "session.events.error", "session.error" -> {
                val code = inner.stringOrNull("code") ?: "unsupported"
                val action = onError(code, now, inner.longOrNull("retryAfterMs"))
                return RealReceiveResult.Error(code, action)
            }
            else -> return RealReceiveResult.Invalid("unknown_inner_t")
        }
    }

    // ---- helpers ----

    companion object {
        private val ACK_STATUSES = setOf(
            "acked", "duplicate_ack", "invalid_ack", "invalid_argument",
            "invalid_subscription", "revoked", "epoch_mismatch",
        )
        private val UNSUBSCRIBE_STATUSES = setOf("unsubscribed", "no_subscription", "revoked")
    }

    private fun safeSession(s: StreamSessionSummary): Boolean = s.sessionId.isNotEmpty() && s.updatedAt >= 0

    private fun validEventShape(e: StreamSessionEvent): Boolean {
        if (e.v != 1 || e.eventId.isEmpty() || e.eventEpoch.isEmpty() || e.sessionId.isEmpty()) return false
        if (e.streamRevision < 0 || e.sessionRevision < 0) return false
        if (e.type == "session.delete") return true
        if (e.type != "session.upsert") return false
        val s = e.session ?: return false
        return safeSession(s) && s.sessionId == e.sessionId
    }

    private fun invalidMarker(): StreamSessionEvent =
        StreamSessionEvent(
            eventId = "", eventEpoch = "", streamRevision = -1, sessionRevision = -1,
            sessionId = "", type = "", v = 0, session = null,
        )

    private fun scopeToJson(s: StreamScope): JsonObject = jsonObject {
        put("workspaceScope", s.workspaceScope)
        put("archived", s.archived)
        if (s.workspaceId != null) put("workspaceId", s.workspaceId)
    }

    private fun parseSession(v: JsonValue?): StreamSessionSummary? {
        val o = v as? JsonObject ?: return null
        val sessionId = o.stringOrNull("sessionId") ?: return null
        val updatedAt = o.longOrNull("updatedAt") ?: return null
        val s = try {
            StreamSessionSummary(
                sessionId = sessionId,
                updatedAt = updatedAt,
                title = o.optStringStrict("title"),
                running = o.optBooleanStrict("running"),
                agentAvailable = o.optBooleanStrict("agentAvailable"),
                archived = o.optBooleanStrict("archived"),
                workspaceId = o.optStringStrict("workspaceId"),
                workspaceTitle = o.optStringStrict("workspaceTitle"),
                workspacePath = o.optStringStrict("workspacePath"),
            )
        } catch (e: InvalidField) {
            return null
        }
        return if (safeSession(s)) s else null
    }

    private fun parseEvent(v: JsonValue?): StreamSessionEvent? {
        val o = v as? JsonObject ?: return null
        if (o.intOrNull("v") != 1) return null
        val eventId = o.stringOrNull("eventId")?.takeIf { it.isNotEmpty() } ?: return null
        val eventEpoch = o.stringOrNull("eventEpoch")?.takeIf { it.isNotEmpty() } ?: return null
        val sessionId = o.stringOrNull("sessionId")?.takeIf { it.isNotEmpty() } ?: return null
        val streamRev = o.longOrNull("streamRevision")?.takeIf { it >= 0 } ?: return null
        val sessionRev = o.longOrNull("sessionRevision")?.takeIf { it >= 0 } ?: return null
        val type = o.stringOrNull("type") ?: return null
        if (type == "session.delete") {
            return StreamSessionEvent(
                eventId = eventId, eventEpoch = eventEpoch, streamRevision = streamRev,
                sessionRevision = sessionRev, sessionId = sessionId, type = type,
            )
        }
        if (type != "session.upsert") return null
        val session = parseSession(o["session"]) ?: return null
        if (session.sessionId != sessionId) return null
        return StreamSessionEvent(
            eventId = eventId, eventEpoch = eventEpoch, streamRevision = streamRev,
            sessionRevision = sessionRev, sessionId = sessionId, type = type, session = session,
        )
    }

    private fun JsonObject.stringOrNull(key: String): String? = (this[key] as? JsonString)?.value
    private fun JsonObject.longOrNull(key: String): Long? =
        ((this[key] as? JsonNumber)?.raw)?.toLongOrNull()
    private fun JsonObject.intOrNull(key: String): Int? =
        ((this[key] as? JsonNumber)?.raw)?.toIntOrNull()
    private fun JsonObject.boolOrNull(key: String): Boolean? = (this[key] as? JsonBoolean)?.value

    // Presence-aware optional field checks: absent -> null; present with wrong JSON type -> failure sentinel.
    private class InvalidField : RuntimeException()

    private fun JsonObject.optStringStrict(key: String): String? {
        val v = this[key] ?: return null
        if (v is JsonString) return v.value
        throw InvalidField()
    }

    private fun JsonObject.optBooleanStrict(key: String): Boolean? {
        val v = this[key] ?: return null
        if (v is JsonBoolean) return v.value
        throw InvalidField()
    }
}
