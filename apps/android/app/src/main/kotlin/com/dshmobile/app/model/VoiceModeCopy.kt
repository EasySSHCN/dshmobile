package com.dshmobile.app.model

/**
 * 语音发送方式（按住说话 默认 / 按一下说话）— Android 四语言最小文案层（2026-12-24）。
 *
 * 口径：
 * - 只覆盖本轮新增的用户可见文案（设置项标题 / 两项 / tap 录音中按钮标签）；
 * - 四语言取值与 Harmony `UiTexts.ets` 的 zh-Hans / zh-TW / en / ko 四份表逐字一致；
 * - locale 解析复用 [SessionOrderCopy.resolveLang]（与 Harmony resolveUiLang('system', ...) 同口径）；
 * - 空闲按钮「语音/語音/Voice/음성」与 hold 模式录音/取消/转写旧文案仍走既有常量/UiTexts，本层不改动。
 * 纯 Kotlin，无 Android/Compose 依赖，可 JVM 单测。
 */
data class VoiceModeStrings(
    val voiceSendModeTitle: String,
    val voiceSendModeHold: String,
    val voiceSendModeTap: String,
    val voiceTapStopLabel: String,
    /** tap 模式录音面板提示（区别于 hold 的「松开发送，上滑取消」）。 */
    val voiceTapRecordHint: String,
)

object VoiceModeCopy {
    const val LANG_ZH_HANS = "zh-Hans"
    const val LANG_ZH_TW = "zh-TW"
    const val LANG_EN = "en"
    const val LANG_KO = "ko"

    val zhHans: VoiceModeStrings = VoiceModeStrings(
        voiceSendModeTitle = "语音发送方式",
        voiceSendModeHold = "按住说话",
        voiceSendModeTap = "按一下说话",
        voiceTapStopLabel = "再按一下发送",
        voiceTapRecordHint = "再按一下语音按钮停止并发送",
    )

    val zhTw: VoiceModeStrings = VoiceModeStrings(
        voiceSendModeTitle = "語音傳送方式",
        voiceSendModeHold = "按住說話",
        voiceSendModeTap = "按一下說話",
        voiceTapStopLabel = "再按一下傳送",
        voiceTapRecordHint = "再按一下語音按鈕停止並傳送",
    )

    val en: VoiceModeStrings = VoiceModeStrings(
        voiceSendModeTitle = "Voice send mode",
        voiceSendModeHold = "Hold to talk",
        voiceSendModeTap = "Tap to talk",
        voiceTapStopLabel = "Tap to send",
        voiceTapRecordHint = "Tap the voice button again to stop and send",
    )

    val ko: VoiceModeStrings = VoiceModeStrings(
        voiceSendModeTitle = "음성 전송 방식",
        voiceSendModeHold = "누르고 말하기",
        voiceSendModeTap = "한 번 눌러 말하기",
        voiceTapStopLabel = "다시 눌러 보내기",
        voiceTapRecordHint = "음성 버튼을 다시 눌러서 중지하고 보내기",
    )

    /** 系统 locale → 四档语言（复用 SessionOrderCopy.resolveLang 同口径；未命中/空 → zh-Hans）。 */
    fun resolveLang(localeTag: String?): String = SessionOrderCopy.resolveLang(localeTag)

    fun forLocale(localeTag: String?): VoiceModeStrings = textsFor(resolveLang(localeTag))

    fun textsFor(lang: String): VoiceModeStrings = when (lang) {
        LANG_ZH_TW -> zhTw
        LANG_EN -> en
        LANG_KO -> ko
        else -> zhHans
    }
}
