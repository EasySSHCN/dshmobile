package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import org.bouncycastle.crypto.generators.SCrypt
import java.io.ByteArrayOutputStream

/** scrypt → 标量（w0 / w1 各 32 字节大端）。 */
class PakeScalars(val w0: ByteArray, val w1: ByteArray)

/** verifier 侧材料：w0、L = w1·G；w1/mhfOutput 仅用于本地派生，调用方用后应清零。 */
class PakeVerifierMaterial(
    val w0: ByteArray,
    val w1: ByteArray,
    val mhfOutput: ByteArray,
    val L: ByteArray,
)

/**
 * MHF（memory-hard function）：scrypt N=16384, r=8, p=1, dkLen=80（BouncyCastle SCrypt）。
 *
 * 输入编码（对齐 protocol buildPakeMhfInput）：
 *   "dsh-mobile/v2|pake-pw|" || u32be(len(code)) || code || u32be(len(idP)) || idP
 *   || u32be(len(idV)) || idV
 */
object PakeMhf {
    /** 口令 → MHF 输入（应用层编码，不是密码原语）。 */
    fun buildInput(code: String, idP: String, idV: String): ByteArray {
        val normalized = PakeCode.normalize(code, "code")
        val codeBytes = normalized.toByteArray(Charsets.US_ASCII)
        val idPBytes = idP.toByteArray(Charsets.UTF_8)
        val idVBytes = idV.toByteArray(Charsets.UTF_8)
        val out = ByteArrayOutputStream(
            PakeConstants.PW_DOMAIN.length + 4 + codeBytes.size + 4 + idPBytes.size + 4 + idVBytes.size,
        )
        out.write(PakeConstants.PW_DOMAIN.toByteArray(Charsets.US_ASCII))
        writeU32be(out, codeBytes.size)
        out.write(codeBytes)
        writeU32be(out, idPBytes.size)
        out.write(idPBytes)
        writeU32be(out, idVBytes.size)
        out.write(idVBytes)
        return out.toByteArray()
    }

    /** scrypt(P, salt, N=16384, r=8, p=1, dkLen=80)。 */
    fun derive(code: String, salt: ByteArray, idP: String, idV: String): ByteArray {
        if (salt.size != PakeConstants.SALT_BYTES) {
            throw ProtocolException("schema_invalid", "salt", "length")
        }
        val input = buildInput(code, idP, idV)
        return try {
            SCrypt.generate(
                input,
                salt,
                PakeConstants.MHF_N,
                PakeConstants.MHF_R,
                PakeConstants.MHF_P,
                PakeConstants.MHF_DK_LEN,
            )
        } catch (_: RuntimeException) {
            throw ProtocolException("pake_failed", "code", "derive")
        }
    }

    /**
     * MHF 输出 80B → 两半各 40B 按大端整数 mod n → 32B 大端标量。
     * 与 @cipherman/pake-js p256.deriveScalars 等价。
     */
    fun deriveScalars(mhfOutput: ByteArray): PakeScalars {
        if (mhfOutput.size < PakeConstants.MHF_DK_LEN || mhfOutput.size % 2 != 0) {
            throw ProtocolException("pake_failed", "mhfOutput", "length")
        }
        val half = mhfOutput.size / 2
        val w0 = P256.scalarModOrder(mhfOutput.copyOfRange(0, half))
        val w1 = P256.scalarModOrder(mhfOutput.copyOfRange(half, mhfOutput.size))
        return PakeScalars(w0, w1)
    }

    /** 口令 + 盐 → (w0, w1, L = w1·G)；verifier 只应保留 (w0, L)。 */
    fun deriveVerifierMaterial(code: String, salt: ByteArray, idP: String, idV: String): PakeVerifierMaterial {
        val mhfOutput = derive(code, salt, idP, idV)
        try {
            val scalars = deriveScalars(mhfOutput)
            val w1Scalar = P256.scalarFromBytes(scalars.w1, "w1", allowZero = false)
            val L = P256.encodeUncompressed(P256.multiplyBase(w1Scalar))
            return PakeVerifierMaterial(scalars.w0, scalars.w1, mhfOutput, L)
        } catch (e: ProtocolException) {
            wipe(mhfOutput)
            throw e
        }
    }

    private fun writeU32be(out: ByteArrayOutputStream, value: Int) {
        out.write((value ushr 24) and 0xff)
        out.write((value ushr 16) and 0xff)
        out.write((value ushr 8) and 0xff)
        out.write(value and 0xff)
    }
}

/** 敏感字节清零（尽力而为；JVM 字符串/复制无法保证完全清除）。 */
internal fun wipe(vararg arrays: ByteArray?) {
    for (array in arrays) {
        if (array != null) array.fill(0)
    }
}
