package com.dshmobile.app.model

/**
 * 设备通道首连时序策略（纯逻辑，可主机复算；对齐 Harmony `model/ReconnectLogic.ets`）。
 *
 * 背景（CH-A Android M2 窗 2026-12-20，缺陷2）：
 *  - 配对 finish（e2e）到达手机后，relay/bridge 侧 `device_register` 需要额外时间落盘
 *    （CH-A 实测 device.hello 13.236s → relay unauthenticated 13.237s → bridge device_register
 *    13.310s；Harmony 窗8 观测约 0.57s）。配对成功后立刻连 `/v1/ws/device` 会把
 *    `{v:1,t:"device.hello"}` 发在注册生效之前，relay 返回 error `unauthenticated` + close 1008。
 *  - relay 的 1008 属于终端关闭；Android RelayClient 会置 offline，不会自动重连，配对成功后
 *    首连因此直接红字失败。
 *
 * 修复策略（与 Harmony p23 一致）：
 *  1. 配对完成后先等待 [POST_PAIR_CONNECT_DELAY_MS]（800ms）再发起设备通道首连；
 *  2. 首连恢复窗口内，`offline` 且 detail 含 `terminal 1008` + `unauthenticated` → 有限重试，
 *     退避 [AUTH_RETRY_BACKOFF_MS]（500ms → 1500ms），最多 [MAX_AUTH_RETRIES]（2）次；
 *  3. `terminal 4001`（设备被吊销/顶替）→ 不重试，直接给认证失败文案；
 *  4. 重试期间保持“正在连接…”，不显示错误；重试成功清除错误；重试耗尽才显示明确文案；
 *  5. 连接防重入/状态守卫由 AppController 用 live 状态 + 代次（generation）保证。
 */
// TODO(二期·需求②连接保活): 镜像 Harmony 0.2.2 实现——档位约束(off/12h/24h/7d/永久)驱动周期探测节奏(60s/5min,
// 低于 relay deviceBurst=10/60rpm 限流 10x 余量) + 指数退避自动重连; 终态 1008/4000/4001 与
// unauthenticated/forbidden/conflict 永不自动重连(红线); classifyOfflineDetail 断因分类;
// SessionService ctrl 计数封顶(N=3 -> host_offline); rekey_required 不算断线; 重连走持久 relayToken
// -> ctrl device_connected -> ReconnectHost 新临时密钥 hs 三步, 不需重新配对; 四态状态点绿点锚定
// hs finish/e2e 实证时间戳(PC 离线不伪装在线)。方案: docs/方案-保活与设置分类-20261221.md §2.4。

object ReconnectLogic {
    const val POST_PAIR_CONNECT_DELAY_MS: Long = 800L
    val AUTH_RETRY_BACKOFF_MS: LongArray = longArrayOf(500L, 1_500L)
    const val MAX_AUTH_RETRIES: Int = 2
    const val DEVICE_AUTH_FAILED_TEXT: String = "设备认证失败，请重新配对"
    const val DEVICE_CONNECTING_TEXT: String = "正在连接…"

    /**
     * C1-offline 修复（方案一 A）：用户点「重新连接」（connection=="offline"）后的手动重连窗口。
     * 窗口内 keepalive=off 档维持退避重试并上报 reconnecting（UI「正在连接电脑端」可采样）；
     * 窗口内成功 → authenticated；窗口到期仍失败 → offline（detail relay_offline，UI「电脑端离线」）。
     */
    const val MANUAL_RECONNECT_WINDOW_MS: Long = 20_000L

    /** 手动重连窗口终点（毫秒时间戳）；非手动连接返回 0（无窗口）。 */
    fun manualReconnectWindowUntilMs(nowMs: Long, manualReconnect: Boolean): Long =
        if (manualReconnect) nowMs + MANUAL_RECONNECT_WINDOW_MS else 0L

    /** 手动重连窗口是否仍活跃：untilMs<=0（非手动）或 nowMs>=untilMs（已到期）均不活跃。 */
    fun reconnectWindowActive(nowMs: Long, untilMs: Long): Boolean = untilMs > 0L && nowMs < untilMs

    /** relay error 帧的 unauthenticated 在恢复窗口内延迟显示（由离线分支统一重试/报错）。 */
    fun isRetryableDeviceAuthCode(code: String): Boolean = code == "unauthenticated"

    /**
     * 配对后首连的瞬时认证失败：RelayClient 终态 offline detail 形如
     * `terminal 1008 unauthenticated`。仅 1008 且带 unauthenticated 才算；其它 1008 原因
     * （forbidden/conflict 等）不按瞬时认证失败重试。
     */
    fun isTransientDeviceAuthOffline(state: String, detail: String): Boolean {
        if (state != "offline") return false
        if (!detail.contains("terminal 1008")) return false
        return detail.contains("unauthenticated")
    }

    /** relay 终态 4001：设备已吊销/被顶替，绝不自动重试。 */
    fun isRevokedDeviceOffline(state: String, detail: String): Boolean {
        if (state != "offline") return false
        return detail.contains("terminal 4001")
    }

    /** retriesDone = 已完成的认证重试次数；最多再重试 [MAX_AUTH_RETRIES] 次。 */
    fun shouldRetryDeviceAuth(retriesDone: Int): Boolean = retriesDone in 0 until MAX_AUTH_RETRIES

    /** 下一次认证重试延迟：500ms → 1500ms（越界钳到最后一档）。 */
    fun deviceAuthRetryDelayMs(retriesDone: Int): Long {
        val idx = if (retriesDone < 0) 0 else retriesDone.coerceAtMost(AUTH_RETRY_BACKOFF_MS.lastIndex)
        return AUTH_RETRY_BACKOFF_MS[idx]
    }

    /** 连接处于进行中/已就绪：禁止重复发起 connect。 */
    fun isLiveDeviceConnectionState(state: String): Boolean =
        state == "connecting" || state == "open" || state == "authenticated"
}
