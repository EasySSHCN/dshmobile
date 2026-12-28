package com.dshmobile.app.ota

import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.security.MessageDigest
import java.util.Base64

/** 公钥文档（与 p57 `manifest-pubkey.json` 同形；raw 公钥 base64 32B）。 */
data class OtaPublicKeyDoc(
    val schema: String,
    val algorithm: String,
    val keyId: String,
    val publicKey: String,
    val publicKeyEncoding: String,
    val publicKeySpkiDerBase64: String?,
    val signatureEncoding: String,
    val signatureBytes: Long?,
    val status: String?,
) {
    companion object {
        fun fromJson(json: JsonValue?): OtaPublicKeyDoc? {
            val o = json as? JsonObject ?: return null
            fun str(key: String): String? = (o[key] as? JsonString)?.value
            val sigBytes = (o["signatureBytes"] as? JsonNumber)?.raw?.toLongOrNull()
            return OtaPublicKeyDoc(
                schema = str("schema") ?: "",
                algorithm = str("algorithm") ?: "",
                keyId = str("keyId") ?: "",
                publicKey = str("publicKey") ?: "",
                publicKeyEncoding = str("publicKeyEncoding") ?: "",
                publicKeySpkiDerBase64 = str("publicKeySpkiDerBase64"),
                signatureEncoding = str("signatureEncoding") ?: "",
                signatureBytes = sigBytes,
                status = str("status"),
            )
        }
    }
}

data class OtaPubkeyError(val code: String, val path: String, val message: String)

data class OtaVerifyResult(val ok: Boolean, val reason: String? = null, val message: String = "")

class OtaBase64Exception(val reason: String, message: String) : Exception(message)

data class OtaStoredManifest(
    val manifest: OtaManifest,
    val rawBytes: ByteArray,
)

/**
 * Ed25519 验签（BouncyCastle 1.80.2 `Ed25519Signer`/`Ed25519PublicKeyParameters`；不自造算法）、
 * `.sig` 严格标准 base64（88 ASCII 字符 → 64B，无空白/换行）、公钥文档校验、灰度桶。
 */
object OtaCrypto {
    private val BASE64_RE = Regex("^[A-Za-z0-9+/]+={0,2}$")
    private val NON_SIG_CHAR_RE = Regex("[^A-Za-z0-9+/=]")
    private val HEX = "0123456789abcdef"

    fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

    fun sha256Hex(bytes: ByteArray): String {
        val d = sha256(bytes)
        val sb = StringBuilder(d.size * 2)
        for (b in d) {
            val v = b.toInt() and 0xFF
            sb.append(HEX[v ushr 4]).append(HEX[v and 0x0F])
        }
        return sb.toString()
    }

    /** 与 p57 `decodeStrictBase64` 同语义：长度/字符集/规范重编码/期望字节数。 */
    @Throws(OtaBase64Exception::class)
    fun decodeStrictBase64(text: String?, expectedBytes: Int? = null): ByteArray {
        if (text == null) throw OtaBase64Exception("signature_encoding_invalid", "base64 must be a string")
        if (text.isEmpty() || text.length % 4 != 0 || !BASE64_RE.matches(text)) {
            throw OtaBase64Exception("signature_encoding_invalid", "base64 encoding invalid")
        }
        val buf = try {
            Base64.getDecoder().decode(text)
        } catch (_: IllegalArgumentException) {
            throw OtaBase64Exception("signature_encoding_invalid", "base64 encoding invalid")
        }
        if (Base64.getEncoder().encodeToString(buf) != text) {
            throw OtaBase64Exception("signature_encoding_invalid", "base64 is not canonical")
        }
        if (expectedBytes != null && buf.size != expectedBytes) {
            throw OtaBase64Exception("signature_length_invalid", "base64 decoded to ${buf.size} bytes, expected $expectedBytes")
        }
        return buf
    }

    fun keyIdFromRawPublicKey(rawBase64: String): String {
        val raw = decodeStrictBase64(rawBase64, OtaConstants.PUBLIC_KEY_BYTES)
        return OtaConstants.KEY_ID_PREFIX + sha256Hex(raw).substring(0, 16)
    }

