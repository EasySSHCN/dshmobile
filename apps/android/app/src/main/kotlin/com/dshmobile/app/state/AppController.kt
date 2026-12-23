package com.dshmobile.app.state

import com.dshmobile.app.clipboard.ClipboardPort
import com.dshmobile.app.model.ChatImageRef
import com.dshmobile.app.model.ChatMessage
import com.dshmobile.app.model.FastPairingAutoConfirm
import com.dshmobile.app.model.GatewayResults
import com.dshmobile.app.model.ImageDraftLogic
import com.dshmobile.app.model.KeepaliveLogic
import com.dshmobile.app.model.MessageLogic
import com.dshmobile.app.model.MessageState
import com.dshmobile.app.model.PairingScreenModel
import com.dshmobile.app.model.PairingSubmit
import com.dshmobile.app.model.PickedImage
import com.dshmobile.app.model.ProjectedItem
import com.dshmobile.app.model.ReconnectLogic
import com.dshmobile.app.model.SessionGroup
import com.dshmobile.app.model.SessionGroupOptions
import com.dshmobile.app.model.SessionListLogic
import com.dshmobile.app.model.SessionSeen
import com.dshmobile.app.model.SessionTexts
import com.dshmobile.app.model.SessionView
import com.dshmobile.app.model.SeqCursor
import com.dshmobile.app.model.UnreadLogic
import com.dshmobile.app.model.VoiceSendMachine
import com.dshmobile.app.net.RemoteError
import com.dshmobile.app.security.SecretVaultException
import com.dshmobile.app.security.SecretVaultMessages
import com.dshmobile.app.settings.AppSettings
import com.dshmobile.core.ProtocolException
import com.dshmobile.core.common.UserMessages
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.pairing.DeviceIdentity
import com.dshmobile.core.pairing.PairingLogic
import com.dshmobile.core.pairing.PairingScanLogic
import com.dshmobile.core.settings.HiddenSessionMeta
import com.dshmobile.core.settings.HiddenSessions
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import java.security.SecureRandom
import java.util.concurrent.CompletableFuture
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** 配对页运行态（配对状态机 + 扫码/粘贴提示；不保存任何秘密到磁盘）。 */
data class PairingUiState(
    /** idle / starting / waiting_host / sas / confirming / done / failed */
    val state: String = "idle",
    val sas: String = "",
    val hostFp: String = "",
    val error: String = "",
    val remainingSec: Int = 0,
    val deadlineMs: Long = 0L,
    val scanning: Boolean = false,
    val scanNotice: String = "",
    val scanNoticeIsError: Boolean = false,
    val inviteText: String = "",
    val codeInput: String = "",
    val codePreview: String = "",
    /** 本次邀请要求本机确认门（禁用快速配对自动确认，需先在电脑端卡片确认）。 */
    val localConfirmRequired: Boolean = false,
)

data class AppUiState(
    val appVersion: String = "0.3.0",
    val ready: Boolean = false,
    val paired: Boolean = false,
    val deviceName: String = "DSH Phone",
    val deviceId: String = "",
    val hostFingerprint: String = "",
    val relayUrl: String = "",
    /** disconnected / connecting / open(handshaking) / authenticated / reconnecting / offline / error */
    val connection: String = "disconnected",
    /** 0.3.0 保活二期：最近一次 hs finish/e2e 实证时间戳（0=无实证，永不绿）；同时用于"上次在线"。 */
    val lastEvidenceAtMs: Long = 0L,
    val errorText: String = "",
    val settings: AppSettings = AppSettings(),
    val hiddenSessions: List<HiddenSessionMeta> = emptyList(),
    val pairing: PairingUiState = PairingUiState(),
    // 会话列表
    val sessions: List<SessionView> = emptyList(),
    val sessionsLoading: Boolean = false,
    val sessionsError: String = "",
    val nextCursor: String = "",
    val sessionsLegacy: Boolean = false,
    val sessionsArchiveSupportedKnown: Boolean = false,
    val sessionsArchiveSupported: Boolean = true,
    val sessionQuery: String = "",
    val expandedGroups: List<String> = emptyList(),
    val archiveInFlightId: String = "",
    val unreadableIds: List<String> = emptyList(),
    /** 会话未读增量（sessionId → 未读数；>0 时列表显示红点 + 标题加粗）。 */
    val unreadCounts: Map<String, Int> = emptyMap(),
    // 会话详情
    val currentSessionId: String = "",
    val currentSessionArchived: Boolean = false,
    val messages: List<ChatMessage> = emptyList(),
    val historyLoading: Boolean = false,
    val historyHasMore: Boolean = false,
    val historyBeforeSeq: Long = -1L,
    val imageData: Map<String, String> = emptyMap(),
    val tts: TtsUiStatus = TtsUiStatus(),
    val ttsProbeText: String = "",
) {
    val archiveMode: String get() = SessionListLogic.archiveModeFor(settings.showActiveSessions, settings.showArchivedSessions)
    val scope: String get() = SessionListLogic.normalizeWorkspaceScope(settings.workspaceScope)
    val hiddenIds: List<String> get() = SessionListLogic.hiddenSessionIds(hiddenSessions)
    val pairingBusy: Boolean get() = pairing.state == "starting" || pairing.state == "waiting_host" || pairing.state == "sas" || pairing.state == "confirming"

    fun visibleGroups(): List<SessionGroup> = SessionListLogic.buildSessionGroups(
        sessions,
        SessionGroupOptions(hiddenIds, scope, sessionQuery, expandedGroups),
    )

    /** 列表空态文案（0.2.1 统一判定；空串表示不显示空态）。 */
    fun emptyText(): String {
        val groups = visibleGroups()
        val visibleCount = groups.sumOf { it.totalCount }
        return SessionListLogic.sessionListEmptyText(
            sessions.size, visibleCount, SessionListLogic.countHiddenInList(sessions, hiddenIds),
            sessionsLoading, sessionsError, sessionQuery, scope, archiveMode, paired,
        )
    }

    fun archiveHint(): String = SessionListLogic.sessionArchiveUnavailableText(
        sessionsArchiveSupportedKnown, sessionsArchiveSupported, archiveMode,
    )

    /** 0.3.0 四态状态点判定（绿点锚定 e2e 实证时间戳；PC 离线不伪装在线）。 */
    fun connectionStatus(nowMs: Long): String =
        KeepaliveLogic.connectionStatusState(connection, lastEvidenceAtMs, nowMs)
}

/** 归档调用结果（UI 用它 toast；失败时无本地副作用）。 */
data class ArchiveOutcome(val ok: Boolean, val message: String)

/**
 * 应用状态控制器（纯 Kotlin + 协程；不依赖 Android，可由 JVM 测试用内存端口驱动）。
 * 所有状态变更都走 StateFlow；配对/网络回调在后台线程更新，Compose 侧 collectAsState。
 */
