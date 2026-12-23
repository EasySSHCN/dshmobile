package com.dshmobile.app.pairing

import com.dshmobile.app.clipboard.ClipboardPort
import com.dshmobile.core.pairing.PairingScanLogic
import com.dshmobile.core.relay.RelayUrlPolicy

/**
 * 扫码/粘贴 → 分类校验 → 剪贴板 → 回填写框 → 自动提交 的底层回调接口（供 阶段 配对页直接复用）。
 *
 * 对齐 Harmony PairingScanLogic.decideScanAction / applyPastedPairText 与 B/C 方案：
 *  - 扫码：core.PairingScanLogic.classifyPairPayload(raw, now) 分类；
 *      · 非法/过期/非 DSH → 不写剪贴板、不填框、不提交，只回调 host.showMessage(info.message)；
 *      · 合法 v1 → 原始 raw 写系统剪贴板 → fillInvite(raw) → submitPairing()（自动提交进 SAS）；
 *      · 合法 v2 含内嵌 code → 写剪贴板 → fillInvite(raw) → fillCode(code) → submitPairing()；
 *      · 合法 v2 无 code → 写剪贴板 → fillInvite(raw) → focusCodeField()（不自动提交，输入满 8 位由
 *        shouldAutoSubmitCode/decidePakeSubmit 触发）；
 *  - 粘贴 JSON 备选（用户手势）：applyPastedPairText → 非空文本原样 fillInvite；合法 v2 内嵌 code 顺带
 *    fillCode；不自动提交；提示 host.showMessage(message)。
 *  - 防重复提交：同一 raw 文本自动提交只触发一次（resetDedupe() 后允许重新提交）；host.submitPairing()
 *    内仍应结合 PairingController 的 started 状态门禁（阶段 UI）。
 *  - 不打印/不日志任何 QR 内容、口令或剪贴板文本。
 */
class PairingScanHandoff(
    private val clipboard: ClipboardPort,
    /** relay URL 策略：默认 STRICT（仅 wss://）；debug-only 本地传输由 AppContainer 传入 DEBUG_LOCALHOST_WS。 */
    private val relayPolicy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    interface Host {
        fun fillInvite(raw: String)
        fun fillCode(code: String)
        fun focusCodeField()
        fun submitPairing()
        fun showMessage(message: String)
    }

    data class ScanOutcome(
        val info: PairingScanLogic.PairPayloadInfo,
        val action: PairingScanLogic.PairScanDecision,
        val wroteClipboard: Boolean,
        val autoSubmitted: Boolean,
    )

    data class PasteOutcome(
        val result: PairingScanLogic.PairPasteResult,
        val filled: Boolean,
    )

    private var lastAutoSubmittedRaw: String? = null

    /** 扫码解码成功回调：raw = 二维码原始文本（未 trim）。 */
    fun onDecodedScan(raw: String, host: Host): ScanOutcome {
        val info = PairingScanLogic.classifyPairPayload(raw, now(), relayPolicy)
        val action = PairingScanLogic.decideScanAction(info)
        if (!info.ok) {
            host.showMessage(info.message)
            return ScanOutcome(info, action, false, false)
        }
        val wrote = clipboard.writeRawText(raw)
        if (action.fillInvite) host.fillInvite(raw)
        if (action.codeToFill.isNotEmpty()) host.fillCode(action.codeToFill)
        if (action.focusCode) host.focusCodeField()
        var submitted = false
        if (action.autoSubmit && lastAutoSubmittedRaw != raw) {
            lastAutoSubmittedRaw = raw
            host.submitPairing()
            submitted = true
        }
        return ScanOutcome(info, action, wrote, submitted)
    }

    /** 粘贴 JSON 备选（系统粘贴/读取剪贴板后调用）；不自动提交。 */
    fun onPastedText(raw: String, host: Host): PasteOutcome {
        val result = PairingScanLogic.applyPastedPairText(raw, now(), relayPolicy)
        if (!result.fillInvite) {
            host.showMessage(result.message)
            return PasteOutcome(result, false)
        }
        host.fillInvite(result.text)
        if (result.codeToFill.isNotEmpty()) host.fillCode(result.codeToFill)
        host.showMessage(result.message)
        return PasteOutcome(result, true)
    }

    /** 从系统剪贴板读取并回填（需在用户手势/前台 Activity 调用；Android 10+ 受限读取）。 */
    fun pasteFromClipboard(host: Host): PasteOutcome = onPastedText(clipboard.readText().orEmpty(), host)

    /** 用户点“开始配对”或输入满 8 位自动提交时（阶段）使用：仅受访客口令/邀请校验约束，不接受仅口令。 */
    fun decideSubmit(inviteText: String, codeInput: String): PairingScanLogic.PairCodeSubmitResult =
        PairingScanLogic.decidePakeSubmit(inviteText, codeInput, now(), relayPolicy)

    fun resetDedupe() {
        lastAutoSubmittedRaw = null
    }
}
