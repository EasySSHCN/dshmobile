package com.dshmobile.app.model

import com.dshmobile.app.state.ConnectTask
import com.dshmobile.app.state.ConnectTimer

/**
 * 0.2.2「快速配对（自动确认 SAS）」共享文案/常量与自动确认状态机（对齐 Harmony `FastPairingLogic.ets`）。
 *
 * 安全边界（双端统一约定，文案逐字一致）：
 *  - 默认关闭；设置项只在本次由扫码/粘贴显式发起的配对中生效，开关值在提交时快照固定；
 *  - 仅跳过人工点「一致，确认配对」：不改加密/PAKE/SAS 计算，不绕过服务器/电脑端校验，不改变确认帧顺序；
 *  - SAS 出现后至少展示 [SAS_VISIBLE_MS] 毫秒再触发一次自动确认；用户手动确认/取消、失败/超时/过期/页面退出
 *    均立即取消定时器；
 *  - 已配对连接、重连、device auth 等非显式配对入口不经过本状态机，不会自动确认。
 *
 * 定时器由 [ConnectTimer] 注入（生产 = 守护单线程 ScheduledExecutorService；JVM 测试 = 手动推进的假时钟）。
 */
object FastPairingLogic {
    /** 设置项持久化键（Boolean，默认 false；与 Harmony `FAST_PAIRING_AUTO_CONFIRM_KEY` 同名）。 */
    const val KEY_FAST_PAIRING_AUTO_CONFIRM = "fastPairingAutoConfirm"

    /** 设置项标题（与 Harmony 共用，逐字一致）。 */
    const val TITLE_FAST_PAIRING_AUTO_CONFIRM = "快速配对（自动确认 SAS）"

    /** 设置项说明（与 Harmony 共用，逐字一致；含安全取舍提示）。 */
    const val DESC_FAST_PAIRING_AUTO_CONFIRM = "扫码/粘贴提交后自动确认 SAS，跳过人工核对；仅可信环境使用。"

    /** SAS 出现后至少短暂展示的毫秒数（透明参考窗口），随后自动发送原确认动作。 */
    const val SAS_VISIBLE_MS = 1200L

    /** 偏好值归一化：仅显式 true 才开启；缺省/非布尔一律按默认 false。 */
    fun normalizeFastPairingAutoConfirm(value: Boolean?): Boolean = value == true

    /**
     * A1 本机确认门 × DSMP1-03 顺序无关契约（与 Harmony `fastPairingAutoConfirmAllowed` 对齐）：
     *  - 门关闭（邀请无 requireLocalSasConfirm，含 pairing-tool fastPairing 修复后的快速配对邀请）：
     *    开关开启即允许自动确认（全自动：手机确认 → 一次往返完成 → 会话列表页）；
     *  - 门开启：默认禁止自动确认（保持 A1 手工核对）；但网关已下发 pair.confirm_policy(order=any)
     *    证明支持顺序无关会合时，可在 begin 后调用 [FastPairingAutoConfirm.unlockGateForOrderAgnostic]
     *    解锁自动确认（手机先自动确认 → 等 PC 卡确认 → 同 proof 重发完成）。
     */
    fun autoConfirmAllowed(settingOn: Boolean?, requireLocalSasConfirm: Boolean?): Boolean =
        normalizeFastPairingAutoConfirm(settingOn) && requireLocalSasConfirm != true
}

/**
 * 快速配对自动确认状态机（每次显式配对一个会话；AppController 在显式提交时 begin）。
 *
 *  - [begin]：提交时快照显式标志与开关值，取消旧定时器并激活本次会话；
 *  - [onSasShown]：仅显式 + 开关开启 + 未确认/未取消/未调度时，在 [FastPairingLogic.SAS_VISIBLE_MS] 后回调一次；
 *  - [onManualConfirm]/[onCancelOrFailure]：取消未触发定时器并封闭本次会话，之后不再自动确认；
 *  - [reset]：配对成功/彻底清理时复位全部会话状态。
 *
 * 防重复：token 在调度/取消/触发时递增；旧回调即使被错误触发也会被 token 校验丢弃；重复 onSasShown 不产生第二个定时器。
 */
