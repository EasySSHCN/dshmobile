package com.dshmobile.app.ota

/**
 * DshMobile OTA M4 常量（与 `DshMobile/ota/lib/constants.mjs`、Harmony `OtaRules.ets` 对齐；
 * URL/版本基线/协议门为 协调方 2026-12-20 裁定）。
 */
object OtaConstants {
    const val SCHEMA_ID = "dshmobile-ota-v1"
    const val PUBKEY_SCHEMA_ID = "dshmobile-ota-pubkey-v1"
    const val VECTORS_SCHEMA_ID = "dshmobile-ota-vectors-v1"

    val PLATFORMS = listOf("android", "harmony")
    val CHANNELS = listOf("stable", "beta")

    const val OTA_BASE_URL = "https://gz.trae.show/dsh-mobile/ota/mobile/"
    const val MANIFEST_URL = OTA_BASE_URL + "manifest.json"
    const val MANIFEST_SIG_URL = OTA_BASE_URL + "manifest.json.sig"
    const val PACKAGE_BASE_URL = OTA_BASE_URL + "files/"
    const val VARIANT_URL_PREFIX = PACKAGE_BASE_URL
    /** 官网手动下载页（当前 404，不得宣称可用）。 */
    const val OFFICIAL_DOWNLOAD_PAGE_URL = "https://dshplug.cn/download/DshMobile/"

    const val DEFAULT_APP_ID = "com.dshmobile.app"
    const val MIN_GATEWAY_VERSION = "0.2.1"
    const val DEFAULT_PROTOCOL_MIN = 1
    const val DEFAULT_PROTOCOL_MAX = 2

    val ABI_BY_PLATFORM: Map<String, List<String>> = mapOf(
        "android" to listOf("arm64-v8a", "armeabi-v7a", "x86_64"),
        "harmony" to listOf("arm64", "x86_64"),
    )

    /** android -> minSdk；harmony -> api（平台专属 SDK 字段，互斥）。 */
    val SDK_FIELD_BY_PLATFORM: Map<String, String> = mapOf("android" to "minSdk", "harmony" to "api")

    const val MAX_NOTES_LENGTH = 4000
    const val MAX_ROLLOUT_PERCENT = 100
    const val MIN_ROLLOUT_PERCENT = 0
    const val MAX_VERSION_CODE = 2_100_000_000L
    const val MAX_PROTOCOL_VERSION = 64
    const val PROTOCOL_RANGE_MAX_SPAN = 16
    val PROTOCOL_RANGE_KEYS = listOf("app", "gateway")

    const val SIGNATURE_ALGORITHM = "Ed25519"
    const val SIGNATURE_ENCODING = "base64"
    const val SIGNATURE_BYTES = 64
    const val SIGNATURE_BASE64_LENGTH = 88
    const val PUBLIC_KEY_BYTES = 32
    const val PUBLIC_KEY_ENCODING = "raw-base64"
    /** RFC 8410 Ed25519 SPKI DER 前缀：302a300506032b6570032100 + 32B raw。 */
    const val ED25519_SPKI_DER_PREFIX_HEX = "302a300506032b6570032100"
    const val KEY_ID_PREFIX = "dshmobile-ota-ed25519-"

    const val PUBKEY_STATUS_ACTIVE = "active"
    const val PUBKEY_STATUS_PENDING = "pending-lb-confirmation"
    val PUBKEY_STATUSES = listOf(PUBKEY_STATUS_ACTIVE, PUBKEY_STATUS_PENDING)
    /** 生产公钥 keyId（仅标识，不含公钥值；公钥值待 决策人确认后由 release 任务注入）。 */
    const val PRODUCTION_KEY_ID = "dshmobile-ota-ed25519-90a9f0ec18d96bf4"

    val AUTO_CHECK_FREQUENCIES = listOf("launch", "daily", "weekly", "off")
    const val DAY_MS = 24L * 60L * 60L * 1000L
    const val WEEK_MS = 7L * DAY_MS
    const val DEFAULT_STARTUP_CHECK_DELAY_MS = 3000L
    const val DEFAULT_AUTO_CHECK = "daily"
    /** 0.3.0 OTA 自动安装档位：confirm（默认）/ auto；auto_silent 不实现（前期裁定）。 */
    val INSTALL_MODES = listOf("confirm", "auto")
    const val DEFAULT_INSTALL_MODE = "confirm"
    const val DEFAULT_WIFI_ONLY = true
    const val DEFAULT_BETA_CHANNEL = false

    /** 当前 Android 版本基线（与 app/build.gradle.kts 一致：0.3.2 / vc13）。 */
    const val BASELINE_ANDROID_VERSION = "0.3.2"
    const val BASELINE_ANDROID_VERSION_CODE = 13L
    val ANDROID_PROTOCOL_SUPPORT = listOf(1, 2)

    /** 防御性上限：清单响应 ≤ 1 MiB，签名响应 ≤ 64B（88 字符）。 */
    const val MAX_MANIFEST_BYTES = 1024 * 1024
    const val MAX_SIGNATURE_BYTES = 1024
    /** 包大小安全上限 8 GiB（与发布器 manifest.mjs 一致）。 */
    const val MAX_PACKAGE_SIZE = 8L * 1024L * 1024L * 1024L

    /** APK 校验固定值。 */
    const val APK_MIME_TYPE = "application/vnd.android.package-archive"
    const val FILE_PROVIDER_AUTHORITY_SUFFIX = ".fileprovider"
    const val OTA_SUBDIR = "ota"
}
