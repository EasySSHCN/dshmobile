package com.dshmobile.app.pairing

import com.dshmobile.app.net.RelayClient
import com.dshmobile.core.ProtocolException
import com.dshmobile.core.common.UserMessages
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.pairing.DeviceIdentity
import com.dshmobile.core.pairing.HandshakeFrames
import com.dshmobile.core.pairing.PairDeviceConfirm
import com.dshmobile.core.pairing.PairDeviceHello
import com.dshmobile.core.pairing.PairHostHello
import com.dshmobile.core.pairing.PairingDevice
import com.dshmobile.core.pairing.PairingDeviceV2
import com.dshmobile.core.pairing.PairingFinishResult
import com.dshmobile.core.pairing.PairingLogic
import com.dshmobile.core.pairing.PairingScanLogic
import com.dshmobile.core.pairing.PakeFrames
import com.dshmobile.core.pairing.PakeInvite
import com.dshmobile.core.pairing.PakeInviteV2
import com.dshmobile.core.pairing.PakeStartFrame
import com.dshmobile.core.pairing.QrPayload
import com.dshmobile.core.relay.RelayLogic
import com.dshmobile.core.relay.RelayUrlPolicy
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** 配对传输抽象（生产 = RelayClient 适配；JVM 测试 = 内存替身，可精确断言帧序）。 */
interface PairingTransport {
    interface Callbacks {
        fun onOpen()
        fun onFrame(text: String)
        fun onClosed(code: Int, reason: String)
        fun onRelayError(code: String)
    }

    fun connect(pairUrl: String, pairingId: String, callbacks: Callbacks): CompletableFuture<Unit>
    fun sendOrdered(text: String): CompletableFuture<Boolean>
    fun close()
}

/** RelayClient → PairingTransport 适配（配对通道：/v1/ws/pair + 串行发送队列）。 */
class RelayPairingTransport(private val relay: RelayClient) : PairingTransport {
    override fun connect(pairUrl: String, pairingId: String, callbacks: PairingTransport.Callbacks): CompletableFuture<Unit> =
        relay.connectPairing(pairUrl, pairingId, object : RelayClient.Callbacks {
            override fun onFrame(text: String) {
                callbacks.onFrame(text)
            }

            override fun onState(state: String, detail: String) {
                if (state == "open") callbacks.onOpen()
            }

            override fun onClose(code: Int, reason: String) {
                callbacks.onClosed(code, reason)
            }

            override fun onRelayError(code: String, message: String, retryable: Boolean, retryAfterMs: Long) {
                callbacks.onRelayError(code)
            }
        })

    override fun sendOrdered(text: String): CompletableFuture<Boolean> = relay.sendRawOrdered(text)
    override fun close() = relay.close()
}

/**
 * 配对编排（手机侧）：v1 QR 直接进 PairingDevice；v2 PAKE 邀请先走 PairingDeviceV2，
 * 成功后把 pairingSecret 作为 synthetic v1 QR 的 offer 走同一 v1 握手（device_hello/host_hello/SAS/finish/E2E）。
 *
 * 帧顺序（Harmony 窗10 修复）：
 *   - 收到 pake_verify → buildPakeConfirm → `sendOrdered(pake_confirm)` 等待 send 完成；
 *   - 完成后再构造 synthetic v1 QR → PairingDevice.buildDeviceHello → `sendOrdered(device_hello)`；
 *   - v1 确认 SAS → `sendOrdered(device_confirm)`。
 * 所有发送使用串行队列/等待完成，不并发提交；发送失败/连接切换/失败路径不重放、不自动重试。
 *
 * 安全：不打印 QR/口令/pairingSecret/密钥；失败即关闭连接（close 会 reset 队列）；
 * 过期/超时以 pairConfirmDeadlineMs = min(连接建立+110s, exp) 驱动，relay 1001 idle close 映射为超时文案。
 */
