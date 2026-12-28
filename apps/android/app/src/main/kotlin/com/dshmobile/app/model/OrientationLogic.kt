package com.dshmobile.app.model

/**
 * 0.3.0 vc11 锁定竖屏纯逻辑（与 Harmony OrientationLogic.ets 对称）：
 *  - 默认开启（锁竖屏，保持原体验）；
 *  - 关闭后请求 UNSPECIFIED，由系统决定方向（允许旋转）。
 */
object OrientationLogic {
    const val PORTRAIT_LOCK_KEY = "portraitLockEnabled"
    const val PORTRAIT_LOCK_DEFAULT = true
    const val REQUEST_PORTRAIT = "PORTRAIT"
    const val REQUEST_UNSPECIFIED = "UNSPECIFIED"

    fun normalizePortraitLockEnabled(value: Boolean): Boolean = value

    /** 开关值 → 方向请求常量；开启=PORTRAIT，关闭=UNSPECIFIED。 */
    fun orientationRequestFor(lockEnabled: Boolean): String =
        if (normalizePortraitLockEnabled(lockEnabled)) REQUEST_PORTRAIT else REQUEST_UNSPECIFIED
}
