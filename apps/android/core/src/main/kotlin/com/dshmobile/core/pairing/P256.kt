package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.Hex
import org.bouncycastle.asn1.x9.ECNamedCurveTable
import org.bouncycastle.asn1.x9.X9ECParameters
import org.bouncycastle.math.ec.ECCurve
import org.bouncycastle.math.ec.ECPoint
import org.bouncycastle.math.ec.FixedPointCombMultiplier
import java.math.BigInteger

/**
 * P-256 群运算封装：**全部使用 BouncyCastle 1.80.2 的 secp256r1 曲线/点算术**，不自行实现曲线公式。
 *
 * - 标量：32 字节大端，范围 [0, n)；w0/w1 由 40 字节大端整数 mod n 得到（PakeMhf.deriveScalars）。
 * - 点：未压缩编码 0x04 || X || Y（65 字节）；解码时严格校验长度、前缀、坐标域与曲线方程，拒绝恒等点。
 * - 固定基点乘法（G/M/N）使用 BC FixedPointCombMultiplier；任意点（shareV、shareP、L）使用 BC ECPoint.multiply。
 *
 * 常数时间说明：BC 的 Java 实现不承诺对所有标量乘法提供严格常数时间（任意点乘法尤其如此）；
 * 协议层 MAC/确认比较使用 constantTimeEquals。残余侧信道风险记录于实现说明文档。
 */
object P256 {
    /** RFC 9383 / pake-js 固定点 M（未压缩）。 */
    const val M_HEX =
        "04886e2f97ace46e55ba9dd7242579f2993b64e16ef3dcab95afd497333d8fa12f" +
            "5ff355163e43ce224e0b0e65ff02ac8e5c7be09419c785e0ca547d55a12e2d20"
    /** RFC 9383 / pake-js 固定点 N（未压缩）。 */
    const val N_HEX =
        "04d8bbd6c639c62937b04d997f38c3770719c629d7014d49a24b4f98baa1292b49" +
            "07d60aa6bfade45008a636337f5168c64d9bd36034808cd564490b1e656edbe7"

    private val params: X9ECParameters = ECNamedCurveTable.getByName("secp256r1")
        ?: throw IllegalStateException("BouncyCastle secp256r1 unavailable")
    private val curve: ECCurve = params.curve
    val order: BigInteger = params.n

    private val basePoint: ECPoint = params.g.normalize()
    private val mPoint: ECPoint = decodeInternal(Hex.decode(M_HEX), "M")
    private val nPoint: ECPoint = decodeInternal(Hex.decode(N_HEX), "N")
    private val fixedMultiplier = FixedPointCombMultiplier()

    /** 40 字节（或任意长度）大端整数 mod n → 32 字节大端（用于 MHF 输出两半）。 */
    fun scalarModOrder(bytes: ByteArray): ByteArray {
        if (bytes.isEmpty()) throw ProtocolException("pake_failed", "scalar", "empty")
        return scalarToBytes(BigInteger(1, bytes).mod(order))
    }

    /** 解析 32 字节大端标量，要求 0 < v < n（allowZero=true 时允许 0）。 */
    fun scalarFromBytes(bytes: ByteArray, field: String, allowZero: Boolean = false): BigInteger {
        if (bytes.size != 32) throw ProtocolException("pake_failed", field, "scalar_length")
        val value = BigInteger(1, bytes)
        if (value >= order) throw ProtocolException("pake_failed", field, "scalar_range")
        if (!allowZero && value.signum() == 0) throw ProtocolException("pake_failed", field, "scalar_zero")
        return value
    }

    /** 标量 → 32 字节大端；要求 0 <= v < n。 */
    fun scalarToBytes(value: BigInteger): ByteArray {
        if (value.signum() < 0 || value >= order) {
            throw ProtocolException("pake_failed", "scalar", "scalar_range")
        }
        val raw = value.toByteArray()
        val out = ByteArray(32)
        val src = if (raw.size > 32 && raw[0].toInt() == 0) raw.copyOfRange(1, raw.size) else raw
        if (src.size > 32) throw ProtocolException("pake_failed", "scalar", "scalar_range")
        System.arraycopy(src, 0, out, 32 - src.size, src.size)
        return out
    }

    /** 严格解析未压缩点（65B，0x04 前缀，坐标在域内，满足曲线方程，非恒等点）。 */
    fun decodeUncompressed(bytes: ByteArray, field: String): ECPoint = decodeInternal(bytes, field)

    /** 点 → 未压缩编码（65B）；恒等点拒绝。 */
    fun encodeUncompressed(point: ECPoint, field: String = "point"): ByteArray {
        val normalized = try {
            point.normalize()
        } catch (_: RuntimeException) {
            throw ProtocolException("pake_failed", field, "point")
        }
        if (normalized.isInfinity) throw ProtocolException("pake_failed", field, "point_identity")
        val encoded = try {
            normalized.getEncoded(false)
        } catch (_: RuntimeException) {
            throw ProtocolException("pake_failed", field, "point")
        }
        if (encoded.size != PakeConstants.SHARE_BYTES || encoded[0] != 0x04.toByte()) {
            throw ProtocolException("pake_failed", field, "point_encoding")
        }
        return encoded
    }

    /** 固定点 M / N 的未压缩编码（65B；用于 SPAKE2+ transcript）。 */
    fun encodeM(): ByteArray = encodeUncompressed(mPoint, "M")
    fun encodeN(): ByteArray = encodeUncompressed(nPoint, "N")

    /** 固定基点 G 的标量乘（x·G / w1·G）。 */
    fun multiplyBase(scalar: BigInteger): ECPoint =
        fixedMultiplier.multiply(basePoint, scalar).normalize()

    /** w0·M（固定点 M）。 */
    fun multiplyM(scalar: BigInteger): ECPoint =
        fixedMultiplier.multiply(mPoint, scalar).normalize()

    /** w0·N（固定点 N）。 */
    fun multiplyN(scalar: BigInteger): ECPoint =
        fixedMultiplier.multiply(nPoint, scalar).normalize()

    /** 任意点标量乘（BC ECPoint.multiply）。 */
    fun multiplyPoint(point: ECPoint, scalar: BigInteger): ECPoint =
        point.multiply(scalar).normalize()

    private fun decodeInternal(bytes: ByteArray, field: String): ECPoint {
        if (bytes.size != PakeConstants.SHARE_BYTES || bytes[0] != 0x04.toByte()) {
            throw ProtocolException("pake_failed", field, "uncompressed_point")
        }
        val x = BigInteger(1, bytes.copyOfRange(1, 33))
        val y = BigInteger(1, bytes.copyOfRange(33, 65))
        if (!curve.isValidFieldElement(x) || !curve.isValidFieldElement(y)) {
            throw ProtocolException("pake_failed", field, "point_range")
        }
        val point = try {
            curve.createPoint(x, y)
        } catch (_: RuntimeException) {
            throw ProtocolException("pake_failed", field, "point")
        }
        if (point.isInfinity) throw ProtocolException("pake_failed", field, "point_identity")
        val valid = try {
            point.isValid
        } catch (_: RuntimeException) {
            false
        }
        if (!valid) throw ProtocolException("pake_failed", field, "point")
        return point.normalize()
    }
}
