package com.dshmobile.app.net

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.common.UserMessages
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.jsonObject
import com.dshmobile.core.pairing.DeviceIdentity
import com.dshmobile.core.pairing.PairedDeviceRecord
import com.dshmobile.core.pairing.ReconnectDevice
import com.dshmobile.core.protocol.SessionChannel
import com.dshmobile.core.relay.RelayLogic
import java.security.SecureRandom
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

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
 * 注意：这是基础设施接口，隔离网关/relay 实测属 阶段（未验）；本层不做乐观 UI/离线队列/自动重发。
 */
class DeviceClient(
    private val relay: RelayClient,
    private val scheduler: ScheduledExecutorService = defaultScheduler(),
    private val random: SecureRandom = SecureRandom(),
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    interface Callbacks {
        /** state: open / handshaking / authenticated(e2e ready) / reconnecting / disconnected / offline / error */
        fun onConnection(state: String, detail: String) {}
        fun onError(code: String, message: String) {}
        fun onDiag(event: String, result: String, bytes: Int) {}
    }

    private class Pending(
        val method: String,
        val future: CompletableFuture<JsonObject>,
        var timer: ScheduledFuture<*>? = null,
    )

    private val pending = ConcurrentHashMap<String, Pending>()

    @Volatile
    private var record: PairedDeviceRecord? = null
    private var identityProvider: (() -> DeviceIdentity)? = null
    private var callbacks: Callbacks = object : Callbacks {}

    @Volatile
    private var channel: SessionChannel? = null
    private var reconnect: ReconnectDevice? = null
    private var handshakeInFlight: Boolean = false

    @Volatile
    private var ready: Boolean = false

    fun isReady(): Boolean = ready

    /** 0.3.0 保活二期档位约束注入（透传 RelayClient；off 默认零回归）。 */
    fun setKeepaliveMode(mode: String) { relay.setKeepaliveMode(mode) }

    /** 前台回到 App：重置保活档位窗口计时。 */
    fun resetKeepaliveWindow() { relay.resetKeepaliveWindow() }

    /** 建立设备 WSS 连接；token 来自 SecureStore（Keystore 解包），本类不落盘、不日志。 */
    fun connect(record: PairedDeviceRecord, identityProvider: () -> DeviceIdentity, callbacks: Callbacks) {
        this.record = record
        this.identityProvider = identityProvider
        this.callbacks = callbacks
        ready = false
        synchronized(this) {
            handshakeInFlight = false
            channel = null
            reconnect = null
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
                    if (state == "disconnected" || state == "offline" || state == "error" || state == "reconnecting") {
                        ready = false
                        synchronized(this@DeviceClient) {
                            handshakeInFlight = false
                            channel = null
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
                            reconnect = null
                        }
                    }
                    if (state == "authenticated") {
                        // 中继层认证完成（device.welcome）但 E2E 握手未完成：对外仍显示“握手中/连接中”
                        callbacks.onConnection("open", "relay authenticated")
                        return
                    }
                    callbacks.onConnection(state, detail)
                }

                override fun onAuthenticated() {
                    startHandshake()
                }

                override fun onRelayError(code: String, message: String, retryable: Boolean, retryAfterMs: Long) {
                    handleRelayError(code, message, retryable, retryAfterMs)
                }

                override fun onDiag(event: String, result: String, bytes: Int) {
                    callbacks.onDiag("relay_$event", result, bytes)
                }
            },
        )
    }

    fun disconnect() {
        ready = false
        synchronized(this) {
            handshakeInFlight = false
            channel = null
            reconnect = null
        }
        relay.close()
        rejectAll(ProtocolException("peer_offline"))
        callbacks.onConnection("disconnected", "manual")
    }

    private fun reportError(code: String) {
        callbacks.onDiag("frame", code, 0)
        callbacks.onError(code, UserMessages.userMessageFor(code))
    }

    private fun handleRelayError(code: String, message: String, retryable: Boolean, retryAfterMs: Long) {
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
        reconnect = null
        try {
            val wire = RelayLogic.buildControlFrame("device_connected", rec.deviceId)
            val ok = relay.sendRaw(wire)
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
            if (kind == "hs") {
                val rec = record ?: throw ProtocolException("handshake_state", "not_paired")
                val step = (probe["step"] as? JsonString)?.value ?: ""
                if (step == "host_hello") {
                    val identity = identityProvider?.invoke() ?: throw ProtocolException("handshake_state", "no_identity")
                    val rd = ReconnectDevice(identity, rec, now = now)
                    synchronized(this) { reconnect = rd }
                    val reply = rd.onHostHello(text)
                    val ok = relay.sendRaw(reply.toJsonString())
                    callbacks.onDiag("handshake", if (ok) "device_hello_sent" else "device_hello_send_failed", 0)
                    if (!ok) throw ProtocolException("peer_offline", "hs device_hello send failed")
                } else if (step == "finish") {
                    val rd = synchronized(this) { reconnect } ?: throw ProtocolException("handshake_state", "no_reconnect")
                    val result = rd.onHostFinish(text)
                    synchronized(this) {
                        channel = result.channel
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
                val inner = ch.decryptWire(text, "d:" + rec.deviceId)
                if ((inner["kind"] as? JsonString)?.value == "res") {
                    resolvePending(inner)
                }
                return
            }
            // 其它中继控制帧忽略
        } catch (e: RemoteError) {
            reportError(e.code)
        } catch (e: ProtocolException) {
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
            ch.encryptInner(req, "d:" + rec.deviceId)
        } catch (e: ProtocolException) {
            return CompletableFuture<JsonObject>().apply { completeExceptionally(e) }
        }
        val future = CompletableFuture<JsonObject>()
        val call = Pending(method, future)
        call.timer = scheduler.schedule({
            if (pending.remove(id, call)) {
                callbacks.onDiag("rpc", "timeout", 0)
                future.completeExceptionally(ProtocolException("timeout"))
            }
        }, timeoutMs, TimeUnit.MILLISECONDS)
        pending[id] = call
        val sent = try {
            relay.sendRaw(sealed.wire)
        } catch (e: Exception) {
            false
        }
        if (!sent) {
            call.timer?.cancel(false)
            pending.remove(id, call)
            callbacks.onDiag("rpc", "send_failed", 0)
            future.completeExceptionally(ProtocolException("peer_offline"))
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

    // ------------------------------------------------------------------ 0.2.1 协议方法便捷 API（只做请求构造/传输）

    /** session.list：cursor/archived(all|active|archived|none)/query(非空才发)/workspaceScope(all|phone|pc，含 all 显式发)。 */
    fun listSessions(
        cursor: String? = null,
        archived: String? = null,
        query: String? = null,
        workspaceScope: String? = null,
        timeoutMs: Long = 20_000L,
    ): CompletableFuture<JsonObject> {
        val params = jsonObject {
            if (cursor != null) put("cursor", cursor)
            if (archived != null) put("archived", archived)
            if (!query.isNullOrEmpty()) put("query", query)
            if (workspaceScope != null) put("workspaceScope", workspaceScope)
        }
        return request("session.list", params, timeoutMs)
    }

    fun archiveSession(sessionId: String, archived: Boolean = true): CompletableFuture<JsonObject> =
        request("session.archive", jsonObject {
            put("sessionId", sessionId)
            put("archived", archived)
        }, 20_000L)

    fun createSession(requestId: String): CompletableFuture<JsonObject> =
        request("session.create", jsonObject { put("requestId", requestId) }, 20_000L)

    fun history(sessionId: String, beforeSeq: Long? = null, limit: Int? = null): CompletableFuture<JsonObject> =
        request("session.history", jsonObject {
            put("sessionId", sessionId)
            if (beforeSeq != null) put("beforeSeq", beforeSeq)
            if (limit != null) put("limit", limit)
        }, 20_000L)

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

    /** 纯文字 prompt content 数组（[{"type":"text","text":...}]）。 */
    fun textContent(text: String): JsonArray = JsonArray(listOf(jsonObject {
        put("type", "text")
        put("text", text)
    }))

    companion object {
        fun defaultScheduler(): ScheduledExecutorService =
            Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "dsh-device-timer").apply { isDaemon = true }
            }
    }
}
