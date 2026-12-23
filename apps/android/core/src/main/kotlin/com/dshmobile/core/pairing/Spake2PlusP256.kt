package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.Hkdf
import com.dshmobile.core.crypto.HmacSha256
import com.dshmobile.core.crypto.constantTimeEquals
import com.dshmobile.core.crypto.utf8
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.security.SecureRandom

/** clientStart 输出：临时标量 x（32B）与 shareP（65B 未压缩点）。 */
class PakeClientStart(val x: ByteArray, val shareP: ByteArray)

/** clientFinish 输出：Z、V（65B 未压缩点）。 */
class PakeClientFinish(val z: ByteArray, val v: ByteArray)

/** SPAKE2+ deriveKeys 输出（RFC 9383 §3.4 / pake-js deriveKeys）。 */
class PakeKeys(
    val kMain: ByteArray,
    val kConfirmP: ByteArray,
    val kConfirmV: ByteArray,
    val kShared: ByteArray,
    val confirmP: ByteArray,
    val confirmV: ByteArray,
) {
    internal fun wipeSecrets() {
        wipe(kMain, kConfirmP, kConfirmV, kShared, confirmP, confirmV)
    }
}

/** verifier 侧 serverRespond 输出（参考实现/测试用）。 */
class PakeServerResponse(
    val y: ByteArray,
    val shareV: ByteArray,
    val z: ByteArray,
    val v: ByteArray,
)

/**
 * SPAKE2+ P-256 编排（对齐 @cipherman/pake-js@0.1.1 p256 套件与 RFC 9383）：
 *
 * - 群运算/点编解码全部委托 BouncyCastle 1.80.2（见 P256）。
 * - 哈希/HMAC/HKDF 使用 BC（HmacSha256 / Hkdf）；MHF 使用 BC SCrypt（PakeMhf）。
 * - transcript 采用库的 u64 小端长度前缀：context, idProver, idVerifier, M, N, shareP, shareV, Z, V, w0。
 * - K_main = SHA256(TT)；K_confirmP/V = HKDF(K_main, "", "ConfirmationKeys", 64)；
 *   K_shared = HKDF(K_main, "", "SharedKey", 32)；
 *   confirmP = HMAC(K_confirmP, shareV)；confirmV = HMAC(K_confirmV, shareP)。
 * - pairingSecret = HKDF-SHA256(K_shared, salt=SHA-256(context), info="dsh-mobile/v2|pairing-secret", 16)。
 *
 * 角色：手机 = prover（clientStart/clientFinish），网关 = verifier（serverRespond；参考实现仅用于测试互通）。
 */
object Spake2PlusP256 {
    private const val CONFIRM_KEYS_INFO = "ConfirmationKeys"
    private const val SHARED_KEY_INFO = "SharedKey"
    private val random = SecureRandom()

    /** verifier 注册：L = w1·G（65B）。 */
    fun registerVerifier(w1: ByteArray): ByteArray {
        val scalar = P256.scalarFromBytes(w1, "w1", allowZero = false)
        return P256.encodeUncompressed(P256.multiplyBase(scalar), "L")
    }

    /** prover 启动（随机 x）：shareP = x·G + w0·M。 */
    fun clientStart(w0: ByteArray): PakeClientStart = clientStartWithScalar(w0, sampleScalarBytes())

    /** prover 启动（固定标量 x，仅测试/向量使用；生产走 clientStart）。 */
    fun clientStartWithScalar(w0: ByteArray, x: ByteArray): PakeClientStart {
        val w0Scalar = P256.scalarFromBytes(w0, "w0", allowZero = false)
        val xScalar = P256.scalarFromBytes(x, "x", allowZero = false)
        val shareP = P256.multiplyBase(xScalar).add(P256.multiplyM(w0Scalar))
        return PakeClientStart(
            x = P256.scalarToBytes(xScalar),
            shareP = P256.encodeUncompressed(shareP, "shareP"),
        )
    }

    /** prover 完成：Z = x·(shareV − w0·N)，V = w1·(shareV − w0·N)；拒绝恒等点。 */
    fun clientFinish(w0: ByteArray, w1: ByteArray, x: ByteArray, shareV: ByteArray): PakeClientFinish {
        val w0Scalar = P256.scalarFromBytes(w0, "w0", allowZero = false)
        val w1Scalar = P256.scalarFromBytes(w1, "w1", allowZero = false)
        val xScalar = P256.scalarFromBytes(x, "x", allowZero = false)
        val yPoint = P256.decodeUncompressed(shareV, "shareV")
        val yMinusW0N = yPoint.subtract(P256.multiplyN(w0Scalar))
        val zPoint = P256.multiplyPoint(yMinusW0N, xScalar)
        val vPoint = P256.multiplyPoint(yMinusW0N, w1Scalar)
        return PakeClientFinish(
            z = P256.encodeUncompressed(zPoint, "Z"),
            v = P256.encodeUncompressed(vPoint, "V"),
        )
    }

