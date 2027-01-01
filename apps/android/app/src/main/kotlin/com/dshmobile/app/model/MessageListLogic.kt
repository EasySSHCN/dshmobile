package com.dshmobile.app.model

import java.time.Instant
import java.time.ZoneId
import java.util.Locale

/**
 * 会话详情消息列表纯逻辑（0.2.2，对齐 Harmony model/MessageListLogic.ets）：
 * - 数据源仍按 seq 升序保存历史；仅渲染层转换为 newest-first 单列。
 * - 排序：有效发送时间降序 → 缺时间置后 → 未确认/乐观消息优先 → seq 降序 → 原始顺序（本地创建序）降序。
 * - 新消息滚动提示状态机：顶部自动跟随；下方保持位置并显示“有新消息”；自己发送强制回顶。
 * - 消息渲染内容键：包含身份/序号/时间/角色/状态/flags/文本 hash/图片摘要，不含列表 index。
 */
object MessageListLogic {
    const val NEW_MESSAGES_TEXT = "有新消息"
    const val EMPTY_MESSAGES_TEXT = "暂无消息"
    const val MESSAGE_SENDER_SELF_TEXT = "我"
    const val MESSAGE_SENDER_DSH_TEXT = "DSH"
    const val MESSAGE_SENDER_SYSTEM_TEXT = "系统"
    /** 与 Harmony SessionDetailPage.onListScroll 一致的顶部判定阈值：yOffset <= 4vp。 */
    const val TOP_THRESHOLD_DP = 4

    private data class MessageOrderRow(
        val msg: ChatMessage,
        val index: Int,
        val hasTime: Int,
        val time: Long,
        val unconfirmed: Int,
        val seq: Long,
    )

    private fun pad2(n: Int): String = if (n < 10) "0$n" else "$n"

    /** 有效发送时间：正数毫秒时间戳；其余（<=0）视为缺失。 */
    fun hasValidMessageTime(time: Long): Boolean = time > 0L

    /**
     * 发送时间展示：24h 内相对时间（刚刚/N分钟前/N小时前），更早显示本地日期时间。
     * 缺失/非法时间返回空串；时间戳晚于 now（时钟偏差）按“刚刚”处理。
     * now <= 0 时退化为完整本地日期 YYYY-MM-DD HH:mm（对齐 Harmony localDateTime）。
     */
    fun formatMessageTime(time: Long, now: Long, zone: ZoneId = ZoneId.systemDefault()): String {
        if (!hasValidMessageTime(time)) return ""
        if (hasValidMessageTime(now)) {
            if (time >= now) return "刚刚"
            val delta = now - time
            if (delta < 60_000L) return "刚刚"
            if (delta < 3_600_000L) return "${delta / 60_000L}分钟前"
            if (delta < 86_400_000L) return "${delta / 3_600_000L}小时前"
        }
        val d = Instant.ofEpochMilli(time).atZone(zone)
        val hasNow = hasValidMessageTime(now)
        val nowDate = if (hasNow) Instant.ofEpochMilli(now).atZone(zone) else d
        val datePart = if (hasNow && d.year == nowDate.year) {
            "${pad2(d.monthValue)}-${pad2(d.dayOfMonth)}"
        } else {
            String.format(Locale.ROOT, "%04d-%s-%s", d.year, pad2(d.monthValue), pad2(d.dayOfMonth))
        }
        return "$datePart ${pad2(d.hour)}:${pad2(d.minute)}"
    }

    /** 发送者标识文案：自己“我” / 助手“DSH” / 其它或未知“系统”。 */
    fun messageSenderLabel(role: String): String = when (role) {
        "user" -> MESSAGE_SENDER_SELF_TEXT
        "assistant" -> MESSAGE_SENDER_DSH_TEXT
        else -> MESSAGE_SENDER_SYSTEM_TEXT
    }

    // ------------------------------------------------------------------------
    // 0.4.4 消息来源标记：图标状态映射 + session.history 旧网关降级判定
    // （对齐 Harmony MessageListLogic.ets / PC Web UI dsh-source-indicator client.js）
    // ------------------------------------------------------------------------

    /** 来源小图标（对齐 PC Web UI dsh-source-indicator client.js iconFor：📱=手机发送，💻=电脑发送）。 */
    const val MESSAGE_SOURCE_ICON_PHONE = "📱"
    const val MESSAGE_SOURCE_ICON_PC = "💻"

    /**
     * 图标判据（写入测试 SourceIndicatorTest，与实现同源）：
     * - 用户消息且 source=phone → 手机图标；source=pc → 电脑图标；
     * - source 缺失（旧网关降级/合成注入/系统消息）或非 user 角色 → 空串（无图标，静默降级为硬规则）。
     */
    fun messageSourceIcon(role: String, source: String?): String = when {
        role != "user" -> ""
        source == "phone" -> MESSAGE_SOURCE_ICON_PHONE
        source == "pc" -> MESSAGE_SOURCE_ICON_PC
        else -> ""
    }

    /**
     * session.history includeSource 旧网关降级判定（对齐 SessionListLogic 旧网关降级先例）：
     * 仅当本次请求确实带了 includeSource、且尚未降级时，invalid_argument（旧网关白名单拒收未知参数）
     * 才允许单次降级——重试一次旧参数请求并记会话级标志，之后不再发送该参。
     */
    fun shouldFallbackHistorySource(code: String, sentIncludeSource: Boolean, disabled: Boolean): Boolean =
        code == "invalid_argument" && sentIncludeSource && !disabled

