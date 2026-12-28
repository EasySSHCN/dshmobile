package com.dshmobile.app.model

/**
 * 输入框引用/发送上限纯逻辑（2026-12-24 消息选择复制与回复引用）。
 *
 * 语义与 Harmony `model/ComposerLogic.ets` 保持一致；纯 Kotlin，无 Android/Compose 依赖，可 JVM 单测。
 */
object ComposerLogic {
    /**
     * 单条入站消息文本上限（UTF-8 字节）。
     * 来源：协议 LIMITS.MAX_TEXT_BYTES = 32 * 1024（UTF-8 字节；见 Harmony `model/Limits.ets:7` 与协议/网关常量）。
     * 本轮不改协议上限；客户端仅以此判定发送是否放行。
     */
    const val MAX_TEXT_BYTES = 32 * 1024

    /** UTF-8 字节数（与协议 Buffer.byteLength 同口径）。 */
    fun utf8ByteLength(text: String): Int = text.toByteArray(Charsets.UTF_8).size

    /**
     * 引用块：`body` 为空返回空串；去掉尾部多余换行后统一以单个 `\n` 结尾；
     * 保留 `body` 内部换行与其它字符原样。
     */
    fun buildQuote(body: String): String {
        if (body.isEmpty()) return ""
        var end = body.length
        while (end > 0 && body[end - 1] == '\n') end--
        return body.substring(0, end) + "\n"
    }

    /**
     * 把引用块追加到既有草稿后：`existing` 为空 → 仅引用块；
     * 否则 `existing + (existing.endsWith('\n') ? "" : "\n") + buildQuote(body)`，绝不删改 `existing`。
     */
    fun appendQuote(existing: String, body: String): String {
        val quote = buildQuote(body)
        if (existing.isEmpty()) return quote
        return existing + (if (existing.endsWith('\n')) "" else "\n") + quote
    }

    /** 实际发送文本（沿用现有发送链路发送 `text.trim()`）的 UTF-8 字节数。 */
    fun textBytesTrimmed(text: String): Int = utf8ByteLength(text.trim())

    /** 是否可发送：`text.trim()` 的 UTF-8 字节数 ≤ [MAX_TEXT_BYTES]。 */
    fun canSendText(text: String): Boolean = textBytesTrimmed(text) <= MAX_TEXT_BYTES
}
