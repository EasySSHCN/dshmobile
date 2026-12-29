package com.dshmobile.app.model

/**
 * P0 E2E 就绪状态文案 — Android 四语言最小层（2026-12-25）。
 *
 * 口径：
 * - 会话列表正常态只显示 `connGreen`（已连接）+ 传输标签，不含 E2E 字样；E2E 只读就绪状态移到设置「连接保活」卡，
 *   仅在异常（连接 authenticated 但绿色未成立）时在会话列表追加 `e2eNotReady` 警告；
 * - 四语言 zh-Hans / zh-TW / en / ko；locale 解析复用 [SessionOrderCopy.resolveLang]；
 * - 与 Harmony 文案对齐：connGreen 采用 Harmony `connGreen` 去掉 E2E 后缀的等价文案；e2eReady/e2eNotReady 为新增键，
 *   若 Harmony 四表新增同名键需按本表逐字对齐（Android 不跨改 Harmony）。
 */
data class E2eStatusStrings(
    val connGreen: String,
    val e2eReady: String,
    val e2eNotReady: String,
)

object E2eStatusCopy {
    const val LANG_ZH_HANS = "zh-Hans"
    const val LANG_ZH_TW = "zh-TW"
    const val LANG_EN = "en"
    const val LANG_KO = "ko"

    val zhHans: E2eStatusStrings = E2eStatusStrings(
        connGreen = "已连接",
        e2eReady = "端到端加密已就绪",
        e2eNotReady = "端到端加密未就绪",
    )

    val zhTw: E2eStatusStrings = E2eStatusStrings(
        connGreen = "已連線",
        e2eReady = "端到端加密已就緒",
        e2eNotReady = "端到端加密未就緒",
    )

    val en: E2eStatusStrings = E2eStatusStrings(
        connGreen = "Connected",
        e2eReady = "End-to-end encryption ready",
        e2eNotReady = "End-to-end encryption not ready",
    )

    val ko: E2eStatusStrings = E2eStatusStrings(
        connGreen = "연결됨",
        e2eReady = "종단간 암호화 준비됨",
        e2eNotReady = "종단간 암호화 준비 안 됨",
    )

    fun resolveLang(localeTag: String?): String = SessionOrderCopy.resolveLang(localeTag)

    fun forLocale(localeTag: String?): E2eStatusStrings = textsFor(resolveLang(localeTag))

    fun textsFor(lang: String): E2eStatusStrings = when (lang) {
        LANG_ZH_TW -> zhTw
        LANG_EN -> en
        LANG_KO -> ko
        else -> zhHans
    }
}
