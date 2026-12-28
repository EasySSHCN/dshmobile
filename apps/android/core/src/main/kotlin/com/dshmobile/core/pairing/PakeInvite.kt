package com.dshmobile.core.pairing

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.crypto.B64Url
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.protocol.Transcript
import com.dshmobile.core.protocol.V1Keys
import com.dshmobile.core.relay.RelayUrlPolicy
import java.net.URI
import java.net.URISyntaxException

/** v2 邀请 MHF 参数（固定 scrypt 参数）。 */
data class PakeMhfParams(
    val name: String = "scrypt",
    val N: Int = PakeConstants.MHF_N,
    val r: Int = PakeConstants.MHF_R,
    val p: Int = PakeConstants.MHF_P,
    val dkLen: Int = PakeConstants.MHF_DK_LEN,
)

/** v2 邀请 PAKE 公开参数（不含口令）。 */
data class PakeParams(
    val suite: String,
    val salt: String,
    val idP: String,
    val idV: String,
    val mhf: PakeMhfParams,
)

/**
 * 协议 v2 PAKE 邀请（对齐 protocol PakeQrPayloadV2）。
 * `code` 仅在 embedCode=true 时内嵌；解析后若存在已归一化为 8 位 ASCII 数字。
 * 无 `offer` 字段（与 v1 邀请不同）。
 */
data class PakeInviteV2(
    val v: Int,
    val mode: String,
    val relay: String,
    val pid: String,
    val hostPub: String,
    val hostFp: String,
    val exp: Long,
    val pake: PakeParams,
    val code: String? = null,
    /** A1 本机确认门标记（邀请携带；缺省/旧网关=false 保持自动确认流程）。 */
    val requireLocalSasConfirm: Boolean = false,
) {
    fun saltBytes(): ByteArray = B64Url.decode(pake.salt, expectedBytes = PakeConstants.SALT_BYTES, field = "qr.pake.salt")
    fun pidBytes(): ByteArray = B64Url.decode(pid, expectedBytes = PakeConstants.ID_BYTES, field = "qr.pid")
    fun hostPubBytes(): ByteArray = B64Url.decode(hostPub, expectedBytes = PakeConstants.PUBLIC_KEY_BYTES, field = "qr.hostPub")
    fun hostFpBytes(): ByteArray = B64Url.decode(hostFp, expectedBytes = PakeConstants.FINGERPRINT_BYTES, field = "qr.hostFp")
    fun context(): ByteArray = PakeInvite.buildContext(this)
}

/**
 * v2 邀请解析/校验/context（对齐 protocol validatePakeQrPayloadV2 / parsePakeInvite / buildPakeContext）。
 *
 * 校验顺序（与 Node 一致）：
 *   validate(): 严格键集与字段类型/长度/绑定（不检查 hostFp 实际值、不检查过期）
 *   parse():    JSON 解析 → validate → hostFp == SHA-256(hostPub)[0:16] → exp > floor(nowMs/1000)
 */
object PakeInvite {
    private val REQUIRED_KEYS = listOf("v", "mode", "relay", "pid", "hostPub", "hostFp", "exp", "pake")
    private val OPTIONAL_KEYS = listOf("code", "requireLocalSasConfirm")
    private val PAKE_KEYS = listOf("suite", "salt", "idP", "idV", "mhf")
    private val MHF_KEYS = listOf("name", "N", "r", "p", "dkLen")

    /** 解析 v2 邀请文本（严格 schema + hostFp 校验 + 过期校验）。relay 策略默认 STRICT（仅 wss://）。 */
    fun parse(
        text: String,
        nowMs: Long = System.currentTimeMillis(),
        policy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    ): PakeInviteV2 {
        if (text.toByteArray(Charsets.UTF_8).size > PakeConstants.MAX_INVITE_TEXT_BYTES) {
            throw ProtocolException("limit_exceeded", "qr", "text_length")
        }
        val value = MiniJson.parse(text)
        val invite = validate(value, policy = policy)
        verifyHostFingerprint(invite)
        checkExpiry(invite, nowMs)
        return invite
    }

