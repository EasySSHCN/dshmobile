package com.dshmobile.app.ota

import com.dshmobile.core.json.MiniJson
import java.util.Locale

data class OtaReasonInfo(val copyKey: String, val retryable: Boolean, val manualDownload: Boolean)

/** 失败信息（对齐 Node `failure(reason, vars)`）。 */
data class OtaFailureInfo(
    val ok: Boolean = false,
    val reason: String,
    val message: String,
    val retryable: Boolean,
    val manualDownload: Boolean,
)

data class OtaCheckResult(
    val status: String,
    val ok: Boolean,
    val reason: String? = null,
    val message: String = "",
    val retryable: Boolean = false,
    val manualDownload: Boolean = false,
    val variant: OtaVariant? = null,
    val bucket: Int? = null,
    val rolloutPercent: Int? = null,
    val detailReason: String? = null,
    val schemaErrors: List<OtaSchemaError> = emptyList(),
)

data class OtaSimpleResult(val ok: Boolean, val reason: String? = null, val message: String = "")

data class OtaDevice(
    val platform: String,
    val appId: String,
    val currentVersion: String,
    val currentVersionCode: Long,
    val abi: String,
    val minSdk: Int? = null,
    val api: Int? = null,
    val installId: String? = null,
    val betaEnabled: Boolean = false,
)

data class OtaExpectedApk(val packageName: String, val signingCertSha256: String)
data class OtaActualApk(val packageName: String, val versionCode: Long, val versionName: String, val signingCertSha256: String?)

/** 更新判定结果（已验签/已解析的清单；verifyAndParseManifest 输出）。 */
sealed class OtaVerifyOutcome {
    data class Ok(val manifest: OtaManifest, val rawBytes: ByteArray) : OtaVerifyOutcome()
    data class Failure(val result: OtaCheckResult) : OtaVerifyOutcome()
}

/**
 * 客户端规则参考实现（逐条移植 p57 `ota/lib/client-rules.mjs`，失败原因/文案/顺序一致）。
 */
object OtaRules {
    val REASONS: Map<String, OtaReasonInfo> = linkedMapOf(
        "SIGNATURE_ENCODING_INVALID" to OtaReasonInfo("signature_invalid", true, true),
        "SIGNATURE_INVALID" to OtaReasonInfo("signature_invalid", true, true),
        "MANIFEST_PARSE_ERROR" to OtaReasonInfo("manifest_invalid", true, true),
        "MANIFEST_SCHEMA_INVALID" to OtaReasonInfo("manifest_schema_invalid", true, true),
        "SCHEMA_UNSUPPORTED" to OtaReasonInfo("schema_unsupported", false, true),
        "APP_ID_MISMATCH" to OtaReasonInfo("app_id_mismatch", false, true),
        "PLATFORM_UNSUPPORTED" to OtaReasonInfo("platform_unsupported", false, true),
        "ABI_UNSUPPORTED" to OtaReasonInfo("abi_unsupported", false, true),
        "NO_COMPATIBLE_VARIANT" to OtaReasonInfo("no_compatible_variant", false, true),
        "SDK_UNSUPPORTED" to OtaReasonInfo("sdk_unsupported", false, true),
        "API_UNSUPPORTED" to OtaReasonInfo("api_unsupported", false, true),
        "CHANNEL_NOT_ALLOWED" to OtaReasonInfo("channel_not_allowed", false, true),
        "ROLLOUT_DEFERRED" to OtaReasonInfo("rollout_deferred", true, true),
        "DOWNGRADE_BLOCKED" to OtaReasonInfo("downgrade_blocked", false, true),
        "MIN_VERSION_BLOCKED" to OtaReasonInfo("min_version_blocked", false, true),
        "VERSION_LABEL_MISMATCH" to OtaReasonInfo("version_label_mismatch", false, true),
        "NETWORK_ERROR" to OtaReasonInfo("network_error", true, true),
        "TIMEOUT" to OtaReasonInfo("timeout", true, true),
        "HTTP_ERROR" to OtaReasonInfo("http_error", true, true),
        "HTTP_NOT_FOUND" to OtaReasonInfo("http_not_found", true, true),
        "DOWNLOAD_FAILED" to OtaReasonInfo("download_failed", true, true),
        "DOWNLOAD_CANCELLED" to OtaReasonInfo("download_cancelled", true, false),
        "WIFI_REQUIRED" to OtaReasonInfo("wifi_required", true, true),
        "INSUFFICIENT_STORAGE" to OtaReasonInfo("insufficient_storage", true, true),
        "SIZE_MISMATCH" to OtaReasonInfo("size_mismatch", true, true),
        "SHA256_MISMATCH" to OtaReasonInfo("sha256_mismatch", true, true),
        "ANDROID_PACKAGE_NAME_MISMATCH" to OtaReasonInfo("android_package_name_mismatch", false, true),
        "ANDROID_SIGNING_CERT_MISMATCH" to OtaReasonInfo("android_signing_cert_mismatch", false, true),
        "ANDROID_VERSION_CODE_MISMATCH" to OtaReasonInfo("android_version_code_mismatch", true, true),
        "ANDROID_VERSION_NAME_MISMATCH" to OtaReasonInfo("android_version_name_mismatch", true, true),
        "INSTALL_PERMISSION_REQUIRED" to OtaReasonInfo("install_permission_required", true, true),
        "INSTALLER_UNAVAILABLE" to OtaReasonInfo("installer_unavailable", true, true),
        "INSTALL_CANCELLED" to OtaReasonInfo("install_cancelled", true, false),
        "GATEWAY_VERSION_TOO_OLD" to OtaReasonInfo("gateway_version_too_old", false, false),
        "GATEWAY_VERSION_UNAVAILABLE" to OtaReasonInfo("gateway_version_unavailable", true, false),
        "APP_VERSION_TOO_OLD" to OtaReasonInfo("app_version_too_old", false, false),
        "PROTOCOL_INCOMPATIBLE" to OtaReasonInfo("protocol_incompatible", false, false),
        "PROTOCOL_GATEWAY_OLD" to OtaReasonInfo("protocol_gateway_old", false, false),
        "PROTOCOL_APP_OLD" to OtaReasonInfo("protocol_app_old", false, false),
        "UNKNOWN" to OtaReasonInfo("check_failed", true, true),
        // Android 应用侧补充原因（p57 REASONS 之外的 fail-closed 分支；文案见 OtaCopy.APP_EXTRA）
        "PUBKEY_PENDING" to OtaReasonInfo("pubkey_pending", true, true),
        "ANDROID_SIGNING_CERT_PENDING" to OtaReasonInfo("cert_pending", true, true),
        "ANDROID_APK_UNPARSEABLE" to OtaReasonInfo("apk_unparseable", true, true),
    )

