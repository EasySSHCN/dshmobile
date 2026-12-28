package com.dshmobile.app.model

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import com.dshmobile.core.json.jsonObject

/**
 * 会话输入框草稿纯逻辑（2026-12-24 设计记录 §7；无 UI/存储/网络依赖，JVM 可测）。
 *
 * 持久化格式 v1（DataStore 字符串键 `session_drafts_v1`；与 Harmony `sessionDraftsV1` 同格式）：
 * `{"v":1,"drafts":[{"sessionId":"...","text":"...","updatedAt":1766...}]}`
 *
 * 上限：sessionId 非空 ≤256；单条草稿 ≤256 KiB（UTF-8，按码点边界截断保留前缀）；
 * 最多 500 个会话；序列化总体 ≤2 MiB；超限时按 updatedAt 最旧优先淘汰其它会话（尽量保留刚保存会话）。
 */
data class SessionDraft(
    val sessionId: String,
    val text: String,
    val updatedAt: Long,
)

/** upsertDraft 结果：归一化后的列表 + 是否发生 256 KiB 截断。 */
data class DraftUpsert(
    val drafts: List<SessionDraft>,
    val clamped: Boolean,
)

object DraftStoreLogic {
    const val FORMAT_VERSION = 1
    const val KEY_SESSION_DRAFTS_V1 = "session_drafts_v1"
    const val MAX_ID_LENGTH = 256
    const val MAX_DRAFT_BYTES = 256 * 1024
    const val MAX_DRAFTS = 500
    const val MAX_JSON_BYTES = 2 * 1024 * 1024

    /** 读取某会话草稿文本（无则空串）。 */
    fun draftFor(drafts: List<SessionDraft>, sessionId: String): String =
        drafts.firstOrNull { it.sessionId == sessionId }?.text ?: ""

    /**
     * 写入/覆盖草稿：空文本 = 删除该会话草稿；单条 >256 KiB 时保留 UTF-8 码点边界前缀并置 clamped。
     * 非法 sessionId（空/超 256）→ 原样返回。
     */
    fun upsertDraft(drafts: List<SessionDraft>, sessionId: String, text: String, nowMs: Long): DraftUpsert {
        if (!isValidId(sessionId)) return DraftUpsert(drafts, false)
        if (text.isEmpty()) return DraftUpsert(drafts.filter { it.sessionId != sessionId }, false)
        val clampedText = clampText(text)
        val clamped = clampedText.length != text.length
        val base = drafts.filter { it.sessionId != sessionId }
        return DraftUpsert(base + SessionDraft(sessionId, clampedText, nowMs), clamped)
    }

    /** 删除某会话草稿。 */
    fun removeDraft(drafts: List<SessionDraft>, sessionId: String): List<SessionDraft> {
        if (sessionId.isEmpty()) return drafts
        return drafts.filter { it.sessionId != sessionId }
    }

    /**
     * 比对后清除（compare-and-clear）：仅当该会话草稿当前文本等于 [text] 才删除，避免误删发送后新输入。
     */
    fun clearIfMatches(drafts: List<SessionDraft>, sessionId: String, text: String): List<SessionDraft> {
        if (sessionId.isEmpty()) return drafts
        val cur = drafts.firstOrNull { it.sessionId == sessionId } ?: return drafts
        return if (cur.text == text) drafts.filter { it.sessionId != sessionId } else drafts
    }

    /** 按已知会话 id 清理草稿（完整列表加载成功路径调用）。 */
    fun pruneDrafts(drafts: List<SessionDraft>, knownIds: Set<String>): List<SessionDraft> =
        drafts.filter { it.sessionId in knownIds }

    /**
     * 上限淘汰：归一化后保证 ≤500 条且序列化 ≤2 MiB；每次淘汰 updatedAt 最旧的「其它会话」草稿，
     * 尽量保留 [keepSessionId]（刚保存的当前会话）；只剩 keep 时不再淘汰。
     */
    fun evictForCaps(drafts: List<SessionDraft>, keepSessionId: String? = null): List<SessionDraft> {
        var list = normalize(drafts)
        while (list.size > MAX_DRAFTS) {
            val victim = pickVictim(list, keepSessionId) ?: break
            list = list.filter { it.sessionId != victim }
        }
        while (utf8ByteLength(toJson(list)) > MAX_JSON_BYTES) {
            val victim = pickVictim(list, keepSessionId) ?: break
            list = list.filter { it.sessionId != victim }
        }
        return list
    }