    /** 仅做 schema 校验（不检查过期；供调用方自行决定时钟/负例）。 */
    fun validate(
        value: JsonValue,
        path: String = "qr",
        policy: RelayUrlPolicy = RelayUrlPolicy.STRICT,
    ): PakeInviteV2 {
        val obj = JsonStrict.expectObject(value, path)
        JsonStrict.expectKeys(obj, path, REQUIRED_KEYS, OPTIONAL_KEYS)

        if (JsonStrict.numberAsDouble(obj["v"]) != 2.0) {
            throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "v"), "version")
        }
        if ((obj["mode"] as? JsonString)?.value != "pake") {
            throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "mode"), "const")
        }
        val relay = validateRelayUrl(obj["relay"], JsonStrict.path(path, "relay"), policy)

        val pidValue = obj["pid"]
        val pid = (pidValue as? JsonString)?.value
            ?: throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "pid"), "type_string")
        B64Url.decode(pid, expectedBytes = PakeConstants.ID_BYTES, field = JsonStrict.path(path, "pid"))

        val hostPubValue = obj["hostPub"]
        val hostFpValue = obj["hostFp"]
        if (hostPubValue !is JsonString || hostFpValue !is JsonString) {
            throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "hostPub"), "type_string")
        }
        B64Url.decode(
            hostPubValue.value,
            expectedBytes = PakeConstants.PUBLIC_KEY_BYTES,
            field = JsonStrict.path(path, "hostPub"),
        )
        B64Url.decode(
            hostFpValue.value,
            expectedBytes = PakeConstants.FINGERPRINT_BYTES,
            field = JsonStrict.path(path, "hostFp"),
        )

        val exp = JsonStrict.expectInteger(obj["exp"], JsonStrict.path(path, "exp"), min = 1L)
        val requireFlagRaw = obj["requireLocalSasConfirm"]
        val requireLocalSasConfirm = when (requireFlagRaw) {
            null -> false
            is JsonBoolean -> requireFlagRaw.value
            else -> throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "requireLocalSasConfirm"), "type_boolean")
        }
        val pake = validatePakeParams(obj["pake"], pid, JsonStrict.path(path, "pake"))
        var code: String? = null
        val codeValue = obj["code"]
        if (codeValue != null) {
            val codeText = (codeValue as? JsonString)?.value
                ?: throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "code"), "code_type")
            code = PakeCode.normalize(codeText, JsonStrict.path(path, "code"))
        }
        return PakeInviteV2(
            v = 2,
            mode = "pake",
            relay = relay,
            pid = pid,
            hostPub = hostPubValue.value,
            hostFp = hostFpValue.value,
            exp = exp,
            pake = pake,
            code = code,
            requireLocalSasConfirm = requireLocalSasConfirm,
        )
    }

    /** 校验已构造的邀请对象（用于 PairingDeviceV2 入口，防止手工构造绕过 schema）。 */
    fun validateNormalized(invite: PakeInviteV2, policy: RelayUrlPolicy = RelayUrlPolicy.STRICT) {
        if (invite.v != 2) throw ProtocolException("pairing_bad_qr", "qr.v", "version")
        if (invite.mode != "pake") throw ProtocolException("pairing_bad_qr", "qr.mode", "const")
        validateRelayString(invite.relay, "qr.relay", policy)
        B64Url.decode(invite.pid, expectedBytes = PakeConstants.ID_BYTES, field = "qr.pid")
        B64Url.decode(invite.hostPub, expectedBytes = PakeConstants.PUBLIC_KEY_BYTES, field = "qr.hostPub")
        B64Url.decode(invite.hostFp, expectedBytes = PakeConstants.FINGERPRINT_BYTES, field = "qr.hostFp")
        if (invite.exp < 1L) throw ProtocolException("schema_invalid", "qr.exp", "integer_range")
        if (invite.pake.suite != PakeConstants.SUITE) {
            throw ProtocolException("suite_unsupported", "qr.pake.suite", "suite")
        }
        B64Url.decode(invite.pake.salt, expectedBytes = PakeConstants.SALT_BYTES, field = "qr.pake.salt")
        if (invite.pake.idP != PakeConstants.ID_PROVER_PREFIX + invite.pid) {
            throw ProtocolException("pairing_bad_qr", "qr.pake.idP", "binding")
        }
        if (invite.pake.idV != PakeConstants.ID_VERIFIER_PREFIX + invite.pid) {
            throw ProtocolException("pairing_bad_qr", "qr.pake.idV", "binding")
        }
        if (invite.pake.mhf != PakeMhfParams()) {
            throw ProtocolException("schema_invalid", "qr.pake.mhf", "const")
        }
        val code = invite.code
        if (code != null) PakeCode.normalize(code, "qr.code")
    }

    /** hostFp 必须等于 base64url(SHA-256(hostPub)[0:16])。 */
    fun verifyHostFingerprint(invite: PakeInviteV2) {
        val computed = V1Keys.hostFingerprint(invite.hostPubBytes())
        if (computed != invite.hostFp) {
            throw ProtocolException("pairing_bad_qr", "qr.hostFp", "fingerprint")
        }
    }

    /** exp <= floor(nowMs/1000) → pairing_expired。 */
    fun checkExpiry(invite: PakeInviteV2, nowMs: Long) {
        if (invite.exp <= Math.floorDiv(nowMs, 1000L)) {
            throw ProtocolException("pairing_expired", "qr.exp", "expired")
        }
    }

    /**
     * PAKE context（对齐 protocol buildPakeContext）：
     * 域 "dsh-mobile/v2|pake" + 字段按 4 字节大端长度前缀串联（u32be，不是库 transcript 的 u64le）。
     */
    fun buildContext(invite: PakeInviteV2): ByteArray = Transcript.encode(
        PakeConstants.CONTEXT_DOMAIN,
        listOf(
            invite.pake.suite,
            invite.relay,
            invite.pid,
            invite.hostPub,
            invite.hostFp,
            invite.exp.toString(),
            invite.pake.salt,
            invite.pake.idP,
            invite.pake.idV,
            PakeConstants.MHF_CANONICAL,
        ),
    )

    private fun validatePakeParams(value: JsonValue?, pid: String, path: String): PakeParams {
        val obj = JsonStrict.expectObject(value, path)
        JsonStrict.expectKeys(obj, path, PAKE_KEYS)
        if ((obj["suite"] as? JsonString)?.value != PakeConstants.SUITE) {
            throw ProtocolException("suite_unsupported", JsonStrict.path(path, "suite"), "suite")
        }
        val salt = (obj["salt"] as? JsonString)?.value
            ?: throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "salt"), "type_string")
        B64Url.decode(salt, expectedBytes = PakeConstants.SALT_BYTES, field = JsonStrict.path(path, "salt"))
        val expectedIdP = PakeConstants.ID_PROVER_PREFIX + pid
        val expectedIdV = PakeConstants.ID_VERIFIER_PREFIX + pid
        if ((obj["idP"] as? JsonString)?.value != expectedIdP) {
            throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "idP"), "binding")
        }
        if ((obj["idV"] as? JsonString)?.value != expectedIdV) {
            throw ProtocolException("pairing_bad_qr", JsonStrict.path(path, "idV"), "binding")
        }
        val mhf = validateMhf(obj["mhf"], JsonStrict.path(path, "mhf"))
        return PakeParams(PakeConstants.SUITE, salt, expectedIdP, expectedIdV, mhf)
    }

    private fun validateMhf(value: JsonValue?, path: String): PakeMhfParams {
        val obj = JsonStrict.expectObject(value, path)
        JsonStrict.expectKeys(obj, path, MHF_KEYS)
        JsonStrict.expectLiteralString(obj["name"], JsonStrict.path(path, "name"), "scrypt")
        JsonStrict.expectLiteralNumber(obj["N"], JsonStrict.path(path, "N"), PakeConstants.MHF_N.toLong())
        JsonStrict.expectLiteralNumber(obj["r"], JsonStrict.path(path, "r"), PakeConstants.MHF_R.toLong())
        JsonStrict.expectLiteralNumber(obj["p"], JsonStrict.path(path, "p"), PakeConstants.MHF_P.toLong())
        JsonStrict.expectLiteralNumber(obj["dkLen"], JsonStrict.path(path, "dkLen"), PakeConstants.MHF_DK_LEN.toLong())
        return PakeMhfParams()
    }

    private fun validateRelayUrl(value: JsonValue?, field: String, policy: RelayUrlPolicy): String {
        val text = (value as? JsonString)?.value
            ?: throw ProtocolException("pairing_bad_qr", field, "type_string")
        return validateRelayString(text, field, policy)
    }

    private fun validateRelayString(text: String, field: String, policy: RelayUrlPolicy): String {
        val uri = try {
            URI(text)
        } catch (_: URISyntaxException) {
            throw ProtocolException("pairing_bad_qr", field, "url")
        }
        if (!policy.isValidRelayUrl(text)) {
            throw ProtocolException("pairing_bad_qr", field, "wss_url")
        }
        // 保留原来的 URI 绝对性检查（策略已覆盖，显式保留以防策略放宽误伤非绝对串）。
        if (!uri.isAbsolute) throw ProtocolException("pairing_bad_qr", field, "wss_url")
        return text
    }
}
