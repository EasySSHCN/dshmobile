package com.dshmobile.core.protocol

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.crypto.Hkdf
import com.dshmobile.core.crypto.HmacSha256
import com.dshmobile.core.crypto.X25519Crypto
import com.dshmobile.core.crypto.constantTimeEquals
import com.dshmobile.core.crypto.utf8
import java.io.ByteArrayOutputStream

enum class Role { HOST, DEVICE }

/** 连接密钥材料（§4.2）；role 仅用于派生方向，不参与最终字节。 */
class ConnectionKeys(
    val role: Role,
    val mix: ByteArray,
    val master: ByteArray,
    val requestKey: ByteArray,
    val responseKey: ByteArray,
    val hostProofKey: ByteArray,
    val deviceProofKey: ByteArray,
    val kid: String,
)

/** 配对密钥调度（二维码路径，对应 packages/protocol derivePairingKeySchedule）。 */
class PairingKeySchedule(
    val pairingMaster: ByteArray,
    val pairingMasterKey: ByteArray,
    val hostProofKey: ByteArray,
    val deviceProofKey: ByteArray,
    val sas: String,
    val requestKey: ByteArray,
    val responseKey: ByteArray,
    val kid: String,
)

object V1Keys {
    /** 公钥指纹：SHA-256(pub) 截断前 16 字节，base64url 无填充。 */
    fun hostFingerprint(publicKey: ByteArray): String {
        if (publicKey.size != V1.PUBLIC_KEY_BYTES) {
            throw ProtocolException("key_invalid", "publicKey", "x25519_length")
        }
        return B64Url.encode(HmacSha256.sha256(publicKey).copyOf(V1.FINGERPRINT_BYTES))
    }

    /**
     * 连接密钥派生：
     *   ikm = DH(e,e) || DH(s,e) || DH(e,s)
     *   master = HKDF-SHA256(ikm, "dsh-mobile/v1|hkdf-salt", "dsh-mobile/v1|e2e|handshake", 32)
     *   requestKey/responseKey/hostProofKey/deviceProofKey/kid 由 master 用同 salt 派生。
     * 角色定义（保证两端 se/es 顺序一致）：
     *   host:   se = DH(hostStatic, deviceEph), es = DH(hostEph, deviceStatic)
     *   device: se = DH(deviceEph, hostStatic), es = DH(deviceStatic, hostEph)
     */
    fun deriveConnectionKeys(
        role: Role,
        staticPrivateKey: ByteArray,
        ephemeralPrivateKey: ByteArray,
        peerStaticPublicKey: ByteArray,
        peerEphemeralPublicKey: ByteArray,
    ): ConnectionKeys {
        val ee = X25519Crypto.sharedSecret(ephemeralPrivateKey, peerEphemeralPublicKey)
        val se: ByteArray
        val es: ByteArray
        if (role == Role.HOST) {
            se = X25519Crypto.sharedSecret(staticPrivateKey, peerEphemeralPublicKey)
            es = X25519Crypto.sharedSecret(ephemeralPrivateKey, peerStaticPublicKey)
        } else {
            se = X25519Crypto.sharedSecret(ephemeralPrivateKey, peerStaticPublicKey)
            es = X25519Crypto.sharedSecret(staticPrivateKey, peerEphemeralPublicKey)
        }
        val mix = ee + se + es
        val salt = V1.KDF_SALT.utf8()
        val master = Hkdf.sha256(mix, salt, V1.KDF_HANDSHAKE_MASTER.utf8(), 32)
        val requestKey = Hkdf.sha256(master, salt, V1.KDF_REQUEST_KEY.utf8(), 32)
        val responseKey = Hkdf.sha256(master, salt, V1.KDF_RESPONSE_KEY.utf8(), 32)
        val hostProofKey = Hkdf.sha256(master, salt, V1.KDF_HOST_PROOF_KEY.utf8(), 32)
        val deviceProofKey = Hkdf.sha256(master, salt, V1.KDF_DEVICE_PROOF_KEY.utf8(), 32)
        val kid = "k_" + B64Url.encode(Hkdf.sha256(master, salt, V1.KDF_KID.utf8(), V1.KID_BYTES))
        return ConnectionKeys(role, mix, master, requestKey, responseKey, hostProofKey, deviceProofKey, kid)
    }

