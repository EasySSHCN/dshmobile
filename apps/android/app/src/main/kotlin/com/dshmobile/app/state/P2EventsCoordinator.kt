package com.dshmobile.app.state

import com.dshmobile.app.net.SessionEventsTransport
import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.p2channel.P2Capability
import com.dshmobile.core.p2channel.P2InnerCodec
import com.dshmobile.core.p2channel.P2OverflowException
import com.dshmobile.core.p2channel.P2SchemaException
import com.dshmobile.core.p2channel.P2SessionListCapability
import com.dshmobile.core.p2channel.SessionListEventCursor
import com.dshmobile.core.sessionstream.ClientSessionStream
import com.dshmobile.core.sessionstream.E2eeChannelPort
import com.dshmobile.core.sessionstream.RealReceiveResult
import com.dshmobile.core.sessionstream.SessionEventsCapability
import com.dshmobile.core.sessionstream.SessionEventsFeature
import com.dshmobile.core.sessionstream.StreamConfig
import com.dshmobile.core.sessionstream.StreamScope
import com.dshmobile.core.sessionstream.StreamSessionEvent
import com.dshmobile.core.sessionstream.StreamSessionSummary
import com.dshmobile.core.sessionstream.StreamView
import java.util.UUID

/**
 * P2 session-event coordinator (app layer, default off).
 *
 * Lifecycle:
 *  - exists only while the local switch is on; transport is available only for a connection that was
 *    created as a P2 dual-codec connection over a new reconnect key (pairing / legacy connections get null);
 *  - capability is connection-scoped and starts Unknown (fail-closed: no P2 frame, no probe after a failure);
 *  - the existing session.list polling continues unchanged and remains the reconciliation/fallback path.
 *
 * Scope is a client-side filter only; the global streamRevision is the single replay/ack cursor.
 */
