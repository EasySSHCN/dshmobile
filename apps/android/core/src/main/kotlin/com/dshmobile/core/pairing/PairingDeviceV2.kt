package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.crypto.utf8
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.relay.RelayUrlPolicy

/**
 * 协议 v2 PAKE 设备端（prover：手机）状态机，对齐 protocol PairingDeviceV2：
 *
 *   created → pake_start_sent → pake_verified → pake_confirmed
 *   任何失败路径 → failed（不可继续；需重新获取邀请/口令）
 *
 * 流程：
 *   1. 解析邀请（PakeInvite.parse）→ 构造本类（口令取参数 code 或邀请内 code；scrypt → w0/w1）
 *   2. buildPakeStart() → 发送 {v:2,t:"pair",step:"pake_start",pairingId,suite,shareP}
 *   3. receivePakeVerify(frame) → 计算 Z/V/K，常量时间校验 confirmV；失败立即置 failed，绝不产出 confirm
 *   4. buildPakeConfirm() → 发送 {v:2,t:"pair",step:"pake_confirm",pairingId,suite,confirmP}
 *   5. pairingSecret() → 16B pairingSecret（灌入 v1 配对密钥调度的 offerSecret 位置；v1 握手仍走 v1 帧）
 *
 * 约束：不联网、不落盘、不打印任何秘密；口令字符串无法在 JVM 内可靠清零（残余风险见实现说明）。
 * 本类只覆盖 PAKE 预认证层；v1 device_hello/host_hello/SAS/finish 属后续 M1b 状态机。
 */
