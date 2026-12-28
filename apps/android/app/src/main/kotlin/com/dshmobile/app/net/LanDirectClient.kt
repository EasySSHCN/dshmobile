package com.dshmobile.app.net

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.relay.LanUrlPolicy
import com.dshmobile.core.relay.RelayLogic
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import java.util.concurrent.CompletableFuture

/**
 * 直连传输抽象（生产 = [LanDirectClient]；JVM 单测 = 假实现驱动 [LanTransportManager]）。
 * 只暴露事件/结果/关闭码，不传 token/帧文本/证书（诊断回调除外：只允许事件名/结果/字节数）。
 */
interface LanDirectTransport {
    interface Callbacks {
        fun onOpen() {}
        fun onAuthenticated() {}
        fun onFrame(text: String) {}
        fun onRelayError(code: String, message: String, retryable: Boolean) {}
        fun onClosed(code: Int, reason: String) {}
        fun onDiag(event: String, result: String, bytes: Int) {}
    }

    fun connect(
        url: String,
        pin: String,
        deviceId: String,
        token: String,
        callbacks: Callbacks,
    ): CompletableFuture<Unit>

    /** 只允许直连通道应用帧（e2e/ctrl/hs）；`lan` 与其它类型返回 false。 */
    fun sendRaw(text: String): Boolean

    fun close()

    fun isOpen(): Boolean
}

/**
 * LAN 直连 WSS 客户端（OkHttp，结构对齐 [RelayClient]，但仅用 pin client、无自动重连）。
 *
 *  - URL 必须通过独立 [LanUrlPolicy.isLanDirectUrl]（wss://IP:port）；TLS 走 [LanPinnedTls] pin；
 *  - onOpen 首帧 `RelayLogic.buildDeviceHelloFrame`（与 relay 同帧，复用零改动）；
 *  - `device.welcome` 用 `RelayLogic.isDeviceWelcomeFor` 校验同 deviceId；
 *  - 只接收/发送 `e2e/ctrl/hs`；`lan` 信令帧出现在直连通道时拒收并记诊断，不断线、不升级；
 *  - 心跳：OkHttp pingInterval 25s（25s ping/pong 由 OkHttp 处理）；无自动重连；
 *  - 关闭码/错误码只回调结果，终态判定由管理器复用 RelayLogic 同表。
 */
