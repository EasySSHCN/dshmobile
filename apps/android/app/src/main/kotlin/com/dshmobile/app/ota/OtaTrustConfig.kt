package com.dshmobile.app.ota

import com.dshmobile.app.BuildConfig

/**
 * OTA 信任配置（公钥 + Android 安装证书 pin）。
 *
 * 当前 0.2.2：项目组 已批准采用 keyId `dshmobile-ota-ed25519-90a9f0ec18d96bf4`（2026-12-20 20:52），
 * `manifest-pubkey.json` 为 `active`，主源码内置该生产公钥文档（raw/SPKI/keyId 与公钥文档一致）。
 *
 * Android 安装证书 pin：已写入正式 release 证书的 X.509 DER SHA-256 指纹
 * （`E2946AAE…FF25`，与 apksigner --print-certs / PackageManager 签名摘要同口径；项目组 2026-12-20 确认）。
 * 另：`android-rsa-release.cer` PEM 文件字节 SHA-256 为 `39EC21CD…79A8`，仅作文件完整性记录，不作 pin。
 * debug 构建允许“调试自签 pin”（使用当前安装包自身签名证书指纹，仅 `BuildConfig.DEBUG` 生效并显示测试模式标记）；
 * release 构建绝不使用自签 pin。未配置/非法 pin 仍 fail-closed（Pending）。
 */
data class OtaTrustConfig(
    val status: String,
    val embeddedPublicKey: OtaPublicKeyDoc?,
    val androidSigningCertSha256: String? = null,
    val debugSelfPinAllowed: Boolean = false,
) {
    val isPending: Boolean get() = status == OtaConstants.PUBKEY_STATUS_PENDING
    val isActive: Boolean get() = status == OtaConstants.PUBKEY_STATUS_ACTIVE

    companion object {
        const val EMBEDDED_STATUS: String = OtaConstants.PUBKEY_STATUS_ACTIVE
        const val EMBEDDED_KEY_ID: String = OtaConstants.PRODUCTION_KEY_ID

        /** 生产公钥（Ed25519 raw 32B base64；与 ota/mobile/manifest-pubkey.json 一致）。 */
        const val EMBEDDED_PUBLIC_KEY_RAW_BASE64: String = "AJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94="
        /** 生产公钥 SPKI DER base64（RFC 8410：302a300506032b6570032100 + 32B raw）。 */
        const val EMBEDDED_PUBLIC_KEY_SPKI_DER_BASE64: String = "MCowBQYDK2VwAyEAAJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94="

        /** 正式 Android release 签名证书 X.509 DER SHA-256 指纹（无冒号小写/大写均可；与 apksigner 一致）。 */
        const val EMBEDDED_ANDROID_CERT_SHA256: String =
            "E2946AAEE3C7E1436D89530BC5009D84AD6C89A494B6B63FC56F55F3F05EFF25"

        /** 当前内置配置：生产公钥 active；release 证书 pin 已配置；仅 debug 允许自签 pin。 */
        fun embedded(): OtaTrustConfig = OtaTrustConfig(
            status = EMBEDDED_STATUS,
            embeddedPublicKey = embeddedPublicKeyDoc(),
            androidSigningCertSha256 = EMBEDDED_ANDROID_CERT_SHA256,
            debugSelfPinAllowed = true,
        )

        /** 内置生产公钥文档（字段与 `ota/mobile/manifest-pubkey.json` 同形；status=active）。 */
        fun embeddedPublicKeyDoc(): OtaPublicKeyDoc = OtaPublicKeyDoc(
            schema = OtaConstants.PUBKEY_SCHEMA_ID,
            algorithm = OtaConstants.SIGNATURE_ALGORITHM,
            keyId = EMBEDDED_KEY_ID,
            publicKey = EMBEDDED_PUBLIC_KEY_RAW_BASE64,
            publicKeyEncoding = OtaConstants.PUBLIC_KEY_ENCODING,
            publicKeySpkiDerBase64 = EMBEDDED_PUBLIC_KEY_SPKI_DER_BASE64,
            signatureEncoding = OtaConstants.SIGNATURE_ENCODING,
            signatureBytes = OtaConstants.SIGNATURE_BYTES.toLong(),
            status = EMBEDDED_STATUS,
        )

        /** 测试/release 注入用：生产公钥文档 + release 证书 pin → active。 */
        fun active(publicKey: OtaPublicKeyDoc, androidSigningCertSha256: String): OtaTrustConfig =
            OtaTrustConfig(status = OtaConstants.PUBKEY_STATUS_ACTIVE, embeddedPublicKey = publicKey, androidSigningCertSha256 = androidSigningCertSha256, debugSelfPinAllowed = false)
    }
}

/** Android 安装证书 pin 解析结果。 */
sealed class OtaCertPin {
    /** 已配置的 pin（`debug == true` 表示 debug 构建自签 pin，UI 显示测试模式标记）。 */
    data class Pinned(val fingerprint: String, val debug: Boolean) : OtaCertPin()
    data object Pending : OtaCertPin()
}

object OtaCertPinResolver {
    /**
     * @param currentAppCertSha256 当前已安装应用的签名证书 SHA-256（可带冒号/大写；debug 自签 pin 用）
     * @param debugBuild BuildConfig.DEBUG（release 中为常量 false）
     */
    fun resolve(trust: OtaTrustConfig, currentAppCertSha256: String?, debugBuild: Boolean = BuildConfig.DEBUG): OtaCertPin {
        val configured = OtaRules.normalizeCertFingerprint(trust.androidSigningCertSha256)
        if (configured != null) return OtaCertPin.Pinned(configured, debug = false)
        if (trust.androidSigningCertSha256 != null) return OtaCertPin.Pending // 非空但非法 → 不放行
        if (debugBuild && trust.debugSelfPinAllowed) {
            val self = OtaRules.normalizeCertFingerprint(currentAppCertSha256) ?: return OtaCertPin.Pending
            return OtaCertPin.Pinned(self, debug = true)
        }
        return OtaCertPin.Pending
    }
}
