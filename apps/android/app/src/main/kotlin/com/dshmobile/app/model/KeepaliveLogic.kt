package com.dshmobile.app.model

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Android 0.3.0 保活二期纯逻辑（镜像 Harmony `model/KeepaliveLogic.ets` 语义；JVM 可测）。
 *
 * 红线（与 Harmony 同表）：
 *  - 终态 1008/4000/4001、错误码 unauthenticated/forbidden/conflict 永不自动重连；
 *  - 绿点必须锚定 hs finish/e2e 实证时间戳，无实证时间戳/过期 → 永不绿；
 *  - 档位上限自「首次断开」起算，超限停止自动重连（前台回到 App 时重置）；
 *  - 探测间隔 ≥60s（对 relay deviceBurst=10 / 60rpm 安全余量 ≥10×），WorkManager ≥15min。
 */
object KeepaliveLogic {
    const val KEY_KEEPALIVE_MODE = "keepaliveMode"
    const val KEY_KEEPALIVE_SERVICE_CONSENT = "keepaliveServiceConsent"

    const val MODE_OFF = "off"
    const val MODE_HOURS = "hours"
    const val MODE_DAYS = "days"
    const val MODE_WEEKS = "weeks"
    const val MODE_ALWAYS = "always"

    val MODES: List<String> = listOf(MODE_OFF, MODE_HOURS, MODE_DAYS, MODE_WEEKS, MODE_ALWAYS)

    /** hours 档上限 12h（r18 对齐 Harmony：4h→12h；旧 '4h'/'4hours' 由 normalize 兼容映射）。 */
    const val HOURS_LIMIT_MS: Long = 12L * 60L * 60L * 1000L
    const val DAYS_LIMIT_MS: Long = 24L * 60L * 60L * 1000L
    const val WEEKS_LIMIT_MS: Long = 7L * 24L * 60L * 60L * 1000L
    const val ALWAYS_LIMIT_MS: Long = Long.MAX_VALUE

    /** hours 档周期探测 60s；days/weeks/always 档 5min。 */
    const val PROBE_HOURS_MS: Long = 60L * 1000L
    const val PROBE_LONG_MS: Long = 5L * 60L * 1000L

    /** 指数退避前 5 次之后由档位探测节奏接管。 */
    const val PROBE_TAKEOVER_ATTEMPT: Int = 5

    const val CTRL_HANDSHAKE_MAX_FAILURES: Int = 3
    const val CTRL_HANDSHAKE_RETRY_DELAY_MS: Long = 5000L

    const val E2E_EVIDENCE_MAX_AGE_MS: Long = 10L * 60L * 1000L

    const val CONN_STATUS_GREEN = "green"
    const val CONN_STATUS_YELLOW = "yellow"
    const val CONN_STATUS_RED = "red"
    const val CONN_STATUS_GRAY = "gray"

    /** WorkManager 周期任务系统下限 15 分钟。 */
    const val WORKER_INTERVAL_MINUTES: Long = 15L

    fun normalizeKeepaliveMode(value: String?): String {
        if (value != null && value in MODES) return value
        // r18：兼容旧配置（旧 '4h'/'4hours' → hours，12 小时上限），旧档位不失效。
        if (value == "4h" || value == "4hours") return MODE_HOURS
        return MODE_OFF
    }

    fun keepaliveModeLabel(mode: String): String = when (mode) {
        MODE_HOURS -> UiTexts.KEEPALIVE_LABEL_HOURS
        MODE_DAYS -> UiTexts.KEEPALIVE_LABEL_DAYS
        MODE_WEEKS -> UiTexts.KEEPALIVE_LABEL_WEEKS
        MODE_ALWAYS -> UiTexts.KEEPALIVE_LABEL_ALWAYS
        else -> UiTexts.KEEPALIVE_LABEL_OFF
    }

    fun keepaliveDurationLimitMs(mode: String): Long = when (mode) {
        MODE_HOURS -> HOURS_LIMIT_MS
        MODE_DAYS -> DAYS_LIMIT_MS
        MODE_WEEKS -> WEEKS_LIMIT_MS
        MODE_ALWAYS -> ALWAYS_LIMIT_MS
        else -> 0L
    }

    fun keepaliveProbeIntervalMs(mode: String): Long = when (mode) {
        MODE_HOURS -> PROBE_HOURS_MS
        MODE_DAYS, MODE_WEEKS, MODE_ALWAYS -> PROBE_LONG_MS
        else -> 0L
    }

    fun keepaliveProbeIntervalSafe(mode: String): Boolean {
        val interval = keepaliveProbeIntervalMs(mode)
        return if (mode == MODE_OFF) interval == 0L else interval >= PROBE_HOURS_MS
    }

