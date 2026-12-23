package com.dshmobile.app.model

import com.dshmobile.core.settings.HiddenSessionMeta
import com.dshmobile.core.settings.HiddenSessions

/**
 * 会话列表纯逻辑（移植 Harmony 0.2.1 SessionListLogic.ets 的会话范围/分组/折叠/归档/隐藏/空态子集）。
 * 文案与判断优先级与 Harmony 逐字一致；不含 UI/存储/网络依赖，JVM 可测。
 */
object SessionTexts {
    const val ARCHIVED_SESSION_READONLY_TEXT = "已归档会话仅可查看历史，请在电脑端取消归档后再发送"
    const val SESSION_UNREADABLE_TEXT = "该会话不可读（可能是子代理会话），请在电脑端查看"
    const val SESSION_HIDE_TOAST_TEXT = "仅在本机隐藏，可从设置恢复"
    const val SESSION_RESTORE_TOAST_TEXT = "已恢复显示"
    const val SESSION_RESTORE_ALL_TOAST_TEXT = "已恢复全部已隐藏的会话"
    const val SESSION_ARCHIVE_CONFIRM_TITLE = "归档会话"
    const val SESSION_ARCHIVE_CONFIRM_TEXT = "归档后电脑端也将归档（只读）"
    const val SESSION_ARCHIVE_SUCCESS_TEXT = "已归档，电脑端同步归档"
    const val SESSION_ALREADY_ARCHIVED_TEXT = "该会话已归档"
    const val SESSION_ARCHIVE_BUSY_TEXT = "正在归档，请稍候"
    const val SESSION_ARCHIVE_LEGACY_TEXT = "电脑端网关版本较旧，不支持归档，请升级电脑端后重试"
    const val SESSION_ARCHIVE_FAILED_TEXT = "归档失败，请稍后重试"
    const val SESSION_ALL_HIDDEN_TEXT = "会话已全部在本机隐藏，可在设置中的“已隐藏的会话”恢复"
    const val SESSION_SCOPE_EMPTY_TEXT = "当前范围内暂无会话"
    const val SESSION_LEGACY_SCOPE_TEXT = "电脑端网关版本较旧，不支持按会话范围筛选，请升级电脑端后重试"
    const val SESSION_LEGACY_SEARCH_TEXT = "电脑端网关版本较旧，不支持按标题搜索，请升级电脑端后重试"
    const val SESSION_FILTERS_HIDDEN_TEXT = "已隐藏全部会话，请在设置中打开“显示未归档会话”或“显示已归档会话”"
    const val SESSION_LOAD_FAILED_HINT = "会话列表尚未加载成功，请点击“刷新”重试（不会显示为“暂无会话”）。"
    const val SESSION_LIST_NOT_CONNECTED = "电脑端未连接"
    const val SESSION_ARCHIVE_UNAVAILABLE_ARCHIVED = "电脑端未提供归档状态，无法显示已归档会话"
    const val SESSION_ARCHIVE_UNAVAILABLE_OTHER = "电脑端未提供归档状态，已归档会话可能未正确隐藏"
    const val PHONE_WORKSPACE_TITLE = "手机端"
    const val UNGROUPED_TITLE = "未分组"
    const val PC_GROUP_PREVIEW_LIMIT = 3
    const val WORKSPACE_SCOPE_ALL = "all"
    const val WORKSPACE_SCOPE_PHONE = "phone"
    const val WORKSPACE_SCOPE_PC = "pc"
    const val SESSION_QUERY_MAX_BYTES = 128
    const val LAST_ACTIVE_PREFIX = "最后活动："
    const val RUNNING_BADGE = "● 正在生成"
}

data class WorkspaceIdentity(val key: String, val workspaceId: String, val title: String, val isPhone: Boolean)

data class SessionGroup(
    val key: String,
    val workspaceId: String,
    val title: String,
    val isPhone: Boolean,
    val items: List<SessionView>,
    val visibleItems: List<SessionView>,
    val totalCount: Int,
    val foldable: Boolean,
    val expanded: Boolean,
)

data class SessionGroupOptions(
    val hiddenIds: List<String>,
    val scope: String,
    val query: String,
    val expandedKeys: List<String>,
)

data class ArchiveActionPrecheck(val ok: Boolean, val message: String)

