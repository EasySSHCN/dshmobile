package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.protocol.V1
import com.dshmobile.core.protocol.V1Keys
import com.dshmobile.core.relay.RelayUrlPolicy

/**
 * 手机端扫码/粘贴配对载荷、剪贴板回填、自动提交决策与 8 位口令校验的纯逻辑
 * （移植自 Harmony model/PairingScanLogic.ets，文案逐字一致）。
 *
 * 约定（对齐 protocol v2 定稿）：
 *  - v1 QR：{v:1, relay, pid, offer, hostPub, hostFp, exp}；扫码后自动提交 v1 配对。
 *  - v2 PAKE 邀请：严格键集 {v:2, mode:"pake", relay, pid, hostPub, hostFp, exp,
 *    pake:{suite,salt,idP,idV,mhf}, code?}（没有 embedCode 字段）；含 code 时扫码自动提交，
 *    省略 code 时等待用户输入 8 位口令后提交。
 *  - 8 位口令：8 位 ASCII 数字；只接受数字，拒绝其它字符与短口令。
 *  - 绝不提供“仅 8 位口令、没有邀请 JSON/扫码邀请”的入口。
 *  - 只有校验通过的 DSH 载荷才写系统剪贴板；写剪贴板使用原始 raw 文本（不 trim、不重序列化）。
 */
object PairingScanLogic {
    const val PAIR_SCAN_MAX_BYTES = PairingLimits.SCAN_MAX_BYTES
    const val PAIR_CODE_DIGITS = PairingLimits.CODE_DIGITS

    private val CODE_SUITE = PakeConstants.SUITE
    private val MHF_NAME = "scrypt"
    private const val MHF_N = PakeConstants.MHF_N
    private const val MHF_R = PakeConstants.MHF_R
    private const val MHF_P = PakeConstants.MHF_P
    private const val MHF_DKLEN = PakeConstants.MHF_DK_LEN

    private val V2_ALLOWED = setOf("v", "mode", "relay", "pid", "hostPub", "hostFp", "exp", "pake", "code", "requireLocalSasConfirm")
    private val PAKE_ALLOWED = setOf("suite", "salt", "idP", "idV", "mhf")
    private val MHF_ALLOWED = setOf("name", "N", "r", "p", "dkLen")
    private val EIGHT_DIGITS = Regex("^[0-9]{8}$")
    private val SAFE_ID = Regex("^[A-Za-z0-9_-]{4,128}$")

    /** 扫码/粘贴载荷分类结果（ok=false 时 errorKey/message 说明原因）。 */
    data class PairPayloadInfo(
        val ok: Boolean,
        /** 0=非 DSH/非法；1=v1 QR；2=v2 PAKE 邀请。 */
        val version: Int,
        /** "qr"（v1）| "pake"（v2）| ""。 */
        val mode: String,
        /** 原始文本（未 trim，用于剪贴板原样写入与输入框回填）。 */
        val raw: String,
        /** 仅用于校验/解析的 trim 后文本。 */
        val trimmed: String,
        val relay: String,
        val pid: String,
        val exp: Long,
        /** v2 内嵌 8 位口令（无内嵌时为空串）。 */
        val embeddedCode: String,
        /** v2 且未内嵌口令：需要用户输入 8 位口令。 */
        val needsCode: Boolean,
        /** '' | 'empty' | 'too_large' | 'not_json' | 'not_dsh' | 'version_unsupported' | 'bad_fields' |
         *  'suite_unsupported' | 'mhf_unsupported' | 'bad_code' | 'expired' */
        val errorKey: String,
        val message: String,
    )

    /** 扫码成功后的行为决策（页面按此写剪贴板/填框/自动提交）。 */
    data class PairScanDecision(
        val writeClipboard: Boolean,
        val fillInvite: Boolean,
        val codeToFill: String,
        val autoSubmit: Boolean,
        /** 'v1' | 'v2_embedded' | 'await_code' | 'none' */
        val submitKind: String,
        val focusCode: Boolean,
        val error: String,
    )

    /** 粘贴备选（用户手势读取剪贴板后的回填结果；不自动提交）。 */
    data class PairPasteResult(
        val fillInvite: Boolean,
        val text: String,
        val codeToFill: String,
        val info: PairPayloadInfo,
        val message: String,
        val isError: Boolean,
    )

    data class PairCodeInputResult(val ok: Boolean, val code: String, val formatted: String, val message: String)

    data class PairCodeSubmitResult(
        val canSubmit: Boolean,
        val code: String,
        val info: PairPayloadInfo,
        val message: String,
    )

