package com.dshmobile.core.p2channel

import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.protocol.SealedFrame
import com.dshmobile.core.protocol.SessionChannel
import com.dshmobile.core.sessionstream.StreamSessionEvent
import com.dshmobile.core.sessionstream.StreamScope
import com.dshmobile.core.sessionstream.StreamSince

/** Decrypted inner message family (legacy RPC inner vs session-event inner). */
sealed interface DecodedInner {
    data class Legacy(val inner: JsonObject) : DecodedInner
    data class P2(val inner: JsonObject) : DecodedInner
}

/**
 * Business channel held by the device client for one connection.
 * Legacy delegates byte-for-byte to the existing [SessionChannel]; the P2-family exit is additive.
 */
interface BusinessChannel {
    val sentFrameCount: Long
    val lastAcceptedSeq: Long
    fun encryptLegacy(inner: JsonObject, to: String): SealedFrame

    /** P2-family encryption exit; returns null when this channel does not carry P2 inner messages. */
    fun encryptP2(inner: JsonObject, to: String): SealedFrame?
    fun decryptWire(wire: String, expectedTo: String? = null): DecodedInner
}

/** Legacy-path adapter: every call is delegated verbatim to the existing channel (no behavior change). */
class LegacyBusinessChannel(val legacy: SessionChannel) : BusinessChannel {
    override val sentFrameCount: Long get() = legacy.sentFrameCount
    override val lastAcceptedSeq: Long get() = legacy.lastAcceptedSeq
    override fun encryptLegacy(inner: JsonObject, to: String): SealedFrame = legacy.encryptInner(inner, to)
    override fun encryptP2(inner: JsonObject, to: String): SealedFrame? = null
    override fun decryptWire(wire: String, expectedTo: String?): DecodedInner =
        DecodedInner.Legacy(legacy.decryptWire(wire, expectedTo))
}

/** Outbound P2 inner messages (only these three shapes are allowed on the wire). */
sealed interface P2InnerOut {
    data class Subscribe(val scope: StreamScope, val since: StreamSince?) : P2InnerOut
    data class Ack(val subscriptionId: String, val throughStreamRevision: Long) : P2InnerOut
    data object Unsubscribe : P2InnerOut
}

/** Inbound P2 inner messages after strict decoding. */
sealed interface P2InnerIn {
    data class Subscribed(
        val subscriptionId: String,
        val eventEpoch: String,
        val streamRevision: Long,
        val replay: List<StreamSessionEvent>,
        val replayPending: Boolean,
        val watermarkStreamRevision: Long?,
        val leaseSec: Long?,
    ) : P2InnerIn

    data class Events(
        val subscriptionId: String,
        val eventEpoch: String,
        val deliveryId: String?,
        val batchId: String?,
        val events: List<StreamSessionEvent>,
    ) : P2InnerIn

    data class Acked(val status: String) : P2InnerIn
    data class Unsubscribed(val status: String) : P2InnerIn
    data class Gap(val reason: String, val eventEpoch: String?) : P2InnerIn
    data class Error(val code: String, val retryAfterMs: Long?) : P2InnerIn
}
