package com.dshmobile.app.model

import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import com.dshmobile.core.settings.HiddenSessions

/**
 * P0 懒创建：新会话草稿独立本地持久化（DataStore 键 new_session_draft_v1；不与任何已有 server sessionId 绑定）。
 * - 按设备/账号维度隔离：scope = deviceId + "|" + hostFingerprint；parse 仅在 scope 完全匹配时返回内容，不跨账号串内容；
 * - 未提交输入返回时保存；空/仅空白且无 pendingSessionId → 清除（不留空草稿）；
 * - pendingSessionId 仅在创建成功但发送尚未确认时写入本草稿局部（重开继续重试不再重复 create）；
 * - 发送成功（accepted）后清空整条草稿。
 */
data class NewSessionDraft(val text: String = "", val pendingSessionId: String = "")

object NewSessionDraftLogic {
    const val KEY_NEW_SESSION_DRAFT_V1 = "new_session_draft_v1"
    const val MAX_TEXT_BYTES = 256 * 1024

    fun normalizeScope(deviceId: String, hostFingerprint: String): String {
        val d = deviceId.trim()
        val h = hostFingerprint.trim()
        return if (d.isEmpty() && h.isEmpty()) "" else "$d|$h"
    }

    fun clamp(text: String): String = HiddenSessions.clampUtf8Bytes(text, MAX_TEXT_BYTES)

    fun encode(scope: String, text: String, pendingSessionId: String): String {
        if (scope.isEmpty()) return ""
        val t = clamp(text)
        val p = pendingSessionId.takeIf { it.isNotBlank() && it.length <= 256 } ?: ""
        if (t.isBlank() && p.isEmpty()) return ""
        val obj = jsonObject {
            put("v", 1)
            put("scope", scope)
            put("text", t)
            put("pendingSessionId", p)
        }
        return MiniJson.stringify(obj)
    }

    fun parse(raw: String, expectedScope: String): NewSessionDraft {
        if (raw.isBlank() || expectedScope.isEmpty()) return NewSessionDraft()
        return try {
            val o = MiniJson.parse(raw) as? JsonObject ?: return NewSessionDraft()
            val v = (o["v"] as? JsonNumber)?.raw?.toLongOrNull()
            if (v != 1L) return NewSessionDraft()
            val scope = (o["scope"] as? JsonString)?.value ?: return NewSessionDraft()
            if (scope != expectedScope) return NewSessionDraft()
            val text = (o["text"] as? JsonString)?.value ?: ""
            val pending = (o["pendingSessionId"] as? JsonString)?.value ?: ""
            val p = pending.takeIf { it.length <= 256 } ?: ""
            NewSessionDraft(clamp(text), p)
        } catch (_: Exception) {
            NewSessionDraft()
        }
    }
}