    private fun rejected(raw: String, trimmed: String, version: Int, errorKey: String, message: String) =
        PairPayloadInfo(false, version, "", raw, trimmed, "", "", 0, "", false, errorKey, message)

    private fun stringOf(obj: JsonObject, key: String): String? = (obj[key] as? JsonString)?.value

    private fun integerOf(value: JsonValue?): Long? {
        val d = (value as? JsonNumber)?.raw?.toDoubleOrNull() ?: return null
        if (!d.isFinite() || d != Math.floor(d) || Math.abs(d) > 9_007_199_254_740_991.0) return null
        return d.toLong()
    }

    private fun isValidRelayUrl(relay: String?, policy: RelayUrlPolicy): Boolean =
        relay != null && policy.isValidRelayUrl(relay)

    private fun isValidB64(value: String?, bytes: Int): Boolean {
        if (value == null) return false
        return try {
            com.dshmobile.core.crypto.B64Url.decode(value, expectedBytes = bytes, field = "value")
            true
        } catch (_: ProtocolException) {
            false
        }
    }

    /** 8 位 ASCII 数字（口令内嵌形式必须严格 8 位数字）。 */
    fun isEightDigits(value: String): Boolean = EIGHT_DIGITS.matches(value)

    /** 输入框过滤：仅保留数字，最多 8 位（可接受粘贴的 XXXX-XXXX 形式）。 */
    fun extractPairCodeDigits(input: String): String {
        val out = StringBuilder()
        for (ch in input) {
            if (ch in '0'..'9') {
                out.append(ch)
                if (out.length >= PAIR_CODE_DIGITS) break
            }
        }
        return out.toString()
    }

    /** 规范化 8 位口令：允许空格/连字符/制表/换行分隔，必须恰好 8 位 ASCII 数字，其它字符/长度一律返回 ''。 */
    fun normalizePairCode(input: String): String {
        val out = StringBuilder()
        for (ch in input) {
            if (ch == ' ' || ch == '-' || ch == '\t' || ch == '\n' || ch == '\r') continue
            if (ch < '0' || ch > '9') return ""
            out.append(ch)
        }
        return if (out.length == PAIR_CODE_DIGITS) out.toString() else ""
    }

    /** 输入框显示格式化：超过 4 位时在第 4 位后显示连字符（12345 -> 1234-5；满 8 位 -> 1234-5678）。 */
    fun displayPairCodeInput(input: String): String {
        val digits = extractPairCodeDigits(input)
        return if (digits.length <= 4) digits else digits.substring(0, 4) + "-" + digits.substring(4)
    }

    /** 口令输入框一次编辑的结果：数字、带连字符的显示文本、显示文本中的光标（UTF-16 offset）。 */
    data class PairCodeFieldEdit(val digits: String, val formatted: String, val cursor: Int)

    /**
     * 口令输入框一次编辑的纯逻辑（Compose TextFieldValue.onValueChange 使用）。
     *
     * root cause（P-06）：输入框此前用 String 值 + onValueChange 重写为第 4 位后插入/移除连字符的显示串，
     * 第 5 位起文本长度突变，TextField 的光标按旧 offset 保留，连续快速注入时后续数字被插到错误位置
     * （68497701 → 6849-7017）。这里只做纯映射：先提取数字（≤8），再生成显示串，
     * 光标按“原始光标前的数字个数”映射到显示串（>4 位时跳过连字符），从而追加、中部插入、删除、
     * 粘贴（带/不带连字符）后光标都跟随同一个逻辑数字位置。
     */
    fun applyPairCodeFieldEdit(rawText: String, rawCursor: Int): PairCodeFieldEdit {
        val digits = extractPairCodeDigits(rawText)
        val formatted = displayPairCodeInput(digits)
        var digitsBefore = 0
        val limit = rawCursor.coerceIn(0, rawText.length)
        for (i in 0 until limit) {
            if (rawText[i] in '0'..'9') {
                digitsBefore++
                if (digitsBefore >= PAIR_CODE_DIGITS) break
            }
        }
        digitsBefore = digitsBefore.coerceAtMost(digits.length)
        val cursor = if (formatted.length > 4 && digitsBefore > 4) digitsBefore + 1 else digitsBefore
        return PairCodeFieldEdit(digits, formatted, cursor.coerceIn(0, formatted.length))
    }

    /** 显示格式化：8 位 -> XXXX-XXXX；否则返回 ''。 */
    fun formatPairCode(code: String): String {
        val digits = normalizePairCode(code)
        if (digits.length != PAIR_CODE_DIGITS) return ""
        return digits.substring(0, 4) + "-" + digits.substring(4)
    }

