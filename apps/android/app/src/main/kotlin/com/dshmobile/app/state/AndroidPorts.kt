package com.dshmobile.app.state

import com.dshmobile.app.model.PinSyncMeta
import com.dshmobile.app.model.SessionDraft
import com.dshmobile.app.model.SessionOrderState
import com.dshmobile.app.net.DeviceClient
import com.dshmobile.app.net.SessionEventsTransport
import com.dshmobile.app.pairing.PairingController
import com.dshmobile.app.security.SecureStore
import com.dshmobile.app.settings.HiddenSessionsRepository
import com.dshmobile.app.settings.SettingsStore
import com.dshmobile.app.tts.TtsService
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.pairing.DeviceIdentity
import com.dshmobile.core.pairing.PairedDeviceRecord
import com.dshmobile.core.pairing.PakeInvite
import com.dshmobile.core.pairing.PairingFinishResult
import com.dshmobile.core.pairing.QrCodec
import com.dshmobile.core.relay.RelayUrlPolicy
import com.dshmobile.core.settings.HiddenSessionMeta
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executor
import java.util.concurrent.Executors

/** 生产端口实现：SettingsStore + HiddenSessionsRepository（M1b 既有 API 零改动）。 */
class SettingsStorePort(private val store: SettingsStore, private val hidden: HiddenSessionsRepository) : SettingsPort {
    override suspend fun snapshot() = store.snapshot()
    override suspend fun setShowActiveSessions(value: Boolean) { store.setShowActiveSessions(value) }
    override suspend fun setShowArchivedSessions(value: Boolean) { store.setShowArchivedSessions(value) }
    override suspend fun setWorkspaceScope(value: String) { store.setWorkspaceScope(value) }
    override suspend fun setVoiceMode(value: String) { store.setVoiceMode(value) }
    override suspend fun setVoiceSendMode(value: String) { store.setVoiceSendMode(value) }
    override suspend fun setTtsReadMode(value: String) { store.setTtsReadMode(value) }
    override suspend fun setDiagnosticLogging(value: Boolean) { store.setDiagnosticLogging(value) }
    override suspend fun setDemoMode(value: Boolean) { store.setDemoMode(value) }
    override suspend fun setPortraitLockEnabled(value: Boolean) { store.setPortraitLockEnabled(value) }
    override suspend fun setFastPairingAutoConfirm(value: Boolean) { store.setFastPairingAutoConfirm(value) }
    override suspend fun setLanDirectEnabled(value: Boolean) { store.setLanDirectEnabled(value) }
    override suspend fun setSrflxEnabled(value: Boolean) { store.setSrflxEnabled(value) }
    override suspend fun setSessionListDiffEnabled(value: Boolean) { store.setSessionListDiffEnabled(value) }
    override suspend fun setP2SessionEventsEnabled(value: Boolean) { store.setP2SessionEventsEnabled(value) }
    override suspend fun setPrivacyPolicyAccepted(value: Boolean) { store.setPrivacyPolicyAccepted(value) }
    override suspend fun setKeepaliveMode(value: String) { store.setKeepaliveMode(value) }
    override suspend fun setKeepaliveServiceConsent(value: Boolean) { store.setKeepaliveServiceConsent(value) }
    override suspend fun setKeepaliveFirstDisconnectAt(ms: Long) { store.setKeepaliveFirstDisconnectAt(ms) }
    override suspend fun setNewMessageSoundEnabled(value: Boolean) { store.setNewMessageSoundEnabled(value) }
    override suspend fun setReadPositionsJson(raw: String) { store.setReadPositionsJson(raw) }
    override suspend fun setSeqCursorsJson(raw: String) { store.setSeqCursorsJson(raw) }
    override suspend fun setStatsEnabled(value: Boolean, nowMs: Long, version: String) { store.setStatsEnabled(value, nowMs, version) }
    override suspend fun setStatsApiBaseUrl(raw: String) { store.setStatsApiBaseUrl(raw) }
    override suspend fun resetAnonId(): String = store.resetAnonId()
    override suspend fun clearLocalData() { store.clearLocalData() }
    override suspend fun loadHidden(): List<HiddenSessionMeta> = hidden.load()
    override suspend fun hideSession(sessionId: String, title: String): List<HiddenSessionMeta> = hidden.hide(sessionId, title)
    override suspend fun restoreHidden(sessionId: String): List<HiddenSessionMeta> = hidden.restore(sessionId)
    override suspend fun restoreAllHidden(): List<HiddenSessionMeta> = hidden.restoreAll()
    override suspend fun loadSessionOrder(): SessionOrderState = store.loadSessionOrder()
    override suspend fun saveSessionOrder(state: SessionOrderState) { store.saveSessionOrder(state) }
    override suspend fun loadNewSessionDraftRaw(): String = store.loadNewSessionDraftRaw()
    override suspend fun saveNewSessionDraftRaw(raw: String) { store.saveNewSessionDraftRaw(raw) }
    override suspend fun loadPinSyncMeta(): PinSyncMeta = store.loadPinSyncMeta()
    override suspend fun savePinSyncMeta(meta: PinSyncMeta) { store.savePinSyncMeta(meta) }
    override suspend fun loadSessionDrafts(): List<SessionDraft> = store.loadSessionDrafts()
    override suspend fun saveSessionDrafts(drafts: List<SessionDraft>) { store.saveSessionDrafts(drafts) }
}

