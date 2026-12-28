package com.dshmobile.app.ota

data class OtaProtocolApp(val version: String, val versionCode: Long, val protocolSupport: List<Int>)

data class OtaCompat(val minGatewayVersion: String, val protocolRange: OtaProtocolWindow)

/** 网关信息：protocolRange / minAppVersionCode 为未来可选增量字段（当前 gateway 0.2.1 不提供）。 */
data class OtaGatewayInfo(val version: String?, val protocolRange: List<Int>? = null, val minAppVersionCode: Long? = null)

data class OtaProtocolGateResult(
    val allowed: Boolean,
    val code: String,
    val reason: String?,
    val message: String?,
    val retryable: Boolean,
    val manualDownload: Boolean,
    val wireCode: String?,
    val selectedProtocol: Int? = null,
    val pairingMode: String? = null,
    val degraded: Boolean = false,
    val notice: String? = null,
    val commonRange: List<Int>? = null,
    val effectiveAppRange: List<Int>? = null,
    val gatewayRange: List<Int>? = null,
    val handled: Boolean? = null,
    val retryWith: Int? = null,
)

/**
 * PC↔手机版本/协议门最小实现（逐条移植 p57 `ota/lib/protocol-gate.mjs`）：
 * 复用现有 gateway `/health` 的 `version`（0.2.1+）、帧 `v`、`version_unsupported`；
 * 不要求也不修改 gateway 新增 health 字段。
 */
object OtaProtocolGate {
    const val PROTOCOL_V1 = 1
    const val PROTOCOL_V2 = 2
    val DSHMOBILE_DATA_PROTOCOLS = listOf(1)
    val DSHMOBILE_PAIR_PROTOCOLS = listOf(1, 2)

    val DSHMOBILE_0_2_2_COMPAT = OtaCompat(
        minGatewayVersion = OtaConstants.MIN_GATEWAY_VERSION,
        protocolRange = OtaProtocolWindow(listOf(1, 2), listOf(1, 2)),
    )

    val ANDROID_RUNTIME_APP = OtaProtocolApp(
        version = OtaConstants.BASELINE_ANDROID_VERSION,
        versionCode = OtaConstants.BASELINE_ANDROID_VERSION_CODE,
        protocolSupport = OtaConstants.ANDROID_PROTOCOL_SUPPORT,
    )

    fun isValidRange(range: List<Int>?): Boolean {
        if (range == null || range.size != 2) return false
        val min = range[0]
        val max = range[1]
        return min >= 1 && max <= OtaConstants.MAX_PROTOCOL_VERSION && min <= max &&
            max - min <= OtaConstants.PROTOCOL_RANGE_MAX_SPAN
    }

    fun intersectRanges(a: List<Int>?, b: List<Int>?): List<Int>? {
        if (!isValidRange(a) || !isValidRange(b)) return null
        val min = maxOf(a!![0], b!![0])
        val max = minOf(a[1], b[1])
        return if (min <= max) listOf(min, max) else null
    }

    fun rangeIncludes(range: List<Int>?, value: Int?): Boolean {
        if (!isValidRange(range) || value == null) return false
        return value >= range!![0] && value <= range[1]
    }

    private fun blocked(reason: String): OtaProtocolGateResult {
        val f = OtaRules.failure(reason)
        return OtaProtocolGateResult(
            allowed = false, code = reason, reason = reason, message = f.message,
            retryable = f.retryable, manualDownload = f.manualDownload,
            wireCode = if (reason.startsWith("PROTOCOL_")) "version_unsupported" else null,
        )
    }

    private fun allowed(
        selectedProtocol: Int, pairingMode: String?, degraded: Boolean, notice: String?,
        commonRange: List<Int>, effectiveAppRange: List<Int>, gatewayRange: List<Int>,
    ): OtaProtocolGateResult = OtaProtocolGateResult(
        allowed = true, code = "OK", reason = null, message = null, retryable = false, manualDownload = false, wireCode = null,
        selectedProtocol = selectedProtocol, pairingMode = pairingMode, degraded = degraded, notice = notice,
        commonRange = commonRange, effectiveAppRange = effectiveAppRange, gatewayRange = gatewayRange,
    )

