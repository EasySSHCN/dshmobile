package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import java.security.SecureRandom

/**
 * 8 位口令：归一化 / 展示 / 生成（对齐 protocol normalizePakeCode / formatPakeCode / generatePakeCode）。
 *
 * 只接受 ASCII 空格与连字符的移除，去掉后必须恰好 8 个 ASCII 数字；全角数字、制表符、换行等一律拒绝。
 */
object PakeCode {
    /** 归一化口令：去掉 ASCII 空格 ' ' 与 '-'，要求 8 位 ASCII 数字。 */
    fun normalize(value: String, field: String = "code"): String {
        val digits = StringBuilder(PakeConstants.CODE_LENGTH)
        for (ch in value) {
            if (ch == ' ' || ch == '-') continue
            digits.append(ch)
        }
        val text = digits.toString()
        if (text.length != PakeConstants.CODE_LENGTH || text.any { it !in '0'..'9' }) {
            throw ProtocolException("pairing_bad_qr", field, "code_format")
        }
        return text
    }

    /** 展示格式 `XXXX XXXX`。 */
    fun format(code: String): String = "${code.take(4)} ${code.drop(4)}"

    /**
     * 均匀生成 8 位口令（00000000–99999999）。使用拒绝采样避免取模偏差。
     * 仅用于测试/本地生成；生产邀请口令由网关生成。
     */
    fun generate(random: SecureRandom = SecureRandom()): String {
        val range = 0x1_0000_0000L
        val limit = (range / PakeConstants.CODE_MODULUS) * PakeConstants.CODE_MODULUS
        val buf = ByteArray(4)
        while (true) {
            random.nextBytes(buf)
            val value = ((buf[0].toLong() and 0xff) shl 24) or
                ((buf[1].toLong() and 0xff) shl 16) or
                ((buf[2].toLong() and 0xff) shl 8) or
                (buf[3].toLong() and 0xff)
            if (value < limit) {
                return (value % PakeConstants.CODE_MODULUS).toString().padStart(PakeConstants.CODE_LENGTH, '0')
            }
        }
    }
}