    /** 助手消息头部状态标签（对齐 Harmony MessageBubble.stateLabel）。 */
    fun messageStateLabel(state: String): String = when (state) {
        MessageState.SENDING -> "发送中…"
        MessageState.SUBMITTED -> "已提交"
        MessageState.PROCESSING -> "处理中…"
        MessageState.REPLIED -> "已回复"
        MessageState.INPUT_REQUIRED -> "需回 PC 处理"
        MessageState.TIMEOUT -> "超时"
        MessageState.FAILED -> "失败"
        MessageState.CANCELLED -> "已取消"
        else -> ""
    }

    /** 空态文案：加载中/有错误/有消息均不显示空态。 */
    fun messageListEmptyText(loading: Boolean, errorText: String, count: Int): String {
        if (loading || errorText.isNotEmpty() || count > 0) return ""
        return EMPTY_MESSAGES_TEXT
    }

    /**
     * p68 “最新在顶部”排序（历史兼容，不再被页面使用；新页面用 [sortOldestFirst]）。
     * newest-first 排序（不修改入参；相同输入多次调用结果一致）。
     * 规则：
     * 1) 有效时间降序；缺时间排在所有有效时间之后；
     * 2) 同一时间（或同属缺时间组）：未确认/本地乐观消息（optimistic 或 seq <= 0）优先；
     * 3) seq 降序（同时间戳时序号大 = 后发送）；
     * 4) 原始数组下标降序（本地创建序；同毫秒乐观消息后创建者在前）。
     */
    @Deprecated("p68 最新在顶部已作废；聊天式升序使用 sortOldestFirst（仅保留历史测试兼容）。")
    fun sortNewestFirst(messages: List<ChatMessage>): List<ChatMessage> {
        val rows = ArrayList<MessageOrderRow>(messages.size)
        for (i in messages.indices) {
            val m = messages[i]
            val valid = hasValidMessageTime(m.time)
            rows.add(
                MessageOrderRow(
                    msg = m,
                    index = i,
                    hasTime = if (valid) 1 else 0,
                    time = if (valid) m.time else 0L,
                    unconfirmed = if (m.optimistic || m.seq <= 0L) 1 else 0,
                    seq = if (m.seq > 0L) m.seq else 0L,
                ),
            )
        }
        rows.sortWith(Comparator { a, b ->
            if (a.hasTime != b.hasTime) return@Comparator b.hasTime.compareTo(a.hasTime)
            if (a.hasTime == 1 && a.time != b.time) return@Comparator b.time.compareTo(a.time)
            if (a.unconfirmed != b.unconfirmed) return@Comparator b.unconfirmed.compareTo(a.unconfirmed)
            if (a.seq != b.seq) return@Comparator b.seq.compareTo(a.seq)
            b.index.compareTo(a.index)
        })
        return rows.map { it.msg }
    }

    /** 顶层消息身份（检测新消息；服务端消息用 seq，乐观消息用 requestId/localId）。 */
    fun messageTopToken(msg: ChatMessage): String = when {
        !msg.optimistic && msg.seq > 0L -> "seq:${msg.seq}"
        msg.requestId.isNotEmpty() -> "req:${msg.requestId}"
        else -> "local:${msg.localId}"
    }

    /** FNV-1a 32-bit；按 UTF-16 code unit 计算，与 Harmony hashString32 一致。 */
    private fun hashString32(value: String): String {
        var hash = 2166136261L
        for (ch in value) {
            hash = hash xor ch.code.toLong()
            hash = (hash * 16777619L) and 0xFFFFFFFFL
        }
        return hash.toString(16)
    }

    private fun imageRenderKey(img: ChatImageRef): String {
        val data = img.data ?: ""
        val sample = if (data.length > 64) data.substring(0, 32) + "|" + data.substring(data.length - 32) else data
        val width = img.width?.toString() ?: "-"
        val height = img.height?.toString() ?: "-"
        val size = img.size?.toString() ?: "-"
        return "${img.attachmentRef},${img.mediaType},$width,$height,$size,${data.length},${hashString32(sample)}"
    }

    /**
     * 列表项内容键：同一消息身份 + 内容/状态摘要。状态/文本/图片变化或重排后旧节点不复用。
     * 不包含列表 index；图片 data 采用长度 + 首尾摘要，避免每次渲染哈希大段 base64。
     */
    fun messageRenderKey(msg: ChatMessage): String {
        val imageParts = msg.images.joinToString(";") { imageRenderKey(it) }
        return listOf(
            msg.localId,
            msg.seq.toString(),
            msg.role,
            msg.time.toString(),
            msg.state,
            if (msg.optimistic) "1" else "0",
            if (msg.truncated) "1" else "0",
            if (msg.interrupted) "1" else "0",
            // 0.4.4：source 变化（图标增减）触发气泡重绘；缺省空串与旧键形状兼容。
            msg.source ?: "",
            msg.attachmentCount.toString(),
            "${msg.text.length}:${hashString32(msg.text)}",
            imageParts,
        ).joinToString("|")
    }

