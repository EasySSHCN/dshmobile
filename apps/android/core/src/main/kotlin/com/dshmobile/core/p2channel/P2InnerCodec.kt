package com.dshmobile.core.p2channel

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNull
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import com.dshmobile.core.sessionstream.StreamScope
import com.dshmobile.core.sessionstream.StreamSessionEvent
import com.dshmobile.core.sessionstream.StreamSessionSummary
import com.dshmobile.core.sessionstream.StreamSince

/** Invalid P2 inner shape (code schema_invalid; detail is a fixed short token, never payload text). */
class P2SchemaException(val detail: String, field: String = "inner") :
    ProtocolException("schema_invalid", field, detail)

/** Inbound batch exceeds the effective per-connection limit (mapped to gap(overflow), not applied, not acked). */
class P2OverflowException(val limitName: String) :
    ProtocolException("limit_exceeded", "session.events", limitName)

/**
 * P2 session-event inner codec (frozen shapes):
 *  - outbound: session.subscribe / session.event.ack / session.unsubscribe (minimal fields, fixed order);
 *  - inbound : session.subscribed / session.events / session.event.acked / session.unsubscribed /
 *              session.events.gap (alias session.gap) / session.events.error (alias session.error).
 * Unknown extra fields are ignored on input (forward compatible); required fields are strict.
 */
object P2InnerCodec {
    const val MAX_BATCH_EVENTS = 64
    const val MAX_BATCH_BYTES = 65_536
    const val MAX_RETRY_AFTER_MS = 86_400_000L
    const val MIN_BATCH_BYTES = 1_024
    private const val MAX_SAFE_INTEGER = 9_007_199_254_740_991L
    private val LEGACY_KINDS = setOf("req", "res", "evt")
    private val WORKSPACE_SCOPES = setOf("all", "phone", "pc")
    private val ARCHIVED_SCOPES = setOf("all", "active", "archived")
    private val EVENT_TYPES = setOf("session.upsert", "session.delete")
    private val UNSUBSCRIBE_STATUSES = setOf("unsubscribed", "no_subscription", "revoked")

    /** "legacy" | "p2"; both or neither discriminator present -> schema_invalid. */
    fun classify(inner: JsonObject): String {
        val kind = inner["kind"]
        val t = inner["t"]
        val legacy = kind is JsonString && kind.value in LEGACY_KINDS
        val p2 = t is JsonString
        if (legacy && p2) throw P2SchemaException("both_kind_and_t", "inner")
        if (legacy) return "legacy"
        if (p2) return "p2"
        throw P2SchemaException("missing_discriminator", "inner")
    }

    /** Safe integer within +-(2^53-1); integer literal only. */
    fun safeLongOrNull(value: JsonValue?): Long? {
        val raw = (value as? JsonNumber)?.raw ?: return null
        if (raw.contains('.') || raw.contains('e') || raw.contains('E')) return null
        val n = raw.toLongOrNull() ?: return null
        if (n < -MAX_SAFE_INTEGER || n > MAX_SAFE_INTEGER) return null
        return n
    }

    /** Encode a strongly typed outbound message in the frozen field order. */
    fun encodeOut(out: P2InnerOut): JsonObject = when (out) {
        is P2InnerOut.Subscribe -> {
            requireScope(out.scope)
            val since = out.since
            if (since != null) requireSince(since)
            jsonObject {
                put("v", 1)
                put("t", "session.subscribe")
                put("scope", scopeToJson(out.scope))
                if (since != null) {
                    put("since", jsonObject {
                        put("eventEpoch", since.eventEpoch)
                        put("streamRevision", since.streamRevision)
                    })
                }
            }
        }
        is P2InnerOut.Ack -> {
            if (out.subscriptionId.isEmpty()) invalid("subscriptionId", "subscriptionId")
            if (out.throughStreamRevision < 0 || out.throughStreamRevision > MAX_SAFE_INTEGER) {
                invalid("throughStreamRevision", "throughStreamRevision")
            }
            jsonObject {
                put("v", 1)
                put("t", "session.event.ack")
                put("subscriptionId", out.subscriptionId)
                put("throughStreamRevision", out.throughStreamRevision)
            }
        }
        P2InnerOut.Unsubscribe -> jsonObject {
            put("v", 1)
            put("t", "session.unsubscribe")
        }
    }