    /** 保活档位下第 attempt 次重连延迟：前 5 次沿用指数退避，其后 ≥ 档位探测间隔。 */
    fun keepaliveReconnectDelayMs(mode: String, attempt: Int, backoffDelayMs: Long): Long {
        val probe = keepaliveProbeIntervalMs(mode)
        if (probe <= 0L) return backoffDelayMs
        if (attempt < PROBE_TAKEOVER_ATTEMPT) return backoffDelayMs
        return maxOf(backoffDelayMs, probe)
    }

    /** 断因分类：revoked / terminal / reconnecting。 */
    fun classifyOfflineDetail(state: String, detail: String, lastRelayErrorCode: String): String {
        if (detail.contains("terminal 4001")) return "revoked"
        if (detail.contains("terminal ")) return "terminal"
        if (lastRelayErrorCode == "unauthenticated" || lastRelayErrorCode == "forbidden" || lastRelayErrorCode == "conflict") {
            return "terminal"
        }
        if (state == "offline") return "terminal"
        return "reconnecting"
    }

    /** 自动重连决策：终态永不；非 off 档限「首次断开起」累计时长；超限停止。 */
    fun shouldAutoReconnectAfterClose(mode: String, offlineClass: String, firstDisconnectAtMs: Long, nowMs: Long): Boolean {
        if (offlineClass == "terminal" || offlineClass == "revoked") return false
        val limit = keepaliveDurationLimitMs(mode)
        if (limit == 0L) return true
        if (firstDisconnectAtMs <= 0L) return true
        return nowMs - firstDisconnectAtMs <= limit
    }

    /** 是否处于档位持续窗口内（首次断开起算）。 */
    fun withinKeepaliveWindow(mode: String, firstDisconnectAtMs: Long, nowMs: Long): Boolean {
        if (mode == MODE_OFF) return false
        val limit = keepaliveDurationLimitMs(mode)
        if (limit == 0L) return false
        if (firstDisconnectAtMs <= 0L) return true
        return nowMs - firstDisconnectAtMs <= limit
    }

    fun ctrlHandshakeOutcome(failures: Int): String =
        if (failures >= CTRL_HANDSHAKE_MAX_FAILURES) "host_offline" else "retry"

    /** 四态判定：green 需 authenticated + 新鲜实证时间戳；host_offline → red；连接中/重连 → yellow；其余 gray。 */
    fun connectionStatusState(connection: String, lastEvidenceAtMs: Long, nowMs: Long): String {
        if (connection == "host_offline") return CONN_STATUS_RED
        if (connection == "authenticated") {
            if (lastEvidenceAtMs > 0L && nowMs - lastEvidenceAtMs <= E2E_EVIDENCE_MAX_AGE_MS) return CONN_STATUS_GREEN
            return CONN_STATUS_YELLOW
        }
        if (connection == "connecting" || connection == "open" || connection == "reconnecting") return CONN_STATUS_YELLOW
        return CONN_STATUS_GRAY
    }

    /** 前台服务门控：仅 weeks / always 档且用户已确认耗电提示时运行。 */
    fun requiresForegroundService(mode: String): Boolean = mode == MODE_WEEKS || mode == MODE_ALWAYS

    fun foregroundServiceEnabled(mode: String, consent: Boolean): Boolean =
        requiresForegroundService(normalizeKeepaliveMode(mode)) && consent

    /** WorkManager 周期探测门控：非 off、在档位窗口内、前台服务未运行、已配对。 */
    fun workerShouldProbe(
        mode: String,
        firstDisconnectAtMs: Long,
        nowMs: Long,
        serviceRunning: Boolean,
        paired: Boolean,
    ): Boolean {
        val m = normalizeKeepaliveMode(mode)
        if (m == MODE_OFF) return false
        if (!paired) return false
        if (serviceRunning) return false
        return withinKeepaliveWindow(m, firstDisconnectAtMs, nowMs)
    }

    /** "上次在线 HH:MM"（本机时区 24h；Harmony 口径：始终 HH:MM，包括 <60s，不使用“刚刚”）。 */
    @Suppress("UNUSED_PARAMETER")
    fun formatLastOnline(atMs: Long, nowMs: Long): String {
        if (atMs <= 0L) return ""
        return SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date(atMs))
    }

    /**
     * 设置“连接保活”卡片“上次在线”文案：仅已配对且 lastEvidenceAtMs>0 时返回
     * “上次在线 HH:MM”（与 Harmony 一致，始终 HH:MM，包括 <60s）；未配对/无证据返回空串（不显示）。
     */
    fun lastOnlineText(paired: Boolean, lastEvidenceAtMs: Long, nowMs: Long): String {
        if (!paired || lastEvidenceAtMs <= 0L) return ""
        val formatted = formatLastOnline(lastEvidenceAtMs, nowMs)
        if (formatted.isEmpty()) return ""
        return UiTexts.KEEPALIVE_LAST_ONLINE_PREFIX + formatted
    }
}