    // ============================================================================
    // 0.2.2 聊天式消息列表（需求方/项目组 2026-12-20 新需求：旧在上 / 最新在下）
    // p68 的 sortNewestFirst/MessageListTracker 已不再被页面使用，仅保留历史测试兼容。
    // 以下常量/规则对齐 Harmony MessageListLogic.ets（p73 改版）；加载中文案按 项目组指示
    // 沿用 Android p68 现有“正在加载更早消息…”。
    // ============================================================================

    const val BOTTOM_THRESHOLD_DP = 4
    const val BACK_TO_BOTTOM_TEXT = "回到底部"
    const val CHAT_NO_MORE_OLDER_TEXT = "已到最早"
    const val CHAT_LOADING_OLDER_TEXT = "正在加载更早消息…"
    const val CHAT_OLDER_HINT_TEXT = "上滑加载更早消息"
    const val CHAT_PULL_REFRESH_TEXT = "上拉刷新"
    const val CHAT_RELEASE_REFRESH_TEXT = "松开刷新"
    const val CHAT_REFRESHING_TEXT = "正在刷新…"
    const val CHAT_REFRESH_FAILED_TEXT = "刷新失败，请重试"
    const val CHAT_AUTO_REFRESH_INTERVAL_MS = 20_000L
    const val CHAT_AUTO_REFRESH_MIN_INTERVAL_MS = 15_000L
    const val CHAT_AUTO_REFRESH_MAX_INTERVAL_MS = 30_000L
    const val CHAT_AUTO_REFRESH_BACKOFF_CAP_MS = 120_000L
    const val BOTTOM_PULL_TRIGGER_DP = 56
    const val BOTTOM_PULL_MAX_DP = 96

    const val PULL_IDLE = "idle"
    const val PULL_PULLING = "pulling"
    const val PULL_READY = "ready"
    const val PULL_REFRESHING = "refreshing"
    const val PULL_FAILED = "failed"

    const val REFRESH_SOURCE_MANUAL = "manual"
    const val REFRESH_SOURCE_AUTO = "auto"
    const val REFRESH_BEGIN_STARTED = "started"
    const val REFRESH_BEGIN_JOINED = "joined"
    const val REFRESH_BEGIN_IGNORED = "ignored"

    private data class ChatOrderRow(
        val msg: ChatMessage,
        val index: Int,
        val hasTime: Int,
        val time: Long,
        val confirmed: Int,
        val seq: Long,
    )

    /**
     * 聊天式升序（旧在上 / 最新在下；不修改入参；相同输入多次调用结果一致）：
     * 1) 缺有效时间（time <= 0）的消息排最前（视为更早/未知时间），有效时间升序；
     * 2) 同一时间：已确认（!optimistic 且 seq > 0）先于本地乐观消息；已确认按 seq 升序；
     * 3) 同 seq 或同属本地乐观消息：按原始数组下标升序（本地创建序）；
     * 4) 缺时间组内同样按 2)/3) 排序。
     */
    fun sortOldestFirst(messages: List<ChatMessage>): List<ChatMessage> {
        val rows = ArrayList<ChatOrderRow>(messages.size)
        for (i in messages.indices) {
            val m = messages[i]
            val valid = hasValidMessageTime(m.time)
            val confirmed = !m.optimistic && m.seq > 0L
            rows.add(
                ChatOrderRow(
                    msg = m,
                    index = i,
                    hasTime = if (valid) 1 else 0,
                    time = if (valid) m.time else 0L,
                    confirmed = if (confirmed) 1 else 0,
                    seq = if (confirmed) m.seq else 0L,
                ),
            )
        }
        rows.sortWith(Comparator { a, b ->
            if (a.hasTime != b.hasTime) return@Comparator a.hasTime.compareTo(b.hasTime)
            if (a.hasTime == 1 && a.time != b.time) return@Comparator a.time.compareTo(b.time)
            if (a.confirmed != b.confirmed) return@Comparator b.confirmed.compareTo(a.confirmed)
            if (a.confirmed == 1 && a.seq != b.seq) return@Comparator a.seq.compareTo(b.seq)
            a.index.compareTo(b.index)
        })
        return rows.map { it.msg }
    }

    /** 顶部“更早”边界文案：空列表不显示；加载中/已到最早/仍可上滑加载。 */
    fun olderEdgeText(hasMore: Boolean, loading: Boolean, count: Int): String {
        if (count <= 0) return ""
        if (loading) return CHAT_LOADING_OLDER_TEXT
        if (!hasMore) return CHAT_NO_MORE_OLDER_TEXT
        return CHAT_OLDER_HINT_TEXT
    }

    /**
     * 上翻预加载门槛：首屏滚底完成、仍有更早、当前无历史请求、有消息、
     * 首个可见项已到顶部附近（含顶部提示项 0 或首条消息 1）、且当前不在底部。
     */
    fun shouldPreloadOlder(
        hasMore: Boolean,
        loading: Boolean,
        count: Int,
        firstVisibleIndex: Int,
        atBottom: Boolean,
        initialScrollDone: Boolean,
    ): Boolean = initialScrollDone && !atBottom && hasMore && !loading && count > 0 && firstVisibleIndex <= 1