object SessionListLogic {
    /** 顶行「设置」「刷新」动作按钮同宽规格（dp，vc6）：沿用现有设置按钮 48dp；释放宽度归搜索框（weight）。 */
    const val TOP_ACTION_BUTTON_WIDTH_DP = 48
    /** 搜索框内右侧清除「×」图标触控目标（dp，≥48）。 */
    const val SEARCH_CLEAR_TARGET_DP = 48

    fun archiveModeFor(showActive: Boolean, showArchived: Boolean): String = when {
        showActive && showArchived -> "all"
        showActive -> "active"
        showArchived -> "archived"
        else -> "none"
    }

    fun shouldRequestSessionList(mode: String): Boolean = mode != "none"

    fun sessionFiltersHiddenText(): String = SessionTexts.SESSION_FILTERS_HIDDEN_TEXT

    fun shouldShowSessionFiltersHiddenState(mode: String, loading: Boolean): Boolean = mode == "none" && !loading

    fun clampSessionQuery(raw: String): String = HiddenSessions.clampUtf8Bytes(raw, SessionTexts.SESSION_QUERY_MAX_BYTES)

    /** 发送给网关的 query：trim 后按 128 UTF-8 字节截断；空串表示无标题过滤。 */
    fun sessionListQueryText(raw: String): String = clampSessionQuery(raw.trim())

    // ---------------------------------------------------------------------
    // 0.3.0 迭代 / vc5（项目组 2026-12-23）：会话标题多关键词 AND 搜索
    // 范围仅标题；空白（半角/全角空格、制表、换行）分隔多关键词，标题需同时包含全部关键词；
    // 归一与网关同口径：NFKC（全半角归一）+ 小写；不做分词/模糊匹配；单关键词与原有子串行为一致。
    // ---------------------------------------------------------------------

    /** 搜索归一：NFKC + 小写（与网关 normalizeForSearch 同口径）。 */
    fun normalizeSessionSearchText(text: String): String =
        java.text.Normalizer.normalize(text, java.text.Normalizer.Form.NFKC).lowercase()

    /** 多关键词拆分：归一后按空白分隔，忽略空片段；空串/纯空白返回空列表（=不过滤）。 */
    fun sessionQueryTerms(query: String): List<String> {
        val normalized = normalizeSessionSearchText(query).trim()
        if (normalized.isEmpty()) return emptyList()
        return normalized.split(Regex("\\s+")).filter { it.isNotEmpty() }
    }

    private fun sessionTitleMatchesTerms(title: String, terms: List<String>): Boolean {
        if (terms.isEmpty()) return true
        val normalizedTitle = normalizeSessionSearchText(title)
        return terms.all { normalizedTitle.contains(it) }
    }

    /** 单个会话标题是否匹配多关键词（AND；空 query 恒真）。 */
    fun sessionTitleMatchesQuery(title: String, query: String): Boolean =
        sessionTitleMatchesTerms(title, sessionQueryTerms(query))

    /** 按标题多关键词 AND 过滤会话（保持原顺序；空 query 返回副本=不过滤）。 */
    fun filterSessionsByQuery(sessions: List<SessionView>, query: String): List<SessionView> {
        val terms = sessionQueryTerms(query)
        if (terms.isEmpty()) return sessions.toList()
        return sessions.filter { sessionTitleMatchesTerms(it.title, terms) }
    }

    fun sessionNoMatchText(query: String): String = "没有匹配“$query”的会话"

    fun shouldShowNoMatchState(hasSessions: Boolean, loading: Boolean, errorText: String, query: String, archiveMode: String): Boolean =
        archiveMode != "none" && !hasSessions && !loading && errorText.isEmpty() && query.isNotEmpty()

    fun sessionArchiveUnavailableText(known: Boolean, supported: Boolean, mode: String): String {
        if (!known || supported) return ""
        return if (mode == "archived") SessionTexts.SESSION_ARCHIVE_UNAVAILABLE_ARCHIVED else SessionTexts.SESSION_ARCHIVE_UNAVAILABLE_OTHER
    }

    fun shouldFallbackToLegacySessionList(code: String, sentExtended: Boolean, legacyMode: Boolean): Boolean =
        code == "invalid_argument" && sentExtended && !legacyMode

    fun sessionLegacySearchUnsupportedText(): String = SessionTexts.SESSION_LEGACY_SEARCH_TEXT

