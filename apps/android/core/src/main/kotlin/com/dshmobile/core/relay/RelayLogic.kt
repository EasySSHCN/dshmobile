package com.dshmobile.core.relay

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.crypto.utf8
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import java.util.ArrayDeque
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executor

/**
 * 中继传输层纯逻辑（移植自 Harmony apps/harmony/entry/src/main/ets/services/RelayLogic.ets）。
 *
 * 对齐依据（只读）：
 *  - DshMobile/packages/relay/README.md §2.2/§2.4/§2.5 与 src/relay.ts
 *  - DshMobile/packages/relay/src/types.ts（safeId `/^[A-Za-z0-9_-]{4,128}$/`，
 *    safeTokenString `/^[A-Za-z0-9._~-]{1,256}$/`）
 *  - DshMobile/packages/relay/src/crypto.ts（relay token 哈希 =
 *    base64url(SHA-256("dsh-mobile/v1|relay-token|" || raw32B))）
 *
 * 结论：
 *  - 设备通道首帧 `{v:1,t:"device.hello",deviceId,token}`；成功回 `{v:1,t:"device.welcome",deviceId}`。
 *  - 配对通道首帧可用 `{v:1,t:"pair.hello",pairingId}`（仅 pairingId，被中继消费，不转交桥接）。
 *  - 中继心跳是 WebSocket 协议层 ping/pong（服务端 25s ping，连续 2 次无 pong terminate），
 *    不是 JSON 帧；设备认证后只允许 e2e / ctrl / hs 三种应用帧，发 `{"v":1,"t":"ping"}`
 *    会被中继拒绝并计入限流桶 —— 因此 APP 不发应用层 ping。
 */
object RelayLogic {
    const val WS_PATH_DEVICE = "/v1/ws/device"
    const val WS_PATH_PAIR = "/v1/ws/pair"

    /** 中继服务端 ws ping 间隔 25s（relay limits.heartbeatIntervalMs）。 */
    const val HEARTBEAT_INTERVAL_MS = 25_000L
    /** 客户端主动 WS ping 后等待 pong 的超时（Harmony API 21+ pongTimeout；必须 ≤ pingInterval）。 */
    const val PONG_TIMEOUT_MS = 10_000L
    /** 中继认证后无应用帧 120s 以 1001 关闭（ping/pong 不续期空闲计时）。 */
    const val IDLE_TIMEOUT_MS = 120_000L
    /** 客户端兜底：超过该时长无任何入站帧即认为链路僵死，主动关闭并按退避重连。 */
    const val CLIENT_STALE_GUARD_MS = IDLE_TIMEOUT_MS + 15_000L
    /** 中继 10s 内必须收到认证首帧，否则 1008 关闭。 */
    const val AUTH_TIMEOUT_MS = 10_000L
    const val RETRY_BASE_MS = 1_000L
    const val WS_RECONNECT_MAX_MS = 30_000L
    const val WATCHDOG_INTERVAL_MS = 5_000L

    val ALLOWED_DEVICE_FRAME_TYPES = setOf("e2e", "ctrl", "hs")
    val ALLOWED_PAIR_FRAME_TYPES = setOf("pair", "e2e")

    fun isAllowedRelayDeviceFrameType(t: String): Boolean = t in ALLOWED_DEVICE_FRAME_TYPES
    fun isAllowedRelayPairFrameType(t: String): Boolean = t in ALLOWED_PAIR_FRAME_TYPES

    /** 仅设备通道启用客户端 WS 心跳；配对通道禁用（保持零多余应用帧）。 */
    fun shouldEnableClientHeartbeat(role: String): Boolean = role == "device"

    /** 仅设备通道启用 135s 僵死看门狗；配对连接由 offer TTL 与服务端心跳管理。 */
    fun shouldEnableLinkWatchdog(role: String): Boolean = role == "device"

    /**
     * 配对阶段可忽略的瞬态 relay error（不置 pairingState=failed）：
     * invalid_argument / rate_limited / peer_offline / internal。
     * 其余（not_found/unauthenticated/forbidden/conflict/too_large/version_unsupported）为致命。
     */
    fun isTransientPairRelayError(code: String): Boolean =
        code == "invalid_argument" || code == "rate_limited" || code == "peer_offline" || code == "internal"

    /** 重连也无法恢复的终态关闭码：1008 认证失败、4000 同设备新连接顶替、4001 设备被删除/吊销。 */
    fun isTerminalRelayCloseCode(code: Int): Boolean = code == 1008 || code == 4000 || code == 4001

