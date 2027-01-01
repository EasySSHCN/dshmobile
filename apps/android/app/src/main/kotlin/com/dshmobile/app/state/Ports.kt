package com.dshmobile.app.state

import com.dshmobile.app.clipboard.ClipboardPort
import com.dshmobile.app.model.SessionDraft
import com.dshmobile.app.net.SessionEventsTransport
import com.dshmobile.app.model.PinSyncMeta
import com.dshmobile.app.model.SessionOrderState
import com.dshmobile.app.settings.AppSettings
import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.pairing.DeviceIdentity
import com.dshmobile.core.pairing.PairedDeviceRecord
import com.dshmobile.core.settings.HiddenSessionMeta
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.ExecutionException

/** 设置/隐藏会话持久化端口（生产 = SettingsStore + HiddenSessionsRepository；JVM 测试 = 内存替身）。 */
interface SettingsPort {
    suspend fun snapshot(): AppSettings
    suspend fun setShowActiveSessions(value: Boolean)
    suspend fun setShowArchivedSessions(value: Boolean)
    suspend fun setWorkspaceScope(value: String)
    suspend fun setVoiceMode(value: String)
    /** 语音发送方式（hold 按住说话 / tap 按一下说话；默认 hold；持久化键 voice_send_mode）。 */
    suspend fun setVoiceSendMode(value: String)
    suspend fun setTtsReadMode(value: String)
    suspend fun setDiagnosticLogging(value: Boolean)
    suspend fun setDemoMode(value: Boolean)
    /** 锁定竖屏开关（默认开；持久化键 portraitLockEnabled）。 */
    suspend fun setPortraitLockEnabled(value: Boolean)
    /** 快速配对（自动确认 SAS）开关；默认 false（持久化键 fastPairingAutoConfirm）。 */
    suspend fun setFastPairingAutoConfirm(value: Boolean)
    /** LAN 直连总开关（默认开；键 lanDirectEnabled；仅显式 false 关闭）。 */
    suspend fun setLanDirectEnabled(value: Boolean) {}
    /** 跨网直连开关（默认开；键 srflxEnabled；M2 使用）。 */
    suspend fun setSrflxEnabled(value: Boolean) {}
    /** 0.3.3 会话列表 diff 局部刷新回滚开关（默认 false；键 sessionListDiffEnabled）。 */
    suspend fun setSessionListDiffEnabled(value: Boolean) {}
    /** P2 session-event switch (default false; key p2_session_events_enabled; not exposed in UI). */
    suspend fun setP2SessionEventsEnabled(value: Boolean) {}
    /** 0.4.0 首启隐私政策同意标记（默认 false；同意后写 true，再次启动不再弹窗）。 */
    suspend fun setPrivacyPolicyAccepted(value: Boolean) {}
    suspend fun setKeepaliveMode(value: String)
    suspend fun setKeepaliveServiceConsent(value: Boolean)
    suspend fun setKeepaliveFirstDisconnectAt(ms: Long)
    /** 新消息提示音开关（默认开；持久化键 newMessageSoundEnabled）。 */
    suspend fun setNewMessageSoundEnabled(value: Boolean)
    /** 会话已读位点 JSON（仅 {sessionId,lastReadSeq}；新键 readPositions）。 */
    suspend fun setReadPositionsJson(raw: String)
    /** 会话最新 seq 位点 JSON（仅 {sessionId,lastSeq}；新键 seqCursors）。 */
    suspend fun setSeqCursorsJson(raw: String)
    /** 匿名使用统计开关（opt-in 默认关）；开启时同时写入去抖基线（nowMs/version）。 */
    suspend fun setStatsEnabled(value: Boolean, nowMs: Long, version: String)
    /** 统计/反馈 API 基地址（归一化非法值回退默认 https://dshplug.cn）。 */
    suspend fun setStatsApiBaseUrl(raw: String)
    /** 重置匿名统计标识：生成新合法 anonId、清空去抖基线；统计开关保持不变。返回新标识。 */
    suspend fun resetAnonId(): String
    suspend fun clearLocalData()
    suspend fun loadHidden(): List<HiddenSessionMeta>
    suspend fun hideSession(sessionId: String, title: String): List<HiddenSessionMeta>
    suspend fun restoreHidden(sessionId: String): List<HiddenSessionMeta>
    suspend fun restoreAllHidden(): List<HiddenSessionMeta>
    /** 会话列表排序/置顶记录（DataStore 键 session_pin_order_v1；加载容错 → 空态）。 */
    suspend fun loadSessionOrder(): SessionOrderState
    /** P0 新会话草稿原始 JSON（独立键 new_session_draft_v1；加载容错 → 空串）。 */
    suspend fun loadNewSessionDraftRaw(): String = ""
    suspend fun saveNewSessionDraftRaw(raw: String) {}
    /** 持久化会话列表排序/置顶记录（JSON v1）。 */
    suspend fun saveSessionOrder(state: SessionOrderState)
    /** 置顶联动同步元数据（DataStore 键 session_pin_sync_v1；加载容错 → 空态）。 */
    suspend fun loadPinSyncMeta(): PinSyncMeta
    /** 持久化置顶联动同步元数据（JSON v1）。 */
    suspend fun savePinSyncMeta(meta: PinSyncMeta)
    /** 会话输入框草稿（DataStore 键 session_drafts_v1；加载容错 → 空列表）。 */
    suspend fun loadSessionDrafts(): List<SessionDraft>
    /** 持久化会话输入框草稿（JSON v1；≤500 会话 / 单条 256KiB / 总 ≤2MiB）。 */
    suspend fun saveSessionDrafts(drafts: List<SessionDraft>)
}

