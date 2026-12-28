package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.protocol.V1
import com.dshmobile.core.relay.RelayUrlPolicy

/** 协议常量（v1 文本/中继 URL 上限，对齐 Harmony Limits）。 */
object PairingLimits {
    const val MAX_TEXT_BYTES = 32 * 1024
    const val MAX_RELAY_URL_BYTES = 512
    const val CONNECTION_NONCE_BYTES = 16
    const val ID_BYTES = 16
    const val SCAN_MAX_BYTES = 4096
    const val CODE_DIGITS = 8
    const val MAX_DEVICE_NAME_BYTES = 64
    const val PAIR_CONFIRM_SAFE_WINDOW_MS = 110_000L
}

/**
 * v1 配对二维码载荷 `{v:1,relay,pid,offer,hostPub,hostFp,exp}`。
 * 与 Harmony Protocol.ets QrPayload 字段一致；`offer` 为 16 字节 base64url（v2 PAKE 成功后
 * 由 pairingSecret 合成 synthetic v1 QR，走同一 v1 握手）。
 */
data class QrPayload(
    val v: Int,
    val relay: String,
    val pid: String,
    val offer: String,
    val hostPub: String,
    val hostFp: String,
    val exp: Long,
    /** A1 本机确认门标记（邀请携带；缺省/旧网关=false 保持自动确认流程）。 */
    val requireLocalSasConfirm: Boolean = false,
) {
    fun offerSecret(): ByteArray = B64Url.decode(offer, V1.PAIRING_SECRET_BYTES, field = "qr.offer")
    fun hostPubBytes(): ByteArray = B64Url.decode(hostPub, V1.PUBLIC_KEY_BYTES, field = "qr.hostPub")
    fun hostFpBytes(): ByteArray = B64Url.decode(hostFp, V1.FINGERPRINT_BYTES, field = "qr.hostFp")

    /** 规范 JSON（字段顺序与 Harmony 二维码一致；仅本地测试/回显，不写日志）。 */
    fun toJsonString(): String {
        val fields = linkedMapOf<String, com.dshmobile.core.json.JsonValue>(
            "v" to JsonNumber(v.toString()),
            "relay" to JsonString(relay),
            "pid" to JsonString(pid),
            "offer" to JsonString(offer),
            "hostPub" to JsonString(hostPub),
            "hostFp" to JsonString(hostFp),
            "exp" to JsonNumber(exp.toString()),
        )
        if (requireLocalSasConfirm) fields["requireLocalSasConfirm"] = JsonBoolean(true)
        return MiniJson.stringify(JsonObject(fields))
    }
}

private fun jsonObjectOf(vararg pairs: Pair<String, com.dshmobile.core.json.JsonValue>): JsonObject =
    JsonObject(LinkedHashMap<String, com.dshmobile.core.json.JsonValue>().apply { pairs.forEach { put(it.first, it.second) } })

object QrCodec {
    private val SAFE_ID = Regex("^[A-Za-z0-9_-]{4,128}$")

    /**
     * 解析 v1 二维码文本（对齐 Harmony parseQrJson）：
     *  - 文本 > 32KiB → schema_invalid/qr_too_large
     *  - 非法 JSON → pairing_bad_qr/qr_json
     *  - v != 1 → version_unsupported
     *  - relay 不满足 [policy]（默认 STRICT：仅 wss://；debug-only 本地传输可额外允许
     *    ws://127.0.0.1:<port> / ws://localhost:<port>）、>512B、含 '@' 或 '|' → pairing_bad_qr/qr_relay
     *  - pid/offer/hostPub/hostFp/exp 格式错误 → pairing_bad_qr/qr_fields
     * 不在此处检查过期（由调用方用 nowMs 检查）。
     */
    fun parseQrJson(text: String, policy: RelayUrlPolicy = RelayUrlPolicy.STRICT): QrPayload {
        if (text.toByteArray(Charsets.UTF_8).size > PairingLimits.MAX_TEXT_BYTES) {
            throw ProtocolException("schema_invalid", "qr_too_large")
        }
        val obj = try {
            MiniJson.parse(text) as? JsonObject
        } catch (_: Exception) {
            null
        } ?: throw ProtocolException("pairing_bad_qr", "qr_json")
        val v = (obj["v"] as? JsonNumber)?.raw?.toLongOrNull()
            ?: throw ProtocolException("pairing_bad_qr", "qr_fields")
        if (v != 1L) throw ProtocolException("version_unsupported", "Unsupported protocol version.")
        val relay = (obj["relay"] as? JsonString)?.value
        if (relay == null || !policy.isValidRelayUrl(relay)) {
            throw ProtocolException("pairing_bad_qr", "qr_relay")
        }
        val pid = (obj["pid"] as? JsonString)?.value
        val offer = (obj["offer"] as? JsonString)?.value
        val hostPub = (obj["hostPub"] as? JsonString)?.value
        val hostFp = (obj["hostFp"] as? JsonString)?.value
        val exp = (obj["exp"] as? JsonNumber)?.raw?.toLongOrNull()
        if (pid == null || !SAFE_ID.matches(pid)) throw ProtocolException("pairing_bad_qr", "qr_fields")
        if (offer == null || !isValidB64UrlId(offer, V1.PAIRING_SECRET_BYTES)) {
            throw ProtocolException("pairing_bad_qr", "qr_fields")
        }
        if (hostPub == null || !isValidB64UrlId(hostPub, V1.PUBLIC_KEY_BYTES)) {
            throw ProtocolException("pairing_bad_qr", "qr_fields")
        }
        if (hostFp == null || !isValidB64UrlId(hostFp, V1.FINGERPRINT_BYTES)) {
            throw ProtocolException("pairing_bad_qr", "qr_fields")
        }
        if (exp == null || exp < 1L) throw ProtocolException("pairing_bad_qr", "qr_fields")
        val requireLocalSasConfirm = when (val rawFlag = obj["requireLocalSasConfirm"]) {
            null -> false
            is JsonBoolean -> rawFlag.value
            else -> throw ProtocolException("pairing_bad_qr", "qr_fields")
        }
        return QrPayload(1, relay, pid, offer, hostPub, hostFp, exp, requireLocalSasConfirm)
    }

    fun isSafeId(value: String): Boolean = SAFE_ID.matches(value)

    fun isValidB64UrlId(value: String, bytes: Int): Boolean = try {
        B64Url.decode(value, expectedBytes = bytes, field = "value")
        true
    } catch (_: ProtocolException) {
        false
    }
}
