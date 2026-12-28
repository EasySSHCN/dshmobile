package com.dshmobile.core.relay

/**
 * Android 跨网直连 M2 候选择优纯逻辑（2026-12-25）—— 对齐 `docs/Android直连缺口-P0方案与排期-20261225.md`
 * C.3 与 `docs/Android直连M2实现报告-20261225.md`；协调方 决策 7（RTT 初始常量）：
 *  - 小包探测：每个候选每轮 1 次 WS ping/pong（≤2s），**不做大流量/带宽测速**；
 *  - RTT 记录：`effectiveRtt = prev*(1-alpha) + sample*alpha`（alpha=0.3，首样本直接作初值）；
 *  - 预热：至少 2 个有效样本（[LanTransportLogic.RTT_MIN_SAMPLES]）后才参与跨候选 RTT 比较（首样本不入比较）；
 *  - 排序：类型优先 host > srflx > relay；同类型内按 effectiveRtt 升序（稳定）；未预热候选保持原有优先级/原序；
 *  - 迟滞：已建立直连不因新候选略快而切换；仅当新候选连续 2 轮 `rtt_new <= rtt_current * 0.7`（快 ≥30%）
 *    才切换；类型不同（LAN↔REMOTE）不直接互切。
 *
 * 本文件纯 Kotlin/JVM，不触 Android/OkHttp；管理器负责把探测结果送入本逻辑并执行切换。
 */
object LanCandidateSelector {
    /** 迟滞确认轮数（连续 2 轮满足 ≥30% 阈值才切换）。 */
    const val RTT_SWITCH_CONFIRM_ROUNDS = 2

    /** 有效 RTT 上限（探测预算 2s；超过视为异常样本直接丢弃，防坏数据污染 EWMA）。 */
    const val RTT_SAMPLE_MAX_MS = 60_000L

    data class RttSample(
        val sampleCount: Int,
        val latestMs: Long,
        val effectiveMs: Double,
    ) {
        /** 是否已预热（达到最小样本数，可参与跨候选比较）。 */
        val warmedUp: Boolean get() = sampleCount >= LanTransportLogic.RTT_MIN_SAMPLES
    }

    /**
     * 每候选 RTT 样本表（key = `gen|type|addr|port`，与去重键一致）。
     * 线程安全（管理器定时器/回调线程共享）；仅记录最近样本数与 EWMA。
     */
    class RttTracker(
        private val alpha: Double = LanTransportLogic.RTT_EWMA_ALPHA,
        private val maxSampleMs: Long = RTT_SAMPLE_MAX_MS,
    ) {
        private val samples = HashMap<String, RttSample>()

        /** 记录一个探测样本；非法 key / 负值 / 超上限返回 null 且不改状态。 */
        @Synchronized
        fun record(key: String, rttMs: Long): RttSample? {
            if (key.isEmpty()) return null
            if (rttMs < 0 || rttMs > maxSampleMs) return null
            val prev = samples[key]
            val effective = LanTransportLogic.nextRttEwma(prev?.effectiveMs, rttMs.toDouble(), alpha)
                ?: rttMs.toDouble()
            val sample = RttSample((prev?.sampleCount ?: 0) + 1, rttMs, effective)
            samples[key] = sample
            return sample
        }

        @Synchronized
        fun sample(key: String): RttSample? = samples[key]

        @Synchronized
        fun clear() = samples.clear()
    }

    private fun typeRank(type: String): Int = when (type) {
        LanTransportLogic.CANDIDATE_TYPE_HOST -> 3
        LanTransportLogic.CANDIDATE_TYPE_SRFLX -> 2
        LanTransportLogic.CANDIDATE_TYPE_RELAY -> 1
        else -> 0
    }