    /**
     * 首开/进入会话默认滚底（修 CH-A“分页测试-02 首次打开停在已加载页首”）：
     * LazyColumn 在“历史到达 → 组合更新”当帧尚未完成新 item 的重新布局时，listState.layoutInfo
     * 仍是旧值（0 项或上一会话/上一页的项数）。若直接用 layoutInfo.totalItemsCount-1 作为目标，
     * 会误判“空列表”提前返回，列表随后从未滚动的 index 0 布局 → 停在页首。
     * 这里给出“布局项数 == 当前消息数 + 顶部更早边界项”的确定性就绪判据：
     *  expected = messageCount + (hasOlderEdge ? 1 : 0)（messageCount<=0 时为 0，不滚）
     *  就绪且非空时返回最后一项索引（expected-1），否则返回 null（调用方等待下一次布局再试）。
     */
    fun chatBottomItemCount(messageCount: Int, hasOlderEdge: Boolean): Int =
        if (messageCount <= 0) 0 else messageCount + if (hasOlderEdge) 1 else 0

    fun chatBottomReadyLastIndex(layoutTotalCount: Int, messageCount: Int, hasOlderEdge: Boolean): Int? {
        if (messageCount <= 0) return null
        val expected = chatBottomItemCount(messageCount, hasOlderEdge)
        return if (expected > 0 && layoutTotalCount == expected) expected - 1 else null
    }

    /** 浮钮文案：有新消息时同时提示回到底部；无未读时仅“回到底部”。 */
    fun newMessagesButtonText(unseen: Int): String =
        if (unseen > 0) "$NEW_MESSAGES_TEXT · $BACK_TO_BOTTOM_TEXT" else BACK_TO_BOTTOM_TEXT

    /** 自动刷新退避：base * 2^min(failures,3)，上限 120s。 */
    fun autoRefreshBackoffMs(baseIntervalMs: Long, failures: Int): Long {
        val n = failures.coerceIn(0, 3)
        var factor = 1L
        repeat(n) { factor *= 2L }
        val delay = baseIntervalMs * factor
        return if (delay > CHAT_AUTO_REFRESH_BACKOFF_CAP_MS) CHAT_AUTO_REFRESH_BACKOFF_CAP_MS else delay
    }

    /** 底部上拉刷新提示文案（idle 返回空串=不显示）。 */
    fun bottomPullHintText(phase: String): String = when (phase) {
        PULL_PULLING -> CHAT_PULL_REFRESH_TEXT
        PULL_READY -> CHAT_RELEASE_REFRESH_TEXT
        PULL_REFRESHING -> CHAT_REFRESHING_TEXT
        PULL_FAILED -> CHAT_REFRESH_FAILED_TEXT
        else -> ""
    }

    /**
     * 需求⑤：会话详情右缘 ↑/↓ 边缘跳转浮钮显隐（纯逻辑，与 Harmony chatEdgeJumpVisibility 同构）。
     * 显隐策略：默认隐藏，滚动离开对应边缘阈值才显示——
     * - ↑（跳第一条消息）：首可见项越过顶部阈值（> CHAT_EDGE_JUMP_TOP_THRESHOLD_INDEX）才显示；
     * - ↓（跳最新消息）：离开底部（!atBottom）才显示；空列表一律不显示。
     * 理由：常显会遮挡右缘消息内容/滚动条且在该边缘时点了无用；离开边缘即“可起作用”的最小充分条件。
     */
    const val CHAT_EDGE_JUMP_TOP_THRESHOLD_INDEX = 1

    data class ChatEdgeJumpVisibility(val showUp: Boolean, val showDown: Boolean)

    fun chatEdgeJumpVisibility(firstVisibleIndex: Int, atBottom: Boolean, messageCount: Int): ChatEdgeJumpVisibility {
        if (messageCount <= 0) return ChatEdgeJumpVisibility(showUp = false, showDown = false)
        return ChatEdgeJumpVisibility(
            showUp = firstVisibleIndex > CHAT_EDGE_JUMP_TOP_THRESHOLD_INDEX,
            showDown = !atBottom,
        )
    }

    /** 需求⑤：边缘跳转锚点索引（升序布局，含顶部“更早”边界项偏移）；↑=第一条消息，↓=最后一条消息；无消息返回 -1。 */
    fun chatEdgeJumpTargetIndex(direction: String, messageCount: Int, hasOlderEdge: Boolean): Int {
        if (messageCount <= 0) return -1
        return when (direction) {
            "up" -> if (hasOlderEdge) 1 else 0
            "down" -> if (hasOlderEdge) messageCount else messageCount - 1
            else -> -1
        }
    }
}

data class MessageListUpdate(
    val sessionChanged: Boolean,
    val topChanged: Boolean,
    val newMessageArrived: Boolean,
    val shouldScrollToTop: Boolean,
    val showNewMessages: Boolean,
    val unseenCount: Int,
)

/**
 * p68 “最新在顶部”的新消息/回顶状态机（历史兼容，不再被页面使用；新页面用 [ChatMessageListTracker]）。
 * 新消息/回顶状态机（纯逻辑，JVM 测试可驱动）：
 * - 会话切换/首次初始化：回到顶部，不显示提示；
 * - 在顶部时顶部消息变化：自动回顶显示新消息，不显示提示；
 * - 在下方查看旧历史时顶部消息变化：不滚动，累计 unseen 并显示提示；
 * - 仅用户回顶/点击提示/自己发送会清零提示；
 * - 历史加载更旧（顶部不变）、状态更新、乐观消息被同一 requestId 确认：不算新消息；
 * - 自己发送（noteOwnSend）后下一次快照强制回顶且不显示提示。
 */
