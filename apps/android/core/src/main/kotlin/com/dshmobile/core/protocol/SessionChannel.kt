package com.dshmobile.core.protocol

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.AesGcm
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.MiniJson

/** 加密后的外层帧（信封对象 + 线缆 JSON 文本）。 */
class SealedFrame(val envelope: OuterEnvelope, val wire: String)

/**
 * 单向发送/接收通道（对应 packages/protocol SessionChannel）：
 * - 设备侧：sendKey=requestKey，recvKey=responseKey；主机侧相反；
 * - 发送：seq 从 1 递增，nonce = 4B 前缀 + 8B 大端计数器；AAD 使用信封字段；
 * - 接收：校验 kid、可选 expectedTo、严格递增 seq；认证与内层校验通过后才提交 seq；
 * - 达到 2^31 帧或超过 1 小时抛 rekey_required。
 */
class SessionChannel(
    sendKey: ByteArray,
    recvKey: ByteArray,
    private val sendKid: String,
    private val recvKid: String,
    sendNoncePrefix: ByteArray? = null,
    private val createdAt: Long = System.currentTimeMillis(),
    private val now: () -> Long = { System.currentTimeMillis() },
) {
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

    val sentFrameCount: Long get() = nonceSeq.framesEmitted

    val lastAcceptedSeq: Long get() = lastAcceptedSeqValue

    @Synchronized
    fun encryptInner(inner: JsonObject, to: String): SealedFrame {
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
        val plaintext = InnerJson.canonicalize(inner).toByteArray(Charsets.UTF_8)
        if (plaintext.size > V1.MAX_PLAINTEXT_JSON_BYTES) {
            throw ProtocolException("limit_exceeded", "inner", "max_plaintext_json")
        }
        val ciphertext = AesGcm.seal(plaintext, sendKey, nonce, aad)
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

    @Synchronized
    fun decryptWire(wire: String, expectedTo: String? = null): JsonObject =
        decryptEnvelope(OuterEnvelope.parse(wire), expectedTo)

    @Synchronized
    fun decryptEnvelope(envelope: OuterEnvelope, expectedTo: String? = null): JsonObject {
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
        InnerJson.canonicalize(inner) // 结构与 v/kind/id/ts 校验
        lastAcceptedSeqValue = envelope.seq
        return inner
    }
}
