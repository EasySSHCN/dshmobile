package com.dshmobile.app.ota

/** 状态机中保留的最小变体标识（version/versionCode）。 */
data class OtaStateVariant(val version: String, val versionCode: Long)

data class OtaUpdateState(
    val state: String = "idle",
    val platform: String = "android",
    val variant: OtaStateVariant? = null,
    val progress: Int = 0,
    val reason: String? = null,
    val message: String? = null,
    val errorStage: String? = null,
    val canRetry: Boolean = false,
    val manualDownload: Boolean = false,
)

sealed class OtaEvent {
    data object CheckStart : OtaEvent()
    data class CheckFail(val reason: String? = null) : OtaEvent()
    data object CheckCancel : OtaEvent()
    data class CheckResult(val result: OtaCheckResult) : OtaEvent()
    data object StartDownload : OtaEvent()
    data class DownloadProgress(val percent: Double) : OtaEvent()
    data object DownloadComplete : OtaEvent()
    data class DownloadFail(val reason: String? = null) : OtaEvent()
    data object DownloadCancel : OtaEvent()
    data object VerifyOk : OtaEvent()
    data class VerifyFail(val reason: String? = null) : OtaEvent()
    data object InstallPermissionRequired : OtaEvent()
    data object InstallPermissionGranted : OtaEvent()
    data object InstallPermissionDenied : OtaEvent()
    data object InstallStart : OtaEvent()
    data class InstallReturn(val installed: Boolean) : OtaEvent()
    /** Android 应用侧补充：就绪/待系统安装阶段调起系统安装器失败或安装失败 → failed(reason, install)。 */
    data class InstallFail(val reason: String) : OtaEvent()
    data object ManualDownloadOpened : OtaEvent()
    data object OpenMarketUpdate : OtaEvent()
    data object Retry : OtaEvent()
    data object Dismiss : OtaEvent()
    data object Reset : OtaEvent()
}

data class OtaTransition(val ok: Boolean, val state: OtaUpdateState, val error: String? = null)

/**
 * OTA UX 状态机（逐条移植 p57 `ota/lib/state-machine.mjs`；非法事件 ok=false 且状态不变）。
 * 状态：idle/checking/up_to_date/update_available/downloading/verifying/permission_required/
 * ready_to_install/awaiting_system_install/awaiting_market_update/installed_pending_restart/
 * manual_download_opened/failed/blocked/cancelled。
 */
object OtaStateMachine {
    val STATES = listOf(
        "idle", "checking", "up_to_date", "update_available", "downloading", "verifying",
        "permission_required", "ready_to_install", "awaiting_system_install", "awaiting_market_update",
        "installed_pending_restart", "manual_download_opened", "failed", "blocked", "cancelled",
    )

    fun initialUpdateState(platform: String = "android", overrides: OtaUpdateState = OtaUpdateState()): OtaUpdateState =
        overrides.copy(platform = platform)

    private fun idleFrom(s: OtaUpdateState): OtaUpdateState = s.copy(
        state = "idle", variant = null, progress = 0, reason = null, message = null,
        errorStage = null, canRetry = false, manualDownload = false,
    )

    private fun failedState(s: OtaUpdateState, reason: String, errorStage: String): OtaUpdateState {
        val info = OtaRules.failure(reason)
        return s.copy(
            state = "failed", reason = reason, message = info.message, errorStage = errorStage,
            canRetry = info.retryable, manualDownload = info.manualDownload,
        )
    }

    private fun ok(next: OtaUpdateState) = OtaTransition(true, next)
    private fun invalid(s: OtaUpdateState) = OtaTransition(false, s, "invalid_transition")

    private fun downloadingState(s: OtaUpdateState): OtaUpdateState = s.copy(
        state = "downloading", progress = 0, reason = null, message = OtaCopy.formatCopy("downloading", mapOf("percent" to 0)),
        errorStage = null, canRetry = false, manualDownload = false,
    )

