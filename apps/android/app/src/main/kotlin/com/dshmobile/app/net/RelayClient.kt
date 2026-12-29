package com.dshmobile.app.net

// TODO(LAN-DIRECT-ANDROID / 0.2.5 直连一期 Android 对称，二期口径)：
//  Android 侧直连实现方案对齐 Harmony M1（docs/设计评审-直连一期-20261222.md，项目组 5 决策全批）：
//  1) 信令接收：OkHttp 设备通道接收 relay 转发的 `t:"lan"` 帧候选广播（relay 白名单 +1）；
//     现有 RelayUrlPolicy 需新增 isLanDirectUrl（独立校验函数，wss://<IP 字面量>[:port]，不改 wss 规则）。
//  2) 同网段校验：候选 IP:port 与本机网段（/24 IPv4、/64 IPv6）比对，不匹配落 RELAY
//     （参照 apps/harmony/entry/src/main/ets/model/LanTransportLogic.ets 逐条实现矩阵）。
//  3) 直连通道：wss 连 bridge lan-listener（WebSocket；自签证书 + 配对 hostFp pin——
//     OkHttp 需自定义 X509TrustManager 按指纹 pin 桥接证书，安全严格不降级，token 永不出 TLS）；
//     帧构造复用 core RelayLogic.buildDeviceHelloFrame（与 relay 同帧，解析器零改动）。
//  4) 状态机：DIRECT-LAN/RELAY 三态（传输切换不发新 hs，只重放未 ack 队列；3 次探测失败
//     2s/次自动回退 RELAY；终态 1008/4000/4001/unauthenticated/forbidden/conflict 停一切重连，
//     终态码映射与 RelayLogic 终态表同表）。二期实施时按本 TODO 与 Harmony 参照实现逐条对齐。

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.relay.RelayLogic
import com.dshmobile.core.relay.RelayUrlPolicy
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * 中继 WSS 传输客户端（OkHttp 4.12.0），Thin adapter：只负责 TLS/WSS 连接、首帧认证、
 * 心跳（OkHttp pingInterval，仅设备通道）、重连退避与串行发送；业务加解密全部在 DeviceClient/
 * PairingController（core 纯 Kotlin 状态机）。行为对齐 Harmony services/RelayClient.ets：
 *
 *  - 仅接受 wss://（不自定义 TrustManager/DNS，系统证书校验）；relay 端点由调用方用
 *    RelayLogic.deviceEndpointFromPairing / pairEndpointFromRelay 派生（剥离已有 /v1/ws/pair|device 后缀）。
 *  - 例外（仅 debug 构建）：allowLocalhostWs=true 时允许 ws://127.0.0.1:<port> / ws://localhost:<port>，
 *    用于 USB `adb reverse tcp:PORT tcp:PORT` 本地隔离栈；策略集中在 core RelayUrlPolicy。
 *    release 的 BuildConfig.DEBUG=false → allowLocalhostWs=false → ws 仍被拒绝。
 *  - 设备通道首帧 `{v:1,t:"device.hello",deviceId,token}`；收到同 deviceId 的 `device.welcome` 才算 authenticated
 *    （onAuthenticated → DeviceClient 发 ctrl device_connected 启动 hs 重连握手）；错误帧 `t:"error"` 解析后回调。
 *  - 配对通道首帧 `{"v":1,"t":"pair.hello","pairingId"}`；不自动重连（失败由用户重试）；不启用 135s 看门狗；
 *    不发任何应用层 ping（中继心跳是 WebSocket 协议层 ping/pong，25s 服务端 ping 由 OkHttp 自动 pong）。
 *  - 帧顺序：配对通道所有发送进入 [RelayLogic.SerialSendQueue]（单连接严格串行，上一帧 send 完成再发下一帧）；
 *    `sendRawOrdered` 返回的 Future 在底层 `ws.send` 完成（OkHttp 已将帧排入单 writer FIFO）后以 true/false 结束，
 *    PairingController 用它逐帧等待 pake_confirm(191) 完成后才发 device_hello(312)（Harmony 窗10 竞态修复）。
 *  - 关闭码/错误映射：1008/4000/4001 或错误码 unauthenticated/forbidden/conflict → 终态 offline 不再重连；
 *    keepalive=off 档其他关闭 → offline（detail `relay_offline`），不自动重试；用户「重新连接」时
 *    connect(manualReconnect=true) 开 20s 手动重连窗口（ReconnectLogic.MANUAL_RECONNECT_WINDOW_MS），
 *    窗口内按退避重连（reconnecting）→ 成功 authenticated / 窗口到期回 offline；keepalive≠off 档保持
 *    原档位窗口/退避逻辑。attempt 仅在 device.welcome 时归零。
 *  - 设备通道无入站帧超过 135s（120s idle + 15s）→ 主动关闭并按退避重连（watchdog 5s）。
 *  - 诊断回调只传事件/结果/字节数/关闭码，绝不传 token 或帧文本。
 *
 * 注意：OkHttp 对异常断开只回调 onFailure（无 close code），映射为 1006（不在终态关闭码内 → 退避重连）。
 */