class AppController(
    private val settings: SettingsPort,
    private val secure: SecurePort,
    private val device: DevicePort,
    private val pairing: PairingPort,
    private val tts: TtsPort,
    private val clipboard: ClipboardPort,
    /** 新消息提示音端口（生产 = NotificationSound；测试 = 记录调用假实现）。 */
    private val sound: SoundPort = SoundPort {},
    private val now: () -> Long = { System.currentTimeMillis() },
    private val appVersion: String = "0.3.0",
    private val scope: kotlinx.coroutines.CoroutineScope =
        kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default),
    /** relay URL 策略：默认 STRICT（仅 wss://）；debug-only 本地传输由 AppViewModel 传入 DEBUG_LOCALHOST_WS。 */
    private val relayUrlPolicy: com.dshmobile.core.relay.RelayUrlPolicy = com.dshmobile.core.relay.RelayUrlPolicy.STRICT,
    /** 配对后首连延迟与认证重试退避的定时器；JVM 测试注入可控虚拟时钟。 */
    private val connectTimer: ConnectTimer = defaultConnectTimer(),
) {
    val pairingScreen: PairingScreenModel = PairingScreenModel(clipboard, relayUrlPolicy)

    /**
     * 0.2.2 快速配对（自动确认 SAS）状态机：只在显式配对提交时 begin 快照开关；SAS 出现后 1200ms 自动确认一次。
     * 定时器复用注入的 connectTimer（生产 = 守护调度线程；测试 = ManualTimer 假时钟，不真实 sleep）。
     */
    private val fastPairAutoConfirm: FastPairingAutoConfirm = FastPairingAutoConfirm(connectTimer)

    /** 配对页口令输入可用性（使用与提交/解析一致的 relay URL 策略）。 */
    fun pairingCodeInputEnabled(inviteText: String, now: Long): Boolean =
        com.dshmobile.core.pairing.PairingScanLogic.classifyPairPayload(inviteText, now, relayUrlPolicy)
            .let { it.ok && it.version == 2 }

    private val _state = MutableStateFlow(AppUiState(appVersion = appVersion))
    val state: StateFlow<AppUiState> = _state.asStateFlow()

    private val random = SecureRandom()
    /**
     * 配对句柄/代次守卫：PairingPort 可异步在工作线程启动并回调，旧代次的迟到回调必须忽略；
     * 终态（paired/failed/timeout/cancel）递增代次并清空句柄，避免迟到回调覆盖新状态或误滚。
     */
    private val pairingLock = Any()
    private var pairingGen: Int = 0
    @Volatile
    private var pairingHandle: PairingHandle? = null
    private var listSeq: Int = 0
    /** 历史请求代次：openSession/loadEarlierMessages 递增；旧响应不得覆盖当前会话游标/加载态。 */
    private var historyRequestSeq: Int = 0
    /** 最新信息刷新（自动/手动下拉/头部）防重入：同一时刻只允许一个 refreshLatestMessages 在途。 */
    private val latestRefreshInFlight = java.util.concurrent.atomic.AtomicBoolean(false)
    private var inited: Boolean = false

    // 0.2.4 同步（Android 对齐 Harmony）：未读/提示音状态。readCursors = 已读位点；seqCursors = 已见最新 seq。
    private val unreadLock = Any()
    private var readCursors: List<com.dshmobile.app.model.ReadCursor> = emptyList()
    private var seqCursors: List<SeqCursor> = emptyList()
    /** 当前可见的会话详情页（列表页为空）；用于已读推进与 r4 自动朗读页面门。 */
    @Volatile
    private var detailVisibleSessionId: String = ""
    // 列表差量 → 只读重拉历史（最新页）队列
    private val itemSyncLock = Any()
    private var itemSyncSeen: List<SessionSeen> = emptyList()
    private val itemSyncPending = ArrayDeque<String>()
    private var itemSyncInFlight: Boolean = false

    // 设备通道连接控制（防重入/代次/配对阶段暂停/配对后首连恢复窗口）
    private val connectLock = Any()
    @Volatile private var connectGen: Int = 0
    @Volatile private var connectInFlight: Boolean = false
    @Volatile private var connectTask: ConnectTask? = null
    @Volatile private var connectTaskSeq: Int = 0
    @Volatile private var deviceAuthRecovery: Boolean = false
    @Volatile private var deviceAuthRetries: Int = 0
    /** 配对页可见：设备通道暂停自动连接，直到配对完成或退出配对页。 */
    @Volatile private var pairingActive: Boolean = false
    /** 配对进行中（starting/waiting_host/sas/confirming）：禁止任何设备通道连接。 */
    @Volatile private var pairingInFlight: Boolean = false

    // ------------------------------------------------------------------ init / connection

    suspend fun init() {
        if (inited) return
        inited = true
        try {
            val s = settings.snapshot()
            synchronized(unreadLock) {
                readCursors = UnreadLogic.parseReadPositions(s.readPositionsJson)
                seqCursors = UnreadLogic.parseSeqCursors(s.seqCursorsJson)
            }
            device.setKeepaliveMode(s.keepaliveMode)
            val hidden = settings.loadHidden()
            val identity = secure.loadOrCreateDeviceIdentity(s.deviceName)
            val record = secure.loadPairedRecord()
            _state.update {
                it.copy(
                    ready = true, paired = record != null, deviceName = identity.name, settings = s, hiddenSessions = hidden,
                    deviceId = record?.deviceId ?: "", hostFingerprint = record?.hostFingerprint ?: "",
                    relayUrl = record?.relayUrl ?: "", connection = "disconnected",
                )
            }
            // 未配对/无有效记录不发起设备通道连接；已有记录的启动连接由 connectDevice 统一做
            // 防重入与配对页暂停守卫。
            if (record != null) connectDevice()
        } catch (e: Exception) {
            val msg = if (e is SecretVaultException) SecretVaultMessages.userMessage(e.reason) else "本机安全存储不可用，请重新配对"
            _state.update { it.copy(ready = true, paired = false, errorText = msg) }
        }
    }

    /**
     * 手动/启动连接入口：未配对、配对页可见、配对进行中、已有待执行连接/进行中/已就绪连接时忽略。
     * 取消未执行的自动重试与恢复窗口（对齐 Harmony connectDevice）。
     */
    fun connectDevice() {
        val record = secure.loadPairedRecord()
        if (record == null) {
            _state.update { it.copy(paired = false, connection = "disconnected") }
            return
        }
        if (pairingActive || pairingInFlight) return
        val st = _state.value
        if (connectInFlight || connectTask != null || ReconnectLogic.isLiveDeviceConnectionState(st.connection)) return
        cancelConnectTask()
        val gen = synchronized(connectLock) {
            deviceAuthRecovery = false
            deviceAuthRetries = 0
            ++connectGen
        }
        startDeviceConnect(gen)
    }

    /** 配对页可见：暂停设备通道（取消待执行连接并断开既有连接），直到配对完成/退出配对页。 */
    fun onPairingPageEnter() {
        pairingActive = true
        pauseDeviceForPairing()
    }

    /** 配对开始前暂停设备通道；不发起任何新连接。 */
    private fun pauseDeviceForPairing() {
        cancelConnectTask()
        synchronized(connectLock) {
            ++connectGen
            deviceAuthRecovery = false
            deviceAuthRetries = 0
        }
        if (_state.value.connection != "disconnected") {
            try { device.disconnect() } catch (_: Exception) {}
            _state.update { it.copy(connection = "disconnected", errorText = "") }
        }
    }

    private fun startDeviceConnect(gen: Int) {
        if (gen != connectGen || !_state.value.paired || pairingActive || pairingInFlight) return
        synchronized(connectLock) {
            if (connectInFlight) return
            connectInFlight = true
        }
        try {
            val record = secure.loadPairedRecord()
            if (record == null) {
                _state.update { it.copy(paired = false, connection = "disconnected") }
                return
            }
            _state.update { it.copy(connection = "connecting", errorText = "") }
            device.connect(record, { secure.loadOrCreateDeviceIdentity(_state.value.deviceName) }, object : DevicePortCallbacks {
                override fun onConnection(state: String, detail: String) = handleDeviceConnection(gen, state, detail)
                override fun onError(code: String, message: String) = handleDeviceError(gen, code, message)
            })
        } catch (e: Exception) {
            if (gen == connectGen) handleDeviceConnection(gen, "error", "connect failed")
        } finally {
            synchronized(connectLock) { connectInFlight = false }
        }
    }

    private fun handleDeviceConnection(gen: Int, state: String, detail: String) {
        if (gen != connectGen) return
        val mapped = when (state) {
            "handshaking", "open" -> "open"
            "authenticated" -> "authenticated"
            "connecting" -> "connecting"
            "reconnecting" -> "reconnecting"
            "offline" -> "offline"
            "error" -> "error"
            else -> "disconnected"
        }
        if (deviceAuthRecovery) {
            when {
                state == "authenticated" -> {
                    cancelConnectTask()
                    synchronized(connectLock) {
                        deviceAuthRecovery = false
                        deviceAuthRetries = 0
                    }
                    _state.update { it.copy(connection = "authenticated", lastEvidenceAtMs = now(), errorText = "") }
                    scope.launch { onAuthenticated() }
                    return
                }
                ReconnectLogic.isRevokedDeviceOffline(state, detail) -> {
                    // 4001：设备被吊销/顶替，明确报错且不重试
                    cancelConnectTask()
                    synchronized(connectLock) {
                        deviceAuthRecovery = false
                        deviceAuthRetries = 0
                    }
                    _state.update { it.copy(connection = mapped, errorText = ReconnectLogic.DEVICE_AUTH_FAILED_TEXT) }
                    return
                }
                ReconnectLogic.isTransientDeviceAuthOffline(state, detail) -> {
                    val retryDone = synchronized(connectLock) { deviceAuthRetries }
                    if (ReconnectLogic.shouldRetryDeviceAuth(retryDone)) {
                        val delay = ReconnectLogic.deviceAuthRetryDelayMs(retryDone)
                        val retryGen = synchronized(connectLock) {
                            deviceAuthRetries = retryDone + 1
                            connectGen
                        }
                        // 重试期间保持“正在连接…”，不显示认证失败错误
                        _state.update { it.copy(connection = "connecting", errorText = "") }
                        scheduleConnectTask(delay) {
                            if (retryGen == connectGen && deviceAuthRecovery && !pairingActive && !pairingInFlight) {
                                startDeviceConnect(retryGen)
                            }
                        }
                        return
                    }
                    // 重试耗尽：结束恢复窗口，明确报错（不无限循环）
                    cancelConnectTask()
                    synchronized(connectLock) {
                        deviceAuthRecovery = false
                        deviceAuthRetries = 0
                    }
                    _state.update { it.copy(connection = mapped, errorText = ReconnectLogic.DEVICE_AUTH_FAILED_TEXT) }
                    return
                }
                // terminal close 会先回调 disconnected(code 1008) 再回调 offline(terminal...)；
                // 恢复窗口内忽略这个过渡态，等 offline 分支统一决定重试/终态。
                state == "disconnected" -> return
                state == "offline" || state == "error" -> {
                    synchronized(connectLock) {
                        deviceAuthRecovery = false
                        deviceAuthRetries = 0
                    }
                }
            }
        }
        val previous = _state.value.connection
        if (mapped == "authenticated") {
            _state.update { st -> st.copy(connection = mapped, lastEvidenceAtMs = now()) }
            if (previous != "authenticated") {
                // 实证恢复：清持久化的「首次断开」时间（档位窗口重新起算）。
                scope.launch { try { settings.setKeepaliveFirstDisconnectAt(0L) } catch (_: Exception) {} }
            }
            scope.launch { onAuthenticated() }
        } else {
            _state.update { st -> st.copy(connection = mapped) }
            if (previous == "authenticated" && mapped in listOf("offline", "disconnected", "error", "reconnecting")) {
                // 首次断开：持久化起始时间供档位上限/WorkManager 窗口判定（不伪造在线）。
                if (KeepaliveLogic.normalizeKeepaliveMode(_state.value.settings.keepaliveMode) != KeepaliveLogic.MODE_OFF) {
                    val at = now()
                    scope.launch { try { settings.setKeepaliveFirstDisconnectAt(at) } catch (_: Exception) {} }
                }
            }
        }
    }

    /** 前台回到 App（MainActivity.onResume）：重置档位窗口；非 off 档且当前未连接时重新发起连接。 */
    fun onHostResume() {
        device.resetKeepaliveWindow()
        val st = _state.value
        if (st.paired && !pairingActive && !pairingInFlight &&
            KeepaliveLogic.normalizeKeepaliveMode(st.settings.keepaliveMode) != KeepaliveLogic.MODE_OFF &&
            (st.connection == "offline" || st.connection == "disconnected")
        ) {
            connectDevice()
        }
    }

    private fun handleDeviceError(gen: Int, code: String, message: String) {
        if (gen != connectGen) return
        if (deviceAuthRecovery && ReconnectLogic.isRetryableDeviceAuthCode(code)) {
            // 配对后首连瞬时 unauthenticated：由 offline 1008 分支统一退避重试，不立即显示错误
            return
        }
        _state.update { st -> if (st.errorText == message) st else st.copy(errorText = message) }
    }

    private fun scheduleConnectTask(delayMs: Long, action: () -> Unit) {
        synchronized(connectLock) {
            connectTask?.cancel()
            connectTask = null
            val seq = ++connectTaskSeq
            connectTask = connectTimer.schedule(delayMs) {
                val run = synchronized(connectLock) {
                    if (seq != connectTaskSeq) false else {
                        connectTask = null
                        true
                    }
                }
                if (run) action()
            }
        }
    }

    private fun cancelConnectTask() {
        synchronized(connectLock) {
            connectTaskSeq++
            connectTask?.cancel()
            connectTask = null
        }
    }

    /** 解绑/轮换/清数据：作废所有在途连接、定时器与恢复窗口。 */
    private fun resetConnectControl() {
        cancelConnectTask()
        synchronized(connectLock) {
            ++connectGen
            connectInFlight = false
            deviceAuthRecovery = false
            deviceAuthRetries = 0
        }
        pairingInFlight = false
    }

    /** 配对 finish 后首连：先等 800ms 让 relay/bridge device_register 生效，再发起设备通道连接。 */
    private fun schedulePostPairConnect() {
        cancelConnectTask()
        val gen = synchronized(connectLock) {
            ++connectGen
            deviceAuthRecovery = true
            deviceAuthRetries = 0
            connectGen
        }
        _state.update { it.copy(connection = "connecting", errorText = "") }
        scheduleConnectTask(ReconnectLogic.POST_PAIR_CONNECT_DELAY_MS) {
            if (gen == connectGen && deviceAuthRecovery && !pairingActive && !pairingInFlight) {
                startDeviceConnect(gen)
            }
        }
    }

    /** E2E 就绪：重置旧网关探测并刷新列表（保留当前 query/范围/归档开关）。 */
    private suspend fun onAuthenticated() {
        _state.update { it.copy(sessionsLegacy = false, sessionsArchiveSupportedKnown = false, sessionsArchiveSupported = true) }
        if (_state.value.archiveMode != "none") refreshSessions(true)
    }

    // ------------------------------------------------------------------ settings

    fun setShowActive(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(showActiveSessions = value)) }
        scope.launch { settings.setShowActiveSessions(value); afterFilterSettingChange() }
    }

    fun setShowArchived(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(showArchivedSessions = value)) }
        scope.launch { settings.setShowArchivedSessions(value); afterFilterSettingChange() }
    }

    fun setWorkspaceScope(value: String) {
        val s = SessionListLogic.normalizeWorkspaceScope(value)
        _state.update { it.copy(settings = it.settings.copy(workspaceScope = s), nextCursor = "") }
        scope.launch { settings.setWorkspaceScope(s); afterFilterSettingChange() }
    }

    private suspend fun afterFilterSettingChange() {
        if (!_state.value.paired) return
        if (_state.value.archiveMode == "none") {
            listSeq++
            _state.update { it.copy(sessionsLoading = false, sessions = emptyList(), nextCursor = "", sessionsError = "") }
        } else if (device.isReady()) {
            refreshSessions(true)
        }
    }

    fun setVoiceMode(value: String) {
        val mode = when (value) { "pc_offline", "phone_offline", "online" -> value; else -> "pc_offline" }
        _state.update { it.copy(settings = it.settings.copy(voiceMode = mode)) }
        scope.launch { settings.setVoiceMode(mode) }
    }

    fun setTtsReadMode(value: String) {
        val mode = if (value == "off" || value == "manual" || value == "auto") value else "manual"
        _state.update { it.copy(settings = it.settings.copy(ttsReadMode = mode)) }
        scope.launch { settings.setTtsReadMode(mode) }
    }

    fun setDiagnosticLogging(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(diagnosticLogging = value)) }
        scope.launch { settings.setDiagnosticLogging(value) }
    }

    fun setDemoMode(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(demoMode = value)) }
        scope.launch { settings.setDemoMode(value) }
    }

    /** 0.3.0 vc11 锁定竖屏开关（默认开；立即更新 UI 状态并持久化；MainActivity 监听状态应用窗口方向）。 */
    fun setPortraitLockEnabled(value: Boolean) {
        val normalized = com.dshmobile.app.model.OrientationLogic.normalizePortraitLockEnabled(value)
        _state.update { it.copy(settings = it.settings.copy(portraitLockEnabled = normalized)) }
        scope.launch { settings.setPortraitLockEnabled(normalized) }
    }

    /** 匿名使用统计（opt-in 默认关）：立即写 UI 状态并持久化；开启时同时落去抖基线（now + 当前版本）。 */
    fun setStatsEnabled(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(statsEnabled = value)) }
        scope.launch { settings.setStatsEnabled(value, now(), appVersion) }
    }

    /** 统计/反馈 API 基地址（默认 https://dshplug.cn；非法值回退默认）。 */
    fun setStatsApiBaseUrl(raw: String) {
        val base = com.dshmobile.app.model.StatsLogic.effectiveApiBase(raw)
        _state.update { it.copy(settings = it.settings.copy(statsApiBaseUrl = base)) }
        scope.launch { settings.setStatsApiBaseUrl(base) }
    }

    /** 新消息提示音开关（默认开；立即写 UI 状态并持久化；与自动朗读相互独立）。 */
    fun setNewMessageSoundEnabled(value: Boolean) {
        val normalized = UnreadLogic.normalizeNewMessageSoundEnabled(value)
        _state.update { it.copy(settings = it.settings.copy(newMessageSoundEnabled = normalized)) }
        scope.launch { settings.setNewMessageSoundEnabled(normalized) }
    }

    /**
     * 快速配对（自动确认 SAS）开关：默认关闭，立即写 UI 状态并持久化。
     * 仅影响之后新发起的显式配对（进行中的本次使用提交时快照，不受切换影响）。
     */
    fun setFastPairingAutoConfirm(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(fastPairingAutoConfirm = value)) }
        scope.launch { settings.setFastPairingAutoConfirm(value) }
    }

    /** 0.3.0 保活二期：档位设置（off/hours/days/weeks/always；非法 → off 保守），并注入 RelayClient。 */
    fun setKeepaliveMode(value: String) {
        val normalized = KeepaliveLogic.normalizeKeepaliveMode(value)
        _state.update { it.copy(settings = it.settings.copy(keepaliveMode = normalized)) }
        device.setKeepaliveMode(normalized)
        scope.launch { settings.setKeepaliveMode(normalized) }
    }

    /** 耗电提示一次性确认（仅 weeks/always 前台服务需要；独立持久化）。 */
    fun setKeepaliveServiceConsent(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(keepaliveServiceConsent = value)) }
        scope.launch { settings.setKeepaliveServiceConsent(value) }
    }

    suspend fun unpair() {
        device.disconnect()
        resetConnectControl()
        secure.erasePairingOnly()
        cancelPairingHandle()
        historyRequestSeq++
        _state.update { it.copy(paired = false, connection = "disconnected", currentSessionId = "", currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, sessions = emptyList(), nextCursor = "", sessionsError = "", sessionQuery = "", deviceId = "", hostFingerprint = "", relayUrl = "", errorText = "", pairing = PairingUiState(), unreadCounts = emptyMap()) }
        resetItemSync()
    }

    suspend fun rotateKeys() {
        device.disconnect()
        resetConnectControl()
        val name = _state.value.settings.deviceName
        secure.rotateDeviceIdentity(name)
        secure.erasePairingOnly()
        cancelPairingHandle()
        historyRequestSeq++
        _state.update { it.copy(paired = false, connection = "disconnected", currentSessionId = "", currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, sessions = emptyList(), nextCursor = "", sessionsError = "", sessionQuery = "", deviceId = "", hostFingerprint = "", relayUrl = "", errorText = "", pairing = PairingUiState(), unreadCounts = emptyMap()) }
        resetItemSync()
    }

    suspend fun clearLocalData() {
        device.disconnect()
        resetConnectControl()
        tts.stop()
        cancelPairingHandle()
        try { secure.eraseAll() } catch (_: Exception) {}
        settings.clearLocalData()
        try { secure.loadOrCreateDeviceIdentity(_state.value.settings.deviceName) } catch (_: Exception) {}
        historyRequestSeq++
        synchronized(unreadLock) {
            readCursors = emptyList()
            seqCursors = emptyList()
        }
        detailVisibleSessionId = ""
        resetItemSync()
        _state.update { it.copy(paired = false, connection = "disconnected", currentSessionId = "", currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, imageData = emptyMap(), sessions = emptyList(), nextCursor = "", sessionsError = "", sessionQuery = "", expandedGroups = emptyList(), sessionsLegacy = false, sessionsArchiveSupportedKnown = false, sessionsArchiveSupported = true, hiddenSessions = emptyList(), settings = AppSettings(), deviceId = "", hostFingerprint = "", relayUrl = "", errorText = "", pairing = PairingUiState(), unreadableIds = emptyList(), unreadCounts = emptyMap()) }
    }

    // ------------------------------------------------------------------ pairing

    private fun pairHostFp(raw: String): String = try {
        (MiniJson.parse(raw.trim()) as? JsonObject)?.let { (it["hostFp"] as? JsonString)?.value } ?: ""
    } catch (_: Exception) { "" }

    private fun pushPairing(extra: (PairingUiState) -> PairingUiState = { it }) {
        val ps = pairingScreen
        _state.update { st ->
            st.copy(
                pairing = extra(
                    st.pairing.copy(
                        inviteText = ps.inviteText, codeInput = ps.codeInput, codePreview = ps.codePreview(),
                        scanNotice = ps.notice, scanNoticeIsError = ps.noticeIsError, scanning = ps.scanning,
                    ),
                ),
            )
        }
    }

    fun onScanStarted() {
        pairingScreen.setScanning(true)
        pushPairing()
    }

    /** 扫码页返回：raw 非空=解码成功；error 非空=取消/权限/超时/失败。 */
    fun onScanResult(raw: String?, error: String?) {
        if (raw != null) {
            val submit = pairingScreen.onScannedRaw(raw, now())
            pushPairing()
            if (submit != null) submitPairing(submit)
        } else {
            pairingScreen.onScanError(error)
            pushPairing()
        }
    }

    fun onPasteClicked() {
        pairingScreen.pasteFromClipboard(now())
        pushPairing()
    }

    fun onPastedText(raw: String) {
        pairingScreen.onPastedRaw(raw, now())
        pushPairing()
    }

    fun onInviteTextChange(text: String) {
        pairingScreen.onInviteTextChange(text)
        pushPairing()
    }

    fun onCodeChange(value: String) {
        val submit = pairingScreen.onCodeChange(value, now(), _state.value.pairingBusy)
        pushPairing()
        if (submit != null) submitPairing(submit)
    }

    fun submitFromScreen() {
        val submit = pairingScreen.submit(now(), _state.value.pairingBusy)
        pushPairing()
        if (submit != null) submitPairing(submit)
    }

    /** 取消当前配对句柄并推进代次（终态/退出/重试/解绑共用）；旧代次迟到回调将被忽略。 */
    private fun cancelPairingHandle() {
        fastPairAutoConfirm.onCancelOrFailure()
        val h = synchronized(pairingLock) {
            pairingGen++
            val cur = pairingHandle
            pairingHandle = null
            cur
        }
        try { h?.cancel() } catch (_: Exception) {}
    }

    /**
     * 当前代次仍有效时占用终态（递增代次、清空句柄）；旧代次/迟到回调返回 false，调用方必须忽略。
     * cancelHandle=true 用于失败/超时（关闭传输）；配对成功时控制器已 finish，无需再 cancel。
     */
    private fun claimPairingTerminal(gen: Int, cancelHandle: Boolean): Boolean {
        val h = synchronized(pairingLock) {
            if (gen != pairingGen) return false
            pairingGen++
            val cur = pairingHandle
            pairingHandle = null
            cur
        }
        if (cancelHandle) {
            fastPairAutoConfirm.onCancelOrFailure()
            try { h?.cancel() } catch (_: Exception) {}
        }
        return true
    }

    fun retryPairing() {
        cancelPairingHandle()
        pairingScreen.resetAutoSubmit()
        _state.update { it.copy(pairing = it.pairing.copy(state = "idle", sas = "", error = "", remainingSec = 0, deadlineMs = 0)) }
        val submit = pairingScreen.submit(now(), false)
        pushPairing()
        if (submit != null) submitPairing(submit)
    }

    fun cancelPairing() {
        cancelPairingHandle()
        pairingInFlight = false
        _state.update { it.copy(pairing = it.pairing.copy(state = "idle", sas = "", error = "", remainingSec = 0, deadlineMs = 0)) }
        pushPairing()
    }

    /**
     * 用户点「一致，确认配对」：先取消未触发的自动确认定时器（按其动作，避免重复 confirm），
     * 再走原确认动作与状态迁移（sas → confirming，清空 SAS）。
     */
    fun confirmSas() {
        if (_state.value.pairing.state != "sas") return
        fastPairAutoConfirm.onManualConfirm()
        sendPairingSasConfirm(expectedGen = null)
    }

    /**
     * 自动/手动共用的原确认动作：只在同一配对代次且仍处于 sas 时原子迁移到 confirming 并调用
     * [PairingHandle.confirmSas]（原 device_confirm 发送逻辑/顺序不变，不重试、不绕过校验）。
     * expectedGen 非空（自动确认）时额外校验配对代次与确认截止时间（过期不自动确认）。
     */
    private fun sendPairingSasConfirm(expectedGen: Int?): Boolean {
        val claim: Pair<Boolean, PairingHandle?> = synchronized(pairingLock) {
            if (expectedGen != null && expectedGen != pairingGen) return@synchronized (false to null)
            val st = _state.value
            if (st.pairing.state != "sas") return@synchronized (false to null)
            if (expectedGen != null && st.pairing.deadlineMs > 0L && now() >= st.pairing.deadlineMs) return@synchronized (false to null)
            _state.update { it.copy(pairing = it.pairing.copy(state = "confirming", sas = "")) }
            true to pairingHandle
        }
        if (!claim.first) return false
        try {
            claim.second?.confirmSas()
        } catch (_: Exception) {
        }
        pushPairing()
        return true
    }

    /**
     * SAS 已就绪：仅当本次提交快照为「显式 + 开关开启」时，由状态机在 1200ms 透明展示后触发一次自动确认；
     * 触发时再次校验配对代次/状态/截止时间，任何取消/手动确认/失败/超时/过期都会使定时器失效。
     * restart=true 用于 UI 已把 SAS 卡片真正画到屏幕上后的重新计时（只推迟、不提前）。
     */
    private fun armFastPairAutoConfirm(gen: Int, restart: Boolean = false) {
        val onAutoConfirm: () -> Unit = label@{
            if (!synchronized(pairingLock) { gen == pairingGen }) return@label
            sendPairingSasConfirm(expectedGen = gen)
        }
        if (restart) fastPairAutoConfirm.onSasDisplayed(onAutoConfirm) else fastPairAutoConfirm.onSasShown(onAutoConfirm)
    }

    /**
     * 配对页已把 SAS 卡片真正显示在屏幕上（PairingScreen 在状态卡片布局/绘制完成后回调）：
     * 从此刻重新计满 SAS_VISIBLE_MS 再自动确认（只推迟、不提前；仍只自动确认一次）。
     * 仅当仍处于本次 sas 状态且 SAS 非空时生效；OFF / 已确认 / 已取消 / 失败时状态机忽略。
     */
    fun onSasDisplayed() {
        val gen = synchronized(pairingLock) {
            val st = _state.value
            if (st.pairing.state != "sas" || st.pairing.sas.isEmpty()) return
            pairingGen
        }
        armFastPairAutoConfirm(gen, restart = true)
    }

    fun clearPairingClipboard() {
        pairingScreen.clearClipboard()
        pushPairing()
    }

    /** 配对页退出：进行中的配对等待一律取消（done 保留）；配对页暂停的设备通道在仍有配对记录时恢复。 */
    fun onPairingPageLeave() {
        val ps = _state.value.pairing.state
        if (ps == "starting" || ps == "waiting_host" || ps == "sas" || ps == "confirming") cancelPairing()
        pairingInFlight = false
        pairingActive = false
        // 配对成功（done）时首连已由 schedulePostPairConnect 延迟调度，不重复发起
        if (_state.value.paired && _state.value.pairing.state != "done") {
            connectDevice()
        }
    }

    fun tickPairing() {
        val st = _state.value
        val dl = st.pairing.deadlineMs
        if (dl <= 0L) return
        val remaining = PairingLogic.pairConfirmRemainingSec(dl, now())
        if (remaining != st.pairing.remainingSec) _state.update { it.copy(pairing = it.pairing.copy(remainingSec = remaining)) }
    }

    /**
     * 启动配对（非阻塞）：本方法不在调用线程（Compose 主线程）做 Keystore/解析/密码学/网络准备；
     * identityProvider 交给 PairingPort 在其后台工作线程调用（生产 PairingControllerPort）。
     * 每次启动推进 pairingGen；终态/取消/重试递增代次并取消旧句柄，迟到回调被忽略。
     */
    private fun submitPairing(submit: PairingSubmit) {
        val fp = pairHostFp(submit.raw)
        // 配对进行中禁止设备通道连接：取消待执行连接/重试并断开旧连接（旧记录仍保留，失败后退出配对页可恢复）
        pairingInFlight = true
        pauseDeviceForPairing()
        // 邀请带本机确认门时禁用本次快速配对自动确认（门关闭时保持原快速配对行为）。
        val requireLocalSasConfirm = PairingScanLogic.requiresLocalSasConfirm(submit.raw, now(), relayUrlPolicy)
        // 显式配对提交：快照本次「快速配对」开关值（之后切换不影响本次；重试/重新开始会再次读取）。
        fastPairAutoConfirm.begin(
            explicit = true,
            settingOn = _state.value.settings.fastPairingAutoConfirm,
            requireLocalSasConfirm = requireLocalSasConfirm,
        )
        val gen = synchronized(pairingLock) {
            val old = pairingHandle
            pairingHandle = null
            pairingGen++
            try { old?.cancel() } catch (_: Exception) {}
            pairingGen
        }
        _state.update {
            it.copy(pairing = it.pairing.copy(
                state = "starting", sas = "", hostFp = fp, error = "", remainingSec = 0, deadlineMs = 0,
                localConfirmRequired = requireLocalSasConfirm,
            ))
        }
        val deviceName = _state.value.deviceName
        val callbacks = object : PairingPort.Callbacks {
            private fun isCurrent(): Boolean = synchronized(pairingLock) { gen == pairingGen }

            override fun onStatus(status: String, detail: String) {
                if (!isCurrent()) return
                val mapped = when (status) {
                    "connecting" -> "starting"
                    "waiting_host" -> "waiting_host"
                    "sas_ready" -> "sas"
                    "finishing" -> "confirming"
                    "paired" -> "done"
                    "failed" -> "failed"
                    "timeout" -> "failed"
                    else -> _state.value.pairing.state
                }
                val dl = pairingHandle?.deadlineMs() ?: 0L
                _state.update { st ->
                    st.copy(pairing = st.pairing.copy(state = mapped, deadlineMs = if (dl > 0) dl else st.pairing.deadlineMs, remainingSec = if (dl > 0) PairingLogic.pairConfirmRemainingSec(dl, now()) else st.pairing.remainingSec))
                }
            }
            override fun onSas(sas: String) {
                if (!isCurrent()) return
                val dl = pairingHandle?.deadlineMs() ?: 0L
                _state.update { st ->
                    st.copy(pairing = st.pairing.copy(state = "sas", sas = sas, deadlineMs = dl, remainingSec = PairingLogic.pairConfirmRemainingSec(dl, now())))
                }
                // SAS 已显示（短暂透明展示窗口从此刻开始）：仅显式 + 开关开启时调度 1200ms 后自动确认一次。
                armFastPairAutoConfirm(gen)
            }
            override fun onPaired(record: com.dshmobile.core.pairing.PairedDeviceRecord) {
                if (!claimPairingTerminal(gen, cancelHandle = false)) return
                // 配对成功：清理快速配对自动确认状态（幂等；重连/后续连接不触发任何自动确认）。
                fastPairAutoConfirm.reset()
                try { secure.savePairedRecord(record) } catch (e: Exception) {
                    failPairing("设备记录保存失败，请重试")
                    return
                }
                pairingInFlight = false
                pairingActive = false
                _state.update {
                    it.copy(
                        paired = true, deviceId = record.deviceId, hostFingerprint = record.hostFingerprint, relayUrl = record.relayUrl,
                        errorText = "", connection = "connecting", pairing = it.pairing.copy(state = "done", sas = "", error = ""),
                    )
                }
                // 不立即连设备通道：延迟 800ms 等 relay/bridge device_register 生效，再做有限认证重试
                schedulePostPairConnect()
            }
            override fun onFailure(message: String) {
                if (!claimPairingTerminal(gen, cancelHandle = true)) return
                failPairing(message)
            }
            override fun onTimeout() {
                if (!claimPairingTerminal(gen, cancelHandle = true)) return
                failPairing(PairingLogic.PAIR_TIMEOUT_MESSAGE)
            }
        }
        val handle = try {
            pairing.start(submit.raw, submit.kind, submit.code, { secure.loadOrCreateDeviceIdentity(deviceName) }, callbacks)
        } catch (e: Exception) {
            failPairing("配对失败，请重试")
            null
        }
        if (handle != null) {
            val stored = synchronized(pairingLock) {
                if (gen == pairingGen) { pairingHandle = handle; true } else false
            }
            // 工作线程可能在句柄回填前已快速失败/完成/被取消：迟到句柄立即取消，不覆盖终态。
            if (!stored) { try { handle.cancel() } catch (_: Exception) {} }
        }
        pushPairing()
    }

    private fun failPairing(message: String) {
        pairingInFlight = false
        // 失败/超时/过期：取消自动确认定时器（错误文案与状态保持原样）。
        fastPairAutoConfirm.onCancelOrFailure()
        val display = PairingLogic.pairFailureDisplay(message)
        _state.update { it.copy(pairing = it.pairing.copy(state = "failed", sas = "", error = display, remainingSec = 0, deadlineMs = 0)) }
        pushPairing()
    }

    // ------------------------------------------------------------------ session list

    suspend fun setSessionQuery(raw: String) {
        val q = SessionListLogic.sessionListQueryText(raw)
        if (q == _state.value.sessionQuery) return
        _state.update { it.copy(sessionQuery = q, expandedGroups = if (q.isEmpty()) it.expandedGroups else it.expandedGroups) }
        if (_state.value.paired && _state.value.archiveMode != "none") refreshSessions(true)
        else if (_state.value.archiveMode == "none") {
            listSeq++
            _state.update { it.copy(sessions = emptyList(), nextCursor = "", sessionsError = "", sessionsLoading = false) }
        }
    }

    /**
     * vc6（项目组 2026-12-23）：搜索框回车/输入法搜索键提交 —— 跳过 250ms 防抖，立即应用 query 并重查
     * （等价立即刷新，不等 10s 自动刷新）。作废在途 session.list（即使 sessionsLoading 也立即按新 query 重查），
     * 复用 refreshSessions 的过滤/分页/旧网关/错误兜底；归一/截断与多关键词 AND 语义与防抖路径同口径。
     * query 未变化也立即重查（等价手动点刷新）。
     */
    suspend fun submitSessionQuery(raw: String) {
        val q = SessionListLogic.sessionListQueryText(raw)
        _state.update { it.copy(sessionQuery = q) }
        if (!_state.value.paired) return
        listSeq++
        _state.update { it.copy(sessionsLoading = false) }
        if (_state.value.archiveMode != "none") refreshSessions(true)
        else _state.update { it.copy(sessions = emptyList(), nextCursor = "", sessionsError = "", sessionsLoading = false) }
    }

    fun toggleGroup(key: String) {
        _state.update { it.copy(expandedGroups = SessionListLogic.toggleExpandedGroupKey(it.expandedGroups, key)) }
    }

    suspend fun refreshSessions(reset: Boolean) {
        val st0 = _state.value
        if (!device.isReady()) {
            _state.update { it.copy(sessionsError = SessionTexts.SESSION_LIST_NOT_CONNECTED) }
            return
        }
        val mode = st0.archiveMode
        if (!SessionListLogic.shouldRequestSessionList(mode)) {
            listSeq++
            _state.update { it.copy(sessionsLoading = false, sessions = emptyList(), nextCursor = "", sessionsError = "") }
            return
        }
        if (st0.sessionsLoading) return
        val query = st0.sessionQuery
        val scope = st0.scope
        if (st0.sessionsLegacy && query.isNotEmpty()) {
            _state.update { it.copy(sessionsError = SessionListLogic.sessionLegacySearchUnsupportedText()) }
            return
        }
        val seq = ++listSeq
        val cursor = if (reset || st0.nextCursor.isEmpty()) null else st0.nextCursor
        _state.update { it.copy(sessionsLoading = true, sessionsError = "") }
        var legacyMode = st0.sessionsLegacy
        try {
            while (true) {
                try {
                    val raw = if (legacyMode) device.listSessions(cursor, null, null, null)
                    else device.listSessions(cursor, mode, query.takeIf { it.isNotEmpty() }, scope)
                    val parsed = GatewayResults.parseSessionList(raw.awaitFuture())
                    if (seq != listSeq) return
                    var incoming = parsed.items
                    if (legacyMode) incoming = SessionListLogic.legacyFallbackSessions(incoming, mode, query)
                    val unreadable = _state.value.unreadableIds
                    incoming = SessionListLogic.sessionsHidingUnreadable(incoming, unreadable)
                    val existing = _state.value.sessions
                    val merged = SessionListLogic.sessionsOnListSuccess(existing, incoming, reset)
                    val next = if (legacyMode && (mode == "archived" || mode == "none")) "" else (parsed.nextCursor ?: "")
                    _state.update {
                        it.copy(
                            sessions = merged, nextCursor = next, sessionsError = "",
                            sessionsArchiveSupportedKnown = true,
                            sessionsArchiveSupported = if (legacyMode) false else (parsed.archiveSupported == true),
                            errorText = "",
                        )
                    }
                    // 0.2.4 同步（Harmony 0.2.5 applyitems-fix）：list 成功后按 updatedAt 差量挑选需重拉消息条目的会话
                    queueItemSyncForChangedSessions(merged)
                    updateUnreadState()
                    break
                } catch (e: Exception) {
                    if (seq != listSeq) return
                    val code = ErrorCodes.of(e)
                    if (SessionListLogic.shouldFallbackToLegacySessionList(code, !legacyMode, legacyMode)) {
                        legacyMode = true
                        _state.update { it.copy(sessionsLegacy = true, sessionsArchiveSupportedKnown = true, sessionsArchiveSupported = false) }
                        if (query.isNotEmpty()) {
                            _state.update { it.copy(sessionsError = SessionListLogic.sessionLegacySearchUnsupportedText()) }
                            break
                        }
                        continue
                    }
                    _state.update { it.copy(sessionsError = userMessage(code, "加载失败")) }
                    break
                }
            }
        } finally {
            if (seq == listSeq) _state.update { it.copy(sessionsLoading = false) }
            // list 完成（成功或终态失败）后排空条目重拉队列（失败时队列通常为空）
            flushItemSyncQueue()
        }
    }

    suspend fun loadMoreSessions() {
        if (_state.value.nextCursor.isEmpty()) return
        refreshSessions(false)
    }

    /** 新建会话（手机端组）：session.create → 设置当前会话并返回 sessionId（失败返回空串）。 */
    suspend fun newSession(): String {
        if (!device.isReady()) {
            _state.update { it.copy(sessionsError = SessionTexts.SESSION_LIST_NOT_CONNECTED) }
            return ""
        }
        return try {
            val res = GatewayResults.parseCreate(device.createSession(newRequestId()).awaitFuture())
            historyRequestSeq++
            _state.update {
                it.copy(currentSessionId = res.sessionId, currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, errorText = "", imageData = emptyMap())
            }
            res.sessionId
        } catch (e: Exception) {
            _state.update { it.copy(sessionsError = userMessage(ErrorCodes.of(e), "新建失败")) }
            ""
        }
    }

    suspend fun hideSession(sessionId: String, title: String) {
        if (sessionId.isEmpty()) return
        val updated = settings.hideSession(sessionId, title)
        _state.update { it.copy(hiddenSessions = updated) }
    }

    suspend fun restoreHiddenSession(sessionId: String) {
        if (sessionId.isEmpty()) return
        val updated = settings.restoreHidden(sessionId)
        _state.update { it.copy(hiddenSessions = updated) }
    }

    suspend fun restoreAllHiddenSessions() {
        if (_state.value.hiddenSessions.isEmpty()) return
        val updated = settings.restoreAllHidden()
        _state.update { it.copy(hiddenSessions = updated) }
    }

    /**
     * 左滑“归档”：session.archive(archived=true)。成功→更新本地 archived（按当前归档显示模式过滤）并重置分页刷新；
     * 失败→只返回错误文案，不改本地列表/归档态（无副作用）。
     */
    suspend fun archiveSession(sessionId: String): ArchiveOutcome {
        val st = _state.value
        val target = st.sessions.firstOrNull { it.sessionId == sessionId }
        val pre = SessionListLogic.archivePrecheck(target, device.isReady(), st.archiveInFlightId.isNotEmpty())
        if (!pre.ok) return ArchiveOutcome(false, pre.message)
        _state.update { it.copy(archiveInFlightId = sessionId) }
        return try {
            val res = GatewayResults.parseArchive(device.archiveSession(sessionId, true).awaitFuture())
            if (res.sessionId != sessionId) throw ProtocolException("internal", "archive session mismatch")
            val mode = _state.value.archiveMode
            _state.update {
                it.copy(
                    sessions = SessionListLogic.sessionsAfterArchiveResult(it.sessions, sessionId, res.archived, mode),
                    currentSessionArchived = if (it.currentSessionId == sessionId) res.archived else it.currentSessionArchived,
                    archiveInFlightId = "",
                )
            }
            refreshSessions(true)
            ArchiveOutcome(true, SessionTexts.SESSION_ARCHIVE_SUCCESS_TEXT)
        } catch (e: Exception) {
            val code = ErrorCodes.of(e)
            _state.update { it.copy(archiveInFlightId = "") }
            ArchiveOutcome(false, SessionListLogic.sessionArchiveErrorText(code, _state.value.sessionsLegacy))
        }
    }

    // ------------------------------------------------------------------ session detail

    suspend fun openSession(sessionId: String) {
        val st = _state.value
        val sameSession = st.currentSessionId == sessionId
        val requestSeq = ++historyRequestSeq
        _state.update {
            it.copy(
                currentSessionId = sessionId, currentSessionArchived = SessionListLogic.findSessionArchived(st.sessions, sessionId),
                historyLoading = true, historyHasMore = false, historyBeforeSeq = -1L,
                messages = if (sameSession) it.messages else emptyList(),
                errorText = "", imageData = if (sameSession) it.imageData else emptyMap(),
            )
        }
        try {
            val res = GatewayResults.parseHistory(device.history(sessionId, null, 50).awaitFuture())
            // 旧请求/旧会话响应不得覆写当前会话的消息、游标或加载态（对齐 Harmony historyRequestSeq 守卫）。
            if (requestSeq != historyRequestSeq || _state.value.currentSessionId != sessionId) return
            applyItems(sessionId, res.items, false)
            _state.update { it.copy(historyHasMore = res.hasMore, historyBeforeSeq = res.nextCursor ?: -1L) }
        } catch (e: Exception) {
            val code = ErrorCodes.of(e)
            if (requestSeq != historyRequestSeq || _state.value.currentSessionId != sessionId) return
            if (SessionListLogic.isUnreadableHistoryError(code)) {
                _state.update { s ->
                    val unreadable = (s.unreadableIds + sessionId).distinct()
                    s.copy(
                        unreadableIds = unreadable, sessions = SessionListLogic.sessionsHidingUnreadable(s.sessions, unreadable),
                        errorText = SessionTexts.SESSION_UNREADABLE_TEXT, currentSessionId = "", historyLoading = false,
                    )
                }
                return
            }
            _state.update { it.copy(errorText = userMessage(code, "历史加载失败"), historyLoading = false) }
            return
        }
        if (requestSeq == historyRequestSeq && _state.value.currentSessionId == sessionId) {
            _state.update { it.copy(historyLoading = false) }
        }
    }

    suspend fun loadEarlierMessages() {
        val st = _state.value
        val sid = st.currentSessionId
        if (sid.isEmpty() || st.historyBeforeSeq < 0 || st.historyLoading) return
        val requestSeq = ++historyRequestSeq
        val cursor = st.historyBeforeSeq
        _state.update { it.copy(historyLoading = true) }
        try {
            val res = GatewayResults.parseHistory(device.history(sid, cursor, 50).awaitFuture())
            if (requestSeq == historyRequestSeq && _state.value.currentSessionId == sid) {
                applyItems(sid, res.items, false)
                _state.update { it.copy(historyHasMore = res.hasMore, historyBeforeSeq = res.nextCursor ?: -1L, errorText = "") }
            }
        } catch (e: Exception) {
            if (requestSeq == historyRequestSeq && _state.value.currentSessionId == sid) {
                _state.update { it.copy(errorText = userMessage(ErrorCodes.of(e), "历史加载失败")) }
            }
        } finally {
            if (requestSeq == historyRequestSeq && _state.value.currentSessionId == sid) {
                _state.update { it.copy(historyLoading = false) }
            }
        }
    }

    /**
     * 0.2.2 聊天式“刷新最新信息”：拉取最新一页并合并（去重，不改旧分页游标/已加载历史）。
     * - 不触碰 historyHasMore/historyBeforeSeq/historyRequestSeq/historyLoading，不丢已上翻加载的更早消息；
     * - 若两次刷新之间新增超过一页（最新页最早 seq 与本地最大 seq 之间有缺口），按 beforeSeq 向前补页（最多 6 页）；
     * - 同一时刻只允许一个刷新在途（latestRefreshInFlight），自动/手动在页面侧互斥/合流；
     * - 失败静默返回 false（不写 errorText；手动下拉失败由页面提示、自动刷新由状态机退避）；
     * - 只读 session.history，不发送任何消息；与 await/E2E applyItems 的合并同样按 seq 去重。
     */
    suspend fun refreshLatestMessages(): Boolean {
        val sid = _state.value.currentSessionId
        if (sid.isEmpty()) return false
        if (!latestRefreshInFlight.compareAndSet(false, true)) return false
        try {
            val prevMaxSeq = _state.value.messages.asSequence()
                .filter { !it.optimistic && it.seq > 0L }
                .maxOfOrNull { it.seq } ?: 0L
            var beforeSeq: Long? = null
            for (pageIndex in 0 until 6) {
                val res = GatewayResults.parseHistory(device.history(sid, beforeSeq, 50).awaitFuture())
                if (_state.value.currentSessionId != sid) return false
                // 自动朗读触发锚定数据层：刷新（20s 自动/手动下拉）发现的新 assistant 回复同样可触发；
                // autoReadBaselineSeq=prevMaxSeq（进入刷新前的最大 seq）只允许朗读真正新到达的消息。
                applyItems(sid, res.items, true, prevMaxSeq)
                val seqs = res.items.filterIsInstance<ProjectedItem.Message>()
                    .map { it.message.seq }
                    .filter { it > 0L }
                val minSeq = seqs.minOrNull() ?: 0L
                val gap = prevMaxSeq > 0L && res.hasMore && minSeq > 0L && minSeq > prevMaxSeq + 1L
                if (!gap || pageIndex == 5) break
                beforeSeq = minSeq
            }
            return true
        } catch (_: Exception) {
            return false
        } finally {
            latestRefreshInFlight.set(false)
        }
    }

    /**
     * 合并历史/await 投影项（仅当前会话）；allowAutoRead 时才可能触发自动朗读。
     * autoReadBaselineSeq：刷新路径传入进入刷新前的最大 seq，只朗读 seq 大于该基线的新回复
     * （防止把首次打开会话/补页的历史误当新回复朗读）；await/onItems 路径不传（0），保持既有行为。
     */
    private fun applyItems(sessionId: String, items: List<ProjectedItem>, allowAutoRead: Boolean, autoReadBaselineSeq: Long = 0L) {
        val st = _state.value
        val isCurrent = st.currentSessionId == sessionId
        val existing = st.messages
        val projected = items.filterIsInstance<ProjectedItem.Message>().map { it.message }
        val knownSeqs = if (isCurrent) existing.filter { !it.optimistic && it.seq > 0 }.map { it.seq }.toSet() else emptySet()
        // 入库前先取游标基线（供已读推进/提示音判定）
        val prevCursorSeq = cursorFor(sessionId)
        val maxSeq = UnreadLogic.maxSeqOf(items)
        if (isCurrent) {
            var merged = MessageLogic.mergeHistory(existing, items)
            // 确认后的用户投影：若其后已有助手回复则标记 replied
            for (pm in projected) {
                if (pm.role == "user" && pm.requestId.isNotEmpty() && MessageLogic.historyHasAssistantAfter(items, pm.seq)) {
                    merged = merged.map { if (!it.optimistic && it.seq == pm.seq && it.state != MessageState.REPLIED) it.copy(state = MessageState.REPLIED) else it }
                }
            }
            // P0-超时误标（0.2.4）：迟到响应对账——SUBMITTED/PROCESSING/TIMEOUT 的 user 其后助手回复已到达
            // （无中间 user 插入）即升级 replied（落库渲染 + 清 pending 横幅）；FAILED（真失败）保留重试语义。
            val derived = MessageLogic.applyRepliedDerivation(merged)
            merged = derived.first
            _state.update { it.copy(messages = merged) }
        }
        // 非当前会话同样推进最新 seq 位点（列表页差量重拉历史路径）；只存 seq，不缓存正文。
        if (maxSeq > prevCursorSeq) updateSeqCursor(sessionId, maxSeq)
        // 新消息入库统一事件口：已读推进 + 提示音（当前会话/非当前会话均生效）
        afterItemsApplied(
            sessionId, projected, prevCursorSeq,
            livePush = allowAutoRead && autoReadBaselineSeq == 0L,
            baselineSeq = autoReadBaselineSeq,
        )
        // 0.2.5 vc7 r4 双门控：只有"该会话详情页可见 且 就是本会话"才允许自动朗读；手动点读路径不受影响。
        if (UnreadLogic.ttsAutoReadAllowed(
                sessionId, _state.value.currentSessionId, detailVisibleSessionId,
                _state.value.settings.ttsReadMode, allowAutoRead,
            )
        ) {
            var arrived = projected.filter { it.role == "assistant" && it.text.trim().isNotEmpty() && !knownSeqs.contains(it.seq) }
            if (autoReadBaselineSeq > 0L) arrived = arrived.filter { it.seq > autoReadBaselineSeq }
            val newest = arrived.maxByOrNull { it.seq }
            if (newest != null) speakReply(newest.text)
        }
        updateUnreadState()
    }

    /** 发送文字（可带图片）：session.prompt → 等待 accepted → await → 状态机驱动；非空文字由语音自动发送复用。 */
    suspend fun sendText(text: String, images: List<PickedImage> = emptyList()) {
        val st = _state.value
        val sid = st.currentSessionId
        if (sid.isEmpty()) return
        if (st.currentSessionArchived) {
            _state.update { it.copy(errorText = SessionTexts.ARCHIVED_SESSION_READONLY_TEXT) }
            return
        }
        if (!device.isReady()) {
            _state.update { it.copy(errorText = "电脑端未连接，稍后可按同一请求重试") }
            return
        }
        if (!ImageDraftLogic.summarizeDraft(images).canSend && images.isNotEmpty()) {
            _state.update { it.copy(errorText = ImageDraftLogic.OVER_LIMIT_TEXT) }
            return
        }
        if (text.trim().isEmpty() && images.isEmpty()) {
            _state.update { it.copy(errorText = "内容为空") }
            return
        }
        val content = buildContent(text, images)
        val requestId = newRequestId()
        val refs = images.map { ChatImageRef(attachmentRef = "", mediaType = it.mediaType, width = it.width, height = it.height, size = it.byteLength, data = it.base64) }
        val local = MessageLogic.newLocalMessage(text, requestId, now(), refs)
        _state.update { it.copy(messages = it.messages + local, errorText = "") }
        sendContent(sid, local.localId, requestId, content)
    }

    /** 重试失败/超时消息（同一 requestId 幂等；replied/input_required 不重发）。 */
    suspend fun retryMessage(localId: String) {
        val st = _state.value
        val sid = st.currentSessionId
        val msg = st.messages.firstOrNull { it.localId == localId } ?: return
        if (sid.isEmpty() || st.currentSessionArchived) return
        if (!MessageLogic.canRetryState(msg.state)) return
        if (!device.isReady()) {
            _state.update { it.copy(errorText = "电脑端未连接，稍后可按同一请求重试") }
            return
        }
        val images = msg.images.mapNotNull { ref -> ref.data?.let { PickedImage("image.jpg", ref.mediaType, it, it.length, ref.width ?: 0, ref.height ?: 0) } }
        val content = buildContent(msg.text, images)
        _state.update { s -> s.copy(messages = s.messages.map { if (it.localId == localId) it.copy(state = MessageState.SENDING) else it }, errorText = "") }
        sendContent(sid, localId, msg.requestId, content)
    }

    private fun buildContent(text: String, images: List<PickedImage>): JsonArray {
        val items = ArrayList<JsonValue>()
        if (text.trim().isNotEmpty()) items.addAll(device.textContent(text).items)
        for (img in images) {
            val obj = JsonObject(LinkedHashMap<String, JsonValue>().apply {
                put("type", JsonString("image"))
                put("mediaType", JsonString(img.mediaType))
                put("data", JsonString(img.base64))
                if (img.name.isNotEmpty()) put("name", JsonString(img.name))
            })
            items.add(obj)
        }
        return JsonArray(items)
    }

    private suspend fun sendContent(sessionId: String, localId: String, requestId: String, content: JsonArray) {
        val accepted = try {
            GatewayResults.parsePrompt(device.prompt(sessionId, requestId, content).awaitFuture())
        } catch (e: Exception) {
            val code = ErrorCodes.of(e)
            val state = if (code == "timeout") MessageState.TIMEOUT else MessageState.FAILED
            updateLocalMessage(sessionId, localId, state)
            _state.update { it.copy(errorText = userMessage(code, "发送失败")) }
            return
        }
        if (!accepted.accepted) {
            updateLocalMessage(sessionId, localId, MessageState.FAILED)
            return
        }
        updateLocalMessage(sessionId, localId, MessageState.SUBMITTED)
        awaitReply(sessionId, localId, _state.value.messages.firstOrNull { it.localId == localId }?.text ?: "")
    }

    /**
     * P0-超时误标（0.2.4）：普通消息不再因网关单窗 await 超时即终态 TIMEOUT——status=timeout 视为
     * "仍在生成"，保持 PROCESSING（进行中）继续轮询，直到回复到达/超过 CHAT_REPLY_MAX_WAIT_MS 总预算
     * 才判 TIMEOUT；[HOLD:<ms>] 测试桩消息保留短超时即终态语义。
     */
    private suspend fun awaitReply(sessionId: String, localId: String, text: String) {
        val hold = MessageLogic.isHoldMarkerText(text)
        val startedAt = System.currentTimeMillis()
        updateLocalMessage(sessionId, localId, MessageState.PROCESSING)
        while (true) {
            try {
                val awaited = GatewayResults.parseAwait(device.awaitSession(sessionId, null, 20_000L).awaitFuture())
                applyItems(sessionId, awaited.items, true)
                val hasAssistant = awaited.items.any { it is ProjectedItem.Message && it.message.role == "assistant" }
                when (awaited.status) {
                    "idle" -> {
                        updateLocalMessage(sessionId, localId,
                            if (hasAssistant) MessageState.REPLIED else MessageState.SUBMITTED)
                        return
                    }
                    "input-required" -> {
                        updateLocalMessage(sessionId, localId, MessageState.INPUT_REQUIRED)
                        return
                    }
                    "timeout" -> {
                        if (MessageLogic.timeoutShouldFinalize(text, System.currentTimeMillis() - startedAt)) {
                            updateLocalMessage(sessionId, localId, MessageState.TIMEOUT)
                            return
                        }
                        // 普通消息：网关单窗超时 ≠ 模型停止；保持进行中，继续等待（迟到响应不丢弃）
                        continue
                    }
                    else -> continue
                }
            } catch (e: Exception) {
                val code = ErrorCodes.of(e)
                val next = when {
                    code == "timeout" && hold -> MessageState.TIMEOUT
                    code == "input-required" -> MessageState.INPUT_REQUIRED
                    // prompt 已被 accepted：等待阶段的断线/请求级超时只代表最终结果待确认，
                    // 保持 submitted（已提交/待确认），由重连后的 history/await 恢复；迟到回复由 requestId 对账落库。
                    else -> MessageState.SUBMITTED
                }
                updateLocalMessage(sessionId, localId, next)
                _state.update { it.copy(errorText = userMessage(code, "等待回复失败")) }
                return
            }
        }
    }

    private fun updateLocalMessage(sessionId: String, localId: String, state: String) {
        _state.update { st ->
            if (st.currentSessionId != sessionId) st
            else st.copy(messages = st.messages.map { if (it.localId == localId) it.copy(state = state) else it })
        }
    }

    /** 语音转写（E2E voice.transcribe）：成功返回文本；异常上抛由状态机按 code 映射文案。 */
    suspend fun transcribe(pcm: ByteArray, durationMs: Long): String {
        val ms = durationMs.coerceIn(1L, 60_000L)
        val result = GatewayResults.parseTranscribe(device.transcribe(com.dshmobile.app.model.WavEncoder.wavToBase64(pcm), ms).awaitFuture())
        return result.text
    }

    /** 拉取助手消息图片（attachments.get）：仅内存缓存 base64；失败返回 null。 */
    suspend fun loadAttachment(sessionId: String, attachmentRef: String): String? {
        if (attachmentRef.isEmpty() || _state.value.imageData.containsKey(attachmentRef)) return _state.value.imageData[attachmentRef]
        return try {
            val res = GatewayResults.parseAttachment(device.getAttachment(sessionId, attachmentRef, null).awaitFuture())
            _state.update { it.copy(imageData = it.imageData + (attachmentRef to res.data)) }
            res.data
        } catch (_: Exception) { null }
    }

    // ------------------------------------------------------------------ TTS

    fun onTtsStatus(status: TtsUiStatus) { _state.update { it.copy(tts = status) } }

    fun initTts() { tts.setListener { onTtsStatus(it) }; tts.init { ok -> if (!ok) _state.update { it.copy(tts = it.tts.copy(error = com.dshmobile.app.tts.TtsService.FALLBACK_MESSAGE, available = false)) } } }

    fun speakReply(text: String) {
        if (text.isBlank()) return
        val ok = tts.speak(text)
        if (!ok) _state.update { it.copy(tts = it.tts.copy(error = com.dshmobile.app.tts.TtsService.FALLBACK_MESSAGE)) }
    }

    /** 手动点读（ttsReadMode = off 时不朗读；TTS 未初始化时先初始化，就绪后再朗读）。 */
    fun readAloud(text: String) {
        if (text.isBlank() || _state.value.settings.ttsReadMode == "off") return
        if (_state.value.tts.initialized) { speakReply(text); return }
        tts.setListener { onTtsStatus(it) }
        tts.init { ok ->
            if (ok) speakReply(text)
            else _state.update { it.copy(tts = it.tts.copy(error = com.dshmobile.app.tts.TtsService.FALLBACK_MESSAGE, available = false)) }
        }
    }

    fun stopTts() { tts.stop() }

    fun probeTts() {
        var done = false
        tts.init { ok ->
            if (done) return@init
            done = true
            val text = if (!ok) "离线 TTS 不可用：已降级为仅显示文字" else "可用离线音色：系统中文 TTS 引擎"
            _state.update { st -> st.copy(ttsProbeText = text) }
        }
    }

    // ------------------------------------------------------------------ 未读 / 提示音（0.2.4 同步）

    /**
     * 新消息入库统一事件口（applyItems 末尾调用；数据层事件，不依赖 UI 渲染）。
     *  - 已读静默推进门控：仅详情页可见（detailVisibleSessionId 命中）才推进已读位点；
     *  - 提示音：livePush（await/实时路径）或确有 seq>基线（refresh/列表差量重拉）的新 assistant 回复即播
     *    （开关门控；当前会话与非当前会话均生效，短提示音与 TTS 朗读分开）。
     */
    private fun afterItemsApplied(
        sessionId: String,
        projected: List<ChatMessage>,
        prevCursorSeq: Long,
        livePush: Boolean,
        baselineSeq: Long,
    ) {
        val latestSeq = cursorFor(sessionId)
        val viewed = sessionId.isNotEmpty() && sessionId == detailVisibleSessionId
        if (viewed && latestSeq > 0L) markSessionRead(sessionId, latestSeq)
        val threshold = maxOf(prevCursorSeq, baselineSeq)
        val countNew = livePush || threshold > 0L
        val hasNewAssistant = countNew && UnreadLogic.hasNewAssistant(projected, threshold)
        if (UnreadLogic.shouldPlayNewMessageSound(_state.value.settings.newMessageSoundEnabled, hasNewAssistant)) {
            try {
                sound.playNewMessageSound()
            } catch (_: Exception) {
            }
        }
    }

    /** 推进并持久化已读位点（fire-and-forget；持久化失败不影响内存判定）。 */
    private fun markSessionRead(sessionId: String, seq: Long) {
        val raw: String
        synchronized(unreadLock) {
            val before = UnreadLogic.readSeqFor(readCursors, sessionId)
            if (seq <= before) return
            readCursors = UnreadLogic.markReadAt(readCursors, sessionId, seq)
            raw = UnreadLogic.serializeReadPositions(readCursors)
        }
        _state.update { it.copy(settings = it.settings.copy(readPositionsJson = raw)) }
        scope.launch { try { settings.setReadPositionsJson(raw) } catch (_: Exception) {} }
        updateUnreadState()
    }

    /** 推进并持久化某会话最新 seq 位点（仅在更大时更新）。 */
    private fun updateSeqCursor(sessionId: String, maxSeq: Long) {
        val raw: String
        synchronized(unreadLock) {
            if (maxSeq <= UnreadLogic.seqCursorFor(seqCursors, sessionId)) return
            seqCursors = UnreadLogic.setSeqCursor(seqCursors, sessionId, maxSeq)
            raw = UnreadLogic.serializeSeqCursors(seqCursors)
        }
        _state.update { it.copy(settings = it.settings.copy(seqCursorsJson = raw)) }
        scope.launch { try { settings.setSeqCursorsJson(raw) } catch (_: Exception) {} }
    }

    private fun cursorFor(sessionId: String): Long =
        synchronized(unreadLock) { UnreadLogic.seqCursorFor(seqCursors, sessionId) }

    /** 会话未读增量（seq 差量口径；0=无未读或本机不知最新 seq——不猜）。 */
    fun unreadForSession(sessionId: String): Int = _state.value.unreadCounts[sessionId] ?: 0

    /** 按当前会话列表重算未读映射（仅 >0 的会话入表；纯内存，不缓存正文）。 */
    private fun updateUnreadState() {
        val sessions = _state.value.sessions
        val counts = HashMap<String, Int>()
        synchronized(unreadLock) {
            for (s in sessions) {
                val d = UnreadLogic.unreadDelta(
                    UnreadLogic.seqCursorFor(seqCursors, s.sessionId),
                    UnreadLogic.readSeqFor(readCursors, s.sessionId),
                )
                if (d > 0L) counts[s.sessionId] = d.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
            }
        }
        _state.update { if (it.unreadCounts == counts) it else it.copy(unreadCounts = counts) }
    }

    /** SessionDetailScreen 可见登记：登记当前正在查看的会话详情；已知最新 seq 时立即推进已读（打开即清）。 */
    fun noteSessionDetailShown(sessionId: String) {
        if (sessionId.isEmpty()) return
        detailVisibleSessionId = sessionId
        val cursor = cursorFor(sessionId)
        if (cursor > 0L) markSessionRead(sessionId, cursor)
    }

    /** SessionDetailScreen 隐藏/退出登记：回到列表页后新回复必须计未读。 */
    fun noteSessionDetailHidden(sessionId: String) {
        if (detailVisibleSessionId == sessionId) detailVisibleSessionId = ""
    }

    /** session.list 成功合并后按 updatedAt 差量入队需要重拉消息条目的会话（锚点 changed=N）。 */
    private fun queueItemSyncForChangedSessions(merged: List<SessionView>) {
        synchronized(itemSyncLock) {
            val sel = UnreadLogic.selectSessionsForItemSync(
                itemSyncSeen, merged, UnreadLogic.ITEM_SYNC_QUEUE_MAX, detailVisibleSessionId,
            )
            itemSyncSeen = sel.nextSeen
            for (sid in sel.sids) {
                if (sid !in itemSyncPending) itemSyncPending.addLast(sid)
            }
            while (itemSyncPending.size > UnreadLogic.ITEM_SYNC_QUEUE_MAX) itemSyncPending.removeFirst()
        }
    }

    /** 排空条目重拉队列（串行单飞；不就绪即暂停，下轮 list 成功后继续）。只读 session.history 最新一页。 */
    private fun flushItemSyncQueue() {
        if (!device.isReady()) return
        val sid: String
        synchronized(itemSyncLock) {
            if (itemSyncInFlight) return
            val next = itemSyncPending.removeFirstOrNull() ?: return
            itemSyncInFlight = true
            sid = next
        }
        scope.launch {
            try {
                val prev = cursorFor(sid)
                val res = GatewayResults.parseHistory(device.history(sid, null, 50).awaitFuture())
                val maxSeq = UnreadLogic.maxSeqOf(res.items)
                // 首次见到该会话（本机无游标）：以本页最大 seq 为基线，旧历史不触发提示音；
                // 已有游标：基线=进入前游标，只允许真正新到达的 assistant 回复触发提示音与未读。
                val baseline = if (prev > 0L) prev else maxSeq
                applyItems(sid, res.items, true, baseline)
            } catch (_: Exception) {
                // 失败静默；下轮列表差量会再挑（不重试刷屏）
            } finally {
                synchronized(itemSyncLock) { itemSyncInFlight = false }
                if (device.isReady()) {
                    val more = synchronized(itemSyncLock) { itemSyncPending.isNotEmpty() }
                    if (more) flushItemSyncQueue()
                }
            }
        }
    }

    private fun resetItemSync() {
        synchronized(itemSyncLock) {
            itemSyncSeen = emptyList()
            itemSyncPending.clear()
            itemSyncInFlight = false
        }
    }

    // ------------------------------------------------------------------ helpers

    fun newRequestId(): String = B64Url.encode(ByteArray(16).also { random.nextBytes(it) })

    /** 错误码 → 用户文案（internal/未知 → 场景 fallback）。 */
    fun userMessage(code: String, fallback: String): String =
        if (code == "internal" || code.isEmpty()) fallback else UserMessages.userMessageFor(code)

    companion object {
        /** 生产默认定时器：单线程守护调度器（延迟 800ms 与 500/1500ms 退避）。 */
        private val sharedConnectExecutor: java.util.concurrent.ScheduledExecutorService by lazy {
            java.util.concurrent.Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "dsh-connect-timer").apply { isDaemon = true }
            }
        }

        fun defaultConnectTimer(): ConnectTimer = object : ConnectTimer {
            override fun schedule(delayMs: Long, action: () -> Unit): ConnectTask {
                val future = sharedConnectExecutor.schedule({
                    try { action() } catch (_: Exception) {}
                }, delayMs.coerceAtLeast(0L), java.util.concurrent.TimeUnit.MILLISECONDS)
                return ConnectTask { future.cancel(false) }
            }
        }
    }
}

/** CompletableFuture → 协程挂起（不引入 kotlinx-coroutines-jdk8）。 */
private suspend fun <T> CompletableFuture<T>.awaitFuture(): T = suspendCancellableCoroutine { cont ->
    whenComplete { value, err ->
        if (err != null) cont.resumeWithException(err) else cont.resume(value)
    }
}