class SecureStorePort(private val store: SecureStore) : SecurePort {
    override fun loadOrCreateDeviceIdentity(deviceName: String): DeviceIdentity = store.loadOrCreateDeviceIdentity(deviceName)
    override fun loadDeviceIdentity(): DeviceIdentity? = store.loadDeviceIdentity()
    override fun loadPairedRecord(): PairedDeviceRecord? = store.loadPairedRecord()
    override fun savePairedRecord(record: PairedDeviceRecord) = store.savePairedRecord(record)
    override fun erasePairingOnly() = store.erasePairingOnly()
    override fun eraseAll() = store.eraseAll()
    override fun rotateDeviceIdentity(deviceName: String): DeviceIdentity = store.rotateDeviceIdentity(deviceName)
}

class DeviceClientPort(private val client: DeviceClient) : DevicePort {
    override fun isReady(): Boolean = client.isReady()
    override fun connect(record: PairedDeviceRecord, identityProvider: () -> DeviceIdentity, callbacks: DevicePortCallbacks) {
        client.connect(record, identityProvider, object : DeviceClient.Callbacks {
            override fun onConnection(state: String, detail: String) = callbacks.onConnection(state, detail)
            override fun onError(code: String, message: String) = callbacks.onError(code, message)
            override fun onTransport(state: String, established: Boolean) = callbacks.onTransport(state, established)
            override fun onDiag(event: String, result: String, bytes: Int) = callbacks.onDiag(event, result, bytes)
            override fun onSessionInner(inner: JsonObject) = callbacks.onSessionInner(inner)
        })
    }
    override fun disconnect() = client.disconnect()
    override fun setP2SessionEventsEnabled(value: Boolean) = client.setP2SessionEventsEnabled(value)
    override fun sessionEventsTransport(): SessionEventsTransport? =
        if (client.hasP2Channel()) client else null
    override fun listSessionsWithEventCursor(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject> =
        client.listSessions(cursor, archived, query, workspaceScope, eventCursor = true)
    override fun listSessionsWithLastMessage(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject> =
        client.listSessions(cursor, archived, query, workspaceScope, lastMessageAt = true)
    override fun listSessionsWithEventCursorAndLastMessage(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject> =
        client.listSessions(cursor, archived, query, workspaceScope, eventCursor = true, lastMessageAt = true)
    override fun setKeepaliveMode(mode: String) = client.setKeepaliveMode(mode)
    override fun resetKeepaliveWindow() = client.resetKeepaliveWindow()
    override fun setLanDirectEnabled(value: Boolean) = client.setLanDirectEnabled(value)
    override fun setSrflxEnabled(value: Boolean) = client.setSrflxEnabled(value)
    override fun listSessions(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject> =
        client.listSessions(cursor, archived, query, workspaceScope)
    override fun archiveSession(sessionId: String, archived: Boolean): CompletableFuture<JsonObject> = client.archiveSession(sessionId, archived)
    override fun pinSession(sessionId: String): CompletableFuture<JsonObject> = client.pinSession(sessionId)
    override fun unpinSession(sessionId: String): CompletableFuture<JsonObject> = client.unpinSession(sessionId)
    override fun pinSet(): CompletableFuture<JsonObject> = client.pinSet()
    override fun probePinSupport(): CompletableFuture<Boolean> = client.probePinSupport()
    override fun createSession(requestId: String): CompletableFuture<JsonObject> = client.createSession(requestId)
    override fun history(sessionId: String, beforeSeq: Long?, limit: Int?): CompletableFuture<JsonObject> = client.history(sessionId, beforeSeq, limit)
    override fun prompt(sessionId: String, requestId: String, content: JsonArray): CompletableFuture<JsonObject> = client.prompt(sessionId, requestId, content)
    override fun awaitSession(sessionId: String, afterSeq: Long?, timeoutMs: Long): CompletableFuture<JsonObject> = client.awaitSession(sessionId, afterSeq, timeoutMs)
    override fun transcribe(base64Wav: String, durationMs: Long): CompletableFuture<JsonObject> = client.transcribe(base64Wav, durationMs)
    override fun getAttachment(sessionId: String, attachmentRef: String, maxBytes: Int?): CompletableFuture<JsonObject> = client.getAttachment(sessionId, attachmentRef, maxBytes)
    override fun listSessionImages(sessionId: String): CompletableFuture<JsonObject> = client.listSessionImages(sessionId)
    override fun textContent(text: String): JsonArray = client.textContent(text)
}

class TtsServicePort(private val service: TtsService) : TtsPort {
    @Volatile
    private var listener: ((TtsUiStatus) -> Unit)? = null
    private val serviceListener = object : TtsService.Listener {
        override fun onStatus(status: TtsService.Status) { listener?.invoke(toUi(status)) }
    }

    private fun toUi(s: TtsService.Status): TtsUiStatus = TtsUiStatus(s.initialized, s.available, s.speaking, s.error)

    override fun init(onReady: (Boolean) -> Unit) {
        service.setListener(serviceListener)
        service.init(onReady)
    }
    override fun speak(text: String): Boolean = service.speak(text)
    override fun stop() = service.stop()
    override fun status(): TtsUiStatus = toUi(service.getStatus())
    override fun setListener(listener: (TtsUiStatus) -> Unit) { this.listener = listener }
}

/**
 * 异步配对句柄：start() 立即返回；控制器在工作线程创建后 attach。
 * cancel() 可发生在控制器创建前（置取消标记，工作线程中止且不联网）或之后（委托 controller.cancel()，幂等）。
 */
private class PendingPairingHandle : PairingHandle {
    private var controller: PairingController? = null
    private var cancelled: Boolean = false

    @Synchronized
    fun attach(c: PairingController) { controller = c }

    @Synchronized
    fun isCancelled(): Boolean = cancelled

    override fun confirmSas() { synchronized(this) { controller }?.confirmSas() }

    override fun cancel() {
        val c = synchronized(this) {
            cancelled = true
            controller
        }
        try { c?.cancel() } catch (_: Exception) {}
    }

    override fun sas(): String = synchronized(this) { controller }?.getSas() ?: ""
    override fun deadlineMs(): Long = synchronized(this) { controller }?.deadlineMs() ?: 0L
}

/**
 * 生产配对端口：配对启动的 CPU/IO/Keystore/密码学/网络准备全部在专用后台单线程执行，
 * 避免在 Compose 点击/8 位口令输入回调（主线程）同步执行 Keystore 解包、v2 PAKE scrypt（N=16384,r=8）
 * 与 P-256 标量乘、v1 X25519 device_hello、OkHttpClient 构造，导致输入事件 >5s 超时（CH-A 配对 ANR）。
 * 帧顺序与回调语义不变：v2 仍先 pake_confirm 发送完成再提交 synthetic v1 device_hello；
 * 回调允许从后台线程到达（AppController 用线程安全 StateFlow + 配对代次守卫更新状态，Compose 在主线程收集）。
 */
class PairingControllerPort(
    private val factory: () -> PairingController,
    /** relay URL 策略：默认 STRICT（仅 wss://）；debug-only 本地传输由 AppViewModel 传入 DEBUG_LOCALHOST_WS。 */
    private val relayPolicy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    /** 配对启动工作线程：默认专用守护单线程；测试注入排队执行器验证 start() 不再同步做重活。 */
    private val executor: Executor = defaultPairingExecutor(),
) : PairingPort {
    override fun start(
        raw: String,
        kind: String,
        code: String,
        identityProvider: () -> DeviceIdentity,
        callbacks: PairingPort.Callbacks,
        fastPairing: Boolean,
    ): PairingHandle {
        val handle = PendingPairingHandle()
        val task = Runnable {
            if (handle.isCancelled()) return@Runnable
            val identity = try {
                identityProvider()
            } catch (e: Exception) {
                callbacks.onStatus("failed", "")
                callbacks.onFailure("本机安全存储不可用，请重新配对")
                return@Runnable
            }
            if (handle.isCancelled()) return@Runnable
            var controller: PairingController? = null
            try {
                val created = factory()
                controller = created
                handle.attach(created)
                if (handle.isCancelled()) {
                    created.cancel()
                    return@Runnable
                }
                val cbs = object : PairingController.Callbacks {
                    override fun onStatus(status: String, detail: String) = callbacks.onStatus(status, detail)
                    override fun onSas(sas: String) = callbacks.onSas(sas)
                    override fun onPaired(result: PairingFinishResult) = callbacks.onPaired(result.record)
                    override fun onFailure(message: String) = callbacks.onFailure(message)
                    override fun onTimeout() = callbacks.onTimeout()
                    override fun onOrderAgnosticPolicy() = callbacks.onOrderAgnosticPolicy()
                }
                when (kind) {
                    "v2" -> created.startV2(PakeInvite.parse(raw.trim(), policy = relayPolicy), code, identity, cbs, fastPairing)
                    else -> created.startV1(QrCodec.parseQrJson(raw.trim(), relayPolicy), identity, cbs, fastPairing)
                }
            } catch (e: Exception) {
                try { controller?.cancel() } catch (_: Exception) {}
                callbacks.onStatus("failed", "")
                callbacks.onFailure("配对失败，请重试")
            }
        }
        try {
            executor.execute(task)
        } catch (e: Exception) {
            callbacks.onStatus("failed", "")
            callbacks.onFailure("配对失败，请重试")
        }
        return handle
    }

    companion object {
        fun defaultPairingExecutor(): Executor = Executors.newSingleThreadExecutor { r ->
            Thread(r, "dsh-pair-start").apply { isDaemon = true }
        }
    }
}