    /** 8 位口令输入校验（用于 UI 提示/手动提交前校验；空输入不算错误）。 */
    fun checkPairCodeInput(input: String): PairCodeInputResult {
        val trimmed = input.trim()
        if (trimmed.isEmpty()) return PairCodeInputResult(false, "", "", "")
        val digits = normalizePairCode(trimmed)
        if (digits.length == PAIR_CODE_DIGITS) {
            return PairCodeInputResult(true, digits, formatPairCode(digits), "")
        }
        var count = 0
        var hasOther = false
        for (ch in trimmed) {
            if (ch in '0'..'9') count++
            else if (ch != ' ' && ch != '-' && ch != '\t' && ch != '\n' && ch != '\r') hasOther = true
        }
        if (hasOther) return PairCodeInputResult(false, "", "", "口令只能包含 8 位数字（0-9）")
        val formatted = if (count == PAIR_CODE_DIGITS) formatPairCode(extractPairCodeDigits(trimmed)) else ""
        return PairCodeInputResult(false, "", formatted, "口令需为 8 位数字（当前 $count 位）")
    }

    private fun classifyV1(raw: String, trimmed: String, nowMs: Long, policy: RelayUrlPolicy): PairPayloadInfo {
        var relay = ""
        var pid = ""
        var exp = 0L
        try {
            val qr = QrCodec.parseQrJson(trimmed, policy)
            relay = qr.relay; pid = qr.pid; exp = qr.exp
        } catch (e: ProtocolException) {
            return when (e.code) {
                "version_unsupported" ->
                    rejected(raw, trimmed, 1, "version_unsupported", "配对内容版本不受支持，请升级 APP 后重试")
                "schema_invalid" ->
                    rejected(raw, trimmed, 1, "too_large", "二维码内容过长，不是 DSH 配对二维码")
                else ->
                    rejected(raw, trimmed, 1, "bad_fields", "不是有效的 DSH 配对二维码（字段缺失或格式不正确）")
            }
        }
        if (exp <= Math.floorDiv(nowMs, 1000L)) {
            return rejected(raw, trimmed, 1, "expired", "配对二维码已过期，请在电脑端重新生成")
        }
        return PairPayloadInfo(true, 1, "qr", raw, trimmed, relay, pid, exp, "", false, "", "")
    }

    private fun hasOnlyKeys(obj: JsonObject, allowed: Set<String>): Boolean = obj.keys.all { it in allowed }

    /** v2 邀请内 code 归一化：仅去掉 ASCII 空格与 '-'，恰好 8 位数字。 */
    private fun normalizeInviteCode(value: String): String {
        val digits = value.replace(" ", "").replace("-", "")
        return if (EIGHT_DIGITS.matches(digits)) digits else ""
    }