    /** 旧网关响应没有 archived 字段：只保留可确定的未归档项（不猜测归档态）。 */
    fun legacyFallbackSessions(items: List<SessionView>, mode: String, query: String): List<SessionView> {
        if (mode == "none" || mode == "archived" || query.isNotEmpty()) return emptyList()
        return items.filter { !it.archived }
    }

    fun isUnreadableHistoryError(code: String): Boolean = code == "conflict"

    fun sessionsHidingUnreadable(list: List<SessionView>, unreadableIds: List<String>): List<SessionView> =
        list.filter { it.sessionId !in unreadableIds }

    /** 成功后列表合并：reset=true 替换；reset=false 追加到旧列表之后（保留旧列表顺序）。 */
    fun sessionsOnListSuccess(existing: List<SessionView>, incoming: List<SessionView>, reset: Boolean): List<SessionView> =
        if (reset) incoming else existing + incoming

    fun findSessionArchived(list: List<SessionView>, sessionId: String): Boolean =
        list.firstOrNull { it.sessionId == sessionId }?.archived ?: false

    fun sessionStatusLabel(running: Boolean): String = if (running) "运行中" else "空闲"

    fun normalizeWorkspaceScope(scope: String?): String = when (scope) {
        SessionTexts.WORKSPACE_SCOPE_PHONE, SessionTexts.WORKSPACE_SCOPE_PC, SessionTexts.WORKSPACE_SCOPE_ALL -> scope
        else -> SessionTexts.WORKSPACE_SCOPE_ALL
    }

    fun workspaceScopeLabel(scope: String?): String = when (normalizeWorkspaceScope(scope)) {
        SessionTexts.WORKSPACE_SCOPE_PHONE -> "仅手机端"
        SessionTexts.WORKSPACE_SCOPE_PC -> "仅电脑端"
        else -> "全部"
    }

    fun normalizeWorkspacePath(path: String): String = path.trim().replace('\\', '/').lowercase()

    fun isPhoneWorkspace(title: String, path: String): Boolean {
        if (title.trim() == SessionTexts.PHONE_WORKSPACE_TITLE) return true
        val norm = normalizeWorkspacePath(path)
        if (norm.isEmpty()) return false
        return norm == "dshmobile/phone-sessions" || norm.endsWith("/dshmobile/phone-sessions")
    }

    fun sessionsHaveWorkspaceMetadata(sessions: List<SessionView>): Boolean = sessions.any {
        !it.workspaceId.isNullOrBlank() || !it.workspaceTitle.isNullOrBlank() || !it.workspacePath.isNullOrBlank()
    }

    /** 单个会话的 workspace 分组标识：无归属归入“未分组”；同标题不同 workspaceId 不合并。 */
    fun workspaceIdentityFor(s: SessionView): WorkspaceIdentity {
        val wid = s.workspaceId?.trim().orEmpty()
        val wtitle = s.workspaceTitle?.trim().orEmpty()
        val wpath = s.workspacePath?.trim().orEmpty()
        val phone = isPhoneWorkspace(wtitle, wpath)
        var title = SessionTexts.UNGROUPED_TITLE
        if (wtitle.isNotEmpty()) title = wtitle else if (phone) title = SessionTexts.PHONE_WORKSPACE_TITLE else if (wid.isNotEmpty()) title = wid
        // 项目组 2026-12-23：分组标题本地化（如 default-workspace → 默认工作区；未知目录名保留原名）。
        title = WorkspaceNames.displayName(title)
        val key = when {
            wid.isNotEmpty() -> "id:$wid"
            wtitle.isNotEmpty() -> "title:$wtitle"
            wpath.isNotEmpty() -> "path:$wpath"
            else -> "ungrouped"
        }
        return WorkspaceIdentity(key, wid, title, phone)
    }

    /** APP 侧范围兜底过滤：无任何 workspace 元数据（旧网关）时安全显示全部。 */
    fun filterSessionsByScope(sessions: List<SessionView>, scope: String): List<SessionView> {
        val s = normalizeWorkspaceScope(scope)
        val hasMeta = sessionsHaveWorkspaceMetadata(sessions)
        if (s == SessionTexts.WORKSPACE_SCOPE_ALL || !hasMeta) return sessions
        return sessions.filter { item ->
            val phone = workspaceIdentityFor(item).isPhone
            if (s == SessionTexts.WORKSPACE_SCOPE_PHONE) phone else !phone
        }
    }

