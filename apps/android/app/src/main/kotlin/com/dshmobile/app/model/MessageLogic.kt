package com.dshmobile.app.model

/**
 * 消息状态机/历史合并/状态条文案（移植 Harmony model/Session.ets + Message.ets + SessionDetailPage.statusText）。
 */
object MessageLogic {
    private val ALLOWED = setOf(
        "draft>sending",
        "sending>submitted", "sending>failed", "sending>cancelled", "sending>timeout",
        "submitted>processing", "submitted>replied", "submitted>input_required", "submitted>timeout", "submitted>failed", "submitted>cancelled",
        "processing>replied", "processing>input_required", "processing>timeout", "processing>failed", "processing>cancelled",
        "input_required>processing", "input_required>replied", "input_required>timeout", "input_required>cancelled",
        "timeout>sending", "timeout>cancelled",
        "failed>sending", "failed>cancelled",
        "cancelled>sending",
    )

    fun canTransition(from: String, to: String): Boolean = from == to || ALLOWED.contains("$from>$to")
    fun transitionState(from: String, to: String): String = if (canTransition(from, to)) to else from
    fun stateFromAccepted(accepted: Boolean): String = if (accepted) MessageState.SUBMITTED else MessageState.FAILED

    fun stateFromAwaitStatus(status: String, hasAssistantReply: Boolean): String = when (status) {
        "idle" -> if (hasAssistantReply) MessageState.REPLIED else MessageState.SUBMITTED
        "input-required" -> MessageState.INPUT_REQUIRED
        "timeout" -> MessageState.TIMEOUT
        else -> MessageState.PROCESSING
    }

    /** 状态是否允许按同一 requestId 重试（replied 不重发；input_required 交回 PC，不自动重试）。 */
    fun canRetryState(state: String): Boolean = state == MessageState.TIMEOUT || state == MessageState.FAILED

    /** P0-超时误标（0.2.4）：[HOLD:<ms>] 测试桩标记识别；含该标记的消息保留短超时即终态语义。 */
    private val HOLD_MARKER = Regex("""\[HOLD:\d+]""")

    fun isHoldMarkerText(text: String): Boolean = HOLD_MARKER.containsMatchIn(text)

    /** 普通消息回复等待总预算（不设 120s 硬超时；超过该预算才判真超时）。 */
    const val CHAT_REPLY_MAX_WAIT_MS: Long = 600_000L

    /** status=timeout 时是否判真超时终态：HOLD 桩立即终态；普通消息超总预算才终态。 */
    fun timeoutShouldFinalize(text: String, waitedMs: Long): Boolean =
        isHoldMarkerText(text) || waitedMs >= CHAT_REPLY_MAX_WAIT_MS

    /**
     * 迟到响应对账（requestId 口径）：merged/items 中 seq>userSeq 的最近 assistant 是否为该 user 的回复。
     * 守卫：userSeq 与 assistantSeq 之间不得插入另一条非乐观 user 消息（防把下一轮回复误标给上一轮）。
     */
    fun assistantRepliesUser(merged: List<ChatMessage>, items: List<ProjectedItem>, userSeq: Long): Boolean {
        var best = 0L
        for (m in merged) {
            if (m.role != "assistant" || m.optimistic || m.seq <= userSeq) continue
            if (best == 0L || m.seq < best) best = m.seq
        }
        for (item in items) {
            if (item !is ProjectedItem.Message) continue
            val pm = item.message
            if (pm.role != "assistant" || pm.seq <= userSeq) continue
            if (best == 0L || pm.seq < best) best = pm.seq
        }
        if (best == 0L) return false
        return merged.none { it.role == "user" && it.seq > userSeq && it.seq < best }
    }

    /**
     * 缺陷②修复 + P0-超时误标（0.2.4）：对页内全部非乐观 user 消息按“其后有无 assistant”推进 replied。
     * 升级集合：SUBMITTED/PROCESSING/TIMEOUT（TIMEOUT=迟到但送达——超时判定后到达的回复落库渲染并清横幅）；
     * FAILED（真失败）与 INPUT_REQUIRED/CANCELLED 保留原语义（FAILED 保留重试入口）。返回升级后的列表与是否有变更。
     */
    fun applyRepliedDerivation(merged: List<ChatMessage>): Pair<List<ChatMessage>, Boolean> {
        var changed = false
        val out = merged.map { m ->
            if (m.role != "user" || m.optimistic || m.seq <= 0) return@map m
            val upgradable = m.state == MessageState.SUBMITTED
                || m.state == MessageState.PROCESSING
                || m.state == MessageState.TIMEOUT
            if (!upgradable || !assistantRepliesUser(merged, emptyList(), m.seq)) return@map m
            changed = true
            m.copy(state = MessageState.REPLIED)
        }
        return out to changed
    }