    /** 需停止自动重连的中继错误码。 */
    fun isTerminalRelayErrorCode(code: String): Boolean =
        code == "unauthenticated" || code == "forbidden" || code == "conflict"

    /**
     * 重连退避：min(30s, 1s * 2^attempt) ±20% 抖动（对齐 bridge computeBackoffDelay）。
     * attempt 仅在认证成功（device.welcome）时归零；attempt 夹在 [0, 20]。
     */
    fun nextBackoffDelay(attempt: Int, random: () -> Double): Long {
        val safeAttempt = attempt.coerceIn(0, 20)
        val raw = minOf(WS_RECONNECT_MAX_MS.toDouble(), RETRY_BASE_MS.toDouble() * Math.pow(2.0, safeAttempt.toDouble()))
        val r = random().coerceIn(0.0, 1.0)
        val jitter = raw * 0.2 * (r * 2.0 - 1.0)
        return maxOf(0L, Math.round(minOf(WS_RECONNECT_MAX_MS.toDouble(), raw + jitter)))
    }

    /** 客户端链路僵死判定（超过 CLIENT_STALE_GUARD_MS 未收到任何入站帧）。 */
    fun isClientLinkStale(lastInboundAt: Long, nowMs: Long): Boolean =
        lastInboundAt > 0 && nowMs - lastInboundAt > CLIENT_STALE_GUARD_MS

    /**
     * 中继基础地址归一化（对齐 Harmony Protocol.ets relayBaseUrl）：
     *  - QR 的 relay 可能是完整配对地址（.../v1/ws/pair）
     *  - 也可能是基础地址（wss://host 或带路径前缀，如 wss://relay.../dsh-mobile/v1/ws）
     * 两种都剥离到 base 后追加固定路径，避免把基础地址直接当业务端点。
     */
    fun relayBaseUrl(relay: String): String {
        var base = relay
        while (base.endsWith("/")) base = base.dropLast(1)
        if (base.endsWith(WS_PATH_PAIR)) {
            base = base.dropLast(WS_PATH_PAIR.length)
        } else if (base.endsWith(WS_PATH_DEVICE)) {
            base = base.dropLast(WS_PATH_DEVICE.length)
        }
        return base
    }

    /** 由二维码里的 relay 地址推出配对通道 URL（/v1/ws/pair）。 */
    fun pairEndpointFromRelay(relay: String): String = relayBaseUrl(relay) + WS_PATH_PAIR

    /** 由二维码/已配对记录的 relay 地址推出设备业务通道 URL（/v1/ws/device）。 */
    fun deviceEndpointFromPairing(relay: String): String = relayBaseUrl(relay) + WS_PATH_DEVICE

    /** 32 字节无填充 base64url 的规范字符数：ceil(32 * 4 / 3) = 43。 */
    const val RELAY_TOKEN_CHARS = 43
    private val TOKEN_RE = Regex("^[A-Za-z0-9_-]{43}$")
    private val ID22_RE = Regex("^[A-Za-z0-9_-]{22}$")

    /**
     * 解码并校验 canonical relayToken：256bit（32B）无填充 base64url，43 字符，
     * 合法字符集 [A-Za-z0-9_-]，解码后 32B 且重编码逐字一致（拒绝非规范尾比特）。
     * 不合法抛 ProtocolException("relay_token_invalid", "relayToken")。
     */
    fun decodeCanonicalRelayToken(token: String): ByteArray {
        if (token.length != RELAY_TOKEN_CHARS || !TOKEN_RE.matches(token)) {
            throw ProtocolException("relay_token_invalid", "relayToken")
        }
        val raw = try {
            B64Url.decode(token, expectedBytes = 32, field = "relayToken")
        } catch (_: ProtocolException) {
            throw ProtocolException("relay_token_invalid", "relayToken")
        }
        if (raw.size != 32 || B64Url.encode(raw) != token) {
            throw ProtocolException("relay_token_invalid", "relayToken")
        }
        return raw
    }

    fun isCanonicalRelayToken(token: String): Boolean = try {
        decodeCanonicalRelayToken(token)
        true
    } catch (_: ProtocolException) {
        false
    }

    /** 持久化形状：canonical token 的 43 个 ASCII 字节（不是解码后的 32 字节）。 */
    fun encodeRelayTokenStorage(token: String): ByteArray {
        decodeCanonicalRelayToken(token)
        return token.toByteArray(Charsets.US_ASCII)
    }

