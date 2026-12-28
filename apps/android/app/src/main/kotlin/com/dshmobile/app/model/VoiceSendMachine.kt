package com.dshmobile.app.model

/**
 * 语音发送改版纯逻辑（逐字移植 Harmony 0.2.1 model/VoiceSendLogic.ets）：
 * 按住说话 → 松开自动转写 → 非空文本自动发送；无停止/编辑/确认/二次点击；60s 上限同一流程。
 */
object VoiceSend {
    const val PHASE_IDLE = "idle"
    const val PHASE_RECORDING = "recording"
    const val PHASE_TRANSCRIBING = "transcribing"
    const val CANCEL_DISTANCE_DP = 60.0

    // 语音发送方式：hold 按住说话（默认）/ tap 按一下说话（2026-12-24）
    const val MODE_HOLD = "hold"
    const val MODE_TAP = "tap"

    // 空闲态按钮可见文案「语音」；无障碍语义仍为「按住说话」（见 SessionDetailScreen 语音 Box）
    const val BUTTON_IDLE_TEXT = "语音"
    const val BUTTON_RECORDING_TEXT = "松开发送"
    const val BUTTON_CANCEL_TEXT = "松开取消"
    const val BUTTON_TRANSCRIBING_TEXT = "转写中…"
    // tap 模式录音中按钮可见文案（四语言层另见 VoiceModeCopy.voiceTapStopLabel）
    const val BUTTON_TAP_RECORDING_TEXT = "再按一下发送"

    const val RECORD_HINT_TEXT = "松开发送，上滑取消"
    const val CANCEL_HINT_TEXT = "松开取消"
    const val TRANSCRIBING_TEXT = "转写中…"
    const val TRANSCRIBING_DETAIL_TEXT = "转写中…（音频经 E2E 发送到电脑端本机 SenseVoice，不保存到本机）"
    const val AUTO_SEND_HINT_TEXT = "转写后自动发送；需编辑可改发文字"
    const val RECORD_PERMISSION_NOTE_TEXT =
        "权限说明：仅用于录制语音转写音频；音频经端到端加密发送到你的电脑端转写，不保存到相册/本地文件。"

    const val EMPTY_RESULT_TEXT = "未识别到语音内容，请重试"
    const val PERMISSION_DENIED_TEXT = "未授予麦克风，语音入口不可用；文字/图片仍可使用"
    const val START_FAILED_TEXT = "录音启动失败（设备/权限限制）"
    const val EMPTY_CAPTURE_TEXT = "未采集到音频数据（麦克风未返回数据），请重试"
    const val TOO_SHORT_TEXT = "按住时间过短，请长按说话后松开"
    const val CANCELLED_TEXT = "已取消录音"
    const val TRANSCRIBE_OFFLINE_TEXT = "电脑端离线或尚未配对，无法转写；请重连/配对后重试"
    const val TRANSCRIBE_TIMEOUT_TEXT = "转写超时，请重试；也可改用文字输入"
    const val TRANSCRIBE_UNAVAILABLE_TEXT = "电脑端语音转写不可用，请重试或改用文字输入"
    const val TRANSCRIBE_FAILED_TEXT = "转写失败，请重试；也可改用文字输入"
    const val BLOCKED_READONLY_TEXT = "已归档会话仅可查看历史，请在电脑端取消归档后再发送"
    const val BLOCKED_UNAVAILABLE_TEXT = "当前会话不可发送语音"

    const val MAX_RECORD_MS = 60_000L
    const val SAMPLE_RATE = 16_000
    const val MAX_PCM_BYTES = 1_920_000

    fun voiceCancelArmed(dy: Double): Boolean = dy.isFinite() && dy <= -CANCEL_DISTANCE_DP

    /** 语音发送方式归一化：仅 "tap" 为按一下说话，其余（null/空/未知/损坏）一律回落 "hold"。 */
    fun normalizeVoiceSendMode(raw: String?): String = if (raw == MODE_TAP) MODE_TAP else MODE_HOLD

    /** tap 模式单次点击动作：idle→start；recording→stop（停止并走既有转写→自动发送）；其它/转写中→ignore。 */
    fun tapVoiceAction(phase: String): String = when (phase) {
        PHASE_IDLE -> "start"
        PHASE_RECORDING -> "stop"
        else -> "ignore"
    }