class PairingController(
    private val transport: PairingTransport,
    private val scheduler: ScheduledExecutorService = defaultScheduler(),
    private val now: () -> Long = { System.currentTimeMillis() },
    /** 仅测试/向量用：固定 v2 PAKE 的 x 标量（生产走 SecureRandom）。 */
    private val v2XScalar: ByteArray? = null,
    /** 仅测试/向量用：固定 v1 device_hello 的临时私钥/clientNonce（生产走 SecureRandom）。 */
    private val v1EphemeralPrivateKey: ByteArray? = null,
    private val v1ClientNonce: ByteArray? = null,
    /** relay URL 策略：默认 STRICT（仅 wss://）；debug-only 本地传输由 AppContainer 传入 DEBUG_LOCALHOST_WS。 */
    private val relayPolicy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
) {
    interface Callbacks {
        /** status: connecting / waiting_host / sas_ready / finishing / paired / failed / timeout；detail 给 UI 作诊断（不含秘密）。 */
        fun onStatus(status: String, detail: String) {}
        fun onSas(sas: String) {}
        fun onPaired(result: PairingFinishResult) {}
        fun onFailure(message: String) {}
        fun onTimeout() {}
        /** 网关下发 pair.confirm_policy(order=any)：顺序无关契约可用（DSMP1-03）。供上层解锁快速配对门。 */
        fun onOrderAgnosticPolicy() {}
    }

    private class StartSpec(
        val relay: String,
        val pid: String,
        val expSec: Long,
        val qrV1: QrPayload?,
        val inviteV2: PakeInviteV2?,
        val code: String?,
    )

    private val lock = Any()
    private var spec: StartSpec? = null
    private var identity: DeviceIdentity? = null
    private var callbacks: Callbacks = object : Callbacks {}
    private var v2: PairingDeviceV2? = null
    private var v1: PairingDevice? = null
    private var connectedAtMs: Long = 0
    private var deadlineMs: Long = 0
    private var deadlineTimer: ScheduledFuture<*>? = null
    private val finished = AtomicBoolean(false)
    private var sasValue: String = ""
    private var started: Boolean = false
    /** DSMP1-03：收到 pair.confirm_policy(order=any) 后为 true；device_confirm 附 confirmOrder:"any"。 */
    private var orderAgnostic: Boolean = false
    /** 网关建议的 pair.poll 间隔（confirm_policy.pollMs，缺省 1000ms）。 */
    private var pollMs: Long = 1000L
    /** 手机先确认、PC 后确认时的同 proof 幂等重发只做一次。 */
    private var confirmResent: Boolean = false
    /** 等待 PC 确认期间的 pair.poll 保活任务（只读，不交付 finish/SAS）。 */
    private var pollTask: ScheduledFuture<*>? = null
    /** 0.4.2：手机权威快速配对标志（startV1/startV2 传入；synthetic v1 device_hello 同样携带）。 */
    private var fastPairingEnabled: Boolean = false

    /** 开始配对。v1/v2 二选一；失败（过期/非法）通过 onFailure 回调（不抛出）。
     *  0.4.2：fastPairing=true（FastPairingAutoConfirm 设置开启）→ 握手帧携带手机权威标志。 */
    fun startV1(qr: QrPayload, identity: DeviceIdentity, callbacks: Callbacks, fastPairing: Boolean = false) {
        synchronized(lock) {
            // 已取消/已结束（含异步启动前被 cancel）时不再启动，避免取消后仍联网/发包。
            if (started || finished.get()) return
            started = true
            this.spec = StartSpec(qr.relay, qr.pid, qr.exp, qr, null, null)
            this.identity = identity
            this.callbacks = callbacks
            this.fastPairingEnabled = fastPairing
        }
        if (qr.exp <= Math.floorDiv(now(), 1000L)) {
            fail("配对已过期，请在电脑端重新生成")
            return
        }
        val device = try {
            PairingDevice(qr, identity, now = now, ephemeralPrivateKey = v1EphemeralPrivateKey, clientNonce = v1ClientNonce, fastPairing = fastPairing)
        } catch (e: ProtocolException) {
            fail(UserMessages.userMessageFor(e.code)); return
        }
        val hello: PairDeviceHello = try {
            device.buildDeviceHello()
        } catch (e: ProtocolException) {
            fail(UserMessages.userMessageFor(e.code)); return
        }
        synchronized(lock) { v1 = device }
        connect(RelayLogic.pairEndpointFromRelay(qr.relay), qr.pid) { hello.toJsonString() }
    }

    fun startV2(invite: PakeInviteV2, code: String?, identity: DeviceIdentity, callbacks: Callbacks, fastPairing: Boolean = false) {
        synchronized(lock) {
            // 已取消/已结束（含异步启动前被 cancel）时不再启动，避免取消后仍联网/发包。
            if (started || finished.get()) return
            started = true
            this.spec = StartSpec(invite.relay, invite.pid, invite.exp, null, invite, code)
            this.identity = identity
            this.callbacks = callbacks
            this.fastPairingEnabled = fastPairing
        }
        if (invite.exp <= Math.floorDiv(now(), 1000L)) {
            fail("配对邀请已过期，请在电脑端重新生成"); return
        }
        val dev = try {
            PairingDeviceV2(invite, code ?: invite.code, now, v2XScalar, relayPolicy)
        } catch (e: ProtocolException) {
            fail(UserMessages.userMessageFor(e.code)); return
        }
        val startFrame: PakeStartFrame = try {
            dev.buildPakeStart()
        } catch (e: ProtocolException) {
            fail(UserMessages.userMessageFor(e.code)); return
        }
        synchronized(lock) { v2 = dev }
        connect(RelayLogic.pairEndpointFromRelay(invite.relay), invite.pid) { PakeFrames.toJsonString(startFrame) }
    }

    private fun connect(pairUrl: String, pid: String, firstFrame: () -> String) {
        if (finished.get()) return
        cb().onStatus("connecting", "")
        val transportCallbacks = object : PairingTransport.Callbacks {
            override fun onOpen() {
                if (finished.get()) return
                // 连接建立：pair.hello 已由 RelayClient 入队；首帧（pake_start / device_hello）排在它之后串行发送
                synchronized(lock) {
                    connectedAtMs = now()
                    val s = spec
                    if (s != null) deadlineMs = PairingLogic.pairConfirmDeadlineMs(connectedAtMs, s.expSec)
                    scheduleDeadlineLocked()
                }
                val first = try {
                    firstFrame()
                } catch (e: ProtocolException) {
                    fail(UserMessages.userMessageFor(e.code)); return
                }
                cb().onStatus("waiting_host", "")
                transport.sendOrdered(first).whenComplete { ok, err ->
                    if (!ok || err != null) fail("发送配对请求失败：电脑端离线或连接已断开")
                }
            }

            override fun onFrame(text: String) {
                try {
                    handleFrame(text)
                } catch (e: ProtocolException) {
                    fail(pairingErrorMessage(e))
                } catch (e: Exception) {
                    fail("配对失败，请重试")
                }
            }

            override fun onClosed(code: Int, reason: String) {
                if (finished.get()) return
                if (PairingLogic.isPairIdleClose(code, reason)) {
                    timeout()
                } else {
                    fail(UserMessages.userMessageFor("peer_offline"))
                }
            }

            override fun onRelayError(code: String) {
                // 瞬态错误（invalid_argument/rate_limited/peer_offline/internal）不置失败；其余致命
                if (!RelayLogic.isTransientPairRelayError(code)) {
                    fail(UserMessages.userMessageFor(code))
                }
            }
        }
        try {
            transport.connect(pairUrl, pid, transportCallbacks).whenComplete { _, err ->
                if (err != null) fail(UserMessages.userMessageFor("peer_offline"))
            }
        } catch (e: Exception) {
            fail(UserMessages.userMessageFor("peer_offline"))
        }
    }

    private fun pairingErrorMessage(e: ProtocolException): String = when (e.code) {
        "pairing_bad_qr", "pairing_state", "schema_invalid" -> "配对校验失败，请重试"
        // P-08：错误口令时第一帧 pake_verify.confirmV 本地校验失败（pairing_bad_proof），
        // 网关/协议不会收到 pake_confirm 因而没有 pake_error；文案对齐 Harmony AppStore
        //（pairing_bad_proof）→ PairPage 再经 pairFailureDisplay 加“配对失败：”前缀。
        // 不伪造剩余次数（本地失败不扣次数，受既有协议约束）。
        "pairing_bad_proof" -> "口令错误或电脑端身份校验失败，请核对 8 位口令后重试"
        "host_fingerprint_mismatch" -> "电脑指纹不匹配，已中止配对"
        "pairing_expired" -> "配对邀请已过期，请在电脑端重新生成"
        else -> UserMessages.userMessageFor(e.code)
    }

    private fun handleFrame(text: String) {
        if (finished.get()) return
        val s = spec ?: return
        val obj = RelayLogic.parseObjectOrNull(text) ?: return
        val t = (obj["t"] as? JsonString)?.value ?: return
        val step = (obj["step"] as? JsonString)?.value ?: ""
        if (t == "pair" && step == "pake_verify") {
            val dev = synchronized(lock) { v2 } ?: return
            val frame = PakeFrames.parseVerify(MiniJson.parse(text))
            dev.receivePakeVerify(frame)
            val confirm = try {
                dev.buildPakeConfirm()
            } catch (e: ProtocolException) {
                fail(pairingErrorMessage(e)); return
            }
            cb().onStatus("finishing", "pake_confirm")
            // 关键顺序：先等 pake_confirm 发送完成，再提交 synthetic v1 device_hello
            transport.sendOrdered(PakeFrames.toJsonString(confirm)).whenComplete { ok, err ->
                if (!ok || err != null) {
                    fail("发送配对请求失败：电脑端离线或连接已断开"); return@whenComplete
                }
                try {
                    startV1AfterPake(dev, s)
                } catch (e: ProtocolException) {
                    fail(pairingErrorMessage(e))
                } catch (e: Exception) {
                    fail("配对失败，请重试")
                }
            }
            return
        }
        if (t == "pair" && step == "pake_error") {
            val dev = synchronized(lock) { v2 }
            val frame = PakeFrames.parseError(MiniJson.parse(text))
            if (dev != null) {
                dev.receivePakeError(frame) // pairingId 不匹配时不改状态、不失败
                if (frame.pairingId != s.pid) return
            } else if (frame.pairingId != s.pid) {
                return
            }
            fail(PairingLogic.pakeErrorUserMessage(frame.reason.wire, frame.attemptsRemaining))
            return
        }
        if (t == "pair" && step == "host_hello") {
            val device = synchronized(lock) { v1 } ?: return
            val hostHello: PairHostHello = HandshakeFrames.parsePairHostHello(text)
            val sas = device.receiveHostHello(hostHello)
            synchronized(lock) { sasValue = sas }
            cb().onStatus("sas_ready", "")
            cb().onSas(sas)
            return
        }
        if (t == "pair" && step == "confirm_policy") {
            // gateway 0.2.5 顺序无关契约（DSMP1-03）：order=any → device_confirm 附 confirmOrder，
            // 且手机先确认可等 PC 后确认（confirm_status → poll → 同 proof 重发）。
            val obj2 = RelayLogic.parseObjectOrNull(text) ?: return
            val pid = (obj2["pairingId"] as? JsonString)?.value
            if (pid != s.pid) return
            val order = (obj2["order"] as? JsonString)?.value
            if (order == "any") {
                synchronized(lock) {
                    orderAgnostic = true
                    val suggested = (obj2["pollMs"] as? JsonNumber)?.raw?.toLongOrNull()
                    if (suggested != null && suggested > 0) pollMs = suggested
                }
                cb().onOrderAgnosticPolicy()
            }
            return
        }
        if (t == "pair" && step == "confirm_status") {
            val obj2 = RelayLogic.parseObjectOrNull(text) ?: return
            val pid = (obj2["pairingId"] as? JsonString)?.value
            if (pid != s.pid) return
            val state = (obj2["state"] as? JsonString)?.value ?: ""
            val phoneConfirmed = (obj2["phoneConfirmed"] as? JsonBoolean)?.value == true
            val localSasConfirmed = (obj2["localSasConfirmed"] as? JsonBoolean)?.value == true
            handleConfirmStatus(state, phoneConfirmed, localSasConfirmed)
            return
        }
        if (t == "e2e") {
            val device = synchronized(lock) { v1 } ?: return
            stopPollLoop()
            val result = device.receiveFinishWire(text)
            cb().onStatus("paired", "")
            if (finished.compareAndSet(false, true)) {
                cancelDeadlineTimer()
                cb().onPaired(result)
            }
            return
        }
        // 其它帧（未知 step / 中继控制帧）忽略
    }

    /** v2 PAKE 已确认：构造 synthetic v1 QR（offer=pairingSecret），发 device_hello（必须在上一步 send 完成后调用）。 */
    private fun startV1AfterPake(dev: PairingDeviceV2, s: StartSpec) {
        val invite = s.inviteV2 ?: return
        val secret = try {
            dev.pairingSecret()
        } catch (e: ProtocolException) {
            fail(pairingErrorMessage(e)); return
        }
        val synthetic = QrPayload(
            v = 1,
            relay = invite.relay,
            pid = invite.pid,
            offer = B64Url.encode(secret),
            hostPub = invite.hostPub,
            hostFp = invite.hostFp,
            exp = invite.exp,
        )
        secret.fill(0)
        val identity = synchronized(lock) { identity } ?: return
        val device = PairingDevice(
            synthetic, identity, now = now,
            ephemeralPrivateKey = v1EphemeralPrivateKey, clientNonce = v1ClientNonce,
            fastPairing = fastPairingEnabled,
        )
        val hello = device.buildDeviceHello()
        synchronized(lock) { v1 = device }
        cb().onStatus("waiting_host", "device_hello")
        transport.sendOrdered(hello.toJsonString()).whenComplete { ok, err ->
            if (!ok || err != null) fail("发送配对请求失败：电脑端离线或连接已断开")
        }
    }

    /** 用户核对 SAS 一致后确认（或快速配对自动确认）：生成 device_confirm 并串行发送（不自动重试）。
     *  收到过 pair.confirm_policy(order=any)（gateway 0.2.5）时附 confirmOrder:"any"（DSMP1-03）；
     *  旧网关（无 confirm_policy）不附该字段，帧形状与旧版逐字节一致（回归不变）。 */
    fun confirmSas() {
        val device = synchronized(lock) { v1 } ?: return
        val withOrder = synchronized(lock) { orderAgnostic }
        val confirm: PairDeviceConfirm = try {
            device.confirmSas(if (withOrder) "any" else null)
        } catch (e: ProtocolException) {
            fail(pairingErrorMessage(e)); return
        }
        cb().onStatus("finishing", "device_confirm")
        transport.sendOrdered(confirm.toJsonString()).whenComplete { ok, err ->
            if (!ok || err != null) fail("发送配对请求失败：电脑端离线或连接已断开")
        }
    }

    /**
     * DSMP1-03 顺序无关会合：device_confirm(any) 的响应/轮询返回 confirm_status 时——
     *  - PC 已确认（state=sas_confirmed 或双端 confirmed）：用同一 deviceProof 幂等重发
     *    device_confirm(any) 触发网关 confirmSas+finish（finish 信封随后作为 e2e 帧到达）；
     *  - PC 未确认（awaiting_host_confirm）：启动 pair.poll 只读保活轮询，等待 PC 卡确认。
     *  重发只做一次；poll 不推进状态、不交付 SAS（协议契约）。
     */
    private fun handleConfirmStatus(state: String, phoneConfirmed: Boolean, localSasConfirmed: Boolean) {
        if (finished.get()) return
        if (state == "sas_confirmed" || (phoneConfirmed && localSasConfirmed)) {
            stopPollLoop()
            val alreadyResent = synchronized(lock) { confirmResent }
            if (alreadyResent) return
            val device = synchronized(lock) { v1 } ?: return
            val cached = try {
                device.cachedDeviceConfirm()
            } catch (_: Exception) {
                null
            } ?: return
            val resend = if (cached.confirmOrder == "any") cached
            else cached.copy(confirmOrder = if (synchronized(lock) { orderAgnostic }) "any" else null)
            synchronized(lock) { confirmResent = true }
            cb().onStatus("finishing", "device_confirm_resend")
            transport.sendOrdered(resend.toJsonString()).whenComplete { ok, err ->
                if (!ok || err != null) fail("发送配对请求失败：电脑端离线或连接已断开")
            }
            return
        }
        if (state == "awaiting_host_confirm") {
            // 已在手机确认，等待 PC 卡确认：保持 confirming 态（UI 状态不变），只读轮询保活。
            cb().onStatus("waiting_pc", "confirm_status")
            startPollLoop()
        }
    }

    private fun startPollLoop() {
        if (finished.get()) return
        synchronized(lock) {
            if (pollTask != null) return
            val interval = pollMs
            pollTask = scheduler.scheduleAtFixedRate({
                if (finished.get()) {
                    stopPollLoop()
                    return@scheduleAtFixedRate
                }
                val s = spec ?: return@scheduleAtFixedRate
                val pollJson = "{\"v\":1,\"t\":\"pair\",\"step\":\"poll\",\"pairingId\":\"" + s.pid + "\"}"
                try {
                    transport.sendOrdered(pollJson)
                } catch (_: Exception) {
                }
            }, 0L, interval, TimeUnit.MILLISECONDS)
        }
    }

    private fun stopPollLoop() {
        synchronized(lock) {
            pollTask?.cancel(false)
            pollTask = null
        }
    }

    fun getSas(): String = synchronized(lock) { sasValue }

    /** 当前确认截止（毫秒）：min(连接建立+110s, exp)；未连接时为 0。 */
    fun deadlineMs(): Long = synchronized(lock) { deadlineMs }

    /** 取消/页面退出：关闭连接（含 reset 串行队列）、清零临时秘密；不再回调。 */
    fun cancel() {
        if (finished.compareAndSet(false, true)) {
            cancelDeadlineTimer()
            stopPollLoop()
            try {
                transport.close()
            } catch (_: Exception) {
            }
            synchronized(lock) {
                v2?.destroy()
                v2 = null
                v1 = null
            }
        }
    }

    private fun scheduleDeadlineLocked() {
        cancelDeadlineTimer()
        val left = deadlineMs - now()
        if (left <= 0) return
        deadlineTimer = scheduler.schedule({
            if (!finished.get()) {
                timeout()
            }
        }, left, TimeUnit.MILLISECONDS)
    }

    private fun cancelDeadlineTimer() {
        synchronized(lock) {
            deadlineTimer?.cancel(false)
            deadlineTimer = null
        }
    }

    private fun timeout() {
        if (!finished.compareAndSet(false, true)) return
        cancelDeadlineTimer()
        stopPollLoop()
        try {
            transport.close()
        } catch (_: Exception) {
        }
        cb().onStatus("timeout", "")
        cb().onTimeout()
    }

    private fun fail(message: String) {
        if (!finished.compareAndSet(false, true)) return
        cancelDeadlineTimer()
        stopPollLoop()
        try {
            transport.close()
        } catch (_: Exception) {
        }
        synchronized(lock) {
            v2?.destroy()
            v2 = null
            v1 = null
        }
        cb().onStatus("failed", message)
        cb().onFailure(message)
    }

    private fun cb(): Callbacks = synchronized(lock) { callbacks }

    companion object {
        fun defaultScheduler(): ScheduledExecutorService =
            Executors.newSingleThreadScheduledExecutor { r ->
                Thread(r, "dsh-pair-timer").apply { isDaemon = true }
            }
    }
}