    private fun classifyV2(raw: String, trimmed: String, obj: JsonObject, nowMs: Long, policy: RelayUrlPolicy): PairPayloadInfo {
        val badFields = "不是有效的 DSH 配对邀请（v2 字段缺失或格式不正确）"
        fun bad(msg: String = badFields, key: String = "bad_fields") = rejected(raw, trimmed, 2, key, msg)

        if (!hasOnlyKeys(obj, V2_ALLOWED)) return bad()
        if (obj.has("requireLocalSasConfirm") && obj["requireLocalSasConfirm"] !is JsonBoolean) return bad()
        if (stringOf(obj, "mode") != "pake") return bad()
        val relay = stringOf(obj, "relay") ?: return bad()
        if (!isValidRelayUrl(relay, policy)) return bad()
        val pid = stringOf(obj, "pid")
        if (pid == null || !SAFE_ID.matches(pid)) return bad()
        val hostPub = stringOf(obj, "hostPub") ?: return bad()
        val hostFp = stringOf(obj, "hostFp") ?: return bad()
        if (!isValidB64(hostPub, V1.PUBLIC_KEY_BYTES) || !isValidB64(hostFp, V1.FINGERPRINT_BYTES)) return bad()
        val hostPubBytes = com.dshmobile.core.crypto.B64Url.decode(hostPub, V1.PUBLIC_KEY_BYTES, field = "hostPub")
        if (V1Keys.hostFingerprint(hostPubBytes) != hostFp) {
            return bad("配对邀请的主机指纹校验失败，请重新生成")
        }
        val exp = integerOf(obj["exp"])
        if (exp == null || exp < 1L) return bad()
        val pake = obj["pake"] as? JsonObject ?: return bad()
        if (!hasOnlyKeys(pake, PAKE_ALLOWED)) return bad()
        val suite = stringOf(pake, "suite")
        if (suite == null || suite.isEmpty()) return bad()
        if (suite != CODE_SUITE) {
            return bad("配对邀请的加密套件不受支持，请升级 APP 或重新生成", "suite_unsupported")
        }
        if (!isValidB64(stringOf(pake, "salt"), 16)) return bad()
        val idP = stringOf(pake, "idP")
        val idV = stringOf(pake, "idV")
        if (idP != PakeConstants.ID_PROVER_PREFIX + pid || idV != PakeConstants.ID_VERIFIER_PREFIX + pid) return bad()
        val mhf = pake["mhf"] as? JsonObject ?: return bad()
        if (!hasOnlyKeys(mhf, MHF_ALLOWED)) return bad()
        val mhfName = stringOf(mhf, "name")
        val mhfN = integerOf(mhf["N"])
        val mhfR = integerOf(mhf["r"])
        val mhfP = integerOf(mhf["p"])
        val mhfDk = integerOf(mhf["dkLen"])
        if (mhfName != MHF_NAME || mhfN != MHF_N.toLong() || mhfR != MHF_R.toLong() ||
            mhfP != MHF_P.toLong() || mhfDk != MHF_DKLEN.toLong()
        ) {
            return bad("配对邀请的口令派生参数不受支持，请升级 APP 或重新生成", "mhf_unsupported")
        }
        var embeddedCode = ""
        var needsCode = true
        if (obj.has("code")) {
            val codeText = stringOf(obj, "code")
            val normalized = if (codeText != null) normalizeInviteCode(codeText) else ""
            if (normalized.length != PAIR_CODE_DIGITS) {
                return bad("二维码内嵌口令格式不正确，请在电脑端重新生成", "bad_code")
            }
            embeddedCode = normalized
            needsCode = false
        }
        if (exp <= Math.floorDiv(nowMs, 1000L)) {
            return rejected(raw, trimmed, 2, "expired", "配对二维码已过期，请在电脑端重新生成")
        }
        return PairPayloadInfo(true, 2, "pake", raw, trimmed, relay, pid, exp, embeddedCode, needsCode, "", "")
    }

    /**
     * A1：邀请是否要求本机确认门。只有通过完整校验的 v1/v2 邀请才读取该标记；
     * 缺省、非法或旧网关邀请一律返回 false（保持快速配对/自动确认行为）。
     */
    fun requiresLocalSasConfirm(
        raw: String,
        nowMs: Long,
        policy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    ): Boolean {
        if (!classifyPairPayload(raw, nowMs, policy).ok) return false
        val obj = try {
            MiniJson.parse(raw.trim()) as? JsonObject
        } catch (_: Exception) {
            null
        } ?: return false
        return (obj["requireLocalSasConfirm"] as? JsonBoolean)?.value == true
    }