@Deprecated("p68 最新在顶部 tracker 已作废；聊天式升序使用 ChatMessageListTracker（仅保留历史测试兼容）。")
class MessageListTracker {
    private var sessionId: String = ""
    private var initialized: Boolean = false
    private var topToken: String = ""
    private var topRequestId: String = ""
    private var topUnconfirmed: Boolean = false
    private var atTop: Boolean = true
    private var unseenCount: Int = 0
    private var pendingReveal: Boolean = false

    fun reset() {
        sessionId = ""
        initialized = false
        topToken = ""
        topRequestId = ""
        topUnconfirmed = false
        atTop = true
        unseenCount = 0
        pendingReveal = false
    }

    fun currentSessionId(): String = sessionId
    fun isAtTop(): Boolean = atTop
    fun unseen(): Int = unseenCount
    fun shouldShowNewMessages(): Boolean = !atTop && unseenCount > 0

    fun noteAtTop(value: Boolean) {
        if (atTop == value) return
        atTop = value
        if (value) unseenCount = 0
    }

    /** 自己发送新消息：下一次快照强制回顶，清空“有新消息”。 */
    fun noteOwnSend() {
        pendingReveal = true
        atTop = true
        unseenCount = 0
    }

    /** 点击“有新消息”或主动回顶：清除提示。 */
    fun jumpToTop() {
        pendingReveal = false
        atTop = true
        unseenCount = 0
    }

    private fun rememberTop(msg: ChatMessage?) {
        if (msg == null) {
            topToken = ""
            topRequestId = ""
            topUnconfirmed = false
            return
        }
        topToken = MessageListLogic.messageTopToken(msg)
        topRequestId = msg.requestId
        topUnconfirmed = msg.optimistic || msg.seq <= 0L
    }

    fun onMessages(sessionId: String, newestFirst: List<ChatMessage>): MessageListUpdate {
        val top = newestFirst.firstOrNull()
        if (!initialized || sessionId != this.sessionId) {
            this.sessionId = sessionId
            initialized = true
            atTop = true
            unseenCount = 0
            pendingReveal = false
            rememberTop(top)
            return MessageListUpdate(
                sessionChanged = true,
                topChanged = true,
                newMessageArrived = false,
                shouldScrollToTop = true,
                showNewMessages = false,
                unseenCount = 0,
            )
        }

        val nextToken = if (top != null) MessageListLogic.messageTopToken(top) else ""
        val topChanged = nextToken != topToken
        val prevRequestId = topRequestId
        val prevUnconfirmed = topUnconfirmed
        val sameLogicalConfirmation = top != null && prevUnconfirmed &&
            !top.optimistic && top.seq > 0L && prevRequestId.isNotEmpty() && top.requestId == prevRequestId

        if (pendingReveal) {
            pendingReveal = false
            rememberTop(top)
            atTop = true
            unseenCount = 0
            return MessageListUpdate(
                sessionChanged = false,
                topChanged = topChanged,
                newMessageArrived = topChanged,
                shouldScrollToTop = true,
                showNewMessages = false,
                unseenCount = 0,
            )
        }

        if (!topChanged) {
            if (top == null) unseenCount = 0
            return MessageListUpdate(
                sessionChanged = false,
                topChanged = false,
                newMessageArrived = false,
                shouldScrollToTop = false,
                showNewMessages = shouldShowNewMessages(),
                unseenCount = unseenCount,
            )
        }

        rememberTop(top)
        if (top == null) {
            unseenCount = 0
            return MessageListUpdate(
                sessionChanged = false,
                topChanged = true,
                newMessageArrived = false,
                shouldScrollToTop = false,
                showNewMessages = false,
                unseenCount = 0,
            )
        }
        if (sameLogicalConfirmation) {
            return MessageListUpdate(
                sessionChanged = false,
                topChanged = true,
                newMessageArrived = false,
                shouldScrollToTop = false,
                showNewMessages = shouldShowNewMessages(),
                unseenCount = unseenCount,
            )
        }
        if (atTop) {
            unseenCount = 0
            return MessageListUpdate(
                sessionChanged = false,
                topChanged = true,
                newMessageArrived = true,
                shouldScrollToTop = true,
                showNewMessages = false,
                unseenCount = 0,
            )
        }
        unseenCount += 1
        return MessageListUpdate(
            sessionChanged = false,
            topChanged = true,
            newMessageArrived = true,
            shouldScrollToTop = false,
            showNewMessages = true,
            unseenCount = unseenCount,
        )
    }
}

// ============================================================================
// 聊天式消息列表状态机（升序；对齐 Harmony p73 的 ChatMessageListTracker 等实现）
// ============================================================================

data class ChatListUpdate(
    val sessionChanged: Boolean,
    val initialLoad: Boolean,
    val newMessageArrived: Boolean,
    val shouldScrollToBottom: Boolean,
    val showNewMessages: Boolean,
    val unseenCount: Int,
    val atBottom: Boolean,
)

/**
 * 进入会话的“首开默认滚底”闸门（纯逻辑，JVM 可测）：
 * - 每次进入/切换会话（sessionId 变化）重置 done=false；同一会话重组不重置（保持用户后续滚动）；
 * - 仅当前会话、尚未完成首滚且已有消息时请求滚底（空态/加载中不请求；历史到达后再请求）；
 * - 页面在 scrollToLatestWhenReady 真正完成（布局就绪 + 已滚到末项）后 markDone；
 * - 完成后不再由本闸门强制滚底；后续新消息跟随/上翻浮钮/自己发送仍由 ChatMessageListTracker 决定。
 */