    fun transition(state: OtaUpdateState?, event: OtaEvent?): OtaTransition {
        if (state == null || event == null) return OtaTransition(false, state ?: OtaUpdateState(), "invalid_transition")
        if (event is OtaEvent.Reset) return ok(idleFrom(state))
        val s = state
        when (s.state) {
            "idle" -> {
                if (event is OtaEvent.CheckStart) return ok(idleFrom(s).copy(state = "checking", message = OtaCopy.copy("checking")))
                return invalid(s)
            }
            "up_to_date" -> {
                if (event is OtaEvent.CheckStart) return ok(idleFrom(s).copy(state = "checking", message = OtaCopy.copy("checking")))
                if (event is OtaEvent.Dismiss) return ok(idleFrom(s))
                return invalid(s)
            }
            "checking" -> {
                when (event) {
                    is OtaEvent.CheckFail -> return ok(failedState(s, event.reason ?: "UNKNOWN", "check"))
                    is OtaEvent.CheckCancel -> return ok(idleFrom(s))
                    is OtaEvent.CheckResult -> {
                        val r = event.result
                        when (r.status) {
                            "UPDATE_AVAILABLE" -> {
                                val sv = r.variant?.let { OtaStateVariant(it.version, it.versionCode) }
                                val msg = r.message.ifEmpty {
                                    OtaCopy.formatCopy("update_available_message", mapOf("version" to (sv?.version ?: ""), "size" to ""))
                                }
                                return ok(
                                    s.copy(
                                        state = "update_available", variant = sv, progress = 0, reason = null, message = msg,
                                        errorStage = null, canRetry = false, manualDownload = true,
                                    ),
                                )
                            }
                            "UP_TO_DATE" -> return ok(
                                s.copy(
                                    state = "up_to_date", variant = null, progress = 0, reason = null,
                                    message = OtaCopy.copy("up_to_date"), errorStage = null, canRetry = false, manualDownload = false,
                                ),
                            )
                            "CHECK_FAILED" -> return ok(failedState(s, r.reason ?: "UNKNOWN", "check"))
                            "DOWNGRADE_BLOCKED", "MIN_VERSION_BLOCKED", "ROLLOUT_DEFERRED", "CHANNEL_NOT_ALLOWED", "NO_COMPATIBLE_VARIANT" -> {
                                val reason = r.reason ?: r.status
                                val info = OtaRules.failure(reason)
                                return ok(
                                    s.copy(
                                        state = "blocked",
                                        variant = r.variant?.let { OtaStateVariant(it.version, it.versionCode) },
                                        progress = 0, reason = reason, message = r.message.ifEmpty { info.message },
                                        errorStage = "check", canRetry = r.retryable, manualDownload = info.manualDownload,
                                    ),
                                )
                            }
                            else -> return ok(failedState(s, "UNKNOWN", "check"))
                        }
                    }
                    else -> return invalid(s)
                }
            }
            "update_available" -> {
                when (event) {
                    is OtaEvent.StartDownload -> {
                        if (s.platform == "harmony") {
                            return ok(s.copy(state = "manual_download_opened", message = OtaCopy.copy("manual_opened"), errorStage = null, canRetry = false, manualDownload = true))
                        }
                        return ok(s.copy(state = "downloading", progress = 0, reason = null, message = OtaCopy.formatCopy("downloading", mapOf("percent" to 0)), errorStage = null, canRetry = false, manualDownload = false))
                    }
                    is OtaEvent.ManualDownloadOpened -> return ok(s.copy(state = "manual_download_opened", message = OtaCopy.copy("manual_opened"), errorStage = null, canRetry = false, manualDownload = true))
                    is OtaEvent.OpenMarketUpdate -> return ok(s.copy(state = "awaiting_market_update", message = OtaCopy.copy("awaiting_market_update"), errorStage = null, canRetry = false, manualDownload = false))
                    is OtaEvent.Dismiss -> return ok(idleFrom(s))
                    else -> return invalid(s)
                }
            }
            "downloading" -> {
                when (event) {
                    is OtaEvent.DownloadProgress -> {
                        if (event.percent.isNaN() || event.percent.isInfinite()) return invalid(s)
                        val percent = event.percent.coerceIn(0.0, 100.0).let { Math.round(it).toInt() }
                        return ok(s.copy(progress = percent, message = OtaCopy.formatCopy("downloading", mapOf("percent" to percent))))
                    }
                    is OtaEvent.DownloadComplete -> return ok(s.copy(state = "verifying", progress = 100, message = OtaCopy.copy("verifying"), errorStage = null, canRetry = false, manualDownload = false))
                    is OtaEvent.DownloadFail -> return ok(failedState(s, event.reason ?: "DOWNLOAD_FAILED", "download"))
                    is OtaEvent.DownloadCancel -> return ok(
                        s.copy(
                            state = "cancelled", reason = "DOWNLOAD_CANCELLED", message = OtaCopy.copy("download_cancelled"),
                            errorStage = "download", canRetry = true, manualDownload = false,
                        ),
                    )
                    else -> return invalid(s)
                }
            }
            "verifying" -> {
                when (event) {
                    is OtaEvent.VerifyOk -> return ok(s.copy(state = "ready_to_install", progress = 100, reason = null, message = OtaCopy.copy("ready_to_install"), errorStage = null, canRetry = false, manualDownload = false))
                    is OtaEvent.VerifyFail -> return ok(failedState(s, event.reason ?: "SHA256_MISMATCH", "verify"))
                    else -> return invalid(s)
                }
            }
            "ready_to_install" -> {
                when (event) {
                    is OtaEvent.InstallPermissionRequired -> return ok(s.copy(state = "permission_required", reason = "INSTALL_PERMISSION_REQUIRED", message = OtaCopy.copy("install_permission_required"), errorStage = "install", canRetry = true, manualDownload = true))
                    is OtaEvent.InstallStart -> return ok(s.copy(state = "awaiting_system_install", reason = null, message = OtaCopy.copy("awaiting_system_install"), errorStage = null, canRetry = false, manualDownload = false))
                    is OtaEvent.InstallFail -> return ok(failedState(s, event.reason, "install"))
                    else -> return invalid(s)
                }
            }
            "permission_required" -> {
                when (event) {
                    is OtaEvent.InstallPermissionGranted -> return ok(s.copy(state = "ready_to_install", reason = null, message = OtaCopy.copy("ready_to_install"), errorStage = null, canRetry = false, manualDownload = false))
                    is OtaEvent.InstallPermissionDenied -> return ok(failedState(s, "INSTALL_PERMISSION_REQUIRED", "install"))
                    is OtaEvent.InstallFail -> return ok(failedState(s, event.reason, "install"))
                    else -> return invalid(s)
                }
            }
            "awaiting_system_install", "awaiting_market_update" -> {
                if (event is OtaEvent.InstallReturn) {
                    if (event.installed) {
                        return ok(s.copy(state = "installed_pending_restart", progress = 100, reason = null, message = OtaCopy.copy("installed_pending_restart"), errorStage = null, canRetry = false, manualDownload = false))
                    }
                    return ok(s.copy(state = "cancelled", reason = "INSTALL_CANCELLED", message = OtaCopy.copy("install_cancelled"), errorStage = "install", canRetry = true, manualDownload = false))
                }
                return invalid(s)
            }
            "installed_pending_restart" -> {
                if (event is OtaEvent.Dismiss) return ok(idleFrom(s))
                return invalid(s)
            }
            "manual_download_opened" -> {
                if (event is OtaEvent.Dismiss) return ok(idleFrom(s))
                if (event is OtaEvent.CheckStart) return ok(idleFrom(s).copy(state = "checking", message = OtaCopy.copy("checking")))
                return invalid(s)
            }
            "failed" -> {
                when (event) {
                    is OtaEvent.Retry -> {
                        if (s.variant != null && (s.errorStage == "download" || s.errorStage == "verify") && s.platform == "android") {
                            return ok(downloadingState(s))
                        }
                        return ok(idleFrom(s).copy(state = "checking", message = OtaCopy.copy("checking")))
                    }
                    is OtaEvent.ManualDownloadOpened -> return ok(s.copy(state = "manual_download_opened", message = OtaCopy.copy("manual_opened"), errorStage = null, canRetry = false, manualDownload = true))
                    is OtaEvent.Dismiss -> return ok(idleFrom(s))
                    else -> return invalid(s)
                }
            }
            "blocked" -> {
                when (event) {
                    is OtaEvent.CheckStart -> return ok(idleFrom(s).copy(state = "checking", message = OtaCopy.copy("checking")))
                    is OtaEvent.ManualDownloadOpened -> return ok(s.copy(state = "manual_download_opened", message = OtaCopy.copy("manual_opened"), errorStage = null, canRetry = false, manualDownload = true))
                    is OtaEvent.Dismiss -> return ok(idleFrom(s))
                    else -> return invalid(s)
                }
            }
            "cancelled" -> {
                when (event) {
                    is OtaEvent.Retry -> {
                        if (s.variant != null && s.platform == "android") return ok(downloadingState(s))
                        return ok(idleFrom(s).copy(state = "checking", message = OtaCopy.copy("checking")))
                    }
                    is OtaEvent.Dismiss -> return ok(idleFrom(s))
                    is OtaEvent.ManualDownloadOpened -> return ok(s.copy(state = "manual_download_opened", message = OtaCopy.copy("manual_opened"), errorStage = null, canRetry = false, manualDownload = true))
                    else -> return invalid(s)
                }
            }
            else -> return invalid(s)
        }
    }
}
