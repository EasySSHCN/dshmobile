package com.dshmobile.app.ota

/**
 * 0.3.0 OTA 自动安装纯逻辑（JVM 可测）：
 *  - installMode 归一化：仅 confirm/auto 合法，其余（含 auto_silent/损坏/缺省）一律 confirm（保守）；
 *  - auto 档自动检查发现新版 → 自动进入下载（手动检查仍弹窗询问）；
 *  - 安装后自动重开仅 auto 档 + 版本回核成功 + 同一 versionCode 只拉起一次（防循环）；
 *  - 安装后版本回核成功（currentVersionCode >= 待安装目标）即清待安装标记。
 */
object OtaInstallLogic {
    fun normalizeInstallMode(value: String?): String =
        if (value != null && value in OtaConstants.INSTALL_MODES) value else OtaConstants.DEFAULT_INSTALL_MODE

    /** 自动检查（manual=false）发现新版时，仅 auto 档自动进入下载；confirm 档保持弹窗询问。 */
    fun shouldAutoDownload(installMode: String, manualCheck: Boolean): Boolean =
        normalizeInstallMode(installMode) == "auto" && !manualCheck

    /** auto 档安装器调用成功后写待安装标记（目标 versionCode）。 */
    fun shouldMarkPendingInstall(installMode: String, targetVersionCode: Long): Boolean =
        normalizeInstallMode(installMode) == "auto" && targetVersionCode > 0L

    /** 安装后版本回核：当前版本码达到待安装目标 → 回核成功，清待安装标记。 */
    fun installVerified(pendingVersionCode: Long, currentVersionCode: Long): Boolean =
        pendingVersionCode > 0L && currentVersionCode >= pendingVersionCode

    /** 自动重开仅 auto 档、已安装、版本码有效且同一 versionCode 未重开过。 */
    fun shouldAutoRelaunch(installMode: String, installed: Boolean, currentVersionCode: Long, relaunchGuardVersionCode: Long): Boolean =
        installed && normalizeInstallMode(installMode) == "auto" && currentVersionCode > 0L &&
            currentVersionCode != relaunchGuardVersionCode
}
