package com.dshmobile.core.json

import com.dshmobile.core.ProtocolException

/**
 * 极简、零依赖、保序 JSON AST / 解析器 / 紧凑序列化器（M0 用；M1 评估换 kotlinx.serialization）。
 *
 * 设计要点：
 * - 对象字段保序（LinkedHashMap），用于复算协议 v1 的规范 JSON 字节（字段顺序由协议固定）。
 * - 数字保留原始字面量（JsonNumber.raw），序列化时原样输出，避免浮点/精度改写。
 * - 序列化输出无空白，字符串转义与 Node JSON.stringify 的常用行为一致。
 * - 仅做语法解析，不做 schema 校验（schema 由协议层负责）。
 */
sealed class JsonValue

data class JsonObject(val fields: LinkedHashMap<String, JsonValue>) : JsonValue() {
    operator fun get(key: String): JsonValue? = fields[key]
    fun has(key: String): Boolean = fields.containsKey(key)
    fun require(key: String, path: String = "object"): JsonValue =
        fields[key] ?: throw ProtocolException("schema_invalid", "$path.$key", "missing")

    fun requireObject(key: String, path: String = "object"): JsonObject =
        require(key, path) as? JsonObject
            ?: throw ProtocolException("schema_invalid", "$path.$key", "type_object")

    fun requireArray(key: String, path: String = "object"): JsonArray =
        require(key, path) as? JsonArray
            ?: throw ProtocolException("schema_invalid", "$path.$key", "type_array")

    fun requireString(key: String, path: String = "object"): String =
        (require(key, path) as? JsonString)?.value
            ?: throw ProtocolException("schema_invalid", "$path.$key", "type_string")

    fun requireLong(key: String, path: String = "object"): Long =
        (require(key, path) as? JsonNumber)?.raw?.toLongOrNull()
            ?: throw ProtocolException("schema_invalid", "$path.$key", "type_integer")

    fun requireInt(key: String, path: String = "object"): Int =
        (require(key, path) as? JsonNumber)?.raw?.toIntOrNull()
            ?: throw ProtocolException("schema_invalid", "$path.$key", "type_integer")

    fun requireBoolean(key: String, path: String = "object"): Boolean =
        (require(key, path) as? JsonBoolean)?.value
            ?: throw ProtocolException("schema_invalid", "$path.$key", "type_boolean")

    val keys: Set<String> get() = fields.keys

    fun requireExactKeys(expected: Set<String>, path: String = "object") {
        if (fields.keys != expected) {
            throw ProtocolException("schema_invalid", path, "keys")
        }
    }
}

data class JsonArray(val items: List<JsonValue>) : JsonValue()

data class JsonString(val value: String) : JsonValue()

data class JsonNumber(val raw: String) : JsonValue() {
    fun asLongOrNull(): Long? = raw.toLongOrNull()
}

data class JsonBoolean(val value: Boolean) : JsonValue()

object JsonNull : JsonValue()

class JsonObjectBuilder {
    private val fields = LinkedHashMap<String, JsonValue>()

    fun put(key: String, value: String): JsonObjectBuilder = apply { fields[key] = JsonString(value) }
    fun put(key: String, value: Long): JsonObjectBuilder = apply { fields[key] = JsonNumber(value.toString()) }
    fun put(key: String, value: Int): JsonObjectBuilder = apply { fields[key] = JsonNumber(value.toString()) }
    fun put(key: String, value: Boolean): JsonObjectBuilder = apply { fields[key] = JsonBoolean(value) }
    fun put(key: String, value: JsonValue): JsonObjectBuilder = apply { fields[key] = value }
    fun putNull(key: String): JsonObjectBuilder = apply { fields[key] = JsonNull }
    fun build(): JsonObject = JsonObject(fields)
}

fun jsonObject(block: JsonObjectBuilder.() -> Unit): JsonObject =
    JsonObjectBuilder().apply(block).build()

fun jsonArray(vararg items: JsonValue): JsonArray = JsonArray(items.toList())

object MiniJson {
    private const val MAX_DEPTH = 64

    fun parse(text: String): JsonValue {
        val parser = Parser(text)
        val value = parser.parseValue(0)
        parser.skipWhitespace()
        if (!parser.atEnd()) parser.fail("trailing characters")
        return value
    }

    fun stringify(value: JsonValue): String {
        val sb = StringBuilder()
        write(value, sb)
        return sb.toString()
    }

    fun parseObject(text: String): JsonObject =
        parse(text) as? JsonObject
            ?: throw ProtocolException("schema_invalid", "root", "type_object")

    private fun write(value: JsonValue, sb: StringBuilder) {
        when (value) {
            is JsonObject -> {
                sb.append('{')
                var first = true
                for ((k, v) in value.fields) {
                    if (!first) sb.append(',')
                    first = false
                    writeString(k, sb)
                    sb.append(':')
                    write(v, sb)
                }
                sb.append('}')
            }
            is JsonArray -> {
                sb.append('[')
                for ((i, item) in value.items.withIndex()) {
                    if (i > 0) sb.append(',')
                    write(item, sb)
                }
                sb.append(']')
            }
            is JsonString -> writeString(value.value, sb)
            is JsonNumber -> sb.append(value.raw)
            is JsonBoolean -> sb.append(if (value.value) "true" else "false")
            JsonNull -> sb.append("null")
        }
    }

