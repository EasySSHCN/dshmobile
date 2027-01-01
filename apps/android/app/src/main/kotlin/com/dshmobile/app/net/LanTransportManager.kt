package com.dshmobile.app.net

import com.dshmobile.core.relay.LanCandidateSelector
import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.relay.LanTransportLogic.LanCertFpDecision
import com.dshmobile.core.relay.LanTransportLogic.LanCandidate
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/** `lanCertFp` pin 存储（生产 = SecureStore 非敏感 blob；测试 = 内存实现）。 */
interface LanPinStore {
    fun load(): String?

    /** 首次 TOFU 写入；已存在且一致返回 true，已存在但不一致返回 false（不静默覆盖）。 */
    fun storeIfAbsent(fp: String): Boolean
}

/**
 * LAN / 跨网直连管理器（Android M1+M2，2026-12-25）——候选消费 + 单飞探测 + 状态机 + 回退/迟滞 + 终态锁。
 *
 * 对齐方案 B.5/B.6、C.3/C.4 与 项目组决策 1/2/6/7：
 *  - 只消费 relay 的 `t:"lan"` lan_offer（不广播、不监听端口、不做 STUN/UDP、不做大流量测速）；
 *  - gen 防旧（gen < maxGen 丢弃；新 gen 清旧队列）；同 gen `gen|type|addr|port` 去重；TTL 过期不探测；
 *  - `lanCertFp` TOFU：首次合法候选持久化；缺失/不匹配/证书变更 fail-closed 丢弃（不静默重学）；
 *  - host 候选要求本机地址同网段（/24、/64）；srflx 不走同网段过滤，需 `srflxEnabled` 且 allowSrflx；
 *    allowSrflx 仅表示“本构建已启用跨网消费”（生产 M2=true，由运行时 srflxEnabled 开关门控，默认开）；
 *  - 单飞：同一时刻最多一个探测/建连；候选按类型（host>srflx）+ RTT（EWMA，≥2 样本预热后）稳定排序串行尝试；
 *  - WS ping/pong 小包 RTT：每候选每轮 1 次；EWMA α=0.3；首样本不入比较；诊断仅 RTT 分桶（不记完整 IP）；
 *  - 探测成功 → 直连 TLS+hello/welcome；`onAuthenticated` 才迁 DIRECT-LAN / DIRECT-REMOTE（完整直连成功视为已达 2 次迟滞）；
 *  - 直连通道关闭 → 立即 `directEstablished=false` 并报 `onDirectLost`（UI 立即显示中继，不伪装直连）；
 *  - 3 次探测失败（2s/次，总约 6s，判据 ≤10s）→ 静默回退 RELAY；DIRECT 每 60s 复查，失败后 2s 间隔重试；
 *  - 直连中 60s 复查：当前候选探测成功后，对队列中同类型候选再探测一次并按 RTT 记录；
 *    仅当新候选连续 2 轮 `rtt_new <= rtt_current * 0.7`（快 ≥30%）才切换（跨类型不直切）；
 *  - 终态（1008/4000/4001 或 unauthenticated/forbidden/conflict）→ terminalLocked：清队列、关直连、
 *    停定时器、回调 onDirectTerminal（DeviceClient 停 relay 自动重连），此后不再探测；
 *  - 开关：lanDirectEnabled=false → 关直连/清队列/回 relay；srflxEnabled=false → 丢 srflx、host 不受影响；
 *    srflxEnabled=false 且当前为 DIRECT-REMOTE → 立即断回 relay；DIRECT-LAN 不受影响。
 */
