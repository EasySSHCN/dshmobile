package com.dshmobile.app.ota

import com.dshmobile.app.BuildConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex

/** OTA 设置页/弹窗展示所需的全部 UI 状态（纯数据，Compose 收集）。 */
data class OtaUiState(
    val updateState: OtaUpdateState = OtaUpdateState(platform = "android"),
    val trustPending: Boolean = true,
    val trustKeyId: String = OtaConstants.PRODUCTION_KEY_ID,
    val currentVersion: String = OtaConstants.BASELINE_ANDROID_VERSION,
    val currentVersionCode: Long = OtaConstants.BASELINE_ANDROID_VERSION_CODE,
    /** 当前候选新版完整变体（update_available / blocked 带 variant 时用于展示/下载）。 */
    val variant: OtaVariant? = null,
    val prefs: OtaPrefs = OtaPrefs(),
    val lastCheckAtMs: Long = 0L,
    /** 手动检查发现新版 → 弹窗（自动检查不弹窗）。 */
    val showUpdateDialog: Boolean = false,
    /** 当前安装证书 pin 为 debug 自签 pin（测试模式标记，仅调试构建）。 */
    val certDebugPin: Boolean = false,
    /** 非状态机提示（如官网无法打开）。 */
    val notice: String = "",
) {
    val busy: Boolean
        get() = updateState.state == "checking" || updateState.state == "downloading" || updateState.state == "verifying"
}

/**
 * Android OTA 编排（纯 Kotlin + 平台端口；JVM 可测）：
 * 手动/自动检查（并发防重入）→ 下载（Wi-Fi 门/进度/取消/重试）→ size+SHA-256 →
 * 证书 pin（pending 阻断；debug 自签 pin 带标记）→ APK 包名/versionCode/versionName/签名校验 →
 * ready_to_install → 未知来源授权引导 → FileProvider + 系统安装器（用户确认；不静默、不强制重启）→
 * 返回后检测安装结果。
 */