class PairingDeviceV2(
    private val invite: PakeInviteV2,
    code: String? = null,
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    xScalar: ByteArray? = null,
    /** relay URL 策略：默认 STRICT（仅 wss://）；debug-only 本地传输由 app 层传入 DEBUG_LOCALHOST_WS。 */
    private val relayPolicy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
) {
    enum class State {
        CREATED,
        PAKE_START_SENT,
        PAKE_VERIFIED,
        PAKE_CONFIRMED,
        FAILED,
    }

    private var state: State = State.CREATED
    private val w0: ByteArray
    private val w1: ByteArray
    private val context: ByteArray
    private val idP: String
    private val idV: String
    private val fixedX: ByteArray? = xScalar?.copyOf()
    private var x: ByteArray? = null
    private var shareP: ByteArray? = null
    private var confirmP: ByteArray? = null
    private var pairingSecretValue: ByteArray? = null

    init {
        PakeInvite.validateNormalized(invite, relayPolicy)
        PakeInvite.verifyHostFingerprint(invite)
        val codeSource = code ?: invite.code
            ?: throw ProtocolException("pairing_bad_qr", "code", "required")
        if (invite.exp <= Math.floorDiv(nowMs(), 1000L)) {
            throw ProtocolException("pairing_expired", "qr.exp", "expired")
        }
        val normalized = PakeCode.normalize(codeSource, "code")
        val salt = invite.saltBytes()
        val mhfOutput = PakeMhf.derive(normalized, salt, invite.pake.idP, invite.pake.idV)
        val scalars = try {
            PakeMhf.deriveScalars(mhfOutput)
        } finally {
            wipe(mhfOutput)
        }
        w0 = scalars.w0
        w1 = scalars.w1
        idP = invite.pake.idP
        idV = invite.pake.idV
        context = PakeInvite.buildContext(invite)
    }

    fun getState(): State = state

    /**
     * prover → verifier：pair.pake_start（shareP = x·G + w0·M）。
     * 过期 → failed + pairing_expired；代数/随机失败 → failed + pake_failed。
     */
    fun buildPakeStart(): PakeStartFrame {
        if (state != State.CREATED) {
            throw ProtocolException("pairing_state", "state", "expected_created")
        }
        if (invite.exp <= Math.floorDiv(nowMs(), 1000L)) {
            fail()
            throw ProtocolException("pairing_expired", "qr.exp", "expired")
        }
        val started = try {
            val fixed = fixedX
            if (fixed != null) Spake2PlusP256.clientStartWithScalar(w0, fixed) else Spake2PlusP256.clientStart(w0)
        } catch (_: ProtocolException) {
            fail()
            throw ProtocolException("pake_failed", "code", "client_start")
        } catch (_: RuntimeException) {
            fail()
            throw ProtocolException("pake_failed", "code", "client_start")
        }
        x = started.x
        shareP = started.shareP
        state = State.PAKE_START_SENT
        return PakeStartFrame(invite.pid, PakeConstants.SUITE, B64Url.encode(started.shareP))
    }

    /** 解析并处理 pair.pake_verify（等价 receivePakeVerify(PakeFrames.parseVerify(value))）。 */
    fun receivePakeVerify(value: JsonValue) = receivePakeVerify(PakeFrames.parseVerify(value))

    /**
     * 校验 pair.pake_verify：计算 Z/V/K 并常量时间比较 confirmV。
     * - 状态不符/重放：pairing_state（不改状态）
     * - pairingId 不匹配：failed + pairing_bad_proof
     * - 过期：failed + pairing_expired
     * - 点非法/代数失败：failed + pake_failed
     * - confirmV 不匹配：failed + pairing_bad_proof（不产出 confirmP，不进入 PAKE_VERIFIED）
     */
    fun receivePakeVerify(frame: PakeVerifyFrame) {
        if (state != State.PAKE_START_SENT || x == null || shareP == null) {
            throw ProtocolException("pairing_state", "state", "expected_pake_start_sent")
        }
        if (frame.suite != PakeConstants.SUITE) {
            throw ProtocolException("suite_unsupported", "pair.pake_verify.suite", "suite")
        }
        if (frame.pairingId != invite.pid) {
            fail()
            throw ProtocolException("pairing_bad_proof", "pair.pake_verify.pairingId", "binding")
        }
        if (invite.exp <= Math.floorDiv(nowMs(), 1000L)) {
            fail()
            throw ProtocolException("pairing_expired", "qr.exp", "expired")
        }
        val shareV = B64Url.decode(
            frame.shareV,
            expectedBytes = PakeConstants.SHARE_BYTES,
            field = "pair.pake_verify.shareV",
        )
        val receivedConfirmV = B64Url.decode(
            frame.confirmV,
            expectedBytes = PakeConstants.CONFIRM_BYTES,
            field = "pair.pake_verify.confirmV",
        )
        var z: ByteArray? = null
        var v: ByteArray? = null
        var keys: PakeKeys? = null
        try {
            val finished = Spake2PlusP256.clientFinish(w0, w1, x!!, shareV)
            z = finished.z
            v = finished.v
            val derived = Spake2PlusP256.deriveKeys(
                context,
                idP.utf8(),
                idV.utf8(),
                w0,
                shareP!!,
                shareV,
                finished.z,
                finished.v,
            )
            keys = derived
            if (!Spake2PlusP256.verifyConfirmation(derived.confirmV, receivedConfirmV)) {
                fail()
                throw ProtocolException("pairing_bad_proof", "pair.pake_verify.confirmV", "mac")
            }
            confirmP = derived.confirmP.copyOf()
            pairingSecretValue = Spake2PlusP256.pairingSecret(derived.kShared, context)
            state = State.PAKE_VERIFIED
        } catch (e: ProtocolException) {
            fail()
            if (e.code == "pake_failed") {
                throw ProtocolException("pake_failed", "pair.pake_verify", "pake")
            }
            throw e
        } catch (_: RuntimeException) {
            fail()
            throw ProtocolException("pake_failed", "pair.pake_verify", "pake")
        } finally {
            wipe(z, v, shareV, receivedConfirmV)
            keys?.wipeSecrets()
        }
    }

    /**
     * prover → verifier：pair.pake_confirm（confirmP）。
     * 仅 PAKE_VERIFIED 可调用一次；成功后状态 pake_confirmed 并清零临时标量。
     */
    fun buildPakeConfirm(): PakeConfirmFrame {
        if (state != State.PAKE_VERIFIED) {
            throw ProtocolException("pairing_state", "state", "expected_pake_verified")
        }
        val cp = confirmP ?: throw ProtocolException("pairing_state", "state", "expected_pake_verified")
        confirmP = null
        state = State.PAKE_CONFIRMED
        val encoded = B64Url.encode(cp)
        wipe(w0, w1, x, shareP, cp, fixedX)
        x = null
        shareP = null
        return PakeConfirmFrame(invite.pid, PakeConstants.SUITE, encoded)
    }

    /** 解析并处理 pair.pake_error（等价 receivePakeError(PakeFrames.parseError(value))）。 */
    fun receivePakeError(value: JsonValue): PakeErrorFrame = receivePakeError(PakeFrames.parseError(value))

    /** 收到网关的 pair.pake_error：pairingId 匹配时置 failed；返回已校验的帧供上层映射文案。 */
    fun receivePakeError(frame: PakeErrorFrame): PakeErrorFrame {
        if (frame.pairingId == invite.pid) fail()
        return frame
    }

    /**
     * 16B pairingSecret（仅 pake_confirmed 后可取）。返回副本，调用方负责保管/清零。
     * 该值灌入 v1 配对密钥调度的 offerSecret 位置（derivePairingKeySchedule），后续仍用 v1 帧完成配对。
     */
    fun pairingSecret(): ByteArray {
        if (state != State.PAKE_CONFIRMED) {
            throw ProtocolException("pairing_state", "state", "expected_pake_confirmed")
        }
        val secret = pairingSecretValue
            ?: throw ProtocolException("pairing_state", "state", "expected_pake_confirmed")
        return secret.copyOf()
    }

    /** 尽力清零全部临时秘密并将状态置 failed（配对流程结束/放弃时调用）。 */
    fun destroy() {
        fail()
    }

    private fun fail() {
        state = State.FAILED
        wipe(w0, w1, x, shareP, confirmP, pairingSecretValue, fixedX)
        x = null
        shareP = null
        confirmP = null
        pairingSecretValue = null
    }
}
