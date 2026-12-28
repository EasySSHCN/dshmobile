package com.dshmobile.app.security

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url

/**
 * Keystore AES-GCM 包裹后的密文（不含明文、私钥或密钥句柄）。
 * 编码形状：`1:<alias>:<ivB64Url>:<ctB64Url>`（alias 仅 [A-Za-z0-9._-]；iv 12B；ct 含 16B GCM tag）。
 * 该编码只包含密文与公开元数据，可安全存入 SharedPreferences/DataStore（明文永不落盘）。
 */
class WrappedSecret(
    val version: Int,
    val alias: String,
    val nonce: ByteArray,
    val ciphertext: ByteArray,
) {
    init {
        if (version != 1) throw SecretVaultException("vault_encode", "unsupported wrapped secret version")
        if (!ALIAS_RE.matches(alias)) throw SecretVaultException("vault_encode", "bad alias")
        if (nonce.size != NONCE_BYTES) throw SecretVaultException("vault_encode", "bad nonce length")
        if (ciphertext.size < TAG_BYTES) throw SecretVaultException("vault_encode", "bad ciphertext length")
    }

    fun encode(): String = "$version:$alias:${B64Url.encode(nonce)}:${B64Url.encode(ciphertext)}"

    override fun toString(): String = "WrappedSecret(version=$version, alias=$alias, bytes=${ciphertext.size})"

    companion object {
        const val NONCE_BYTES = 12
        const val TAG_BYTES = 16
        private val ALIAS_RE = Regex("^[A-Za-z0-9._-]{1,64}$")
        private val VERSION_RE = Regex("^[1-9][0-9]*$")

        fun decode(text: String): WrappedSecret {
            val parts = text.split(':')
            if (parts.size != 4) throw SecretVaultException("vault_decode", "bad wrapped secret")
            if (!VERSION_RE.matches(parts[0])) throw SecretVaultException("vault_decode", "bad version")
            val version = parts[0].toIntOrNull() ?: throw SecretVaultException("vault_decode", "bad version")
            if (!ALIAS_RE.matches(parts[1])) throw SecretVaultException("vault_decode", "bad alias")
            val nonce = try {
                B64Url.decode(parts[2], expectedBytes = NONCE_BYTES, field = "wrapped.nonce")
            } catch (_: ProtocolException) {
                throw SecretVaultException("vault_decode", "bad nonce")
            }
            val ct = try {
                B64Url.decode(parts[3], field = "wrapped.ct")
            } catch (_: ProtocolException) {
                throw SecretVaultException("vault_decode", "bad ciphertext")
            }
            if (ct.size < TAG_BYTES) throw SecretVaultException("vault_decode", "bad ciphertext")
            return WrappedSecret(version, parts[1], nonce, ct)
        }
    }
}

/**
 * 密钥包裹抽象：生产实现 = AndroidKeyStore AES-256-GCM（StrongBox 优先，回退 TEE/软件）；
 * JVM 测试用内存替身（AES-GCM，见 test/FakeSecretVault.kt）。明文私钥永不落盘。
 */
interface SecretVault {
    fun seal(alias: String, plaintext: ByteArray, aad: ByteArray): WrappedSecret
    fun open(secret: WrappedSecret, aad: ByteArray): ByteArray
    fun delete(alias: String)
    fun contains(alias: String): Boolean
}

/** reason: vault_unavailable / vault_key_missing / vault_corrupt / vault_key_invalidated / vault_decode / vault_encode。 */
class SecretVaultException(val reason: String, message: String) : Exception(message)

/** 包装后的安全存储描述（reason → 用户可读中文，不泄露任何密文/明文）。 */
object SecretVaultMessages {
    fun userMessage(reason: String): String = when (reason) {
        "vault_corrupt", "vault_decode", "vault_key_invalidated" -> "本机安全存储数据损坏，请重新配对"
        "vault_key_missing" -> "本机安全密钥缺失，请重新配对"
        "vault_unavailable" -> "本机安全存储不可用，请稍后重试"
        else -> "本机安全存储异常，请重试"
    }
}

