package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject

/** v2 pair 帧基类（严格键集，`t:"pair"`，`v:2`）。 */
sealed class PakeFrame

/** 手机 → 网关：{v:2,t:"pair",step:"pake_start",pairingId,suite,shareP} */
data class PakeStartFrame(
    val pairingId: String,
    val suite: String,
    val shareP: String,
) : PakeFrame()

/** 网关 → 手机：{v:2,t:"pair",step:"pake_verify",pairingId,suite,shareV,confirmV} */
data class PakeVerifyFrame(
    val pairingId: String,
    val suite: String,
    val shareV: String,
    val confirmV: String,
) : PakeFrame()

/** 手机 → 网关：{v:2,t:"pair",step:"pake_confirm",pairingId,suite,confirmP} */
data class PakeConfirmFrame(
    val pairingId: String,
    val suite: String,
    val confirmP: String,
) : PakeFrame()

/** 网关 → 手机：{v:2,t:"pair",step:"pake_error",pairingId,reason,attemptsRemaining?} */
data class PakeErrorFrame(
    val pairingId: String,
    val reason: PakeErrorReason,
    val attemptsRemaining: Int? = null,
) : PakeFrame()

/**
 * v2 PAKE 帧解析/序列化（对齐 protocol validatePairPakeStart/Verify/Confirm/Error）。
 *
 * 解析层只做 schema 与编码检查（share 点检查 65B 且 0x04 前缀）；点是否在曲线上由 PAKE 代数阶段判定
 * （与 Node 侧一致：schema 通过、代数失败 → pake_failed）。
 */
object PakeFrames {
    private val START_KEYS = listOf("v", "t", "step", "pairingId", "suite", "shareP")
    private val VERIFY_KEYS = listOf("v", "t", "step", "pairingId", "suite", "shareV", "confirmV")
    private val CONFIRM_KEYS = listOf("v", "t", "step", "pairingId", "suite", "confirmP")
    private val ERROR_KEYS = listOf("v", "t", "step", "pairingId", "reason")
    private val ERROR_OPTIONAL_KEYS = listOf("attemptsRemaining")

    /** 按 step 分派解析。未知/缺失 step → schema_invalid。 */
    fun parse(value: JsonValue): PakeFrame {
        val obj = JsonStrict.expectObject(value, "pair")
        return when ((obj["step"] as? JsonString)?.value) {
            "pake_start" -> parseStart(value)
            "pake_verify" -> parseVerify(value)
            "pake_confirm" -> parseConfirm(value)
            "pake_error" -> parseError(value)
            else -> throw ProtocolException("schema_invalid", "pair.step", "const")
        }
    }

    fun parseStart(value: JsonValue, path: String = "pair.pake_start"): PakeStartFrame {
        val obj = JsonStrict.expectObject(value, path)
        JsonStrict.expectKeys(obj, path, START_KEYS)
        val pairingId = expectHeader(obj, path, "pake_start")
        val suite = expectSuite(obj["suite"], JsonStrict.path(path, "suite"))
        val shareP = expectSharePoint(obj["shareP"], JsonStrict.path(path, "shareP"))
        return PakeStartFrame(pairingId, suite, shareP)
    }

    fun parseVerify(value: JsonValue, path: String = "pair.pake_verify"): PakeVerifyFrame {
        val obj = JsonStrict.expectObject(value, path)
        JsonStrict.expectKeys(obj, path, VERIFY_KEYS)
        val pairingId = expectHeader(obj, path, "pake_verify")
        val suite = expectSuite(obj["suite"], JsonStrict.path(path, "suite"))
        val shareV = expectSharePoint(obj["shareV"], JsonStrict.path(path, "shareV"))
        val confirmV = expectConfirmMac(obj["confirmV"], JsonStrict.path(path, "confirmV"))
        return PakeVerifyFrame(pairingId, suite, shareV, confirmV)
    }

    fun parseConfirm(value: JsonValue, path: String = "pair.pake_confirm"): PakeConfirmFrame {
        val obj = JsonStrict.expectObject(value, path)
        JsonStrict.expectKeys(obj, path, CONFIRM_KEYS)
        val pairingId = expectHeader(obj, path, "pake_confirm")
        val suite = expectSuite(obj["suite"], JsonStrict.path(path, "suite"))
        val confirmP = expectConfirmMac(obj["confirmP"], JsonStrict.path(path, "confirmP"))
        return PakeConfirmFrame(pairingId, suite, confirmP)
    }

