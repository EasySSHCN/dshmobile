package com.dshmobile.app.net

import com.dshmobile.app.model.MessageListLogic
import com.dshmobile.core.ProtocolException
import com.dshmobile.core.common.UserMessages
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import com.dshmobile.core.p2channel.BusinessChannel
import com.dshmobile.core.p2channel.DecodedInner
import com.dshmobile.core.p2channel.LegacyBusinessChannel
import com.dshmobile.core.p2channel.P2SessionChannel
import com.dshmobile.core.pairing.DeviceIdentity
import com.dshmobile.core.pairing.PairedDeviceRecord
import com.dshmobile.core.pairing.ReconnectDevice
import com.dshmobile.core.protocol.SessionChannel
import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.relay.PendingReplay
import com.dshmobile.core.relay.PendingReplayItem
import com.dshmobile.core.relay.RelayLogic
import java.security.SecureRandom
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/**
 * 显式 gateway 会话失效码白名单（0.4.3 重放帧断连循环修复）：
 * gateway_restarted/session_absent/rekey_required 之外加入 seq_replayed（重放守卫拒绝）与
 * kid_mismatch（密钥代际不匹配）——语义与既有三码一致：清 channel/会话状态 + 强制重握手
 * （双方序号视角归零），消除「重放帧→断开→重连→旧帧再发→再重放」自持循环。
 */
internal fun isSessionInvalidationCode(code: String): Boolean =
    code == "gateway_restarted" ||
        code == "session_absent" ||
        code == "rekey_required" ||
        code == "seq_replayed" ||
        code == "kid_mismatch"

/** 网关内层 res(error) 映射（code/message/retryable/retryAfterMs，与 Harmony AppError 对应）。 */
class RemoteError(
    val code: String,
    message: String,
    val retryable: Boolean = false,
    val retryAfterMs: Long = 0,
) : Exception(message)

/**
 * 设备业务通道客户端（E2E 基础设施/API 层；不做 UI）：对齐 Harmony E2EClient + SessionService 的传输部分。
 *
 *  1. RelayClient 连 /v1/ws/device → device.hello → device.welcome（relay 认证）
 *  2. onAuthenticated → 发 `ctrl device_connected` → 网关回 `hs host_hello` →
 *     ReconnectDevice 派生密钥/deviceProof → 回 `hs device_hello` → 网关回 `hs finish` →
 *     SessionChannel 就绪（ready=true；仅此之后 request() 可用）
 *  3. request(method, params)：内层 req {v:1,id,kind:"req",method,params,ts} → 规范 JSON →
 *     SessionChannel.encryptInner(to="d:<deviceId>") → relay.sendRaw；按 id 等待 res（超时/断线 reject）
 *  4. 断线/重连：channel 丢弃、在途请求 reject(peer_offline)；重新认证成功后重新握手（新临时密钥）
 *  5. 便捷 API：session.list（0.2.1：cursor/archived/query/workspaceScope 显式下发）、session.archive、
 *     session.create、session.history、session.prompt、session.await、voice.transcribe、attachments.get
 *
 * 安全：不打印 token/正文/密钥；AAD/seq/kid/recipient 由 core SessionChannel 校验，重放拒绝且不推进 seq。
 * 注意：这是基础设施接口，隔离网关/relay 实测属 M3（未验）；本层不做乐观 UI/离线队列/自动重发。
 */