    /** verifier 应答（随机 y；参考实现/测试用）。 */
    fun serverRespond(w0: ByteArray, l: ByteArray, shareP: ByteArray): PakeServerResponse =
        serverRespondWithScalar(w0, l, shareP, sampleScalarBytes())

    /**
     * verifier 应答（固定标量 y，仅测试/向量使用）：
     *   shareV = y·G + w0·N；Z = y·(shareP − w0·M)；V = y·L。
     */
    fun serverRespondWithScalar(
        w0: ByteArray,
        l: ByteArray,
        shareP: ByteArray,
        y: ByteArray,
    ): PakeServerResponse {
        val w0Scalar = P256.scalarFromBytes(w0, "w0", allowZero = false)
        val yScalar = P256.scalarFromBytes(y, "y", allowZero = false)
        val lPoint = P256.decodeUncompressed(l, "L")
        val xPoint = P256.decodeUncompressed(shareP, "shareP")
        val shareV = P256.multiplyBase(yScalar).add(P256.multiplyN(w0Scalar))
        val xMinusW0M = xPoint.subtract(P256.multiplyM(w0Scalar))
        val zPoint = P256.multiplyPoint(xMinusW0M, yScalar)
        val vPoint = P256.multiplyPoint(lPoint, yScalar)
        return PakeServerResponse(
            y = P256.scalarToBytes(yScalar),
            shareV = P256.encodeUncompressed(shareV, "shareV"),
            z = P256.encodeUncompressed(zPoint, "Z"),
            v = P256.encodeUncompressed(vPoint, "V"),
        )
    }

    /**
     * SPAKE2+ 密钥调度（对齐 pake-js deriveKeys）：
     * context/idProver/idVerifier 为原始 UTF-8 字节；M/N 为未压缩点常量；
     * shareP/shareV/Z/V 为 65B 未压缩点；w0 为 32B 大端标量。
     */
    fun deriveKeys(
        context: ByteArray,
        idProver: ByteArray,
        idVerifier: ByteArray,
        w0: ByteArray,
        shareP: ByteArray,
        shareV: ByteArray,
        z: ByteArray,
        v: ByteArray,
    ): PakeKeys {
        if (w0.size != 32) throw ProtocolException("pake_failed", "w0", "scalar_length")
        if (shareP.size != PakeConstants.SHARE_BYTES || shareV.size != PakeConstants.SHARE_BYTES ||
            z.size != PakeConstants.SHARE_BYTES || v.size != PakeConstants.SHARE_BYTES
        ) {
            throw ProtocolException("pake_failed", "transcript", "point_length")
        }
        val mBytes = P256.encodeM()
        val nBytes = P256.encodeN()
        val tt = buildTranscript(
            context,
            idProver,
            idVerifier,
            mBytes,
            nBytes,
            shareP,
            shareV,
            z,
            v,
            w0,
        )
        val kMain = HmacSha256.sha256(tt)
        val emptySalt = ByteArray(0)
        val confirmKeys = Hkdf.sha256(kMain, emptySalt, CONFIRM_KEYS_INFO.utf8(), 64)
        val kConfirmP = confirmKeys.copyOfRange(0, 32)
        val kConfirmV = confirmKeys.copyOfRange(32, 64)
        wipe(confirmKeys)
        val kShared = Hkdf.sha256(kMain, emptySalt, SHARED_KEY_INFO.utf8(), 32)
        val confirmP = HmacSha256.mac(kConfirmP, shareV)
        val confirmV = HmacSha256.mac(kConfirmV, shareP)
        return PakeKeys(kMain, kConfirmP, kConfirmV, kShared, confirmP, confirmV)
    }

    /** 常量时间比较确认 MAC（expected 与 received 等长）。 */
    fun verifyConfirmation(expected: ByteArray, received: ByteArray): Boolean =
        constantTimeEquals(expected, received)

    /** pairingSecret = HKDF-SHA256(K_shared, salt=SHA-256(context), info="dsh-mobile/v2|pairing-secret", 16)。 */
    fun pairingSecret(kShared: ByteArray, context: ByteArray): ByteArray =
        Hkdf.sha256(
            kShared,
            HmacSha256.sha256(context),
            PakeConstants.PAIRING_SECRET_INFO.utf8(),
            PakeConstants.PAIRING_SECRET_BYTES,
        )

    /** 与 pake-js 相同的 48 字节大端 mod n 非零标量采样（最多 64 次）。 */
    private fun sampleScalarBytes(): ByteArray {
        for (tries in 0 until 64) {
            val bytes = ByteArray(48)
            random.nextBytes(bytes)
            val scalar = BigInteger(1, bytes).mod(P256.order)
            if (scalar.signum() != 0) return P256.scalarToBytes(scalar)
        }
        throw ProtocolException("pake_failed", "x", "rng")
    }

    /** 库同款 transcript：每段 u64 小端长度前缀 + 原始字节，按固定顺序串联。 */
    private fun buildTranscript(vararg parts: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        for (part in parts) {
            val len = part.size.toLong()
            for (i in 0 until 8) {
                out.write(((len ushr (8 * i)) and 0xffL).toInt())
            }
            out.write(part)
        }
        return out.toByteArray()
    }
}