    fun evaluate(app: OtaProtocolApp?, compat: OtaCompat?, gateway: OtaGatewayInfo?, flow: String = "data"): OtaProtocolGateResult {
        require(flow == "data" || flow == "pair") { "unsupported flow: $flow" }
        if (app == null || !OtaVersion.isValidVersion(app.version) || !OtaVersion.isValidVersionCode(app.versionCode) || !isValidRange(app.protocolSupport)) {
            return blocked("PROTOCOL_INCOMPATIBLE")
        }
        if (compat == null || !OtaVersion.isValidVersion(compat.minGatewayVersion) || !OtaManifestValidator.isValidProtocolWindow(compat.protocolRange)) {
            return blocked("PROTOCOL_INCOMPATIBLE")
        }

        // 1) 网关版本存在？
        if (gateway == null || !OtaVersion.isValidVersion(gateway.version)) {
            return blocked("GATEWAY_VERSION_UNAVAILABLE")
        }
        // 2) APP 要求的最低网关版本
        if (OtaVersion.compareVersions(gateway.version!!, compat.minGatewayVersion) < 0) {
            return blocked("GATEWAY_VERSION_TOO_OLD")
        }
        // 3) 可选：网关要求的最低 APP versionCode
        val minApp = gateway.minAppVersionCode
        if (minApp != null) {
            if (!OtaVersion.isValidVersionCode(minApp)) return blocked("PROTOCOL_INCOMPATIBLE")
            if (app.versionCode < minApp) return blocked("APP_VERSION_TOO_OLD")
        }
        // 4) 协议窗口交集
        val effectiveAppRange = intersectRanges(app.protocolSupport, compat.protocolRange.app) ?: return blocked("PROTOCOL_INCOMPATIBLE")
        val gatewayRange: List<Int> = if (gateway.protocolRange != null) {
            if (!isValidRange(gateway.protocolRange)) return blocked("PROTOCOL_INCOMPATIBLE")
            gateway.protocolRange
        } else {
            compat.protocolRange.gateway
        }
        val commonRange = intersectRanges(effectiveAppRange, gatewayRange)
        if (commonRange == null) {
            if (gatewayRange[1] < effectiveAppRange[0]) return blocked("PROTOCOL_GATEWAY_OLD")
            if (effectiveAppRange[1] < gatewayRange[0]) return blocked("PROTOCOL_APP_OLD")
            return blocked("PROTOCOL_INCOMPATIBLE")
        }
        if (flow == "pair") {
            if (rangeIncludes(commonRange, PROTOCOL_V2)) {
                return allowed(PROTOCOL_V2, "pake_v2", false, null, commonRange, effectiveAppRange, gatewayRange)
            }
            if (rangeIncludes(commonRange, PROTOCOL_V1)) {
                return allowed(PROTOCOL_V1, "legacy_v1_qr", true, OtaCopy.copy("pairing_degraded"), commonRange, effectiveAppRange, gatewayRange)
            }
            return blocked("PROTOCOL_INCOMPATIBLE")
        }
        // data 流：0.2.x 数据/控制帧要求 v1（v2 数据帧未定义）
        if (!rangeIncludes(commonRange, PROTOCOL_V1)) return blocked("PROTOCOL_INCOMPATIBLE")
        return allowed(PROTOCOL_V1, null, false, null, commonRange, effectiveAppRange, gatewayRange)
    }

    /** 握手被 `version_unsupported` 拒绝时的映射/降级（pair v2 → v1 旧扫码）。 */
    fun handleHandshakeRejection(errorCode: String?, commonRange: List<Int>?, flow: String?, attemptedVersion: Int?): OtaProtocolGateResult {
        val notHandled = OtaProtocolGateResult(
            allowed = false, code = "UNHANDLED", reason = null, message = null, retryable = false, manualDownload = false, wireCode = null,
            handled = false,
        )
        if (errorCode != "version_unsupported") return notHandled
        if (flow == "pair" && attemptedVersion == PROTOCOL_V2 && rangeIncludes(commonRange, PROTOCOL_V1)) {
            return OtaProtocolGateResult(
                allowed = false, code = "DEGRADE_TO_V1", reason = "DEGRADE_TO_V1", message = OtaCopy.copy("pairing_degraded"),
                retryable = false, manualDownload = false, wireCode = "version_unsupported", handled = true,
                retryWith = PROTOCOL_V1, degraded = true,
            )
        }
        val b = blocked("PROTOCOL_INCOMPATIBLE")
        return b.copy(handled = true, wireCode = "version_unsupported")
    }
}
