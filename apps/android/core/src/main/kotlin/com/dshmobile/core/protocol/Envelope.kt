package com.dshmobile.core.protocol

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.utf8
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject

/** 外层信封（§5.2）。 */
data class OuterEnvelope(
    val v: Int,
    val t: String,
    val to: String,
    val seq: Long,
    val kid: String,
    val n: String,
    val ct: String,
) {
    fun toJsonObject(): JsonObject = jsonObject {
        put("v", v)
        put("t", t)
        put("to", to)
        put("seq", seq)
        put("kid", kid)
        put("n", n)
        put("ct", ct)
    }

    /** 规范序列化：字段顺序固定 v,t,to,seq,kid,n,ct，无空白，UTF-8。 */
    fun serialize(): String = MiniJson.stringify(toJsonObject())

    companion object {
        private val EXPECTED_KEYS = setOf("v", "t", "to", "seq", "kid", "n", "ct")

        fun fromJson(obj: JsonObject): OuterEnvelope {
            obj.requireExactKeys(EXPECTED_KEYS, "envelope")
            val v = obj.requireInt("v", "envelope")
            if (v != V1.PROTOCOL_VERSION) {
                throw ProtocolException("version_unsupported", "envelope.v", "const")
            }
            val t = obj.requireString("t", "envelope")
            if (t != V1.ENVELOPE_TYPE) {
                throw ProtocolException("schema_invalid", "envelope.t", "const")
            }
            val to = obj.requireString("to", "envelope")
            val seq = obj.requireLong("seq", "envelope")
            if (seq < 1 || seq > V1.MAX_FRAME_SEQ) {
                throw ProtocolException("schema_invalid", "envelope.seq", "range")
            }
            val kid = obj.requireString("kid", "envelope")
            val n = obj.requireString("n", "envelope")
            val ct = obj.requireString("ct", "envelope")
            return OuterEnvelope(v, t, to, seq, kid, n, ct)
        }

        fun parse(text: String): OuterEnvelope {
            val value = MiniJson.parse(text)
            val obj = value as? JsonObject
                ?: throw ProtocolException("schema_invalid", "envelope", "type_object")
            return fromJson(obj)
        }
    }
}

/** AAD 精确串（§5.2）：dsh-mobile/v1|e2e|<to>|<seq>|<kid>|<n>（<n> 为无填充 base64url）。 */
fun buildAadString(to: String, seq: Long, kid: String, n: String): String =
    "${V1.AAD_PREFIX}|$to|$seq|$kid|$n"

fun buildAadBytes(to: String, seq: Long, kid: String, n: String): ByteArray =
    buildAadString(to, seq, kid, n).utf8()
