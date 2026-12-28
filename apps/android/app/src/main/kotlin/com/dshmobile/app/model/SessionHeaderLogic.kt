package com.dshmobile.app.model

/**
 * 会话详情页头部逻辑（2026-12-24，对齐 Harmony model/SessionHeaderLogic.ets）：
 *  - 头部下方一行显示当前会话主题（SessionView.title），title 为空/加载中/未命中 → fallback；
 *  - 未选择会话（sessionId 为空）→ noSession；
 *  - session ID 显示 = `session-` + UUID 第一段（对齐 Harmony SessionIdDisplay.ets，长 ID 截短 + UI 省略号兜底）。
 * 纯逻辑（无 Android 依赖），App 单测可复算。
 */
object SessionHeaderLogic {
    /** 主题单行归一：换行/制表/连续空白 → 单空格，去首尾空白。 */
    fun normalizeTitle(raw: String?): String =
        raw?.replace(Regex("\\s+"), " ")?.trim().orEmpty()

    /** 当前会话主题：命中且非空 → 归一化 title；未命中/空 → fallback。 */
    fun sessionTitle(sessions: List<SessionView>, sessionId: String, fallback: String): String {
        if (sessionId.isEmpty()) return fallback
        val hit = sessions.firstOrNull { it.sessionId == sessionId } ?: return fallback
        val normalized = normalizeTitle(hit.title)
        return normalized.ifEmpty { fallback }
    }

    /** 头部下方一行文案：未选会话 → noSession；否则会话主题（空/加载中 → fallback）。 */
    fun sessionTitle(sessions: List<SessionView>, sessionId: String, fallback: String, noSession: String): String {
        if (sessionId.isEmpty()) return noSession
        return sessionTitle(sessions, sessionId, fallback)
    }

    /** 会话 ID 显示形态：`session-` + UUID 第一段；空串 → ''；段数 ≤1 原样（前缀保留）。 */
    fun sessionDisplayId(raw: String): String {
        if (raw.isEmpty()) return ""
        val hasPrefix = raw.startsWith("session-")
        val body = if (hasPrefix) raw.substring("session-".length) else raw
        val parts = body.split('-')
        if (parts.size <= 1) return raw
        val kept = parts[0]
        return if (hasPrefix) "session-$kept" else kept
    }
}
