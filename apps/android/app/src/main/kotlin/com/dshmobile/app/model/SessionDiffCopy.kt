package com.dshmobile.app.model

/**
 * 0.3.3 设置页「会话列表局部刷新」开关 — Android 四语言最小文案层（纯 Kotlin，可 JVM 单测）。
 *
 * 口径：
 * - 仅覆盖本轮新增的设置页开关标题/说明（含默认关闭与回退语义）；说明文字明确「仅本机、不改电脑端与协议」；
 * - 四语言 zh-Hans / zh-TW / en / ko；locale 解析复用 [SessionOrderCopy.resolveLang]（与 Harmony resolveUiLang('system', ...) 同口径）；
 * - Android 暂无 UI 语言设置，按系统 locale 解析；后续若 Harmony 四语言表新增同名键，可在此逐字对齐。
 */
data class SessionDiffStrings(
    val sessionListDiffTitle: String,
    val sessionListDiffDesc: String,
)

object SessionDiffCopy {
    const val LANG_ZH_HANS = "zh-Hans"
    const val LANG_ZH_TW = "zh-TW"
    const val LANG_EN = "en"
    const val LANG_KO = "ko"

    val zhHans: SessionDiffStrings = SessionDiffStrings(
        sessionListDiffTitle = "会话列表局部刷新（实验）",
        sessionListDiffDesc = "默认关闭；开启后仅更新有变化的会话卡片，关闭即回退整表刷新（仅本机，不改电脑端与协议）",
    )

    val zhTw: SessionDiffStrings = SessionDiffStrings(
        sessionListDiffTitle = "會話列表局部刷新（實驗）",
        sessionListDiffDesc = "預設關閉；開啟後僅更新有變化的會話卡片，關閉即回退整表刷新（僅本機，不改電腦端與協定）",
    )

    val en: SessionDiffStrings = SessionDiffStrings(
        sessionListDiffTitle = "Incremental session list refresh (experimental)",
        sessionListDiffDesc = "Off by default; when on, only changed session cards update. Turn off to fall back to full-list refresh (local only; no PC or protocol change).",
    )

    val ko: SessionDiffStrings = SessionDiffStrings(
        sessionListDiffTitle = "세션 목록 부분 새로고침(실험)",
        sessionListDiffDesc = "기본 꺼짐; 켜면 변경된 세션 카드만 업데이트합니다. 끄면 전체 목록 새로고침으로 되돌아갑니다(로컬 전용, PC/프로토콜 변경 없음).",
    )

    fun resolveLang(localeTag: String?): String = SessionOrderCopy.resolveLang(localeTag)

    fun forLocale(localeTag: String?): SessionDiffStrings = textsFor(resolveLang(localeTag))

    fun textsFor(lang: String): SessionDiffStrings = when (lang) {
        LANG_ZH_TW -> zhTw
        LANG_EN -> en
        LANG_KO -> ko
        else -> zhHans
    }
}
