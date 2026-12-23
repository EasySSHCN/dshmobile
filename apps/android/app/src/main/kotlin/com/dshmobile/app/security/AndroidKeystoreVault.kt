package com.dshmobile.app.security

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import com.dshmobile.core.crypto.utf8
import java.security.KeyStore
import java.security.UnrecoverableKeyException
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 生产安全存储：Android Keystore AES-256-GCM（设计项：优先 StrongBox，不可用回退 TEE/软件；
 * 不启用生物识别/锁屏绑定 setUserAuthenticationRequired(false)）。
 *
 * 设计：
 *  - Keystore 密钥别名 = `dshmobile.vault.<alias>`，不可导出；每个逻辑 secret 独立 AES 密钥。
 *  - 包裹时 Keystore 生成随机 12B IV（setRandomizedEncryptionRequired(true)），
 *    返回 [WrappedSecret]（IV + 密文/tag）存 SharedPreferences（只存密文，不存明文）；
 *  - GCM AAD = 版本字节(0x01) || alias || 0x00 || 调用方上下文（把密文绑定到逻辑用途/设备公钥/名称）；
 *  - 解包失败（tag 错/密钥被失效/密钥丢失）→ SecretVaultException(reason)，调用方提示“安全存储损坏，请重新配对”；
 *  - 清除 = 删除 Keystore 条目 + 覆盖/删除密文条目（见 SecureStore.eraseDeviceIdentity）。
 *
 * 未验：Android Keystore/StrongBox 行为只能在真机仪器测试（测试设备 审批）验证；JVM 单测覆盖编码与
 * SecureStore 逻辑（使用 FakeSecretVault）。Android Keystore 不支持 X25519，软件私钥的明文只存在于
 * 握手期间的内存（残余风险见文档 §威胁模型）。
 */
class AndroidKeystoreVault(
    private val keyStoreProvider: String = ANDROID_KEYSTORE,
    private val preferStrongBox: Boolean = true,
) : SecretVault {

    private val lock = Any()

    /** 最近一次生成密钥是否实际使用了 StrongBox（仅诊断/测试观察，不含秘密）。 */
    @Volatile
    var lastKeyUsedStrongBox: Boolean = false
        private set

    private fun keyStore(): KeyStore = KeyStore.getInstance(keyStoreProvider).apply { load(null) }

    private fun keyAlias(alias: String): String = "$KEY_PREFIX$alias"

    private fun ensureKey(alias: String): SecretKey {
        synchronized(lock) {
            val ks = try {
                keyStore()
            } catch (e: Exception) {
                throw SecretVaultException("vault_unavailable", "keystore load failed: ${e.javaClass.simpleName}")
            }
            val ksAlias = keyAlias(alias)
            try {
                if (ks.containsAlias(ksAlias)) {
                    val existing = ks.getKey(ksAlias, null) as? SecretKey
                        ?: throw SecretVaultException("vault_key_missing", "keystore entry is not a secret key")
                    lastKeyUsedStrongBox = false
                    return existing
                }
            } catch (e: SecretVaultException) {
                throw e
            } catch (e: Exception) {
                throw SecretVaultException("vault_unavailable", "keystore read failed: ${e.javaClass.simpleName}")
            }
            // 首次：StrongBox 优先，失败回退普通 TEE/软件
            if (preferStrongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                try {
                    val key = generateKey(ksAlias, strongBox = true)
                    lastKeyUsedStrongBox = true
                    return key
                } catch (e: Exception) {
                    if (!(e is StrongBoxUnavailableException || e is java.security.ProviderException ||
                            e is java.security.InvalidAlgorithmParameterException || e is IllegalStateException)
                    ) {
                        throw SecretVaultException("vault_unavailable", "strongbox keygen failed: ${e.javaClass.simpleName}")
                    }
                    // 回退
                }
            }
            try {
                val key = generateKey(ksAlias, strongBox = false)
                lastKeyUsedStrongBox = false
                return key
            } catch (e: Exception) {
                throw SecretVaultException("vault_unavailable", "keygen failed: ${e.javaClass.simpleName}")
            }
        }
    }

    private fun generateKey(ksAlias: String, strongBox: Boolean): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, keyStoreProvider)
        val builder = KeyGenParameterSpec.Builder(
            ksAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .setUserAuthenticationRequired(false)
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setIsStrongBoxBacked(true)
        }
        generator.init(builder.build())
        return generator.generateKey()
    }

    override fun seal(alias: String, plaintext: ByteArray, aad: ByteArray): WrappedSecret {
        val key = ensureKey(alias)
        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key)
            cipher.updateAAD(aadFor(alias, aad))
            val ct = cipher.doFinal(plaintext)
            WrappedSecret(1, alias, cipher.iv, ct)
        } catch (e: SecretVaultException) {
            throw e
        } catch (e: Exception) {
            throw SecretVaultException("vault_unavailable", "seal failed: ${e.javaClass.simpleName}")
        }
    }

    override fun open(secret: WrappedSecret, aad: ByteArray): ByteArray {
        synchronized(lock) {
            val ks = try {
                keyStore()
            } catch (e: Exception) {
                throw SecretVaultException("vault_unavailable", "keystore load failed: ${e.javaClass.simpleName}")
            }
            val ksAlias = keyAlias(secret.alias)
            val key: SecretKey = try {
                if (!ks.containsAlias(ksAlias)) throw SecretVaultException("vault_key_missing", "keystore key missing")
                ks.getKey(ksAlias, null) as? SecretKey
                    ?: throw SecretVaultException("vault_key_missing", "keystore entry is not a secret key")
            } catch (e: SecretVaultException) {
                throw e
            } catch (e: UnrecoverableKeyException) {
                throw SecretVaultException("vault_corrupt", "keystore key unrecoverable")
            } catch (e: Exception) {
                throw SecretVaultException("vault_unavailable", "keystore read failed: ${e.javaClass.simpleName}")
            }
            try {
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, secret.nonce))
                cipher.updateAAD(aadFor(secret.alias, aad))
                return cipher.doFinal(secret.ciphertext)
            } catch (e: AEADBadTagException) {
                throw SecretVaultException("vault_corrupt", "gcm tag mismatch")
            } catch (e: KeyPermanentlyInvalidatedException) {
                throw SecretVaultException("vault_key_invalidated", "keystore key invalidated")
            } catch (e: Exception) {
                throw SecretVaultException("vault_corrupt", "open failed: ${e.javaClass.simpleName}")
            }
        }
    }

    override fun delete(alias: String) {
        synchronized(lock) {
            try {
                val ks = keyStore()
                val ksAlias = keyAlias(alias)
                if (ks.containsAlias(ksAlias)) ks.deleteEntry(ksAlias)
            } catch (e: Exception) {
                throw SecretVaultException("vault_unavailable", "delete failed: ${e.javaClass.simpleName}")
            }
        }
    }

    override fun contains(alias: String): Boolean = try {
        keyStore().containsAlias(keyAlias(alias))
    } catch (_: Exception) {
        false
    }

    private fun aadFor(alias: String, context: ByteArray): ByteArray =
        byteArrayOf(0x01) + alias.utf8() + byteArrayOf(0x00) + context

    companion object {
        const val ANDROID_KEYSTORE = "AndroidKeyStore"
        const val KEY_PREFIX = "dshmobile.vault."
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val TAG_BITS = 128
    }
}
