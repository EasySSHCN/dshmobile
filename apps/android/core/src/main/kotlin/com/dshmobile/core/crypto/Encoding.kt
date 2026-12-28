package com.dshmobile.core.crypto

import com.dshmobile.core.ProtocolException
import java.security.MessageDigest
import java.util.Base64

/** 十六进制（小写输出；解析严格偶数长度）。 */
object Hex {
    private const val DIGITS = "0123456789abcdef"

    fun encode(bytes: ByteArray): String {
        val out = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            val v = b.toInt() and 0xff
            out.append(DIGITS[v ushr 4]).append(DIGITS[v and 0x0f])
        }
        return out.toString()
    }

    fun decode(hex: String, field: String = "hex"): ByteArray {
        if (hex.length % 2 != 0) throw ProtocolException("base64_invalid", field, "hex")
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            val hi = hexDigit(hex[i * 2])
            val lo = hexDigit(hex[i * 2 + 1])
            if (hi < 0 || lo < 0) throw ProtocolException("base64_invalid", field, "hex")
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }

    private fun hexDigit(ch: Char): Int = when (ch) {
        in '0'..'9' -> ch - '0'
        in 'a'..'f' -> ch - 'a' + 10
        in 'A'..'F' -> ch - 'A' + 10
        else -> -1
    }
}

/**
 * 严格无填充 base64url（RFC 4648 §5）：
 * - 只接受 [A-Za-z0-9_-]；拒绝 '='、空白、其他字符；
 * - 拒绝长度 % 4 == 1、拒绝非规范尾比特（重编码必须逐字符一致）；
 * - 可选校验解码后字节数。
 */
object B64Url {
    private fun isUrlCode(ch: Char): Boolean =
        ch in '0'..'9' || ch in 'A'..'Z' || ch in 'a'..'z' || ch == '-' || ch == '_'

    fun encode(bytes: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun decode(
        input: String,
        expectedBytes: Int? = null,
        allowEmpty: Boolean = false,
        field: String = "value",
    ): ByteArray {
        if (input.isEmpty()) {
            if (allowEmpty) return ByteArray(0)
            throw ProtocolException("base64_invalid", field, "empty")
        }
        if (input.length % 4 == 1) throw ProtocolException("base64_invalid", field, "base64url")
        for (ch in input) {
            if (!isUrlCode(ch)) throw ProtocolException("base64_invalid", field, "base64url")
        }
        val padded = input + "=".repeat((4 - input.length % 4) % 4)
        val decoded = try {
            Base64.getUrlDecoder().decode(padded)
        } catch (_: IllegalArgumentException) {
            throw ProtocolException("base64_invalid", field, "base64url")
        }
        // 规范尾比特检查：重编码必须与输入逐字符一致。
        if (encode(decoded) != input) throw ProtocolException("base64_invalid", field, "canonical")
        if (expectedBytes != null && decoded.size != expectedBytes) {
            throw ProtocolException("base64_invalid", field, "length")
        }
        return decoded
    }
}

fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean =
    a.size == b.size && MessageDigest.isEqual(a, b)

fun String.utf8(): ByteArray = toByteArray(Charsets.UTF_8)
