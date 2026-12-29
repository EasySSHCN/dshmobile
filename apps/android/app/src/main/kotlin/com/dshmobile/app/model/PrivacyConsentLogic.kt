package com.dshmobile.app.model

/**
 * 首启隐私政策同意门（0.4.0 LEAD 裁定②）：首次启动展示隐私政策摘要弹窗，
 * 「同意并继续」写入标记（DataStore 键 privacyPolicyAccepted）后不再弹；「不同意退出」结束应用。
 * 纯逻辑层：不依赖 Android Context，主机单测直接复算；URL 常量 dshplug.cn/privacy.html。
 */
object PrivacyConsentLogic {
    /** DataStore 布尔键（与 Harmony Preferences 键同名，双端口径一致）。 */
    const val KEY_PRIVACY_POLICY_ACCEPTED = "privacyPolicyAccepted"

    /** 隐私政策全文 URL（官方站点）。 */
    const val PRIVACY_POLICY_URL = "https://dshplug.cn/privacy.html"

    /** 默认未同意（首次启动弹出）。 */
    const val PRIVACY_ACCEPTED_DEFAULT = false

    /** 归一化：仅显式 true 视为已同意，其余（缺省/损坏）回落未同意。 */
    fun normalizeAccepted(value: Boolean?): Boolean = value == true

    /** 是否展示首启弹窗：未同意即展示（同意后不再弹）。 */
    fun shouldShowDialog(accepted: Boolean?): Boolean = !normalizeAccepted(accepted)
}
