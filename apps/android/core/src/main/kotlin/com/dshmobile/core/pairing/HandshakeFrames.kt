package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import com.dshmobile.core.protocol.V1

/** v1 pair / hs 握手帧（字段顺序与 Harmony Protocol.ets JSON.stringify 的插入顺序一致）。 */
data class PairDeviceHello(
    val v: Int = 1,
    val t: String = "pair",
    val step: String = "device_hello",
    val suite: String,
    val pairingId: String,
    val deviceStaticPub: String,
    val deviceEphPub: String,
    val deviceName: String,
    val clientNonce: String,
    /** 0.4.2：手机权威快速配对标志（FastPairingAutoConfirm 设置开启时携带 true；旧 APP 不带）。 */
    val fastPairing: Boolean? = null,
) {
    fun toJsonString(): String = MiniJson.stringify(jsonObject {
        put("v", v); put("t", t); put("step", step); put("suite", suite); put("pairingId", pairingId)
        put("deviceStaticPub", deviceStaticPub); put("deviceEphPub", deviceEphPub)
        put("deviceName", deviceName); put("clientNonce", clientNonce)
        if (fastPairing == true) put("fastPairing", true)
    })
}

data class PairHostHello(
    val v: Int,
    val t: String,
    val step: String,
    val suite: String,
    val pairingId: String,
    val hostStaticPub: String,
    val hostEphPub: String,
    val hostFp: String,
    val serverNonce: String,
    val exp: Long,
    val hostProof: String,
)

/**
 * pair.device_confirm 帧。confirmOrder 为可选字段（gateway 0.2.5 schema：
 * `confirmOrder?: 'any'`）：手机在收到网关 pair.confirm_policy(order=any) 后确认 SAS 时
 * 携带 "any" 声明顺序无关契约（DSMP1-03）；未收到 confirm_policy 的旧网关不携带该字段
 * （逐字节保持旧帧形状，保证旧网关/旧 PC 回归不变）。
 */
data class PairDeviceConfirm(
    val v: Int = 1,
    val t: String = "pair",
    val step: String = "device_confirm",
    val suite: String,
    val pairingId: String,
    val deviceProof: String,
    val confirmOrder: String? = null,
    /** 0.4.2：手机权威快速配对标志（设置开启时携带 true；旧 APP 不带）。 */
    val fastPairing: Boolean? = null,
) {
    fun toJsonString(): String = MiniJson.stringify(jsonObject {
        put("v", v); put("t", t); put("step", step); put("suite", suite); put("pairingId", pairingId)
        put("deviceProof", deviceProof)
        // 只有字面 'any' 是 gateway 0.2.5 的合法字面值；其余值按缺省处理（不带字段）。
        if (confirmOrder == "any") put("confirmOrder", confirmOrder)
        if (fastPairing == true) put("fastPairing", true)
    })
}

data class HsHostHello(
    val v: Int,
    val t: String,
    val step: String,
    val suite: String,
    val connId: String,
    val hostStaticPub: String,
    val hostEphPub: String,
    val hostFp: String,
)

data class HsDeviceHello(
    val v: Int = 1,
    val t: String = "hs",
    val step: String = "device_hello",
    val suite: String,
    val connId: String,
    val deviceId: String,
    val deviceStaticPub: String,
    val deviceEphPub: String,
    val deviceName: String,
    val deviceProof: String,
) {
    fun toJsonString(): String = MiniJson.stringify(jsonObject {
        put("v", v); put("t", t); put("step", step); put("suite", suite); put("connId", connId)
        put("deviceId", deviceId); put("deviceStaticPub", deviceStaticPub); put("deviceEphPub", deviceEphPub)
        put("deviceName", deviceName); put("deviceProof", deviceProof)
    })
}

data class HsHostFinish(
    val v: Int,
    val t: String,
    val step: String,
    val suite: String,
    val connId: String,
    val kid: String,
    val hostProof: String,
)