    /** 从存储字节还原 canonical token；长度/字符/规范编码任一不符返回 ''（不抛错）。 */
    fun decodeRelayTokenStorage(bytes: ByteArray?): String {
        if (bytes == null || bytes.size != RELAY_TOKEN_CHARS) return ""
        for (b in bytes) {
            if (b < 0x21 || b > 0x7e) return ""
        }
        val token = String(bytes, Charsets.US_ASCII)
        return if (isCanonicalRelayToken(token)) token else ""
    }

    /** 设备通道首帧 `{"v":1,"t":"device.hello","deviceId":"...","token":"..."}`；token 只在 TLS 内发送，不落日志。 */
    fun buildDeviceHelloFrame(deviceId: String, token: String): String {
        if (!ID22_RE.matches(deviceId)) throw ProtocolException("schema_invalid", "device.hello.deviceId")
        if (!isCanonicalRelayToken(token)) throw ProtocolException("relay_token_invalid", "device.hello.token")
        return MiniJson.stringify(jsonObject {
            put("v", 1)
            put("t", "device.hello")
            put("deviceId", deviceId)
            put("token", token)
        })
    }

    /** 配对通道首帧 `{"v":1,"t":"pair.hello","pairingId":"..."}`（中继消费，不转交桥接）。 */
    fun buildPairHelloFrame(pairingId: String): String {
        if (!ID22_RE.matches(pairingId)) throw ProtocolException("schema_invalid", "pair.hello.pairingId")
        return MiniJson.stringify(jsonObject {
            put("v", 1)
            put("t", "pair.hello")
            put("pairingId", pairingId)
        })
    }

    fun parseObjectOrNull(text: String): JsonObject? = try {
        MiniJson.parse(text) as? JsonObject
    } catch (_: Exception) {
        null
    }

    fun frameTypeOf(text: String): String = ((parseObjectOrNull(text)?.get("t")) as? JsonString)?.value ?: ""

    fun isDeviceWelcomeFor(text: String, deviceId: String): Boolean {
        val obj = parseObjectOrNull(text) ?: return false
        val v = (obj["v"] as? JsonNumber)?.raw?.toLongOrNull()
        val t = (obj["t"] as? JsonString)?.value
        val d = (obj["deviceId"] as? JsonString)?.value
        return v == 1L && t == "device.welcome" && d == deviceId
    }

    /** 中继错误帧 `{v:1,t:"error",code,message,retryable,ref?,retryAfterMs?}`。 */
    data class RelayErrorFrame(
        val code: String,
        val message: String,
        val retryable: Boolean,
        val ref: String? = null,
        val retryAfterMs: Long? = null,
    )

    /** 严格校验合并解析中继错误帧；不合法抛 ProtocolException。 */
    fun parseRelayErrorFrame(text: String): RelayErrorFrame {
        val obj = parseObjectOrNull(text) ?: throw ProtocolException("schema_invalid", "relay_error")
        return validateRelayErrorFrame(obj)
    }

    fun validateRelayErrorFrame(obj: JsonObject): RelayErrorFrame {
        val allowed = setOf("v", "t", "code", "message", "retryable", "ref", "retryAfterMs")
        val required = setOf("v", "t", "code", "message", "retryable")
        if (obj.keys.any { it !in allowed }) throw ProtocolException("schema_invalid", "relay_error", "keys")
        if (required.any { it !in obj.keys }) throw ProtocolException("schema_invalid", "relay_error", "keys")
        val v = (obj["v"] as? JsonNumber)?.raw?.toLongOrNull()
        if (v != 1L) throw ProtocolException("version_unsupported", "relay_error.v")
        if ((obj["t"] as? JsonString)?.value != "error") throw ProtocolException("schema_invalid", "relay_error.t")
        val code = (obj["code"] as? JsonString)?.value
            ?: throw ProtocolException("schema_invalid", "relay_error.code")
        if (code.isEmpty() || code.length > 64) throw ProtocolException("schema_invalid", "relay_error.code")
        val message = (obj["message"] as? JsonString)?.value
            ?: throw ProtocolException("schema_invalid", "relay_error.message")
        if (message.toByteArray(Charsets.UTF_8).size > 256) {
            throw ProtocolException("schema_invalid", "relay_error.message")
        }
        val retryable = (obj["retryable"] as? JsonBoolean)?.value
            ?: throw ProtocolException("schema_invalid", "relay_error.retryable")
        var ref: String? = null
        (obj["ref"] as? JsonString)?.let {
            if (it.value.length > 128) throw ProtocolException("schema_invalid", "relay_error.ref")
            ref = it.value
        }
        var retryAfterMs: Long? = null
        obj["retryAfterMs"]?.let { value ->
            val raw = (value as? JsonNumber)?.raw?.toLongOrNull()
                ?: throw ProtocolException("schema_invalid", "relay_error.retryAfterMs")
            if (raw < 1 || raw > 24L * 60 * 60 * 1000) {
                throw ProtocolException("schema_invalid", "relay_error.retryAfterMs")
            }
            retryAfterMs = raw
        }
        return RelayErrorFrame(code, message, retryable, ref, retryAfterMs)
    }