    private fun writeString(text: String, sb: StringBuilder) {
        sb.append('"')
        for (ch in text) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (ch < ' ') {
                    sb.append("\\u")
                    sb.append(ch.code.toString(16).padStart(4, '0'))
                } else {
                    sb.append(ch)
                }
            }
        }
        sb.append('"')
    }

    private class Parser(private val text: String) {
        private var pos = 0

        fun atEnd(): Boolean = pos >= text.length

        fun skipWhitespace() {
            while (pos < text.length) {
                when (text[pos]) {
                    ' ', '\t', '\n', '\r' -> pos++
                    else -> return
                }
            }
        }

        fun fail(rule: String): Nothing =
            throw ProtocolException("invalid_json", "json", rule)

        fun parseValue(depth: Int): JsonValue {
            if (depth > MAX_DEPTH) fail("depth")
            skipWhitespace()
            if (atEnd()) fail("unexpected_end")
            return when (val ch = text[pos]) {
                '{' -> parseObject(depth)
                '[' -> parseArray(depth)
                '"' -> JsonString(parseString())
                't' -> { expectLiteral("true"); JsonBoolean(true) }
                'f' -> { expectLiteral("false"); JsonBoolean(false) }
                'n' -> { expectLiteral("null"); JsonNull }
                else -> if (ch == '-' || ch in '0'..'9') parseNumber() else fail("unexpected_char")
            }
        }

        private fun expectLiteral(literal: String) {
            if (!text.startsWith(literal, pos)) fail("literal")
            pos += literal.length
        }

        private fun parseObject(depth: Int): JsonObject {
            pos++ // '{'
            val fields = LinkedHashMap<String, JsonValue>()
            skipWhitespace()
            if (!atEnd() && text[pos] == '}') {
                pos++
                return JsonObject(fields)
            }
            while (true) {
                skipWhitespace()
                if (atEnd() || text[pos] != '"') fail("object_key")
                val key = parseString()
                skipWhitespace()
                if (atEnd() || text[pos] != ':') fail("object_colon")
                pos++
                val value = parseValue(depth + 1)
                fields[key] = value
                skipWhitespace()
                if (atEnd()) fail("object_end")
                when (text[pos]) {
                    ',' -> pos++
                    '}' -> { pos++; return JsonObject(fields) }
                    else -> fail("object_separator")
                }
            }
        }

        private fun parseArray(depth: Int): JsonArray {
            pos++ // '['
            val items = ArrayList<JsonValue>()
            skipWhitespace()
            if (!atEnd() && text[pos] == ']') {
                pos++
                return JsonArray(items)
            }
            while (true) {
                items.add(parseValue(depth + 1))
                skipWhitespace()
                if (atEnd()) fail("array_end")
                when (text[pos]) {
                    ',' -> pos++
                    ']' -> { pos++; return JsonArray(items) }
                    else -> fail("array_separator")
                }
            }
        }

        private fun parseString(): String {
            pos++ // '"'
            val sb = StringBuilder()
            while (true) {
                if (atEnd()) fail("string_end")
                val ch = text[pos++]
                when {
                    ch == '"' -> return sb.toString()
                    ch == '\\' -> {
                        if (atEnd()) fail("escape_end")
                        when (val esc = text[pos++]) {
                            '"' -> sb.append('"')
                            '\\' -> sb.append('\\')
                            '/' -> sb.append('/')
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                if (pos + 4 > text.length) fail("unicode_escape")
                                val hex = text.substring(pos, pos + 4)
                                if (!hex.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) {
                                    fail("unicode_escape")
                                }
                                sb.append(hex.toInt(16).toChar())
                                pos += 4
                            }
                            else -> fail("escape")
                        }
                    }
                    ch < ' ' -> fail("control_char")
                    else -> sb.append(ch)
                }
            }
        }

        private fun parseNumber(): JsonNumber {
            val start = pos
            if (text[pos] == '-') pos++
            if (atEnd()) fail("number")
            if (text[pos] == '0') {
                pos++
            } else if (text[pos] in '1'..'9') {
                while (!atEnd() && text[pos] in '0'..'9') pos++
            } else {
                fail("number")
            }
            if (!atEnd() && text[pos] == '.') {
                pos++
                if (atEnd() || text[pos] !in '0'..'9') fail("number")
                while (!atEnd() && text[pos] in '0'..'9') pos++
            }
            if (!atEnd() && (text[pos] == 'e' || text[pos] == 'E')) {
                pos++
                if (!atEnd() && (text[pos] == '+' || text[pos] == '-')) pos++
                if (atEnd() || text[pos] !in '0'..'9') fail("number")
                while (!atEnd() && text[pos] in '0'..'9') pos++
            }
            return JsonNumber(text.substring(start, pos))
        }
    }
}
