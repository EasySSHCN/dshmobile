package com.dshmobile.app.net

import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.relay.LanUrlPolicy
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

data class LanProbeResult(
    val ok: Boolean,
    val rttMs: Long,
    val reason: String,
    /** 探测永不发送 device.hello/token/业务帧（恒 false；测试断言用）。 */
    val helloSent: Boolean = false,
)

interface LanProbeClient {
    fun probe(
        url: String,
        pin: String,
        timeoutMs: Long = LanTransportLogic.PROBE_TIMEOUT_MS,
    ): CompletableFuture<LanProbeResult>
}

/**
 * LAN 可达性探测（无 token 暴露）：TLS（pin 校验）+ HTTP/1.1 WebSocket 升级 + **WebSocket ping/pong**
 * 测 RTT；全程 ≤2s；不发送 device.hello、不带 token、不发业务帧、不传大流量。
 *
 * 说明：OkHttp 公共 API 不暴露发送/接收 WS ping 帧，因此本探测使用 [SSLSocketFactory]（[LanPinnedTls]
 * 同一 pin TrustManager）+ 最小 RFC6455 握手自行发送 masked ping 并等待同 payload pong；握手后再用
 * [LanPinnedHostnameVerifier] 二次核对 pin。bridge 使用 `ws` 库会自动回 pong（隔离栈测试用 MockWebServer
 * 的 RealWebSocket 同样自动回 pong，见单测）。任何失败只返回原因码，不泄露证书/指纹。
 */
