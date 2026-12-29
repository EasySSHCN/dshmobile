package com.dshmobile.core.p2channel

import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.sessionstream.SessionEventsCapability
import com.dshmobile.core.sessionstream.SessionEventsFeature

/** Connection-scoped capability state; default Unknown is fail-closed (no P2 frames are sent). */
sealed interface P2Capability {
    data object Unknown : P2Capability
    data object Unsupported : P2Capability
    data class Supported(val capability: SessionEventsCapability) : P2Capability
}

/** Optional event-cursor fields in a session.list response (request opt-in `eventCursor: true`). */
sealed interface SessionListEventCursor {
    /** None of eventEpoch/streamRevision/sessionEvents present: not an event-cursor aware response. */
    data object Absent : SessionListEventCursor

    /** Present but invalid/non-compliant: strictly treat as unsupported (fail-closed). */
    data object Unsupported : SessionListEventCursor

    data class Supported(
        val eventEpoch: String,
        val streamRevision: Long,
        val capability: SessionEventsCapability,
    ) : SessionListEventCursor
}

/**
 * Parser for the opt-in session.list event-cursor response.
 * Strict capability rules: v must be 1, maxBatchEvents in 1..64, maxBatchBytes in 1024..65536;
 * missing or invalid fields are never replaced by implicit defaults.
 */
object P2SessionListCapability {
    fun parse(result: JsonObject): SessionListEventCursor {
        val hasEpoch = result.has("eventEpoch")
        val hasRevision = result.has("streamRevision")
        val hasCapability = result.has("sessionEvents")
        if (!hasEpoch && !hasRevision && !hasCapability) return SessionListEventCursor.Absent
        if (!hasEpoch || !hasRevision || !hasCapability) return SessionListEventCursor.Unsupported
        val epoch = (result["eventEpoch"] as? JsonString)?.value ?: return SessionListEventCursor.Unsupported
        if (epoch.isEmpty()) return SessionListEventCursor.Unsupported
        val revision = P2InnerCodec.safeLongOrNull(result["streamRevision"]) ?: return SessionListEventCursor.Unsupported
        if (revision < -1) return SessionListEventCursor.Unsupported
        val caps = result["sessionEvents"] as? JsonObject ?: return SessionListEventCursor.Unsupported
        val v = P2InnerCodec.safeLongOrNull(caps["v"]) ?: return SessionListEventCursor.Unsupported
        val maxEvents = P2InnerCodec.safeLongOrNull(caps["maxBatchEvents"]) ?: return SessionListEventCursor.Unsupported
        val maxBytes = P2InnerCodec.safeLongOrNull(caps["maxBatchBytes"]) ?: return SessionListEventCursor.Unsupported
        if (v != SessionEventsFeature.SUPPORTED_VERSION.toLong()) return SessionListEventCursor.Unsupported
        if (maxEvents < 1 || maxEvents > SessionEventsFeature.MAX_BATCH_EVENTS) return SessionListEventCursor.Unsupported
        if (maxBytes < P2InnerCodec.MIN_BATCH_BYTES || maxBytes > SessionEventsFeature.MAX_BATCH_BYTES) {
            return SessionListEventCursor.Unsupported
        }
        return SessionListEventCursor.Supported(
            eventEpoch = epoch,
            streamRevision = revision,
            capability = SessionEventsCapability(
                v = v.toInt(),
                maxBatchEvents = maxEvents.toInt(),
                maxBatchBytes = maxBytes.toInt(),
            ),
        )
    }
}
