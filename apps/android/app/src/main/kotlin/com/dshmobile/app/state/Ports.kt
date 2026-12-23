package com.dshmobile.app.state

import com.dshmobile.app.clipboard.ClipboardPort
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
    suspend fun setTtsReadMode(value: String)
    suspend fun setDiagnosticLogging(value: Boolean)
    suspend fun setDemoMode(value: Boolean)
    /** 锁定竖屏开关（默认开；持久化键 portraitLockEnabled）。 */
    suspend fun setPortraitLockEnabled(value: Boolean)
    /** 快速配对（自动确认 SAS）开关；默认 false（持久化键 fastPairingAutoConfirm）。 */
    suspend fun setFastPairingAutoConfirm(value: Boolean)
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
    suspend fun clearLocalData()
    suspend fun loadHidden(): List<HiddenSessionMeta>
    suspend fun hideSession(sessionId: String, title: String): List<HiddenSessionMeta>
    suspend fun restoreHidden(sessionId: String): List<HiddenSessionMeta>
    suspend fun restoreAllHidden(): List<HiddenSessionMeta>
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
    fun listSessions(cursor: String?, archived: String?, query: String?, workspaceScope: String?): CompletableFuture<JsonObject>
    fun archiveSession(sessionId: String, archived: Boolean): CompletableFuture<JsonObject>
    fun createSession(requestId: String): CompletableFuture<JsonObject>
    fun history(sessionId: String, beforeSeq: Long?, limit: Int?): CompletableFuture<JsonObject>
    fun prompt(sessionId: String, requestId: String, content: JsonArray): CompletableFuture<JsonObject>
    fun awaitSession(sessionId: String, afterSeq: Long?, timeoutMs: Long): CompletableFuture<JsonObject>
    fun transcribe(base64Wav: String, durationMs: Long): CompletableFuture<JsonObject>
    fun getAttachment(sessionId: String, attachmentRef: String, maxBytes: Int?): CompletableFuture<JsonObject>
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
}

/** 新消息提示音端口（生产 = sound/NotificationSound；JVM 测试 = 记录调用的假实现）。 */
fun interface SoundPort {
    fun playNewMessageSound()
}

/** 供 AppController 使用的剪贴板 + 配对页模型构造。 */
fun interface ClipboardProvider {
    fun clipboard(): ClipboardPort
}
