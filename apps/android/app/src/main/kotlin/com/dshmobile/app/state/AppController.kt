package com.dshmobile.app.state

import com.dshmobile.app.clipboard.ClipboardPort
import com.dshmobile.app.diag.DiagSink
import com.dshmobile.app.model.ChatImageRef
import com.dshmobile.app.model.ChatMessage
import com.dshmobile.app.model.ComposerLogic
import com.dshmobile.app.model.DetailActionCopy
import com.dshmobile.app.model.DraftStoreLogic
import com.dshmobile.app.model.FastPairingAutoConfirm
import com.dshmobile.app.model.GatewayResults
import com.dshmobile.app.model.ImageDraftLogic
import com.dshmobile.app.model.ImageRefsLogic
import com.dshmobile.app.model.KeepaliveLogic
import com.dshmobile.app.model.MessageLogic
import com.dshmobile.app.model.MessageState
import com.dshmobile.app.model.NewSessionDraftLogic
import com.dshmobile.app.model.SessionListDiffLogic
import com.dshmobile.app.model.SessionListPageResult
import com.dshmobile.app.model.PairingScreenModel
import com.dshmobile.app.model.PairingSubmit
import com.dshmobile.app.model.PickedImage
import com.dshmobile.app.model.PinSyncCopy
import com.dshmobile.app.model.PinSyncLogic
import com.dshmobile.app.model.PinSyncMeta
import com.dshmobile.app.model.ProjectedItem
import com.dshmobile.app.model.ReconnectLogic
import com.dshmobile.app.model.SessionDraft
import com.dshmobile.app.model.SessionGroup
import com.dshmobile.app.model.SessionGroupOptions
import com.dshmobile.app.model.SessionListLogic
import com.dshmobile.app.model.SessionListPartition
import com.dshmobile.app.model.SessionOrderLogic
import com.dshmobile.app.model.SessionOrderState
import com.dshmobile.app.model.SessionSeen
import com.dshmobile.app.model.SessionTexts
import com.dshmobile.app.model.SessionView
import com.dshmobile.app.model.SeqCursor
import com.dshmobile.app.model.TransportCopy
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
import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.settings.HiddenSessionMeta
import com.dshmobile.core.settings.HiddenSessions
import com.dshmobile.core.sessionstream.StreamSessionEvent
import com.dshmobile.core.sessionstream.StreamSessionSummary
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
    /** A1：本次邀请要求本机确认门（禁用快速配对自动确认，需先在电脑端卡片确认）。 */
    val localConfirmRequired: Boolean = false,
)