/**
 * 握手帧严格解析（JSON 对象 → 数据类）。
 * 对齐 protocol 的严格键集与字段类型；未知字段/缺失字段 → schema_invalid。
 * 版本/步骤/套件语义错误映射与 Harmony PairingDevice/ReconnectDevice 一致：
 *  - v != 1 → version_unsupported
 *  - suite != ALG_SUITE → suite_unsupported
 *  - t/step 不符 → pairing_state（pair）或 handshake_state（hs）
 */
object HandshakeFrames {
    private fun parseObject(text: String, path: String): JsonObject {
        val value: JsonValue = try {
            MiniJson.parse(text)
        } catch (_: Exception) {
            throw ProtocolException("schema_invalid", path, "json")
        }
        return value as? JsonObject ?: throw ProtocolException("schema_invalid", path, "type_object")
    }

    private fun requireKeys(obj: JsonObject, keys: List<String>, path: String) {
        if (obj.keys != keys.toSet()) throw ProtocolException("schema_invalid", path, "keys")
    }

    private fun str(obj: JsonObject, key: String, path: String): String =
        (obj[key] as? JsonString)?.value ?: throw ProtocolException("schema_invalid", "$path.$key", "type_string")

    private fun integer(obj: JsonObject, key: String, path: String): Long {
        val raw = (obj[key] as? JsonNumber)?.raw ?: throw ProtocolException("schema_invalid", "$path.$key", "type_integer")
        if (!Regex("^-?[0-9]+$").matches(raw)) throw ProtocolException("schema_invalid", "$path.$key", "type_integer")
        return raw.toLongOrNull() ?: throw ProtocolException("schema_invalid", "$path.$key", "type_integer")
    }

    private fun header(obj: JsonObject, path: String, t: String, step: String, stateCode: String): Int {
        val v = integer(obj, "v", path)
        if (v != 1L) throw ProtocolException("version_unsupported", "$path.v", "const")
        if (str(obj, "t", path) != t || str(obj, "step", path) != step) {
            throw ProtocolException(stateCode, "$path.step", "const")
        }
        if (str(obj, "suite", path) != V1.ALG_SUITE) {
            throw ProtocolException("suite_unsupported", "$path.suite", "const")
        }
        return 1
    }

    fun parsePairHostHello(text: String): PairHostHello {
        val path = "pair.host_hello"
        val obj = parseObject(text, path)
        requireKeys(obj, listOf("v", "t", "step", "suite", "pairingId", "hostStaticPub", "hostEphPub", "hostFp", "serverNonce", "exp", "hostProof"), path)
        val v = header(obj, path, "pair", "host_hello", "pairing_state")
        val exp = integer(obj, "exp", path)
        if (exp < 1L) throw ProtocolException("schema_invalid", "$path.exp", "integer_range")
        return PairHostHello(
            v, "pair", "host_hello", str(obj, "suite", path), str(obj, "pairingId", path),
            str(obj, "hostStaticPub", path), str(obj, "hostEphPub", path), str(obj, "hostFp", path),
            str(obj, "serverNonce", path), exp, str(obj, "hostProof", path),
        )
    }

    fun parseHsHostHello(text: String): HsHostHello {
        val path = "hs.host_hello"
        val obj = parseObject(text, path)
        requireKeys(obj, listOf("v", "t", "step", "suite", "connId", "hostStaticPub", "hostEphPub", "hostFp"), path)
        val v = header(obj, path, "hs", "host_hello", "handshake_state")
        return HsHostHello(
            v, "hs", "host_hello", str(obj, "suite", path), str(obj, "connId", path),
            str(obj, "hostStaticPub", path), str(obj, "hostEphPub", path), str(obj, "hostFp", path),
        )
    }

    fun parseHsHostFinish(text: String): HsHostFinish {
        val path = "hs.finish"
        val obj = parseObject(text, path)
        requireKeys(obj, listOf("v", "t", "step", "suite", "connId", "kid", "hostProof"), path)
        val v = header(obj, path, "hs", "finish", "handshake_state")
        return HsHostFinish(
            v, "hs", "finish", str(obj, "suite", path), str(obj, "connId", path),
            str(obj, "kid", path), str(obj, "hostProof", path),
        )
    }
}
