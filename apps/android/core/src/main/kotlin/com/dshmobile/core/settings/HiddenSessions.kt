package com.dshmobile.core.settings

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson

/** 非敏感设置键（与 Harmony Preferences 同名，便于对照与排障）。 */
object SettingsContract {
    const val KEY_HIDDEN_SESSIONS = "hiddenSessions"
    const val KEY_WORKSPACE_SCOPE = "workspaceScope"
    const val KEY_SHOW_ACTIVE_SESSIONS = "showActiveSessions"
    const val KEY_SHOW_ARCHIVED_SESSIONS = "showArchivedSessions"
    const val KEY_VOICE_MODE = "voiceMode"
    const val KEY_ONLINE_VOICE_ENABLED = "onlineVoiceEnabled"
    const val KEY_ONLINE_TTS_ENABLED = "onlineTtsEnabled"
    const val KEY_TTS_READ_MODE = "ttsReadMode"
    const val KEY_DIAGNOSTIC_LOGGING = "diagnosticLogging"
    const val KEY_DEVICE_NAME = "deviceName"
    const val KEY_RELAY_URL = "relayUrl"
    const val KEY_PAIRED_META = "pairedMeta"
    /** 语音发送方式（hold 按住说话 默认 / tap 按一下说话；Android DataStore 键按设计记录取 snake_case）。 */
    const val KEY_VOICE_SEND_MODE = "voice_send_mode"
    /** 置顶联动同步元数据（本机每端一份 JSON v1；与 Harmony Preferences 同语义）。 */
    const val KEY_SESSION_PIN_SYNC_V1 = "session_pin_sync_v1"

    const val DEFAULT_DEVICE_NAME = "DSH Phone"
    const val DEFAULT_VOICE_MODE = "pc_offline"
    const val DEFAULT_VOICE_SEND_MODE = "hold"
    const val DEFAULT_TTS_READ_MODE = "manual"
    const val DEFAULT_WORKSPACE_SCOPE = "all"
    const val DEFAULT_SHOW_ACTIVE = true
    const val DEFAULT_SHOW_ARCHIVED = false

    /** workspaceScope 仅 all/phone/pc；旧值/损坏 → all。 */
    fun normalizeWorkspaceScope(value: String?): String =
        if (value == "phone" || value == "pc") value else "all"

    fun normalizeVoiceMode(value: String?): String = when (value) {
        "pc_offline", "phone_offline", "online" -> value
        else -> DEFAULT_VOICE_MODE
    }

    fun normalizeTtsReadMode(value: String?): String = when (value) {
        "off", "manual", "auto" -> value
        else -> DEFAULT_TTS_READ_MODE
    }
}

/** 本机隐藏会话元数据（仅 sessionId/标题/隐藏时间；不含正文）。 */
data class HiddenSessionMeta(
    val sessionId: String,
    val title: String,
    val hiddenAt: Long,
)

/**
 * 本机隐藏集合（移植 Harmony SessionListLogic.ets 的 serializeHiddenSessions/parseHiddenSessions/
 * addHiddenSession/removeHiddenSession/hiddenSessionDisplayTitle；存储 key 同名 `hiddenSessions`）。
 * 仅保存 {sessionId,title,hiddenAt} JSON，上限 500，新项置顶，标题 ≤256 UTF-8 字节安全截断。
 */
object HiddenSessions {
    const val MAX = 500
    const val TITLE_MAX_BYTES = 256
    const val SESSION_ID_MAX_CHARS = 128

    /** 按 UTF-8 字节安全截断：不拆代理对、跳过孤立代理项（与 Harmony clampUtf8Bytes 一致）。 */
    fun clampUtf8Bytes(raw: String, maxBytes: Int): String {
        val out = StringBuilder()
        var bytes = 0
        var i = 0
        while (i < raw.length) {
            val code = raw[i].code
            var step = 1
            var b = 1
            if (code in 0xD800..0xDBFF) {
                if (i + 1 < raw.length) {
                    val next = raw[i + 1].code
                    if (next in 0xDC00..0xDFFF) {
                        step = 2; b = 4
                    } else {
                        i += 1; continue
                    }
                } else {
                    i += 1; continue
                }
            } else if (code in 0xDC00..0xDFFF) {
                i += 1; continue
            } else if (code >= 0x800) {
                b = 3
            } else if (code >= 0x80) {
                b = 2
            }
            if (bytes + b > maxBytes) break
            out.append(raw, i, i + step)
            bytes += b
            i += step
        }
        return out.toString()
    }

    fun hiddenSessionDisplayTitle(meta: HiddenSessionMeta): String {
        val t = meta.title.trim()
        if (t.isNotEmpty()) return t
        return if (meta.sessionId.length > 8) meta.sessionId.substring(0, 8) else meta.sessionId
    }

    fun serialize(list: List<HiddenSessionMeta>): String {
        val arr = JsonArray(list.map { m ->
            JsonObject(LinkedHashMap<String, com.dshmobile.core.json.JsonValue>().apply {
                put("sessionId", JsonString(m.sessionId))
                put("title", JsonString(m.title))
                put("hiddenAt", JsonNumber(m.hiddenAt.toString()))
            })
        })
        return MiniJson.stringify(arr)
    }

    /** 容错解析：非数组/坏 JSON → 空；忽略非法项；按 sessionId 去重；最多 MAX 条。 */
    fun parse(raw: String): List<HiddenSessionMeta> {
        val result = ArrayList<HiddenSessionMeta>()
        if (raw.isEmpty()) return result
        val parsed = try {
            MiniJson.parse(raw)
        } catch (_: Exception) {
            return result
        }
        if (parsed !is JsonArray) return result
        for (item in parsed.items) {
            if (result.size >= MAX) break
            val p = item as? JsonObject ?: continue
            val sidRaw = (p["sessionId"] as? JsonString)?.value ?: continue
            val sid = sidRaw.trim()
            if (sid.isEmpty() || sid.length > SESSION_ID_MAX_CHARS) continue
            if (result.any { it.sessionId == sid }) continue
            val titleRaw = (p["title"] as? JsonString)?.value
            val title = if (titleRaw != null) clampUtf8Bytes(titleRaw.trim(), TITLE_MAX_BYTES) else ""
            val hiddenAt = (p["hiddenAt"] as? JsonNumber)?.raw?.toDoubleOrNull()
                ?.takeIf { it.isFinite() && it >= 0 }?.let { Math.floor(it).toLong() } ?: 0L
            result.add(HiddenSessionMeta(sid, title, hiddenAt))
        }
        return result
    }

    /** 新增/更新隐藏项：置顶（最近隐藏优先），按 sessionId 去重，超上限丢弃最旧项。 */
    fun add(list: List<HiddenSessionMeta>, sessionId: String, title: String, now: Long): List<HiddenSessionMeta> {
        val out = ArrayList<HiddenSessionMeta>()
        out.add(HiddenSessionMeta(sessionId, clampUtf8Bytes(title.trim(), TITLE_MAX_BYTES), now))
        for (m in list) {
            if (out.size >= MAX) break
            if (m.sessionId == sessionId) continue
            out.add(m)
        }
        return out
    }

    fun remove(list: List<HiddenSessionMeta>, sessionId: String): List<HiddenSessionMeta> =
        list.filter { it.sessionId != sessionId }

    fun ids(list: List<HiddenSessionMeta>): List<String> = list.map { it.sessionId }
}