    fun parseError(value: JsonValue, path: String = "pair.pake_error"): PakeErrorFrame {
        val obj = JsonStrict.expectObject(value, path)
        JsonStrict.expectKeys(obj, path, ERROR_KEYS, ERROR_OPTIONAL_KEYS)
        val pairingId = expectHeader(obj, path, "pake_error")
        val reasonText = (obj["reason"] as? JsonString)?.value
            ?: throw ProtocolException("schema_invalid", JsonStrict.path(path, "reason"), "enum")
        val reason = PakeErrorReason.fromWire(reasonText)
            ?: throw ProtocolException("schema_invalid", JsonStrict.path(path, "reason"), "enum")
        var attemptsRemaining: Int? = null
        val attempts = obj["attemptsRemaining"]
        if (attempts != null) {
            val value = JsonStrict.expectInteger(
                attempts,
                JsonStrict.path(path, "attemptsRemaining"),
                min = 0L,
                max = 1000L,
            )
            attemptsRemaining = value.toInt()
        }
        return PakeErrorFrame(pairingId, reason, attemptsRemaining)
    }

    /** 构造 pake_start 帧（suite 固定为协议套件名）。 */
    fun startFrame(pairingId: String, shareP: String): PakeStartFrame =
        PakeStartFrame(pairingId, PakeConstants.SUITE, shareP)

    /** 构造 pake_confirm 帧（suite 固定为协议套件名）。 */
    fun confirmFrame(pairingId: String, confirmP: String): PakeConfirmFrame =
        PakeConfirmFrame(pairingId, PakeConstants.SUITE, confirmP)

    /** 规范字段顺序序列化（v,t,step,pairingId,...）。 */
    fun toJson(frame: PakeFrame): JsonObject = when (frame) {
        is PakeStartFrame -> jsonObject {
            put("v", 2)
            put("t", "pair")
            put("step", "pake_start")
            put("pairingId", frame.pairingId)
            put("suite", frame.suite)
            put("shareP", frame.shareP)
        }
        is PakeVerifyFrame -> jsonObject {
            put("v", 2)
            put("t", "pair")
            put("step", "pake_verify")
            put("pairingId", frame.pairingId)
            put("suite", frame.suite)
            put("shareV", frame.shareV)
            put("confirmV", frame.confirmV)
        }
        is PakeConfirmFrame -> jsonObject {
            put("v", 2)
            put("t", "pair")
            put("step", "pake_confirm")
            put("pairingId", frame.pairingId)
            put("suite", frame.suite)
            put("confirmP", frame.confirmP)
        }
        is PakeErrorFrame -> jsonObject {
            put("v", 2)
            put("t", "pair")
            put("step", "pake_error")
            put("pairingId", frame.pairingId)
            put("reason", frame.reason.wire)
            if (frame.attemptsRemaining != null) put("attemptsRemaining", frame.attemptsRemaining)
        }
    }

    fun toJsonString(frame: PakeFrame): String = MiniJson.stringify(toJson(frame))

    private fun expectHeader(obj: JsonObject, path: String, step: String): String {
        if (JsonStrict.numberAsDouble(obj["v"]) != 2.0) {
            throw ProtocolException("schema_invalid", JsonStrict.path(path, "v"), "const")
        }
        JsonStrict.expectLiteralString(obj["t"], JsonStrict.path(path, "t"), "pair")
        JsonStrict.expectLiteralString(obj["step"], JsonStrict.path(path, "step"), step)
        val pairingId = JsonStrict.expectString(
            obj["pairingId"],
            JsonStrict.path(path, "pairingId"),
            minBytes = 1,
            maxBytes = 64,
        )
        B64Url.decode(pairingId, expectedBytes = PakeConstants.ID_BYTES, field = JsonStrict.path(path, "pairingId"))
        return pairingId
    }

    private fun expectSuite(value: JsonValue?, field: String): String {
        if ((value as? JsonString)?.value != PakeConstants.SUITE) {
            throw ProtocolException("suite_unsupported", field, "suite")
        }
        return PakeConstants.SUITE
    }

    private fun expectSharePoint(value: JsonValue?, field: String): String {
        val text = (value as? JsonString)?.value
            ?: throw ProtocolException("schema_invalid", field, "type_string")
        val raw = B64Url.decode(text, expectedBytes = PakeConstants.SHARE_BYTES, field = field)
        if (raw[0] != 0x04.toByte()) {
            throw ProtocolException("schema_invalid", field, "uncompressed_point")
        }
        return text
    }

    private fun expectConfirmMac(value: JsonValue?, field: String): String {
        val text = (value as? JsonString)?.value
            ?: throw ProtocolException("schema_invalid", field, "type_string")
        B64Url.decode(text, expectedBytes = PakeConstants.CONFIRM_BYTES, field = field)
        return text
    }
}
