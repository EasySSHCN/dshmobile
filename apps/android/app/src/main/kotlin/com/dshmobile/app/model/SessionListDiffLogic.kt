package com.dshmobile.app.model

/**
 * 0.3.3 会话列表客户端 diff 局部刷新 —— 共享契约 v1 的 Android 纯逻辑实现（无 UI/存储/网络依赖，JVM 可测）。
 *
 * 口径（与 Harmony 对齐，见 docs/0.3.3-会话列表diff局部刷新设计-20261225.md §三）：
 * - 行身份 = sessionId；内容变化 = updatedAt 变化，或同 updatedAt 下非身份内容签名变化（标题/运行态/可用性/归档态/workspace 元数据/显示时间 lastMessageAt）；
 * - normalizeRows：按 sessionId 去重——位置取首次出现、内容取最后一次出现；空 id 丢弃；
 * - 本地装饰（未读 unreadCounts、连接状态 connection、置顶/手动排序 sessionOrder）不进入内容签名/稳定 key；
 * - 未变化行在 applyPage 中复用旧 SessionView 实例（===），供 Compose 跳过未变化卡片；
 * - 仅改变客户端合并/渲染，不改 gateway/协议；开关关闭时由 AppController 走原 SessionListLogic.sessionsOnListSuccess 路径。
 */
data class SessionListDiffResult(
    val added: List<String>,
    val removed: List<String>,
    val changed: List<String>,
    val unchanged: List<String>,
    /** 归一化后的会话 id 序列是否变化（新增/删除/顺序调整）。 */
    val orderChanged: Boolean,
) {
    val hasContentChange: Boolean get() = added.isNotEmpty() || removed.isNotEmpty() || changed.isNotEmpty()
}

data class SessionListPageResult(
    val rows: List<SessionView>,
    val diff: SessionListDiffResult,
)

object SessionListDiffLogic {
    /** 回滚开关键（DataStore 布尔键；默认 false → 原整表刷新路径）。 */
    const val KEY_SESSION_LIST_DIFF_ENABLED = "sessionListDiffEnabled"

    /** 行稳定 key 前缀（置顶区与普通区共用同一 key；不含 updatedAt/未读/连接/分区）。 */
    const val ROW_KEY_PREFIX = "s_"
    const val PINNED_HEADER_KEY = "h_pinned"

    /** 行稳定 key：`s_<sessionId>`（跨置顶/普通移动保持同一 key，只移动不重建）。 */
    fun rowKey(sessionId: String): String = ROW_KEY_PREFIX + sessionId

    /** 普通 workspace 分组组头 key（不含行内容/未读/连接/归档在途）。 */
    fun groupHeaderKey(groupKey: String): String = "h_$groupKey"

    /** 普通 workspace 分组展开/收起按钮 key。 */
    fun groupFooterKey(groupKey: String): String = "f_$groupKey"

    /**
     * 非身份内容字段签名（用 \u0000 分隔，null 与空串区分）。
     * 0.4.4 起末位追加显示时间（lastMessageAt>0 取之，否则 updatedAt）——
     * 同 updatedAt 下助手回复推进显示时间也能识别为内容变化（与 Harmony 对齐）。
     */
    fun rowContentSignature(row: SessionView): String = buildString {
        append(row.title).append('\u0000')
        append(if (row.running) '1' else '0').append('\u0000')
        append(if (row.agentAvailable) '1' else '0').append('\u0000')
        append(if (row.archived) '1' else '0').append('\u0000')
        append(row.workspaceId ?: "\u0001").append('\u0000')
        append(row.workspaceTitle ?: "\u0001").append('\u0000')
        append(row.workspacePath ?: "\u0001").append('\u0000')
        append(SessionListLogic.sessionListDisplayTime(row).toString())
    }

    /** 内容版本：sessionId + updatedAt + 内容签名哈希（主依据 updatedAt，同 updatedAt 的内容变化也能识别）。 */
    fun contentVersion(row: SessionView): String =
        row.sessionId + "@" + row.updatedAt + "#" + hash8(rowContentSignature(row))

    /** 单行是否变化：updatedAt 不同，或内容签名不同（内容相同但对象不同 → 不变化）。 */
    fun rowChanged(prev: SessionView, next: SessionView): Boolean =
        if (prev === next) false
        else prev.updatedAt != next.updatedAt || rowContentSignature(prev) != rowContentSignature(next)

    /**
     * 归一化：按 sessionId 去重。LinkedHashMap 的 put 保持首次出现位置，重复 id 覆盖内容 →
     * 位置取首次、内容取最后一次；空/空白 sessionId 丢弃。
     */
    fun normalizeRows(rows: List<SessionView>): List<SessionView> {
        val map = LinkedHashMap<String, SessionView>()
        for (row in rows) {
            if (row.sessionId.isBlank()) continue
            map[row.sessionId] = row
        }
        return map.values.toList()
    }