    private fun makeGroup(key: String, workspaceId: String, title: String, isPhone: Boolean, items: List<SessionView>, expandedKeys: List<String>, hasQuery: Boolean): SessionGroup {
        val total = items.size
        val foldable = !isPhone && total > SessionTexts.PC_GROUP_PREVIEW_LIMIT
        val expanded = isPhone || hasQuery || total <= SessionTexts.PC_GROUP_PREVIEW_LIMIT || expandedKeys.contains(key)
        val limit = if (expanded) total else SessionTexts.PC_GROUP_PREVIEW_LIMIT
        return SessionGroup(
            key = key, workspaceId = workspaceId, title = title, isPhone = isPhone, items = items,
            visibleItems = items.take(limit), totalCount = total, foldable = foldable, expanded = expanded,
        )
    }

    /**
     * 分组：先过滤本机隐藏、按范围兜底过滤；手机端组置顶，其它组按首次出现顺序；
     * 手机端组始终展开；电脑端组默认前 3 条；搜索态全部展开；空组不产生。
     */
    fun buildSessionGroups(sessions: List<SessionView>, options: SessionGroupOptions): List<SessionGroup> {
        // 迭代 多关键词 AND：标题过滤与分组同源（APP 侧兜底；新网关已在分页前按同口径过滤）。
        val matched = filterSessionsByQuery(sessions, options.query)
        val notHidden = matched.filter { it.sessionId !in options.hiddenIds }
        val hasMeta = sessionsHaveWorkspaceMetadata(matched)
        val scope = normalizeWorkspaceScope(options.scope)
        val scoped = if (scope == SessionTexts.WORKSPACE_SCOPE_ALL || !hasMeta) notHidden else notHidden.filter { item ->
            val phone = workspaceIdentityFor(item).isPhone
            if (scope == SessionTexts.WORKSPACE_SCOPE_PHONE) phone else !phone
        }
        class Acc(val ident: WorkspaceIdentity) { val items = ArrayList<SessionView>() }
        val accs = ArrayList<Acc>()
        for (item in scoped) {
            val ident = workspaceIdentityFor(item)
            val found = accs.firstOrNull { it.ident.key == ident.key }
            if (found != null) found.items.add(item) else {
                val a = Acc(ident); a.items.add(item); accs.add(a)
            }
        }
        val hasQuery = options.query.trim().isNotEmpty()
        val groups = ArrayList<SessionGroup>()
        for (a in accs) if (a.ident.isPhone) groups.add(makeGroup(a.ident.key, a.ident.workspaceId, a.ident.title, true, a.items, options.expandedKeys, hasQuery))
        for (a in accs) if (!a.ident.isPhone) groups.add(makeGroup(a.ident.key, a.ident.workspaceId, a.ident.title, false, a.items, options.expandedKeys, hasQuery))
        return groups
    }

    /** 折叠按钮文案：电脑端组超过 3 条才有按钮；搜索态隐藏按钮（全部自动展开）。 */
    fun groupToggleLabel(group: SessionGroup, query: String): String {
        if (!group.foldable || query.trim().isNotEmpty()) return ""
        return if (group.expanded) "收起" else "展开全部(${group.totalCount})"
    }

    fun toggleExpandedGroupKey(keys: List<String>, key: String): List<String> =
        if (keys.contains(key)) keys.filter { it != key } else keys + key

    fun hiddenSessionIds(list: List<HiddenSessionMeta>): List<String> = list.map { it.sessionId }

    fun countHiddenInList(sessions: List<SessionView>, hiddenIds: List<String>): Int =
        sessions.count { it.sessionId in hiddenIds }

    fun swipeActionHideEnabled(session: SessionView): Boolean = session.sessionId.isNotEmpty()

    fun swipeActionArchiveEnabled(session: SessionView): Boolean = session.sessionId.isNotEmpty() && !session.archived

    fun canArchiveSession(session: SessionView): Boolean = session.sessionId.isNotEmpty() && !session.archived

    fun archivePrecheck(session: SessionView?, ready: Boolean, busy: Boolean): ArchiveActionPrecheck = when {
        session == null -> ArchiveActionPrecheck(false, "会话不存在或已被隐藏")
        session.archived -> ArchiveActionPrecheck(false, SessionTexts.SESSION_ALREADY_ARCHIVED_TEXT)
        !ready -> ArchiveActionPrecheck(false, "电脑端离线")
        busy -> ArchiveActionPrecheck(false, SessionTexts.SESSION_ARCHIVE_BUSY_TEXT)
        else -> ArchiveActionPrecheck(true, "")
    }