class LanWsPingProbe(
    private val socketFactoryFor: (String) -> SSLSocketFactory = { pin -> LanPinnedTls.socketFactory(pin) },
    private val worker: ExecutorService = defaultWorker(),
    private val timer: ScheduledExecutorService = defaultTimer(),
    private val random: SecureRandom = SecureRandom(),
    /** 生产 = 独立 LAN URL 规则；JVM 单测可注入以探测 MockWebServer 回环测试端点。 */
    private val urlValidator: (String) -> Boolean = { url -> LanUrlPolicy.isLanDirectUrl(url) },
) : LanProbeClient {
    private data class Target(val host: String, val port: Int, val path: String, val hostHeader: String)

    override fun probe(url: String, pin: String, timeoutMs: Long): CompletableFuture<LanProbeResult> {
        val future = CompletableFuture<LanProbeResult>()
        if (!urlValidator(url)) {
            future.complete(LanProbeResult(false, 0, "url_invalid"))
            return future
        }
        if (!LanTransportLogic.isValidLanCertFp(pin)) {
            future.complete(LanProbeResult(false, 0, "pin_invalid"))
            return future
        }
        val target = parseTarget(url)
        if (target == null) {
            future.complete(LanProbeResult(false, 0, "url_invalid"))
            return future
        }
        val budget = timeoutMs.coerceIn(1L, LanTransportLogic.PROBE_TIMEOUT_MS)
        val normalizedPin = LanTransportLogic.normalizeFingerprint(pin)
        val done = AtomicBoolean(false)
        val socketRef = AtomicReference<SSLSocket?>(null)

        fun finish(result: LanProbeResult) {
            if (done.compareAndSet(false, true)) {
                try { socketRef.get()?.close() } catch (_: Exception) {}
                future.complete(result)
            }
        }

        val timeoutTask = timer.schedule({ finish(LanProbeResult(false, 0, "probe_timeout")) }, budget, TimeUnit.MILLISECONDS)
        future.whenComplete { _, _ -> timeoutTask.cancel(false) }
        try {
            worker.execute {
                try {
                    runProbe(target, normalizedPin, budget, socketRef) { result -> finish(result) }
                } catch (_: SocketTimeoutException) {
                    finish(LanProbeResult(false, 0, "probe_timeout"))
                } catch (_: javax.net.ssl.SSLException) {
                    finish(LanProbeResult(false, 0, "tls_error"))
                } catch (_: Exception) {
                    finish(LanProbeResult(false, 0, "connect_failed"))
                }
            }
        } catch (_: Exception) {
            finish(LanProbeResult(false, 0, "probe_rejected"))
        }
        return future
    }

    private fun runProbe(
        target: Target,
        pin: String,
        budgetMs: Long,
        socketRef: AtomicReference<SSLSocket?>,
        finish: (LanProbeResult) -> Unit,
    ) {
        val deadline = System.nanoTime() + budgetMs * 1_000_000L
        fun remainingMs(): Int = ((deadline - System.nanoTime()) / 1_000_000L).coerceAtLeast(1L).toInt()

        val factory = socketFactoryFor(pin)
        val socket = factory.createSocket() as SSLSocket
        socketRef.set(socket)
        socket.soTimeout = remainingMs()
        socket.connect(InetSocketAddress(target.host, target.port), remainingMs())
        socket.soTimeout = remainingMs()
        socket.startHandshake()
        if (!LanPinnedHostnameVerifier(pin).verify(target.host, socket.session)) {
            finish(LanProbeResult(false, 0, "lan_pin_mismatch"))
            return
        }
        val out = socket.outputStream
        val input = socket.inputStream
        // HTTP/1.1 WebSocket 升级（无 token、无 cookie）
        val keyBytes = ByteArray(16).also { random.nextBytes(it) }
        val key = Base64.getEncoder().encodeToString(keyBytes)
        val request = "GET ${target.path} HTTP/1.1\r\n" +
            "Host: ${target.hostHeader}\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Key: $key\r\n" +
            "Sec-WebSocket-Version: 13\r\n\r\n"
        out.write(request.toByteArray(Charsets.US_ASCII))
        out.flush()
        socket.soTimeout = remainingMs()
        val header = readHttpHeader(input) ?: run {
            finish(LanProbeResult(false, 0, "upgrade_failed"))
            return
        }
        // m-04：按 RFC6455 校验 101 状态行 + Upgrade/Connection + Sec-WebSocket-Accept（SHA-1(key+GUID)）
        val headerLines = header.split("\r\n")
        val statusLine = headerLines.firstOrNull() ?: ""
        if (!statusLine.startsWith("HTTP/1.1 101")) {
            finish(LanProbeResult(false, 0, "upgrade_rejected"))
            return
        }
        val headers = HashMap<String, String>()
        for (line in headerLines.drop(1)) {
            val idx = line.indexOf(':')
            if (idx <= 0) continue
            val name = line.substring(0, idx).trim().lowercase()
            val value = line.substring(idx + 1).trim()
            headers[name] = value
        }
        val upgrade = headers["upgrade"]?.lowercase() ?: ""
        val connection = headers["connection"]?.lowercase() ?: ""
        val accept = headers["sec-websocket-accept"] ?: ""
        if (!upgrade.contains("websocket") || !connection.contains("upgrade") || accept != webSocketAccept(key)) {
            finish(LanProbeResult(false, 0, "upgrade_rejected"))
            return
        }
        // WS ping（8B masked payload）→ 等同 payload pong；RTT = ping 发出到 pong 收到
        val payload = ByteArray(8).also { random.nextBytes(it) }
        val pingAt = System.nanoTime()
        writeClientFrame(out, 0x9, payload)
        while (true) {
            socket.soTimeout = remainingMs()
            val frame = readFrame(input) ?: run {
                finish(LanProbeResult(false, 0, "probe_closed"))
                return
            }
            val opcode = frame.first
            val body = frame.second
            when (opcode) {
                0xA -> {
                    if (body.contentEquals(payload)) {
                        val rtt = ((System.nanoTime() - pingAt) / 1_000_000L).coerceAtLeast(0L)
                        finish(LanProbeResult(true, rtt, "ok", helloSent = false))
                    } else {
                        finish(LanProbeResult(false, 0, "pong_mismatch"))
                    }
                    return
                }
                0x8 -> {
                    finish(LanProbeResult(false, 0, "probe_closed"))
                    return
                }
                0x9 -> {
                    // 服务端 ping：按 RFC6455 回 pong（不暴露任何数据）
                    writeClientFrame(out, 0xA, body)
                }
                else -> {
                    // 忽略服务端消息；探测不应收到业务帧，超过 64KiB 直接失败
                    if (body.size > 65536) {
                        finish(LanProbeResult(false, 0, "probe_frame_too_large"))
                        return
                    }
                }
            }
        }
    }

    private fun parseTarget(url: String): Target? {
        val rest = url.removePrefix("wss://")
        val slash = rest.indexOf('/')
        val authority = if (slash >= 0) rest.substring(0, slash) else rest
        val path = if (slash >= 0) rest.substring(slash) else "/"
        if (authority.startsWith("[")) {
            val close = authority.indexOf(']')
            if (close < 0) return null
            val host = authority.substring(1, close)
            if (close + 2 > authority.length || authority[close + 1] != ':') return null
            val port = authority.substring(close + 2).toIntOrNull() ?: return null
            return Target(host, port, path, "[$host]:$port")
        }
        val colon = authority.lastIndexOf(':')
        if (colon < 0) return null
        val host = authority.substring(0, colon)
        val port = authority.substring(colon + 1).toIntOrNull() ?: return null
        return Target(host, port, path, "$host:$port")
    }

    private fun readHttpHeader(input: InputStream): String? {
        val buf = ByteArray(8192)
        var len = 0
        while (len < buf.size) {
            val b = input.read()
            if (b < 0) return null
            buf[len++] = b.toByte()
            if (len >= 4 && buf[len - 4] == '\r'.code.toByte() && buf[len - 3] == '\n'.code.toByte() &&
                buf[len - 2] == '\r'.code.toByte() && buf[len - 1] == '\n'.code.toByte()
            ) {
                return String(buf, 0, len, Charsets.ISO_8859_1)
            }
        }
        return null
    }

    private fun writeClientFrame(out: OutputStream, opcode: Int, payload: ByteArray) {
        if (payload.size > 125) throw IllegalArgumentException("probe frame too large")
        out.write(0x80 or (opcode and 0x0F))
        out.write(0x80 or payload.size)
        val mask = ByteArray(4).also { random.nextBytes(it) }
        out.write(mask)
        val masked = ByteArray(payload.size)
        for (i in payload.indices) masked[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
        out.write(masked)
        out.flush()
    }

    /** 读一帧（服务端帧不带 mask）；返回 (opcode, payload)。 */
    private fun readFrame(input: InputStream): Pair<Int, ByteArray>? {
        val b0 = input.read()
        if (b0 < 0) return null
        val b1 = input.read()
        if (b1 < 0) return null
        val opcode = b0 and 0x0F
        val masked = (b1 and 0x80) != 0
        var length = (b1 and 0x7F).toLong()
        if (length == 126L) {
            val hi = input.read(); val lo = input.read()
            if (hi < 0 || lo < 0) return null
            length = ((hi shl 8) or lo).toLong()
        } else if (length == 127L) {
            var v = 0L
            for (i in 0 until 8) {
                val b = input.read()
                if (b < 0) return null
                v = (v shl 8) or b.toLong()
            }
            length = v
        }
        if (length < 0 || length > 1_048_576L) return null
        val maskKey = if (masked) readFully(input, 4) ?: return null else null
        val payload = readFully(input, length.toInt()) ?: return null
        if (maskKey != null) {
            for (i in payload.indices) payload[i] = (payload[i].toInt() xor maskKey[i % 4].toInt()).toByte()
        }
        return Pair(opcode, payload)
    }

    private fun readFully(input: InputStream, n: Int): ByteArray? {
        val out = ByteArray(n)
        var off = 0
        while (off < n) {
            val r = input.read(out, off, n - off)
            if (r < 0) return null
            off += r
        }
        return out
    }

    companion object {
        private const val WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

        /** RFC6455 Sec-WebSocket-Accept = base64(SHA1(key + GUID))；公开供单测锁定已知向量。 */
        fun webSocketAccept(key: String): String {
            val digest = MessageDigest.getInstance("SHA-1")
                .digest((key + WS_GUID).toByteArray(Charsets.US_ASCII))
            return Base64.getEncoder().encodeToString(digest)
        }

        fun defaultWorker(): ExecutorService = Executors.newSingleThreadExecutor { r ->
            Thread(r, "dsh-lan-probe").apply { isDaemon = true }
        }

        fun defaultTimer(): ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "dsh-lan-probe-timer").apply { isDaemon = true }
        }
    }
}