class ChatInitialBottomGate {
    private var sessionId: String = ""
    private var done: Boolean = false

    fun enter(sessionId: String) {
        if (sessionId != this.sessionId) {
            this.sessionId = sessionId
            done = false
        }
    }

    fun currentSessionId(): String = sessionId
    fun isDone(): Boolean = done

    fun shouldRequest(sessionId: String, messageCount: Int): Boolean =
        sessionId == this.sessionId && !done && messageCount > 0

    fun markDone(sessionId: String) {
        if (sessionId == this.sessionId) done = true
    }
}

/**
 * 聊天式滚动/新消息状态机（升序列表，最新在底部）：
 * - 切会话/首次有消息：回到底部，不显示提示；
 * - 在底部：新到达消息自动跟随（shouldScrollToBottom），不显示提示；
 * - 上翻旧消息（非底部）：新到达消息不强制拉走，累计 unseen 并显示“有新消息 · 回到底部”；
 * - 加载更早（seq 更小）/状态更新/乐观消息被同一 requestId 确认：不算新消息；
 * - 自己发送：下一次快照强制滚底；自己消息确认不算新消息；
 * - 回到底部/点击浮钮：清除提示；
 * - 新消息只统计确认消息的 seq 增量（seq 大于上次最大 seq 且非本地乐观确认）。
 */
class ChatMessageListTracker {
    private var sessionId: String = ""
    private var initialized: Boolean = false
    private var maxSeq: Long = 0L
    private var hasBaseline: Boolean = false
    private var optimisticRequestIds: List<String> = emptyList()
    private var atBottom: Boolean = true
    private var unseenCount: Int = 0
    private var pendingReveal: Boolean = false

    fun reset() {
        sessionId = ""
        initialized = false
        maxSeq = 0L
        hasBaseline = false
        optimisticRequestIds = emptyList()
        atBottom = true
        unseenCount = 0
        pendingReveal = false
    }

    fun currentSessionId(): String = sessionId
    fun isAtBottom(): Boolean = atBottom
    fun unseen(): Int = unseenCount
    fun shouldShowNewMessages(): Boolean = !atBottom && unseenCount > 0

    /** 列表滚动位置变化：回到底部时清除未读提示。 */
    fun noteAtBottom(value: Boolean) {
        if (atBottom == value) return
        atBottom = value
        if (value) unseenCount = 0
    }

    /** 自己发送新消息：下一次快照强制滚到底部，清空提示。 */
    fun noteOwnSend() {
        pendingReveal = true
        atBottom = true
        unseenCount = 0
    }

    /** 点击“有新消息 · 回到底部”：清提示并视为已在底部（页面负责滚到底）。 */
    fun jumpToBottom() {
        pendingReveal = false
        atBottom = true
        unseenCount = 0
    }

    private fun rememberBaseline(oldestFirst: List<ChatMessage>) {
        var nextMaxSeq = 0L
        val reqIds = ArrayList<String>()
        for (m in oldestFirst) {
            if (!m.optimistic && m.seq > 0L) {
                if (m.seq > nextMaxSeq) nextMaxSeq = m.seq
            } else if (m.requestId.isNotEmpty() && !reqIds.contains(m.requestId)) {
                reqIds.add(m.requestId)
            }
        }
        maxSeq = nextMaxSeq
        optimisticRequestIds = reqIds
        hasBaseline = oldestFirst.isNotEmpty()
    }