    fun newLocalMessage(text: String, requestId: String, time: Long, images: List<ChatImageRef> = emptyList()): ChatMessage =
        ChatMessage(
            localId = "local_${time}_${requestId.take(6)}", seq = 0, role = "user", text = text, time = time,
            state = MessageState.DRAFT, requestId = requestId, truncated = false, interrupted = false,
            attachmentCount = images.size, images = images, optimistic = true,
        )

    /** 合并历史：按 seq 覆盖；已被历史确认的乐观消息（requestId 命中 user 投影）移除以避免重复显示。 */
    fun mergeHistory(messages: List<ChatMessage>, incoming: List<ProjectedItem>): List<ChatMessage> {
        val bySeq = LinkedHashMap<Long, ChatMessage>()
        val confirmedReqIds = ArrayList<String>()
        for (m in messages) {
            if (!m.optimistic && m.seq > 0) {
                bySeq[m.seq] = m
                if (m.role == "user" && m.requestId.isNotEmpty()) confirmedReqIds.add(m.requestId)
            }
        }
        for (item in incoming) {
            if (item !is ProjectedItem.Message) continue
            val pm = item.message
            // 乐观消息/旧消息的本地图片（含 data）尽量保留：按 seq 对齐，user 确认项无 images 时沿用旧 images。
            val old = bySeq[pm.seq]
                ?: if (pm.requestId.isNotEmpty()) messages.firstOrNull { it.requestId == pm.requestId } else null
            bySeq[pm.seq] = ImageRefsLogic.preserveImagesOnMerge(old, pm)
            if (pm.role == "user" && pm.requestId.isNotEmpty()) confirmedReqIds.add(pm.requestId)
        }
        val list = bySeq.values.sortedBy { it.seq }.toMutableList()
        for (m in messages) {
            if (!m.optimistic) continue
            if (m.requestId.isNotEmpty() && confirmedReqIds.contains(m.requestId)) continue
            list.add(m)
        }
        return list
    }

    fun historyConfirmsRequest(items: List<ProjectedItem>, requestId: String): Boolean =
        items.any { it is ProjectedItem.Message && it.message.role == "user" && it.message.requestId == requestId }

    fun historyHasAssistantAfter(items: List<ProjectedItem>, requestSeq: Long): Boolean =
        items.any { it is ProjectedItem.Message && it.message.role == "assistant" && it.message.seq > requestSeq }

    fun maxSeq(items: List<ProjectedItem>, current: Long): Long {
        var max = current
        for (it in items) {
            val seq = when (it) {
                is ProjectedItem.Message -> it.message.seq
                is ProjectedItem.TurnEnd -> it.seq
            }
            if (seq > max) max = seq
        }
        return max
    }

    /** 状态条文案：取最后一条 user 消息的状态（对齐 Harmony SessionDetailPage.statusText）。 */
    fun statusText(messages: List<ChatMessage>): String {
        for (i in messages.indices.reversed()) {
            val m = messages[i]
            if (m.role != "user") continue
            when (m.state) {
                MessageState.INPUT_REQUIRED -> return "需回电脑处理（智能体在等待 PC 端输入，手机不代答）"
                MessageState.FAILED -> return "发送失败：可重试（同一 requestId 幂等）"
                MessageState.TIMEOUT -> return "等待超时：可重试或刷新历史，不会自动重复提交"
                MessageState.PROCESSING -> return "处理中…"
                MessageState.SUBMITTED -> return "已提交，等待回复…"
                MessageState.SENDING -> return "发送中…"
                MessageState.REPLIED -> return ""
            }
        }
        return ""
    }

    fun statusLevel(text: String): String = when {
        text.startsWith("需回") -> "warn"
        text.startsWith("发送失败") || text.startsWith("等待超时") -> "error"
        else -> "info"
    }

    /** 恢复待确认请求状态（历史确认后：其后有 assistant → replied；否则 sending → submitted）。 */
    fun reconcileConfirmed(messages: List<ChatMessage>, requestId: String, replied: Boolean): List<ChatMessage> =
        messages.map { m ->
            if (m.role == "user" && m.requestId == requestId && !m.optimistic) {
                when {
                    replied && m.state != MessageState.REPLIED -> m.copy(state = MessageState.REPLIED)
                    !replied && m.state == MessageState.SENDING -> m.copy(state = MessageState.SUBMITTED)
                    else -> m
                }
            } else m
        }
}