class P2EventsCoordinator(
    val deviceId: String,
    private val transport: () -> SessionEventsTransport?,
    private val timer: ConnectTimer,
    private val now: () -> Long = { System.currentTimeMillis() },
    private val baseConfig: StreamConfig = StreamConfig(),
) {
    interface Callbacks {
        /** Ask the owner to run one session.list refresh (with eventCursor) to obtain a snapshot. */
        fun onSnapshotRequired()

        /** Session events that were actually applied by the state machine (never stale/duplicate). */
        fun onSessionEventsApplied(events: List<StreamSessionEvent>)
    }

    var callbacks: Callbacks? = null

    private var enabled: Boolean = false
    private var capability: P2Capability = P2Capability.Unknown
    private var probeUsed: Boolean = false
    private var stream: ClientSessionStream? = null
    private var streamCaps: SessionEventsCapability? = null
    private var tickTask: ConnectTask? = null
    private var retryTask: ConnectTask? = null
    private var snapshotTask: ConnectTask? = null
    private var tickGeneration: Int = 0
    private var connectionDown: Boolean = false

    private val port = object : E2eeChannelPort {
        override fun seal(to: String, inner: JsonObject): JsonObject {
            val t = transport()
            if (t == null || !t.isReady()) throw ProtocolException("peer_offline")
            return t.sealSessionInner(inner) ?: throw ProtocolException("schema_invalid", "seal")
        }

        override fun open(frame: JsonObject, expectedTo: String): JsonObject? = null
    }

    // ---- capability / probe ----

    @Synchronized
    fun currentCapability(): P2Capability = capability

    @Synchronized
    fun streamView(): StreamView? = stream?.view()

    /** True only when the local switch is on and the active connection is a P2 dual-codec connection. */
    private fun transportReady(): Boolean {
        val t = transport() ?: return false
        return t.isReady()
    }

    /**
     * Whether the next session.list should carry `eventCursor: true`.
     * Unknown -> one probe per connection; Unsupported -> never again until reconnect;
     * Supported -> keep asking for the cursor so every poll can double as a snapshot.
     */
    @Synchronized
    fun wantsEventCursor(): Boolean {
        if (!enabled || connectionDown || !transportReady()) return false
        return when (capability) {
            is P2Capability.Supported -> true
            is P2Capability.Unsupported -> false
            is P2Capability.Unknown -> !probeUsed
        }
    }

    /** A schema_invalid response to a probe is cached as Unsupported for this connection; returns true if retry is needed. */
    @Synchronized
    fun onSessionListError(code: String): Boolean {
        if (!enabled || code != "schema_invalid") return false
        if (capability !is P2Capability.Unknown || probeUsed) return false
        if (!transportReady()) return false
        capability = P2Capability.Unsupported
        probeUsed = true
        markUnsupported(now())
        return true
    }

    /**
     * Consume the optional event-cursor fields of a session.list response.
     * Absent or invalid fields are cached as Unsupported until the next connection (fail-closed polling).
     */
    @Synchronized
    fun onSessionListResponse(raw: JsonObject, rows: List<StreamSessionSummary>, usedEventCursor: Boolean) {
        if (!enabled || !usedEventCursor) return
        val t = now()
        when (val parsed = P2SessionListCapability.parse(raw)) {
            SessionListEventCursor.Absent, SessionListEventCursor.Unsupported -> {
                capability = P2Capability.Unsupported
                probeUsed = true
                markUnsupported(t)
            }
            is SessionListEventCursor.Supported -> {
                capability = P2Capability.Supported(parsed.capability)
                probeUsed = true
                val s = ensureStream(parsed.capability) ?: return
                s.onCapability(true, t)
                val outcome = s.applySnapshot(parsed.eventEpoch, parsed.streamRevision, rows)
                if (outcome.status == "snapshot_applied") trySubscribe(s)
            }
        }
    }

    private fun markUnsupported(t: Long) {
        cancelRetry()
        cancelSnapshot()
        cancelTick()
        stream?.onCapability(false, t)
    }

    // ---- connection lifecycle ----

    @Synchronized
    fun onAuthenticated() {
        connectionDown = false
        capability = P2Capability.Unknown
        probeUsed = false
        cancelRetry()
        cancelSnapshot()
    }

    @Synchronized
    fun onDisconnected(reason: String) {
        if (connectionDown) return
        connectionDown = true
        capability = P2Capability.Unknown
        probeUsed = false
        cancelRetry()
        cancelSnapshot()
        val s = stream ?: return
        if (s.view().status == "revoked") return
        s.onDisconnect(now(), reason)
    }

    /** Runtime switch. Turning off sends one best-effort unsubscribe and drops the coordinator state. */
    @Synchronized
    fun setEnabled(value: Boolean) {
        if (enabled == value) return
        enabled = value
        if (!value) resetState(sendUnsubscribe = true)
    }

    @Synchronized
    fun dispose(sendUnsubscribe: Boolean = true) {
        enabled = false
        resetState(sendUnsubscribe)
    }

    private fun resetState(sendUnsubscribe: Boolean) {
        if (sendUnsubscribe) sendUnsubscribeBestEffort()
        cancelTasks()
        stream = null
        streamCaps = null
        capability = P2Capability.Unknown
        probeUsed = false
        connectionDown = false
    }

    // ---- inbound P2 inner ----

    @Synchronized
    fun onInner(inner: JsonObject, t: Long = now()): RealReceiveResult {
        if (!enabled) return RealReceiveResult.Invalid("disabled")
        val caps = (capability as? P2Capability.Supported)?.capability
            ?: return RealReceiveResult.Invalid("capability_unavailable")
        val s = stream ?: return RealReceiveResult.Invalid("no_stream")
        val effEvents = minOf(caps.maxBatchEvents, SessionEventsFeature.MAX_BATCH_EVENTS)
        val effBytes = minOf(caps.maxBatchBytes, SessionEventsFeature.MAX_BATCH_BYTES)
        try {
            P2InnerCodec.decodeIn(inner, effEvents, effBytes)
        } catch (_: P2OverflowException) {
            s.onGap("overflow", t)
            scheduleSnapshot(s)
            return RealReceiveResult.Gap("overflow")
        } catch (e: P2SchemaException) {
            return RealReceiveResult.Invalid(e.detail)
        } catch (_: Exception) {
            return RealReceiveResult.Invalid("invalid_inner")
        }
        val result = s.receiveInner(inner, t)
        val applied = s.consumeLastAppliedEvents()
        if (applied.isNotEmpty()) callbacks?.onSessionEventsApplied(applied)
        when (result) {
            is RealReceiveResult.Events -> {
                val b = result.result
                if (b.batchApplied == true && s.view().pendingAckThrough > s.view().ackedThrough) tryAck(s)
                if (b.needSnapshot == true || b.status == "gap" || b.status == "epoch_mismatch") scheduleSnapshot(s)
            }
            is RealReceiveResult.Subscribed -> {
                if (s.view().pendingAckThrough > s.view().ackedThrough) tryAck(s)
            }
            is RealReceiveResult.Gap -> scheduleSnapshot(s)
            is RealReceiveResult.Ack -> if (result.result.needSnapshot == true) scheduleSnapshot(s)
            is RealReceiveResult.Error -> handleStreamError(s, result.action?.action, result.action?.delayMs, t)
            is RealReceiveResult.Unsubscribed, is RealReceiveResult.Invalid -> {}
        }
        return result
    }

    private fun handleStreamError(s: ClientSessionStream, action: String?, delayMs: Long?, t: Long) {
        when (action) {
            "poll_fallback" -> {
                capability = P2Capability.Unsupported
                probeUsed = true
                cancelRetry()
                cancelSnapshot()
                cancelTick()
            }
            "snapshot_then_subscribe" -> scheduleSnapshot(s)
            "backoff_retry" -> scheduleRetry(delayMs ?: s.backoffDelay(1))
            else -> {}
        }
    }

    // ---- outbound ----

    private fun trySubscribe(s: ClientSessionStream) {
        if (!enabled || capability !is P2Capability.Supported) return
        val t = transport() ?: return
        if (!t.isReady()) return
        val frame = try {
            s.sealSubscribe(port, newRequestId(), now())
        } catch (_: Exception) {
            s.onDisconnect(now(), "seal_failed")
            scheduleRetry(s.backoffDelay(1))
            null
        } ?: return
        if (!t.sendOuterFrame(frame)) {
            s.onDisconnect(now(), "send_failed")
            scheduleRetry(s.backoffDelay(maxOf(1, s.view().reconnectAttempt)))
        }
    }

    private fun tryAck(s: ClientSessionStream) {
        if (!enabled || capability !is P2Capability.Supported) return
        val t = transport() ?: return
        if (!t.isReady()) return
        val frame = try {
            s.sealAck(port, newRequestId(), null, now())
        } catch (_: Exception) {
            s.onDisconnect(now(), "seal_failed")
            scheduleRetry(s.backoffDelay(1))
            null
        } ?: return
        if (!t.sendOuterFrame(frame)) {
            s.onDisconnect(now(), "send_failed")
            scheduleRetry(s.backoffDelay(maxOf(1, s.view().reconnectAttempt)))
        }
    }

    private fun sendUnsubscribeBestEffort() {
        val s = stream ?: return
        try {
            val frame = s.sealUnsubscribe(port, newRequestId()) ?: return
            val t = transport() ?: return
            if (t.isReady()) t.sendOuterFrame(frame)
        } catch (_: Exception) {
            // best effort only
        }
    }

    // ---- timers ----

    private fun ensureStream(caps: SessionEventsCapability): ClientSessionStream? {
        val cur = stream
        if (cur != null && streamCaps == caps) {
            ensureTick()
            return cur
        }
        val effEvents = minOf(caps.maxBatchEvents, SessionEventsFeature.MAX_BATCH_EVENTS)
        val effBytes = minOf(caps.maxBatchBytes, SessionEventsFeature.MAX_BATCH_BYTES)
        val config = baseConfig.copy(
            scope = baseConfig.scope,
            maxBatch = effEvents,
            maxBatchBytes = effBytes,
        )
        val created = SessionEventsFeature.open(deviceId, caps, flagEnabled = true, config = config) ?: return null
        cancelRetry()
        cancelSnapshot()
        stream = created
        streamCaps = caps
        ensureTick()
        return created
    }

    private fun scheduleSnapshot(s: ClientSessionStream) {
        if (snapshotTask != null || !enabled) return
        val delay = s.backoffDelay(1)
        snapshotTask = timer.schedule(delay) {
            synchronized(this) {
                snapshotTask = null
                if (enabled) callbacks?.onSnapshotRequired()
            }
        }
    }

    private fun scheduleRetry(delayMs: Long) {
        if (retryTask != null || !enabled) return
        retryTask = timer.schedule(delayMs.coerceAtLeast(0L)) {
            synchronized(this) {
                retryTask = null
                if (enabled && capability is P2Capability.Supported) {
                    stream?.let { trySubscribe(it) }
                }
            }
        }
    }

    private fun ensureTick() {
        if (tickTask != null || stream == null || !enabled) return
        val generation = tickGeneration
        tickTask = timer.schedule(TICK_MS) { onTick(generation) }
    }

    private fun onTick(generation: Int) {
        var reschedule = false
        synchronized(this) {
            if (generation != tickGeneration) return
            tickTask = null
            val s = stream
            if (enabled && s != null) {
                reschedule = true
                val t = now()
                val hint = s.tick(t)
                when (hint.action) {
                    "resubscribe" -> trySubscribe(s)
                    "ack_timeout" -> tryAck(s)
                    else -> {}
                }
            }
        }
        if (reschedule) synchronized(this) { ensureTick() }
    }

    private fun cancelRetry() {
        retryTask?.cancel()
        retryTask = null
    }

    private fun cancelSnapshot() {
        snapshotTask?.cancel()
        snapshotTask = null
    }

    private fun cancelTick() {
        tickGeneration += 1
        tickTask?.cancel()
        tickTask = null
    }

    private fun cancelTasks() {
        cancelRetry()
        cancelSnapshot()
        cancelTick()
    }

    private fun newRequestId(): String = UUID.randomUUID().toString()

    companion object {
        private const val TICK_MS = 1_000L
    }
}