    /** 配对密钥调度（规范补全点，见 packages/protocol/src/pairing.ts）。 */
    fun derivePairingKeySchedule(mix: ByteArray, offerSecret: ByteArray): PairingKeySchedule {
        if (mix.size != 96) throw ProtocolException("key_invalid", "mix", "length")
        if (offerSecret.size != V1.PAIRING_SECRET_BYTES) {
            throw ProtocolException("key_invalid", "offerSecret", "length")
        }
        val salt = V1.KDF_PAIRING_SALT.utf8()
        val pairingMaster = Hkdf.sha256(mix, salt, V1.KDF_PAIRING_MASTER.utf8(), 32)
        val pairingMasterKey = HmacSha256.mac(
            offerSecret,
            V1.KDF_PAIRING_MASTER_KEY.utf8() + pairingMaster,
        )
        val hostProofKey = Hkdf.sha256(pairingMasterKey, salt, V1.KDF_PAIRING_PROOF_KEY_HOST.utf8(), 32)
        val deviceProofKey = Hkdf.sha256(pairingMasterKey, salt, V1.KDF_PAIRING_PROOF_KEY_DEVICE.utf8(), 32)
        val sasBytes = Hkdf.sha256(pairingMasterKey, salt, V1.KDF_PAIRING_SAS.utf8(), 4)
        val sasValue = ((sasBytes[0].toLong() and 0xff) shl 24) or
            ((sasBytes[1].toLong() and 0xff) shl 16) or
            ((sasBytes[2].toLong() and 0xff) shl 8) or
            (sasBytes[3].toLong() and 0xff)
        val sas = (sasValue % V1.SAS_MODULUS).toString().padStart(V1.SAS_DIGITS, '0')
        val requestKey = Hkdf.sha256(pairingMasterKey, salt, V1.KDF_PAIRING_REQUEST_KEY.utf8(), 32)
        val responseKey = Hkdf.sha256(pairingMasterKey, salt, V1.KDF_PAIRING_RESPONSE_KEY.utf8(), 32)
        val kid = "p_" + B64Url.encode(
            Hkdf.sha256(pairingMasterKey, salt, V1.KDF_PAIRING_KID.utf8(), V1.KID_BYTES),
        )
        return PairingKeySchedule(
            pairingMaster,
            pairingMasterKey,
            hostProofKey,
            deviceProofKey,
            sas,
            requestKey,
            responseKey,
            kid,
        )
    }

    /** 中继令牌哈希：base64url(SHA-256("dsh-mobile/v1|relay-token|" || tokenRaw))。 */
    fun hashRelayToken(tokenRaw: ByteArray): String {
        if (tokenRaw.size != V1.RELAY_TOKEN_BYTES) {
            throw ProtocolException("relay_token_invalid", "relayToken", "length")
        }
        return B64Url.encode(HmacSha256.sha256(V1.RELAY_TOKEN_HASH_DOMAIN.utf8() + tokenRaw))
    }
}

/** 握手 transcript：域 + 字段按顺序做 4 字节大端长度前缀 + UTF-8 字节。 */
object Transcript {
    fun encode(domain: String, fields: List<String>): ByteArray {
        val out = ByteArrayOutputStream()
        for (field in listOf(domain) + fields) {
            val bytes = field.utf8()
            val len = bytes.size
            out.write((len ushr 24) and 0xff)
            out.write((len ushr 16) and 0xff)
            out.write((len ushr 8) and 0xff)
            out.write(len and 0xff)
            out.write(bytes)
        }
        return out.toByteArray()
    }

    /** proof = base64url(HMAC-SHA256(proofKey, transcript))。 */
    fun computeProof(proofKey: ByteArray, transcript: ByteArray): String =
        B64Url.encode(HmacSha256.mac(proofKey, transcript))

    fun verifyProof(proofKey: ByteArray, transcript: ByteArray, proofB64: String): Boolean {
        val provided = try {
            B64Url.decode(proofB64, expectedBytes = V1.PROOF_BYTES, field = "proof")
        } catch (_: ProtocolException) {
            return false
        }
        val expected = HmacSha256.mac(proofKey, transcript)
        return constantTimeEquals(provided, expected)
    }
}