class LanDirectClient(
    private val clientFactory: (String) -> OkHttpClient = { pin -> LanPinnedTls.createClient(pin) },
    /** 生产 = 独立 LAN URL 规则；JVM 单测可注入以连接 MockWebServer 回环测试端点。 */
    private val urlValidator: (String) -> Boolean = { url -> LanUrlPolicy.isLanDirectUrl(url) },
) : LanDirectTransport {
    private val lock = Any()
    private var ws: WebSocket? = null
    /** 每次 connect 的 pin client；替换/关闭时释放其 dispatcher/pool，避免重连多次泄漏线程/连接（m-05）。 */
    private var client: OkHttpClient? = null
    private var generation: Int = 0
    private var callbacks: LanDirectTransport.Callbacks = object : LanDirectTransport.Callbacks {}
    private var manualClose: Boolean = false
    private var opened: Boolean = false

    @Volatile
    private var lastErrorCode: String = ""

    fun lastErrorCode(): String = lastErrorCode

    override fun isOpen(): Boolean = synchronized(lock) { ws != null && opened }

    override fun connect(
        url: String,
        pin: String,
        deviceId: String,
        token: String,
        callbacks: LanDirectTransport.Callbacks,
    ): CompletableFuture<Unit> {
        val future = CompletableFuture<Unit>()
        if (!urlValidator(url)) {
            future.completeExceptionally(ProtocolException("invalid_argument", "lan url must be wss://<ip>:<port>"))
            return future
        }
        if (!LanTransportLogic.isValidLanCertFp(pin)) {
            future.completeExceptionally(ProtocolException("lan_pin_invalid", "lan cert pin invalid"))
            return future
        }
        val hello: String = try {
            RelayLogic.buildDeviceHelloFrame(deviceId, token)
        } catch (e: ProtocolException) {
            future.completeExceptionally(e)
            return future
        }
        val normalizedPin = LanTransportLogic.normalizeFingerprint(pin)
        val client: OkHttpClient
        try {
            client = clientFactory(normalizedPin)
        } catch (e: Exception) {
            future.completeExceptionally(ProtocolException("lan_pin_invalid", "lan client init failed"))
            return future
        }
        val request = try {
            Request.Builder().url(url).build()
        } catch (e: IllegalArgumentException) {
            future.completeExceptionally(ProtocolException("invalid_argument", "lan url invalid"))
            return future
        }
        val old: WebSocket?
        val oldClient: OkHttpClient?
        val gen: Int
        val newWs: WebSocket
        synchronized(lock) {
            old = ws
            oldClient = this.client
            ws = null
            generation++
            gen = generation
            manualClose = false
            opened = false
            lastErrorCode = ""
            this.callbacks = callbacks
            val listener = Listener(gen, deviceId, hello, callbacks, future, client)
            newWs = client.newWebSocket(request, listener)
            ws = newWs
            this.client = client
        }
        old?.close(1000, "replaced")
        oldClient?.let { releaseClient(it) }
        return future
    }

    /** 释放单次 connect 的 OkHttp client 资源（不触碰其它 client，如 relay）。 */
    private fun releaseClient(c: OkHttpClient) {
        try { c.dispatcher.cancelAll() } catch (_: Exception) {}
        try { c.connectionPool.evictAll() } catch (_: Exception) {}
        try { c.dispatcher.executorService.shutdown() } catch (_: Exception) {}
    }

    private inner class Listener(
        private val gen: Int,
        private val deviceIdOfSocket: String,
        private val helloWire: String,
        private val cb: LanDirectTransport.Callbacks,
        private val openFuture: CompletableFuture<Unit>,
        /** 本次 socket 所属 pin client；对端关闭/失败时释放（m-05）。 */
        private val clientOfSocket: OkHttpClient,
    ) : WebSocketListener() {
        @Volatile
        private var settledOpen = false

        private fun isCurrent(socket: WebSocket): Boolean = synchronized(lock) {
            gen == generation && ws === socket
        }

        override fun onOpen(webSocket: WebSocket, response: Response) {
            if (!isCurrent(webSocket)) return
            // 首帧必须先于 open 回调发出（与 relay 同序）；hello 只在 TLS+pin 通过后发送。
            val ok = try {
                webSocket.send(helloWire)
            } catch (_: Exception) {
                false
            }
            if (!ok) {
                diag("lan_direct", "hello_send_failed", 0)
                try { webSocket.close(1001, "hello_send_failed") } catch (_: Exception) {}
                if (!settledOpen) {
                    settledOpen = true
                    openFuture.completeExceptionally(ProtocolException("peer_offline", "lan hello send failed"))
                }
                return
            }
            synchronized(lock) { if (gen == generation) opened = true }
            diag("lan_direct", "device_hello", helloWire.toByteArray(Charsets.UTF_8).size)
            cb.onOpen()
            if (!settledOpen) {
                settledOpen = true
                openFuture.complete(Unit)
            }
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            if (!isCurrent(webSocket)) return
            handleIncoming(text)
        }

        override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
            if (!isCurrent(webSocket)) return
            handleIncoming(bytes.string(Charsets.UTF_8))
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            if (!isCurrent(webSocket)) return
            webSocket.close(1000, null)
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            if (!isCurrent(webSocket)) return
            handleClosed(webSocket, code, reason)
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            if (!isCurrent(webSocket)) return
            diag("lan_direct", "ws_error", 0)
            if (!settledOpen) {
                settledOpen = true
                openFuture.completeExceptionally(ProtocolException("peer_offline", "lan ws error"))
            }
            handleClosed(webSocket, 1006, "failure")
        }

        private fun handleIncoming(text: String) {
            val kind = try {
                (RelayLogic.parseObjectOrNull(text)?.get("t") as? JsonString)?.value ?: ""
            } catch (_: Exception) {
                ""
            }
            when (kind) {
                "device.welcome" -> {
                    if (!RelayLogic.isDeviceWelcomeFor(text, deviceIdOfSocket)) {
                        diag("lan_direct", "welcome_mismatch", 0)
                        try { ws?.close(1002, "welcome_mismatch") } catch (_: Exception) {}
                        return
                    }
                    diag("lan_direct", "device_welcome", 0)
                    cb.onAuthenticated()
                }
                "error" -> {
                    try {
                        val f = RelayLogic.parseRelayErrorFrame(text)
                        lastErrorCode = f.code
                        diag("lan_direct", "error_${f.code}", 0)
                        cb.onRelayError(f.code, f.message, f.retryable)
                    } catch (_: ProtocolException) {
                        diag("lan_direct", "invalid_error_frame", 0)
                    }
                }
                "lan" -> {
                    // 直连通道不接收 lan 信令帧：拒收 + 诊断，不断线。
                    diag("lan_direct", "lan_frame_rejected", 0)
                }
                in LanTransportLogic.DIRECT_ALLOWED_FRAME_TYPES -> cb.onFrame(text)
                else -> diag("lan_direct", "unknown_frame", 0)
            }
        }

        private fun handleClosed(webSocket: WebSocket, code: Int, reason: String) {
            val manual: Boolean
            var release: OkHttpClient? = null
            synchronized(lock) {
                if (ws !== webSocket || gen != generation) return
                ws = null
                opened = false
                manual = manualClose
                // m-05：对端关闭/失败（非手动 close）后释放本次 connect 的 client（dispatcher/pool），
                // 避免多次重连遗留线程/连接；若是已被替换的旧 client 则已由 connect() 释放，不重复处理。
                if (!manualClose && client === clientOfSocket) {
                    client = null
                    release = clientOfSocket
                }
            }
            if (!settledOpen) {
                settledOpen = true
                openFuture.completeExceptionally(ProtocolException("peer_offline", "lan closed $code"))
            }
            if (!manual) {
                diag("lan_direct", "closed_$code", 0)
                cb.onClosed(code, reason)
            }
            release?.let { releaseClient(it) }
        }

        private fun diag(event: String, result: String, bytes: Int) {
            cb.onDiag(event, result, bytes)
        }
    }

    override fun sendRaw(text: String): Boolean {
        val kind = RelayLogic.frameTypeOf(text)
        if (kind !in LanTransportLogic.DIRECT_ALLOWED_FRAME_TYPES) {
            getCallbacks().onDiag("lan_direct", "send_rejected_$kind", 0)
            return false
        }
        val socket: WebSocket
        synchronized(lock) {
            if (!opened) return false
            socket = ws ?: return false
        }
        return try {
            val ok = socket.send(text)
            if (!ok) getCallbacks().onDiag("lan_direct", "send_failed", 0)
            ok
        } catch (_: Exception) {
            getCallbacks().onDiag("lan_direct", "send_failed", 0)
            false
        }
    }

    private fun getCallbacks(): LanDirectTransport.Callbacks = synchronized(lock) { callbacks }

    override fun close() {
        val old: WebSocket?
        val oldClient: OkHttpClient?
        synchronized(lock) {
            manualClose = true
            opened = false
            old = ws
            oldClient = client
            ws = null
            client = null
            generation++
        }
        try { old?.close(1000, "manual") } catch (_: Exception) {}
        oldClient?.let { releaseClient(it) }
    }
}