    fun formatSize(bytes: Long): String {
        if (bytes < 0) return "$bytes B"
        if (bytes >= 1024L * 1024L) return String.format(Locale.US, "%.2f MB", bytes.toDouble() / (1024.0 * 1024.0))
        if (bytes >= 1024L) return String.format(Locale.US, "%.1f KB", bytes.toDouble() / 1024.0)
        return "$bytes B"
    }

    fun failure(reason: String, vars: Map<String, Any?> = emptyMap()): OtaFailureInfo {
        val meta = REASONS[reason] ?: REASONS.getValue("UNKNOWN")
        return OtaFailureInfo(
            ok = false, reason = reason, message = OtaCopy.formatCopy(meta.copyKey, vars),
            retryable = meta.retryable, manualDownload = meta.manualDownload,
        )
    }

    fun checkFailure(reason: String, vars: Map<String, Any?> = emptyMap(), detailReason: String? = null, schemaErrors: List<OtaSchemaError> = emptyList()): OtaCheckResult {
        val f = failure(reason, vars)
        return OtaCheckResult(
            status = "CHECK_FAILED", ok = false, reason = reason, message = f.message,
            retryable = f.retryable, manualDownload = f.manualDownload, detailReason = detailReason, schemaErrors = schemaErrors,
        )
    }

    fun verifyAndParseManifest(manifestBytes: ByteArray, signatureBase64: String?, publicKeyDoc: OtaPublicKeyDoc): OtaVerifyOutcome {
        val sig = OtaCrypto.verifyBytes(manifestBytes, signatureBase64, publicKeyDoc.publicKey)
        if (!sig.ok) {
            val reason = if (sig.reason == "signature_encoding_invalid") "SIGNATURE_ENCODING_INVALID" else "SIGNATURE_INVALID"
            return OtaVerifyOutcome.Failure(checkFailure(reason, detailReason = sig.reason))
        }
        val text = OtaCrypto.decodeUtf8Strict(manifestBytes)
            ?: return OtaVerifyOutcome.Failure(checkFailure("MANIFEST_PARSE_ERROR"))
        val json = try {
            MiniJson.parse(text)
        } catch (_: Exception) {
            return OtaVerifyOutcome.Failure(checkFailure("MANIFEST_PARSE_ERROR"))
        }
        val schema = OtaManifestValidator.validateManifest(json)
        if (!schema.ok) {
            val unsupported = schema.errors.any { it.code == "schema_unsupported" }
            return OtaVerifyOutcome.Failure(
                checkFailure(if (unsupported) "SCHEMA_UNSUPPORTED" else "MANIFEST_SCHEMA_INVALID", schemaErrors = schema.errors),
            )
        }
        val manifest = try {
            OtaManifestValidator.parseManifest(json)
        } catch (_: Exception) {
            return OtaVerifyOutcome.Failure(checkFailure("MANIFEST_SCHEMA_INVALID", schemaErrors = schema.errors))
        }
        return OtaVerifyOutcome.Ok(manifest, manifestBytes)
    }