    /** 序列化（归一化 + 上限；结果保证 ≤500 条且 ≤2 MiB）。 */
    fun serialize(drafts: List<SessionDraft>): String = toJson(evictForCaps(drafts, null))

    /** 容错解析：坏 JSON / 版本不符 → 空列表；坏条目/字段类型不对逐字段回退（跳过该条），不崩溃；结果已归一化并受上限约束。 */
    fun parse(raw: String?): List<SessionDraft> {
        if (raw.isNullOrBlank()) return emptyList()
        val root = try {
            MiniJson.parse(raw) as? JsonObject ?: return emptyList()
        } catch (_: Exception) {
            return emptyList()
        }
        val version = (root["v"] as? JsonNumber)?.raw?.toLongOrNull()
        if (version != FORMAT_VERSION.toLong()) return emptyList()
        val arr = root["drafts"] as? JsonArray ?: return emptyList()
        val out = ArrayList<SessionDraft>()
        arr.items.forEach { item ->
            val o = item as? JsonObject ?: return@forEach
            val id = (o["sessionId"] as? JsonString)?.value ?: return@forEach
            val text = (o["text"] as? JsonString)?.value ?: return@forEach
            val at = (o["updatedAt"] as? JsonNumber)?.raw?.toLongOrNull() ?: 0L
            if (!isValidId(id) || text.isEmpty()) return@forEach
            out.add(SessionDraft(id, clampText(text), at))
        }
        return evictForCaps(out, null)
    }

    /** 单条草稿截断：≤256 KiB UTF-8 原样；超限按 UTF-8 码点边界保留能放下的最长前缀。 */
    fun clampText(text: String): String {
        if (utf8ByteLength(text) <= MAX_DRAFT_BYTES) return text
        val sb = StringBuilder()
        var bytes = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            val n = Character.charCount(cp)
            val piece = if (n == 1) text.substring(i, i + 1) else text.substring(i, i + n)
            val b = utf8ByteLength(piece)
            if (bytes + b > MAX_DRAFT_BYTES) break
            sb.append(piece)
            bytes += b
            i += n
        }
        return sb.toString()
    }

    // ------------------------------------------------------------------ internal

    private fun isValidId(id: String): Boolean = id.isNotEmpty() && id.length <= MAX_ID_LENGTH

    private fun utf8ByteLength(text: String): Int = text.toByteArray(Charsets.UTF_8).size

    /** 归一化：丢弃非法 id / 空文本；同 id 保留 updatedAt 较新者（相等取后者）；单条截断到 256 KiB。 */
    private fun normalize(drafts: List<SessionDraft>): List<SessionDraft> {
        val byId = LinkedHashMap<String, SessionDraft>()
        for (d in drafts) {
            if (!isValidId(d.sessionId)) continue
            val text = clampText(d.text)
            if (text.isEmpty()) continue
            val cand = SessionDraft(d.sessionId, text, d.updatedAt)
            val prev = byId[d.sessionId]
            if (prev == null || cand.updatedAt >= prev.updatedAt) byId[d.sessionId] = cand
        }
        return byId.values.toList()
    }

    /** 淘汰候选：若指定 keep 且列表多于 1 条，只在其它会话里选 updatedAt 最小者（同时间按 id 确定性排序）。 */
    private fun pickVictim(list: List<SessionDraft>, keepSessionId: String?): String? {
        val hasKeep = keepSessionId != null && list.any { it.sessionId == keepSessionId }
        val candidates = if (hasKeep && list.size > 1) list.filter { it.sessionId != keepSessionId } else list
        if (candidates.isEmpty()) return null
        return candidates.minWithOrNull(compareBy<SessionDraft> { it.updatedAt }.thenBy { it.sessionId })?.sessionId
    }

    private fun toJson(drafts: List<SessionDraft>): String {
        val obj = jsonObject {
            put("v", FORMAT_VERSION)
            put("drafts", JsonArray(drafts.map { d ->
                jsonObject {
                    put("sessionId", d.sessionId)
                    put("text", d.text)
                    put("updatedAt", d.updatedAt)
                }
            }))
        }
        return MiniJson.stringify(obj)
    }
}
