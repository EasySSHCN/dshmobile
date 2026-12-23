package com.dshmobile.app.ota

/**
 * OTA 检查管线：信任状态/公钥文档 → Ed25519 验签 + schema → 平台/版本/防降级/渠道/灰度 →
 * PC 兼容门。任何非 UP_TO_DATE 结果文案都不等于“已是最新版本”。
 */
object OtaChecker {
    fun check(
        manifestBytes: ByteArray,
        signatureBase64: String?,
        trust: OtaTrustConfig,
        device: OtaDevice,
        gatewayVersion: String? = null,
        observedVersionUnsupported: Boolean = false,
        appVersion: String = OtaConstants.BASELINE_ANDROID_VERSION,
        appVersionCode: Long = OtaConstants.BASELINE_ANDROID_VERSION_CODE,
    ): OtaCheckResult {
        val doc = trust.embeddedPublicKey
        if (trust.status != OtaConstants.PUBKEY_STATUS_ACTIVE || doc == null) {
            return OtaRules.checkFailure("PUBKEY_PENDING")
        }
        val keyErrors = OtaCrypto.validatePublicKeyDocument(doc)
        if (keyErrors.isNotEmpty()) {
            return OtaRules.checkFailure("SIGNATURE_INVALID", detailReason = keyErrors.first().code)
        }
        val result = OtaRules.checkUpdate(manifestBytes, signatureBase64, doc, device)
        if (result.status != "UPDATE_AVAILABLE") return result
        val variant = result.variant ?: return result
        val blocked = OtaRules.evaluateOtaGatewayCompatibility(
            variant, gatewayVersion, observedVersionUnsupported, appVersion, appVersionCode,
        )
        return blocked ?: result
    }
}