class LanTransportManager(
    private val localAddr: LanLocalAddrProvider = LanLocalAddrProvider { emptyList() },
    private val pinStore: LanPinStore? = null,
    private val direct: LanDirectTransport = LanDirectClient(),
    private val probe: LanProbeClient = LanWsPingProbe(),
    private val scheduler: ScheduledExecutorService = defaultScheduler(),
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    private val allowSrflx: Boolean = false,
    private val probeTimeoutMs: Long = LanTransportLogic.PROBE_TIMEOUT_MS,
    private val recheckIntervalMs: Long = LanTransportLogic.RECHECK_INTERVAL_MS,
    /** 失败/关闭后的重试间隔（生产 2s；单测可缩短保持确定性）。 */
    private val retryDelayMs: Long = 2_000L,
) {
    interface Callbacks {
        /** 直连通道收到的业务帧（e2e/ctrl/hs），转交 DeviceClient.handleFrame。 */
        fun onFrame(text: String) {}
        /** 直连认证完成（device.welcome 且状态已迁 direct-lan/direct-remote）。 */
        fun onDirectReady(state: String) {}
        /** 直连关闭/回退：直连不再承载业务（E2E/在途请求保持，由 relay 兜底）。 */
        fun onDirectLost() {}
        /** 直连终态：停一切自动重连（与 relay 终态同表）。 */
        fun onDirectTerminal(code: Int, errorCode: String) {}
        /** 直连通道非终态错误帧（选项 B：显式 gateway_restarted/session_absent/rekey_required 转交 DeviceClient）。 */
        fun onTransportError(code: String, message: String, retryable: Boolean) {}
        fun onDiagnostic(event: String, result: String, bytes: Int) {}
    }

    private data class Queued(
        val candidate: LanCandidate,
        val url: String,
        val pin: String,
        val receivedAtMs: Long,
        val seq: Long,
    )

    private val lock = Any()
    private var paired = false
    private var deviceId = ""
    private var token = ""
    private var lanEnabled = true
    private var srflxEnabled = true
    private var callbacks: Callbacks = object : Callbacks {}

    private var maxGenSeen: Long = -1L
    private var queue = ArrayList<Queued>()
    private val attemptedKeys = HashSet<String>()
    private var enqueueSeq = 0L

    private var state = LanTransportLogic.STATE_RELAY
    private var established = false
    private var consecutiveOk = 0
    private var consecutiveFail = 0
    private var inFlight = false
    private var terminalLocked = false
    private var current: Queued? = null
    private var closed = false

    private var recheckFuture: ScheduledFuture<*>? = null
    private var retryFuture: ScheduledFuture<*>? = null
    private var directAttempt = 0L
    private var runEpoch = 0L
    private var recheckFailStreak = 0
    private var lastError: String = ""
    /** m-08：认证后短时间/连续非终态关闭计数（防对端立即关闭导致每 2s 无限重连/重发 hello）。 */
    private var consecutiveCloses = 0
    /** M2：每候选 RTT EWMA（key=`gen|type|addr|port`）；仅内存，不落盘、不携 IP。 */
    private val rtt = LanCandidateSelector.RttTracker()
    /** M2：迟滞确认计数（challenger key → 连续更快轮数）。 */
    private val challengerBetterRounds = HashMap<String, Int>()

    // ------------------------------------------------------------------ 生命周期/配置

    fun configure(deviceId: String, token: String, callbacks: Callbacks) {
        synchronized(lock) {
            this.deviceId = deviceId
            this.token = token
            this.callbacks = callbacks
            paired = true
            closed = false
            terminalLocked = false
            maxGenSeen = -1L
            queue = ArrayList()
            attemptedKeys.clear()
            state = LanTransportLogic.STATE_RELAY
            established = false
            consecutiveOk = 0
            consecutiveFail = 0
            recheckFailStreak = 0
            inFlight = false
            current = null
            lastError = ""
            consecutiveCloses = 0
            rtt.clear()
            challengerBetterRounds.clear()
            runEpoch++
            directAttempt++
            cancelTimersLocked()
        }
        // m-05：旧直连 socket 不遗留；旧 attempt/epoch 的回调已因 epoch/attempt 变更被忽略。
        try { direct.close() } catch (_: Exception) {}
    }

    /** 断开/解绑：关闭直连、清队列/定时器、回 relay（不清 pin；pin 随配对记录清除）。 */
    fun reset() {
        synchronized(lock) {
            paired = false
            token = ""
            deviceId = ""
            closed = true
            terminalLocked = false
            runEpoch++
            cancelTimersLocked()
            directAttempt++
            inFlight = false
            current = null
            queue = ArrayList()
            attemptedKeys.clear()
            state = LanTransportLogic.STATE_RELAY
            established = false
            consecutiveOk = 0
            consecutiveFail = 0
            recheckFailStreak = 0
            lastError = ""
            consecutiveCloses = 0
            rtt.clear()
            challengerBetterRounds.clear()
        }
        try { direct.close() } catch (_: Exception) {}
    }

    /** 设置开关（AppController 同步；默认开）。关闭总开关立即断直连回 relay 并清队列。 */
    fun setLanDirectEnabled(value: Boolean) {
        val enabled = LanTransportLogic.normalizeLanDirectEnabled(value)
        var lost = false
        synchronized(lock) {
            if (lanEnabled == enabled) return
            lanEnabled = enabled
            if (!enabled) {
                lost = established
                runEpoch++
                cancelTimersLocked()
                directAttempt++
                inFlight = false
                current = null
                queue = ArrayList()
                attemptedKeys.clear()
                state = LanTransportLogic.STATE_RELAY
                established = false
                consecutiveOk = 0
                consecutiveFail = 0
                recheckFailStreak = 0
                consecutiveCloses = 0
                diagLocked("lan_transport", "disabled_by_setting", 0)
            }
        }
        if (!enabled) {
            try { direct.close() } catch (_: Exception) {}
            if (lost) callbacks.onDirectLost()
        }
    }

    fun setSrflxEnabled(value: Boolean) {
        val enabled = LanTransportLogic.normalizeSrflxEnabled(value)
        var lost = false
        var cutDirect = false
        synchronized(lock) {
            srflxEnabled = enabled
            if (!enabled) {
                queue = ArrayList(queue.filter { it.candidate.type != LanTransportLogic.CANDIDATE_TYPE_SRFLX })
                if (state == LanTransportLogic.STATE_DIRECT_REMOTE) {
                    // 关闭跨网：仅跨网直连立即断回 relay（M1 不会进入该态，防御性处理）；
                    // host/局域网直连不受影响，继续可用。
                    lost = established
                    cutDirect = true
                    runEpoch++
                    cancelTimersLocked()
                    directAttempt++
                    inFlight = false
                    current = null
                    state = LanTransportLogic.STATE_RELAY
                    established = false
                }
            }
        }
        if (cutDirect) {
            try { direct.close() } catch (_: Exception) {}
            if (lost) callbacks.onDirectLost()
        }
    }

    fun isPaired(): Boolean = synchronized(lock) { paired }
    fun isDirectEstablished(): Boolean = synchronized(lock) { established }
    fun transportState(): String = synchronized(lock) { state }
    fun isTerminalLocked(): Boolean = synchronized(lock) { terminalLocked }

    /** 业务帧出口：仅直连已认证时走直连；否则返回 false（DeviceClient 走 relay）。 */
    fun sendRaw(text: String): Boolean {
        val ok = synchronized(lock) { established && LanTransportLogic.isDirectTransport(state) }
        if (!ok) return false
        return try { direct.sendRaw(text) } catch (_: Exception) { false }
    }

    // ------------------------------------------------------------------ 信令入口

    /** DeviceClient 收到 relay 文本帧且 t=="lan" 时调用。 */
    fun onRelayFrame(text: String) {
        val parsed = LanTransportLogic.parseLanOfferFrame(text)
        if (!parsed.ok) {
            diag("lan_reject", parsed.reason, 0)
            return
        }
        val c = parsed.candidate
        if (c == null) {
            diag("lan_reject", "candidate_missing", 0)
            return
        }
        val receivedAt = nowMs()
        var startPump = false
        synchronized(lock) {
            if (!paired || closed) {
                diagLocked("lan_reject", "not_paired", 0)
                return
            }
            if (terminalLocked) {
                diagLocked("lan_reject", "terminal_locked", 0)
                return
            }
            val actualNow = nowMs()
            if (!lanEnabled) {
                diagLocked("lan_reject", "disabled_by_setting", 0)
                return
            }
            if (c.type == LanTransportLogic.CANDIDATE_TYPE_SRFLX) {
                if (!srflxEnabled) {
                    diagLocked("lan_reject", "srflx_disabled", 0)
                    return
                }
                if (!allowSrflx) {
                    diagLocked("lan_reject", "srflx_m1_deferred", 0)
                    return
                }
            }
            // 用全部本机地址判定同网段（Wi‑Fi + 蜂窝/VPN 并存时不再只看单个 selected()）。
            val localAddrs = localAddr.addresses()
            if (!LanTransportLogic.isCandidateEligible(
                    c, localAddrs, true, lanEnabled, srflxEnabled, receivedAt, actualNow,
                    allowSrflx = allowSrflx,
                )
            ) {
                val reason = when {
                    !LanTransportLogic.isLanOfferUsable(c, receivedAt, actualNow) -> "ttl_expired"
                    c.type == LanTransportLogic.CANDIDATE_TYPE_HOST -> "not_same_subnet"
                    else -> "candidate_ineligible"
                }
                diagLocked("lan_reject", reason, 0)
                return
            }
            if (!LanTransportLogic.acceptGeneration(c.gen, maxGenSeen)) {
                diagLocked("lan_reject", "gen_stale", 0)
                return
            }
            if (c.gen > maxGenSeen) {
                maxGenSeen = c.gen
                queue = ArrayList()
                attemptedKeys.clear()
                challengerBetterRounds.clear()
                rtt.clear()
                if (state == LanTransportLogic.STATE_RELAY) {
                    consecutiveFail = 0
                }
            }
            val key = c.dedupeKey()
            if (key in attemptedKeys) {
                diagLocked("lan_reject", "duplicate", 0)
                return
            }
            // 证书 pin（项目组决策 1）：缺失/不匹配/变更 fail-closed，不静默重学。
            val store = pinStore
            if (store == null) {
                diagLocked("lan_reject", "pin_store_unavailable", 0)
                return
            }
            val stored = try { store.load() } catch (_: Exception) { null }
            val decision = LanTransportLogic.lanCertFpDecision(stored, c.lanCertFp)
            val offeredFp = LanTransportLogic.normalizeFingerprint(c.lanCertFp)
            when (decision) {
                LanCertFpDecision.MISSING -> {
                    diagLocked("lan_reject", "lanCertFp_missing", 0)
                    return
                }
                LanCertFpDecision.MISMATCH -> {
                    diagLocked("lan_reject", "lanCertFp_mismatch", 0)
                    return
                }
                LanCertFpDecision.TOFU_LEARN -> {
                    val stored0 = try { store.storeIfAbsent(offeredFp) } catch (_: Exception) { false }
                    if (!stored0) {
                        diagLocked("lan_reject", "lanCertFp_store_failed", 0)
                        return
                    }
                    diagLocked("lan_cert", "tofu_pinned", 0)
                }
                LanCertFpDecision.MATCH -> { /* pin ok */ }
            }
            val url = LanTransportLogic.candidateUrl(c)
            if (url == null) {
                diagLocked("lan_reject", "url_invalid", 0)
                return
            }
            attemptedKeys.add(key)
            queue.add(Queued(c, url, offeredFp, receivedAt, ++enqueueSeq))
            diagLocked("lan_offer", "${c.type}_gen_${c.gen}", 0)
            startPump = state == LanTransportLogic.STATE_RELAY
            if (state == LanTransportLogic.STATE_DIRECT_LAN || state == LanTransportLogic.STATE_DIRECT_REMOTE) {
                // 新 gen 候选：当前直连保持不变，下一次 60s 复查仍针对当前候选；断联/回退后使用新队列。
                diagLocked("lan_offer", "queued_while_direct", 0)
            }
        }
        if (startPump) pump()
    }

    // ------------------------------------------------------------------ 探测/建连

    private fun pump() {
        val item: Queued
        val epoch: Long
        synchronized(lock) {
            if (inFlight || terminalLocked || !paired || closed || !lanEnabled) return
            if (state != LanTransportLogic.STATE_RELAY) return
            val now = nowMs()
            // 过期候选不再探测；清理队列后按 priority 稳定取最高。
            queue.removeAll { !LanTransportLogic.isLanOfferUsable(it.candidate, it.receivedAtMs, now) }
            if (queue.isEmpty()) return
            // M2：类型优先（host>srflx）+ 同类型 RTT（≥2 样本预热后）稳定排序；未预热沿用 M1 priority。
            val sorted = LanCandidateSelector.sortForProbe(queue.map { it.candidate }) { key -> rtt.sample(key) }
            val top = sorted.firstOrNull() ?: return
            val chosen = queue.firstOrNull { it.candidate === top } ?: return
            queue.remove(chosen)
            item = chosen
            current = chosen
            inFlight = true
            epoch = runEpoch
        }
        diag("lan_probe", "start_${item.candidate.type}", 0)
        val f = try {
            probe.probe(item.url, item.pin, probeTimeoutMs)
        } catch (_: Exception) {
            probeDone(epoch, item, LanProbeResult(false, 0, "probe_failed"))
            return
        }
        f.whenComplete { result, err ->
            if (err != null) probeDone(epoch, item, LanProbeResult(false, 0, "probe_failed"))
            else probeDone(epoch, item, result ?: LanProbeResult(false, 0, "probe_failed"))
        }
    }

    private fun probeDone(epoch: Long, item: Queued, result: LanProbeResult) {
        var connect = false
        var continuePump = false
        synchronized(lock) {
            if (epoch != runEpoch || terminalLocked || !paired || closed) return
            if (result.ok) {
                recordRttLocked(item, result.rttMs)
                diagLocked("lan_probe", "ok", 0)
                consecutiveOk++
                consecutiveFail = 0
                // 探测成功后尝试完整直连认证（device.welcome 才迁入直连态）。
                connect = true
            } else {
                diagLocked("lan_probe", "fail_${result.reason}", 0)
                consecutiveOk = 0
                consecutiveFail++
                inFlight = false
                current = null
                if (state == LanTransportLogic.STATE_DIRECT_LAN || state == LanTransportLogic.STATE_DIRECT_REMOTE) {
                    if (consecutiveFail >= LanTransportLogic.PROBE_FAIL_LIMIT) {
                        fallbackToRelayLocked("probe_fail_limit")
                    } else {
                        scheduleRetryLocked(retryDelayMs)
                    }
                } else {
                    // relay 态：继续下一个候选（无候选时等新 gen / 新 offer）
                    continuePump = true
                }
            }
        }
        if (connect) connectDirect(epoch, item) else if (continuePump) pump()
    }

    private fun connectDirect(epoch: Long, item: Queued) {
        val attempt: Long
        val devId: String
        val tok: String
        synchronized(lock) {
            if (epoch != runEpoch || terminalLocked || !paired || closed || !lanEnabled) return
            attempt = ++directAttempt
            devId = deviceId
            tok = token
            current = item
            lastError = ""
        }
        val cb = object : LanDirectTransport.Callbacks {
            override fun onOpen() {
                diag("lan_direct", "open", 0)
            }

            override fun onAuthenticated() {
                synchronized(lock) {
                    if (attempt != directAttempt || epoch != runEpoch || terminalLocked) return
                    val candidate = item.candidate
                    consecutiveOk = maxOf(consecutiveOk, LanTransportLogic.PROBE_RECOVERY_OK_LIMIT)
                    consecutiveFail = 0
                    recheckFailStreak = 0
                    inFlight = false
                    established = true
                    state = if (candidate.type == LanTransportLogic.CANDIDATE_TYPE_SRFLX) {
                        LanTransportLogic.STATE_DIRECT_REMOTE
                    } else {
                        LanTransportLogic.STATE_DIRECT_LAN
                    }
                    current = item
                    challengerBetterRounds.clear()
                    diagLocked("lan_direct", "device_welcome", 0)
                    diagLocked("lan_transport", state, 0)
                    scheduleRecheckLocked(epoch, recheckIntervalMs)
                }
                callbacks.onDirectReady(transportState())
            }

            override fun onFrame(text: String) {
                // m-05：仅当前 attempt/epoch 且已认证的直连连接可送业务帧；旧 socket 迟到帧丢弃。
                val currentAttempt = synchronized(lock) {
                    attempt == directAttempt && epoch == runEpoch && established && !terminalLocked
                }
                if (currentAttempt) callbacks.onFrame(text)
                else diag("lan_direct", "stale_frame_dropped", 0)
            }

            override fun onRelayError(code: String, message: String, retryable: Boolean) {
                synchronized(lock) {
                    if (attempt != directAttempt || epoch != runEpoch) return
                    lastError = code
                    if (LanTransportLogic.isTerminalDirectErrorCode(code)) {
                        terminalLocked = true
                        diagLocked("lan_terminal", code, 0)
                    }
                }
                if (LanTransportLogic.isTerminalDirectErrorCode(code)) {
                    // 终态错误码：立即停一切自动重连/迁移（等关闭回调统一收口）。
                    onDirectTerminalInternal(attempt, epoch, 0, code)
                } else {
                    diag("lan_direct", "error_$code", 0)
                    // 选项 B：把直连通道错误码转交 DeviceClient；只有显式 gateway 会话失效码会触发复位/重握手。
                    callbacks.onTransportError(code, message, retryable)
                }
            }

            override fun onClosed(code: Int, reason: String) {
                val terminal = synchronized(lock) {
                    val err = lastError
                    val term = LanTransportLogic.isTerminalDirectCloseCode(code) ||
                        LanTransportLogic.isTerminalDirectErrorCode(err)
                    if (term) {
                        terminalLocked = true
                        diagLocked("lan_terminal", "close_$code", 0)
                    }
                    term
                }
                if (terminal) {
                    val err = synchronized(lock) { lastError }
                    onDirectTerminalInternal(attempt, epoch, code, err)
                    return
                }
                onDirectClosedInternal(attempt, epoch, item, code)
            }

            override fun onDiag(event: String, result: String, bytes: Int) {
                diag(event, result, bytes)
            }
        }

        val f: CompletableFuture<Unit>
        try {
            f = direct.connect(item.url, item.pin, devId, tok, cb)
        } catch (_: Exception) {
            onDirectConnectFailed(epoch, attempt)
            return
        }
        f.whenComplete { _, err ->
            if (err != null) {
                // 仅在尚未认证/关闭时计失败；认证后关闭走 onClosed。
                onDirectConnectFailed(epoch, attempt)
            }
        }
    }

    private fun onDirectConnectFailed(epoch: Long, attempt: Long) {
        var fallback = false
        synchronized(lock) {
            if (attempt != directAttempt || epoch != runEpoch || terminalLocked) return
            inFlight = false
            consecutiveFail++
            consecutiveOk = 0
            diagLocked("lan_direct", "connect_failed", 0)
            if (consecutiveFail >= LanTransportLogic.PROBE_FAIL_LIMIT) {
                fallback = true
                fallbackToRelayLocked("direct_connect_failed")
            } else {
                current = null
            }
        }
        if (!fallback) pumpAfterDelay()
    }

    private fun onDirectClosedInternal(attempt: Long, epoch: Long, item: Queued, code: Int) {
        var lost = false
        var fallback = false
        synchronized(lock) {
            if (attempt != directAttempt || epoch != runEpoch) return
            lost = established
            established = false
            state = LanTransportLogic.STATE_RELAY
            inFlight = false
            recheckFailStreak = 0
            challengerBetterRounds.clear()
            diagLocked("lan_transport", "relay", 0)
            diagLocked("lan_fallback", "closed_$code", 0)
            // m-08：同一稳健窗口内（成功 60s 复查前）连续 3 次非终态关闭 → 回退 relay，
            // 不再每 2s 无限重连/重发 hello；成功后重新计数（recheckDone 成功时清零）。
            consecutiveCloses++
            if (consecutiveCloses >= LanTransportLogic.PROBE_FAIL_LIMIT) {
                fallback = true
                fallbackToRelayLocked("close_fail_limit")
            } else {
                // 保留 current 供恢复探测；若 TTL 仍有效且同 gen，则 2s 后重试。
                if (current == null) current = item
                scheduleRetryLocked(retryDelayMs)
            }
        }
        // 直连关闭立即降级（不等到 3 次失败才改口、不伪装直连）。
        // fallbackToRelayLocked 内部在 wasEstablished 时已调用 onDirectLost；此处避免重复。
        if (!fallback) callbacks.onDirectLost()
        if (lost) diag("lan_transport", "relay", 0)
    }

    private fun onDirectTerminalInternal(attempt: Long, epoch: Long, code: Int, errorCode: String) {
        synchronized(lock) {
            if (attempt != directAttempt || epoch != runEpoch) return
            if (!terminalLocked) terminalLocked = true
            runEpoch++
            cancelTimersLocked()
            directAttempt++
            inFlight = false
            queue = ArrayList()
            attemptedKeys.clear()
            current = null
            state = LanTransportLogic.STATE_RELAY
            established = false
        }
        try { direct.close() } catch (_: Exception) {}
        val err = synchronized(lock) { if (errorCode.isNotEmpty()) errorCode else lastError }
        diag("lan_terminal", "code_$code", 0)
        callbacks.onDirectTerminal(code, err)
    }

    private fun scheduleRetryLocked(delayMs: Long) {
        retryFuture?.cancel(false)
        val epoch = runEpoch
        retryFuture = scheduler.schedule({
            synchronized(lock) { retryFuture = null }
            if (epoch != synchronized(lock) { runEpoch }) return@schedule
            val mode = synchronized(lock) { Triple(inFlight, established, state) }
            if (mode.third == LanTransportLogic.STATE_RELAY && !mode.second) {
                val item = synchronized(lock) { current }
                if (item != null && !inFlight && !terminalLocked) {
                    // 若当前候选仍有效则直接重试探测（不经队列去重）；否则清 current 走队列。
                    val valid = LanTransportLogic.isLanOfferUsable(item.candidate, item.receivedAtMs, nowMs())
                    synchronized(lock) {
                        if (valid) {
                            inFlight = true
                        } else {
                            current = null
                        }
                    }
                    if (valid) probePumpRetry(epoch, item) else pump()
                } else {
                    pump()
                }
            }
        }, delayMs, TimeUnit.MILLISECONDS)
    }

    private fun probePumpRetry(epoch: Long, item: Queued) {
        diag("lan_probe", "retry", 0)
        val f = try {
            probe.probe(item.url, item.pin, probeTimeoutMs)
        } catch (_: Exception) {
            probeDone(epoch, item, LanProbeResult(false, 0, "probe_failed"))
            return
        }
        f.whenComplete { result, err ->
            if (epoch != synchronized(lock) { runEpoch }) return@whenComplete
            if (err != null) probeDone(epoch, item, LanProbeResult(false, 0, "probe_failed"))
            else probeDone(epoch, item, result ?: LanProbeResult(false, 0, "probe_failed"))
        }
    }

    private fun pumpAfterDelay() {
        val epoch = runEpoch
        synchronized(lock) {
            if (retryFuture != null) return
            retryFuture = scheduler.schedule({
                synchronized(lock) { retryFuture = null }
                if (epoch == synchronized(lock) { runEpoch }) pump()
            }, retryDelayMs, TimeUnit.MILLISECONDS)
        }
    }

    private fun scheduleRecheckLocked(epoch: Long, delayMs: Long) {
        recheckFuture?.cancel(false)
        recheckFuture = scheduler.schedule({
            synchronized(lock) { recheckFuture = null }
            onRecheckTick(epoch)
        }, delayMs, TimeUnit.MILLISECONDS)
    }

    private fun onRecheckTick(epoch: Long) {
        val item: Queued
        synchronized(lock) {
            if (epoch != runEpoch || terminalLocked || !paired || closed || !lanEnabled) return
            if (!LanTransportLogic.isDirectTransport(state)) return
            if (inFlight) {
                scheduleRecheckLocked(epoch, retryDelayMs)
                return
            }
            val cur = current
            if (!established || cur == null) {
                // 直连已丢失：由关闭回调/重试调度负责恢复，这里仅稍后再看一次。
                scheduleRecheckLocked(epoch, retryDelayMs)
                return
            }
            // 0.4.5 直连复查就地判活：链接存活时不新建探测连接——探测本身是一条完整的
            // TLS+WS+auth 新连接（桥侧计一次 lan_ws 升级，直连稳定时被误计为「周期性重建」）。
            // 仅链接已断开时才走既有探测路径（3 败回退语义不变）；失败发现交给链接自身
            // 的 close/error 回调（既有 fallback 路径承担）。
            if (direct.isOpen()) {
                recheckFailStreak = 0
                consecutiveFail = 0
                consecutiveCloses = 0
                consecutiveOk += 1
                diag("lan_probe", "recheck_inplace_ok", 0)
                scheduleRecheckLocked(epoch, recheckIntervalMs)
                return
            }
            item = cur
            inFlight = true
        }
        diag("lan_probe", "recheck", 0)
        val f = try {
            probe.probe(item.url, item.pin, probeTimeoutMs)
        } catch (_: Exception) {
            recheckDone(epoch, LanProbeResult(false, 0, "probe_failed"))
            return
        }
        f.whenComplete { result, err ->
            recheckDone(epoch, if (err != null) LanProbeResult(false, 0, "probe_failed") else result ?: LanProbeResult(false, 0, "probe_failed"))
        }
    }

    private fun recheckDone(epoch: Long, result: LanProbeResult) {
        var challenger: Queued? = null
        synchronized(lock) {
            if (epoch != runEpoch || terminalLocked) return
            inFlight = false
            if (!LanTransportLogic.isDirectTransport(state)) return
            if (result.ok) {
                current?.let { recordRttLocked(it, result.rttMs) }
                recheckFailStreak = 0
                consecutiveFail = 0
                consecutiveCloses = 0
                consecutiveOk++
                scheduleRecheckLocked(epoch, recheckIntervalMs)
                // M2：当前候选复查成功后再做 1 次同类型 challenger 探测（每候选每轮仅 1 次小包 ping）。
                challenger = nextChallengerLocked(nowMs())
                if (challenger != null) inFlight = true
            } else {
                diagLocked("lan_probe", "fail_${result.reason}", 0)
                recheckFailStreak++
                consecutiveFail++
                consecutiveOk = 0
                if (recheckFailStreak >= LanTransportLogic.PROBE_FAIL_LIMIT) {
                    fallbackToRelayLocked("recheck_fail_limit")
                } else {
                    // 每次 2s，连续 3 次失败约 6s 回退（≤10s）
                    scheduleRecheckLocked(epoch, retryDelayMs)
                }
            }
        }
        challenger?.let { probeChallenger(epoch, it) }
    }

    /**
     * M2 迟滞切换：直连活跃时从队列里挑一个同类型、TTL 仍有效的最优候选作为 challenger。
     * 跨类型（LAN↔REMOTE）不直接互切（由断联/新 gen 重走 relay 队列）。
     */
    private fun nextChallengerLocked(now: Long): Queued? {
        val cur = current ?: return null
        queue.removeAll { !LanTransportLogic.isLanOfferUsable(it.candidate, it.receivedAtMs, now) }
        val sameType = queue.filter { it.candidate.type == cur.candidate.type }
        if (sameType.isEmpty()) return null
        val sorted = LanCandidateSelector.sortForProbe(sameType.map { it.candidate }) { key -> rtt.sample(key) }
        val top = sorted.firstOrNull() ?: return null
        return sameType.firstOrNull { it.candidate === top }
    }

    private fun probeChallenger(epoch: Long, item: Queued) {
        diag("lan_probe", "challenger", 0)
        val f = try {
            probe.probe(item.url, item.pin, probeTimeoutMs)
        } catch (_: Exception) {
            challengerProbeDone(epoch, item, LanProbeResult(false, 0, "probe_failed"))
            return
        }
        f.whenComplete { result, err ->
            if (err != null) challengerProbeDone(epoch, item, LanProbeResult(false, 0, "probe_failed"))
            else challengerProbeDone(epoch, item, result ?: LanProbeResult(false, 0, "probe_failed"))
        }
    }

    private fun challengerProbeDone(epoch: Long, item: Queued, result: LanProbeResult) {
        var switchTo: Queued? = null
        var switchEpoch = 0L
        synchronized(lock) {
            if (epoch != runEpoch || terminalLocked || !paired || closed) return
            inFlight = false
            val cur = current
            if (!established || cur == null || !LanTransportLogic.isDirectTransport(state)) return
            if (!result.ok) {
                diagLocked("lan_probe", "challenger_fail_${result.reason}", 0)
                queue.removeAll { it === item }
                return
            }
            val challengerSample = recordRttLocked(item, result.rttMs)
            val currentSample = rtt.sample(cur.candidate.dedupeKey())
            val key = item.candidate.dedupeKey()
            val decision = LanCandidateSelector.evaluateSwitch(
                current = currentSample,
                currentType = cur.candidate.type,
                challenger = challengerSample,
                challengerType = item.candidate.type,
                previousBetterRounds = challengerBetterRounds[key] ?: 0,
                directEstablished = established,
            )
            if (decision.consecutiveBetterRounds == 0) challengerBetterRounds.remove(key)
            else challengerBetterRounds[key] = decision.consecutiveBetterRounds
            diagLocked("lan_switch", decision.reason, 0)
            if (decision.shouldSwitch) {
                // 迟滞满足（连续 2 轮快 ≥30%）：立即如实降级，再建新直连（旧连接由 direct.connect 替换关闭）。
                queue.removeAll { it === item }
                challengerBetterRounds.clear()
                cancelTimersLocked()
                runEpoch++
                directAttempt++
                inFlight = true
                established = false
                state = LanTransportLogic.STATE_RELAY
                consecutiveOk = 0
                consecutiveFail = 0
                recheckFailStreak = 0
                current = item
                switchTo = item
                switchEpoch = runEpoch
            }
        }
        val target = switchTo ?: return
        diag("lan_switch", "applied", 0)
        diag("lan_transport", "relay", 0)
        callbacks.onDirectLost()
        connectDirect(switchEpoch, target)
    }

    /** 记录 RTT 并产出分桶诊断（不记完整 IP/端口/候选原值）；非法样本不污染 EWMA。 */
    private fun recordRttLocked(item: Queued, rttMs: Long): LanCandidateSelector.RttSample? {
        val sample = rtt.record(item.candidate.dedupeKey(), rttMs) ?: return null
        diagLocked("lan_rtt", LanCandidateSelector.rttBucket(rttMs), 0)
        return sample
    }

    /** 测试/诊断用：候选当前有效 RTT（EWMA，毫秒）；无样本返回 null。 */
    fun effectiveRttMs(candidate: LanCandidate): Double? =
        synchronized(lock) { rtt.sample(candidate.dedupeKey())?.effectiveMs }

    /** 测试/诊断用：候选累计有效样本数。 */
    fun rttSampleCount(candidate: LanCandidate): Int =
        synchronized(lock) { rtt.sample(candidate.dedupeKey())?.sampleCount ?: 0 }

    private fun fallbackToRelayLocked(reason: String) {
        val wasEstablished = established
        cancelTimersLocked()
        runEpoch++
        directAttempt++
        inFlight = false
        recheckFailStreak = 0
        consecutiveFail = 0
        consecutiveOk = 0
        consecutiveCloses = 0
        established = false
        state = LanTransportLogic.STATE_RELAY
        current = null
        challengerBetterRounds.clear()
        diagLocked("lan_fallback", reason, 0)
        diagLocked("lan_transport", "relay", 0)
        try { direct.close() } catch (_: Exception) {}
        if (wasEstablished) {
            // 回退后 E2E/在途请求保持（relay 兜底），通知 DeviceClient 仅更新传输显示。
            callbacks.onDirectLost()
        }
        // 回退后队列中仍有未尝试的候选则可继续（新 gen/未过期）；否则等新 gen。
        try { scheduler.execute { pump() } } catch (_: Exception) {}
    }

    private fun cancelTimersLocked() {
        recheckFuture?.cancel(false)
        recheckFuture = null
        retryFuture?.cancel(false)
        retryFuture = null
    }

    private fun diag(event: String, result: String, bytes: Int) {
        val cb = synchronized(lock) { callbacks }
        cb.onDiagnostic(event, result, bytes)
    }

    private fun diagLocked(event: String, result: String, bytes: Int) {
        callbacks.onDiagnostic(event, result, bytes)
    }

    companion object {
        fun defaultScheduler(): ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "dsh-lan-timer").apply { isDaemon = true }
        }
    }
}