class FastPairingAutoConfirm(private val scheduler: ConnectTimer) {
    private var explicit: Boolean = false
    private var settingOn: Boolean = false
    /** begin 时快照：仅当「开关 ON 且被 A1 门压制」时为 true；unlockGateForOrderAgnostic 只解这种情况。 */
    private var blockedByGate: Boolean = false
    private var task: ConnectTask? = null
    private var autoConfirmed: Boolean = false
    private var closed: Boolean = false
    private var token: Long = 0L

    /**
     * 显式配对提交时调用：快照本次开关值并清理上一次会话的定时器。
     * requireLocalSasConfirm=true（A1 本机确认门启用）时默认压制自动确认，
     * 待网关 pair.confirm_policy(order=any) 到达后可由 [unlockGateForOrderAgnostic] 解锁。
     */
    fun begin(explicit: Boolean, settingOn: Boolean, requireLocalSasConfirm: Boolean = false) {
        cancelPending()
        this.explicit = FastPairingLogic.normalizeFastPairingAutoConfirm(explicit)
        val settingOnNormalized = FastPairingLogic.normalizeFastPairingAutoConfirm(settingOn)
        this.settingOn = settingOnNormalized && requireLocalSasConfirm != true
        // 仅显式（fastPairing）配对会话才可能被门压制并被 confirm_policy(any) 解锁；
        // 非显式/人工流程不解锁（unlockGateForOrderAgnostic 只发生在自动/顺序无关会合语义下）。
        this.blockedByGate = explicit && settingOnNormalized && requireLocalSasConfirm == true
        autoConfirmed = false
        closed = false
    }

    /**
     * SAS 状态就绪（控制器收到 SAS）：符合条件时调度 1200ms 后回调一次并返回 true；否则不调度并返回 false。
     * 重复调用不会产生第二个定时器。
     */
    fun onSasShown(onAutoConfirm: () -> Unit): Boolean = schedule(onAutoConfirm, restart = false)

    /**
     * SAS 卡片已真正显示在屏幕上（UI 布局/绘制后的回调）：从此刻重新计满
     * [FastPairingLogic.SAS_VISIBLE_MS] 再自动确认，保证 SAS 在屏幕上至少停留该时长。
     * 只推迟、不提前；重复调用同样只保留最后调度的一个定时器，仍然只触发一次。
     */
    fun onSasDisplayed(onAutoConfirm: () -> Unit): Boolean = schedule(onAutoConfirm, restart = true)

    private fun schedule(onAutoConfirm: () -> Unit, restart: Boolean): Boolean {
        if (!explicit || !settingOn || closed || autoConfirmed) return false
        if (task != null && !restart) return false
        cancelPending()
        val scheduledToken = ++token
        task = scheduler.schedule(FastPairingLogic.SAS_VISIBLE_MS) {
            if (scheduledToken != token) return@schedule
            task = null
            if (!explicit || !settingOn || closed || autoConfirmed) return@schedule
            token++
            autoConfirmed = true
            onAutoConfirm()
        }
        return true
    }

    /** 用户主动确认：取消未触发定时器，之后不再自动确认（避免重复 confirm）。 */
    fun onManualConfirm() {
        cancelPending()
        closed = true
    }

    /** 用户取消、失败、超时、过期、断线或页面退出：取消定时器并封闭本次会话。 */
    fun onCancelOrFailure() {
        cancelPending()
        closed = true
    }

    /** 配对成功/彻底清理：取消定时器并复位全部会话状态。 */
    fun reset() {
        cancelPending()
        explicit = false
        settingOn = false
        blockedByGate = false
        autoConfirmed = false
        closed = false
    }

    /**
     * DSMP1-03：网关已下发 pair.confirm_policy(order=any)（顺序无关会合可用）时解锁本会话自动确认。
     * 仅当本次为显式配对、未取消/未确认时生效；幂等，返回是否发生了解锁。
     * 解锁后若 SAS 已展示，调用方需重新 onSasShown/onSasDisplayed 补挂定时器。
     */
    fun unlockGateForOrderAgnostic(): Boolean {
        if (!blockedByGate || closed || autoConfirmed) return false
        blockedByGate = false
        settingOn = true
        return true
    }

    fun isExplicit(): Boolean = explicit
    fun isSettingOnSnapshot(): Boolean = settingOn
    fun isArmed(): Boolean = task != null
    fun hasAutoConfirmed(): Boolean = autoConfirmed
    fun isClosed(): Boolean = closed

    private fun cancelPending() {
        token++
        task?.cancel()
        task = null
    }
}
