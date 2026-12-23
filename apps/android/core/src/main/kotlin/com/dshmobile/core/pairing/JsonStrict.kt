package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue

/**
 * 协议 v2 严格 JSON 校验辅助（对齐 packages/protocol/src/schema.ts 的 expectObject/expectKeys/expectInteger/
 * expectLiteral/expectEnum/expectString 语义与错误码）。
 */
internal object JsonStrict {
    private const val MAX_SAFE_INTEGER = 9_007_199_254_740_991L

    fun path(parent: String, key: String): String = if (parent.isEmpty()) key else "$parent.$key"

    fun expectObject(value: JsonValue?, field: String): JsonObject =
        value as? JsonObject ?: throw ProtocolException("schema_invalid", field, "type_object")

    /** 严格键集：未知字段 → schema_invalid unknown_field；缺必填 → schema_invalid required。 */
    fun expectKeys(
        obj: JsonObject,
        field: String,
        required: List<String>,
        optional: List<String> = emptyList(),
    ) {
        for (key in obj.keys) {
            if (key !in required && key !in optional) {
                throw ProtocolException("schema_invalid", path(field, key), "unknown_field")
            }
        }
        for (key in required) {
            if (!obj.has(key)) {
                throw ProtocolException("schema_invalid", path(field, key), "required")
            }
        }
    }

    /** JSON number → Double（对齐 JS Number 语义）；非数字返回 null。 */
    fun numberAsDouble(value: JsonValue?): Double? {
        val raw = (value as? JsonNumber)?.raw ?: return null
        return raw.toDoubleOrNull()?.takeIf { it.isFinite() }
    }

    /** 对齐 Number.isSafeInteger + 范围检查。 */
    fun expectInteger(value: JsonValue?, field: String, min: Long = 0L, max: Long = MAX_SAFE_INTEGER): Long {
        val number = numberAsDouble(value)
            ?: throw ProtocolException("schema_invalid", field, "type_integer")
        if (number != Math.floor(number) || Math.abs(number) > MAX_SAFE_INTEGER.toDouble()) {
            throw ProtocolException("schema_invalid", field, "type_integer")
        }
        val result = number.toLong()
        if (result < min || result > max) {
            throw ProtocolException("schema_invalid", field, "integer_range")
        }
        return result
    }

    /** 数值字面量严格等于期望值（JSON 2 与 2.0 在 JS 中等价）。 */
    fun expectLiteralNumber(value: JsonValue?, field: String, expected: Long) {
        if (numberAsDouble(value) != expected.toDouble()) {
            throw ProtocolException("schema_invalid", field, "const")
        }
    }

    fun expectLiteralString(value: JsonValue?, field: String, expected: String) {
        if ((value as? JsonString)?.value != expected) {
            throw ProtocolException("schema_invalid", field, "const")
        }
    }

    /** 字符串类型 + UTF-8 字节长度范围检查。 */
    fun expectString(value: JsonValue?, field: String, minBytes: Int = 0, maxBytes: Int = Int.MAX_VALUE): String {
        val text = (value as? JsonString)?.value
            ?: throw ProtocolException("schema_invalid", field, "type_string")
        val byteLength = text.toByteArray(Charsets.UTF_8).size
        if (byteLength < minBytes || byteLength > maxBytes) {
            throw ProtocolException("schema_invalid", field, "string_length")
        }
        return text
    }
}
