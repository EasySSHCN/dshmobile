package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.crypto.RawKeyPair
import com.dshmobile.core.crypto.X25519Crypto
import com.dshmobile.core.crypto.utf8
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import com.dshmobile.core.protocol.ConnectionKeys
import com.dshmobile.core.protocol.OuterEnvelope
import com.dshmobile.core.protocol.PairingKeySchedule
import com.dshmobile.core.protocol.Role
import com.dshmobile.core.protocol.SessionChannel
import com.dshmobile.core.protocol.Transcript
import com.dshmobile.core.protocol.V1
import com.dshmobile.core.protocol.V1Keys
import java.security.SecureRandom

/**
 * 设备静态身份（X25519 原始 32B）。私钥不导出、不进入 toString/日志；
 * 生产环境私钥由 :app 的 Android Keystore AES-GCM 包裹（见 app/security），本类只在内存持有明文。
 */
class DeviceIdentity private constructor(
    val name: String,
    private val privateKeyBytes: ByteArray,
    val publicKey: ByteArray,
) {
    val deviceStaticPub: String = B64Url.encode(publicKey)

    internal fun privateKey(): ByteArray = privateKeyBytes

    fun publicKeyCopy(): ByteArray = publicKey.copyOf()

    /** 私钥副本（仅 :app 安全存储包裹/解包用；调用方负责 best-effort 清零）。 */
    fun privateKeyCopy(): ByteArray = privateKeyBytes.copyOf()

    /** 尽力清零（配对解除/轮换时调用）。 */
    fun destroy() {
        privateKeyBytes.fill(0)
        publicKey.fill(0)
    }

    override fun toString(): String = "DeviceIdentity(name=$name, pub=$deviceStaticPub)"

    companion object {
        private fun checkName(name: String) {
            val bytes = name.utf8().size
            if (bytes < 1 || bytes > PairingLimits.MAX_DEVICE_NAME_BYTES) {
                throw ProtocolException("schema_invalid", "deviceName", "string_length")
            }
        }

        /** 由 32B 私钥构造（公钥由 X25519 推导）。 */
        fun fromPrivateKey(name: String, privateKey: ByteArray): DeviceIdentity {
            checkName(name)
            if (privateKey.size != X25519Crypto.KEY_BYTES) {
                throw ProtocolException("key_invalid", "privateKey", "x25519_length")
            }
            val pub = X25519Crypto.publicFromPrivate(privateKey)
            return DeviceIdentity(name, privateKey.copyOf(), pub)
        }

        fun generate(name: String, random: SecureRandom = SecureRandom()): DeviceIdentity {
            checkName(name)
            val pair = X25519Crypto.generateKeyPair(random)
            return DeviceIdentity(name, pair.privateKey, pair.publicKey)
        }
    }
}

/** 配对 finish 载荷 `{deviceId,relayToken,hostFingerprint,deviceName}`（protocol §3.5）。 */
data class PairingPayload(
    val deviceId: String,
    val relayToken: String,
    val hostFingerprint: String,
    val deviceName: String,
)

/** 已配对设备记录（Harmony PairedDeviceRecord；relayToken 属敏感值，由 :app 的 Keystore 包裹存储）。 */
data class PairedDeviceRecord(
    val deviceId: String,
    val deviceName: String,
    val hostFingerprint: String,
    val hostStaticPub: String,
    val relayUrl: String,
    val relayToken: String,
    val relayTokenHash: String,
    val pairedAt: Long,
)

/** 配对完成结果（channel 持有 request/response 密钥副本；pairingMasterKey 可清零）。 */
class PairingFinishResult(
    val channel: SessionChannel,
    val payload: PairingPayload,
    val record: PairedDeviceRecord,
    val pairingMasterKey: ByteArray,
)

