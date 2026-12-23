package com.dshmobile.app.ota

/** OTA 非敏感设置（DataStore 键：otaAutoCheck / otaWifiOnly / otaBetaChannel / otaLastCheckAt / otaInstallId）。 */
data class OtaPrefs(
    val autoCheck: String = OtaConstants.DEFAULT_AUTO_CHECK,
    val wifiOnly: Boolean = OtaConstants.DEFAULT_WIFI_ONLY,
    val betaChannel: Boolean = OtaConstants.DEFAULT_BETA_CHANNEL,
    val lastCheckAtMs: Long = 0L,
    val installId: String = "",
    /** 0.3.0：安装模式 confirm（默认）/ auto；auto_silent 不在实现范围。 */
    val installMode: String = OtaConstants.DEFAULT_INSTALL_MODE,
    /** 待安装标记（auto 档调起安装器时写入目标 versionCode；安装后版本回核成功即清 0）。 */
    val pendingInstallVersionCode: Long = 0L,
    /** 安装后自动重开的一次性防循环标记（已重开过的 versionCode）。 */
    val relaunchGuardVersionCode: Long = 0L,
)

data class OtaDeviceInfo(
    val appId: String = OtaConstants.DEFAULT_APP_ID,
    val versionName: String = OtaConstants.BASELINE_ANDROID_VERSION,
    val versionCode: Long = OtaConstants.BASELINE_ANDROID_VERSION_CODE,
    val abi: String = "arm64-v8a",
    val minSdk: Int = 28,
)

/** 拉取清单+签名结果（原始字节；签名是 UTF-8 ASCII 文本）。 */
sealed class OtaFetchResult {
    data class Ok(val manifestBytes: ByteArray, val signatureBase64: String) : OtaFetchResult()
    data class Failure(val result: OtaCheckResult) : OtaFetchResult()
}

/** 下载+落盘结果（size/sha 由平台在落盘后流式计算）。 */
sealed class OtaDownloadOutcome {
    data class Downloaded(val filePath: String, val actualSize: Long, val actualSha256: String) : OtaDownloadOutcome()
    data class Failure(val reason: String) : OtaDownloadOutcome()
    data object Cancelled : OtaDownloadOutcome()
}

/** `PackageManager.getPackageArchiveInfo` 解析出的 APK 元数据。 */
data class OtaApkArchiveInfo(
    val packageName: String,
    val versionCode: Long,
    val versionName: String,
    val signingCertSha256: String?,
    val parseError: Boolean = false,
)

/**
 * OTA 平台端口：生产 = `AndroidOtaPlatform`（OkHttp / PackageManager / FileProvider / 系统设置 Intent /
 * ConnectivityManager / DataStore）；JVM 测试 = 内存替身（形状与真实门面一致）。
 */
interface OtaPlatform {
    suspend fun loadPrefs(): OtaPrefs
    suspend fun saveAutoCheck(value: String)
    suspend fun saveWifiOnly(value: Boolean)
    suspend fun saveBetaChannel(value: Boolean)
    suspend fun saveLastCheckAt(ms: Long)
    suspend fun saveInstallId(id: String)
    suspend fun saveInstallMode(value: String)
    suspend fun savePendingInstallVersionCode(code: Long)
    suspend fun saveRelaunchGuardVersionCode(code: Long)

    fun deviceInfo(): OtaDeviceInfo

    /** 当前已安装应用的签名证书 SHA-256（去冒号小写 hex；仅 debug 自签 pin 使用）。 */
    fun currentAppCertSha256(): String?

    /** "wifi" / "cellular" / "ethernet" / "none" / "other"。 */
    fun networkType(): String

    /** GET manifest.json + manifest.json.sig（仅 https、`Cache-Control: no-cache`、不使用旧缓存）。 */
    suspend fun fetchManifest(): OtaFetchResult

    /** 流式下载 APK 到应用私有 `filesDir/ota/ota-update.apk.part`；取消/失败清理临时件；成功后计算 size+sha256。 */
    suspend fun downloadApk(variant: OtaVariant, onProgress: (Int) -> Unit, isCancelled: () -> Boolean): OtaDownloadOutcome

    /** 解析已落盘 APK（包名/versionCode/versionName/签名证书 SHA-256）；解析失败 parseError=true。 */
    fun inspectApk(filePath: String): OtaApkArchiveInfo

    fun deleteApk(filePath: String)

    fun canRequestPackageInstalls(): Boolean

    /** 打开 `Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES` + `package:<pkg>`；失败返回 false。 */
    fun openUnknownSourcesSettings(): Boolean

    /** FileProvider URI + ACTION_VIEW + APK MIME + FLAG_GRANT_READ_URI_PERMISSION 调起系统安装器（用户确认，非静默）。 */
    fun openSystemInstaller(apkPath: String): Boolean

    /** 0.3.0：auto 档 installed_pending_restart 后自动打开自身 launcher（一次防循环由调用方保证）。 */
    fun relaunchSelf(): Boolean

    /** 打开官网手动下载页。 */
    fun openOfficialDownloadPage(): Boolean

    fun nowMs(): Long = System.currentTimeMillis()

    /** 可用的电脑端网关版本（来自 health.version；当前运行时未接 health → null）。 */
    fun gatewayVersion(): String? = null

    /** 是否已观察到网关/relay 的 `version_unsupported`。 */
    fun observedVersionUnsupported(): Boolean = false
}
