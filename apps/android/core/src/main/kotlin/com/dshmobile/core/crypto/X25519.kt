package com.dshmobile.core.crypto

import com.dshmobile.core.ProtocolException
import org.bouncycastle.math.ec.rfc7748.X25519
import java.security.SecureRandom

/** 原始 32 字节 X25519 密钥对（与 Node RawKeyPair 的 privateKey/publicKey 对应）。 */
class RawKeyPair(
    val privateKey: ByteArray,
    val publicKey: ByteArray,
)

/**
 * X25519（RFC 7748），基于 BouncyCastle 1.80.2 lightweight API（设计项/设计项）。
 * - 不导出 DER/SPKI/PKCS8，直接使用原始 32 字节；
 * - 私钥标量钳位由 BC 内部完成（与 Node crypto 行为一致）；
 * - 全零共享秘密（低阶点）拒绝，抛 key_invalid / x25519_low_order。
 */
object X25519Crypto {
    const val KEY_BYTES = 32

    private fun requireKey(bytes: ByteArray, field: String) {
        if (bytes.size != KEY_BYTES) {
            throw ProtocolException("key_invalid", field, "x25519_length")
        }
    }

    /** 生成 X25519 密钥对（CSPRNG = java.security.SecureRandom）。 */
    fun generateKeyPair(random: SecureRandom = SecureRandom()): RawKeyPair {
        val privateKey = ByteArray(KEY_BYTES)
        X25519.generatePrivateKey(random, privateKey)
        val publicKey = ByteArray(KEY_BYTES)
        X25519.generatePublicKey(privateKey, 0, publicKey, 0)
        return RawKeyPair(privateKey, publicKey)
    }

    /** 由 32 字节私钥推导原始 32 字节公钥（标量钳位由 BC 完成）。 */
    fun publicFromPrivate(privateKey: ByteArray): ByteArray {
        requireKey(privateKey, "privateKey")
        val publicKey = ByteArray(KEY_BYTES)
        X25519.generatePublicKey(privateKey, 0, publicKey, 0)
        return publicKey
    }

    /** X25519 ECDH；对低阶点（全零共享秘密）抛 key_invalid。 */
    fun sharedSecret(privateKey: ByteArray, publicKey: ByteArray): ByteArray {
        requireKey(privateKey, "privateKey")
        requireKey(publicKey, "publicKey")
        val shared = ByteArray(KEY_BYTES)
        val ok = X25519.calculateAgreement(privateKey, 0, publicKey, 0, shared, 0)
        if (!ok) throw ProtocolException("key_invalid", "publicKey", "x25519_low_order")
        return shared
    }
}
