package com.dshmobile.app.model

/**
 * P0 重连态文案（四语言最小层，与 Harmony UiTexts 对齐；locale 解析复用 SessionOrderCopy.resolveLang）。
 * connecting 精确口径：zh-Hans「正在连接电脑端」（无省略号）；点击“重新连接”进入连接中态后页面居中显示。
 */
data class ReconnectStrings(
    val connecting: String,
    val offline: String,
)

object ReconnectCopy {
    const val LANG_ZH_HANS = "zh-Hans"
    const val LANG_ZH_TW = "zh-TW"
    const val LANG_EN = "en"
    const val LANG_KO = "ko"

    val zhHans: ReconnectStrings = ReconnectStrings(
        connecting = "正在连接电脑端",
        offline = "电脑端离线",
    )

    val zhTw: ReconnectStrings = ReconnectStrings(
        connecting = "正在連線電腦端",
        offline = "電腦端離線",
    )

    val en: ReconnectStrings = ReconnectStrings(
        connecting = "Connecting to computer",
        offline = "Computer offline",
    )

    val ko: ReconnectStrings = ReconnectStrings(
        connecting = "컴퓨터에 연결 중",
        offline = "컴퓨터 오프라인",
    )

    fun resolveLang(localeTag: String?): String = SessionOrderCopy.resolveLang(localeTag)

    fun forLocale(localeTag: String?): ReconnectStrings = textsFor(resolveLang(localeTag))

    fun textsFor(lang: String): ReconnectStrings = when (lang) {
        LANG_ZH_TW -> zhTw
        LANG_EN -> en
        LANG_KO -> ko
        else -> zhHans
    }
}