    /**
     * 分类并校验扫码/粘贴文本（不抛异常）。raw 原样保留，校验使用 trim 后的文本。
     * nowMs 用于本地过期预判（exp 为 Unix 秒；exp <= now 视为过期）。
     */
    fun classifyPairPayload(
        raw: String,
        nowMs: Long,
        policy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    ): PairPayloadInfo {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) {
            return rejected(raw, trimmed, 0, "empty", "未识别到配对内容，请重试或改用“粘贴 JSON”")
        }
        if (trimmed.toByteArray(Charsets.UTF_8).size > PAIR_SCAN_MAX_BYTES) {
            return rejected(raw, trimmed, 0, "too_large", "二维码内容过长，不是 DSH 配对二维码")
        }
        val parsed: JsonValue = try {
            MiniJson.parse(trimmed)
        } catch (_: Exception) {
            return rejected(raw, trimmed, 0, "not_json", "不是有效的 DSH 配对二维码（内容不是 JSON）")
        }
        val obj = parsed as? JsonObject ?: return rejected(raw, trimmed, 0, "not_dsh", "不是 DSH 配对二维码")
        val version = integerOf(obj["v"]) ?: return rejected(raw, trimmed, 0, "not_dsh", "不是 DSH 配对二维码")
        return when (version) {
            1L -> classifyV1(raw, trimmed, nowMs, policy)
            2L -> classifyV2(raw, trimmed, obj, nowMs, policy)
            else -> rejected(raw, trimmed, 0, "version_unsupported", "配对内容版本不受支持，请升级 APP 后重试")
        }
    }

    /**
     * 扫码成功后的行为决策：
     *  - 仅合法 v1/v2 才写剪贴板 + 填输入框；
     *  - v1 自动提交；v2 含内嵌 code 自动提交；v2 无内嵌 code 聚焦口令输入不自动提交；
     *  - 非法/过期：不写剪贴板、不填框、不提交。
     */
    fun decideScanAction(info: PairPayloadInfo): PairScanDecision {
        if (!info.ok) {
            return PairScanDecision(false, false, "", false, "none", false, info.message)
        }
        if (info.version == 1) {
            return PairScanDecision(true, true, "", true, "v1", false, "")
        }
        if (info.version == 2 && info.mode == "pake") {
            if (!info.needsCode && info.embeddedCode.length == PAIR_CODE_DIGITS) {
                return PairScanDecision(true, true, info.embeddedCode, true, "v2_embedded", false, "")
            }
            return PairScanDecision(true, true, "", false, "await_code", true, "")
        }
        return PairScanDecision(false, false, "", false, "none", false, "不是 DSH 配对二维码")
    }

    /**
     * 粘贴备选（系统粘贴后回填输入框，不自动提交）：
     *  - 非空文本一律原样填入输入框（允许用户手动修改/重试）；
     *  - 合法 v2 内嵌口令时顺带填入口令；非法内容给出可恢复提示（isError=true）。
     */
    fun applyPastedPairText(
        raw: String,
        nowMs: Long,
        policy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    ): PairPasteResult {
        val info = classifyPairPayload(raw, nowMs, policy)
        if (raw.isEmpty()) {
            return PairPasteResult(false, "", "", info, "剪贴板为空或读取失败，请长按输入框使用系统粘贴", true)
        }
        val codeToFill = if (info.ok && info.version == 2) info.embeddedCode else ""
        val message: String
        if (!info.ok) {
            message = "已填入内容，但" + info.message + "；请检查后重试"
        } else if (info.version == 2 && info.needsCode) {
            message = "已填入 v2 配对邀请，请输入电脑端显示的 8 位口令（输入满 8 位后自动提交）"
        } else {
            message = "已填入配对内容，请点击“开始配对”提交"
        }
        return PairPasteResult(true, raw, codeToFill, info, message, !info.ok)
    }

    /** 是否应自动提交（输入框 onChange）：仅 v2 未内嵌口令且恰好 8 位数字。 */
    fun shouldAutoSubmitCode(info: PairPayloadInfo, codeInput: String): Boolean {
        if (!info.ok || info.version != 2 || info.mode != "pake") return false
        if (!info.needsCode) return false
        return normalizePairCode(codeInput).length == PAIR_CODE_DIGITS
    }

    /**
     * 8 位口令提交决策（手动“开始配对”与输入满 8 位自动提交共用）：
     *  - 必须持有合法 v2 邀请 JSON；仅输入口令（无邀请）恒拒绝；
     *  - v2 无内嵌口令：必须输入恰好 8 位数字；
     *  - v2 有内嵌口令：未输入时用内嵌口令；输入但与内嵌不一致则拒绝；
     *  - v1 内容提示直接开始配对，不走口令流程。
     */
    fun decidePakeSubmit(
        inviteText: String,
        codeInput: String,
        nowMs: Long,
        policy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    ): PairCodeSubmitResult {
        val info = classifyPairPayload(inviteText, nowMs, policy)
        if (info.trimmed.isEmpty()) {
            return PairCodeSubmitResult(false, "", info, "请先扫码或粘贴电脑端邀请 JSON；仅输入 8 位口令不会发起配对")
        }
        if (!info.ok) return PairCodeSubmitResult(false, "", info, info.message)
        if (info.version == 1) {
            return PairCodeSubmitResult(false, "", info, "该内容为直接配对二维码，无需输入 8 位口令，请点击“开始配对”")
        }
        if (info.version != 2 || info.mode != "pake") return PairCodeSubmitResult(false, "", info, "不是 8 位口令配对邀请")
        val typed = normalizePairCode(codeInput)
        if (!info.needsCode) {
            if (typed.isNotEmpty() && typed != info.embeddedCode) {
                return PairCodeSubmitResult(false, "", info, "输入的口令与二维码内嵌口令不一致，请重新扫码或核对口令")
            }
            return PairCodeSubmitResult(true, info.embeddedCode, info, "")
        }
        if (typed.length != PAIR_CODE_DIGITS) {
            return PairCodeSubmitResult(false, "", info, if (codeInput.isEmpty()) "请输入电脑端显示的 8 位口令" else "口令需为 8 位数字")
        }
        return PairCodeSubmitResult(true, typed, info, "")
    }
}
