package com.dshmobile.app.model

import com.dshmobile.core.settings.SettingsContract

/**
 * SettingsSections：需求③「设置页分类规整」方案 B（需求方 2026-12-21 17:16 终裁）Android 对称分组定义。
 *
 * 与 Harmony `model/SettingsSections.ets` 同构（组数/标题/成员/键清单一致）：
 *  - 持久化键零改动（SettingsContract + FastPairingLogic + demoMode + OTA 键冻结登记）；
 *  - 组头为纯静态文案（UiTexts.SECTION_*），不承载交互；
 *  - 判据纪律：静态组头文案与动态结果串（TTS 探测输出等）零交集。
 *
 * 主机单测可直接复算（SettingsSectionsTest）；本文件不依赖 Compose/Android 运行时。
 */
object SettingsSections {
    // ---- 卡片锚点 id（随卡迁移；真机判据复用） ----
    const val CARD_SESSION_DISPLAY = "settingsCardSessionDisplay"
    const val CARD_SESSION_SCOPE = "settingsCardSessionScope"
    const val CARD_HIDDEN_SESSIONS = "settingsCardHiddenSessions"
    const val CARD_VOICE_ENGINE = "settingsCardVoiceEngine"
    const val CARD_ONLINE_SWITCHES = "settingsCardOnlineSwitches"
    const val CARD_READ_ALOUD = "settingsCardReadAloud"
    const val CARD_OTA = "settingsCardOta"
    const val CARD_FAST_PAIRING = "settingsCardFastPairing"
    const val CARD_SERVER_DEVICE = "settingsCardServerDevice"
    const val CARD_PERMISSION_GUIDE = "settingsCardPermissionGuide"
    const val CARD_VERSION_DIAG = "settingsCardVersionDiag"
    /** 0.3.0 vc11：锁定竖屏开关卡（通用组；与 Harmony 同名锚点）。 */
    const val CARD_PORTRAIT_LOCK = "settingsCardPortraitLock"

    /** 五组定义（顺序即 SettingsScreen 渲染顺序；Android 卡数=11，含平台差异卡）。 */
    val sections: List<Section> = listOf(
        Section(UiTexts.SECTION_GENERAL, listOf(CARD_SESSION_DISPLAY, CARD_SESSION_SCOPE, CARD_HIDDEN_SESSIONS, CARD_PORTRAIT_LOCK)),
        Section(UiTexts.SECTION_VOICE, listOf(CARD_VOICE_ENGINE, CARD_ONLINE_SWITCHES, CARD_READ_ALOUD)),
        Section(UiTexts.SECTION_UPDATE, listOf(CARD_OTA)),
        Section(UiTexts.SECTION_CONNECTION, listOf(CARD_FAST_PAIRING, CARD_SERVER_DEVICE)),
        Section(UiTexts.SECTION_ABOUT, listOf(CARD_PERMISSION_GUIDE, CARD_VERSION_DIAG)),
    )

    data class Section(val title: String, val cardIds: List<String>)

    // ---- 持久化键 freeze 清单（与 Harmony frozenPersistenceKeys 对齐；Android 平台差异=+demoMode） ----
    val frozenSettingsKeys: List<String> = listOf(
        SettingsContract.KEY_RELAY_URL,
        SettingsContract.KEY_DEVICE_NAME,
        SettingsContract.KEY_VOICE_MODE,
        SettingsContract.KEY_ONLINE_VOICE_ENABLED,
        SettingsContract.KEY_ONLINE_TTS_ENABLED,
        SettingsContract.KEY_TTS_READ_MODE,
        SettingsContract.KEY_DIAGNOSTIC_LOGGING,
        SettingsContract.KEY_SHOW_ACTIVE_SESSIONS,
        SettingsContract.KEY_SHOW_ARCHIVED_SESSIONS,
        SettingsContract.KEY_WORKSPACE_SCOPE,
        FastPairingLogic.KEY_FAST_PAIRING_AUTO_CONFIRM,
        "demoMode",
    )
    val frozenOtaKeys: List<String> = listOf("otaAutoCheck", "otaWifiOnly", "otaBetaChannel", "otaInstallId", "otaLastCheckAt")
    val frozenOtherKeys: List<String> = listOf(SettingsContract.KEY_HIDDEN_SESSIONS)

    val frozenPersistenceKeys: List<String>
        get() = frozenSettingsKeys + frozenOtaKeys + frozenOtherKeys

    /** 动态结果串（TTS 探测等运行时输出；静态锚点/组头文案不得与之重叠）。 */
    val dynamicResultMarks: List<String> = listOf(
        UiTexts.TTS_PROBE_OK_PREFIX,
        UiTexts.TTS_PROBE_NONE,
        UiTexts.TTS_PROBE_FAILED,
    )

    /** 结构不变量：五组、标题唯一、卡 id 唯一、静态与动态串零交集。 */
    fun invariantsOk(): Boolean {
        if (sections.size != 5) return false
        val titles = sections.map { it.title }
        val cardIds = sections.flatMap { it.cardIds }
        return titles.size == titles.toSet().size
            && cardIds.size == cardIds.toSet().size
            && cardIds.size == 12
            && titles.none { it in dynamicResultMarks }
            && UiTexts.FAST_PAIRING_AUTO_CONFIRM !in dynamicResultMarks
    }
}