    /**
     * Validate a raw outbound object and normalize it to the minimal frozen shape.
     * Extra fields (requestId/maxBatch/ackMode/eventEpoch/eventIds/subscriptionId on unsubscribe) are rejected.
     */
    fun parseOutbound(inner: JsonObject): P2InnerOut {
        if (safeLongOrNull(inner["v"]) != 1L) invalid("v", "v")
        val type = (inner["t"] as? JsonString)?.value ?: invalid("t", "t")
        return when (type) {
            "session.subscribe" -> {
                requireOnlyAllowedKeys(inner, setOf("v", "t", "scope", "since"))
                val scopeObj = inner["scope"] as? JsonObject ?: invalid("scope", "scope")
                val scope = parseOutboundScope(scopeObj)
                val since = inner["since"]?.let { v ->
                    if (v is JsonNull) null else {
                        val o = v as? JsonObject ?: invalid("since", "since")
                        requireOnlyAllowedKeys(o, setOf("eventEpoch", "streamRevision"))
                        val s = StreamSince(
                            eventEpoch = reqString(o, "eventEpoch"),
                            streamRevision = reqSafeLong(o, "streamRevision"),
                        )
                        requireSince(s)
                        s
                    }
                }
                P2InnerOut.Subscribe(scope, since)
            }
            "session.event.ack" -> {
                requireOnlyAllowedKeys(inner, setOf("v", "t", "subscriptionId", "throughStreamRevision"))
                val subId = reqString(inner, "subscriptionId")
                val through = reqSafeLong(inner, "throughStreamRevision")
                if (through < 0) invalid("throughStreamRevision", "throughStreamRevision")
                P2InnerOut.Ack(subId, through)
            }
            "session.unsubscribe" -> {
                requireOnlyAllowedKeys(inner, setOf("v", "t"))
                P2InnerOut.Unsubscribe
            }
            else -> throw P2SchemaException("unknown_outbound_t", "t")
        }
    }

    /** Strict inbound decode with effective per-connection batch limits. */
    fun decodeIn(inner: JsonObject, effMaxBatchEvents: Int, effMaxBatchBytes: Int): P2InnerIn {
        if (effMaxBatchEvents !in 1..MAX_BATCH_EVENTS) invalid("eff_max_batch_events", "limits")
        if (effMaxBatchBytes !in MIN_BATCH_BYTES..MAX_BATCH_BYTES) invalid("eff_max_batch_bytes", "limits")
        if (safeLongOrNull(inner["v"]) != 1L) invalid("v", "v")
        val type = (inner["t"] as? JsonString)?.value ?: invalid("t", "t")
        return when (type) {
            "session.subscribed" -> decodeSubscribed(inner)
            "session.events" -> decodeEvents(inner, effMaxBatchEvents, effMaxBatchBytes)
            "session.event.acked" -> P2InnerIn.Acked(reqString(inner, "status"))
            "session.unsubscribed" -> {
                val status = reqString(inner, "status")
                if (status !in UNSUBSCRIBE_STATUSES) invalid("status_enum", "status")
                P2InnerIn.Unsubscribed(status)
            }
            "session.events.gap", "session.gap" -> P2InnerIn.Gap(
                reason = reqString(inner, "reason"),
                eventEpoch = optString(inner, "eventEpoch"),
            )
            "session.events.error", "session.error" -> {
                val code = reqString(inner, "code")
                val retryRaw = inner["retryAfterMs"]
                val retry: Long? = if (retryRaw == null || retryRaw is JsonNull) null else {
                    val n = safeLongOrNull(retryRaw) ?: invalid("retryAfterMs_type", "retryAfterMs")
                    if (n in 1..MAX_RETRY_AFTER_MS) n else null
                }
                P2InnerIn.Error(code, retry)
            }
            else -> throw P2SchemaException("unknown_inner_t", "t")
        }
    }

    // ---- inbound decoders ----

