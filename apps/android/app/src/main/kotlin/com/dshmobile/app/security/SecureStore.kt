package com.dshmobile.app.security

import android.content.Context
import android.content.SharedPreferences
import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.crypto.utf8
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.pairing.DeviceIdentity
import com.dshmobile.core.pairing.PairedDeviceRecord
import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.relay.RelayLogic

/** 密文/非敏感元数据 blob 存储（SharedPreferences 或内存替身；不存放明文私钥/token）。 */
interface BlobStore {
    fun get(key: String): String?
    fun put(key: String, value: String)
    fun remove(key: String)
}

/** SharedPreferences 实现；remove 用 commit() 保证清除动作同步落地。 */
class SharedPreferencesBlobStore(private val prefs: SharedPreferences) : BlobStore {
    override fun get(key: String): String? = prefs.getString(key, null)
    override fun put(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }

    override fun remove(key: String) {
        prefs.edit().remove(key).commit()
    }

    companion object {
        const val PREFS_NAME = "dshmobile_secure"
        fun from(context: Context): SharedPreferencesBlobStore =
            SharedPreferencesBlobStore(context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE))
    }
}

/** 已配对元数据（不含 relay token 明文；token 单独 Keystore 包裹存储）。 */
data class PairedMeta(
    val deviceId: String,
    val deviceName: String,
    val hostFingerprint: String,
    val hostStaticPub: String,
    val relayUrl: String,
    val relayTokenHash: String,
    val pairedAt: Long,
) {
    fun toJsonString(): String = MiniJson.stringify(JsonObject(LinkedHashMap<String, com.dshmobile.core.json.JsonValue>().apply {
        put("deviceId", JsonString(deviceId))
        put("deviceName", JsonString(deviceName))
        put("hostFingerprint", JsonString(hostFingerprint))
        put("hostStaticPub", JsonString(hostStaticPub))
        put("relayUrl", JsonString(relayUrl))
        put("relayTokenHash", JsonString(relayTokenHash))
        put("pairedAt", JsonNumber(pairedAt.toString()))
    }))

    companion object {
        fun fromJsonString(text: String): PairedMeta? {
            val obj = try {
                MiniJson.parse(text) as? JsonObject
            } catch (_: Exception) {
                null
            } ?: return null
            val deviceId = (obj["deviceId"] as? JsonString)?.value ?: return null
            val deviceName = (obj["deviceName"] as? JsonString)?.value ?: return null
            val hostFingerprint = (obj["hostFingerprint"] as? JsonString)?.value ?: return null
            val hostStaticPub = (obj["hostStaticPub"] as? JsonString)?.value ?: return null
            val relayUrl = (obj["relayUrl"] as? JsonString)?.value ?: return null
            val relayTokenHash = (obj["relayTokenHash"] as? JsonString)?.value ?: return null
            val pairedAt = (obj["pairedAt"] as? JsonNumber)?.raw?.toLongOrNull() ?: return null
            return PairedMeta(deviceId, deviceName, hostFingerprint, hostStaticPub, relayUrl, relayTokenHash, pairedAt)
        }
    }
}

/**
 * 安全存储业务封装（设备静态 X25519 私钥 + relay token 经 Keystore AES-GCM 包裹；配对元数据为非敏感 JSON）：
 *
 *  - 设备私钥：软件生成 32B X25519 → SecretVault 包裹（alias=device_key；AAD 绑定公钥+设备名+用途版本）→
 *    只存 WrappedSecret 编码 + 公钥 + 设备名；握手时解包到内存 DeviceIdentity，best-effort 清零副本。
 *  - relay token：canonical 43 字符 ASCII 字节 → SecretVault 包裹（alias=relay_token；AAD 绑定用途版本）；
 *    读出校验 canonical；非法 → 视为损坏（不返回部分值）。
 *  - 擦除/轮换：vault.delete(alias) + 覆盖空串 + 同步 remove blob；轮换=擦除后重新生成（新密钥）。
 *  - 损坏：解包失败/公钥不一致/token 非 canonical → SecretVaultException(vault_corrupt)，UI 提示“请重新配对”。
 *
 * 不存明文私钥/token 到 SharedPreferences/DataStore/日志；toString 不输出秘密。
 */
