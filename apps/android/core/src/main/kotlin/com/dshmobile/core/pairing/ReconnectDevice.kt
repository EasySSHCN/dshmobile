package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.crypto.RawKeyPair
import com.dshmobile.core.crypto.X25519Crypto
import com.dshmobile.core.protocol.ConnectionKeys
import com.dshmobile.core.protocol.Role
import com.dshmobile.core.protocol.SessionChannel
import com.dshmobile.core.protocol.Transcript
import com.dshmobile.core.protocol.V1
import com.dshmobile.core.protocol.V1Keys
import java.security.SecureRandom

/** 重连设备侧结果（channel 绑定新连接密钥；material 仅内部诊断/测试用，不落盘）。 */
class ReconnectDeviceResult(
    val channel: SessionChannel,
    val material: ConnectionKeys,
    val hostFingerprint: String,
)

/**
 * 协议 v1 重连握手设备侧状态机（移植 Harmony Protocol.ets ReconnectDevice）：
 *
 *   idle → sent_device_hello → authenticated
 *   任何校验失败 → failed
 *
 *   host_hello(hs) → 校验钉住的 hostStaticPub/hostFp → 生成临时 X25519 →
 *     派生连接密钥 → transcript("dsh-mobile/v1|reconnect", 8 字段) → deviceProof
 *   finish(hs) → 校验 connId/kid/hostProof → 创建 SessionChannel（device: send=requestKey, recv=responseKey）
 *
 * 认证成功后由 E2E 客户端发 `ctrl device_connected` 触发主机侧回 hs host_hello（见 app DeviceClient）。
 */
class ReconnectDevice(
    private val identity: DeviceIdentity,
    private val record: PairedDeviceRecord,
    private val now: () -> Long = { System.currentTimeMillis() },
    private val ephemeralPrivateKey: ByteArray? = null,
    private val channelNoncePrefix: ByteArray? = null,
    private val random: SecureRandom = SecureRandom(),
) {
    private var state: String = "idle"
    private var ephemeral: RawKeyPair? = null
    private var connId: String = ""
    private var transcript: ByteArray? = null
    private var material: ConnectionKeys? = null

    init {
        if (!QrCodec.isSafeId(record.deviceId) ||
            !QrCodec.isValidB64UrlId(record.hostFingerprint, V1.FINGERPRINT_BYTES) ||
            !QrCodec.isValidB64UrlId(record.hostStaticPub, V1.PUBLIC_KEY_BYTES)
        ) {
            throw ProtocolException("schema_invalid", "record")
        }
        if (record.deviceName != identity.name) {
            throw ProtocolException("device_name_changed", "identity")
        }
    }

    fun getState(): String = state

    @Synchronized
    fun onHostHello(text: String): HsDeviceHello = onHostHello(HandshakeFrames.parseHsHostHello(text))

    @Synchronized
    fun onHostHello(msg: HsHostHello): HsDeviceHello {
        if (state != "idle") throw ProtocolException("handshake_state", "expected_idle")
        if (msg.v != 1) throw ProtocolException("version_unsupported", "Unsupported protocol version.")
        if (msg.t != "hs" || msg.step != "host_hello" || msg.suite != V1.ALG_SUITE) {
            throw ProtocolException(if (msg.suite != V1.ALG_SUITE) "suite_unsupported" else "handshake_state", "host_hello")
        }
        if (!QrCodec.isSafeId(msg.connId) || msg.hostStaticPub != record.hostStaticPub ||
            msg.hostFp != record.hostFingerprint
        ) {
            state = "failed"
            throw ProtocolException("host_fingerprint_mismatch", "host_hello pinned")
        }
        val hostStaticRaw = B64Url.decode(msg.hostStaticPub, V1.PUBLIC_KEY_BYTES, field = "hostStaticPub")
        if (V1Keys.hostFingerprint(hostStaticRaw) != record.hostFingerprint) {
            state = "failed"
            throw ProtocolException("host_fingerprint_mismatch", "hostStaticPub")
        }
        val eph = ephemeralPrivateKey?.let {
            if (it.size != X25519Crypto.KEY_BYTES) throw ProtocolException("key_invalid", "ephemeralPrivateKey", "x25519_length")
            RawKeyPair(it.copyOf(), X25519Crypto.publicFromPrivate(it))
        } ?: X25519Crypto.generateKeyPair(random)
        ephemeral = eph
        val hostEphRaw = B64Url.decode(msg.hostEphPub, V1.PUBLIC_KEY_BYTES, field = "hostEphPub")
        val derived = V1Keys.deriveConnectionKeys(
            Role.DEVICE, identity.privateKey(), eph.privateKey, hostStaticRaw, hostEphRaw,
        )
        val tx = Transcript.encode(
            V1.TRANSCRIPT_RECONNECT,
            listOf(
                V1.ALG_SUITE, msg.connId, msg.hostStaticPub, msg.hostEphPub, record.deviceId,
                identity.deviceStaticPub, B64Url.encode(eph.publicKey), identity.name,
            ),
        )
        val proof = Transcript.computeProof(derived.deviceProofKey, tx)
        val out = HsDeviceHello(
            suite = V1.ALG_SUITE,
            connId = msg.connId,
            deviceId = record.deviceId,
            deviceStaticPub = identity.deviceStaticPub,
            deviceEphPub = B64Url.encode(eph.publicKey),
            deviceName = identity.name,
            deviceProof = proof,
        )
        connId = msg.connId
        transcript = tx
        material = derived
        state = "sent_device_hello"
        return out
    }

    @Synchronized
    fun onHostFinish(text: String): ReconnectDeviceResult = onHostFinish(HandshakeFrames.parseHsHostFinish(text))

    @Synchronized
    fun onHostFinish(msg: HsHostFinish): ReconnectDeviceResult {
        val mat = material
        val tx = transcript
        if (state != "sent_device_hello" || mat == null || tx == null) {
            throw ProtocolException("handshake_state", "expected_sent_device_hello")
        }
        if (msg.v != 1) throw ProtocolException("version_unsupported", "Unsupported protocol version.")
        if (msg.t != "hs" || msg.step != "finish" || msg.suite != V1.ALG_SUITE) {
            state = "failed"
            throw ProtocolException(if (msg.suite != V1.ALG_SUITE) "suite_unsupported" else "handshake_state", "finish")
        }
        if (msg.connId != connId) {
            state = "failed"
            throw ProtocolException("device_proof_invalid", "connId")
        }
        if (msg.kid != mat.kid) {
            state = "failed"
            throw ProtocolException("kid_mismatch", "kid")
        }
        if (!Transcript.verifyProof(mat.hostProofKey, tx, msg.hostProof)) {
            state = "failed"
            throw ProtocolException("host_proof_invalid", "hostProof")
        }
        val channel = SessionChannel(
            sendKey = mat.requestKey,
            recvKey = mat.responseKey,
            sendKid = mat.kid,
            recvKid = mat.kid,
            sendNoncePrefix = channelNoncePrefix?.copyOf(),
            createdAt = now(),
            now = now,
        )
        state = "authenticated"
        ephemeral?.let { it.privateKey.fill(0) }
        return ReconnectDeviceResult(channel, mat, record.hostFingerprint)
    }
}
