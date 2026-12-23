package com.dshmobile.core.protocol

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson

/**
 * 内层消息规范 JSON 序列化（对应 packages/protocol serializeInnerMessage）：
 * - 顶层字段顺序由协议固定：req/evt = v,id,kind,method,params,ts；res(ok) = v,id,kind,ok,result,ts；
 *   res(error) = v,id,kind,ok,error,ts；
 * - 嵌套对象（params/result）保持输入顺序（M0 仅做结构校验收敛；完整参数级 schema 校验在 M1 协议模块补齐）。
 */
object InnerJson {
    private val REQ_KEYS = setOf("v", "id", "kind", "method", "params", "ts")
    private val RES_OK_KEYS = setOf("v", "id", "kind", "ok", "result", "ts")
    private val RES_ERR_KEYS = setOf("v", "id", "kind", "ok", "error", "ts")

    fun canonicalize(obj: JsonObject): String {
        val kind = obj.requireString("kind", "inner")
        val ordered = LinkedHashMap<String, JsonValue>()
        when (kind) {
            "req", "evt" -> {
                obj.requireExactKeys(REQ_KEYS, "inner")
                for (key in listOf("v", "id", "kind", "method", "params", "ts")) {
                    ordered[key] = obj.require(key, "inner")
                }
            }
            "res" -> {
                val ok = obj.requireBoolean("ok", "inner")
                if (ok) {
                    obj.requireExactKeys(RES_OK_KEYS, "inner")
                    for (key in listOf("v", "id", "kind", "ok", "result", "ts")) {
                        ordered[key] = obj.require(key, "inner")
                    }
                } else {
                    obj.requireExactKeys(RES_ERR_KEYS, "inner")
                    for (key in listOf("v", "id", "kind", "ok", "error", "ts")) {
                        ordered[key] = obj.require(key, "inner")
                    }
                }
            }
            else -> throw ProtocolException("schema_invalid", "inner.kind", "enum")
        }
        if (obj.requireInt("v", "inner") != V1.PROTOCOL_VERSION) {
            throw ProtocolException("version_unsupported", "inner.v", "const")
        }
        obj.requireString("id", "inner")
        obj.requireLong("ts", "inner")
        return MiniJson.stringify(JsonObject(ordered))
    }
}