    fun onMessages(sessionId: String, oldestFirst: List<ChatMessage>): ChatListUpdate {
        val sessionChanged = !initialized || sessionId != this.sessionId
        if (sessionChanged) {
            this.sessionId = sessionId
            initialized = true
            atBottom = true
            unseenCount = 0
            pendingReveal = false
            rememberBaseline(oldestFirst)
            return ChatListUpdate(
                sessionChanged = true,
                initialLoad = oldestFirst.isNotEmpty(),
                newMessageArrived = false,
                shouldScrollToBottom = true,
                showNewMessages = false,
                unseenCount = 0,
                atBottom = true,
            )
        }

        // 空会话/清空：重置基线，不误报、不滚动
        if (oldestFirst.isEmpty()) {
            maxSeq = 0L
            hasBaseline = false
            optimisticRequestIds = emptyList()
            unseenCount = 0
            return ChatListUpdate(
                sessionChanged = false,
                initialLoad = false,
                newMessageArrived = false,
                shouldScrollToBottom = false,
                showNewMessages = false,
                unseenCount = 0,
                atBottom = atBottom,
            )
        }

        // 首次拿到消息（初始空态 → 历史到达）：当作初始加载，滚底不提示
        if (!hasBaseline) {
            rememberBaseline(oldestFirst)
            atBottom = true
            unseenCount = 0
            pendingReveal = false
            return ChatListUpdate(
                sessionChanged = false,
                initialLoad = true,
                newMessageArrived = false,
                shouldScrollToBottom = true,
                showNewMessages = false,
                unseenCount = 0,
                atBottom = true,
            )
        }

        val prevMaxSeq = maxSeq
        val prevOptimistic = optimisticRequestIds
        // 基线只有本地乐观消息（prevMaxSeq==0）时，首批确认历史不应被误计为“新消息”；
        // 仍允许按 requestId 确认自己的消息，并在底部时跟随一次。
        val hadConfirmedBaseline = prevMaxSeq > 0L
        val optimisticOnlyBaseline = !hadConfirmedBaseline && prevOptimistic.isNotEmpty()
        var nextMaxSeq = prevMaxSeq
        var newCount = 0
        var confirmationCount = 0
        val nextOptimistic = ArrayList<String>()
        for (m in oldestFirst) {
            if (!m.optimistic && m.seq > 0L) {
                if (m.seq > nextMaxSeq) nextMaxSeq = m.seq
                if (m.seq > prevMaxSeq) {
                    if (m.requestId.isNotEmpty() && prevOptimistic.contains(m.requestId)) {
                        confirmationCount += 1
                    } else if (hadConfirmedBaseline) {
                        newCount += 1
                    }
                }
            } else if (m.requestId.isNotEmpty() && !nextOptimistic.contains(m.requestId)) {
                nextOptimistic.add(m.requestId)
            }
        }
        maxSeq = nextMaxSeq
        optimisticRequestIds = nextOptimistic

        if (pendingReveal) {
            pendingReveal = false
            atBottom = true
            unseenCount = 0
            return ChatListUpdate(
                sessionChanged = false,
                initialLoad = false,
                newMessageArrived = false,
                shouldScrollToBottom = true,
                showNewMessages = false,
                unseenCount = 0,
                atBottom = true,
            )
        }

        if (newCount > 0 && !atBottom) {
            unseenCount += newCount
        }
        val follow = atBottom && (newCount > 0 || confirmationCount > 0 || optimisticOnlyBaseline)
        return ChatListUpdate(
            sessionChanged = false,
            initialLoad = false,
            newMessageArrived = newCount > 0,
            shouldScrollToBottom = follow,
            showNewMessages = shouldShowNewMessages(),
            unseenCount = unseenCount,
            atBottom = atBottom,
        )
    }
}

data class ChatRefreshFinish(
    val source: String,
    val success: Boolean,
    val manualJoined: Boolean,
    val nextDelayMs: Long,
)

/**
 * 定时异步刷新状态机（页面持有 timer，本类只做纯状态）：
 * - 默认 20s（可设 15–30s，构造参数会钳制在该区间）；
 * - start/stop 对应页面可见（Lifecycle ON_RESUME/ON_PAUSE、退出组合）；
 * - autoDue(now) 到点且不在途才可自动触发；
 * - 手动下拉与自动刷新互斥/合流：在途时手动 begin 返回 joined（复用同一请求，不并发）；
 * - finish：成功重置失败计数并按基础间隔排下一次；失败累计并指数退避（静默）；
 * - 成功/失败只影响下一次时刻，不触发发送/其它请求。
 */
class ChatAutoRefreshMachine(baseIntervalMs: Long = MessageListLogic.CHAT_AUTO_REFRESH_INTERVAL_MS) {
    private val baseIntervalMs: Long = baseIntervalMs.coerceIn(
        MessageListLogic.CHAT_AUTO_REFRESH_MIN_INTERVAL_MS,
        MessageListLogic.CHAT_AUTO_REFRESH_MAX_INTERVAL_MS,
    )
    private var running: Boolean = false
    private var busy: Boolean = false
    private var failures: Int = 0
    private var nextDueAtMs: Long = 0L
    private var currentSource: String = ""
    private var manualJoined: Boolean = false

    fun intervalMs(): Long = baseIntervalMs
    fun isRunning(): Boolean = running
    fun isBusy(): Boolean = busy
    fun failureCount(): Int = failures
    fun nextDueAt(): Long = nextDueAtMs

    fun start(nowMs: Long) {
        if (running) return
        running = true
        val delay = if (failures > 0) MessageListLogic.autoRefreshBackoffMs(baseIntervalMs, failures) else baseIntervalMs
        nextDueAtMs = nowMs + delay
    }

    fun stop() {
        running = false
    }

    /** 距下一次到期的毫秒数（未运行/在途返回 -1）。 */
    fun msUntilDue(nowMs: Long): Long {
        if (!running || busy) return -1L
        val remain = nextDueAtMs - nowMs
        return if (remain > 0L) remain else 0L
    }

    fun autoDue(nowMs: Long): Boolean = running && !busy && nowMs >= nextDueAtMs

    /** 条件不满足（如分页在途/连接未就绪）时把下一次到期时间后移，不计失败。 */
    fun deferBy(nowMs: Long, delayMs: Long) {
        if (busy) return
        val d = if (delayMs > 0L) delayMs else 0L
        nextDueAtMs = nowMs + d
    }

    /**
     * 请求开始：手动可与在途自动合流（joined）；自动仅在到点且空闲时 started；
     * 手动在途/重复下拉/自动未到点 → ignored。
     */
    fun begin(source: String, nowMs: Long): String {
        if (busy) {
            if (source == MessageListLogic.REFRESH_SOURCE_MANUAL) {
                manualJoined = true
                return MessageListLogic.REFRESH_BEGIN_JOINED
            }
            return MessageListLogic.REFRESH_BEGIN_IGNORED
        }
        if (source == MessageListLogic.REFRESH_SOURCE_AUTO && !autoDue(nowMs)) {
            return MessageListLogic.REFRESH_BEGIN_IGNORED
        }
        busy = true
        currentSource = source
        manualJoined = false
        return MessageListLogic.REFRESH_BEGIN_STARTED
    }