class SecureStore(
    private val vault: SecretVault,
    private val blobs: BlobStore,
    private val random: java.security.SecureRandom = java.security.SecureRandom(),
) {
    companion object {
        const val ALIAS_DEVICE_KEY = "device_key"
        const val ALIAS_RELAY_TOKEN = "relay_token"
        private const val KEY_DEVICE_WRAPPED = "device_key_wrapped"
        private const val KEY_DEVICE_PUB = "device_key_public"
        private const val KEY_DEVICE_NAME = "device_key_name"
        private const val KEY_RELAY_TOKEN_WRAPPED = "relay_token_wrapped"
        private const val KEY_PAIRED_META = "paired_meta"
        /** LAN 直连 bridge 证书指纹 pin（公开指纹，非密钥/非 token；随配对记录清除，首次 TOFU 写入）。 */
        private const val KEY_LAN_CERT_FP = "lan_cert_fp"
        private const val AAD_DEVICE_PREFIX = "dshmobile|device-static-x25519|v1|"
        private const val AAD_RELAY_TOKEN = "dshmobile|relay-token|v1"
    }

    // ------------------------------------------------------------------ device identity

    fun hasDeviceIdentity(): Boolean = blobs.get(KEY_DEVICE_WRAPPED) != null

    private fun deviceAad(publicB64: String, name: String): ByteArray =
        (AAD_DEVICE_PREFIX + publicB64 + "|" + name).utf8()

    /** 读取已有设备身份；不存在返回 null；存在但解包/完整性失败 → SecretVaultException(vault_corrupt)。 */
    fun loadDeviceIdentity(): DeviceIdentity? {
        val wrappedText = blobs.get(KEY_DEVICE_WRAPPED) ?: return null
        val pub = blobs.get(KEY_DEVICE_PUB)
        val name = blobs.get(KEY_DEVICE_NAME)
        if (pub == null || name == null) {
            throw SecretVaultException("vault_corrupt", "device identity metadata missing")
        }
        val wrapped = try {
            WrappedSecret.decode(wrappedText)
        } catch (e: SecretVaultException) {
            throw SecretVaultException("vault_corrupt", "device identity blob decode failed")
        }
        if (wrapped.alias != ALIAS_DEVICE_KEY) throw SecretVaultException("vault_corrupt", "device identity alias mismatch")
        val privateKey = vault.open(wrapped, deviceAad(pub, name))
        try {
            if (privateKey.size != 32) throw SecretVaultException("vault_corrupt", "device private key length")
            val identity = DeviceIdentity.fromPrivateKey(name, privateKey)
            if (identity.deviceStaticPub != pub) throw SecretVaultException("vault_corrupt", "device public key mismatch")
            return identity
        } catch (e: SecretVaultException) {
            throw e
        } catch (e: ProtocolException) {
            throw SecretVaultException("vault_corrupt", "device identity invalid")
        } finally {
            privateKey.fill(0)
        }
    }

    /** 已有则返回；否则生成并保存。vault 解包失败向上抛（调用方提示重新配对，不静默覆盖旧密钥）。 */
    fun loadOrCreateDeviceIdentity(deviceName: String): DeviceIdentity {
        loadDeviceIdentity()?.let { return it }
        val identity = DeviceIdentity.generate(deviceName, random)
        storeDeviceIdentity(identity)
        return identity
    }

    fun storeDeviceIdentity(identity: DeviceIdentity) {
        val priv = identity.privateKeyCopy()
        try {
            val wrapped = vault.seal(ALIAS_DEVICE_KEY, priv, deviceAad(identity.deviceStaticPub, identity.name))
            // 先写公钥/名称，最后写密文：中途失败不会留下“有密文无公钥”的可误解包状态
            blobs.put(KEY_DEVICE_PUB, identity.deviceStaticPub)
            blobs.put(KEY_DEVICE_NAME, identity.name)
            blobs.put(KEY_DEVICE_WRAPPED, wrapped.encode())
        } finally {
            priv.fill(0)
        }
    }

    /** 轮换设备静态密钥：删除旧密钥与密文，再生成新密钥（需重新配对）。 */
    fun rotateDeviceIdentity(deviceName: String): DeviceIdentity {
        eraseDeviceIdentity()
        val identity = DeviceIdentity.generate(deviceName, random)
        storeDeviceIdentity(identity)
        return identity
    }

    /** 安全擦除设备密钥：删除 Keystore 密钥 + 同步移除密文/公钥/名称。 */
    fun eraseDeviceIdentity() {
        try {
            vault.delete(ALIAS_DEVICE_KEY)
        } finally {
            blobs.put(KEY_DEVICE_WRAPPED, "")
            blobs.remove(KEY_DEVICE_WRAPPED)
            blobs.remove(KEY_DEVICE_PUB)
            blobs.remove(KEY_DEVICE_NAME)
        }
    }

    // ------------------------------------------------------------------ relay token

    fun storeRelayToken(token: String) {
        val raw = RelayLogic.encodeRelayTokenStorage(token) // 校验 canonical；失败抛 ProtocolException
        try {
            val wrapped = vault.seal(ALIAS_RELAY_TOKEN, raw, AAD_RELAY_TOKEN.utf8())
            blobs.put(KEY_RELAY_TOKEN_WRAPPED, wrapped.encode())
        } finally {
            raw.fill(0)
        }
    }

    /** 读出 canonical token；不存在返回 null；解包失败/非 canonical → SecretVaultException(vault_corrupt)。 */
    fun loadRelayToken(): String? {
        val text = blobs.get(KEY_RELAY_TOKEN_WRAPPED) ?: return null
        val wrapped = try {
            WrappedSecret.decode(text)
        } catch (e: SecretVaultException) {
            throw SecretVaultException("vault_corrupt", "relay token blob decode failed")
        }
        if (wrapped.alias != ALIAS_RELAY_TOKEN) throw SecretVaultException("vault_corrupt", "relay token alias mismatch")
        val raw = vault.open(wrapped, AAD_RELAY_TOKEN.utf8())
        try {
            val token = RelayLogic.decodeRelayTokenStorage(raw)
            if (token.isEmpty()) throw SecretVaultException("vault_corrupt", "relay token invalid")
            return token
        } finally {
            raw.fill(0)
        }
    }

    fun eraseRelayToken() {
        try {
            vault.delete(ALIAS_RELAY_TOKEN)
        } finally {
            blobs.put(KEY_RELAY_TOKEN_WRAPPED, "")
            blobs.remove(KEY_RELAY_TOKEN_WRAPPED)
        }
    }

    // ------------------------------------------------------------------ LAN cert pin (TOFU)

    /**
     * 读取已保存的 LAN 证书指纹 pin（原样字符串；损坏的非空值保留给判定层 → fail-closed，不静默重学）。
     * 这是公开证书的 SHA-256 指纹，不属于密钥；仍不放日志/不打印。
     */
    @Synchronized
    fun loadLanCertFp(): String? = blobs.get(KEY_LAN_CERT_FP)?.takeIf { it.isNotEmpty() }

    /**
     * 首次 TOFU 写入：仅当本机无 pin 时保存（规范化 64 hex）；已有 pin 时仅返回是否一致，
     * **绝不覆盖**（证书变更 fail-closed 回 relay）。写入值非密钥类普通字符串。
     */
    @Synchronized
    fun storeLanCertFpIfAbsent(fp: String): Boolean {
        if (!LanTransportLogic.isValidLanCertFp(fp)) return false
        val normalized = LanTransportLogic.normalizeFingerprint(fp)
        val existing = blobs.get(KEY_LAN_CERT_FP)
        if (existing.isNullOrEmpty()) {
            blobs.put(KEY_LAN_CERT_FP, normalized)
            return true
        }
        return LanTransportLogic.verifyHostFingerprint(existing, normalized)
    }

    @Synchronized
    fun eraseLanCertFp() {
        blobs.remove(KEY_LAN_CERT_FP)
    }

    // ------------------------------------------------------------------ paired metadata

    fun storePairedMeta(meta: PairedMeta) {
        blobs.put(KEY_PAIRED_META, meta.toJsonString())
    }

    fun loadPairedMeta(): PairedMeta? = blobs.get(KEY_PAIRED_META)?.let { PairedMeta.fromJsonString(it) }

    fun erasePairedMeta() {
        blobs.remove(KEY_PAIRED_META)
    }

    /** 已配对记录（token 从安全存储解包；缺失时返回 null）。用于设备客户端连接。 */
    fun loadPairedRecord(): PairedDeviceRecord? {
        val meta = loadPairedMeta() ?: return null
        val token = loadRelayToken() ?: return null
        return PairedDeviceRecord(
            deviceId = meta.deviceId,
            deviceName = meta.deviceName,
            hostFingerprint = meta.hostFingerprint,
            hostStaticPub = meta.hostStaticPub,
            relayUrl = meta.relayUrl,
            relayToken = token,
            relayTokenHash = meta.relayTokenHash,
            pairedAt = meta.pairedAt,
        )
    }

    /** 配对成功后保存：relay token 进 Keystore 包裹、元数据进非敏感 blob。 */
    fun savePairedRecord(record: PairedDeviceRecord) {
        // 新配对 = 新信任上下文：旧 LAN 证书 pin 作废，待首个合法 lan_offer 重新 TOFU。
        eraseLanCertFp()
        storeRelayToken(record.relayToken)
        storePairedMeta(
            PairedMeta(
                record.deviceId, record.deviceName, record.hostFingerprint, record.hostStaticPub,
                record.relayUrl, record.relayTokenHash, record.pairedAt,
            ),
        )
    }

    /** 解除配对：删除 token、配对元数据；保留设备密钥（轮换密钥才删除）。 */
    fun erasePairingOnly() {
        eraseRelayToken()
        erasePairedMeta()
        eraseLanCertFp()
    }

    /** 清除本地数据：设备密钥 + token + 配对元数据。 */
    fun eraseAll() {
        erasePairingOnly()
        eraseDeviceIdentity()
    }
}
