package com.dshmobile.app.model

/** 置顶联动最小四语言文案。 */
data class PinSyncStrings(
    val pinArchived: String,
    val pinFailed: String,
    val unpinFailed: String,
    val pinLocalOnlyHint: String,
)

object PinSyncCopy {
    val zhHans: PinSyncStrings = PinSyncStrings(
        pinArchived = "该会话已归档，无法置顶",
        pinFailed = "置顶失败，请稍后重试",
        unpinFailed = "取消置顶失败，请稍后重试",
        pinLocalOnlyHint = "电脑端版本较旧，置顶仅在本机生效",
    )

    val zhTw: PinSyncStrings = PinSyncStrings(
        pinArchived = "該會話已封存，無法置頂",
        pinFailed = "置頂失敗，請稍後重試",
        unpinFailed = "取消置頂失敗，請稍後重試",
        pinLocalOnlyHint = "電腦端版本較舊，置頂僅在本機生效",
    )

    val en: PinSyncStrings = PinSyncStrings(
        pinArchived = "Archived sessions can't be pinned",
        pinFailed = "Failed to pin; try again later",
        unpinFailed = "Failed to unpin; try again later",
        pinLocalOnlyHint = "PC version is older; pins apply to this device only",
    )

    val ko: PinSyncStrings = PinSyncStrings(
        pinArchived = "보관된 세션은 고정할 수 없습니다",
        pinFailed = "고정하지 못했습니다. 나중에 다시 시도하세요",
        unpinFailed = "고정을 해제하지 못했습니다. 나중에 다시 시도하세요",
        pinLocalOnlyHint = "PC 버전이 오래되어 고정이 이 기기에만 적용됩니다",
    )

    fun forLocale(localeTag: String?): PinSyncStrings = forLang(SessionOrderCopy.resolveLang(localeTag))

    fun forLang(lang: String): PinSyncStrings = when (lang) {
        SessionOrderCopy.LANG_ZH_TW -> zhTw
        SessionOrderCopy.LANG_EN -> en
        SessionOrderCopy.LANG_KO -> ko
        else -> zhHans
    }
}