class DeviceClient(
    private val relay: RelayClient,
    private val scheduler: ScheduledExecutorService = defaultScheduler(),
    private val random: SecureRandom = SecureRandom(),
    private val now: () -> Long = { System.currentTimeMillis() },
    /** LAN 直连管理器（M1，2026-12-25）；null = relay-only（既有测试零回归）。 */
    private val lan: LanTransportManager? = null,
) : SessionEventsTransport {
    interface Callbacks {
        /** state: open / handshaking / authenticated(e2e ready) / reconnecting / disconnected / offline / error */
        fun onConnection(state: String, detail: String) {}
        fun onError(code: String, message: String) {}
        fun onDiag(event: String, result: String, bytes: Int) {}

        /** 传输维度（M1）：state = direct-lan / direct-remote / relay；established 仅直连认证完成且通道存活为 true。 */
        fun onTransport(state: String, established: Boolean) {}

        /** Decrypted P2 session-event inner (never enters the legacy pending request table). */
        fun onSessionInner(inner: JsonObject) {}
    }

    /**
     * 密封帧发送状态（只在 synchronized(Pending) 内迁移）：
     *  - NEW：尚未尝试交给传输（唯一允许发送的状态）；
     *  - FAILED：尝试失败，从未交给传输；请求侧在锁内终态收口（收口前禁止重放再发送，避免已交付却判失败）；
     *  - SENT：已成功交给传输，绝不重发；
     *  - ABANDONED：请求侧已失败收口/移出 pending，任何迟到重放都不得发送。
     */
    private enum class SendState { NEW, FAILED, SENT, ABANDONED }

    private enum class SendOutcome { SENT_BY_ME, ALREADY_SENT, FAILED }

    private class Pending(
        val id: String,
        val method: String,
        val future: CompletableFuture<JsonObject>,
        val orderSeq: Long,
        val wire: String,
        val sealed: Boolean,
        /** null=从未尝试；false=尝试失败（未交给传输）；true=已成功交给传输（策略 A 不再自动重放）。 */
        @Volatile var lastSendResult: Boolean? = null,
        var timer: ScheduledFuture<*>? = null,
    ) {
        /** 由构造时的 lastSendResult 推导初始状态（保持反射构造签名兼容）。 */
        @Volatile
        var sendState: SendState = when (lastSendResult) {
            true -> SendState.SENT
            false -> SendState.FAILED
            null -> SendState.NEW
        }
    }

    private val pending = ConcurrentHashMap<String, Pending>()
    private val pendingOrder = AtomicLong(0L)

    @Volatile
    private var lanDirectEstablished: Boolean = false

    @Volatile
    private var lanTransport: String = LanTransportLogic.STATE_RELAY

    @Volatile
    private var lanDirectEnabled: Boolean = true

    @Volatile
    private var srflxEnabled: Boolean = true

    /**
     * 0.4.4 消息来源标记：session.history includeSource 旧网关降级标志。
     * 首次 invalid_argument（旧网关白名单拒收该参数）即置位——本 APP 运行期不再发送该参
     * （单次降级，沿用 workspaceScope legacySessionList 先例）；置位后响应无 source，
     * UI 由 source 缺省驱动不显示来源图标。判定函数见 MessageListLogic.shouldFallbackHistorySource。
     */
    @Volatile
    private var historyIncludeSourceDisabled: Boolean = false

    @Volatile
    private var record: PairedDeviceRecord? = null
    private var identityProvider: (() -> DeviceIdentity)? = null
    private var callbacks: Callbacks = object : Callbacks {}

    @Volatile
    private var channel: BusinessChannel? = null

    /** Non-null only for a connection created as a P2 dual-codec connection; never shared with another channel. */
    @Volatile
    private var p2Channel: P2SessionChannel? = null

    /** Local P2 session-event switch (default off); read only when a new reconnect connection is created. */
    @Volatile
    private var p2SessionEventsEnabled: Boolean = false
    private var reconnect: ReconnectDevice? = null
    private var handshakeInFlight: Boolean = false

    @Volatile
    private var ready: Boolean = false

    override fun isReady(): Boolean = ready

    /** Runtime switch: affects only the next reconnect connection; the current connection stays as created. */
    fun setP2SessionEventsEnabled(value: Boolean) {
        p2SessionEventsEnabled = value
    }

    /** True when the active connection was created as a P2 dual-codec connection. */
    fun hasP2Channel(): Boolean = p2Channel != null

    override fun sealSessionInner(inner: JsonObject): JsonObject? {
        val rec = record ?: return null
        val ch = p2Channel ?: return null
        if (!ready) return null
        val sealed = try {
            ch.encryptP2(inner, "d:" + rec.deviceId)
        } catch (_: ProtocolException) {
            null
        } ?: return null
        return sealed.envelope.toJsonObject()
    }

    override fun sendOuterFrame(frame: JsonObject): Boolean {
        if (!ready) return false
        return try {
            sendRawActive(MiniJson.stringify(frame))
        } catch (_: Exception) {
            false
        }
    }

    /** LAN 直连开关（默认开；持久化由 AppController/SettingsStore 负责；这里负责运行态同步）。 */
    fun setLanDirectEnabled(value: Boolean) {
        val normalized = LanTransportLogic.normalizeLanDirectEnabled(value)
        lanDirectEnabled = normalized
        lan?.setLanDirectEnabled(normalized)
    }

    fun setSrflxEnabled(value: Boolean) {
        val normalized = LanTransportLogic.normalizeSrflxEnabled(value)
        srflxEnabled = normalized
        lan?.setSrflxEnabled(normalized)
    }

    /** 当前传输态（direct-lan / direct-remote / relay）与直连是否已认证建立。 */
    fun lanTransportState(): String = lanTransport
    fun isLanDirectEstablished(): Boolean = lanDirectEstablished

    /** 0.3.0 保活二期档位约束注入（透传 RelayClient；off 默认零回归）。 */
    fun setKeepaliveMode(mode: String) { relay.setKeepaliveMode(mode) }

    /** 前台回到 App：重置保活档位窗口计时。 */
    fun resetKeepaliveWindow() { relay.resetKeepaliveWindow() }

    /**
     * 建立设备 WSS 连接（DevicePort 3 参入口）；token 来自 SecureStore（Keystore 解包），本类不落盘、不日志。
     * C1-offline 修复（方案一 A）：仅当本端当前为 offline（与 AppController.connection=="offline"
     * 同源同刻）时视为用户点「重新连接」，向 RelayClient 传 manualReconnect=true 开 20s 手动重连窗口；
     * 启动首连（disconnected）/重连中（reconnecting）等均不视为手动。DevicePort.connect 签名不在本次
     * 批准改动面内，故在 DeviceClient 层按 relay 当前状态判定（等价于原方案 AppController 的 fromOffline）。
     */
    fun connect(record: PairedDeviceRecord, identityProvider: () -> DeviceIdentity, callbacks: Callbacks) {
        connect(record, identityProvider, callbacks, relay.getState() == "offline")
    }

    /** 建立设备 WSS 连接；[manualReconnect]=true 时开启手动重连窗口（仅 offline 入口使用）。 */
    fun connect(
        record: PairedDeviceRecord,
        identityProvider: () -> DeviceIdentity,
        callbacks: Callbacks,
        manualReconnect: Boolean,
    ) {
        this.record = record
        this.identityProvider = identityProvider
        this.callbacks = callbacks
        ready = false
        lanDirectEstablished = false
        lanTransport = LanTransportLogic.STATE_RELAY
        callbacks.onTransport(lanTransport, false)
        synchronized(this) {
            handshakeInFlight = false
            channel = null
            p2Channel = null
            reconnect = null
        }
        lan?.let { manager ->
            manager.configure(record.deviceId, record.relayToken, object : LanTransportManager.Callbacks {
                override fun onFrame(text: String) {
                    handleFrame(text)
                }

                override fun onDirectReady(state: String) {
                    handleDirectReady(state)
                }

                override fun onDirectLost() {
                    handleDirectLost()
                }

                override fun onDirectTerminal(code: Int, errorCode: String) {
                    handleDirectTerminal(code, errorCode)
                }

                override fun onTransportError(code: String, message: String, retryable: Boolean) {
                    // 选项 B：仅显式 gateway 会话失效码才强制复位/重握手（直连通道同样适用）；
                    // 其它直连错误只记诊断，不改 E2E。
                    if (isSessionInvalidationCode(code)) {
                        handleRelayError(code, message, retryable, 0L)
                    } else {
                        callbacks.onDiag("lan_direct", "error_$code", 0)
                    }
                }

                override fun onDiagnostic(event: String, result: String, bytes: Int) {
                    callbacks.onDiag(event, result, bytes)
                }
            })
            manager.setLanDirectEnabled(lanDirectEnabled)
            manager.setSrflxEnabled(srflxEnabled)
        }
        relay.connect(
            RelayLogic.deviceEndpointFromPairing(record.relayUrl),
            record.relayToken,
            record.deviceId,
            object : RelayClient.Callbacks {
                override fun onFrame(text: String) {
                    handleFrame(text)
                }

                override fun onState(state: String, detail: String) {
                    val directActive = lanDirectEstablished
                    val relayTerminal = state == "offline" && detail.startsWith("terminal")
                    val relayOfflineIdle = state == "offline" && detail == "offline_idle"
                    if (directActive && !relayTerminal) {
                        // 选项 B：直连活跃且 relay 非终态 → 普通 relay 抖动/重连只恢复 keepalive，
                        // 不 reset E2E、不 reject pending、不标记直连失效；仅显式 gateway 会话失效错误码才复位并重握手。
                        if (state == "disconnected" || state == "offline" || state == "error" || state == "reconnecting") {
                            callbacks.onDiag(
                                "relay_guard",
                                if (relayOfflineIdle) "offline_idle_while_direct" else "jitter_ignored_while_direct",
                                0,
                            )
                        }
                        return
                    }
                    if (relayTerminal) {
                        // relay 终态全局生效：停直连、清 E2E/在途请求（与 relay 终态同表）。
                        lan?.reset()
                        lanDirectEstablished = false
                        lanTransport = LanTransportLogic.STATE_RELAY
                        callbacks.onTransport(lanTransport, false)
                    }
                    if (state == "disconnected" || state == "offline" || state == "error" || state == "reconnecting") {
                        ready = false
                        synchronized(this@DeviceClient) {
                            handshakeInFlight = false
                            channel = null
                            p2Channel = null
                            reconnect = null
                        }
                        if (state == "disconnected" || state == "offline" || state == "error") {
                            rejectAll(ProtocolException("peer_offline"))
                        }
                    }
                    if (state == "open") {
                        ready = false
                        synchronized(this@DeviceClient) {
                            handshakeInFlight = false
                            channel = null
                            p2Channel = null
                            reconnect = null
                        }
                    }
                    if (state == "authenticated") {
                        // 中继层认证完成（device.welcome）但 E2E 握手未完成：对外仍显示“握手中/连接中”
                        if (!lanDirectEstablished) callbacks.onConnection("open", "relay authenticated")
                        return
                    }
                    callbacks.onConnection(state, detail)
                }

                override fun onAuthenticated() {
                    onRelayReauthenticated()
                }

                override fun onRelayError(code: String, message: String, retryable: Boolean, retryAfterMs: Long) {
                    handleRelayError(code, message, retryable, retryAfterMs)
                }

                override fun onDiag(event: String, result: String, bytes: Int) {
                    callbacks.onDiag("relay_$event", result, bytes)
                }
            },
            manualReconnect = manualReconnect,
        )
    }

    fun disconnect() {
        ready = false
        lanDirectEstablished = false
        lanTransport = LanTransportLogic.STATE_RELAY
        lan?.reset()
        synchronized(this) {
            handshakeInFlight = false
            channel = null
            p2Channel = null
            reconnect = null
        }
        relay.close()
        rejectAll(ProtocolException("peer_offline"))
        callbacks.onTransport(lanTransport, false)
        callbacks.onConnection("disconnected", "manual")
    }

    private fun reportError(code: String) {
        callbacks.onDiag("frame", code, 0)
        callbacks.onError(code, UserMessages.userMessageFor(code))
    }

    private fun handleRelayError(code: String, message: String, retryable: Boolean, retryAfterMs: Long) {
        // 选项 B：仅显式 gateway 会话失效码（白名单含 seq_replayed/kid_mismatch，0.4.3）才强制复位 E2E 并重握手；
        // 普通 relay 抖动/重连不触发（仅按策略恢复 relay keepalive）。
        if (isSessionInvalidationCode(code)) {
            handleSessionInvalidation(code)
        }
        // 中继错误帧没有内层 id：帧未送达/被拒绝 → 立即失败在途请求，避免干等超时
        if (code in setOf(
                "peer_offline", "unauthenticated", "forbidden", "rate_limited", "too_large",
                "invalid_argument", "not_found", "internal",
            )
        ) {
            rejectAll(RemoteError(code, message, retryable, retryAfterMs))
        }
        val rec = record
        if (!ready && handshakeInFlight && (code == "peer_offline" || code == "not_found")) {
            // 桥接/PC 暂离线时 ctrl device_connected 不会被送达：复位握手并稍后重试
            handshakeInFlight = false
            val attempt = Runnable {
                if (!ready && !handshakeInFlight && relay.isAuthenticated()) startHandshake()
            }
            scheduler.schedule(attempt, 5_000L, TimeUnit.MILLISECONDS)
        }
        if (rec != null) callbacks.onError(code, UserMessages.userMessageFor(code))
    }

    /**
     * 选项 B（项目组 裁定）：显式 gateway 会话失效码（白名单：gateway_restarted/session_absent/rekey_required
     * + 0.4.3 增补 seq_replayed/kid_mismatch）才强制复位 E2E 并重握手（relay 错误帧、直连通道错误帧、
     * 本地接收守卫抛出均可触发）；经当前传输重发 ctrl device_connected。
     */
    private fun handleSessionInvalidation(code: String) {
        synchronized(this) {
            ready = false
            channel = null
            p2Channel = null
            reconnect = null
            handshakeInFlight = false
        }
        callbacks.onDiag("handshake", "session_invalidated_$code", 0)
        val directReady = lanDirectEstablished && (lan?.isDirectEstablished() == true)
        if (relay.isAuthenticated() || directReady) startHandshake()
    }

    /**
     * relay 重认证回调（选项 B / 方案 B.5）：
     *  - E2E 已 ready → 跳过（普通 relay 抖动/重连不 reset E2E、不发新 hs；）；
     *  - 首连重握手正在进行（handshakeInFlight）→ 跳过（不因信令抖动重复发 hs；显式 gateway 错误码另行复位）；
     *  - 仅首连（!ready 且无握手在途）→ startHandshake（首连允许；显式复位后 relay 未认证时也在此补发）。
     */
    internal fun onRelayReauthenticated() {
        if (ready) {
            callbacks.onDiag("handshake", "relay_reauth_skip", 0)
            return
        }
        if (handshakeInFlight) {
            callbacks.onDiag("handshake", "relay_reauth_inflight_skip", 0)
            return
        }
        startHandshake()
    }

    /**
     * 中继 device.welcome 之后：发控制面帧 ctrl device_connected（无 to，deviceId 必须等于已认证设备）。
     * 中继把它转交桥接→网关，网关启动主机侧 ReconnectHost 并回 hs host_hello。
     */
    @Synchronized
    private fun startHandshake() {
        val rec = record ?: return
        if (handshakeInFlight) return
        handshakeInFlight = true
        ready = false
        channel = null
        p2Channel = null
        reconnect = null
        try {
            val wire = RelayLogic.buildControlFrame("device_connected", rec.deviceId)
            val ok = sendRawActive(wire)
            callbacks.onDiag("handshake", if (ok) "ctrl_sent" else "ctrl_send_failed", wire.length)
            if (!ok) {
                handshakeInFlight = false
                reportError("peer_offline")
            } else {
                callbacks.onConnection("handshaking", "e2e")
            }
        } catch (e: ProtocolException) {
            handshakeInFlight = false
            reportError(e.code)
        }
    }

    /** 处理中继下发的文本帧：t=hs（握手）或 t=e2e（外层信封）。 */
    private fun handleFrame(text: String) {
        try {
            val probe = RelayLogic.parseObjectOrNull(text) ?: throw ProtocolException("schema_invalid", "frame_json")
            val kind = (probe["t"] as? JsonString)?.value ?: ""
            if (kind == "lan") {
                // relay 转发的 t:"lan" 候选信令（仅 relay 通道；直连客户端已拒收 lan 帧）。
                lan?.onRelayFrame(text)
                return
            }
            if (kind == "hs") {
                val rec = record ?: throw ProtocolException("handshake_state", "not_paired")
                val step = (probe["step"] as? JsonString)?.value ?: ""
                if (step == "host_hello") {
                    val identity = identityProvider?.invoke() ?: throw ProtocolException("handshake_state", "no_identity")
                    val rd = ReconnectDevice(identity, rec, now = now)
                    synchronized(this) { reconnect = rd }
                    val reply = rd.onHostHello(text)
                    val ok = sendRawActive(reply.toJsonString())
                    callbacks.onDiag("handshake", if (ok) "device_hello_sent" else "device_hello_send_failed", 0)
                    if (!ok) throw ProtocolException("peer_offline", "hs device_hello send failed")
                } else if (step == "finish") {
                    val rd = synchronized(this) { reconnect } ?: throw ProtocolException("handshake_state", "no_reconnect")
                    val result = rd.onHostFinish(text)
                    // One connection = one channel. P2 dual-codec only for this new reconnect key connection;
                    // the legacy branch of the dual channel stays byte-identical to the old channel.
                    val active: BusinessChannel =
                        if (p2SessionEventsEnabled) P2SessionChannel(result.material)
                        else LegacyBusinessChannel(result.channel)
                    synchronized(this) {
                        channel = active
                        p2Channel = active as? P2SessionChannel
                        reconnect = null
                        handshakeInFlight = false
                        ready = true
                    }
                    callbacks.onDiag("handshake", "e2e_ready", 0)
                    callbacks.onConnection("authenticated", "e2e ready")
                } else {
                    throw ProtocolException("handshake_state", "unexpected hs step")
                }
                return
            }
            if (kind == "e2e") {
                val rec = record ?: throw ProtocolException("handshake_state", "not_paired")
                val ch = channel ?: return
                when (val decoded = ch.decryptWire(text, "d:" + rec.deviceId)) {
                    is DecodedInner.Legacy -> {
                        val inner = decoded.inner
                        if ((inner["kind"] as? JsonString)?.value == "res") {
                            resolvePending(inner)
                        }
                    }
                    // P2 inner never enters the legacy pending request table.
                    is DecodedInner.P2 -> callbacks.onSessionInner(decoded.inner)
                }
                return
            }
            // 其它中继控制帧忽略
        } catch (e: RemoteError) {
            // 0.4.3：本地接收守卫/解密抛出的会话失效码（seq_replayed/kid_mismatch 等）先走既有
            // 复位+强制重握手路径（清 channel → 新 hs），再报错弹文案；非白名单码行为不变。
            if (isSessionInvalidationCode(e.code)) handleSessionInvalidation(e.code)
            reportError(e.code)
        } catch (e: ProtocolException) {
            if (isSessionInvalidationCode(e.code)) handleSessionInvalidation(e.code)
            reportError(e.code)
        } catch (e: Exception) {
            reportError("internal")
        }
    }

    private fun resolvePending(res: JsonObject) {
        val id = (res["id"] as? JsonString)?.value ?: return
        val call = pending.remove(id) ?: return
        call.timer?.cancel(false)
        val ok = (res["ok"] as? JsonBoolean)?.value
        if (ok == true) {
            val result = res["result"] as? JsonObject
            if (result == null) {
                call.future.completeExceptionally(ProtocolException("schema_invalid", "result"))
            } else {
                call.future.complete(result)
            }
        } else {
            val err = res["error"] as? JsonObject
            val code = (err?.get("code") as? JsonString)?.value ?: "internal"
            val message = (err?.get("message") as? JsonString)?.value ?: "Internal error."
            val retryable = (err?.get("retryable") as? JsonBoolean)?.value ?: false
            val retryAfterMs = (err?.get("retryAfterMs") as? JsonNumber)?.raw?.toLongOrNull() ?: 0L
            call.future.completeExceptionally(RemoteError(code, message, retryable, retryAfterMs))
        }
    }

    private fun rejectAll(error: Exception) {
        val values = pending.values.toList()
        pending.clear()
        for (call in values) {
            call.timer?.cancel(false)
            call.future.completeExceptionally(error)
        }
    }

    private fun newInnerId(): String = B64Url.encode(ByteArray(16).also { random.nextBytes(it) })

    /** 发送内层 req 并按 id 等待 res（成功 → result JsonObject；失败 → RemoteError/ProtocolException）。 */
    fun request(method: String, params: JsonObject, timeoutMs: Long = 30_000L): CompletableFuture<JsonObject> {
        val rec = record
        val ch = channel
        if (!ready || rec == null || ch == null) {
            return CompletableFuture<JsonObject>().apply {
                completeExceptionally(ProtocolException("peer_offline"))
            }
        }
        val id = newInnerId()
        val req = jsonObject {
            put("v", 1)
            put("id", id)
            put("kind", "req")
            put("method", method)
            put("params", params)
            put("ts", now())
        }
        val sealed = try {
            ch.encryptLegacy(req, "d:" + rec.deviceId)
        } catch (e: ProtocolException) {
            return CompletableFuture<JsonObject>().apply { completeExceptionally(e) }
        }
        val future = CompletableFuture<JsonObject>()
        val call = Pending(
            id = id,
            method = method,
            future = future,
            orderSeq = pendingOrder.incrementAndGet(),
            wire = sealed.wire,
            sealed = true,
        )
        call.timer = scheduler.schedule({
            if (pending.remove(id, call)) {
                callbacks.onDiag("rpc", "timeout", 0)
                future.completeExceptionally(ProtocolException("timeout"))
            }
        }, timeoutMs, TimeUnit.MILLISECONDS)
        pending[id] = call
        // 初次发送与切换重放共用同一把 Pending 锁与状态机；已发送(含并发重放抢先发送)不重复发送。
        val outcome = sendPendingOnce(call)
        if (outcome == SendOutcome.FAILED) {
            // 失败收口必须在同一 Pending 锁内终态 CAS（FAILED→ABANDONED 并移出）。
            // 若并发重放已把它置为 SENT，则不失败、保留 pending 等待响应；ABANDONED 后任何迟到重放不得发送。
            if (abandonPendingIfUnsent(call)) {
                callbacks.onDiag("rpc", "send_failed", 0)
                future.completeExceptionally(ProtocolException("peer_offline"))
            }
        }
        future.whenComplete { _, err ->
            when {
                err == null -> callbacks.onDiag("rpc", "ok", 0)
                err is RemoteError -> callbacks.onDiag("rpc", "error", 0)
                err is ProtocolException -> callbacks.onDiag("rpc", err.code, 0)
                else -> callbacks.onDiag("rpc", "error", 0)
            }
        }
        return future
    }

    // ------------------------------------------------------------------ LAN 直连传输（M1）

    /**
     * 业务帧出口：直连就绪且状态 ∈ {direct-lan,direct-remote} 时先走直连；直连发送失败回退 relay
     * （记为“尝试发送”；是否成功交给传输由调用方写入 Pending.lastSendResult）。`lan` 帧不会到这里。
     */
    private fun sendRawActive(wire: String): Boolean {
        val directReady = lanDirectEstablished && (lan?.isDirectEstablished() == true)
        if (directReady) {
            val ok = try {
                lan?.sendRaw(wire) ?: false
            } catch (_: Exception) {
                false
            }
            if (ok) return true
            callbacks.onDiag("lan_send", "fallback_relay", 0)
        }
        return try {
            relay.sendRaw(wire)
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 策略 A 原子发送：同一 Pending 的“检查状态 + 交给传输 + 回写状态”全程持有 Pending 锁，
     * 初次 request 与切换重放不会并发双发同一密文/seq，也不会把已失败收口的帧再次交给传输：
     *  - future 已完成（acked）或 SENT → ALREADY_SENT（不发送）；
     *  - 仅 NEW（从未尝试交给传输）→ 本次唯一发送；成功 → SENT（以后绝不重发），失败 → FAILED；
     *  - FAILED / ABANDONED → 返回 FAILED 且**不发送**：请求侧对 FAILED 在锁内立即失败收口，
     *    重放不再重试 FAILED（避免“已交付却判失败/丢响应/重试重复”）。
     */
    private fun sendPendingOnce(call: Pending): SendOutcome {
        synchronized(call) {
            if (call.future.isDone) return SendOutcome.ALREADY_SENT
            when (call.sendState) {
                SendState.SENT -> return SendOutcome.ALREADY_SENT
                SendState.FAILED, SendState.ABANDONED -> return SendOutcome.FAILED
                SendState.NEW -> { /* 唯一允许发送的状态 */ }
            }
            val ok = try {
                sendRawActive(call.wire)
            } catch (_: Exception) {
                false
            }
            call.lastSendResult = ok
            call.sendState = if (ok) SendState.SENT else SendState.FAILED
            return if (ok) SendOutcome.SENT_BY_ME else SendOutcome.FAILED
        }
    }

    /**
     * 请求侧失败收口（同一 Pending 锁内终态 CAS）。返回 true 表示本次成功把未交付的 pending
     * 置为 ABANDONED、从 map 移除并应完成异常；返回 false 表示已 SENT/已 ack（不得再判失败）。
     * ABANDONED 后任何迟到重放（`sendPendingOnce`）都不会发送，保证请求结果与传输结果一致。
     */
    private fun abandonPendingIfUnsent(call: Pending): Boolean {
        synchronized(call) {
            if (call.future.isDone) return false
            if (call.sendState == SendState.SENT) return false
            call.sendState = SendState.ABANDONED
            call.timer?.cancel(false)
            pending.remove(call.id, call)
            return true
        }
    }

    /** 直连认证完成（device.welcome）：仅切换传输，不发新 hs；按策略 A 重放从未交给传输的密封帧。 */
    private fun handleDirectReady(state: String) {
        lanDirectEstablished = true
        lanTransport = state
        callbacks.onTransport(state, true)
        callbacks.onDiag("lan_transport", state, 0)
        replayPendingOnTransportSwitch()
    }

    /** 直连关闭/回退：立即标记直连未建立（UI 显示中继）；E2E/在途请求保持，业务改走 relay。 */
    private fun handleDirectLost() {
        lanDirectEstablished = false
        lanTransport = LanTransportLogic.STATE_RELAY
        callbacks.onTransport(lanTransport, false)
        callbacks.onDiag("lan_transport", "relay", 0)
        if (!relay.isAuthenticated()) {
            // 第三症状：relay 可能因 keepalive offline_idle 停止重连；直连丢失后必须恢复 relay 路径。
            callbacks.onDiag("relay_reconnect", "ensure_after_direct_lost", 0)
            relay.resetKeepaliveWindow()
            relay.ensureConnected()
        }
    }

    /** 直连终态：与 relay 同表，停 relay 自动重连并如实 offline（终态不得当网络抖动）。 */
    private fun handleDirectTerminal(code: Int, errorCode: String) {
        lanDirectEstablished = false
        lanTransport = LanTransportLogic.STATE_RELAY
        ready = false
        synchronized(this) {
            handshakeInFlight = false
            channel = null
            p2Channel = null
            reconnect = null
        }
        callbacks.onTransport(lanTransport, false)
        callbacks.onDiag("lan_terminal", "code_$code", 0)
        rejectAll(RemoteError(if (errorCode.isNotEmpty()) errorCode else "forbidden", "lan terminal", false, 0))
        // RelayClient.enterTerminal → onState("offline","terminal …") 统一清 channel/回调 offline。
        relay.enterTerminal(if (errorCode.isNotEmpty()) errorCode else "close_$code")
    }

    /**
     * 策略 A（项目组决策 2）+ 只重放从未成功交给任何传输、且仍为 NEW 的密封帧（按创建序）；
     * 已交给传输但未 ack 的帧不自动重放（gateway seq 严格递增/重复会 seq_replayed；记 skipped_inflight）；
     * 已 ack 不重发；FAILED/ABANDONED 不纳入重放（请求侧已/将立即失败收口，禁止再交付）。
     */
    private fun replayPendingOnTransportSwitch() {
        val items = pending.values.mapNotNull { call ->
            val lastSend: Boolean? = when (call.sendState) {
                SendState.NEW -> null
                SendState.SENT -> true
                // FAILED：请求侧将在同一 Pending 锁内失败收口；ABANDONED：已收口。两者都不重放。
                SendState.FAILED, SendState.ABANDONED -> return@mapNotNull null
            }
            PendingReplayItem(
                id = call.id,
                sealed = call.sealed,
                wire = call.wire,
                acked = call.future.isDone,
                orderSeq = call.orderSeq,
                lastSendResult = lastSend,
            )
        }
        val plan = PendingReplay.planOnTransportSwitch(items)
        var sent = 0
        for (planned in plan.ids) {
            val call = pending[planned.id] ?: continue
            // 与 request() 初次发送互斥（同一 Pending 锁）；只有真正由本次重放成功交给传输才计数。
            when (sendPendingOnce(call)) {
                SendOutcome.SENT_BY_ME -> sent++
                SendOutcome.ALREADY_SENT, SendOutcome.FAILED -> { /* 不重复发送；FAILED/ABANDONED 不再交付 */ }
            }
        }
        callbacks.onDiag("lan_replay", "sent=$sent skipped=${plan.skippedInFlight}", 0)
    }

    // ------------------------------------------------------------------ 0.2.1 协议方法便捷 API（只做请求构造/传输）

    /** session.list：cursor/archived(all|active|archived|none)/query(非空才发)/workspaceScope(all|phone|pc，含 all 显式发)。 */
    fun listSessions(
        cursor: String? = null,
        archived: String? = null,
        query: String? = null,
        workspaceScope: String? = null,
        timeoutMs: Long = 20_000L,
        /** Optional event-cursor opt-in (additive; never sent when the local P2 switch is off). */
        eventCursor: Boolean = false,
        /**
         * 0.4.4 列表「最后活动」opt-in：请求带 lastMessageAt 时新网关在行上追加
         * lastMessageAt（该会话最新消息时间）；缺省不发送（旧行形状逐字节不变）。
         * 旧网关 invalid_argument 降级由 AppController 持有（不重发该参），本方法只做参数构造。
         */
        lastMessageAt: Boolean = false,
    ): CompletableFuture<JsonObject> {
        val params = jsonObject {
            if (cursor != null) put("cursor", cursor)
            if (archived != null) put("archived", archived)
            if (!query.isNullOrEmpty()) put("query", query)
            if (workspaceScope != null) put("workspaceScope", workspaceScope)
            if (eventCursor) put("eventCursor", true)
            if (lastMessageAt) put("lastMessageAt", true)
        }
        return request("session.list", params, timeoutMs)
    }

    fun archiveSession(sessionId: String, archived: Boolean = true): CompletableFuture<JsonObject> =
        request("session.archive", jsonObject {
            put("sessionId", sessionId)
            put("archived", archived)
        }, 20_000L)

    /** session.pin：Host 权威置顶；返回完整 pinnedSessionIds（最近钉住最前）。 */
    fun pinSession(sessionId: String): CompletableFuture<JsonObject> =
        request("session.pin", jsonObject { put("sessionId", sessionId) }, 20_000L)

    /** session.unpin：Host 取消置顶（幂等）；返回完整 pinnedSessionIds。 */
    fun unpinSession(sessionId: String): CompletableFuture<JsonObject> =
        request("session.unpin", jsonObject { put("sessionId", sessionId) }, 20_000L)

    /** session.pinSet：读取 Host 完整置顶集（{} 无键）；仅在已确认 Host 模式后用于对齐/迁移。 */
    fun pinSet(): CompletableFuture<JsonObject> =
        request("session.pinSet", jsonObject {}, 20_000L)

    /**
     * sentinel query 能力探测：session.list {query: PIN_PROBE_QUERY}（无 cursor/其它参数）。
     * 新网关返回可选 pinSupported:boolean；旧网关按普通查询返回结果、无该字段 → false。
     * pinSupported 存在但非 boolean → schema_invalid（由调用方按“其它错误”处理，不切换模式）。
     */
    fun probePinSupport(): CompletableFuture<Boolean> =
        listSessions(query = PIN_PROBE_QUERY).thenApply { result ->
            val raw = result["pinSupported"]
            when (raw) {
                null -> false
                is JsonBoolean -> raw.value
                else -> throw ProtocolException("schema_invalid", "result.pinSupported")
            }
        }

    fun createSession(requestId: String): CompletableFuture<JsonObject> =
        request("session.create", jsonObject { put("requestId", requestId) }, 20_000L)

    /**
     * 0.4.4 消息来源标记：默认 opt-in 发送 includeSource:true（新网关为
     * role=user 投影项附 source:'phone'|'pc'）。旧网关对未知参数回 invalid_argument →
     * MessageListLogic.shouldFallbackHistorySource 单次降级：置会话级标志不再发送该参并按
     * 旧参数重试一次；非降级错误原样上抛。标志对本类全部 history 调用点生效
     * （详情页刷新/分页/恢复/itemSync 均经本方法）。
     */
    fun history(sessionId: String, beforeSeq: Long? = null, limit: Int? = null): CompletableFuture<JsonObject> {
        if (historyIncludeSourceDisabled) {
            return request("session.history", historyParams(sessionId, beforeSeq, limit), 20_000L)
        }
        val withSource = jsonObject {
            put("sessionId", sessionId)
            if (beforeSeq != null) put("beforeSeq", beforeSeq)
            if (limit != null) put("limit", limit)
            put("includeSource", true)
        }
        val out = CompletableFuture<JsonObject>()
        request("session.history", withSource, 20_000L).whenComplete { result, err ->
            if (err == null) {
                out.complete(result)
                return@whenComplete
            }
            val cause = (err as? java.util.concurrent.CompletionException)?.cause ?: err
            val code = (cause as? RemoteError)?.code
            if (MessageListLogic.shouldFallbackHistorySource(code ?: "", sentIncludeSource = true, disabled = historyIncludeSourceDisabled)) {
                // 旧网关不认识 includeSource：进入降级并按旧参数重试一次（此后所有调用直接走旧形状）。
                historyIncludeSourceDisabled = true
                callbacks.onDiag("history_source", "downgrade_legacy_gateway", 0)
                request("session.history", historyParams(sessionId, beforeSeq, limit), 20_000L)
                    .whenComplete { r2, e2 ->
                        if (e2 == null) out.complete(r2) else out.completeExceptionally(e2)
                    }
            } else {
                out.completeExceptionally(err)
            }
        }
        return out
    }

    /** session.history 旧形状参数（降级后/重试一次用；不含 includeSource）。 */
    private fun historyParams(sessionId: String, beforeSeq: Long?, limit: Int?): JsonObject = jsonObject {
        put("sessionId", sessionId)
        if (beforeSeq != null) put("beforeSeq", beforeSeq)
        if (limit != null) put("limit", limit)
    }

    fun prompt(sessionId: String, requestId: String, content: JsonArray): CompletableFuture<JsonObject> =
        request("session.prompt", jsonObject {
            put("sessionId", sessionId)
            put("requestId", requestId)
            put("mode", "queue")
            put("content", content)
        }, 30_000L)

    fun awaitSession(sessionId: String, afterSeq: Long? = null, timeoutMs: Long = 20_000L): CompletableFuture<JsonObject> =
        request("session.await", jsonObject {
            put("sessionId", sessionId)
            if (afterSeq != null) put("afterSeq", afterSeq)
            put("timeoutMs", timeoutMs)
        }, timeoutMs + 10_000L)

    fun transcribe(base64Wav: String, durationMs: Long): CompletableFuture<JsonObject> =
        request("voice.transcribe", jsonObject {
            put("mediaType", "audio/wav")
            put("data", base64Wav)
            put("durationMs", durationMs)
        }, 60_000L)

    fun getAttachment(sessionId: String, attachmentRef: String, maxBytes: Int? = null): CompletableFuture<JsonObject> =
        request("attachments.get", jsonObject {
            put("sessionId", sessionId)
            put("attachmentRef", attachmentRef)
            if (maxBytes != null) put("maxBytes", maxBytes)
        }, 30_000L)

    /** session.attachments.list：会话内 user+assistant 图片引用元数据（无字节）。旧网关可能不支持，调用方静默降级。 */
    fun listSessionImages(sessionId: String): CompletableFuture<JsonObject> =
        request("session.attachments.list", jsonObject {
            put("sessionId", sessionId)
        }, 20_000L)

    /** 纯文字 prompt content 数组（[{"type":"text","text":...}]）。 */
    fun textContent(text: String): JsonArray = JsonArray(listOf(jsonObject {
        put("type", "text")
        put("text", text)
    }))

    companion object {
        /** 置顶能力探测哨兵 query（与 shared PIN_PROBE_QUERY 逐字一致；旧 E2E 接受为普通 query）。 */
        const val PIN_PROBE_QUERY = "__dsh_pin_probe_7f3c2a9e__"

        fun defaultScheduler(): ScheduledExecutorService =
            Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "dsh-device-timer").apply { isDaemon = true }
            }
    }
}