    fun finish(success: Boolean, nowMs: Long): ChatRefreshFinish {
        val source = currentSource
        val joined = manualJoined
        busy = false
        currentSource = ""
        manualJoined = false
        if (success) {
            failures = 0
        } else {
            failures += 1
        }
        val delay = if (success) {
            baseIntervalMs
        } else {
            MessageListLogic.autoRefreshBackoffMs(baseIntervalMs, failures)
        }
        nextDueAtMs = nowMs + delay
        return ChatRefreshFinish(source, success, joined, delay)
    }
}

/**
 * 底部上拉刷新手势状态机（需求④，需求方 实测反馈：底部由“向下拖拽刷新”改为“向上拖拽刷新”）：
 * - 触摸按下时必须 atBottom 才 armed；非底部（上翻旧消息）不产生任何刷新手势；
 * - Android 真实手势由 NestedScrollConnection 的越界余量喂入 [onOverscroll]
 *   （底部向上拽越过底部为正余量、取反喂入；累计 ≥ 56dp 进入 ready（“松开刷新”），退回 0 取消）；
 * - 松开且 ready → refreshing（返回 refresh，页面发起刷新）；
 * - refreshing 中防重入（继续触摸/上拉无效）；finish(success) → idle 或 failed；
 * - 刷新完成后只合并最新页，由 controller 保证不丢已加载历史。
 */
class BottomPullRefreshMachine {
    private var phaseValue: String = MessageListLogic.PULL_IDLE
    private var armed: Boolean = false
    private var startY: Float = 0f
    private var lastY: Float = 0f
    private var distanceValue: Float = 0f

    fun phase(): String = phaseValue
    fun pullDistance(): Float = distanceValue
    fun isRefreshing(): Boolean = phaseValue == MessageListLogic.PULL_REFRESHING

    fun reset() {
        phaseValue = MessageListLogic.PULL_IDLE
        armed = false
        startY = 0f
        distanceValue = 0f
    }

    fun onTouchDown(y: Float, atBottom: Boolean) {
        if (phaseValue == MessageListLogic.PULL_REFRESHING) return
        armed = atBottom
        startY = y
        lastY = y
        distanceValue = 0f
        phaseValue = MessageListLogic.PULL_IDLE
    }

    fun onTouchMove(y: Float) {
        if (!armed || phaseValue == MessageListLogic.PULL_REFRESHING) return
        // 需求④（手势反向）：增量判定——delta>0 为向上加深（累计），delta<=0 为回拉向下＝取消归零
        // （底部+向下=普通滚动/越界回弹，不刷新不加载，回拉即撤销已累计距离）。
        val delta = lastY - y
        lastY = y
        if (delta <= 0f) {
            distanceValue = 0f
            phaseValue = MessageListLogic.PULL_IDLE
            return
        }
        distanceValue = (distanceValue + delta)
            .coerceAtMost(MessageListLogic.BOTTOM_PULL_MAX_DP.toFloat())
        phaseValue = if (distanceValue >= MessageListLogic.BOTTOM_PULL_TRIGGER_DP.toFloat()) {
            MessageListLogic.PULL_READY
        } else {
            MessageListLogic.PULL_PULLING
        }
    }

    /** 越界余量（dp）：正=继续越过底部；负=向回滚动，抵消已累计距离。 */
    fun onOverscroll(deltaDp: Float) {
        if (!armed || phaseValue == MessageListLogic.PULL_REFRESHING) return
        if (deltaDp == 0f) return
        val next = (distanceValue + deltaDp).coerceIn(0f, MessageListLogic.BOTTOM_PULL_MAX_DP.toFloat())
        distanceValue = next
        phaseValue = when {
            next >= MessageListLogic.BOTTOM_PULL_TRIGGER_DP.toFloat() -> MessageListLogic.PULL_READY
            next > 0f -> MessageListLogic.PULL_PULLING
            else -> MessageListLogic.PULL_IDLE
        }
    }

    /** 手动刷新开始（头部刷新按钮/自动在途合流）：直接进入刷新中指示。 */
    fun beginRefreshing() {
        if (phaseValue == MessageListLogic.PULL_REFRESHING) return
        phaseValue = MessageListLogic.PULL_REFRESHING
        distanceValue = 0f
        armed = false
    }

    /** 松手：返回 'refresh' 或 'none'。 */
    fun onTouchUp(): String {
        if (phaseValue == MessageListLogic.PULL_REFRESHING) {
            armed = false
            return "none"
        }
        val fire = armed && phaseValue == MessageListLogic.PULL_READY
        armed = false
        if (fire) {
            phaseValue = MessageListLogic.PULL_REFRESHING
            distanceValue = 0f
            return "refresh"
        }
        phaseValue = MessageListLogic.PULL_IDLE
        distanceValue = 0f
        return "none"
    }

    fun onTouchCancel() {
        if (phaseValue == MessageListLogic.PULL_REFRESHING) return
        armed = false
        distanceValue = 0f
        phaseValue = MessageListLogic.PULL_IDLE
    }

    fun finish(success: Boolean) {
        if (phaseValue != MessageListLogic.PULL_REFRESHING) return
        phaseValue = if (success) MessageListLogic.PULL_IDLE else MessageListLogic.PULL_FAILED
        distanceValue = 0f
        armed = false
    }
}
