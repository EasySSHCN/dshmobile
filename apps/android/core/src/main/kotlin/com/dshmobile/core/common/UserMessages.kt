package com.dshmobile.core.common

/**
 * 用户可读中文提示（移植 Harmony common/Errors.ets，逐字一致；不回显正文/内部堆栈）。
 * 未知错误码 → `操作失败（<code>）`。
 */
object UserMessages {
    val WIRE_ERROR_CODES = listOf(
        "invalid_argument", "unauthenticated", "forbidden", "not_found", "conflict", "too_large",
        "rate_limited", "peer_offline", "timeout", "input-required", "voice_unavailable",
        "gateway_restarted", "internal", "version_unsupported",
    )

    val WIRE_ERROR_MESSAGES = listOf(
        "The request is invalid.", "Authentication failed.", "The action is not allowed.",
        "The resource was not found.", "The request conflicts with existing state.", "The payload is too large.",
        "Too many requests.", "The peer is offline.", "The request timed out.",
        "The session requires attention on the computer.", "Voice transcription is unavailable on the computer.",
        "The gateway restarted.", "Internal error.", "Unsupported protocol version.",
    )

    val WIRE_ERROR_RETRYABLE = listOf(
        false, false, false, false, false, false, true, true, true, false, false, true, true, false,
    )

    fun isWireErrorCode(code: String): Boolean = code in WIRE_ERROR_CODES

    fun wireErrorMessage(code: String): String {
        val i = WIRE_ERROR_CODES.indexOf(code)
        return if (i >= 0) WIRE_ERROR_MESSAGES[i] else WIRE_ERROR_MESSAGES[12]
    }

    fun wireErrorRetryable(code: String): Boolean {
        val i = WIRE_ERROR_CODES.indexOf(code)
        return if (i >= 0) WIRE_ERROR_RETRYABLE[i] else false
    }

    fun userMessageFor(code: String): String = when (code) {
        "invalid_argument" -> "请求参数不合法"
        "unauthenticated", "forbidden" -> "设备认证失败，请重新配对"
        "not_found" -> "会话不存在或已被隐藏"
        "conflict" -> "会话忙碌或请求冲突，请稍后重试"
        "too_large" -> "内容超过大小限制"
        "rate_limited" -> "请求过于频繁，请稍后再试"
        "peer_offline" -> "电脑端离线"
        "timeout" -> "请求超时"
        "input-required" -> "需回电脑处理"
        "voice_unavailable" -> "电脑端语音转写不可用"
        "gateway_restarted" -> "网关已重启，请重试"
        "version_unsupported" -> "协议版本不兼容"
        "suite_unsupported" -> "加密套件不兼容"
        "host_fingerprint_mismatch" -> "电脑指纹不匹配，已中止配对"
        "pairing_expired" -> "配对已过期，请在电脑端重新生成"
        "pairing_bad_proof", "pairing_payload_invalid" -> "配对校验失败，请重试"
        "pairing_attempts_exhausted" -> "配对尝试次数已用尽，请重新生成"
        "pairing_used" -> "配对码已使用，请重新生成"
        "seq_replayed" -> "检测到重放帧，连接已中断"
        "aead_auth_failed" -> "消息认证失败"
        "rekey_required" -> "会话密钥需重新协商"
        else -> "操作失败（$code）"
    }
}