    /** 归档失败/旧网关映射（只给 toast 文案，不改本地列表）。 */
    fun sessionArchiveErrorText(code: String, legacy: Boolean): String = when {
        legacy || code == "invalid_argument" -> SessionTexts.SESSION_ARCHIVE_LEGACY_TEXT
        code == "not_found" -> "会话不存在或已被隐藏"
        code == "conflict" -> "会话正在运行，无法归档，请稍后再试"
        code == "forbidden" -> "该会话不可归档（子代理会话请在电脑端处理）"
        code == "peer_offline" -> "电脑端离线，无法归档"
        code == "timeout" -> "归档请求超时，请稍后重试"
        code == "rate_limited" -> "请求过于频繁，请稍后再试"
        else -> SessionTexts.SESSION_ARCHIVE_FAILED_TEXT
    }

    /** 归档成功后的本地列表更新：按网关返回的 archived 更新该项并应用当前归档显示模式；输入不变。 */
    fun sessionsAfterArchiveResult(list: List<SessionView>, sessionId: String, archived: Boolean, archiveMode: String): List<SessionView> {
        val out = ArrayList<SessionView>()
        for (s in list) {
            if (s.sessionId != sessionId) { out.add(s); continue }
            val updated = s.copy(archived = archived)
            if (archiveMode == "active" && archived) continue
            if (archiveMode == "archived" && !archived) continue
            out.add(updated)
        }
        return out
    }

    fun sessionLegacyScopeUnsupportedText(): String = SessionTexts.SESSION_LEGACY_SCOPE_TEXT

    fun shouldShowLegacyScopeHint(legacy: Boolean, scope: String): Boolean =
        legacy && normalizeWorkspaceScope(scope) != SessionTexts.WORKSPACE_SCOPE_ALL

    /**
     * 友好空态统一判定（返回空串=不显示空态）：
     * 全关 → 搜索无匹配 → 全部本机隐藏 → 范围限定无会话 → 暂无会话（演示模式无数据时为“无演示数据”）。
     */
    fun sessionListEmptyText(
        rawCount: Int,
        visibleCount: Int,
        hiddenInListCount: Int,
        loading: Boolean,
        errorText: String,
        query: String,
        scope: String,
        archiveMode: String,
        paired: Boolean,
    ): String {
        if (archiveMode == "none") return if (loading) "" else sessionFiltersHiddenText()
        if (loading || errorText.isNotEmpty()) return ""
        if (visibleCount > 0) return ""
        if (query.isNotEmpty()) return sessionNoMatchText(query)
        if (rawCount > 0 && hiddenInListCount >= rawCount) return SessionTexts.SESSION_ALL_HIDDEN_TEXT
        if (normalizeWorkspaceScope(scope) != SessionTexts.WORKSPACE_SCOPE_ALL) return SessionTexts.SESSION_SCOPE_EMPTY_TEXT
        if (rawCount > 0) return "暂无会话"
        return if (paired) "暂无会话" else "无演示数据"
    }

    /** 最后活动时间文案（对齐 Harmony SessionListPage.formatTime）。 */
    fun formatTime(ts: Long, now: Long): String {
        val diff = now - ts
        if (diff < 60_000L) return "刚刚"
        if (diff < 3_600_000L) return "${diff / 60_000L} 分钟前"
        if (diff < 86_400_000L) return "${diff / 3_600_000L} 小时前"
        val cal = java.util.Calendar.getInstance().apply { timeInMillis = ts }
        val mo = cal.get(java.util.Calendar.MONTH) + 1
        val da = cal.get(java.util.Calendar.DAY_OF_MONTH)
        val h = cal.get(java.util.Calendar.HOUR_OF_DAY)
        val mi = cal.get(java.util.Calendar.MINUTE)
        return "%02d-%02d %02d:%02d".format(mo, da, h, mi)
    }

    /** 连接状态文案（对齐 Harmony SessionListPage.connLabel）。 */
    fun connectionLabel(connection: String): String = when (connection) {
        "authenticated" -> "已连接（E2E 就绪）"
        "connecting" -> "正在连接…"
        "open", "handshaking" -> "握手中…"
        "reconnecting" -> "重连中…"
        "offline" -> "离线"
        else -> "未连接"
    }
}
