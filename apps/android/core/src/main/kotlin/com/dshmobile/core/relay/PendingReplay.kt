package com.dshmobile.core.relay

/**
 * 前期裁定 传输切换重放纯逻辑 —— 协调方 2026-12-25 决策 2：**策略 A**。
 *
 * 背景：gateway `ReplayGuard` 要求 seq 严格递增（重复帧 → `seq_replayed`），
 * inner `(deviceId, id)` 10 分钟去重（重复 → `conflict`）。因此“已成功交给传输但未收到 ack”
 * 的密封帧重放会被 gateway 拒绝，并非幂等成功。
 *
 * 策略 A（严格，P0 不做 gateway 级幂等）：
 *  - 只重放 **从未成功交给任何传输** 的密封帧（`lastSendResult != true`：从未尝试或尝试失败）；
 *  - 已成功交给传输（`lastSendResult == true`）但未 ack 的帧不自动重放（`skippedInFlight`），
 *    走既有超时/调用方按 requestId 幂等重试；
 *  - 已 ack 的帧绝不重放（红线）；未 seal / wire 为空的跳过（等 seal 完成后的发送路径）；
 *  - 保持 pending 创建顺序（`orderSeq` 升序），不重复生成新 id、不重新密封、不发新 hs。
 */
data class PendingReplayItem(
    val id: String,
    val sealed: Boolean,
    val wire: String,
    val acked: Boolean,
    val orderSeq: Long,
    /**
     * 最近一次交给传输的结果：null=从未尝试；false=尝试失败（未交给传输）；true=已成功交给传输。
     */
    val lastSendResult: Boolean? = null,
)

data class ReplayPlan(
    val ids: List<PendingReplayItem>,
    /** 已交给传输但未 ack、按策略 A 不自动重放的帧数量。 */
    val skippedInFlight: Int,
)

object PendingReplay {
    const val STRATEGY = "A"
    const val TRANSPORT_SWITCH_SENDS_NEW_HS = false

    fun isReplayablePendingWire(item: PendingReplayItem?): Boolean {
        if (item == null) return false
        if (item.id.isEmpty()) return false
        if (item.acked) return false
        if (!item.sealed) return false
        if (item.wire.isEmpty()) return false
        // 策略 A：成功交给传输的帧绝不重放（哪怕未 ack）。
        return item.lastSendResult != true
    }

    /** 策略 A 重放计划：按创建序排序，只含可重放（从未成功交给传输）的密封帧。 */
    fun planOnTransportSwitch(items: List<PendingReplayItem>?): ReplayPlan {
        if (items.isNullOrEmpty()) return ReplayPlan(emptyList(), 0)
        val sorted = items.sortedBy { it.orderSeq }
        val ids = ArrayList<PendingReplayItem>()
        var skipped = 0
        for (item in sorted) {
            if (isReplayablePendingWire(item)) {
                ids.add(item)
            } else if (!item.acked && item.sealed && item.wire.isNotEmpty() && item.lastSendResult == true) {
                skipped++
            }
        }
        return ReplayPlan(ids, skipped)
    }

    /** 兼容查询：重放帧 id 列表（按创建序）。 */
    fun framesToReplayOnTransportSwitch(items: List<PendingReplayItem>?): List<String> =
        planOnTransportSwitch(items).ids.map { it.id }
}