    private val SAFE_ID_RE = Regex("^[A-Za-z0-9_-]{4,128}$")
    fun isSafeId(value: String): Boolean = SAFE_ID_RE.matches(value)

    /** 桥接↔网关控制面帧 `{v:1,t:"ctrl",step,deviceId}`（protocol §3.9）。 */
    fun buildControlFrame(step: String, deviceId: String): String {
        if (step != "device_connected" && step != "device_disconnected") {
            throw ProtocolException("schema_invalid", "ctrl.step")
        }
        if (!isSafeId(deviceId)) throw ProtocolException("schema_invalid", "ctrl.deviceId")
        return MiniJson.stringify(jsonObject {
            put("v", 1)
            put("t", "ctrl")
            put("step", step)
            put("deviceId", deviceId)
        })
    }

    /**
     * 串行发送队列（移植 Harmony RelayLogic.SerialSendQueue，纯逻辑可主机复算）。
     *
     * 缺陷背景（Harmony 测试设备 测试轮）：webSocket.send 是异步回调 API，连续两次 send
     * （pake_confirm 191B 与 synthetic device_hello 312B）若在前一次完成回调前并发提交，
     * 原生发送完成顺序不保证，312B 可能先于 191B 到达中继/网关；网关 PairingHost.handleDeviceHello
     * 要求 state=pake_verified，早到 hello 被拒且无回帧，配对卡到 2 分钟超时。
     * 本队列保证：上一帧 send 回调完成（ok/failed）后，才调用下一帧的底层 send，
     * 从 API 层强制同连接帧顺序（device_hello 只在 pake_confirm 完成之后发出）。
     *
     * reset() 用于新连接/取消：旧连接尚未开始的排队项立即以 false 完成，不阻塞新连接；
     * 已发起但未回调的旧 send 不会阻塞 reset 后的新队列（其完成回调返回 false）。
     *
     * 线程模型：enqueue 线程安全；invoke 在本类调用方线程同步执行（调用方决定如何调度），
     * done 可从任意线程调用且只生效一次。
     */
    class SerialSendQueue(private val executor: Executor = Executor { it.run() }) {
        private class Entry(
            val epoch: Int,
            val invoke: (done: (Boolean) -> Unit) -> Unit,
            val future: CompletableFuture<Boolean>,
        )

        private val lock = Any()
        private var epoch = 0
        private var current: Entry? = null
        private val queue = ArrayDeque<Entry>()

        @Synchronized
        fun getEpoch(): Int = epoch

        /** 入队一次异步发送；Future 在底层 send 完成回调时以 true/false 结束。 */
        fun enqueue(invoke: (done: (Boolean) -> Unit) -> Unit): CompletableFuture<Boolean> {
            val future = CompletableFuture<Boolean>()
            val myEpoch: Int
            synchronized(lock) {
                myEpoch = epoch
                queue.addLast(Entry(myEpoch, invoke, future))
            }
            pump()
            return future
        }

        /** 使当前队列失效（新连接/取消）；旧排队项立即以 false 完成。 */
        fun reset() {
            val dropped = ArrayList<Entry>()
            synchronized(lock) {
                epoch++
                current = null
                while (queue.isNotEmpty()) dropped.add(queue.removeFirst())
            }
            for (e in dropped) e.future.complete(false)
            pump()
        }

        private fun pump() {
            while (true) {
                val next: Entry = synchronized(lock) {
                    if (current != null) return
                    var e = queue.pollFirst()
                    while (e != null && e.epoch != epoch) {
                        e.future.complete(false)
                        e = queue.pollFirst()
                    }
                    if (e == null) return
                    current = e
                    e
                }
                val settled = java.util.concurrent.atomic.AtomicBoolean(false)
                val done: (Boolean) -> Unit = { ok ->
                    if (settled.compareAndSet(false, true)) {
                        val result: Boolean
                        synchronized(lock) {
                            if (current === next) current = null
                            result = ok && next.epoch == epoch
                        }
                        next.future.complete(result)
                        pump()
                    }
                }
                try {
                    executor.execute { next.invoke(done) }
                } catch (_: Throwable) {
                    done(false)
                }
            }
        }
    }
}