    /** O(n) 差异：added/changed/unchanged 按 next 顺序，removed 按 prev 顺序；仅比较 id + 内容签名。 */
    fun diffRows(prevRows: List<SessionView>, nextRows: List<SessionView>): SessionListDiffResult {
        val prev = normalizeRows(prevRows)
        val next = normalizeRows(nextRows)
        val prevById = prev.associateBy { it.sessionId }
        val nextIds = next.mapTo(HashSet()) { it.sessionId }
        val added = ArrayList<String>()
        val changed = ArrayList<String>()
        val unchanged = ArrayList<String>()
        for (row in next) {
            val p = prevById[row.sessionId]
            when {
                p == null -> added.add(row.sessionId)
                rowChanged(p, row) -> changed.add(row.sessionId)
                else -> unchanged.add(row.sessionId)
            }
        }
        val removed = prev.filter { it.sessionId !in nextIds }.map { it.sessionId }
        val orderChanged = prev.map { it.sessionId } != next.map { it.sessionId }
        return SessionListDiffResult(added, removed, changed, unchanged, orderChanged)
    }

    /**
     * 分页/刷新合并：reset=true 以入参页为全集；reset=false 在旧列表后追加新页，再归一化（首现位置、末现内容）。
     * 未变化行复用 prev 中实例（===）；变化/新增行使用新实例；返回 rows 供状态提交、diff 供测试/诊断。
     */
    fun applyPage(prevRows: List<SessionView>, pageRows: List<SessionView>, reset: Boolean): SessionListPageResult {
        val prev = normalizeRows(prevRows)
        val next = normalizeRows(if (reset) pageRows else prev + pageRows)
        val prevById = prev.associateBy { it.sessionId }
        val rows = next.map { row ->
            val p = prevById[row.sessionId]
            if (p != null && !rowChanged(p, row)) p else row
        }
        return SessionListPageResult(rows, diffRows(prev, rows))
    }

    /** 乱序/过期响应守卫（与 AppController.listSeq 语义一致：仅 incoming >= current 可应用）。 */
    fun shouldApplySeq(incomingSeq: Int, currentSeq: Int): Boolean = incomingSeq >= currentSeq

    /** 运行时自动回退原因（安全枚举，不含 sessionId/标题/正文）。 */
    const val FALLBACK_REASON_EXCEPTION = "exception"
    const val FALLBACK_REASON_INCONSISTENT = "inconsistent"

    /**
     * 运行时一致性校验（回退保护）：applyPage 结果必须与「按契约重新归一化的期望行」逐项一致，
     * 否则判定为坏数据/实现异常，由 AppController 回退旧整表路径（不改开关、不丢排序/未读/连接/滚动）。
     */
    fun isConsistentPageResult(
        prevRows: List<SessionView>,
        pageRows: List<SessionView>,
        reset: Boolean,
        result: SessionListPageResult,
    ): Boolean {
        val prev = normalizeRows(prevRows)
        val expected = normalizeRows(if (reset) pageRows else prev + pageRows)
        val rows = result.rows
        if (rows.size != expected.size) return false
        val expectedIds = expected.map { it.sessionId }
        if (rows.map { it.sessionId } != expectedIds) return false
        val expectedById = expected.associateBy { it.sessionId }
        for (row in rows) {
            val e = expectedById[row.sessionId] ?: return false
            if (rowChanged(e, row)) return false
        }
        val prevIds = prev.map { it.sessionId }.toHashSet()
        val expectedIdSet = expectedIds.toHashSet()
        val diff = result.diff
        val classified = diff.added + diff.changed + diff.unchanged
        if (classified.size != expected.size || classified.toHashSet() != expectedIdSet) return false
        if (diff.added.toHashSet() != expectedIdSet - prevIds) return false
        if (diff.removed.toHashSet() != prevIds - expectedIdSet) return false
        if (diff.removed.size != diff.removed.toSet().size) return false
        val prevById = prev.associateBy { it.sessionId }
        val changedExpected = expected.filter { e ->
            val p = prevById[e.sessionId]
            p != null && rowChanged(p, e)
        }.map { it.sessionId }.toHashSet()
        if (diff.changed.toHashSet() != changedExpected) return false
        return true
    }

    private fun hash8(text: String): String {
        var h = 0x811c9dc5.toInt()
        for (ch in text) {
            h = h xor ch.code
            h *= 0x01000193
        }
        return (h.toUInt()).toString(16).padStart(8, '0')
    }
}