    /**
     * 探测顺序：类型优先（host > srflx > 其它/relay）；同类型内：
     *  - 双方均已预热（样本数 ≥ 2）→ effectiveRtt 升序，相同 RTT 保持原序；
     *  - 仅一方预热 → 已预热方在前（有测量数据优先）；
     *  - 双方均未预热 → 沿用 M1 有效优先级降序（稳定），无测量数据不参与 RTT 比较。
     * 稳定排序、不 mutate 入参；null 安全。
     */
    fun sortForProbe(
        candidates: List<LanTransportLogic.LanCandidate>?,
        rttOf: (String) -> RttSample? = { null },
    ): List<LanTransportLogic.LanCandidate> {
        if (candidates == null) return emptyList()
        val out = candidates.toMutableList()
        for (i in 1 until out.size) {
            val cur = out[i]
            var j = i - 1
            while (j >= 0 && precedes(cur, out[j], rttOf)) {
                out[j + 1] = out[j]
                j--
            }
            out[j + 1] = cur
        }
        return out
    }

    private fun precedes(
        a: LanTransportLogic.LanCandidate,
        b: LanTransportLogic.LanCandidate,
        rttOf: (String) -> RttSample?,
    ): Boolean {
        val ra = typeRank(a.type)
        val rb = typeRank(b.type)
        if (ra != rb) return ra > rb
        val sa = rttOf(a.dedupeKey())
        val sb = rttOf(b.dedupeKey())
        val aWarm = sa?.warmedUp == true
        val bWarm = sb?.warmedUp == true
        if (aWarm && bWarm && sa != null && sb != null) {
            val diff = sa.effectiveMs - sb.effectiveMs
            if (kotlin.math.abs(diff) > 1e-9) return diff < 0.0
            return false // 同 RTT 保持原序（稳定）
        }
        if (aWarm != bWarm) return aWarm
        // 双方均未预热：沿用 M1 priority（显式 priority 优先，否则类型默认），同值保持原序。
        val pa = LanTransportLogic.candidateEffectivePriority(a)
        val pb = LanTransportLogic.candidateEffectivePriority(b)
        return pa > pb
    }

    data class SwitchDecision(
        val shouldSwitch: Boolean,
        /** 连续满足 ≥30% 更快的轮数（不满足/样本不足时为 0）。 */
        val consecutiveBetterRounds: Int,
        val reason: String,
    )

    /**
     * 直连已建立后的迟滞切换判定：
     *  - 未建立 / 类型不同（禁止 LAN↔REMOTE 直接互切）/ 任一方样本不足 2 → 不切换；
     *  - `challenger.effectiveMs <= current.effectiveMs * (1 - 0.30)` 记为“更快一轮”；
     *  - 连续 [RTT_SWITCH_CONFIRM_ROUNDS] 轮满足才 `shouldSwitch=true`；任一不满足清零。
     */
    fun evaluateSwitch(
        current: RttSample?,
        currentType: String,
        challenger: RttSample?,
        challengerType: String,
        previousBetterRounds: Int = 0,
        directEstablished: Boolean = true,
    ): SwitchDecision {
        if (!directEstablished) return SwitchDecision(false, 0, "not_established")
        if (currentType != challengerType) return SwitchDecision(false, 0, "cross_type_no_switch")
        if (current == null || challenger == null || !current.warmedUp || !challenger.warmedUp) {
            return SwitchDecision(false, 0, "insufficient_samples")
        }
        if (current.effectiveMs <= 0.0 || current.effectiveMs.isNaN() || current.effectiveMs.isInfinite()) {
            return SwitchDecision(false, 0, "invalid_current_rtt")
        }
        val threshold = current.effectiveMs * (1.0 - LanTransportLogic.RTT_SWITCH_MARGIN)
        val faster = challenger.effectiveMs <= threshold + 1e-9
        if (!faster) return SwitchDecision(false, 0, "not_faster_enough")
        val next = previousBetterRounds.coerceAtLeast(0) + 1
        return if (next >= RTT_SWITCH_CONFIRM_ROUNDS) {
            SwitchDecision(true, next, "switch")
        } else {
            SwitchDecision(false, next, "confirm_${next}_of_$RTT_SWITCH_CONFIRM_ROUNDS")
        }
    }

    /** 诊断用 RTT 分桶（不允许把完整 IP/端口写进日志；仅分桶）。 */
    fun rttBucket(rttMs: Long): String = when {
        rttMs < 0 -> "invalid"
        rttMs < 50 -> "<50ms"
        rttMs < 150 -> "50-150ms"
        rttMs < 500 -> "150-500ms"
        else -> ">500ms"
    }
}
