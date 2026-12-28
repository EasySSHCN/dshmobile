package com.dshmobile.app.model

import com.dshmobile.app.clipboard.ClipboardPort
import com.dshmobile.core.pairing.PairingLogic
import com.dshmobile.core.pairing.PairingScanLogic
import com.dshmobile.core.relay.RelayUrlPolicy

/** 配对提交请求（kind: v1 / v2）。 */
data class PairingSubmit(val kind: String, val raw: String, val code: String)

/**
 * 配对页纯逻辑（对齐 Harmony PairPage 0.2.1）：
 *  - 扫码：合法 DSH 载荷原文写剪贴板 → 填框/填口令 → 自动提交（v1 / v2 内嵌 code）或聚焦口令（v2 无 code）；
 *  - 粘贴 JSON 备选：回填不自动提交；
 *  - 8 位口令：仅持有合法 v2 邀请时启用；满 8 位自动提交一次；仅口令无邀请恒拒绝；
 *  - 不打印/不落盘邀请、口令、SAS。
 */
class PairingScreenModel(
    private val clipboard: ClipboardPort,
    /** relay URL 策略：默认 STRICT（仅 wss://）；debug-only 本地传输由 AppController 传入 DEBUG_LOCALHOST_WS。 */
    private val relayPolicy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
) {
    var inviteText: String = ""
        private set
    var codeInput: String = ""
        private set
    var notice: String = ""
        private set
    var noticeIsError: Boolean = false
        private set
    var scanning: Boolean = false
        private set
    private var autoSubmittedCode: String = ""

    fun setScanning(value: Boolean) {
        scanning = value
        if (value) { notice = ""; noticeIsError = false }
    }

    /** 手动编辑邀请输入框。 */
    fun onInviteTextChange(value: String) {
        inviteText = value
    }

    fun codeInputEnabled(now: Long): Boolean {
        val info = PairingScanLogic.classifyPairPayload(inviteText, now, relayPolicy)
        return info.ok && info.version == 2
    }

    fun codePreview(): String = if (codeInput.length == 8) "口令：" + PairingScanLogic.formatPairCode(codeInput) else ""

    private fun setNotice(message: String, isError: Boolean) {
        notice = message
        noticeIsError = isError
    }

    /** 扫码失败/取消错误映射（QrScanContract 错误码 → 中文提示；取消不算错误）。 */
    fun onScanError(error: String?) {
        scanning = false
        when (error) {
            "cancelled" -> setNotice("已取消扫码", false)
            "camera_permission_denied" -> setNotice("未授予相机权限，无法扫码；可改用“粘贴 JSON”配对，或到系统设置中开启相机权限。", true)
            "scan_timeout" -> setNotice("扫码超时，请重试或改用“粘贴 JSON”", true)
            "camera_unavailable" -> setNotice("无法使用相机，请重试或改用“粘贴 JSON”", true)
            "no_content", null -> setNotice("未识别到二维码内容，请重试或改用“粘贴 JSON”", true)
            else -> setNotice("扫码失败，请重试或改用“粘贴 JSON”", true)
        }
    }

    /**
     * 扫码原文（未 trim）：仅合法 DSH 载荷写剪贴板/填框；非法/过期不写不填不提交。
     * 返回需提交的配对请求（无则 null）。
     */
    fun onScannedRaw(raw: String, now: Long): PairingSubmit? {
        scanning = false
        val info = PairingScanLogic.classifyPairPayload(raw, now, relayPolicy)
        val decision = PairingScanLogic.decideScanAction(info)
        if (!info.ok) {
            setNotice(decision.error, true)
            return null
        }
        val written = clipboard.writeRawText(raw)
        inviteText = raw
        codeInput = decision.codeToFill
        autoSubmittedCode = ""
        if (written) {
            setNotice("已识别配对内容并填入输入框；完整内容已写入系统剪贴板。配对完成后可清空剪贴板，勿转发或截图。", false)
        } else {
            setNotice("已识别配对内容并填入输入框，但写入系统剪贴板失败；可直接提交，或稍后重试扫码/手动粘贴。", false)
        }
        if (decision.focusCode) {
            setNotice("已填入 v2 配对邀请，请输入电脑端显示的 8 位口令（输入满 8 位后自动提交）。", false)
            return null
        }
        if (decision.autoSubmit) {
            return if (info.version == 1) PairingSubmit("v1", raw, "")
            else PairingSubmit("v2", raw, decision.codeToFill)
        }
        return null
    }

    /** 粘贴备选（用户手势读取剪贴板后）：不自动提交。 */
    fun onPastedRaw(raw: String, now: Long): Boolean {
        val result = PairingScanLogic.applyPastedPairText(raw, now, relayPolicy)
        if (!result.fillInvite) {
            setNotice(result.message, true)
            return false
        }
        inviteText = result.text
        if (result.info.ok && result.info.version == 2) codeInput = result.codeToFill
        else if (result.info.ok && result.info.version == 1) codeInput = ""
        autoSubmittedCode = ""
        setNotice(result.message, result.isError)
        return true
    }

    /** 从系统剪贴板粘贴（读取失败给提示）。 */
    fun pasteFromClipboard(now: Long): Boolean {
        val text = clipboard.readText()
        if (text == null) {
            setNotice("读取剪贴板失败，请长按输入框使用系统粘贴", true)
            return false
        }
        return onPastedRaw(text, now)
    }

    /**
     * 8 位口令输入变化（onChange）：只保留数字；<8 位仅提示；=8 位且持有合法 v2 邀请（未内嵌口令）时自动提交一次。
     * 返回需提交的配对请求（无则 null）。
     */
    fun onCodeChange(value: String, now: Long, pairBusy: Boolean): PairingSubmit? {
        val digits = PairingScanLogic.extractPairCodeDigits(value)
        codeInput = digits
        if (digits.length < 8) {
            autoSubmittedCode = ""
            val check = PairingScanLogic.checkPairCodeInput(digits)
            if (digits.isNotEmpty()) setNotice(check.message, false)
            return null
        }
        val info = PairingScanLogic.classifyPairPayload(inviteText, now, relayPolicy)
        if (!info.ok || info.version != 2) {
            setNotice("请先扫描电脑端二维码或粘贴邀请 JSON；仅输入 8 位口令不会发起配对", true)
            return null
        }
        if (!info.needsCode) return null
        if (autoSubmittedCode == digits) return null
        if (pairBusy) return null
        autoSubmittedCode = digits
        val decision = PairingScanLogic.decidePakeSubmit(inviteText, digits, now, relayPolicy)
        if (!decision.canSubmit) {
            setNotice(decision.message, true)
            return null
        }
        setNotice("", false)
        return PairingSubmit("v2", inviteText, decision.code)
    }

    /** 「开始配对」/「重试」：按载荷版本分流。 */
    fun submit(now: Long, pairBusy: Boolean): PairingSubmit? {
        if (pairBusy) return null
        val raw = inviteText
        if (raw.trim().isEmpty()) return null
        val info = PairingScanLogic.classifyPairPayload(raw, now, relayPolicy)
        if (!info.ok) {
            setNotice(info.message, true)
            return null
        }
        if (info.version == 1) {
            setNotice("", false)
            return PairingSubmit("v1", raw, "")
        }
        if (info.version != 2) {
            setNotice("配对内容版本不受支持，请升级 APP 后重试", true)
            return null
        }
        val decision = PairingScanLogic.decidePakeSubmit(raw, codeInput, now, relayPolicy)
        if (!decision.canSubmit) {
            setNotice(decision.message, true)
            return null
        }
        setNotice("", false)
        return PairingSubmit("v2", raw, decision.code)
    }

    fun clearClipboard() {
        val ok = clipboard.clear()
        setNotice(if (ok) "已清空系统剪贴板" else "清空剪贴板失败，请手动清除", !ok)
    }

    /** 配对失败区文案（复用 core PairingLogic.pairFailureDisplay）。 */
    fun failureDisplay(error: String): String = PairingLogic.pairFailureDisplay(error)

    /** 配对重试前复位自动提交去重。 */
    fun resetAutoSubmit() {
        autoSubmittedCode = ""
    }
}
