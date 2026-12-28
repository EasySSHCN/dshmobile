package com.dshmobile.core.crypto

import com.dshmobile.core.ProtocolException
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * AES-256-GCM（12 字节 nonce / 16 字节 tag / AAD 原始字节）。
 * 按准备方案：使用 JCA `AES/GCM/NoPadding`（API 28+ 稳定），不自行实现密码原语。
 * 输出布局与协议 v1 一致：ciphertext || tag(16B)；解密失败统一 aead_auth_failed。
 */
object AesGcm {
    const val KEY_BYTES = 32
    const val NONCE_BYTES = 12
    const val TAG_BYTES = 16

    fun seal(plaintext: ByteArray, key: ByteArray, nonce: ByteArray, aad: ByteArray): ByteArray {
        checkKey(key)
        checkNonce(nonce)
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BYTES * 8, nonce))
            cipher.updateAAD(aad)
            return cipher.doFinal(plaintext)
        } catch (e: GeneralSecurityException) {
            throw ProtocolException("key_invalid", "seal", "aes_gcm")
        }
    }

    fun open(ciphertext: ByteArray, key: ByteArray, nonce: ByteArray, aad: ByteArray): ByteArray {
        checkKey(key)
        checkNonce(nonce)
        if (ciphertext.size < TAG_BYTES) {
            throw ProtocolException("aead_auth_failed", "ciphertext", "short")
        }
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BYTES * 8, nonce))
            cipher.updateAAD(aad)
            return cipher.doFinal(ciphertext)
        } catch (_: GeneralSecurityException) {
            throw ProtocolException("aead_auth_failed", "ciphertext", "auth")
        }
    }

    private fun checkKey(key: ByteArray) {
        if (key.size != KEY_BYTES) throw ProtocolException("key_invalid", "key", "aes256_length")
    }

    private fun checkNonce(nonce: ByteArray) {
        if (nonce.size != NONCE_BYTES) throw ProtocolException("nonce_invalid", "nonce", "length")
    }
}