    private fun channelRank(channel: String, betaEnabled: Boolean): Int =
        if (betaEnabled) { if (channel == "beta") 0 else 1 } else 0

    private fun pickVariant(variants: List<OtaVariant>, betaEnabled: Boolean): OtaVariant {
        return variants.sortedWith { a, b ->
            if (a.versionCode != b.versionCode) return@sortedWith b.versionCode.compareTo(a.versionCode)
            val vc = OtaVersion.compareVersions(b.version, a.version)
            if (vc != 0) return@sortedWith vc
            channelRank(a.channel, betaEnabled).compareTo(channelRank(b.channel, betaEnabled))
        }.first()
    }

    /** 设备侧更新判定（不含验签/网络）。`manifest` 为已解析的强类型清单。 */
    fun evaluateUpdate(manifest: OtaManifest?, device: OtaDevice?): OtaCheckResult {
        if (manifest == null || device == null) return checkFailure("UNKNOWN")
        if (device.platform !in OtaConstants.PLATFORMS) return checkFailure("PLATFORM_UNSUPPORTED")
        if (!OtaVersion.isValidVersion(device.currentVersion) || !OtaVersion.isValidVersionCode(device.currentVersionCode)) {
            return checkFailure("UNKNOWN")
        }
        val platformEntry = manifest.platforms[device.platform] ?: return checkFailure("PLATFORM_UNSUPPORTED")
        if (platformEntry.appId != device.appId) return checkFailure("APP_ID_MISMATCH")
        val variants = platformEntry.variants
        if (variants.isEmpty()) {
            val f = failure("NO_COMPATIBLE_VARIANT")
            return OtaCheckResult(status = "NO_COMPATIBLE_VARIANT", ok = false, reason = "NO_COMPATIBLE_VARIANT", message = f.message, retryable = f.retryable, manualDownload = f.manualDownload)
        }
        val abiVariants = variants.filter { it.abi == device.abi }
        if (abiVariants.isEmpty()) {
            val f = failure("ABI_UNSUPPORTED")
            return OtaCheckResult(status = "NO_COMPATIBLE_VARIANT", ok = false, reason = "ABI_UNSUPPORTED", message = f.message, retryable = f.retryable, manualDownload = f.manualDownload)
        }
        val sdkField = OtaConstants.SDK_FIELD_BY_PLATFORM.getValue(device.platform)
        val deviceSdk: Long? = if (sdkField == "minSdk") device.minSdk?.toLong() else device.api?.toLong()
        if (deviceSdk == null || deviceSdk < 1) {
            val r = if (sdkField == "minSdk") "SDK_UNSUPPORTED" else "API_UNSUPPORTED"
            val f = failure(r)
            return OtaCheckResult(status = "NO_COMPATIBLE_VARIANT", ok = false, reason = r, message = f.message, retryable = f.retryable, manualDownload = f.manualDownload)
        }
        val sdkVariants = abiVariants.filter { deviceSdk >= (if (sdkField == "minSdk") (it.minSdk ?: 0) else (it.api ?: 0)).toLong() }
        if (sdkVariants.isEmpty()) {
            val r = if (sdkField == "minSdk") "SDK_UNSUPPORTED" else "API_UNSUPPORTED"
            val f = failure(r)
            return OtaCheckResult(status = "NO_COMPATIBLE_VARIANT", ok = false, reason = r, message = f.message, retryable = f.retryable, manualDownload = f.manualDownload)
        }
        val betaEnabled = device.betaEnabled
        val allowedChannels = if (betaEnabled) OtaConstants.CHANNELS else listOf("stable")
        val channelVariants = sdkVariants.filter { it.channel in allowedChannels }
        if (channelVariants.isEmpty()) {
            val f = failure("CHANNEL_NOT_ALLOWED")
            return OtaCheckResult(status = "CHANNEL_NOT_ALLOWED", ok = false, reason = "CHANNEL_NOT_ALLOWED", message = f.message, retryable = f.retryable, manualDownload = f.manualDownload)
        }
        val variant = pickVariant(channelVariants, betaEnabled)
        val currentVersionCode = device.currentVersionCode
        val currentVersion = device.currentVersion

        if (variant.versionCode > currentVersionCode) {
            if (OtaVersion.compareVersions(currentVersion, variant.minVersion) < 0) {
                val f = failure("MIN_VERSION_BLOCKED")
                return OtaCheckResult(
                    status = "MIN_VERSION_BLOCKED", ok = false, reason = "MIN_VERSION_BLOCKED", message = f.message,
                    retryable = f.retryable, manualDownload = f.manualDownload, variant = variant,
                )
            }
            var bucket: Int? = null
            if (!device.installId.isNullOrEmpty()) bucket = OtaCrypto.rolloutBucket(device.installId)
            if (variant.rolloutPercent < 100) {
                if (bucket == null || bucket >= variant.rolloutPercent) {
                    val f = failure("ROLLOUT_DEFERRED")
                    return OtaCheckResult(
                        status = "ROLLOUT_DEFERRED", ok = false, reason = "ROLLOUT_DEFERRED", message = f.message,
                        retryable = f.retryable, manualDownload = f.manualDownload, variant = variant,
                        bucket = bucket, rolloutPercent = variant.rolloutPercent,
                    )
                }
            }
            val msg = OtaCopy.formatCopy("update_available_message", mapOf("version" to variant.version, "size" to formatSize(variant.size)))
            return OtaCheckResult(
                status = "UPDATE_AVAILABLE", ok = true, reason = null, message = msg, retryable = true, manualDownload = true,
                variant = variant, bucket = bucket, rolloutPercent = variant.rolloutPercent,
            )
        }
        if (variant.versionCode == currentVersionCode) {
            if (variant.version == currentVersion) {
                return OtaCheckResult(status = "UP_TO_DATE", ok = true, reason = null, message = OtaCopy.copy("up_to_date"), retryable = false, manualDownload = false, variant = variant)
            }
            return checkFailure("VERSION_LABEL_MISMATCH").copy(variant = variant)
        }
        val f = failure("DOWNGRADE_BLOCKED")
        return OtaCheckResult(
            status = "DOWNGRADE_BLOCKED", ok = false, reason = "DOWNGRADE_BLOCKED", message = f.message,
            retryable = f.retryable, manualDownload = f.manualDownload, variant = variant,
        )
    }

