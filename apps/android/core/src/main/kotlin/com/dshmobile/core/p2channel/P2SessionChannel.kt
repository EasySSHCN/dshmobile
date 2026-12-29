package com.dshmobile.core.p2channel

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.AesGcm
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.protocol.ConnectionKeys
import com.dshmobile.core.protocol.InnerJson
import com.dshmobile.core.protocol.NonceSequence
import com.dshmobile.core.protocol.OuterEnvelope
import com.dshmobile.core.protocol.SealedFrame
import com.dshmobile.core.protocol.V1
import com.dshmobile.core.protocol.buildAadBytes

/**
 * Dual-codec session channel for one connection.
 *
 * The outer envelope (kid/to/seq/nonce/AAD/AES-GCM/replay/rekey checks) is identical to the legacy
 * channel; only inner serialization/validation is dispatched:
 *  - legacy inner (kind in req/res/evt): validated/serialized verbatim by [InnerJson.canonicalize];
 *  - P2 inner (string t): validated/encoded by [P2InnerCodec];
 *  - both or neither discriminator: schema_invalid, sequence is not committed.
 *
 * One connection holds exactly one channel instance; callers must never create a second channel
 * over the same keys or switch channels mid-connection.
 */
class P2SessionChannel(
    sendKey: ByteArray,
    recvKey: ByteArray,
    private val sendKid: String,
    private val recvKid: String,
    sendNoncePrefix: ByteArray? = null,
    private val createdAt: Long = System.currentTimeMillis(),
    private val now: () -> Long = { System.currentTimeMillis() },
) : BusinessChannel {
    constructor(keys: ConnectionKeys) : this(keys.requestKey, keys.responseKey, keys.kid, keys.kid)

    private val sendKey: ByteArray
    private val recvKey: ByteArray
    private val nonceSeq: NonceSequence
    private var sendSeq: Long = 1
    private var lastAcceptedSeqValue: Long = 0

    init {
        if (sendKey.size != V1.KEY_BYTES) throw ProtocolException("key_invalid", "sendKey", "aes256_length")
        if (recvKey.size != V1.KEY_BYTES) throw ProtocolException("key_invalid", "recvKey", "aes256_length")
        this.sendKey = sendKey.copyOf()
        this.recvKey = recvKey.copyOf()
        this.nonceSeq = NonceSequence(prefix = sendNoncePrefix)
    }

    override val sentFrameCount: Long get() = nonceSeq.framesEmitted
    override val lastAcceptedSeq: Long get() = lastAcceptedSeqValue

    /** Legacy inner: serialization/validation is delegated verbatim to [InnerJson.canonicalize]. */
    @Synchronized
    override fun encryptLegacy(inner: JsonObject, to: String): SealedFrame =
        sealPlaintext({ InnerJson.canonicalize(inner) }, to)

    /**
     * P2 inner (raw JSON object): minimal frozen outbound shape is validated and normalized BEFORE
     * the outer encryption path (invalid shape does not consume a sequence number).
     */
    @Synchronized
    override fun encryptP2(inner: JsonObject, to: String): SealedFrame? {
        val parsed = P2InnerCodec.parseOutbound(inner)
        val encoded = P2InnerCodec.encodeOut(parsed)
        return sealPlaintext({ MiniJson.stringify(encoded) }, to)
    }

    /** Strongly typed P2 outbound variant. */
    @Synchronized
    fun encryptP2(inner: P2InnerOut, to: String): SealedFrame {
        val encoded = P2InnerCodec.encodeOut(inner)
        return sealPlaintext({ MiniJson.stringify(encoded) }, to)
    }

    @Synchronized
    override fun decryptWire(wire: String, expectedTo: String?): DecodedInner =
        decryptEnvelope(OuterEnvelope.parse(wire), expectedTo)

    @Synchronized
    fun decryptEnvelope(envelope: OuterEnvelope, expectedTo: String? = null): DecodedInner {
        if (envelope.kid != recvKid) {
            throw ProtocolException("kid_mismatch", "envelope.kid", "expected_kid")
        }
        if (expectedTo != null && envelope.to != expectedTo) {
            throw ProtocolException("recipient_mismatch", "envelope.to", "expected_to")
        }
        if (envelope.seq < 1 || envelope.seq > V1.MAX_FRAME_SEQ || envelope.seq <= lastAcceptedSeqValue) {
            throw ProtocolException("seq_replayed", "seq", "strictly_increasing")
        }
        val nonce = B64Url.decode(envelope.n, expectedBytes = V1.NONCE_BYTES, field = "envelope.n")
        val ciphertext = B64Url.decode(envelope.ct, field = "envelope.ct")
        if (ciphertext.size > V1.MAX_PLAINTEXT_JSON_BYTES + V1.GCM_TAG_BYTES) {
            throw ProtocolException("limit_exceeded", "envelope.ct", "max_plaintext_json")
        }
        val aad = buildAadBytes(envelope.to, envelope.seq, envelope.kid, envelope.n)
        val plaintext = AesGcm.open(ciphertext, recvKey, nonce, aad)
        if (plaintext.size > V1.MAX_PLAINTEXT_JSON_BYTES) {
            throw ProtocolException("limit_exceeded", "inner", "max_plaintext_json")
        }
        val inner = MiniJson.parse(plaintext.toString(Charsets.UTF_8)) as? JsonObject
            ?: throw ProtocolException("schema_invalid", "inner", "type_object")
        val decoded: DecodedInner = when (P2InnerCodec.classify(inner)) {
            "legacy" -> {
                InnerJson.canonicalize(inner)
                DecodedInner.Legacy(inner)
            }
            else -> {
                // Full structural validation against the global P2 caps; capability-scoped limits are
                // enforced again by the coordinator before the state machine consumes the message.
                // A dual-codec channel may be the receiving side of either direction, so outbound
                // family shapes are validated with parseOutbound and inbound shapes with decodeIn.
                val type = (inner["t"] as? com.dshmobile.core.json.JsonString)?.value
                when (type) {
                    "session.subscribe", "session.event.ack", "session.unsubscribe" ->
                        P2InnerCodec.parseOutbound(inner)
                    else ->
                        P2InnerCodec.decodeIn(inner, P2InnerCodec.MAX_BATCH_EVENTS, P2InnerCodec.MAX_BATCH_BYTES)
                }
                DecodedInner.P2(inner)
            }
        }
        lastAcceptedSeqValue = envelope.seq
        return decoded
    }

    /** Outer-frame object (already decrypted by this channel): P2 family -> inner; legacy -> null. */
    fun openP2(frame: JsonObject, expectedTo: String): JsonObject? {
        val envelope = OuterEnvelope.fromJson(frame)
        val decoded = decryptEnvelope(envelope, expectedTo)
        return (decoded as? DecodedInner.P2)?.inner
    }

    // ---- shared outer envelope path (same primitives and check order as the legacy channel) ----

    private fun sealPlaintext(plaintext: () -> String, to: String): SealedFrame {
        if (nonceSeq.framesEmitted >= V1.MAX_FRAMES_PER_KEY || now() - createdAt >= V1.REKEY_MAX_AGE_MS) {
            throw ProtocolException("rekey_required", "session", "max_frames_or_age")
        }
        if (sendSeq > V1.MAX_FRAME_SEQ) {
            throw ProtocolException("rekey_required", "seq", "exhausted")
        }
        val seq = sendSeq
        val nonce = nonceSeq.next()
        val n = B64Url.encode(nonce)
        val aad = buildAadBytes(to, seq, sendKid, n)
        val json = plaintext().toByteArray(Charsets.UTF_8)
        if (json.size > V1.MAX_PLAINTEXT_JSON_BYTES) {
            throw ProtocolException("limit_exceeded", "inner", "max_plaintext_json")
        }
        val ciphertext = AesGcm.seal(json, sendKey, nonce, aad)
        val envelope = OuterEnvelope(
            v = V1.PROTOCOL_VERSION,
            t = V1.ENVELOPE_TYPE,
            to = to,
            seq = seq,
            kid = sendKid,
            n = n,
            ct = B64Url.encode(ciphertext),
        )
        val wire = envelope.serialize()
        if (wire.toByteArray(Charsets.UTF_8).size > V1.MAX_WSS_FRAME_BYTES) {
            throw ProtocolException("limit_exceeded", "envelope", "max_wss_frame")
        }
        sendSeq = seq + 1
        return SealedFrame(envelope, wire)
    }
}