    fun voiceButtonLabel(phase: String, cancelArmed: Boolean): String = when (phase) {
        PHASE_RECORDING -> if (cancelArmed) BUTTON_CANCEL_TEXT else BUTTON_RECORDING_TEXT
        PHASE_TRANSCRIBING -> BUTTON_TRANSCRIBING_TEXT
        else -> BUTTON_IDLE_TEXT
    }

    /**
     * 按模式取语音按钮可见文案：
     *  - tap：idle=语音 / recording=再按一下发送（不区分 cancelArmed；tap 模式不武装取消）/ transcribing=转写中…；
     *  - hold（及未知模式）：沿用原 [voiceButtonLabel]（松开取消/松开发送/转写中…）。
     * 可选 [tapStopLabel] 供四语言层注入本地化 tap 录音中文案，默认中文常量。
     */
    fun voiceButtonLabelForMode(
        phase: String,
        cancelArmed: Boolean,
        mode: String,
        tapStopLabel: String = BUTTON_TAP_RECORDING_TEXT,
    ): String {
        if (normalizeVoiceSendMode(mode) != MODE_TAP) return voiceButtonLabel(phase, cancelArmed)
        return when (phase) {
            PHASE_RECORDING -> tapStopLabel
            PHASE_TRANSCRIBING -> BUTTON_TRANSCRIBING_TEXT
            else -> BUTTON_IDLE_TEXT
        }
    }

    fun voiceRecordHint(cancelArmed: Boolean): String = if (cancelArmed) CANCEL_HINT_TEXT else RECORD_HINT_TEXT

    /** 录音计时显示：“mm:ss / 01:00”（封顶 60s）。 */
    fun voiceProgressLabel(elapsedMs: Long): String {
        var ms = if (elapsedMs > 0) elapsedMs else 0L
        if (ms > MAX_RECORD_MS) ms = MAX_RECORD_MS
        val total = ms / 1000L
        val s = total % 60
        val m = total / 60
        return "%02d:%02d / 01:00".format(m, s)
    }

    fun voicePressGate(usable: Boolean, archived: Boolean, phase: String): String = when {
        archived -> "blocked-archived"
        !usable -> "blocked-unusable"
        phase != PHASE_IDLE -> "blocked-busy"
        else -> "start"
    }

    fun voicePressBlockedMessage(gate: String): String = when (gate) {
        "blocked-archived" -> BLOCKED_READONLY_TEXT
        "blocked-unusable" -> BLOCKED_UNAVAILABLE_TEXT
        else -> ""
    }

    fun voiceTranscribeErrorText(code: String): String = when (code) {
        "peer_offline" -> TRANSCRIBE_OFFLINE_TEXT
        "timeout" -> TRANSCRIBE_TIMEOUT_TEXT
        "voice_unavailable" -> TRANSCRIBE_UNAVAILABLE_TEXT
        "unauthenticated", "forbidden" -> "设备认证失败，请重新配对"
        "rate_limited" -> "请求过于频繁，请稍后再试"
        "gateway_restarted" -> "网关已重启，请重试"
        "internal", "" -> TRANSCRIBE_FAILED_TEXT
        else -> "操作失败（$code），请重试；也可改用文字输入"
    }
}

/**
 * 语音发送状态机（纯逻辑）：
 *  - pressStart() 仅 idle 成功；
 *  - release()/autoStop() 仅 recording 成功（另一路径已进入 transcribing 时返回 "none"，用于松手去重）；
 *  - transcribeSucceeded/transcribeFailed 必须携带进入转写时的 token；不匹配返回 "ignore"/当前反馈。
 */
class VoiceSendMachine {
    private var phase: String = VoiceSend.PHASE_IDLE
    private var cancelArmed: Boolean = false
    private var feedback: String = ""
    private var feedbackKind: String = "none"
    private var transcribeToken: Long = 0