    /** 已验签 → 解析 → 判定（不涉及网络/公钥存在性/pending 判定，由 OtaChecker 负责）。 */
    fun checkUpdate(manifestBytes: ByteArray, signatureBase64: String?, publicKeyDoc: OtaPublicKeyDoc, device: OtaDevice): OtaCheckResult {
        return when (val v = verifyAndParseManifest(manifestBytes, signatureBase64, publicKeyDoc)) {
            is OtaVerifyOutcome.Failure -> v.result
            is OtaVerifyOutcome.Ok -> evaluateUpdate(v.manifest, device)
        }
    }

    fun verifyDownloadedPackage(actualSize: Long, actualSha256: String?, variant: OtaVariant): OtaSimpleResult {
        if (actualSize != variant.size) {
            return OtaSimpleResult(false, "SIZE_MISMATCH", failure("SIZE_MISMATCH").message)
        }
        if (actualSha256 == null || actualSha256.lowercase() != variant.sha256) {
            return OtaSimpleResult(false, "SHA256_MISMATCH", failure("SHA256_MISMATCH").message)
        }
        return OtaSimpleResult(true)
    }

    /** 证书指纹规范化：去冒号/空白、小写、64 hex；非法返回 null。 */
    fun normalizeCertFingerprint(value: String?): String? {
        if (value == null) return null
        val normalized = value.replace(Regex("[:\\s]"), "").lowercase()
        return if (Regex("^[0-9a-f]{64}$").matches(normalized)) normalized else null
    }

