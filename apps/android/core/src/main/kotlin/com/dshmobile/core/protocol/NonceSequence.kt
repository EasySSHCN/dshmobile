package com.dshmobile.core.protocol

import com.dshmobile.core.ProtocolException
import java.security.SecureRandom

/**
 * 96 位 nonce 序列：4 字节前缀 + 8 字节大端无符号计数器（§4.4）。
 * 每方向每密钥独立；计数器从 0 开始；达到 2^31 帧或计数器耗尽抛 rekey_required。
 */
class NonceSequence(
    prefix: ByteArray? = null,
    startCounter: ULong = 0u,
    framesEmitted: Long = 0L,
) {
    private val prefixBytes: ByteArray
    private var counter: ULong
    private var counterExhausted: Boolean = false

    var framesEmitted: Long = 0L
        private set

    init {
        if (prefix != null) {
            if (prefix.size != V1.NONCE_PREFIX_BYTES) {
                throw ProtocolException("nonce_invalid", "noncePrefix", "length")
            }
            prefixBytes = prefix.copyOf()
        } else {
            prefixBytes = ByteArray(V1.NONCE_PREFIX_BYTES).also { SecureRandom().nextBytes(it) }
        }
        counter = startCounter
        if (framesEmitted < 0 || framesEmitted > V1.MAX_FRAMES_PER_KEY) {
            throw ProtocolException("nonce_invalid", "framesEmitted", "range")
        }
        this.framesEmitted = framesEmitted
    }

    val prefix: ByteArray get() = prefixBytes.copyOf()

    val nextCounter: ULong get() = counter

    fun next(): ByteArray {
        if (framesEmitted >= V1.MAX_FRAMES_PER_KEY) {
            throw ProtocolException("rekey_required", "nonce", "max_frames")
        }
        if (counterExhausted) {
            throw ProtocolException("rekey_required", "nonce", "counter_exhausted")
        }
        val nonce = ByteArray(V1.NONCE_BYTES)
        System.arraycopy(prefixBytes, 0, nonce, 0, V1.NONCE_PREFIX_BYTES)
        val c = counter
        for (i in 0 until 8) {
            nonce[V1.NONCE_PREFIX_BYTES + i] = (c shr (56 - i * 8)).toByte()
        }
        if (counter == ULong.MAX_VALUE) {
            counterExhausted = true
        } else {
            counter += 1u
        }
        framesEmitted += 1
        return nonce
    }
}
