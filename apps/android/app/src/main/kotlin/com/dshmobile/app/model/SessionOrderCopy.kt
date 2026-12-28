package com.dshmobile.app.model

/**
 * 会话列表拖拽排序/左滑置顶 — Android 四语言最小文案层（2026-12-24，四语言补齐第二批）。
 *
 * 口径：
 * - 覆盖本轮新增的全部用户可见文案（置顶/取消置顶按钮、置顶组头、拖拽提示、置顶/取消置顶 toast、拖动中、置顶组头计数）；
 * - 四语言取值与 Harmony `UiTexts.ets` 的 zh-Hans / zh-TW / en / ko 四份表逐字一致；
 * - Android 暂无 UI 语言设置（整端 Android i18n 仍是既有残留项），因此按系统 locale 解析：
 *   `resolveLang(localeTag)` 与 Harmony `resolveUiLang('system', ...)` 的 `resolveSystemLang` 同口径：
 *   trim + 小写 + `_`→`-`；zh 且含 hant / -tw / -hk / -mo → zh-TW；其余 zh → zh-Hans；ja → zh-Hans；
 *   ko → ko；en → en；其它/空 → zh-Hans。
 * 纯 Kotlin，无 Android/Compose 依赖，可 JVM 单测。
 */
data class SessionOrderStrings(
    val appPin: String,
    val appUnpin: String,
    val pinnedSection: String,
    val sessionDragHint: String,
    val sessionPinnedToast: String,
    val sessionUnpinnedToast: String,
    val sessionDragging: String,
    /** 计数模板，`{n}` 占位（置顶组头「置顶 N 条」）。 */
    val countItems: String,
) {
    /** 计数文案：替换 `{n}`（zh-Hans `{n} 条` / zh-TW `{n} 條` / en `{n}` / ko `{n}개`）。 */
    fun countLabel(n: Int): String = countItems.replace("{n}", n.toString())
}

object SessionOrderCopy {
    const val LANG_ZH_HANS = "zh-Hans"
    const val LANG_ZH_TW = "zh-TW"
    const val LANG_EN = "en"
    const val LANG_KO = "ko"

    val zhHans: SessionOrderStrings = SessionOrderStrings(
        appPin = "置顶",
        appUnpin = "取消置顶",
        pinnedSection = "置顶",
        sessionDragHint = "长按会话拖动排序；左滑可置顶",
        sessionPinnedToast = "已置顶",
        sessionUnpinnedToast = "已取消置顶",
        sessionDragging = "拖动中",
        countItems = "{n} 条",
    )

    val zhTw: SessionOrderStrings = SessionOrderStrings(
        appPin = "置頂",
        appUnpin = "取消置頂",
        pinnedSection = "置頂",
        sessionDragHint = "長按會話拖曳排序；左滑可置頂",
        sessionPinnedToast = "已置頂",
        sessionUnpinnedToast = "已取消置頂",
        sessionDragging = "拖曳中",
        countItems = "{n} 條",
    )

    val en: SessionOrderStrings = SessionOrderStrings(
        appPin = "Pin",
        appUnpin = "Unpin",
        pinnedSection = "Pinned",
        sessionDragHint = "Long-press a session to drag and reorder; swipe left to pin",
        sessionPinnedToast = "Pinned",
        sessionUnpinnedToast = "Unpinned",
        sessionDragging = "Dragging",
        countItems = "{n}",
    )

    val ko: SessionOrderStrings = SessionOrderStrings(
        appPin = "고정",
        appUnpin = "고정 해제",
        pinnedSection = "고정됨",
        sessionDragHint = "세션을 길게 눌러 끌어서 정렬하고, 왼쪽으로 밀어 고정하세요",
        sessionPinnedToast = "고정됨",
        sessionUnpinnedToast = "고정 해제됨",
        sessionDragging = "끄는 중",
        countItems = "{n}개",
    )

    /** 系统 locale → 四档语言（与 Harmony resolveUiLang('system', ...) 同口径；未命中/空 → zh-Hans）。 */
    fun resolveLang(localeTag: String?): String {
        val l = localeTag?.trim()?.lowercase()?.replace('_', '-') ?: ""
        if (l.startsWith("zh")) {
            if (l.contains("hant") || l.contains("-tw") || l.contains("-hk") || l.contains("-mo")) {
                return LANG_ZH_TW
            }
            return LANG_ZH_HANS
        }
        if (l.startsWith("ja")) return LANG_ZH_HANS
        if (l.startsWith("ko")) return LANG_KO
        if (l.startsWith("en")) return LANG_EN
        return LANG_ZH_HANS
    }

    fun forLocale(localeTag: String?): SessionOrderStrings = textsFor(resolveLang(localeTag))

    fun textsFor(lang: String): SessionOrderStrings = when (lang) {
        LANG_ZH_TW -> zhTw
        LANG_EN -> en
        LANG_KO -> ko
        else -> zhHans
    }
}
