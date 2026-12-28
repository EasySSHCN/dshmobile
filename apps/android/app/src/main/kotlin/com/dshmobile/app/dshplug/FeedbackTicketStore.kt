package com.dshmobile.app.dshplug

import com.dshmobile.app.model.FeedbackLogic
import com.dshmobile.app.model.FeedbackRecord
import com.dshmobile.app.security.BlobStore
import com.dshmobile.app.security.SecretVault
import com.dshmobile.app.security.SecretVaultException
import com.dshmobile.app.security.WrappedSecret
import com.dshmobile.core.crypto.utf8
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * 反馈回执本地安全存储（规范 §3.2：ticket 只返回一次，客户端本地安全保存，不写日志/不上传）：
 *  - 记录 JSON（id/ticket/type/content/contact/createdAt/status/reply/repliedAt/updatedAt）用 SecretVault
 *    （Android Keystore AES-GCM）包裹后存 BlobStore；SharedPreferences 仅见密文；
 *  - AAD 绑定用途版本；alias 独立于配对密钥（feedback_records）；
 *  - 密文损坏/别名不符 → SecretVaultException(vault_corrupt)，不返回部分数据。
 */
class FeedbackTicketStore(
    private val vault: SecretVault,
    private val blobs: BlobStore,
) {
    suspend fun loadAll(): List<FeedbackRecord> = withContext(Dispatchers.IO) {
        val raw = blobs.get(KEY_WRAPPED) ?: return@withContext emptyList()
        val wrapped = try {
            WrappedSecret.decode(raw)
        } catch (_: Exception) {
            throw SecretVaultException("vault_corrupt", "bad feedback ticket blob")
        }
        if (wrapped.alias != ALIAS) throw SecretVaultException("vault_corrupt", "bad feedback ticket alias")
        val plain = vault.open(wrapped, AAD)
        val text = String(plain, Charsets.UTF_8)
        try { plain.fill(0) } catch (_: Exception) {}
        FeedbackLogic.decodeRecords(text)
    }

    suspend fun saveAll(records: List<FeedbackRecord>) = withContext(Dispatchers.IO) {
        val plain = FeedbackLogic.encodeRecords(records).toByteArray(Charsets.UTF_8)
        val wrapped = vault.seal(ALIAS, plain, AAD)
        try { plain.fill(0) } catch (_: Exception) {}
        blobs.put(KEY_WRAPPED, wrapped.encode())
    }

    suspend fun add(record: FeedbackRecord): List<FeedbackRecord> {
        val next = listOf(record) + loadAll().filter { it.id != record.id }
        saveAll(next)
        return next
    }

    suspend fun update(record: FeedbackRecord): List<FeedbackRecord> {
        val cur = loadAll()
        val next = if (cur.any { it.id == record.id }) cur.map { if (it.id == record.id) record else it } else listOf(record) + cur
        saveAll(next)
        return next
    }

    suspend fun find(id: String): FeedbackRecord? = loadAll().firstOrNull { it.id == id }

    /**
     * 删除指定 id 的本机反馈回执（含 ticket/reply/status）。仅改本机密文存储，不触碰服务端。
     * 返回是否确实删除了记录；删除后列表为空时直接移除密文 blob，避免残留。
     */
    suspend fun delete(id: String): Boolean {
        val cur = loadAll()
        val next = cur.filterNot { it.id == id }
        if (next.size == cur.size) return false
        if (next.isEmpty()) blobs.remove(KEY_WRAPPED) else saveAll(next)
        return true
    }

    companion object {
        const val ALIAS = "feedback_records"
        const val KEY_WRAPPED = "feedback_records_wrapped"
        private const val AAD_TEXT = "dshmobile|feedback|v1"
        val AAD: ByteArray get() = AAD_TEXT.utf8()
    }
}