    fun verifyAndroidPackage(variant: OtaVariant, expected: OtaExpectedApk?, actual: OtaActualApk?): OtaSimpleResult {
        if (expected == null || actual == null) return OtaSimpleResult(false, "UNKNOWN", failure("UNKNOWN").message)
        if (actual.packageName != expected.packageName || actual.packageName != OtaConstants.DEFAULT_APP_ID) {
            return OtaSimpleResult(false, "ANDROID_PACKAGE_NAME_MISMATCH", failure("ANDROID_PACKAGE_NAME_MISMATCH").message)
        }
        val expectedFp = normalizeCertFingerprint(expected.signingCertSha256)
        val actualFp = normalizeCertFingerprint(actual.signingCertSha256)
        if (expectedFp == null || actualFp == null || expectedFp != actualFp) {
            return OtaSimpleResult(false, "ANDROID_SIGNING_CERT_MISMATCH", failure("ANDROID_SIGNING_CERT_MISMATCH").message)
        }
        if (actual.versionCode != variant.versionCode) {
            return OtaSimpleResult(false, "ANDROID_VERSION_CODE_MISMATCH", failure("ANDROID_VERSION_CODE_MISMATCH").message)
        }
        if (actual.versionName != variant.version) {
            return OtaSimpleResult(false, "ANDROID_VERSION_NAME_MISMATCH", failure("ANDROID_VERSION_NAME_MISMATCH").message)
        }
        return OtaSimpleResult(true)
    }

    /** 自动检查到期判定（p57 `isAutoCheckDue` 逐条对齐；时钟回拨时重新检查）。 */
    fun isAutoCheckDue(
        nowMs: Long,
        launchedAtMs: Long,
        lastCheckAtMs: Long? = null,
        frequency: String = OtaConstants.DEFAULT_AUTO_CHECK,
        startupDelayMs: Long = OtaConstants.DEFAULT_STARTUP_CHECK_DELAY_MS,
        checkedThisLaunch: Boolean = false,
    ): Boolean {
        require(frequency in OtaConstants.AUTO_CHECK_FREQUENCIES) { "invalid auto-check frequency: $frequency" }
        if (frequency == "off") return false
        if (nowMs - launchedAtMs < startupDelayMs) return false
        if (frequency == "launch") return !checkedThisLaunch
        val interval = when (frequency) {
            "daily" -> OtaConstants.DAY_MS
            "weekly" -> OtaConstants.WEEK_MS
            else -> throw IllegalArgumentException("invalid auto-check frequency: $frequency")
        }
        if (lastCheckAtMs == null) return true
        val elapsed = nowMs - lastCheckAtMs
        if (elapsed < 0) return true
        return elapsed >= interval
    }

    fun isDownloadAllowedOnNetwork(wifiOnly: Boolean, networkType: String): OtaSimpleResult {
        if (networkType == "none") return OtaSimpleResult(false, "NETWORK_ERROR", failure("NETWORK_ERROR").message)
        if (wifiOnly && networkType != "wifi") return OtaSimpleResult(false, "WIFI_REQUIRED", failure("WIFI_REQUIRED").message)
        return OtaSimpleResult(true)
    }

    fun httpErrorFromStatus(status: Int): OtaCheckResult {
        return if (status == 404) checkFailure("HTTP_NOT_FOUND") else checkFailure("HTTP_ERROR", mapOf("status" to status))
    }

    /**
     * 更新检查的 PC↔手机兼容门（最小门）：
     * - 网关版本已知（有效 semver）：用候选新版 variant 的 `minGatewayVersion`/`protocolRange` 作为
     *   新版本兼容声明，按协议门 data 流判定；不允许 → CHECK_FAILED + 对应原因。
     * - 网关版本已知但非法：GATEWAY_VERSION_UNAVAILABLE。
     * - 网关版本未知（当前运行时未接 health）：仅在观察到 `version_unsupported` 时阻止；不伪造不兼容。
     */
    fun evaluateOtaGatewayCompatibility(
        variant: OtaVariant,
        gatewayVersion: String?,
        observedVersionUnsupported: Boolean,
        appVersion: String = OtaConstants.BASELINE_ANDROID_VERSION,
        appVersionCode: Long = OtaConstants.BASELINE_ANDROID_VERSION_CODE,
    ): OtaCheckResult? {
        if (gatewayVersion != null) {
            if (!OtaVersion.isValidVersion(gatewayVersion)) return checkFailure("GATEWAY_VERSION_UNAVAILABLE")
            val app = OtaProtocolApp(appVersion, appVersionCode, OtaConstants.ANDROID_PROTOCOL_SUPPORT)
            val compat = OtaCompat(
                minGatewayVersion = variant.minGatewayVersion,
                protocolRange = OtaProtocolWindow(variant.protocolRange.app, variant.protocolRange.gateway),
            )
            val gate = OtaProtocolGate.evaluate(app, compat, OtaGatewayInfo(version = gatewayVersion), flow = "data")
            if (!gate.allowed) {
                val r = gate.code
                return checkFailure(r)
            }
            return null
        }
        if (observedVersionUnsupported) return checkFailure("PROTOCOL_INCOMPATIBLE")
        return null
    }
}