    fun current(): String = phase
    fun isRecording(): Boolean = phase == VoiceSend.PHASE_RECORDING
    fun isTranscribing(): Boolean = phase == VoiceSend.PHASE_TRANSCRIBING
    fun isCancelArmed(): Boolean = cancelArmed
    fun feedbackText(): String = feedback
    fun feedbackKindText(): String = feedbackKind
    fun activeToken(): Long = transcribeToken

    @Synchronized
    fun pressStart(): Boolean {
        if (phase != VoiceSend.PHASE_IDLE) return false
        phase = VoiceSend.PHASE_RECORDING
        cancelArmed = false
        feedback = ""
        feedbackKind = "none"
        return true
    }

    @Synchronized
    fun move(dy: Double): Boolean {
        if (phase != VoiceSend.PHASE_RECORDING) return false
        cancelArmed = VoiceSend.voiceCancelArmed(dy)
        return cancelArmed
    }

    @Synchronized
    fun release(): String {
        if (phase != VoiceSend.PHASE_RECORDING) return "none"
        if (cancelArmed) {
            phase = VoiceSend.PHASE_IDLE
            cancelArmed = false
            feedback = VoiceSend.CANCELLED_TEXT
            feedbackKind = "info"
            return "cancel"
        }
        phase = VoiceSend.PHASE_TRANSCRIBING
        cancelArmed = false
        transcribeToken++
        return "transcribe"
    }

    @Synchronized
    fun autoStop(): String {
        if (phase != VoiceSend.PHASE_RECORDING) return "none"
        if (cancelArmed) {
            phase = VoiceSend.PHASE_IDLE
            cancelArmed = false
            feedback = VoiceSend.CANCELLED_TEXT
            feedbackKind = "info"
            return "cancel"
        }
        phase = VoiceSend.PHASE_TRANSCRIBING
        transcribeToken++
        return "transcribe"
    }

    @Synchronized
    fun permissionDenied(): String {
        if (phase == VoiceSend.PHASE_IDLE) return feedback
        if (phase == VoiceSend.PHASE_TRANSCRIBING) transcribeToken++
        phase = VoiceSend.PHASE_IDLE
        cancelArmed = false
        feedback = VoiceSend.PERMISSION_DENIED_TEXT
        feedbackKind = "error"
        return feedback
    }

    @Synchronized
    fun recorderFailed(message: String): String {
        if (phase == VoiceSend.PHASE_IDLE) return feedback
        phase = VoiceSend.PHASE_IDLE
        cancelArmed = false
        feedback = if (message.isNotEmpty()) message else VoiceSend.EMPTY_CAPTURE_TEXT
        feedbackKind = "error"
        return feedback
    }

    @Synchronized
    fun transcribeSucceeded(text: String, token: Long): String {
        if (phase != VoiceSend.PHASE_TRANSCRIBING || token != transcribeToken) return "ignore"
        phase = VoiceSend.PHASE_IDLE
        cancelArmed = false
        if (text.trim().isEmpty()) {
            feedback = VoiceSend.EMPTY_RESULT_TEXT
            feedbackKind = "error"
            return "empty"
        }
        feedback = ""
        feedbackKind = "none"
        return "send"
    }

    @Synchronized
    fun transcribeFailed(code: String, token: Long): String {
        if (phase != VoiceSend.PHASE_TRANSCRIBING || token != transcribeToken) return feedback
        phase = VoiceSend.PHASE_IDLE
        cancelArmed = false
        feedback = VoiceSend.voiceTranscribeErrorText(code)
        feedbackKind = "error"
        return feedback
    }

    @Synchronized
    fun tooShort(): String {
        if (phase == VoiceSend.PHASE_IDLE) return feedback
        phase = VoiceSend.PHASE_IDLE
        cancelArmed = false
        feedback = VoiceSend.TOO_SHORT_TEXT
        feedbackKind = "error"
        return feedback
    }

    @Synchronized
    fun cancel() {
        phase = VoiceSend.PHASE_IDLE
        cancelArmed = false
        transcribeToken++
        feedback = ""
        feedbackKind = "none"
    }

    @Synchronized
    fun cancelByGesture() {
        phase = VoiceSend.PHASE_IDLE
        cancelArmed = false
        transcribeToken++
        feedback = VoiceSend.CANCELLED_TEXT
        feedbackKind = "info"
    }
}