/** 安全存储端口（生产 = SecureStore；JVM 测试 = 内存替身）。 */
interface SecurePort {
    fun loadOrCreateDeviceIdentity(deviceName: String): DeviceIdentity
    fun loadDeviceIdentity(): DeviceIdentity?
    fun loadPairedRecord(): PairedDeviceRecord?
    fun savePairedRecord(record: PairedDeviceRecord)
    fun erasePairingOnly()
    fun eraseAll()
    fun rotateDeviceIdentity(deviceName: String): DeviceIdentity
}

interface DevicePortCallbacks {
    fun onConnection(state: String, detail: String)
    fun onError(code: String, message: String)
    /** 传输维度（M1）：direct-lan / direct-remote / relay；established 仅直连已认证且通道存活。 */
    fun onTransport(state: String, established: Boolean) {}
    /**
     * 脱敏诊断事件（M3）：event/result 为固定短词、bytes 为字节数/计数，不含 token/正文/证书/地址；
     * AppController 仅在 diagnosticLogging 开启时写入 DiagSink（默认空实现，不破坏既有替身）。
     */
    fun onDiag(event: String, result: String, bytes: Int) {}
    /** Decrypted P2 session-event inner (never enters the legacy pending request table). */
    fun onSessionInner(inner: JsonObject) {}
}

