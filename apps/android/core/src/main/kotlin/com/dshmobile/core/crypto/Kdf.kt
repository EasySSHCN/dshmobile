package com.dshmobile.core.crypto

import com.dshmobile.core.ProtocolException
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.macs.HMac
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter

/** HKDF-SHA256（RFC 5869），基于 BouncyCastle 1.80.2。 */
object Hkdf {
    /** RFC 5869 上界：255 * HashLen = 255 * 32 = 8160。 */
    const val MAX_LENGTH = 8160

    fun sha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        if (length <= 0 || length > MAX_LENGTH) {
            throw ProtocolException("key_invalid", "length", "hkdf_length")
        }
        try {
            val generator = HKDFBytesGenerator(SHA256Digest())
            generator.init(HKDFParameters(ikm, salt, info))
            val out = ByteArray(length)
            generator.generateBytes(out, 0, length)
            return out
        } catch (e: ProtocolException) {
            throw e
        } catch (_: RuntimeException) {
            throw ProtocolException("key_invalid", "ikm", "hkdf")
        }
    }
}

/** HMAC-SHA256 / SHA-256（BouncyCastle 1.80.2）。 */
object HmacSha256 {
    fun mac(key: ByteArray, data: ByteArray): ByteArray {
        if (key.isEmpty()) throw ProtocolException("key_invalid", "key", "hmac_key")
        val mac = HMac(SHA256Digest())
        mac.init(KeyParameter(key))
        mac.update(data, 0, data.size)
        val out = ByteArray(mac.macSize)
        mac.doFinal(out, 0)
        return out
    }

    fun sha256(data: ByteArray): ByteArray {
        val digest = SHA256Digest()
        digest.update(data, 0, data.size)
        val out = ByteArray(digest.digestSize)
        digest.doFinal(out, 0)
        return out
    }
}