    private fun decodeSubscribed(inner: JsonObject): P2InnerIn.Subscribed {
        val subscriptionId = reqString(inner, "subscriptionId")
        val eventEpoch = reqString(inner, "eventEpoch")
        val streamRevision = reqSafeLong(inner, "streamRevision")
        if (streamRevision < -1) invalid("streamRevision_range", "streamRevision")
        val replayArr = inner["replay"] as? JsonArray ?: invalid("replay", "replay")
        val replay = replayArr.items.map { parseEvent(it) }
        val replayPending = optBool(inner, "replayPending") ?: false
        inner["scope"]?.let { if (it !is JsonNull && it !is JsonObject) invalid("scope_type", "scope") }
        var watermark: Long? = null
        inner["watermark"]?.let { raw ->
            if (raw !is JsonNull) {
                val o = raw as? JsonObject ?: invalid("watermark_type", "watermark")
                val wr = reqSafeLong(o, "streamRevision")
                if (wr != streamRevision) invalid("watermark_mismatch", "watermark.streamRevision")
                watermark = wr
            }
        }
        var leaseSec: Long? = null
        inner["limits"]?.let { raw ->
            if (raw !is JsonNull) {
                val o = raw as? JsonObject ?: invalid("limits_type", "limits")
                for (key in listOf("maxBatch", "maxBytes", "maxUnacked", "leaseSec")) {
                    val v = o[key]
                    if (v != null && v !is JsonNull) {
                        val n = safeLongOrNull(v) ?: invalid("limits_$key", "limits.$key")
                        if (n < 0) invalid("limits_$key", "limits.$key")
                        if (key == "leaseSec") leaseSec = n
                    }
                }
            }
        }
        return P2InnerIn.Subscribed(
            subscriptionId = subscriptionId,
            eventEpoch = eventEpoch,
            streamRevision = streamRevision,
            replay = replay,
            replayPending = replayPending,
            watermarkStreamRevision = watermark,
            leaseSec = leaseSec,
        )
    }

    private fun decodeEvents(inner: JsonObject, effMaxBatchEvents: Int, effMaxBatchBytes: Int): P2InnerIn.Events {
        val subscriptionId = reqString(inner, "subscriptionId")
        val eventEpoch = reqString(inner, "eventEpoch")
        val deliveryId = optIdString(inner, "deliveryId")
        val batchId = optIdString(inner, "batchId")
        if (deliveryId != null && batchId != null && deliveryId != batchId) {
            invalid("deliveryId_batchId_mismatch", "deliveryId")
        }
        // Canonical deliveryId; batchId is accepted as a 0.4.x-only alias when it appears alone.
        if (deliveryId == null && batchId == null) invalid("missing_deliveryId", "deliveryId")
        val ackRequired = inner["ackRequired"]
        if (ackRequired != null && ackRequired !is JsonNull && ackRequired !is JsonBoolean) {
            invalid("ackRequired_type", "ackRequired")
        }
        val eventsArr = inner["events"] as? JsonArray ?: invalid("events", "events")
        if (eventsArr.items.size > effMaxBatchEvents) throw P2OverflowException("max_batch_events")
        if (MiniJson.stringify(inner).toByteArray(Charsets.UTF_8).size > effMaxBatchBytes) {
            throw P2OverflowException("max_batch_bytes")
        }
        val events = eventsArr.items.map { parseEvent(it) }
        return P2InnerIn.Events(
            subscriptionId = subscriptionId,
            eventEpoch = eventEpoch,
            deliveryId = deliveryId ?: batchId,
            batchId = batchId,
            events = events,
        )
    }

    private fun parseEvent(value: JsonValue?): StreamSessionEvent {
        val o = value as? JsonObject ?: invalid("event_type", "event")
        if (safeLongOrNull(o["v"]) != 1L) invalid("event_v", "event.v")
        val eventId = reqString(o, "eventId")
        val eventEpoch = reqString(o, "eventEpoch")
        val streamRevision = reqSafeLong(o, "streamRevision")
        if (streamRevision < 0) invalid("event_streamRevision", "event.streamRevision")
        val sessionRevision = reqSafeLong(o, "sessionRevision")
        if (sessionRevision < 0) invalid("event_sessionRevision", "event.sessionRevision")
        val sessionId = reqString(o, "sessionId")
        val type = reqString(o, "type")
        if (type !in EVENT_TYPES) invalid("event_type_enum", "event.type")
        val summary: StreamSessionSummary? = if (type == "session.upsert") {
            val so = o["session"] as? JsonObject ?: invalid("event_session", "event.session")
            val parsed = parseSummary(so)
            if (parsed.sessionId != sessionId) invalid("event_session_id", "event.session.sessionId")
            parsed
        } else {
            null
        }
        return StreamSessionEvent(
            eventId = eventId,
            eventEpoch = eventEpoch,
            streamRevision = streamRevision,
            sessionRevision = sessionRevision,
            sessionId = sessionId,
            type = type,
            v = 1,
            session = summary,
        )
    }