/** 设备业务端口（生产 = DeviceClient 适配器；JVM 测试 = 假实现）。 */
interface DevicePort {
    fun isReady(): Boolean
    fun connect(record: PairedDeviceRecord, identityProvider: () -> DeviceIdentity, callbacks: DevicePortCallbacks)
    fun disconnect()
    /** 0.3.0 保活二期档位注入（默认空实现，不破坏既有替身）。 */
    fun setKeepaliveMode(mode: String) {}
    /** 前台回到 App：重置档位窗口计时。 */
    fun resetKeepaliveWindow() {}
    /** LAN 直连总开关（默认开；默认空实现不破坏既有替身）。 */
    fun setLanDirectEnabled(value: Boolean) {}
    /** 跨网直连开关（默认开；M2 使用）。 */
    fun setSrflxEnabled(value: Boolean) {}
    fun listSessions(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject>
    /**
     * session.list with the optional event-cursor opt-in (only when the P2 switch is on).
     * Default delegates to the legacy call so existing test doubles are unchanged.
     */
    fun listSessionsWithEventCursor(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject> =
        listSessions(cursor, archived, query, workspaceScope)
    /**
     * 0.4.4 列表「最后活动」opt-in（默认委托旧调用，既有测试替身零破坏）：
     * 新网关在行上追加 lastMessageAt；旧网关 invalid_argument 由 AppController 单次降级。
     */
    fun listSessionsWithLastMessage(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject> =
        listSessions(cursor, archived, query, workspaceScope)
    /** P2 eventCursor + lastMessageAt 组合变体（默认委托，保持替身兼容）。 */
    fun listSessionsWithEventCursorAndLastMessage(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject> =
        listSessionsWithEventCursor(cursor, archived, query, workspaceScope)
    /** Active P2 session-event transport, or null when the current connection is legacy-only. */
    fun sessionEventsTransport(): SessionEventsTransport? = null
    /** P2 session-event switch (default false); read only when a new reconnect connection is created. */
    fun setP2SessionEventsEnabled(value: Boolean) {}
    fun archiveSession(sessionId: String, archived: Boolean): CompletableFuture<JsonObject>
    fun pinSession(sessionId: String): CompletableFuture<JsonObject>
    fun unpinSession(sessionId: String): CompletableFuture<JsonObject>
    fun pinSet(): CompletableFuture<JsonObject>
    /** 非 Host 模式的置顶能力探测：sentinel query 的 session.list；true=新网关有能力。 */
    fun probePinSupport(): CompletableFuture<Boolean>
    fun createSession(requestId: String): CompletableFuture<JsonObject>
    fun history(sessionId: String, beforeSeq: Long?, limit: Int?): CompletableFuture<JsonObject>
    fun prompt(sessionId: String, requestId: String, content: JsonArray): CompletableFuture<JsonObject>
    fun awaitSession(sessionId: String, afterSeq: Long?, timeoutMs: Long): CompletableFuture<JsonObject>
    fun transcribe(base64Wav: String, durationMs: Long): CompletableFuture<JsonObject>
    fun getAttachment(sessionId: String, attachmentRef: String, maxBytes: Int?): CompletableFuture<JsonObject>
    /** session.attachments.list：图片引用元数据；旧网关不支持时调用方静默降级。 */
    fun listSessionImages(sessionId: String): CompletableFuture<JsonObject>
    fun textContent(text: String): JsonArray
}

data class TtsUiStatus(
    val initialized: Boolean = false,
    val available: Boolean = false,
    val speaking: Boolean = false,
    val error: String = "",
)

/** 系统 TTS 端口（生产 = TtsService 适配器）。 */
interface TtsPort {
    fun init(onReady: (Boolean) -> Unit)
    fun speak(text: String): Boolean
    fun stop()
    fun status(): TtsUiStatus
    fun setListener(listener: (TtsUiStatus) -> Unit)
}

/** 可取消的延时任务（设备首连延迟/认证重试定时器）。 */
fun interface ConnectTask {
    fun cancel()
}

/**
 * 设备连接定时器端口（生产 = 守护单线程 ScheduledExecutorService；JVM 测试 = 手动推进的虚拟时钟）。
 * 配对后 800ms 延迟与 500/1500ms 重试退避都经此调度，便于确定性单测。
 */
interface ConnectTimer {
    fun schedule(delayMs: Long, action: () -> Unit): ConnectTask
}

/** 配对控制器端口（生产 = PairingController；JVM 测试可走 FakeTransport 的真实 PairingController）。 */
interface PairingHandle {
    fun confirmSas()
    fun cancel()
    fun sas(): String
    fun deadlineMs(): Long
}

/** 配对会话工厂/回调（AppController 仅依赖此端口，不直接依赖 Android）。 */
interface PairingPort {
    interface Callbacks {
        fun onStatus(status: String, detail: String)
        fun onSas(sas: String)
        fun onPaired(record: PairedDeviceRecord)
        fun onFailure(message: String)
        fun onTimeout()
        /** gateway 0.2.5 下发 pair.confirm_policy(order=any)：顺序无关契约可用（DSMP1-03）。 */
        fun onOrderAgnosticPolicy()
    }
    /**
     * 启动配对。实现可把 CPU/IO/Keystore/密码学/网络准备放到后台工作线程执行并立即返回异步句柄；
     * [identityProvider]（生产 = Keystore 解包/创建设备身份）必须在实现的工作线程调用，不得在主线程同步解包。
     * 回调语义与帧顺序保持不变。
     */
    fun start(
        raw: String,
        kind: String,
        code: String,
        identityProvider: () -> DeviceIdentity,
        callbacks: Callbacks,
        /** 0.4.2：手机权威快速配对标志（FastPairingAutoConfirm 设置开启 → 握手帧携带 fastPairing:true）。 */
        fastPairing: Boolean = false,
    ): PairingHandle
}

/** 错误码抽取（RemoteError / ProtocolException / 包装异常 → code）。 */
object ErrorCodes {
    fun of(t: Throwable?): String {
        var cur = t
        var guard = 0
        while (cur != null && guard < 8) {
            when (cur) {
                is com.dshmobile.app.net.RemoteError -> return cur.code
                is ProtocolException -> return cur.code
                is CompletionException, is ExecutionException -> cur = cur.cause
                else -> cur = null
            }
            guard++
        }
        return "internal"
    }

    /** 错误 message 抽取（RemoteError/包装异常 → message；用于 archived 等业务错误精确判定）。 */
    fun messageOf(t: Throwable?): String {
        var cur = t
        var guard = 0
        while (cur != null && guard < 8) {
            when (cur) {
                is com.dshmobile.app.net.RemoteError -> return cur.message ?: ""
                is ProtocolException -> return cur.message ?: ""
                is CompletionException, is ExecutionException -> cur = cur.cause
                else -> cur = null
            }
            guard++
        }
        return ""
    }
}

/** 新消息提示音端口（生产 = sound/NotificationSound；JVM 测试 = 记录调用的假实现）。 */
fun interface SoundPort {
    fun playNewMessageSound()
}

/** 供 AppController 使用的剪贴板 + 配对页模型构造。 */
fun interface ClipboardProvider {
    fun clipboard(): ClipboardPort
}