    fun validatePublicKeyDocument(doc: OtaPublicKeyDoc?): List<OtaPubkeyError> {
        val errors = ArrayList<OtaPubkeyError>()
        if (doc == null) {
            errors.add(OtaPubkeyError("pubkey_not_object", "", "public key document must be an object"))
            return errors
        }
        if (doc.schema != OtaConstants.PUBKEY_SCHEMA_ID) errors.add(OtaPubkeyError("pubkey_schema_invalid", "schema", "schema must be ${OtaConstants.PUBKEY_SCHEMA_ID}"))
        if (doc.algorithm != OtaConstants.SIGNATURE_ALGORITHM) errors.add(OtaPubkeyError("pubkey_algorithm_invalid", "algorithm", "algorithm must be ${OtaConstants.SIGNATURE_ALGORITHM}"))
        if (doc.signatureEncoding != OtaConstants.SIGNATURE_ENCODING) errors.add(OtaPubkeyError("pubkey_sig_encoding_invalid", "signatureEncoding", "signatureEncoding must be ${OtaConstants.SIGNATURE_ENCODING}"))
        if (doc.status == null || doc.status !in OtaConstants.PUBKEY_STATUSES) {
            errors.add(OtaPubkeyError("pubkey_status_invalid", "status", "status must be one of ${OtaConstants.PUBKEY_STATUSES.joinToString(", ")}"))
        }
        if (!doc.keyId.startsWith(OtaConstants.KEY_ID_PREFIX)) errors.add(OtaPubkeyError("pubkey_keyid_invalid", "keyId", "keyId invalid"))
        try {
            val raw = decodeStrictBase64(doc.publicKey, OtaConstants.PUBLIC_KEY_BYTES)
            val expectedKeyId = OtaConstants.KEY_ID_PREFIX + sha256Hex(raw).substring(0, 16)
            if (doc.keyId != expectedKeyId) {
                errors.add(OtaPubkeyError("pubkey_keyid_mismatch", "keyId", "keyId does not match public key fingerprint"))
            }
            if (doc.publicKeySpkiDerBase64 != null) {
                val expectedSpki = hexToBytes(OtaConstants.ED25519_SPKI_DER_PREFIX_HEX) + raw
                val spki = try {
                    Base64.getDecoder().decode(doc.publicKeySpkiDerBase64)
                } catch (_: IllegalArgumentException) {
                    null
                }
                if (spki == null || !spki.contentEquals(expectedSpki)) {
                    errors.add(OtaPubkeyError("pubkey_spki_mismatch", "publicKeySpkiDerBase64", "SPKI public key does not match raw publicKey"))
                }
            }
        } catch (_: OtaBase64Exception) {
            errors.add(OtaPubkeyError("pubkey_invalid", "publicKey", "publicKey must be strict base64 of 32 bytes"))
        }
        return errors
    }

    private fun hexToBytes(hex: String): ByteArray {
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            out[i] = hex.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
        return out
    }

    /**
     * Ed25519 对原始字节验签。`rawPublicKeyBase64` 为 32B raw 公钥的 base64。
     * 返回 reason 与 Node `verifyBytes` 对齐：public_key_invalid / signature_encoding_invalid /
     * signature_length_invalid / signature_invalid。
     */
    fun verifyBytes(bytes: ByteArray, sigBase64: String?, rawPublicKeyBase64: String?): OtaVerifyResult {
        val rawPublicKey: ByteArray = try {
            if (rawPublicKeyBase64 == null) throw OtaBase64Exception("public_key_invalid", "public key invalid")
            decodeStrictBase64(rawPublicKeyBase64, OtaConstants.PUBLIC_KEY_BYTES)
        } catch (_: Exception) {
            return OtaVerifyResult(false, "public_key_invalid", "public key invalid")
        }
        if (sigBase64 == null || sigBase64.length != OtaConstants.SIGNATURE_BASE64_LENGTH) {
            val reason = when {
                sigBase64 != null && NON_SIG_CHAR_RE.containsMatchIn(sigBase64) -> "signature_encoding_invalid"
                sigBase64 != null && sigBase64.length % 4 == 0 -> "signature_length_invalid"
                else -> "signature_encoding_invalid"
            }
            return OtaVerifyResult(false, reason, "signature base64 must be exactly 88 characters")
        }
        val sig = try {
            decodeStrictBase64(sigBase64, OtaConstants.SIGNATURE_BYTES)
        } catch (e: OtaBase64Exception) {
            return OtaVerifyResult(false, e.reason, e.message ?: "signature encoding invalid")
        }
        var ok = false
        try {
            val signer = Ed25519Signer()
            signer.init(false, Ed25519PublicKeyParameters(rawPublicKey, 0))
            signer.update(bytes, 0, bytes.size)
            ok = signer.verifySignature(sig)
        } catch (_: Exception) {
            ok = false
        }
        return if (ok) OtaVerifyResult(true) else OtaVerifyResult(false, "signature_invalid", "Ed25519 signature verification failed")
    }

    /** 严格 UTF-8 解码（非法字节返回 null；与 Node TextDecoder fatal 对齐，剥离首个 BOM）。 */
    fun decodeUtf8Strict(bytes: ByteArray): String? {
        val decoder = Charsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
        val text = try {
            decoder.decode(ByteBuffer.wrap(bytes)).toString()
        } catch (_: CharacterCodingException) {
            return null
        }
        return if (text.isNotEmpty() && text[0] == '\uFEFF') text.substring(1) else text
    }

    /** 灰度桶：uint32_be(sha256(utf8(installId))[0..3]) % 100。 */
    fun rolloutBucket(installId: String?): Int {
        if (installId == null || installId.isEmpty()) throw IllegalArgumentException("installId must be a non-empty string")
        val d = sha256(installId.toByteArray(Charsets.UTF_8))
        val v = ((d[0].toLong() and 0xFF) shl 24) or ((d[1].toLong() and 0xFF) shl 16) or
            ((d[2].toLong() and 0xFF) shl 8) or (d[3].toLong() and 0xFF)
        return (v % 100L).toInt()
    }

    /** 16B 随机数 → 32 位小写 hex 安装 ID。 */
    fun newInstallId(random: java.security.SecureRandom = java.security.SecureRandom()): String {
        val bytes = ByteArray(16)
        random.nextBytes(bytes)
        val sb = StringBuilder(32)
        for (b in bytes) {
            val v = b.toInt() and 0xFF
            sb.append(HEX[v ushr 4]).append(HEX[v and 0x0F])
        }
        return sb.toString()
    }

    fun hexEncode(bytes: ByteArray): String {
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            val v = b.toInt() and 0xFF
            sb.append(HEX[v ushr 4]).append(HEX[v and 0x0F])
        }
        return sb.toString()
    }
}