// TODO(二期·需求②连接保活): 镜像 Harmony 0.2.2 实现——档位约束(off/12h/24h/7d/永久)驱动周期探测节奏(60s/5min,
// 低于 relay deviceBurst=10/60rpm 限流 10x 余量) + 指数退避自动重连; 终态 1008/4000/4001 与
// unauthenticated/forbidden/conflict 永不自动重连(红线); classifyOfflineDetail 断因分类;
// SessionService ctrl 计数封顶(N=3 -> host_offline); rekey_required 不算断线; 重连走持久 relayToken
// -> ctrl device_connected -> ReconnectHost 新临时密钥 hs 三步, 不需重新配对; 四态状态点绿点锚定
// hs finish/e2e 实证时间戳(PC 离线不伪装在线)。方案: docs/方案-保活与设置分类-20261221.md §2.4。

class RelayClient(
    private val clientFactory: (Boolean) -> OkHttpClient = defaultClientFactory(),
    private val scheduler: ScheduledExecutorService = defaultScheduler(),
    private val random: () -> Double = { Math.random() },
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    /**
     * 仅 debug 构建本地传输：true 时额外允许 ws://127.0.0.1:<port> / ws://localhost:<port>
     * （USB adb reverse 隔离栈）。默认 false（严格 wss-only）；AppContainer 传 BuildConfig.DEBUG，
     * release 中 BuildConfig.DEBUG 为编译期常量 false。
     */
    private val allowLocalhostWs: Boolean = false,
) {
    interface Callbacks {
        fun onFrame(text: String) {}
        fun onState(state: String, detail: String) {}
        fun onAuthenticated() {}
        fun onRelayError(code: String, message: String, retryable: Boolean, retryAfterMs: Long) {}
        fun onClose(code: Int, reason: String) {}
        fun onDiag(event: String, result: String, bytes: Int) {}
    }

    private val lock = Any()
    private val pairSendQueue = RelayLogic.SerialSendQueue()

    @Volatile
    private var ws: WebSocket? = null
    private var url: String = ""
    private var token: String = ""
    private var deviceId: String = ""
    private var pairingId: String = ""
    private var role: String = "device"
    private var callbacks: Callbacks = object : Callbacks {}
    private var generation: Int = 0
    private var manualClose: Boolean = false
    private var reconnectAttempt: Int = 0
    private var lastInboundAt: Long = 0
    private var lastRelayErrorCode: String = ""
    private var reconnectTimer: ScheduledFuture<*>? = null
    private var watchdog: ScheduledFuture<*>? = null
    /** 0.3.0 保活二期档位（off 默认，零回归）与首次断开时间（自首次断开起算档位上限）。 */
    private var keepaliveMode: String = com.dshmobile.app.model.KeepaliveLogic.MODE_OFF
    private var firstDisconnectAtMs: Long = 0L
    /**
     * 手动重连窗口终点（0=无窗口）。仅 keepalive=off 档生效：窗口内非终态断连按退避重连（reconnecting），
     * 窗口外/无窗口 → offline（detail relay_offline）。见 ReconnectLogic.MANUAL_RECONNECT_WINDOW_MS。
     */
    private var reconnectWindowUntilMs: Long = 0L

    @Volatile
    private var state: String = "disconnected"

    @Volatile
    private var authenticated: Boolean = false

    /** 终态锁（直连终态与 relay 同表）：一旦置位停止一切自动重连，直到显式 connect/close 复位。 */
    @Volatile
    private var terminalStopped: Boolean = false

    fun getState(): String = state
    fun isAuthenticated(): Boolean = authenticated
    fun isConnected(): Boolean = state == "open" || state == "authenticated"

    /**
     * 0.3.0 保活二期：档位约束注入（off/hours/days/weeks/always；非法 → off）。
     * C1-offline 返工（复核残余②）：切到 off 档立即按 off 语义处理——清 20s 手动重连窗口、取消非 off 档
     * 遗留的退避 timer；若正等待重连（无 socket、未认证），立即 offline/relay_offline，不再继续退避。
     * 非 off 档之间切换（hours↔days 等）不触碰既有窗口/timer。
     */
    fun setKeepaliveMode(mode: String) {
        val normalized = com.dshmobile.app.model.KeepaliveLogic.normalizeKeepaliveMode(mode)
        var offlineGen: Int = -1
        synchronized(lock) {
            keepaliveMode = normalized
            if (normalized == com.dshmobile.app.model.KeepaliveLogic.MODE_OFF) {
                reconnectWindowUntilMs = 0L
                if (reconnectTimer != null) {
                    reconnectTimer?.cancel(false)
                    reconnectTimer = null
                    if (!manualClose && !terminalStopped && role == "device" && ws == null && !authenticated) {
                        offlineGen = generation
                    }
                }
            }
        }
        if (offlineGen >= 0) {
            diag("reconnect", "relay_offline", 0)
            setOfflineIfCurrent(offlineGen, "relay_offline")
        }
    }

    /** 前台回到 App：重置「首次断开」计时（档位窗口重新起算）。 */
    fun resetKeepaliveWindow() {
        synchronized(lock) { firstDisconnectAtMs = 0L }
    }

    /**
     * 设备通道：连接 /v1/ws/device 并发送 device.hello；成功以 onAuthenticated（device.welcome）为准。
     * [manualReconnect] 仅由「重新连接」入口（当前为 offline）置 true：keepalive=off 档开启 20s 手动重连窗口
     * （窗口内失败按退避重试并上报 reconnecting）；默认 false 不设窗口（off 档失败即 offline/relay_offline）。
     */
    fun connect(
        url: String,
        token: String,
        deviceId: String,
        callbacks: Callbacks,
        manualReconnect: Boolean = false,
    ): CompletableFuture<Unit> {
        synchronized(lock) {
            role = "device"
            this.url = url
            this.token = token
            this.deviceId = deviceId
            this.pairingId = ""
            this.callbacks = callbacks
            manualClose = false
            terminalStopped = false
            reconnectAttempt = 0
            authenticated = false
            lastRelayErrorCode = ""
            firstDisconnectAtMs = 0L
            reconnectWindowUntilMs = com.dshmobile.app.model.ReconnectLogic.manualReconnectWindowUntilMs(
                nowMs(),
                manualReconnect,
            )
            clearReconnectTimer()
        }
        return openSocket()
    }

    /**
     * 直连终态（1008/4000/4001 或 unauthenticated/forbidden/conflict）：停止 relay 自动重连并如实置
     * offline，直到调用方再次 connect/close。与 relay 自身终态同表（红线：终态不得当网络抖动）。
     */
    fun enterTerminal(reason: String) {
        val old: WebSocket?
        synchronized(lock) {
            terminalStopped = true
            authenticated = false
            reconnectWindowUntilMs = 0L
            old = ws
            ws = null
            generation++
            reconnectTimer?.cancel(false)
            reconnectTimer = null
        }
        stopWatchdog()
        try { old?.close(1000, "terminal") } catch (_: Exception) {}
        setState("offline", "terminal $reason")
    }

    /**
     * 立即恢复 relay 连接（设备通道、手动关闭/终态之外）：用于直连丢失时 relay 可能因 keepalive
     * `offline_idle` 已停止自动重连（第三症状）；取消已有重连定时器避免重复 socket。
     */
    fun ensureConnected() {
        val shouldOpen: Boolean
        synchronized(lock) {
            if (manualClose || terminalStopped || role != "device" || url.isEmpty()) return
            if (ws != null) return
            reconnectTimer?.cancel(false)
            reconnectTimer = null
            shouldOpen = true
        }
        if (shouldOpen) {
            diag("reconnect", "ensure_now", 0)
            openSocket()
        }
    }

    /** 配对通道（/v1/ws/pair）：首帧 pair.hello；不自动重连。 */
    fun connectPairing(url: String, pairingId: String, callbacks: Callbacks): CompletableFuture<Unit> {
        synchronized(lock) {
            role = "pair"
            this.url = url
            token = ""
            deviceId = ""
            this.pairingId = pairingId
            this.callbacks = callbacks
            manualClose = false
            reconnectAttempt = 0
            authenticated = false
            lastRelayErrorCode = ""
            reconnectWindowUntilMs = 0L
            clearReconnectTimer()
        }
        return openSocket()
    }

    private fun openSocket(): CompletableFuture<Unit> {
        val future = CompletableFuture<Unit>()
        val rUrl: String
        val rRole: String
        val rToken: String
        val rDeviceId: String
        val rPairingId: String
        val rCallbacks: Callbacks
        synchronized(lock) {
            rUrl = url; rRole = role; rToken = token; rDeviceId = deviceId; rPairingId = pairingId
            rCallbacks = callbacks
        }
        if (!RelayUrlPolicy.forBuild(allowLocalhostWs).isValidRelayUrl(rUrl)) {
            future.completeExceptionally(
                ProtocolException(
                    "invalid_argument",
                    if (allowLocalhostWs) "relay url must be wss:// (or ws://127.0.0.1:<port> in debug)" else "relay url must be wss://",
                ),
            )
            return future
        }
        val old: WebSocket?
        val gen: Int
        val newWs: WebSocket
        synchronized(lock) {
            old = ws
            ws = null
            gen = ++generation
            pairSendQueue.reset()
            val request = try {
                Request.Builder().url(rUrl).build()
            } catch (e: IllegalArgumentException) {
                future.completeExceptionally(ProtocolException("invalid_argument", "relay url invalid"))
                return future
            }
            val listener = Listener(gen, rRole, rDeviceId, rPairingId, rToken, rCallbacks, future)
            val client = clientFactory(rRole == "device")
            newWs = client.newWebSocket(request, listener)
            ws = newWs
        }
        old?.close(1000, "replaced")
        return future
    }

    private inner class Listener(
        private val gen: Int,
        private val roleOfSocket: String,
        private val deviceIdOfSocket: String,
        private val pairingIdOfSocket: String,
        private val tokenOfSocket: String,
        private val callbacksOfSocket: Callbacks,
        private val openFuture: CompletableFuture<Unit>,
    ) : WebSocketListener() {
        @Volatile
        private var opened = false
        @Volatile
        private var settled = false

        private fun isCurrent(socket: WebSocket): Boolean = synchronized(lock) {
            gen == generation && ws === socket
        }

        override fun onOpen(webSocket: WebSocket, response: Response) {
            if (!isCurrent(webSocket)) return
            opened = true
            lastInboundAt = nowMs()
            // 首帧认证必须先于任何 open 回调执行：
            //  - 配对通道：pair.hello 必须先进入 SerialSendQueue，之后 onState("open") 才回调
            //    PairingController.onOpen → sendOrdered(pake_start / device_hello)。此前 setState("open")
            //    在前，业务首帧会先入队，relay 把 device_hello 当首帧绑定后，随后的 pair.hello 变成
            //    已认证连接上的非法帧 → invalid_argument / 1008（CH-A M2 缺陷1）。
            //  - 设备通道：device.hello 也先于 open 回调发出，避免任何 onState("open") 处理器抢发。
            val helloWire: String? = try {
                if (roleOfSocket == "device") RelayLogic.buildDeviceHelloFrame(deviceIdOfSocket, tokenOfSocket)
                else RelayLogic.buildPairHelloFrame(pairingIdOfSocket)
            } catch (e: ProtocolException) {
                diag(if (roleOfSocket == "device") "auth_send" else "pair_send", e.code, 0)
                null
            }
            val helloOk = if (helloWire != null) {
                diag(if (roleOfSocket == "device") "auth_send" else "pair_send",
                    if (roleOfSocket == "device") "device_hello" else "pair_hello",
                    helloWire.toByteArray(Charsets.UTF_8).size)
                sendRaw(helloWire)
            } else false
            if (helloOk) {
                setState("open", "")
                if (RelayLogic.shouldEnableLinkWatchdog(roleOfSocket)) startWatchdog()
            } else {
                setState("error", "hello send failed")
            }
            if (!settled) {
                settled = true
                openFuture.complete(Unit)
            }
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            if (!isCurrent(webSocket)) return
            lastInboundAt = nowMs()
            handleIncoming(text, roleOfSocket, deviceIdOfSocket, callbacksOfSocket)
        }

        override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
            if (!isCurrent(webSocket)) return
            lastInboundAt = nowMs()
            handleIncoming(bytes.string(Charsets.UTF_8), roleOfSocket, deviceIdOfSocket, callbacksOfSocket)
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            if (!isCurrent(webSocket)) return
            // 完成关闭握手；随后 OkHttp 会回调 onClosed(code, reason)。
            webSocket.close(1000, null)
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            if (!isCurrent(webSocket)) return
            handleClosed(code, reason)
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            if (!isCurrent(webSocket)) return
            diag("ws_error", "error", 0)
            setState("error", "ws error")
            if (!settled) {
                settled = true
                openFuture.completeExceptionally(ProtocolException("peer_offline", "ws error"))
            }
            // OkHttp 异常断开不提供 close code → 1006（不可恢复的认证错误仍由 lastRelayErrorCode 判定）
            handleClosed(1006, "failure")
        }
    }

    private fun handleClosed(code: Int, reason: String) {
        synchronized(lock) {
            ws = null
            authenticated = false
        }
        stopWatchdog()
        diag("ws_close", "code_$code", 0)
        val isManual = synchronized(lock) { manualClose }
        if (isManual) {
            setState("disconnected", "manual")
            return
        }
        val cb = synchronized(lock) { callbacks }
        cb.onClose(code, reason)
        setState("disconnected", "code $code")
        val r = synchronized(lock) { role }
        if (r != "device") return
        if (synchronized(lock) { terminalStopped }) {
            setState("offline", "terminal")
            return
        }
        val errCode = synchronized(lock) { lastRelayErrorCode }
        if (RelayLogic.isTerminalRelayCloseCode(code) || RelayLogic.isTerminalRelayErrorCode(errCode)) {
            setState("offline", "terminal $code" + if (errCode.isNotEmpty()) " $errCode" else "")
            return
        }
        scheduleReconnect()
    }

    private fun handleIncoming(
        text: String,
        roleOfSocket: String,
        deviceIdOfSocket: String,
        cb: Callbacks,
    ) {
        val probe = RelayLogic.parseObjectOrNull(text)
        if (probe != null) {
            val t = (probe["t"] as? com.dshmobile.core.json.JsonString)?.value ?: ""
            if (t == "device.welcome" && roleOfSocket == "device") {
                if (!RelayLogic.isDeviceWelcomeFor(text, deviceIdOfSocket)) {
                    diag("auth_recv", "welcome_mismatch", 0)
                    setState("error", "device.welcome deviceId mismatch")
                    failAndReconnect()
                    return
                }
                synchronized(lock) {
                    authenticated = true
                    lastRelayErrorCode = ""
                    reconnectAttempt = 0
                    firstDisconnectAtMs = 0L
                }
                diag("auth_recv", "device_welcome", 0)
                setState("authenticated", "device.welcome")
                cb.onAuthenticated()
                return
            }
            if (t == "error") {
                try {
                    val f = RelayLogic.parseRelayErrorFrame(text)
                    synchronized(lock) { lastRelayErrorCode = f.code }
                    diag("relay_error", f.code, 0)
                    cb.onRelayError(f.code, f.message, f.retryable, f.retryAfterMs ?: 0L)
                } catch (e: ProtocolException) {
                    diag("relay_error", "invalid_frame", 0)
                }
                return
            }
        }
        cb.onFrame(text)
    }

    /**
     * 发送一帧：配对通道走串行发送队列（入队即返回 true；真实结果用 sendRawOrdered 等待）；
     * 设备通道直接 ws.send（OkHttp 单 writer FIFO 保序）。连接不存在/已关闭返回 false。
     */
    fun sendRaw(text: String): Boolean {
        val socket: WebSocket
        val gen: Int
        val r: String
        synchronized(lock) {
            socket = ws ?: return false
            gen = generation
            r = role
        }
        if (r == "pair") {
            enqueuePair(text, socket, gen)
            return true
        }
        return try {
            val ok = socket.send(text)
            if (!ok) diag("send", "failed", 0)
            ok
        } catch (e: Exception) {
            diag("send", "failed", 0)
            false
        }
    }

    /**
     * 可等待发送：配对通道在上一帧完成（ws.send 入队完成）后才发下一帧，Future 完成后才继续；
     * 设备通道同步 send，立即以结果完成。
     * 关键顺序帧（pake_start / pake_confirm / device_hello）必须逐帧 await 本方法。
     */
    fun sendRawOrdered(text: String): CompletableFuture<Boolean> {
        val socket: WebSocket
        val gen: Int
        val r: String
        synchronized(lock) {
            socket = ws ?: return CompletableFuture.completedFuture(false)
            gen = generation
            r = role
        }
        if (r != "pair") return CompletableFuture.completedFuture(sendRaw(text))
        return enqueuePair(text, socket, gen)
    }

    private fun enqueuePair(text: String, socket: WebSocket, gen: Int): CompletableFuture<Boolean> =
        pairSendQueue.enqueue { done ->
            val current = synchronized(lock) { ws === socket && gen == generation }
            if (!current) {
                done(false)
                return@enqueue
            }
            val ok = try {
                socket.send(text)
            } catch (e: Exception) {
                false
            }
            if (!ok) diag("send", "failed", 0)
            done(ok)
        }

    private fun startWatchdog() {
        stopWatchdog()
        val future = scheduler.scheduleAtFixedRate({
            val hasSocket = synchronized(lock) { ws != null }
            if (!hasSocket) return@scheduleAtFixedRate
            if (RelayLogic.isClientLinkStale(lastInboundAt, nowMs())) {
                diag("link", "stale", 0)
                setState("reconnecting", "stale link")
                failAndReconnect()
            }
        }, RelayLogic.WATCHDOG_INTERVAL_MS, RelayLogic.WATCHDOG_INTERVAL_MS, TimeUnit.MILLISECONDS)
        synchronized(lock) { watchdog = future }
    }

    private fun stopWatchdog() {
        val f: ScheduledFuture<*>?
        synchronized(lock) {
            f = watchdog
            watchdog = null
        }
        f?.cancel(false)
    }

    private fun failAndReconnect() {
        val old: WebSocket?
        val r: String
        synchronized(lock) {
            authenticated = false
            old = ws
            ws = null
            r = role
        }
        stopWatchdog()
        old?.close(1001, "stale")
        if (r == "device") scheduleReconnect()
    }

    private fun clearReconnectTimer() {
        val f: ScheduledFuture<*>?
        synchronized(lock) {
            f = reconnectTimer
            reconnectTimer = null
        }
        f?.cancel(false)
    }

    private fun scheduleReconnect() {
        var delay: Long = 0L
        var attempt: Int = 0
        var stoppedByKeepaliveWindow: Boolean = false
        var stoppedByManualWindow: Boolean = false
        var scheduledGen: Int = 0
        synchronized(lock) {
            if (manualClose || terminalStopped || role != "device" || url.isEmpty()) return
            if (reconnectTimer != null) return
            scheduledGen = generation
            val mode = keepaliveMode
            val now = nowMs()
            if (mode != com.dshmobile.app.model.KeepaliveLogic.MODE_OFF) {
                if (firstDisconnectAtMs <= 0L) firstDisconnectAtMs = now
                if (!com.dshmobile.app.model.KeepaliveLogic.shouldAutoReconnectAfterClose(
                        mode, "reconnecting", firstDisconnectAtMs, now,
                    )
                ) {
                    stoppedByKeepaliveWindow = true
                    delay = 0L
                    attempt = reconnectAttempt
                } else {
                    stoppedByKeepaliveWindow = false
                    val backoff = RelayLogic.nextBackoffDelay(reconnectAttempt, random)
                    delay = com.dshmobile.app.model.KeepaliveLogic.keepaliveReconnectDelayMs(mode, reconnectAttempt, backoff)
                    reconnectAttempt++
                    attempt = reconnectAttempt
                }
            } else if (!com.dshmobile.app.model.ReconnectLogic.reconnectWindowActive(now, reconnectWindowUntilMs)) {
                // C1-offline 修复（方案一 A）：keepalive=off 档非终态断连且无手动重连窗口
                // → 明确 offline（detail relay_offline），不再无限自动重试；用户点「重新连接」再开窗口。
                stoppedByManualWindow = true
                reconnectTimer = null
                delay = 0L
                attempt = reconnectAttempt
            } else {
                stoppedByKeepaliveWindow = false
                delay = RelayLogic.nextBackoffDelay(reconnectAttempt, random)
                // 窗口内保持退避重试；下一次尝试不排到窗口终点之后（到点即回 offline）。
                val remaining = reconnectWindowUntilMs - now
                if (remaining > 0L && delay > remaining) delay = remaining
                reconnectAttempt++
                attempt = reconnectAttempt
            }
            if (stoppedByKeepaliveWindow || stoppedByManualWindow) {
                reconnectTimer = null
            } else {
                reconnectTimer = scheduler.schedule({
                    synchronized(lock) { reconnectTimer = null }
                    if (synchronized(lock) { manualClose || terminalStopped }) return@schedule
                    // 手动重连窗口可能在等待退避期间到期（delay 已钳到窗口终点）：到期直接回 offline，不再尝试。
                    val manualWindowExpired = synchronized(lock) {
                        keepaliveMode == com.dshmobile.app.model.KeepaliveLogic.MODE_OFF &&
                            !com.dshmobile.app.model.ReconnectLogic.reconnectWindowActive(nowMs(), reconnectWindowUntilMs)
                    }
                    if (manualWindowExpired) {
                        diag("reconnect", "relay_offline", 0)
                        setOfflineIfCurrent(scheduledGen, "relay_offline")
                        return@schedule
                    }
                    openSocket()
                }, delay, TimeUnit.MILLISECONDS)
            }
        }
        if (stoppedByKeepaliveWindow) {
            // 档位窗口耗尽：停止自动重连（诚实呈现 offline_idle，不伪装在线）；前台回到 App 重置窗口。
            diag("reconnect", "offline_idle", 0)
            setState("offline", "offline_idle")
            return
        }
        if (stoppedByManualWindow) {
            // 无手动窗口（或窗口已过）的普通断连：明确 offline（不伪装在连，也不自动重试）。
            diag("reconnect", "relay_offline", 0)
            setOfflineIfCurrent(scheduledGen, "relay_offline")
            return
        }
        diag("reconnect", "scheduled", 0)
        // 与 close()/enterTerminal()/新 connect 的 generation++ 原子判定：若在调度与上报之间已被手动关闭/
        // 终态/替换连接，则不再把状态写成 reconnecting（修复 server close 与 close() 竞态导致的手动关闭后残留
        // reconnecting；不改变既有重连/退避/状态契约）。
        setReconnectingIfCurrent(scheduledGen, attempt, delay)
    }

    /** 仅当连接代次仍有效（未被 close/enterTerminal/新 connect 替换）时写 offline；用于手动窗口到期/无窗口回离线。 */
    private fun setOfflineIfCurrent(expectedGen: Int, detail: String) {
        var cb: Callbacks? = null
        synchronized(lock) {
            if (manualClose || terminalStopped || generation != expectedGen) return
            state = "offline"
            cb = callbacks
        }
        cb?.onState("offline", detail)
    }

    private fun setReconnectingIfCurrent(expectedGen: Int, attempt: Int, delay: Long) {
        var cb: Callbacks? = null
        synchronized(lock) {
            if (manualClose || terminalStopped || generation != expectedGen) return
            state = "reconnecting"
            cb = callbacks
        }
        cb?.onState("reconnecting", "attempt $attempt in ${delay}ms")
    }

    private fun setState(newState: String, detail: String) {
        state = newState
        val cb = synchronized(lock) { callbacks }
        cb.onState(newState, detail)
    }

    private fun diag(event: String, result: String, bytes: Int) {
        val cb = synchronized(lock) { callbacks }
        cb.onDiag(event, result, bytes)
    }

    /** 手动关闭：停止重连/看门狗、作废当前 generation 与串行队列；不触发 onClose。 */
    fun close() {
        val old: WebSocket?
        synchronized(lock) {
            manualClose = true
            terminalStopped = false
            authenticated = false
            reconnectWindowUntilMs = 0L
            old = ws
            ws = null
            generation++
        }
        stopWatchdog()
        clearReconnectTimer()
        pairSendQueue.reset()
        old?.close(1000, "manual")
        setState("disconnected", "manual")
    }

    companion object {
        /** 设备通道启用 25s 客户端 WS ping；配对通道 pingInterval=0（不产生任何多余应用帧）。 */
        fun defaultClientFactory(): (Boolean) -> OkHttpClient {
            val base = OkHttpClient.Builder()
                .connectTimeout(15, TimeUnit.SECONDS)
                .writeTimeout(15, TimeUnit.SECONDS)
                .retryOnConnectionFailure(true)
                .build()
            val device = base.newBuilder().pingInterval(RelayLogic.HEARTBEAT_INTERVAL_MS, TimeUnit.MILLISECONDS).build()
            val pair = base.newBuilder().pingInterval(0, TimeUnit.MILLISECONDS).build()
            return { isDevice -> if (isDevice) device else pair }
        }

        fun defaultScheduler(): ScheduledExecutorService =
            Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "dsh-relay-timer").apply { isDaemon = true }
            }
    }
}