data class AppUiState(
    val appVersion: String = "0.3.2",
    val ready: Boolean = false,
    val paired: Boolean = false,
    val deviceName: String = "DSH Phone",
    val deviceId: String = "",
    val hostFingerprint: String = "",
    val relayUrl: String = "",
    /** disconnected / connecting / open(handshaking) / authenticated / reconnecting / offline / error */
    val connection: String = "disconnected",
    /** LAN 直连 M1：direct-lan / direct-remote / relay（只有 green + directEstablished 才显示直连）。 */
    val lanTransport: String = "relay",
    /** 直连通道是否已认证建立（device.welcome）；直连关闭立即置 false（显示中继）。 */
    val lanDirectEstablished: Boolean = false,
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
    /** 会话列表排序/置顶记录（本机偏好；启动时从 DataStore 加载，重启保持）。 */
    val sessionOrder: SessionOrderState = SessionOrderState(),
    /** 0.3.3 diff 局部刷新运行时自动回退计数与最近安全原因码（exception/inconsistent；不含 id/标题/正文）。 */
    val sessionDiffFallbacks: Int = 0,
    val sessionDiffFallbackReason: String = "",
    /** 置顶联动同步元数据（session_pin_sync_v1；模式只由 session.pinSet 探测决定）。 */
    val pinSyncMeta: PinSyncMeta = PinSyncMeta(),
    /** 旧网关/无 pin 能力的一次性列表提示（不每次刷新重复）。 */
    val pinLocalOnlyHint: String = "",
    val archiveInFlightId: String = "",
    val unreadableIds: List<String> = emptyList(),
    /** 会话未读增量（sessionId → 未读数；>0 时列表显示红点 + 标题加粗）。 */
    val unreadCounts: Map<String, Int> = emptyMap(),
    // 会话详情
    val currentSessionId: String = "",
    /** P0 懒创建：本地草稿详情态（currentSessionId 为空；未调用 session.create、不产生服务端会话/列表空行）。 */
    val draftSession: Boolean = false,
    /** P0 新会话草稿（独立键 new_session_draft_v1，按设备/账号 scope 隔离）；pendingSessionId 仅创建成功未确认发送时本地保留。 */
    val newSessionDraft: String = "",
    val newSessionDraftPendingId: String = "",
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

    fun visibleGroups(): List<SessionGroup> = visiblePartition().groups

    /** 列表分区：置顶区（扁平，effectivePinnedIds 排序）+ 普通区（原分组/折叠，组内按排序记录）。 */
    fun visiblePartition(): SessionListPartition = SessionListLogic.buildSessionList(
        sessions,
        SessionGroupOptions(hiddenIds, scope, sessionQuery, expandedGroups),
        sessionOrder,
    )

    /** 列表空态文案（0.2.1 统一判定；空串表示不显示空态）。 */
    fun emptyText(): String {
        val partition = visiblePartition()
        val visibleCount = partition.pinnedCount + partition.groups.sumOf { it.totalCount }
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

    /** 传输标签种类：lan / remote / relay（仅 green + directEstablished 才显示直连，其余一律中继）。 */
    fun transportKind(nowMs: Long): String =
        LanTransportLogic.transportKind(connectionStatus(nowMs), lanDirectEstablished, lanTransport)

    /** 状态行传输标签文案（四语言最小层按系统 locale；未命中回 zh-Hans）。 */
    fun transportLabel(nowMs: Long, localeTag: String = java.util.Locale.getDefault().toLanguageTag()): String =
        TransportCopy.forLocale(localeTag).transportLabel(transportKind(nowMs))

    /** 未配对/未连接不显示传输标签。 */
    fun showTransportLabel(): Boolean = LanTransportLogic.shouldShowTransportTag(paired, connection)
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
    private val appVersion: String = "0.3.2",
    private val scope: kotlinx.coroutines.CoroutineScope =
        kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default),
    /** relay URL 策略：默认 STRICT（仅 wss://）；debug-only 本地传输由 AppViewModel 传入 DEBUG_LOCALHOST_WS。 */
    private val relayUrlPolicy: com.dshmobile.core.relay.RelayUrlPolicy = com.dshmobile.core.relay.RelayUrlPolicy.STRICT,
    /** 配对后首连延迟与认证重试退避的定时器；JVM 测试注入可控虚拟时钟。 */
    private val connectTimer: ConnectTimer = defaultConnectTimer(),
    /** M3 脱敏诊断 event 环（默认内存环；生产 = AppContainer.diagSink，含私有文件持久化）。 */
    private val diagSink: DiagSink = DiagSink(),
    /**
     * 0.3.3 会话列表 diff 合并函数（默认 = SessionListDiffLogic.applyPage；测试可注入抛异常/坏结果以验证自动回退）。
     * 生产路径不改变行为；异常/不一致时 AppController 自动回退旧整表合并。
     */
    private val sessionDiffApply: (List<SessionView>, List<SessionView>, Boolean) -> SessionListPageResult = SessionListDiffLogic::applyPage,
    /** Optional injected P2 coordinator (tests); production creates one only when the local switch is on. */
    private val p2Events: P2EventsCoordinator? = null,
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
    /** 图片附件拉取去重/失败记录（key=sessionId+NUL+attachmentRef）：失败后自动路径不再重试，点按手动可重试。 */
    private val attachmentInFlight: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    private val attachmentFailed: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    private var inited: Boolean = false
    /** 旧网关降级提示一次性标记（内存；进入 Host 模式/清除数据/解除配对时复位）。 */
    private var pinLocalHintShown: Boolean = false
    /** 非 Host 模式 sentinel 探测在途防重入 + 排队代次（仅最新列表刷新代次生效）。 */
    private val pinProbeLock = Any()
    private var pinProbeInFlight: Boolean = false
    private var pinProbeQueuedGen: Int = -1

    // 0.2.4 同步（Android 对齐 Harmony）：未读/提示音状态。readCursors = 已读位点；seqCursors = 已见最新 seq。
    private val unreadLock = Any()
    private var readCursors: List<com.dshmobile.app.model.ReadCursor> = emptyList()
    private var seqCursors: List<SeqCursor> = emptyList()
    /** 当前可见的会话详情页（列表页为空）；用于已读推进与 r4 自动朗读页面门。 */
    @Volatile
    private var detailVisibleSessionId: String = ""
    /**
     * 当前会话详情的历史是否已成功加载（值为成功加载的会话 id；空 = 未成功/加载中/失败）。
     * 仅在 openSession/refreshLatestMessages 成功返回后写入（newSession 空历史亦视为已加载），
     * openSession 开始/失败、清数据/解除配对/换钥时清空。
     * 仅用于记录/诊断，**不得作为已读即时推进的阻塞门**（需求方 2026-12-25：进入详情即按已知 cursor 清未读）。
     */
    @Volatile
    private var historyLoadedSessionId: String = ""
    // 会话输入框草稿（仅本机内存态 + DataStore；不放进 AppUiState，避免每次击键触发全屏重组）
    private val draftLock = Any()
    private var sessionDrafts: List<SessionDraft> = emptyList()
    // 列表差量 → 只读重拉历史（最新页）队列
    private val itemSyncLock = Any()
    private var itemSyncSeen: List<SessionSeen> = emptyList()
    private val itemSyncPending = ArrayDeque<String>()
    private var itemSyncInFlight: Boolean = false

    // P2 会话事件流（本地开关默认关；关闭时不创建协调器、不注册计时器、不改变任何既有路径）
    private val p2Lock = Any()
    @Volatile private var p2Coordinator: P2EventsCoordinator? = null
    @Volatile private var p2Enabled: Boolean = false

    /**
     * 0.4.4 列表「最后活动」opt-in 降级标志：旧网关对 session.list 的
     * lastMessageAt 参数回 invalid_argument 时置位（本控制器生命周期内不再发送该参；
     * 解除配对/清数据重置与 sessionsLegacy 同门控）。置位后显示回退 updatedAt。
     */
    @Volatile private var sessionListMetaUnsupported: Boolean = false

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
            // M3 脱敏诊断：仅当设置项 diagnosticLogging 开启时记录（默认关，关闭时不写任何事件）。
            diagSink.setEnabled(s.diagnosticLogging)
            // LAN 直连开关（默认开；未配对不激活）；清除本地数据后键移除 → 快照回落默认开。
            device.setLanDirectEnabled(LanTransportLogic.normalizeLanDirectEnabled(s.lanDirectEnabled))
            device.setSrflxEnabled(LanTransportLogic.normalizeSrflxEnabled(s.srflxEnabled))
            // P2 会话事件流开关（默认关；仅影响之后新建的连接，当前连接保持既有通道）。
            p2Enabled = s.p2SessionEventsEnabled
            device.setP2SessionEventsEnabled(p2Enabled)
            val hidden = settings.loadHidden()
            val order = runCatching { settings.loadSessionOrder() }.getOrElse { SessionOrderState() }
            val pinSync = runCatching { settings.loadPinSyncMeta() }.getOrElse { PinSyncMeta() }
            val drafts = runCatching { settings.loadSessionDrafts() }.getOrElse { emptyList() }
            synchronized(draftLock) { sessionDrafts = drafts }
            val identity = secure.loadOrCreateDeviceIdentity(s.deviceName)
            val record = secure.loadPairedRecord()
            _state.update {
                it.copy(
                    ready = true, paired = record != null, deviceName = identity.name,
                    // 语音发送方式加载：非法/缺失值统一回落 hold（默认按住说话）
                    settings = s.copy(voiceSendMode = com.dshmobile.app.model.VoiceSend.normalizeVoiceSendMode(s.voiceSendMode)),
                    hiddenSessions = hidden,
                    sessionOrder = order,
                    pinSyncMeta = pinSync,
                    deviceId = record?.deviceId ?: "", hostFingerprint = record?.hostFingerprint ?: "",
                    relayUrl = record?.relayUrl ?: "", connection = "disconnected",
                )
            }
            // 未配对/无有效记录不发起设备通道连接；已有记录的启动连接由 connectDevice 统一做
            // 防重入与配对页暂停守卫。
            if (record != null) {
                if (p2Enabled) ensureP2Coordinator(record.deviceId)
                connectDevice()
            }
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
        resetP2ForNewPairing()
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
                override fun onTransport(state: String, established: Boolean) = handleDeviceTransport(gen, state, established)
                override fun onDiag(event: String, result: String, bytes: Int) = handleDeviceDiag(gen, event, result, bytes)
                override fun onSessionInner(inner: JsonObject) {
                    if (gen != connectGen) return
                    p2Coordinator?.onInner(inner)
                }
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
        // P2 协调器连接生命周期：新连接重置能力为 Unknown；断开保留游标并标记 recovering。
        p2Coordinator?.let { c ->
            if (mapped == "authenticated") c.onAuthenticated()
            else if (mapped == "open" || mapped == "offline" || mapped == "disconnected" || mapped == "error" || mapped == "reconnecting") {
                c.onDisconnected(mapped)
            }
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

    /** 传输维度回调（M1）：直连认证完成才可信；其余（relay/直连刚断/终态）一律如实显示中继。 */
    private fun handleDeviceTransport(gen: Int, state: String, established: Boolean) {
        if (gen != connectGen) return
        val direct = LanTransportLogic.isDirectTransport(state) && established
        _state.update { st ->
            if (direct) st.copy(lanTransport = state, lanDirectEstablished = true)
            else st.copy(lanTransport = LanTransportLogic.STATE_RELAY, lanDirectEstablished = false)
        }
    }

    /**
     * 脱敏诊断事件入口（M3）：仅当前连接代次 + 设置项 diagnosticLogging 开启时交给 DiagSink；
     * DiagSink 再做事件白名单/安全词归一，未知事件丢弃、非法结果词归一为 invalid。
     * 不在这里记录/打印 event/result 原文到系统日志。
     */
    private fun handleDeviceDiag(gen: Int, event: String, result: String, bytes: Int) {
        if (gen != connectGen) return
        if (!_state.value.settings.diagnosticLogging) return
        diagSink.record(event, result, bytes)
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
        resetP2ForNewPairing()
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
        // 0.4.4：重连后重置 lastMessageAt 降级标志（电脑端可能已升级支持）。
        sessionListMetaUnsupported = false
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

    /**
     * 语音发送方式（2026-12-24）：hold 按住说话（默认）/ tap 按一下说话；
     * normalize（未知/空 → hold）后立即更新 UI 状态并持久化（重启后保持）。
     */
    fun setVoiceSendMode(value: String) {
        val mode = com.dshmobile.app.model.VoiceSend.normalizeVoiceSendMode(value)
        _state.update { it.copy(settings = it.settings.copy(voiceSendMode = mode)) }
        scope.launch { settings.setVoiceSendMode(mode) }
    }

    fun setTtsReadMode(value: String) {
        val mode = if (value == "off" || value == "manual" || value == "auto") value else "manual"
        _state.update { it.copy(settings = it.settings.copy(ttsReadMode = mode)) }
        scope.launch { settings.setTtsReadMode(mode) }
    }

    fun setDiagnosticLogging(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(diagnosticLogging = value)) }
        diagSink.setEnabled(value)
        scope.launch { settings.setDiagnosticLogging(value) }
    }

    /** M3：诊断环当前条数（设置页显示；只读）。 */
    fun diagCount(): Int = diagSink.count()

    /** M3：导出脱敏诊断 JSON 行（换行分隔；只读；不含任何原值）。 */
    fun exportDiagLog(): String = diagSink.exportText()

    /** M3：复制脱敏诊断到剪贴板（设置页按钮；无内容返回 false，不写剪贴板）。 */
    fun copyDiagLog(): Boolean {
        val text = diagSink.exportText()
        if (text.isEmpty()) return false
        return clipboard.writeRawText(text)
    }

    /** M3：清空诊断环与私有文件（设置页按钮；可清理）。 */
    fun clearDiagLog() {
        diagSink.clear()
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

    /** 0.4.0 首启隐私政策同意标记（同意后立即更新 UI 并持久化；再次启动不再弹窗）。 */
    fun setPrivacyPolicyAccepted(value: Boolean) {
        val normalized = com.dshmobile.app.model.PrivacyConsentLogic.normalizeAccepted(value)
        _state.update { it.copy(settings = it.settings.copy(privacyPolicyAccepted = normalized)) }
        scope.launch { settings.setPrivacyPolicyAccepted(normalized) }
    }

    /**
     * 0.3.3 会话列表 diff 局部刷新回滚开关（默认 false = 原整表刷新路径；仅本机非敏感偏好，
     * 不改 gateway/协议；开启后 refreshSessions 走 SessionListDiffLogic.applyPage，关闭即回退）。
     */
    fun setSessionListDiffEnabled(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(sessionListDiffEnabled = value)) }
        scope.launch { settings.setSessionListDiffEnabled(value) }
    }

    /**
     * P2 会话事件流本地开关（默认关；不暴露 UI 入口，仅内部/调试配置）。
     * 关闭：尽力发送一次 unsubscribe 并丢弃协调器；当前连接继续承载旧 RPC，下一次连接回到旧通道。
     * 打开：仅对之后新建的 reconnect 连接启用；能力仍按连接重新判定（Unknown → fail-closed 轮询）。
     */
    fun setP2SessionEventsEnabled(value: Boolean) {
        _state.update { it.copy(settings = it.settings.copy(p2SessionEventsEnabled = value)) }
        p2Enabled = value
        device.setP2SessionEventsEnabled(value)
        scope.launch { settings.setP2SessionEventsEnabled(value) }
        if (value) ensureP2Coordinator(_state.value.deviceId) else disposeP2(sendUnsubscribe = true)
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

    /**
     * 重置匿名统计标识（合规修复②）：生成新合法 anonId 并清空去抖基线（下次冷启带新标识上报）；
     * 统计开关（statsEnabled）保持不变。调用方在完成后给出提示。
     */
    suspend fun resetAnonId(): String = settings.resetAnonId()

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

    /** LAN 直连总开关（默认开；关闭立即断直连回 relay 并丢弃候选；未配对不生效）。 */
    fun setLanDirectEnabled(value: Boolean) {
        val normalized = LanTransportLogic.normalizeLanDirectEnabled(value)
        _state.update { it.copy(settings = it.settings.copy(lanDirectEnabled = normalized)) }
        device.setLanDirectEnabled(normalized)
        scope.launch { settings.setLanDirectEnabled(normalized) }
    }

    /** 跨网直连开关（默认开；M1 仅持久化与 UI，srflx 候选在 M1 管理器不启用；M2 接线）。 */
    fun setSrflxEnabled(value: Boolean) {
        val normalized = LanTransportLogic.normalizeSrflxEnabled(value)
        _state.update { it.copy(settings = it.settings.copy(srflxEnabled = normalized)) }
        device.setSrflxEnabled(normalized)
        scope.launch { settings.setSrflxEnabled(normalized) }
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
        pinLocalHintShown = false
        val resetPinMeta = PinSyncMeta()
        runCatching { settings.savePinSyncMeta(resetPinMeta) }
        listSeq++
        synchronized(pinProbeLock) { pinProbeQueuedGen = -1 }
        historyRequestSeq++
        historyLoadedSessionId = ""
        _state.update { it.copy(paired = false, connection = "disconnected", lanTransport = LanTransportLogic.STATE_RELAY, lanDirectEstablished = false, currentSessionId = "", currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, sessions = emptyList(), nextCursor = "", sessionsError = "", sessionQuery = "", deviceId = "", hostFingerprint = "", relayUrl = "", errorText = "", pairing = PairingUiState(), unreadCounts = emptyMap(), pinSyncMeta = resetPinMeta, pinLocalOnlyHint = "") }
        resetItemSync()
    }

    suspend fun rotateKeys() {
        device.disconnect()
        resetConnectControl()
        val name = _state.value.settings.deviceName
        secure.rotateDeviceIdentity(name)
        secure.erasePairingOnly()
        cancelPairingHandle()
        pinLocalHintShown = false
        val resetPinMeta = PinSyncMeta()
        runCatching { settings.savePinSyncMeta(resetPinMeta) }
        listSeq++
        synchronized(pinProbeLock) { pinProbeQueuedGen = -1 }
        historyRequestSeq++
        historyLoadedSessionId = ""
        _state.update { it.copy(paired = false, connection = "disconnected", lanTransport = LanTransportLogic.STATE_RELAY, lanDirectEstablished = false, currentSessionId = "", currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, sessions = emptyList(), nextCursor = "", sessionsError = "", sessionQuery = "", deviceId = "", hostFingerprint = "", relayUrl = "", errorText = "", pairing = PairingUiState(), unreadCounts = emptyMap(), pinSyncMeta = resetPinMeta, pinLocalOnlyHint = "") }
        resetItemSync()
    }

    suspend fun clearLocalData() {
        device.disconnect()
        resetConnectControl()
        tts.stop()
        cancelPairingHandle()
        try { secure.eraseAll() } catch (_: Exception) {}
        settings.clearLocalData()
        // 两开关随清除本地数据复位默认开，并立即同步到运行态（DeviceClient/manager），
        // 否则同一进程内下次配对付旧字段仍为 false，UI 显示开但直连不启用。
        device.setLanDirectEnabled(true)
        device.setSrflxEnabled(true)
        // P2 会话事件流开关随清除本地数据复位默认关
        p2Enabled = false
        device.setP2SessionEventsEnabled(false)
        // 清除本地数据：诊断开关回落默认关，同时清空诊断环与私有文件。
        diagSink.setEnabled(false)
        diagSink.clear()
        synchronized(draftLock) { sessionDrafts = emptyList() }
        try { secure.loadOrCreateDeviceIdentity(_state.value.settings.deviceName) } catch (_: Exception) {}
        historyRequestSeq++
        historyLoadedSessionId = ""
        synchronized(unreadLock) {
            readCursors = emptyList()
            seqCursors = emptyList()
        }
        detailVisibleSessionId = ""
        pinLocalHintShown = false
        sessionListMetaUnsupported = false
        listSeq++
        synchronized(pinProbeLock) { pinProbeQueuedGen = -1 }
        resetItemSync()
        _state.update { it.copy(paired = false, connection = "disconnected", lanTransport = LanTransportLogic.STATE_RELAY, lanDirectEstablished = false, currentSessionId = "", currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, imageData = emptyMap(), sessions = emptyList(), nextCursor = "", sessionsError = "", sessionQuery = "", expandedGroups = emptyList(), sessionOrder = SessionOrderState(), sessionDiffFallbacks = 0, sessionDiffFallbackReason = "", draftSession = false, newSessionDraft = "", newSessionDraftPendingId = "", pinSyncMeta = PinSyncMeta(), pinLocalOnlyHint = "", sessionsLegacy = false, sessionsArchiveSupportedKnown = false, sessionsArchiveSupported = true, hiddenSessions = emptyList(), settings = AppSettings(), deviceId = "", hostFingerprint = "", relayUrl = "", errorText = "", pairing = PairingUiState(), unreadableIds = emptyList(), unreadCounts = emptyMap()) }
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
        // A1：邀请带本机确认门时禁用本次快速配对自动确认（门关闭时保持原快速配对行为）。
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
                p2Enabled = _state.value.settings.p2SessionEventsEnabled
                rearmP2(record.deviceId)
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
            override fun onOrderAgnosticPolicy() {
                if (!isCurrent()) return
                // DSMP1-03：网关支持顺序无关会合 → 解锁快速配对门；若 SAS 已展示且尚未确认，
                // 重新补挂自动确认定时器（onSasShown 幂等，不会产生第二个定时器）。
                val unlocked = fastPairAutoConfirm.unlockGateForOrderAgnostic()
                val st = _state.value
                if (unlocked && st.pairing.state == "sas") {
                    armFastPairAutoConfirm(gen)
                    pushPairing()
                }
            }
        }
        val handle = try {
            pairing.start(submit.raw, submit.kind, submit.code, { secure.loadOrCreateDeviceIdentity(deviceName) }, callbacks,
                _state.value.settings.fastPairingAutoConfirm)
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
     * vc6（需求方 2026-12-23）：搜索框回车/输入法搜索键提交 —— 跳过 250ms 防抖，立即应用 query 并重查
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

    // ------------------------------------------------------------------ session order（拖拽排序 / 左滑置顶；仅本机偏好，不发任何网关请求）

    /** 写状态 + 持久化；无变化不写。持久化失败不回滚内存状态（下次变更再落盘）。返回是否有变化。 */
    private suspend fun updateSessionOrder(transform: (SessionOrderState) -> SessionOrderState): Boolean {
        val cur = _state.value.sessionOrder
        val next = transform(cur)
        if (next == cur) return false
        _state.update { it.copy(sessionOrder = next) }
        runCatching { settings.saveSessionOrder(next) }
        return true
    }

    private fun pinStrings() = PinSyncCopy.forLocale(java.util.Locale.getDefault().toLanguageTag())

    /** 仅持久化同步元数据（无变化不写）；对应 state.pinSyncMeta。 */
    private suspend fun updatePinMeta(next: PinSyncMeta) {
        val norm = PinSyncLogic.normalizeMeta(next)
        if (norm == _state.value.pinSyncMeta) return
        _state.update { it.copy(pinSyncMeta = norm) }
        runCatching { settings.savePinSyncMeta(norm) }
    }

    /** Host 集镜像（迁移失败队列非空时保留 failed ∪ Host；否则 Host 顺序覆盖）；normalOrders 不动。 */
    private suspend fun applyPinMirror(hostIds: List<String>, retainIds: List<String>) {
        updateSessionOrder { cur ->
            if (retainIds.isEmpty()) PinSyncLogic.hostMirror(cur, hostIds, now())
            else PinSyncLogic.mergeFailedAndHost(cur, retainIds, hostIds, now())
        }
    }

    /**
     * Host 模式 pin/unpin：必须先 RPC 成功才覆盖本地；失败保留原状态并设置 errorText。
     * invalid_argument（含 archived）一律业务错误，绝不切回本地模式/不写本地成功态。
     */
    private suspend fun hostPinAction(sessionId: String, pin: Boolean): Boolean {
        val raw = try {
            if (pin) device.pinSession(sessionId).awaitFuture() else device.unpinSession(sessionId).awaitFuture()
        } catch (e: Exception) {
            val code = ErrorCodes.of(e)
            val message = ErrorCodes.messageOf(e)
            val strings = pinStrings()
            val text = when {
                pin && PinSyncLogic.isArchivedBusinessError(code, message) -> strings.pinArchived
                pin -> strings.pinFailed
                else -> strings.unpinFailed
            }
            _state.update { it.copy(errorText = text) }
            return false
        }
        val host = try {
            GatewayResults.parseSessionPin(raw).pinnedSessionIds
        } catch (_: Exception) {
            val text = if (pin) pinStrings().pinFailed else pinStrings().unpinFailed
            _state.update { it.copy(errorText = text) }
            return false
        }
        val meta = _state.value.pinSyncMeta
        val failed = if (pin) {
            meta.failedLocalPinIds.filterNot { it == sessionId || it in host }
        } else {
            meta.failedLocalPinIds.filterNot { it == sessionId }
        }
        if (failed != meta.failedLocalPinIds) updatePinMeta(meta.copy(failedLocalPinIds = failed))
        // 迁移未完成时，Host 成功集不得覆盖掉尚未迁移的本地独有项；显式 unpin 的 id 除外。
        val retain = if (!meta.migrated) {
            val localUnique = SessionOrderLogic.effectivePinnedIds(_state.value.sessionOrder)
                .filter { it !in host && (pin || it != sessionId) }
            (failed + localUnique).distinct()
        } else {
            failed
        }
        applyPinMirror(host, retain)
        return true
    }

    /** 左滑「置顶」：Host 模式走 session.pin；本地模式保留原本机记录。 */
    suspend fun pinSession(sessionId: String): Boolean {
        if (sessionId.isEmpty()) return false
        if (_state.value.pinSyncMeta.hostCapable) {
            if (!PinSyncLogic.isValidSessionId(sessionId)) return false
            return hostPinAction(sessionId, true)
        }
        return updateSessionOrder { SessionOrderLogic.pinSession(it, sessionId, now()) }
    }

    /** 左滑「取消置顶」：Host 模式走 session.unpin；本地模式保留原本机记录。 */
    suspend fun unpinSession(sessionId: String): Boolean {
        if (sessionId.isEmpty()) return false
        if (_state.value.pinSyncMeta.hostCapable) {
            if (!PinSyncLogic.isValidSessionId(sessionId)) return false
            return hostPinAction(sessionId, false)
        }
        val groupKey = SessionListLogic.workspaceGroupKey(_state.value.sessions.firstOrNull { it.sessionId == sessionId })
        return updateSessionOrder { SessionOrderLogic.unpinSession(it, sessionId, groupKey) }
    }

    /** 能力不可用：本地模式 + 每进程一次 pinLocalOnlyHint；绝不调用 session.pinSet。 */
    private suspend fun applyPinCapabilityUnavailable() {
        val meta = _state.value.pinSyncMeta
        if (meta.hostCapable) updatePinMeta(meta.copy(hostCapable = false))
        if (!pinLocalHintShown) {
            pinLocalHintShown = true
            val hint = pinStrings().pinLocalOnlyHint
            _state.update { it.copy(pinLocalOnlyHint = hint) }
        }
    }

    /**
     * 非 Host 模式：列表刷新完成并释放 loading 后异步探测（独立协程，不阻塞 refreshSessions）。
     * - 探测 true → 调 syncPinSetFromHost（pinSet 成功才进入 Host 模式）；
     * - 探测 false/缺失 → 本地模式 + 一次性提示，pinSet 调用 0 次；
     * - 探测 invalid_argument → 同能力不可用；网络/超时/internal → 不切模式/不提示/下轮重试。
     * 在途防重入；仅最新 listSeq 代次的结果可应用。
     */
    private fun launchPinProbe(gen: Int) {
        if (!device.isReady()) return
        if (_state.value.pinSyncMeta.hostCapable) return
        val start = synchronized(pinProbeLock) {
            if (pinProbeInFlight) {
                pinProbeQueuedGen = gen
                false
            } else {
                pinProbeInFlight = true
                true
            }
        }
        if (!start) return
        scope.launch {
            try {
                val supported = try {
                    device.probePinSupport().awaitFuture()
                } catch (e: Exception) {
                    if (gen == listSeq && PinSyncLogic.isPinSetCapabilityUnavailable(ErrorCodes.of(e))) {
                        applyPinCapabilityUnavailable()
                    }
                    // 其它错误（网络/超时/internal/schema_invalid）：不切换、不提示，下轮刷新重试。
                    return@launch
                }
                if (gen != listSeq) return@launch
                if (supported) {
                    if (!_state.value.pinSyncMeta.hostCapable) syncPinSetFromHost()
                } else {
                    applyPinCapabilityUnavailable()
                }
            } finally {
                var queued = -1
                synchronized(pinProbeLock) {
                    pinProbeInFlight = false
                    if (pinProbeQueuedGen >= 0) {
                        queued = pinProbeQueuedGen
                        pinProbeQueuedGen = -1
                    }
                }
                if (queued >= 0 && queued == listSeq && !_state.value.pinSyncMeta.hostCapable && device.isReady()) {
                    launchPinProbe(queued)
                }
            }
        }
    }

    /**
     * Host 模式直接 session.pinSet（对齐/迁移/pendingUnpin）或探测 true 后的确认：
     * - 成功 → Host 模式（持久化），重试 pendingUnpin，迁移失败项，最后对齐 Host 镜像；
     * - invalid_argument（不限 message；兼容旧网关固定目录）→ 本地模式 + 一次性提示；
     * - 其它错误（网络/超时/internal）→ 不切换模式、不写分叉数据。
     */
    private suspend fun syncPinSetFromHost() {
        if (!device.isReady()) return
        val hostResult = try {
            GatewayResults.parseSessionPin(device.pinSet().awaitFuture()).pinnedSessionIds
        } catch (e: Exception) {
            val code = ErrorCodes.of(e)
            if (PinSyncLogic.isPinSetCapabilityUnavailable(code)) {
                applyPinCapabilityUnavailable()
            }
            return
        }
        var meta = _state.value.pinSyncMeta
        if (!meta.hostCapable) {
            meta = meta.copy(hostCapable = true)
            updatePinMeta(meta)
            pinLocalHintShown = false
            _state.update { it.copy(pinLocalOnlyHint = "") }
        }
        var host = hostResult
        // 1) hideSession 失败入队的 pendingUnpin：仍在 Host 集才重试；成功/已不在集/not_found → 出队。
        if (meta.pendingUnpin.isNotEmpty()) {
            var pending = meta.pendingUnpin
            for (id in meta.pendingUnpin.toList()) {
                if (id !in host) {
                    pending = pending.filter { it != id }
                    continue
                }
                try {
                    host = GatewayResults.parseSessionPin(device.unpinSession(id).awaitFuture()).pinnedSessionIds
                    pending = pending.filter { it != id }
                } catch (e: Exception) {
                    if (ErrorCodes.of(e) == "not_found") pending = pending.filter { it != id }
                }
            }
            if (pending != meta.pendingUnpin) {
                meta = meta.copy(pendingUnpin = pending)
                updatePinMeta(meta)
            }
        }
        // 2) 首次迁移（禁止 overwrite-losing）：失败项从底到顶逐个 pin；仅无失败才置 migrated。
        if (!meta.migrated) {
            var failed = meta.failedLocalPinIds.filterNot { it in host }
            if (failed != meta.failedLocalPinIds) {
                meta = meta.copy(failedLocalPinIds = failed)
                updatePinMeta(meta)
            }
            val localOrder = SessionOrderLogic.effectivePinnedIds(_state.value.sessionOrder)
            val candidates = PinSyncLogic.migrationCandidates(localOrder, host, failed)
            for (id in candidates.asReversed()) {
                try {
                    host = GatewayResults.parseSessionPin(device.pinSession(id).awaitFuture()).pinnedSessionIds
                    failed = failed.filterNot { it == id || it in host }
                    meta = meta.copy(failedLocalPinIds = failed, migrated = false)
                    updatePinMeta(meta)
                } catch (e: Exception) {
                    val code = ErrorCodes.of(e)
                    val archived = PinSyncLogic.isArchivedBusinessError(code, ErrorCodes.messageOf(e))
                    if (code == "not_found" || archived) {
                        failed = failed.filter { it != id }
                    } else if (id !in failed) {
                        failed = failed + id
                    }
                    meta = meta.copy(failedLocalPinIds = failed, migrated = false)
                    updatePinMeta(meta)
                }
            }
            if (failed.isEmpty()) {
                meta = meta.copy(migrated = true, failedLocalPinIds = emptyList())
                updatePinMeta(meta)
                applyPinMirror(host, emptyList())
            } else {
                meta = meta.copy(failedLocalPinIds = failed, migrated = false)
                updatePinMeta(meta)
                applyPinMirror(host, failed)
            }
        } else {
            applyPinMirror(host, emptyList())
        }
    }

    /** 置顶区重排（完整排列校验由纯逻辑执行；非法输入 no-op）。 */
    suspend fun reorderPinned(orderedIds: List<String>): Boolean =
        updateSessionOrder { SessionOrderLogic.reorderPinned(it, orderedIds) }

    /**
     * 普通组重排：orderedIds 须覆盖该组当前记录 ∪ 组内已加载会话 id 的完整排列（不允许跨组/重复/未知 id）。
     * 记录尚未覆盖该组时先以 orderedIds 的集合作为该组记录基准，再走纯逻辑完整排列校验。
     */
    suspend fun reorderNormal(groupKey: String, orderedIds: List<String>): Boolean {
        if (groupKey.isBlank()) return false
        return updateSessionOrder { cur ->
            val existing = cur.normalOrders[groupKey].orEmpty()
            val groupIds = _state.value.sessions
                .filter { SessionListLogic.workspaceIdentityFor(it).key == groupKey }
                .map { it.sessionId }.toHashSet()
            val allowed = groupIds + existing
            val legal = orderedIds.all { it.isNotBlank() && it.length <= SessionOrderLogic.MAX_ID_LENGTH && it in allowed } &&
                orderedIds.size == orderedIds.toSet().size
            if (!legal) return@updateSessionOrder cur
            val seededList = (existing + orderedIds).distinct()
            val seeded = if (seededList == existing) cur else cur.copy(normalOrders = cur.normalOrders + (groupKey to seededList))
            SessionOrderLogic.reorderNormal(seeded, groupKey, orderedIds)
        }
    }

    /** 拖拽提交（置顶区）：Host 模式置顶顺序由 Host 权威，拒绝本地改序；本地模式保持原行为。 */
    suspend fun commitPinnedDrag(visibleIds: List<String>, newVisibleOrder: List<String>): Boolean {
        if (_state.value.pinSyncMeta.hostCapable) return false
        return updateSessionOrder { cur ->
            val full = SessionOrderLogic.effectivePinnedIds(cur)
            val merged = SessionOrderLogic.applyLocalReorder(full, visibleIds, newVisibleOrder)
            SessionOrderLogic.reorderPinned(cur, merged)
        }
    }

    /** 拖拽提交（普通 workspace 组）：完整顺序 = 既有记录 + 组内已加载 id；仅重排可见子集后落盘。 */
    suspend fun commitNormalDrag(groupKey: String, visibleIds: List<String>, newVisibleOrder: List<String>): Boolean =
        updateSessionOrder { cur ->
            val existing = cur.normalOrders[groupKey].orEmpty()
            val groupIds = _state.value.sessions
                .filter { SessionListLogic.workspaceIdentityFor(it).key == groupKey }
                .map { it.sessionId }
            val full = SessionListLogic.normalOrderFullForDrag(cur, groupKey, groupIds)
            val merged = SessionOrderLogic.applyLocalReorder(full, visibleIds, newVisibleOrder)
            val seeded = if (existing == full) cur else cur.copy(normalOrders = cur.normalOrders + (groupKey to full))
            SessionOrderLogic.reorderNormal(seeded, groupKey, merged)
        }

    /** 删除会话排序记录（本机隐藏/显式清理共用）。 */
    suspend fun removeSessionOrderEntry(sessionId: String): Boolean =
        updateSessionOrder { SessionOrderLogic.removeSessionFromOrder(it, sessionId) }

    /** 按当前列表已知 id 清理排序记录（仅由完整列表加载成功路径调用）。 */
    suspend fun pruneSessionOrder(knownIds: Collection<String>): Boolean {
        val known = knownIds.toSet()
        return updateSessionOrder { SessionOrderLogic.pruneOrderState(it, known) }
    }

    // ------------------------------------------------------------------ session drafts（输入框草稿；仅本机，不发网关）

    /** 读取某会话草稿文本（无则空串）。只读内存态，不触发 UI 重组。 */
    fun draftFor(sessionId: String): String = synchronized(draftLock) {
        DraftStoreLogic.draftFor(sessionDrafts, sessionId)
    }

    /**
     * 保存某会话草稿：立即写内存 + 持久化（页面侧负责 300–400ms 去抖与销毁前 flush）。
     * 返回是否发生单条 256 KiB 截断（clamped）；持久化失败不阻塞输入（内存态继续，下次变更重试）。
     * 空文本 = 删除该会话草稿。
     */
    suspend fun saveDraft(sessionId: String, text: String): Boolean {
        if (sessionId.isEmpty()) return false
        val (next, clamped) = synchronized(draftLock) {
            val upsert = DraftStoreLogic.upsertDraft(sessionDrafts, sessionId, text, now())
            val evicted = DraftStoreLogic.evictForCaps(upsert.drafts, sessionId)
            sessionDrafts = evicted
            evicted to upsert.clamped
        }
        runCatching { settings.saveSessionDrafts(next) }
        return clamped
    }

    /** 删除某会话草稿（本机隐藏/显式清理共用）。无变化不落盘。 */
    suspend fun removeDraft(sessionId: String) {
        if (sessionId.isEmpty()) return
        val next: List<SessionDraft> = synchronized(draftLock) {
            val updated = DraftStoreLogic.removeDraft(sessionDrafts, sessionId)
            if (updated.size == sessionDrafts.size) null else {
                sessionDrafts = updated
                updated
            }
        } ?: return
        runCatching { settings.saveSessionDrafts(next) }
    }

    /**
     * 发送 accepted 后比对清除：仅当草稿仍等于 [sentText] 才删除（compare-and-clear），
     * 避免误删发送后新输入；失败/超时/未 accepted 路径不调用。
     */
    suspend fun clearDraftIfMatches(sessionId: String, sentText: String) {
        if (sessionId.isEmpty()) return
        val next: List<SessionDraft> = synchronized(draftLock) {
            val updated = DraftStoreLogic.clearIfMatches(sessionDrafts, sessionId, sentText)
            if (updated.size == sessionDrafts.size) null else {
                sessionDrafts = updated
                updated
            }
        } ?: return
        runCatching { settings.saveSessionDrafts(next) }
    }

    /** 按当前列表已知 id 清理草稿（仅由完整列表加载成功路径调用，与排序 prune 同门控）。 */
    suspend fun pruneSessionDrafts(knownIds: Collection<String>): Boolean {
        val known = knownIds.toSet()
        val next: List<SessionDraft> = synchronized(draftLock) {
            val updated = DraftStoreLogic.pruneDrafts(sessionDrafts, known)
            if (updated.size == sessionDrafts.size) null else {
                sessionDrafts = updated
                updated
            }
        } ?: return false
        runCatching { settings.saveSessionDrafts(next) }
        return true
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
        var probeAfterSuccess = false
        var useEventCursor = p2Coordinator?.wantsEventCursor() == true
        // 0.4.4：非 legacy 才发 lastMessageAt opt-in；降级置位后本控制器不再发送。
        var useLastMessage = !legacyMode && !sessionListMetaUnsupported
        try {
            while (true) {
                try {
                    val p2 = p2Coordinator
                    val raw = if (legacyMode) {
                        device.listSessions(cursor, null, null, null)
                    } else if (useEventCursor && useLastMessage) {
                        device.listSessionsWithEventCursorAndLastMessage(cursor, mode, query.takeIf { it.isNotEmpty() }, scope)
                    } else if (useEventCursor) {
                        device.listSessionsWithEventCursor(cursor, mode, query.takeIf { it.isNotEmpty() }, scope)
                    } else if (useLastMessage) {
                        device.listSessionsWithLastMessage(cursor, mode, query.takeIf { it.isNotEmpty() }, scope)
                    } else {
                        device.listSessions(cursor, mode, query.takeIf { it.isNotEmpty() }, scope)
                    }
                    val rawObj = raw.awaitFuture()
                    val parsed = GatewayResults.parseSessionList(rawObj)
                    if (seq != listSeq) return
                    var incoming = parsed.items
                    if (legacyMode) incoming = SessionListLogic.legacyFallbackSessions(incoming, mode, query)
                    val unreadable = _state.value.unreadableIds
                    incoming = SessionListLogic.sessionsHidingUnreadable(incoming, unreadable)
                    val existing = _state.value.sessions
                    // 0.3.3 回滚开关 sessionListDiffEnabled（默认 false → 原整表合并/替换路径不变）：
                    // 开启后按 sessionId+updatedAt+内容签名局部合并，未变化行复用旧 SessionView 实例（只更新变化卡片）。
                    val merged = if (st0.settings.sessionListDiffEnabled) {
                        mergeSessionRowsWithDiff(existing, incoming, reset)
                    } else {
                        SessionListLogic.sessionsOnListSuccess(existing, incoming, reset)
                    }
                    val next = if (legacyMode && (mode == "archived" || mode == "none")) "" else (parsed.nextCursor ?: "")
                    _state.update {
                        it.copy(
                            sessions = merged, nextCursor = next, sessionsError = "",
                            sessionsArchiveSupportedKnown = true,
                            sessionsArchiveSupported = if (legacyMode) false else (parsed.archiveSupported == true),
                            errorText = "",
                        )
                    }
                    // P2 快照挂点：仅本次请求带 eventCursor opt-in 且响应带能力字段时生效；随后按能力订阅。
                    if (useEventCursor && p2 != null) {
                        p2.onSessionListResponse(rawObj, parsed.items.map { it.toP2Summary() }, usedEventCursor = true)
                    }
                    // 0.2.4 同步（Harmony 0.2.5 applyitems-fix）：list 成功后按 updatedAt 差量挑选需重拉消息条目的会话
                    queueItemSyncForChangedSessions(merged)
                    updateUnreadState()
                    // 置顶联动：已 Host 模式直接 pinSet 对齐/迁移；非 Host 模式等 loading 释放后异步 sentinel 探测。
                    // Host 对齐必须在 prune 之前，避免按 knownIds 误删本地置顶镜像。
                    if (_state.value.pinSyncMeta.hostCapable) {
                        syncPinSetFromHost()
                    } else {
                        probeAfterSuccess = true
                    }
                    // 完整列表加载成功（无分页 + 无 query + 范围全部 + 归档显示全部 + 非旧网关）才清理远端已不存在的排序记录
                    if (SessionListLogic.shouldPruneOrderOnFullLoad(reset, legacyMode, next, query, scope, mode)) {
                        val known = (merged.map { it.sessionId } + _state.value.unreadableIds).toSet()
                        if (_state.value.pinSyncMeta.hostCapable) {
                            // Host 模式：全局 Host 置顶集保留不按 knownIds prune；仅清普通顺序。
                            updateSessionOrder { PinSyncLogic.pruneNormalOrdersKeepingPinned(it, known) }
                        } else {
                            pruneSessionOrder(known)
                        }
                        // 草稿同门控 prune（仅完整列表加载成功时，避免分页/搜索时误删）
                        pruneSessionDrafts(known)
                    }
                    break
                } catch (e: Exception) {
                    if (seq != listSeq) return
                    val code = ErrorCodes.of(e)
                    // 旧主机不识 eventCursor：仅本地开关 on + 能力 Unknown 时每连接最多一次探测，
                    // 缓存 Unsupported 至重连，并立即按原参数（不带 eventCursor）重试，轮询不受影响。
                    if (useEventCursor && p2Coordinator?.onSessionListError(code) == true) {
                        useEventCursor = false
                        continue
                    }
                    // 0.4.4：旧网关拒收 lastMessageAt → 去掉该参数（保留 archived/query/workspaceScope）
                    // 重试一次；置位后本控制器生命周期内不再发送（显示回退 updatedAt，不影响其它能力）。
                    if (useLastMessage && code == "invalid_argument" && !sessionListMetaUnsupported) {
                        sessionListMetaUnsupported = true
                        useLastMessage = false
                        continue
                    }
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
        // 列表 UI 与 loading 已更新/释放后再异步探测置顶能力，慢探测不推迟列表显示/刷新完成。
        if (probeAfterSuccess) launchPinProbe(seq)
    }

    /**
     * 0.3.3 diff 局部合并 + 运行时自动回退：applyPage 抛异常（exception）或结果与契约期望不一致（inconsistent）
     * 时，回退旧整表合并路径 `SessionListLogic.sessionsOnListSuccess`，只累加安全计数/原因码（不含 id/标题/正文）。
     * 回退不影响：排序/置顶记录（sessionOrder 独立）、未读（updateUnreadState 独立）、连接状态（不参与合并）、
     * 滚动位置（行稳定 key + 屏幕级 LazyListState 不因实例替换而丢失首可见锚点）。开关值不因回退改变（下次仍尝试 diff）。
     */
    private fun mergeSessionRowsWithDiff(existing: List<SessionView>, incoming: List<SessionView>, reset: Boolean): List<SessionView> {
        var result: SessionListPageResult? = null
        var failed = false
        try {
            result = sessionDiffApply(existing, incoming, reset)
        } catch (_: Exception) {
            failed = true
        }
        val applied = result
        if (!failed && applied != null && SessionListDiffLogic.isConsistentPageResult(existing, incoming, reset, applied)) {
            return applied.rows
        }
        val reason = if (failed) SessionListDiffLogic.FALLBACK_REASON_EXCEPTION else SessionListDiffLogic.FALLBACK_REASON_INCONSISTENT
        _state.update {
            it.copy(
                sessionDiffFallbacks = it.sessionDiffFallbacks + 1,
                sessionDiffFallbackReason = reason,
            )
        }
        return SessionListLogic.sessionsOnListSuccess(existing, incoming, reset)
    }

    suspend fun loadMoreSessions() {
        if (_state.value.nextCursor.isEmpty()) return
        refreshSessions(false)
    }

    /** 新建会话（手机端组）：session.create → 设置当前会话并返回 sessionId（失败返回空串）。 */
    suspend fun newSession(): String {
        // P0 断连缓存：未认证禁止新建（不调用 session.create）；仅已认证且设备就绪可建
        if (!device.isReady() || _state.value.connection != "authenticated") {
            _state.update { it.copy(sessionsError = SessionTexts.SESSION_LIST_NOT_CONNECTED) }
            return ""
        }
        return try {
            val res = GatewayResults.parseCreate(device.createSession(newRequestId()).awaitFuture())
            historyRequestSeq++
            _state.update {
                it.copy(currentSessionId = res.sessionId, draftSession = false, currentSessionArchived = false, messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L, errorText = "", imageData = emptyMap())
            }
            historyLoadedSessionId = res.sessionId
            res.sessionId
        } catch (e: Exception) {
            _state.update { it.copy(sessionsError = userMessage(ErrorCodes.of(e), "新建失败")) }
            ""
        }
    }

    // ------------------------------------------------------------------ P0 懒创建（本地草稿详情）

    private val draftCreateLock = Any()
    @Volatile
    private var draftCreateInFlight: Boolean = false

    /**
     * P0：点“新建会话”只进入本地草稿详情——不调用 session.create/任何网关、不产生服务端会话/列表空行。
     * 未输入直接返回由 [discardDraftSession] 丢弃草稿。
     */
    private fun newDraftScope(): String =
        NewSessionDraftLogic.normalizeScope(_state.value.deviceId, _state.value.hostFingerprint)

    /** P0：进入本地草稿详情并载入未提交的新会话草稿（独立 key；scope 不匹配 → 空草稿，不跨账号串内容）。 */
    suspend fun openDraftSession() {
        val scope = newDraftScope()
        val raw = runCatching { settings.loadNewSessionDraftRaw() }.getOrElse { "" }
        val rec = NewSessionDraftLogic.parse(raw, scope)
        historyRequestSeq++
        historyLoadedSessionId = ""
        _state.update {
            it.copy(
                currentSessionId = rec.pendingSessionId, draftSession = true,
                newSessionDraft = rec.text, newSessionDraftPendingId = rec.pendingSessionId,
                currentSessionArchived = false,
                messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L,
                errorText = "", imageData = emptyMap(),
            )
        }
    }

    /** 放弃本地草稿详情（返回列表）：不调用网关/不产生会话/列表无空行；未提交输入已由 saveNewSessionDraft 持久化，重开恢复。 */
    fun discardDraftSession() {
        if (!_state.value.draftSession) return
        historyRequestSeq++
        historyLoadedSessionId = ""
        _state.update {
            it.copy(
                currentSessionId = "", draftSession = false, newSessionDraft = "", newSessionDraftPendingId = "",
                messages = emptyList(), historyLoading = false,
                historyHasMore = false, historyBeforeSeq = -1L, errorText = "", imageData = emptyMap(),
            )
        }
    }

    /** P0：保存新会话草稿（独立 key；空/仅空白且无 pendingSessionId → 清除，不留空草稿）。 */
    suspend fun saveNewSessionDraft(text: String) {
        val clamped = NewSessionDraftLogic.clamp(text)
        val pending = _state.value.newSessionDraftPendingId
        if (clamped.isBlank() && pending.isBlank()) {
            _state.update { it.copy(newSessionDraft = "") }
            runCatching { settings.saveNewSessionDraftRaw("") }
            return
        }
        val raw = NewSessionDraftLogic.encode(newDraftScope(), clamped, pending)
        _state.update { it.copy(newSessionDraft = clamped) }
        runCatching { settings.saveNewSessionDraftRaw(raw) }
    }

    /** 发送 accepted 后清空新会话草稿（文本或 pendingSessionId 命中本会话；不影响其它已有会话草稿）。 */
    private suspend fun clearNewSessionDraftIfMatches(sessionId: String, text: String) {
        val st = _state.value
        if (st.newSessionDraft.isEmpty() && st.newSessionDraftPendingId.isEmpty()) return
        val matchPending = st.newSessionDraftPendingId.isNotEmpty() && st.newSessionDraftPendingId == sessionId
        val matchText = st.newSessionDraft.isNotEmpty() && st.newSessionDraft == text
        if (!matchPending && !matchText) return
        _state.update { it.copy(newSessionDraft = "", newSessionDraftPendingId = "") }
        runCatching { settings.saveNewSessionDraftRaw("") }
    }

    /**
     * P0：草稿首次提交发送时才调用 session.create（恰好一次）；in-flight 双击/重试直接返回空串（不重复创建）。
     * 创建失败返回空串：保持草稿态、不产生本地消息/幽灵会话，可再次发送重试；创建成功绑定 currentSessionId 并退出草稿态。
     */
    private suspend fun createDraftSessionOnce(): String {
        synchronized(draftCreateLock) {
            val cur = _state.value
            if (!cur.draftSession || cur.currentSessionId.isNotEmpty()) return cur.currentSessionId
            if (draftCreateInFlight) return ""
            draftCreateInFlight = true
        }
        try {
            // P0 断连缓存：未认证不调用 session.create（保持草稿与输入，可重试）
            if (!device.isReady() || _state.value.connection != "authenticated") {
                _state.update { it.copy(errorText = "电脑端未连接，稍后可重试") }
                return ""
            }
            val res = GatewayResults.parseCreate(device.createSession(newRequestId()).awaitFuture())
            val sid = res.sessionId
            if (sid.isEmpty()) {
                _state.update { it.copy(errorText = "新建失败") }
                return ""
            }
            historyRequestSeq++
            historyLoadedSessionId = sid
            _state.update {
                if (it.draftSession && it.currentSessionId.isEmpty()) {
                    it.copy(
                        currentSessionId = sid, draftSession = false, newSessionDraftPendingId = sid,
                        currentSessionArchived = false,
                        messages = emptyList(), historyLoading = false, historyHasMore = false, historyBeforeSeq = -1L,
                        errorText = "", imageData = emptyMap(),
                    )
                } else it
            }
            // 若创建在途期间用户已返回/丢弃草稿，则不绑定、不发送
            if (_state.value.currentSessionId != sid) return ""
            // 创建成功但发送尚未确认：pendingSessionId 仅保存在新会话草稿局部（重开/重试不再重复 create）
            val stNow = _state.value
            val draftRaw = NewSessionDraftLogic.encode(newDraftScope(), stNow.newSessionDraft, sid)
            if (draftRaw.isNotEmpty()) runCatching { settings.saveNewSessionDraftRaw(draftRaw) }
            return sid
        } catch (e: Exception) {
            _state.update { it.copy(errorText = userMessage(ErrorCodes.of(e), "新建失败")) }
            return ""
        } finally {
            synchronized(draftCreateLock) { draftCreateInFlight = false }
        }
    }

    suspend fun hideSession(sessionId: String, title: String) {
        if (sessionId.isEmpty()) return
        // 隐藏优先：本地隐藏集合先落盘，后续 Host unpin 失败也不回退本机隐藏。
        val updated = settings.hideSession(sessionId, title)
        _state.update { it.copy(hiddenSessions = updated) }
        val st = _state.value
        if (st.pinSyncMeta.hostCapable && SessionOrderLogic.effectivePinnedIds(st.sessionOrder).contains(sessionId)) {
            // Host 模式且当前在 Host 置顶镜像内：先 unpin（成功覆盖完整集；失败入持久化 pendingUnpin）。
            val raw = try {
                device.unpinSession(sessionId).awaitFuture()
            } catch (e: Exception) {
                val meta = _state.value.pinSyncMeta
                updatePinMeta(PinSyncLogic.addPendingUnpin(meta, sessionId))
                updateSessionOrder { PinSyncLogic.removeFromNormalOrders(it, sessionId) }
                _state.update { it.copy(errorText = pinStrings().unpinFailed) }
                removeDraft(sessionId)
                return
            }
            val host = try {
                GatewayResults.parseSessionPin(raw).pinnedSessionIds
            } catch (_: Exception) {
                val meta = _state.value.pinSyncMeta
                updatePinMeta(PinSyncLogic.addPendingUnpin(meta, sessionId))
                updateSessionOrder { PinSyncLogic.removeFromNormalOrders(it, sessionId) }
                _state.update { it.copy(errorText = pinStrings().unpinFailed) }
                removeDraft(sessionId)
                return
            }
            val meta = _state.value.pinSyncMeta
            val failed = meta.failedLocalPinIds.filterNot { it == sessionId }
            if (failed != meta.failedLocalPinIds) updatePinMeta(meta.copy(failedLocalPinIds = failed))
            val retain = if (!meta.migrated) {
                val localUnique = SessionOrderLogic.effectivePinnedIds(_state.value.sessionOrder)
                    .filter { it !in host && it != sessionId }
                (failed + localUnique).distinct()
            } else {
                failed
            }
            applyPinMirror(host, retain)
            updateSessionOrder { PinSyncLogic.removeFromNormalOrders(it, sessionId) }
        } else if (st.pinSyncMeta.hostCapable) {
            // Host 模式但不在置顶集：只清普通顺序（不碰全局 Host pinned 镜像）。
            updateSessionOrder { PinSyncLogic.removeFromNormalOrders(it, sessionId) }
        } else {
            // 本地模式：保留原行为（pinned/pinnedOrder/normalOrders 全清）。
            removeSessionOrderEntry(sessionId)
        }
        // 删除（本机隐藏）：立即清理该会话草稿并持久化
        removeDraft(sessionId)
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
            // Host 归档会自动移 pin：已 Host 模式立即 pinSet 对齐；非 Host 模式由随后的刷新异步 sentinel 探测。
            if (_state.value.pinSyncMeta.hostCapable) syncPinSetFromHost()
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
        historyLoadedSessionId = ""
        if (!sameSession) attachmentFailed.clear()
        _state.update {
            it.copy(
                currentSessionId = sessionId, draftSession = false, currentSessionArchived = SessionListLogic.findSessionArchived(st.sessions, sessionId),
                historyLoading = true, historyHasMore = false, historyBeforeSeq = -1L,
                messages = if (sameSession) it.messages else emptyList(),
                errorText = "", imageData = if (sameSession) it.imageData else emptyMap(),
            )
        }
        try {
            val res = GatewayResults.parseHistory(device.history(sessionId, null, 50).awaitFuture())
            // 旧请求/旧会话响应不得覆写当前会话的消息、游标或加载态（对齐 Harmony historyRequestSeq 守卫）。
            if (requestSeq != historyRequestSeq || _state.value.currentSessionId != sessionId) return
            // 历史成功到达并确认仍是当前会话后，才允许详情可见推进已读（在 applyItems 前写入，
            // 使同批历史先到且详情已可见时 afterItemsApplied 能推进；详情未可见时等 noteSessionDetailShown 补推进）。
            historyLoadedSessionId = sessionId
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
            syncSessionImages(sessionId)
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
                syncSessionImages(sid)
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
                // 刷新是详情页的恢复/重试路径：成功返回最新历史后同样视为历史已加载，允许详情可见推进已读。
                historyLoadedSessionId = sid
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
            syncSessionImages(sid)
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
        val isDraft = st.draftSession && st.currentSessionId.isEmpty()
        var sid = st.currentSessionId
        if (!isDraft && sid.isEmpty()) return
        // P0 断连缓存：草稿输入在未认证被拒前也先落入新会话草稿（不丢输入；不调用网关）
        if (isDraft && text.isNotBlank()) {
            _state.update { it.copy(newSessionDraft = text) }
            runCatching {
                settings.saveNewSessionDraftRaw(NewSessionDraftLogic.encode(newDraftScope(), text, _state.value.newSessionDraftPendingId))
            }
        }
        if (st.currentSessionArchived) {
            _state.update { it.copy(errorText = SessionTexts.ARCHIVED_SESSION_READONLY_TEXT) }
            return
        }
        if (!device.isReady() || _state.value.connection != "authenticated") {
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
        // 客户端 32 KiB 预检查（协议 MAX_TEXT_BYTES，与输入框同一上限；语音自动发送等入口复用本函数）：
        // 超限不构造本地消息、不发送、不清草稿，errorText 用四语言最小层 composerTooLong。
        if (text.trim().isNotEmpty() && !ComposerLogic.canSendText(text)) {
            _state.update {
                it.copy(errorText = DetailActionCopy.forLocale(java.util.Locale.getDefault().toLanguageTag()).composerTooLong)
            }
            return
        }
        val content = buildContent(text, images)
        val requestId = newRequestId()
        val refs = images.map { ChatImageRef(attachmentRef = "", mediaType = it.mediaType, width = it.width, height = it.height, size = it.byteLength, data = it.base64) }
        // P0 懒创建：草稿首次发送才创建（恰好一次）；创建失败不添加本地消息/不产生幽灵会话，可重试；
        // 输入文本先落入新会话草稿（失败/重启不丢输入），发送 accepted 后清空。
        if (isDraft) {
            _state.update { it.copy(newSessionDraft = text) }
            runCatching {
                settings.saveNewSessionDraftRaw(NewSessionDraftLogic.encode(newDraftScope(), text, _state.value.newSessionDraftPendingId))
            }
            val created = createDraftSessionOnce()
            if (created.isEmpty()) return
            sid = created
        }
        val local = MessageLogic.newLocalMessage(text, requestId, now(), refs)
        _state.update { if (it.currentSessionId == sid) it.copy(messages = it.messages + local, errorText = "") else it }
        sendContent(sid, local.localId, requestId, content)
    }

    /** 重试失败/超时消息（同一 requestId 幂等；replied/input_required 不重发）。 */
    suspend fun retryMessage(localId: String) {
        val st = _state.value
        val sid = st.currentSessionId
        val msg = st.messages.firstOrNull { it.localId == localId } ?: return
        if (sid.isEmpty() || st.currentSessionArchived) return
        if (!MessageLogic.canRetryState(msg.state)) return
        if (!device.isReady() || _state.value.connection != "authenticated") {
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
        // 发送 accepted：仅当草稿仍等于刚发送文本时清除（compare-and-clear）；失败/超时/未 accepted 保留草稿
        clearDraftIfMatches(sessionId, _state.value.messages.firstOrNull { it.localId == localId }?.text ?: "")
        // P0 新会话草稿：发送 accepted 成功后清空（失败保持可重试，不丢输入）
        clearNewSessionDraftIfMatches(sessionId, _state.value.messages.firstOrNull { it.localId == localId }?.text ?: "")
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
                fetchMissingAttachments(sessionId)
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

    /**
     * 历史加载/刷新成功并合并后：调用 session.attachments.list 把 user+assistant 图片引用按 seq 合入当前消息。
     * 旧网关不支持/失败时静默降级（不写 errorText、不影响历史展示）；随后自动拉取缺失的附件字节。
     */
    private suspend fun syncSessionImages(sessionId: String) {
        if (_state.value.currentSessionId != sessionId) return
        try {
            val res = GatewayResults.parseSessionImages(device.listSessionImages(sessionId).awaitFuture())
            // 迟到响应：会话已切换则丢弃，避免串会话
            if (_state.value.currentSessionId != sessionId) return
            _state.update { st ->
                st.copy(messages = ImageRefsLogic.mergeImageRefs(st.messages, res.images))
            }
        } catch (_: Exception) {
            // 旧网关 method not found / 网络失败：静默忽略
        }
        fetchMissingAttachments(sessionId)
    }

    /** 自动拉取缺失附件（顺序执行，并发度 1；in-flight/失败记录见 loadAttachment）。 */
    private suspend fun fetchMissingAttachments(sessionId: String) {
        val st = _state.value
        if (st.currentSessionId != sessionId) return
        val prefix = "$sessionId\u0000"
        val failed = attachmentFailed.asSequence()
            .filter { it.startsWith(prefix) }
            .map { it.substring(prefix.length) }
            .toSet()
        val missing = ImageRefsLogic.missingAttachmentRefs(st.messages, st.imageData, failed)
        for (ref in missing) {
            if (_state.value.currentSessionId != sessionId) return
            loadAttachment(sessionId, ref)
        }
    }

    /**
     * 拉取图片附件字节（attachments.get，user/assistant 引用均可）：仅内存缓存 base64（按 attachmentRef 复用）；
     * in-flight 去重；失败记录避免自动路径无限重试（点按仍可手动重试）；会话已切换时不写缓存。失败返回 null。
     */
    suspend fun loadAttachment(sessionId: String, attachmentRef: String): String? {
        if (attachmentRef.isEmpty()) return null
        _state.value.imageData[attachmentRef]?.let { return it }
        if (_state.value.currentSessionId != sessionId) return null
        val key = "$sessionId\u0000$attachmentRef"
        if (!attachmentInFlight.add(key)) return null
        return try {
            val res = GatewayResults.parseAttachment(device.getAttachment(sessionId, attachmentRef, null).awaitFuture())
            attachmentFailed.remove(key)
            if (_state.value.currentSessionId == sessionId) {
                _state.update { it.copy(imageData = it.imageData + (attachmentRef to res.data)) }
                res.data
            } else null
        } catch (_: Exception) {
            attachmentFailed.add(key)
            null
        } finally {
            attachmentInFlight.remove(key)
        }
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
        // 需求方2026-12-25 统一口径：详情可见 + 当前会话 + 已知最新 seq>0 即推进已读；
        // 不再等待/historyLoaded 作为阻塞门（history 慢/失败/未回时也要及时清已知未读）；
        // 列表页 detailVisibleSessionId 为空，绝不推进；旧会话回写由 currentSessionId/调用方守卫排除。
        val viewed = sessionId.isNotEmpty() &&
            sessionId == detailVisibleSessionId &&
            _state.value.currentSessionId == sessionId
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

    /**
     * SessionDetailScreen 可见登记：登记当前正在查看的会话详情。
     * 需求方2026-12-25：进入详情即用已知 cursorFor(sessionId) 及时推进已读（不等 history 完成；
     * history 慢/失败/未回均清已知 cursor）；仅要求当前会话==sessionId 且 cursor>0。
     * markSessionRead 内部同步调用 updateUnreadState()，列表红点立即刷新。
     */
    fun noteSessionDetailShown(sessionId: String) {
        if (sessionId.isEmpty()) return
        detailVisibleSessionId = sessionId
        if (_state.value.currentSessionId != sessionId) return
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

    // ------------------------------------------------------------------ P2 会话事件流（默认关）

    private fun ensureP2Coordinator(deviceId: String) {
        if (deviceId.isEmpty()) return
        synchronized(p2Lock) {
            if (p2Coordinator != null) {
                p2Coordinator?.setEnabled(true)
                return
            }
            val c = p2Events ?: P2EventsCoordinator(
                deviceId = deviceId,
                transport = { device.sessionEventsTransport() },
                timer = connectTimer,
                now = now,
            )
            c.callbacks = object : P2EventsCoordinator.Callbacks {
                override fun onSnapshotRequired() {
                    scope.launch { refreshSessions(true) }
                }

                override fun onSessionEventsApplied(events: List<StreamSessionEvent>) {
                    applyP2SessionEvents(events)
                }
            }
            c.setEnabled(true)
            p2Coordinator = c
        }
    }

    private fun disposeP2(sendUnsubscribe: Boolean) {
        val c = synchronized(p2Lock) { p2Coordinator.also { p2Coordinator = null } } ?: return
        try { c.dispose(sendUnsubscribe) } catch (_: Exception) {}
    }

    private fun resetP2ForNewPairing() {
        disposeP2(sendUnsubscribe = false)
    }

    private fun rearmP2(deviceId: String) {
        disposeP2(sendUnsubscribe = false)
        if (p2Enabled) ensureP2Coordinator(deviceId)
    }

    private fun SessionView.toP2Summary(): StreamSessionSummary = StreamSessionSummary(
        sessionId = sessionId,
        updatedAt = updatedAt,
        title = title.takeIf { it.isNotEmpty() },
        running = running,
        agentAvailable = agentAvailable,
        archived = archived,
        workspaceId = workspaceId,
        workspaceTitle = workspaceTitle,
        workspacePath = workspacePath,
    )

    private fun p2SessionMatchesCurrentFilters(s: SessionView, st: AppUiState): Boolean {
        if (st.archiveMode == "none" || st.sessionsLegacy) return false
        if (st.archiveMode == "active" && s.archived) return false
        if (st.archiveMode == "archived" && !s.archived) return false
        if (st.sessionQuery.isNotEmpty() && !SessionListLogic.sessionTitleMatchesQuery(s.title, st.sessionQuery)) return false
        if (s.sessionId in st.unreadableIds) return false
        return SessionListLogic.filterSessionsByScope(listOf(s), st.scope).isNotEmpty()
    }

    /** 仅把状态机实际应用过的事件并入当前列表；本地置顶/未读/草稿等元数据不受影响。 */
    private fun applyP2SessionEvents(events: List<StreamSessionEvent>) {
        if (events.isEmpty()) return
        val st = _state.value
        if (st.archiveMode == "none" || st.sessionsLegacy) return
        var list = st.sessions
        var changed = false
        for (e in events) {
            if (e.type == "session.delete") {
                val next = list.filterNot { it.sessionId == e.sessionId }
                if (next.size != list.size) {
                    list = next
                    changed = true
                }
                continue
            }
            if (e.type != "session.upsert") continue
            val row = e.session ?: continue
            val title = row.title?.takeIf { it.isNotEmpty() }
                ?: if (row.sessionId.length > 8) row.sessionId.substring(0, 8) else row.sessionId
            val view = SessionView(
                sessionId = row.sessionId,
                title = title,
                updatedAt = row.updatedAt,
                running = row.running ?: false,
                agentAvailable = row.agentAvailable ?: true,
                archived = row.archived ?: false,
                workspaceId = row.workspaceId,
                workspaceTitle = row.workspaceTitle,
                workspacePath = row.workspacePath,
            )
            val idx = list.indexOfFirst { it.sessionId == view.sessionId }
            if (!p2SessionMatchesCurrentFilters(view, st)) {
                if (idx >= 0) {
                    list = list.filterNot { it.sessionId == view.sessionId }
                    changed = true
                }
                continue
            }
            if (idx >= 0) {
                if (list[idx] != view) {
                    list = list.toMutableList().also { it[idx] = view }
                    changed = true
                }
            } else {
                list = list + view
                changed = true
            }
        }
        if (!changed) return
        val merged = list
        _state.update { it.copy(sessions = merged) }
        queueItemSyncForChangedSessions(merged)
        updateUnreadState()
        flushItemSyncQueue()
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