    private fun parseSummary(o: JsonObject): StreamSessionSummary {
        val sessionId = reqString(o, "sessionId")
        val updatedAt = reqSafeLong(o, "updatedAt")
        if (updatedAt < 0) invalid("session_updatedAt", "session.updatedAt")
        return StreamSessionSummary(
            sessionId = sessionId,
            updatedAt = updatedAt,
            title = optString(o, "title"),
            running = optBool(o, "running"),
            agentAvailable = optBool(o, "agentAvailable"),
            archived = optBool(o, "archived"),
            workspaceId = optString(o, "workspaceId"),
            workspaceTitle = optString(o, "workspaceTitle"),
            workspacePath = optString(o, "workspacePath"),
        )
    }

    // ---- outbound helpers ----

    private fun parseOutboundScope(o: JsonObject): StreamScope {
        requireOnlyAllowedKeys(o, setOf("workspaceScope", "archived", "workspaceId"))
        val scope = StreamScope(
            workspaceScope = reqString(o, "workspaceScope"),
            archived = reqString(o, "archived"),
            workspaceId = optString(o, "workspaceId"),
        )
        requireScope(scope)
        return scope
    }

    private fun requireScope(scope: StreamScope) {
        if (scope.workspaceScope !in WORKSPACE_SCOPES) invalid("scope_workspaceScope", "scope.workspaceScope")
        if (scope.archived !in ARCHIVED_SCOPES) invalid("scope_archived", "scope.archived")
        if (scope.workspaceId != null && scope.workspaceId.isEmpty()) invalid("scope_workspaceId", "scope.workspaceId")
    }

    private fun requireSince(since: StreamSince) {
        if (since.eventEpoch.isEmpty()) invalid("since_eventEpoch", "since.eventEpoch")
        if (since.streamRevision < -1 || since.streamRevision > MAX_SAFE_INTEGER) {
            invalid("since_streamRevision", "since.streamRevision")
        }
    }

    private fun scopeToJson(scope: StreamScope): JsonObject = jsonObject {
        put("workspaceScope", scope.workspaceScope)
        put("archived", scope.archived)
        if (scope.workspaceId != null) put("workspaceId", scope.workspaceId)
    }

    // ---- primitive helpers ----

    private fun invalid(detail: String, field: String): Nothing = throw P2SchemaException(detail, field)

    private fun requireOnlyAllowedKeys(o: JsonObject, allowed: Set<String>) {
        for (key in o.keys) if (key !in allowed) invalid("unexpected_key", key)
    }

    private fun reqString(o: JsonObject, key: String): String {
        val s = (o[key] as? JsonString)?.value ?: invalid("${key}_type", key)
        if (s.isEmpty()) invalid("${key}_empty", key)
        return s
    }

    private fun optString(o: JsonObject, key: String): String? {
        val v = o[key] ?: return null
        if (v is JsonNull) return null
        return (v as? JsonString)?.value ?: invalid("${key}_type", key)
    }

    private fun optIdString(o: JsonObject, key: String): String? {
        val v = o[key] ?: return null
        if (v is JsonNull) return null
        val s = (v as? JsonString)?.value ?: invalid("${key}_type", key)
        if (s.isEmpty()) invalid("${key}_empty", key)
        return s
    }

    private fun optBool(o: JsonObject, key: String): Boolean? {
        val v = o[key] ?: return null
        if (v is JsonNull) return null
        return (v as? JsonBoolean)?.value ?: invalid("${key}_type", key)
    }

    private fun reqSafeLong(o: JsonObject, key: String): Long =
        safeLongOrNull(o[key]) ?: invalid("${key}_integer", key)
}
