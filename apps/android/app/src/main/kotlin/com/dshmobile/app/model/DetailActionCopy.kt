package com.dshmobile.app.model

/**
 * 会话详情页消息操作（回复/引用/输入上限）— Android 四语言最小文案层（2026-12-24）。
 *
 * 口径：
 * - 覆盖本轮新增的用户可见文案（回复按钮、超限提示、引用成功/追加/截断提示）；
 * - 四语言取值与设计记录 §2.7 表（Harmony `UiTexts.ets` 四表）逐字一致；
 * - Android 暂无 UI 语言设置（整端 Android 四语言为既有残留），按系统 locale 解析，
 *   `resolveLang` 与 [SessionOrderCopy.resolveLang] 同口径：
 *   zh 且含 hant / -tw / -hk / -mo → zh-TW；其余 zh → zh-Hans；ja → zh-Hans；
 *   ko → ko；en → en；其它/空 → zh-Hans。
 * 纯 Kotlin，无 Android/Compose 依赖，可 JVM 单测。
 */
data class DetailActionStrings(
    val msgReply: String,
    val composerTooLong: String,
    val quoteDoneHint: String,
    val quoteAppendedHint: String,
    val quoteTruncatedHint: String,
    /** 草稿单条 >256 KiB 被截断时提示（设计 §7）。 */
    val draftTooLongHint: String,
)

object DetailActionCopy {
    const val LANG_ZH_HANS = "zh-Hans"
    const val LANG_ZH_TW = "zh-TW"
    const val LANG_EN = "en"
    const val LANG_KO = "ko"

    val zhHans: DetailActionStrings = DetailActionStrings(
        msgReply = "回复",
        composerTooLong = "内容超过 32 KiB 上限，请删减后再发送",
        quoteDoneHint = "已引用到输入框",
        quoteAppendedHint = "已追加引用（保留原有草稿）",
        quoteTruncatedHint = "该消息已截断，仅引用当前可用正文",
        draftTooLongHint = "草稿过长，仅保存前 256 KiB",
    )

    val zhTw: DetailActionStrings = DetailActionStrings(
        msgReply = "回覆",
        composerTooLong = "內容超過 32 KiB 上限，請刪減後再傳送",
        quoteDoneHint = "已引用至輸入框",
        quoteAppendedHint = "已附加引用（保留原有草稿）",
        quoteTruncatedHint = "該訊息已截斷，僅引用目前可用正文",
        draftTooLongHint = "草稿過長，僅儲存前 256 KiB",
    )

    val en: DetailActionStrings = DetailActionStrings(
        msgReply = "Reply",
        composerTooLong = "Content exceeds the 32 KiB limit; shorten it before sending",
        quoteDoneHint = "Quoted into the composer",
        quoteAppendedHint = "Quote appended (existing draft kept)",
        quoteTruncatedHint = "This message is truncated; only the available text is quoted",
        draftTooLongHint = "Draft too long; only the first 256 KiB is saved",
    )

    val ko: DetailActionStrings = DetailActionStrings(
        msgReply = "답장",
        composerTooLong = "내용이 32 KiB 제한을 초과했습니다. 줄인 후 보내세요",
        quoteDoneHint = "입력창에 인용했습니다",
        quoteAppendedHint = "인용을 추가했습니다(기존 초안 유지)",
        quoteTruncatedHint = "이 메시지는 잘려 있어 현재 제공된 본문만 인용합니다",
        draftTooLongHint = "초안이 너무 길어 처음 256 KiB만 저장됩니다",
    )

    /** 系统 locale → 四档语言（与 [SessionOrderCopy.resolveLang] 同口径；未命中/空 → zh-Hans）。 */
    fun resolveLang(localeTag: String?): String = SessionOrderCopy.resolveLang(localeTag)

    fun forLocale(localeTag: String?): DetailActionStrings = textsFor(resolveLang(localeTag))

    fun textsFor(lang: String): DetailActionStrings = when (lang) {
        LANG_ZH_TW -> zhTw
        LANG_EN -> en
        LANG_KO -> ko
        else -> zhHans
    }
}