class OtaManager(
    private val platform: OtaPlatform,
    private val trust: OtaTrustConfig = OtaTrustConfig.embedded(),
    private val scope: CoroutineScope,
    private val debugBuild: Boolean = BuildConfig.DEBUG,
    private val startupDelayMs: Long = OtaConstants.DEFAULT_STARTUP_CHECK_DELAY_MS,
) {
    private val _state = MutableStateFlow(
        OtaUiState(trustPending = trust.isPending, trustKeyId = trust.embeddedPublicKey?.keyId ?: OtaConstants.PRODUCTION_KEY_ID),
    )
    val state: StateFlow<OtaUiState> = _state.asStateFlow()

    private val checkMutex = Mutex()
    private val downloadMutex = Mutex()
    @Volatile private var downloadCancelled: Boolean = false
    @Volatile private var awaitingPermission: Boolean = false
    @Volatile private var awaitingInstallerReturn: Boolean = false
    @Volatile private var versionCodeAtInstallLaunch: Long = 0L
    @Volatile private var verifiedApkPath: String? = null
    private var launchedAtMs: Long = 0L
    @Volatile private var checkedThisLaunch: Boolean = false
    @Volatile private var started: Boolean = false

    // ------------------------------------------------------------------ lifecycle

    /** 启动后延迟一次到期判定（不阻塞 UI）；重复调用忽略。 */
    fun start() {
        if (started) return
        started = true
        launchedAtMs = platform.nowMs()
        scope.launch {
            ensureInstallId()
            refreshDevice()
            delay(startupDelayMs)
            onAutoTimer()
        }
    }

    /** 供测试/外部定时直接触发到期判定。 */
    suspend fun onAutoTimer() {
        if (checkMutex.isLocked) return
        val prefs = _state.value.prefs
        val last = if (prefs.lastCheckAtMs > 0) prefs.lastCheckAtMs else null
        val due = try {
            OtaRules.isAutoCheckDue(
                nowMs = platform.nowMs(), launchedAtMs = launchedAtMs, lastCheckAtMs = last,
                frequency = prefs.autoCheck, startupDelayMs = startupDelayMs, checkedThisLaunch = checkedThisLaunch,
            )
        } catch (_: IllegalArgumentException) {
            false
        }
        if (due) checkForUpdates(manual = false)
    }

    suspend fun refreshDevice() {
        val info = platform.deviceInfo()
        _state.update { it.copy(currentVersion = info.versionName, currentVersionCode = info.versionCode) }
    }

    /** 读取并规范化设置；安装 ID 缺失时生成并持久化（持久化失败保持为空 → 灰度保守未命中）。 */
    suspend fun ensureInstallId(): String {
        var prefs = platform.loadPrefs()
        if (prefs.installId.isEmpty()) {
            val id = OtaCrypto.newInstallId()
            val saved = try {
                platform.saveInstallId(id); true
            } catch (_: Exception) {
                false
            }
            prefs = if (saved) prefs.copy(installId = id) else prefs.copy(installId = "")
        }
        _state.update { it.copy(prefs = prefs, lastCheckAtMs = prefs.lastCheckAtMs) }
        return prefs.installId
    }

    // ------------------------------------------------------------------ state machine plumbing

    private fun applyEvent(event: OtaEvent): OtaTransition {
        var result: OtaTransition? = null
        _state.update { st ->
            val t = OtaStateMachine.transition(st.updateState, event)
            result = t
            if (t.ok) st.copy(updateState = t.state) else st
        }
        return result!!
    }

    // ------------------------------------------------------------------ check

    /** 手动/自动检查（并发防重入；失败绝不进入“已是最新版本”）。 */
    suspend fun checkForUpdates(manual: Boolean) {
        if (!checkMutex.tryLock()) return
        try {
            val current = _state.value.updateState.state
            if (current == "checking") return
            if (current == "downloading" || current == "verifying" || current == "ready_to_install" ||
                current == "permission_required" || current == "awaiting_system_install" || current == "installed_pending_restart"
            ) {
                if (!manual) return
                // 手动检查：不打断进行中的下载/安装流程之外的失败/阻断态；其余非检查态先复位。
                if (current != "downloading" && current != "verifying" && current != "ready_to_install" &&
                    current != "permission_required" && current != "awaiting_system_install"
                ) applyEvent(OtaEvent.Reset)
            }
            // 手动“检查更新”可从上一次失败/取消/发现新版态重新开始（先复位到 idle 再 CheckStart）。
            if (_state.value.updateState.state in listOf("failed", "cancelled", "update_available")) {
                applyEvent(OtaEvent.Reset)
            }
            if (!applyEvent(OtaEvent.CheckStart).ok) return
            _state.update { it.copy(notice = "", showUpdateDialog = false) }

            val prefs = platform.loadPrefs()
            _state.update { it.copy(prefs = prefs, lastCheckAtMs = prefs.lastCheckAtMs) }
            val installId = ensureInstallId()
            refreshDevice()
            val info = platform.deviceInfo()
            val device = OtaDevice(
                platform = "android",
                appId = info.appId,
                currentVersion = info.versionName,
                currentVersionCode = info.versionCode,
                abi = info.abi,
                minSdk = info.minSdk,
                installId = installId.takeIf { it.isNotEmpty() },
                betaEnabled = prefs.betaChannel,
            )
            val result: OtaCheckResult = when (val fetched = platform.fetchManifest()) {
                is OtaFetchResult.Failure -> fetched.result
                is OtaFetchResult.Ok -> OtaChecker.check(
                    manifestBytes = fetched.manifestBytes,
                    signatureBase64 = fetched.signatureBase64,
                    trust = trust,
                    device = device,
                    gatewayVersion = platform.gatewayVersion(),
                    observedVersionUnsupported = platform.observedVersionUnsupported(),
                    appVersion = info.versionName,
                    appVersionCode = info.versionCode,
                )
            }
            applyEvent(OtaEvent.CheckResult(result))
            _state.update { st ->
                st.copy(
                    variant = result.variant,
                    showUpdateDialog = manual && result.status == "UPDATE_AVAILABLE" && st.updateState.state == "update_available",
                )
            }
            // 0.3.0：auto 档下自动检查发现新版 → 自动进入下载（手动检查仍弹窗询问；confirm 档零回归）。
            if (result.status == "UPDATE_AVAILABLE" && _state.value.updateState.state == "update_available" &&
                OtaInstallLogic.shouldAutoDownload(prefs.installMode, manual)
            ) {
                startDownload()
            }
            checkedThisLaunch = true
            val now = platform.nowMs()
            _state.update { it.copy(lastCheckAtMs = now, prefs = it.prefs.copy(lastCheckAtMs = now)) }
            try {
                platform.saveLastCheckAt(now)
            } catch (_: Exception) {
                // 持久化失败不影响本次结果展示；下次启动按无记录重新判定。
            }
        } finally {
            checkMutex.unlock()
        }
    }

    // ------------------------------------------------------------------ download / verify / install

    /** 用户点击“下载并安装 / 立即更新”（不静默、不强制重启）。 */
    fun startDownload() {
        val t = applyEvent(OtaEvent.StartDownload)
        if (!t.ok) return
        _state.update { it.copy(showUpdateDialog = false, notice = "") }
        scope.launch { downloadInternal() }
    }

    fun cancelDownload() {
        downloadCancelled = true
    }

    private suspend fun downloadInternal() {
        if (!downloadMutex.tryLock()) return
        try {
            downloadCancelled = false
            val variant = _state.value.variant
            if (variant == null) {
                applyEvent(OtaEvent.DownloadFail("DOWNLOAD_FAILED"))
                return
            }
            val net = OtaRules.isDownloadAllowedOnNetwork(_state.value.prefs.wifiOnly, platform.networkType())
            if (!net.ok) {
                applyEvent(OtaEvent.DownloadFail(net.reason))
                return
            }
            val outcome = platform.downloadApk(
                variant = variant,
                onProgress = { pct -> applyEvent(OtaEvent.DownloadProgress(pct.toDouble())) },
                isCancelled = { downloadCancelled },
            )
            if (downloadCancelled && outcome !is OtaDownloadOutcome.Cancelled) {
                applyEvent(OtaEvent.DownloadCancel)
                return
            }
            val downloaded = when (outcome) {
                is OtaDownloadOutcome.Cancelled -> {
                    applyEvent(OtaEvent.DownloadCancel)
                    return
                }
                is OtaDownloadOutcome.Failure -> {
                    applyEvent(OtaEvent.DownloadFail(outcome.reason))
                    return
                }
                is OtaDownloadOutcome.Downloaded -> outcome
            }
            applyEvent(OtaEvent.DownloadComplete)

            val pkgCheck = OtaRules.verifyDownloadedPackage(downloaded.actualSize, downloaded.actualSha256, variant)
            if (!pkgCheck.ok) {
                platform.deleteApk(downloaded.filePath)
                applyEvent(OtaEvent.VerifyFail(pkgCheck.reason))
                return
            }
            val pin = OtaCertPinResolver.resolve(trust, platform.currentAppCertSha256(), debugBuild)
            if (pin !is OtaCertPin.Pinned) {
                platform.deleteApk(downloaded.filePath)
                applyEvent(OtaEvent.VerifyFail("ANDROID_SIGNING_CERT_PENDING"))
                return
            }
            val info = platform.inspectApk(downloaded.filePath)
            if (info.parseError) {
                platform.deleteApk(downloaded.filePath)
                applyEvent(OtaEvent.VerifyFail("ANDROID_APK_UNPARSEABLE"))
                return
            }
            val currentCode = platform.deviceInfo().versionCode
            if (variant.versionCode <= currentCode) {
                platform.deleteApk(downloaded.filePath)
                applyEvent(OtaEvent.VerifyFail("ANDROID_VERSION_CODE_MISMATCH"))
                return
            }
            val apkCheck = OtaRules.verifyAndroidPackage(
                variant = variant,
                expected = OtaExpectedApk(OtaConstants.DEFAULT_APP_ID, pin.fingerprint),
                actual = OtaActualApk(info.packageName, info.versionCode, info.versionName, info.signingCertSha256),
            )
            if (!apkCheck.ok) {
                platform.deleteApk(downloaded.filePath)
                applyEvent(OtaEvent.VerifyFail(apkCheck.reason))
                return
            }
            verifiedApkPath = downloaded.filePath
            _state.update { it.copy(certDebugPin = pin.debug) }
            applyEvent(OtaEvent.VerifyOk)
            installNow()
        } finally {
            downloadMutex.unlock()
        }
    }

    /** UI 点击“立即安装”：scope 内执行 installNow。 */
    fun install() {
        scope.launch { installNow() }
    }

    /** permission_required 状态：重新检查授权（已授权 → 继续安装；未授权 → 再次打开设置引导）。 */
    fun requestInstallPermissionAgain() {
        scope.launch {
            if (_state.value.updateState.state != "permission_required") return@launch
            if (platform.canRequestPackageInstalls()) {
                val t = applyEvent(OtaEvent.InstallPermissionGranted)
                if (t.ok) installNow()
            } else {
                awaitingPermission = true
                if (!platform.openUnknownSourcesSettings()) {
                    _state.update { it.copy(notice = OtaCopy.formatCopy("unknown_sources_settings_failed")) }
                }
            }
        }
    }

    /** ready_to_install → 检查未知来源权限（缺则引导设置）→ FileProvider 系统安装器。 */
    suspend fun installNow() {
        if (_state.value.updateState.state != "ready_to_install") return
        val path = verifiedApkPath
        if (path == null) {
            applyEvent(OtaEvent.InstallFail("INSTALLER_UNAVAILABLE"))
            return
        }
        if (!platform.canRequestPackageInstalls()) {
            applyEvent(OtaEvent.InstallPermissionRequired)
            awaitingPermission = true
            val opened = platform.openUnknownSourcesSettings()
            if (!opened) _state.update { it.copy(notice = OtaCopy.formatCopy("unknown_sources_settings_failed")) }
            return
        }
        launchInstaller(path)
    }

    private fun launchInstaller(path: String) {
        versionCodeAtInstallLaunch = platform.deviceInfo().versionCode
        // 0.3.0 auto 档：写待安装标记（目标 versionCode；安装后版本回核成功即清 0）。
        val targetCode = _state.value.variant?.versionCode ?: 0L
        if (OtaInstallLogic.shouldMarkPendingInstall(_state.value.prefs.installMode, targetCode)) {
            _state.update { it.copy(prefs = it.prefs.copy(pendingInstallVersionCode = targetCode)) }
            scope.launch {
                try { platform.savePendingInstallVersionCode(targetCode) } catch (_: Exception) {}
            }
        }
        val opened = platform.openSystemInstaller(path)
        if (!opened) {
            awaitingInstallerReturn = false
            applyEvent(OtaEvent.InstallFail("INSTALLER_UNAVAILABLE"))
            return
        }
        awaitingInstallerReturn = true
        applyEvent(OtaEvent.InstallStart)
    }

    /** MainActivity.onResume → 权限设置返回 / 系统安装器返回后的继续或结果判定。 */
    suspend fun onHostResume() {
        if (awaitingPermission) {
            awaitingPermission = false
            if (platform.canRequestPackageInstalls()) {
                val t = applyEvent(OtaEvent.InstallPermissionGranted)
                if (t.ok) installNow()
            } else {
                applyEvent(OtaEvent.InstallPermissionDenied)
            }
            return
        }
        if (awaitingInstallerReturn) {
            awaitingInstallerReturn = false
            val info = platform.deviceInfo()
            val installed = info.versionCode > versionCodeAtInstallLaunch
            applyEvent(OtaEvent.InstallReturn(installed))
            if (installed) {
                refreshDevice()
                // 0.3.0：安装后版本回核成功 → 清待安装标记；auto 档自动重开自身（同一 versionCode 仅一次，防循环）。
                val prefs = _state.value.prefs
                if (OtaInstallLogic.installVerified(prefs.pendingInstallVersionCode, info.versionCode)) {
                    _state.update { it.copy(prefs = it.prefs.copy(pendingInstallVersionCode = 0L)) }
                    try { platform.savePendingInstallVersionCode(0L) } catch (_: Exception) {}
                }
                if (OtaInstallLogic.shouldAutoRelaunch(prefs.installMode, true, info.versionCode, prefs.relaunchGuardVersionCode)) {
                    if (platform.relaunchSelf()) {
                        _state.update { it.copy(prefs = it.prefs.copy(relaunchGuardVersionCode = info.versionCode)) }
                        try { platform.saveRelaunchGuardVersionCode(info.versionCode) } catch (_: Exception) {}
                    }
                }
            }
        }
    }

    /** 失败/阻断/取消后的重试：下载/校验失败直接重新下载；其余回到检查。 */
    fun retry() {
        val st = _state.value.updateState
        when (st.state) {
            "failed", "cancelled" -> {
                val canRedownload = st.variant != null && st.platform == "android" &&
                    (st.state == "cancelled" || st.errorStage == "download" || st.errorStage == "verify")
                if (canRedownload) {
                    val t = applyEvent(OtaEvent.Retry)
                    if (t.ok && t.state.state == "downloading") scope.launch { downloadInternal() }
                } else {
                    applyEvent(OtaEvent.Reset)
                    scope.launch { checkForUpdates(manual = true) }
                }
            }
            "downloading", "verifying" -> {}
            else -> scope.launch { checkForUpdates(manual = true) }
        }
    }

    fun manualDownload() {
        val opened = platform.openOfficialDownloadPage()
        if (opened) {
            applyEvent(OtaEvent.ManualDownloadOpened)
            _state.update { it.copy(notice = "") }
        } else {
            _state.update { it.copy(notice = OtaCopy.formatCopy("browser_open_failed", mapOf("url" to OtaConstants.OFFICIAL_DOWNLOAD_PAGE_URL))) }
        }
    }

    fun dismiss() {
        applyEvent(OtaEvent.Dismiss)
        _state.update { it.copy(showUpdateDialog = false) }
    }

    fun dismissUpdateDialog() {
        _state.update { it.copy(showUpdateDialog = false) }
    }

    // ------------------------------------------------------------------ settings

    fun setAutoCheck(value: String) {
        val normalized = if (value in OtaConstants.AUTO_CHECK_FREQUENCIES) value else OtaConstants.DEFAULT_AUTO_CHECK
        _state.update { it.copy(prefs = it.prefs.copy(autoCheck = normalized)) }
        scope.launch {
            try {
                platform.saveAutoCheck(normalized)
            } catch (_: Exception) {
            }
        }
    }

    fun setWifiOnly(value: Boolean) {
        _state.update { it.copy(prefs = it.prefs.copy(wifiOnly = value)) }
        scope.launch {
            try {
                platform.saveWifiOnly(value)
            } catch (_: Exception) {
            }
        }
    }

    /** 0.3.0：安装模式 confirm/auto；非法值（含 auto_silent）归一化为 confirm。 */
    fun setInstallMode(value: String) {
        val normalized = OtaInstallLogic.normalizeInstallMode(value)
        _state.update { it.copy(prefs = it.prefs.copy(installMode = normalized)) }
        scope.launch {
            try {
                platform.saveInstallMode(normalized)
            } catch (_: Exception) {
            }
        }
    }

    fun setBetaChannel(value: Boolean) {
        _state.update { it.copy(prefs = it.prefs.copy(betaChannel = value)) }
        scope.launch {
            try {
                platform.saveBetaChannel(value)
            } catch (_: Exception) {
            }
        }
    }

    /** 清除本地数据：OTA 设置复位默认、状态复位 idle、重新生成安装 ID（与 Harmony 对齐）。 */
    suspend fun onLocalDataCleared() {
        applyEvent(OtaEvent.Reset)
        verifiedApkPath = null
        awaitingPermission = false
        awaitingInstallerReturn = false
        downloadCancelled = false
        _state.update {
            it.copy(
                updateState = OtaUpdateState(platform = "android"), variant = null,
                // 保留安装 ID 由 ensureInstallId 重新生成；安装模式等键随 clearLocalData 复位默认。
                prefs = OtaPrefs(),
                lastCheckAtMs = 0L, showUpdateDialog = false, certDebugPin = false, notice = "",
            )
        }
        ensureInstallId()
        refreshDevice()
    }
}
