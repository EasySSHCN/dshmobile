package com.dshmobile.core.pairing

/**
 * 配对确认窗口、relay 空闲关闭与 v2 pake_error 文案的纯逻辑
 * （移植 Harmony model/PairingLogic.ets 与 PakeClient.ets pakeErrorUserMessage）。
 *
 * 对齐依据（只读）：
 *  - packages/relay/src/relay.ts：连接（含 pair 通道）无应用帧超过 idleTimeoutMs（默认 120000ms）
 *    即以 ws.close(1001, 'idle timeout') 关闭；配对通道唯一合法应用帧是 pair/e2e，
 *    SAS 等待期间无应用帧。
 *  - app 侧在“pair 连接建立时间”起算安全确认截止 = min(连接建立 + 110s, QR exp)；
 *    110s 比 relay 120s idle 提前 10s；到截止仍未确认则主动关闭连接并提示重新生成二维码；
 *    relay 1001 idle close 在配对阶段同样映射为超时提示。
 */
object PairingLogic {
    const val PAIR_CONFIRM_SAFE_WINDOW_MS = 110_000L
    const val PAIR_IDLE_CLOSE_CODE = 1001
    const val PAIR_TIMEOUT_MESSAGE = "配对超时：请在 2 分钟内确认配对；请重新生成二维码后重试"

    /** 配对确认截止（毫秒）：取“连接建立 + 安全窗口”与“QR exp（秒→毫秒）”中更早者。 */
    fun pairConfirmDeadlineMs(
        connectedAtMs: Long,
        qrExpSec: Long,
        safeWindowMs: Long = PAIR_CONFIRM_SAFE_WINDOW_MS,
    ): Long {
        val window = if (safeWindowMs > 0) safeWindowMs else PAIR_CONFIRM_SAFE_WINDOW_MS
        val windowDeadline = connectedAtMs + window
        if (qrExpSec > 0) {
            val qrDeadline = qrExpSec * 1000L
            return if (qrDeadline < windowDeadline) qrDeadline else windowDeadline
        }
        return windowDeadline
    }

    /** 剩余秒数（向上取整，最小 0）：用于 SAS/等待页倒计时。 */
    fun pairConfirmRemainingSec(deadlineMs: Long, nowMs: Long): Int {
        val diff = deadlineMs - nowMs
        if (diff <= 0) return 0
        return Math.ceil(diff / 1000.0).toInt()
    }

    fun isPairConfirmExpired(deadlineMs: Long, nowMs: Long): Boolean = nowMs >= deadlineMs

    /** 配对阶段 relay 关闭是否属于 idle 超时（close code 1001 或 reason 含 idle timeout）。 */
    fun isPairIdleClose(code: Int, reason: String): Boolean {
        if (code == PAIR_IDLE_CLOSE_CODE) return true
        return reason.lowercase().contains("idle timeout")
    }

    /** SAS/等待页倒计时提示（剩余 0 秒时仍显示 0）。 */
    fun pairCountdownText(remainingSec: Int): String =
        "请在 ${if (remainingSec > 0) remainingSec else 0} 秒内确认配对（超时请重新生成二维码）"

    /** 配对失败区文案：超时/过期/未接入提示直接展示，其它错误保留“配对失败：”前缀。 */
    fun pairFailureDisplay(error: String?): String {
        if (error.isNullOrEmpty()) return "配对失败：请重试"
        if (error.startsWith("配对超时") || error.startsWith("配对已过期") || error.startsWith("当前版本尚未接入")) {
            return error
        }
        return "配对失败：$error"
    }

    /** 线缆 pake_error.reason → 中文可操作提示（与 Harmony PakeClient 逐字一致；不提供弱模式）。 */
    fun pakeErrorUserMessage(reason: String, attemptsRemaining: Int? = null): String = when (reason) {
        "pake_confirm_failed" -> {
            var msg = "8 位口令不正确或配对校验失败，请核对电脑端显示的口令后重试"
            if (attemptsRemaining != null) msg += "（剩余 $attemptsRemaining 次尝试）"
            msg
        }
        "pairing_attempts_exhausted" -> "配对尝试次数已用尽，请在电脑端重新生成配对邀请"
        "pairing_expired" -> "配对邀请已过期，请在电脑端重新生成"
        "pairing_superseded" -> "配对邀请已被新的邀请替代，请重新扫码或粘贴最新邀请"
        "pairing_not_found" -> "配对邀请无效或已失效，请在电脑端重新生成"
        "pairing_used" -> "配对邀请已使用，请在电脑端重新生成"
        "pairing_state" -> "配对状态异常，请取消后重试"
        "suite_unsupported" -> "配对邀请的加密套件不受支持，请升级 APP 或重新生成"
        "schema_invalid" -> "配对消息格式不受支持，请升级 APP 或重新生成"
        "pake_failed" -> "口令配对校验失败，请核对 8 位口令后重试"
        "pake_unavailable" -> "电脑端当前未启用 8 位口令配对，请改用二维码配对"
        else -> "配对失败，请在电脑端重新生成配对邀请"
    }
}