/**
 * 协议 v1 配对设备侧状态机（移植 Harmony Protocol.ets PairingDevice）：
 *
 *   created → hello_sent → awaiting_sas → sas_confirmed → completed
 *   任何校验失败 → failed（不可继续；需重新扫码/重新生成二维码）
 *
 * 流程：
 *   1. buildDeviceHello() → 生成临时 X25519 密钥 + clientNonce → device_hello（state=hello_sent）
 *   2. receiveHostHello(host_hello) → 钉住 hostPub/hostFp、派生连接密钥与配对密钥调度、
 *      校验 hostProof、得到 SAS（state=awaiting_sas）
 *   3. confirmSas() → device_confirm（deviceProof；state=sas_confirmed）
 *   4. receiveFinish(host finish e2e 信封) → 解密并校验 payload → 记录 + SessionChannel（state=completed）
 *
 * v2 路线：PAKE 成功后的 pairingSecret（16B）作为 synthetic v1 QR 的 `offer`，构造同结构
 * QrPayload 后走同一 v1 流程（device_hello/host_hello/SAS/finish/E2E 不变）。
 *
 * 测试注入口（仅测试/向量用）：ephemeralPrivateKey / clientNonce 固定；生产走 SecureRandom。
 */
class PairingDevice(
    private val qr: QrPayload,
    private val identity: DeviceIdentity,
    private val now: () -> Long = { System.currentTimeMillis() },
    private val ephemeralPrivateKey: ByteArray? = null,
    private val clientNonce: ByteArray? = null,
    private val random: SecureRandom = SecureRandom(),
    /** 0.4.2：手机权威快速配对标志（FastPairingAutoConfirm 设置开启 → 握手帧携带 fastPairing:true）。 */
    private val fastPairing: Boolean = false,
) {
    private var state: String = "created"
    private var ephemeral: RawKeyPair? = null
    private var deviceHello: PairDeviceHello? = null
    private var hostHello: PairHostHello? = null
    private var transcript: ByteArray? = null
    private var keys: PairingKeySchedule? = null
    private var sasValue: String = ""
    /** 最近一次 device_confirm 帧（同 proof 幂等重发用；DSMP1-03 顺序无关会合）。 */
    private var lastConfirm: PairDeviceConfirm? = null

    init {
        // 钉住的主机指纹校验（对齐 E2EClient.startPairingWithQr）
        val computed = V1Keys.hostFingerprint(qr.hostPubBytes())
        if (computed != qr.hostFp) throw ProtocolException("pairing_bad_qr", "hostFp")
    }

    fun getState(): String = state
    fun getSas(): String = sasValue

    @Synchronized
    fun buildDeviceHello(): PairDeviceHello {
        if (state != "created") throw ProtocolException("pairing_state", "expected_created")
        if (qr.exp <= Math.floorDiv(now(), 1000L)) {
            throw ProtocolException("pairing_expired", "qr.exp")
        }
        val eph = ephemeralPrivateKey?.let {
            if (it.size != X25519Crypto.KEY_BYTES) throw ProtocolException("key_invalid", "ephemeralPrivateKey", "x25519_length")
            RawKeyPair(it.copyOf(), X25519Crypto.publicFromPrivate(it))
        } ?: X25519Crypto.generateKeyPair(random)
        ephemeral = eph
        val nonce = clientNonce?.copyOf() ?: ByteArray(PairingLimits.CONNECTION_NONCE_BYTES).also { random.nextBytes(it) }
        if (nonce.size != PairingLimits.CONNECTION_NONCE_BYTES) {
            throw ProtocolException("schema_invalid", "clientNonce", "length")
        }
        val msg = PairDeviceHello(
            suite = V1.ALG_SUITE,
            pairingId = qr.pid,
            deviceStaticPub = identity.deviceStaticPub,
            deviceEphPub = B64Url.encode(eph.publicKey),
            deviceName = identity.name,
            clientNonce = B64Url.encode(nonce),
            fastPairing = if (fastPairing) true else null,
        )
        deviceHello = msg
        state = "hello_sent"
        return msg
    }

    @Synchronized
    fun receiveHostHello(text: String): String = receiveHostHello(HandshakeFrames.parsePairHostHello(text))

    @Synchronized
    fun receiveHostHello(msg: PairHostHello): String {
        val eph = ephemeral
        val hello = deviceHello
        if (state != "hello_sent" || eph == null || hello == null) {
            throw ProtocolException("pairing_state", "expected_hello_sent")
        }
        if (msg.v != 1) throw ProtocolException("version_unsupported", "Unsupported protocol version.")
        if (msg.t != "pair" || msg.step != "host_hello" || msg.suite != V1.ALG_SUITE) {
            throw ProtocolException(if (msg.suite != V1.ALG_SUITE) "suite_unsupported" else "pairing_state", "host_hello")
        }
        if (msg.pairingId != qr.pid) {
            state = "failed"
            throw ProtocolException("pairing_bad_proof", "pairingId")
        }
        if (msg.hostStaticPub != qr.hostPub || msg.hostFp != qr.hostFp) {
            state = "failed"
            throw ProtocolException("host_fingerprint_mismatch", "hostFp pinned")
        }
        if (msg.exp != qr.exp) {
            state = "failed"
            throw ProtocolException("pairing_bad_proof", "exp")
        }
        if (qr.exp <= Math.floorDiv(now(), 1000L)) {
            state = "failed"
            throw ProtocolException("pairing_expired", "exp")
        }
        val hostStaticRaw = B64Url.decode(msg.hostStaticPub, V1.PUBLIC_KEY_BYTES, field = "hostStaticPub")
        if (V1Keys.hostFingerprint(hostStaticRaw) != qr.hostFp) {
            state = "failed"
            throw ProtocolException("host_fingerprint_mismatch", "hostStaticPub")
        }
        val hostEphRaw = B64Url.decode(msg.hostEphPub, V1.PUBLIC_KEY_BYTES, field = "hostEphPub")
        val material: ConnectionKeys = V1Keys.deriveConnectionKeys(
            Role.DEVICE, identity.privateKey(), eph.privateKey, hostStaticRaw, hostEphRaw,
        )
        val offerSecret = qr.offerSecret()
        val schedule = V1Keys.derivePairingKeySchedule(material.mix, offerSecret)
        val tx = Transcript.encode(
            V1.TRANSCRIPT_PAIRING,
            listOf(
                V1.ALG_SUITE, qr.pid, msg.hostStaticPub, msg.hostEphPub, msg.hostFp,
                identity.deviceStaticPub, hello.deviceEphPub, identity.name, hello.clientNonce,
                msg.serverNonce, qr.exp.toString(),
            ),
        )
        if (!Transcript.verifyProof(schedule.hostProofKey, tx, msg.hostProof)) {
            state = "failed"
            throw ProtocolException("pairing_bad_proof", "hostProof")
        }
        this.hostHello = msg
        this.keys = schedule
        this.transcript = tx
        this.sasValue = schedule.sas
        this.state = "awaiting_sas"
        return schedule.sas
    }

    @Synchronized
    fun confirmSas(confirmOrder: String? = null): PairDeviceConfirm {
        val schedule = keys
        val tx = transcript
        if (state != "awaiting_sas" || schedule == null || tx == null) {
            throw ProtocolException("pairing_state", "expected_awaiting_sas")
        }
        val proof = Transcript.computeProof(schedule.deviceProofKey, tx)
        val msg = PairDeviceConfirm(
            suite = V1.ALG_SUITE,
            pairingId = qr.pid,
            deviceProof = proof,
            confirmOrder = confirmOrder?.takeIf { it == "any" },
            fastPairing = if (fastPairing) true else null,
        )
        state = "sas_confirmed"
        lastConfirm = msg
        return msg
    }

    /**
     * 已发送过的 device_confirm 帧（同一 deviceProof）：手机先确认、PC 后确认时
     * 重发该帧触发网关 confirmSas+finish（网关侧幂等，不消耗 attempts；DSMP1-03）。
     * 未确认过 SAS 时返回 null。
     */
    @Synchronized
    fun cachedDeviceConfirm(): PairDeviceConfirm? = lastConfirm

    @Synchronized
    fun receiveFinishWire(wireText: String): PairingFinishResult {
        // 状态优先于帧解析：未确认 SAS 时任何 finish 输入都按状态机拒绝（不回显解析细节）
        if (state != "sas_confirmed") throw ProtocolException("pairing_state", "expected_sas_confirmed")
        return receiveFinish(OuterEnvelope.parse(wireText))
    }

    @Synchronized
    fun receiveFinish(env: OuterEnvelope): PairingFinishResult {
        val schedule = keys
        val hello = hostHello
        if (state != "sas_confirmed" || schedule == null || hello == null) {
            throw ProtocolException("pairing_state", "expected_sas_confirmed")
        }
        val channel = SessionChannel(
            sendKey = schedule.requestKey,
            recvKey = schedule.responseKey,
            sendKid = schedule.kid,
            recvKid = schedule.kid,
        )
        val inner: JsonObject = try {
            channel.decryptEnvelope(env, "pair:" + qr.pid)
        } catch (e: ProtocolException) {
            state = "failed"
            throw e
        }
        if ((inner["kind"] as? com.dshmobile.core.json.JsonString)?.value != "res" ||
            (inner["ok"] as? com.dshmobile.core.json.JsonBoolean)?.value != true
        ) {
            state = "failed"
            throw ProtocolException("pairing_payload_invalid", "finish response")
        }
        val payload = try {
            validatePairingPayload(inner)
        } catch (e: ProtocolException) {
            state = "failed"
            throw e
        }
        if (payload.hostFingerprint != qr.hostFp || payload.hostFingerprint != hello.hostFp ||
            payload.deviceName != identity.name
        ) {
            state = "failed"
            throw ProtocolException("pairing_payload_invalid", "payload")
        }
        val tokenRaw = B64Url.decode(payload.relayToken, V1.RELAY_TOKEN_BYTES, field = "payload.relayToken")
        val record = PairedDeviceRecord(
            deviceId = payload.deviceId,
            deviceName = payload.deviceName,
            hostFingerprint = payload.hostFingerprint,
            hostStaticPub = qr.hostPub,
            relayUrl = qr.relay,
            relayToken = payload.relayToken,
            relayTokenHash = V1Keys.hashRelayToken(tokenRaw),
            pairedAt = now(),
        )
        state = "completed"
        // 临时秘密用后清零（尽力而为）
        ephemeral?.let { it.privateKey.fill(0) }
        return PairingFinishResult(channel, payload, record, schedule.pairingMasterKey.copyOf())
    }

    private fun validatePairingPayload(inner: JsonObject): PairingPayload {
        val result = inner["result"] as? JsonObject
            ?: throw ProtocolException("pairing_payload_invalid", "payload")
        if (result.keys != setOf("deviceId", "relayToken", "hostFingerprint", "deviceName")) {
            throw ProtocolException("pairing_payload_invalid", "payload")
        }
        fun text(key: String): String =
            (result[key] as? com.dshmobile.core.json.JsonString)?.value
                ?: throw ProtocolException("pairing_payload_invalid", key)
        val deviceId = text("deviceId")
        if (!QrCodec.isSafeId(deviceId)) throw ProtocolException("pairing_payload_invalid", "deviceId")
        val relayToken = text("relayToken")
        if (!QrCodec.isValidB64UrlId(relayToken, V1.RELAY_TOKEN_BYTES)) {
            throw ProtocolException("pairing_payload_invalid", "relayToken")
        }
        val hostFingerprint = text("hostFingerprint")
        if (!QrCodec.isValidB64UrlId(hostFingerprint, V1.FINGERPRINT_BYTES)) {
            throw ProtocolException("pairing_payload_invalid", "hostFingerprint")
        }
        val deviceName = text("deviceName")
        val nameBytes = deviceName.utf8().size
        if (nameBytes < 1 || nameBytes > PairingLimits.MAX_DEVICE_NAME_BYTES) {
            throw ProtocolException("pairing_payload_invalid", "deviceName")
        }
        return PairingPayload(deviceId, relayToken, hostFingerprint, deviceName)
    }
}
