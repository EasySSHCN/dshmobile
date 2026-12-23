package com.dshmobile.core.pairing

/**
 * 协议 v2（8 位口令 PAKE / SPAKE2+ P-256）常量。
 *
 * 权威来源：DshMobile/packages/protocol/src/constants.ts（PAKE_SUITE / PAKE / PAKE_ERROR_REASONS）
 * 与 DshMobile/docs/下一版-C-PAKE实现说明-20261219.md §2。跨端逐字节一致，不得自行改动。
 */
object PakeConstants {
    /** RFC 9383 SPAKE2+ P-256 套件名（@cipherman/pake-js p256.SUITE_NAME）。 */
    const val SUITE = "SPAKE2PLUS-P256-SHA256-HKDF-SHA256-HMAC-SHA256"

    const val CODE_LENGTH = 8
    const val CODE_MODULUS = 100_000_000L

    const val SALT_BYTES = 16
    /** P-256 未压缩点（0x04 || X || Y）。 */
    const val SHARE_BYTES = 65
    const val CONFIRM_BYTES = 32

    const val MHF_DK_LEN = 80
    const val MHF_N = 16384
    const val MHF_R = 8
    const val MHF_P = 1

    /** 口令 → MHF 输入域前缀。 */
    const val PW_DOMAIN = "dsh-mobile/v2|pake-pw|"
    /** SPAKE2+ context transcript 域。 */
    const val CONTEXT_DOMAIN = "dsh-mobile/v2|pake"
    const val ID_PROVER_PREFIX = "dsh-mobile/v2|device|"
    const val ID_VERIFIER_PREFIX = "dsh-mobile/v2|host|"
    /** MHF 规范串（进入 context transcript）。 */
    const val MHF_CANONICAL = "scrypt:N=16384,r=8,p=1,dkLen=80"
    /** pairingSecret 派生 HKDF info（salt = SHA-256(context)）。 */
    const val PAIRING_SECRET_INFO = "dsh-mobile/v2|pairing-secret"
    const val PAIRING_SECRET_BYTES = 16

    /** 与 v1 共享的长度常量（protocol CRYPTO）。 */
    const val ID_BYTES = 16
    const val PUBLIC_KEY_BYTES = 32
    const val FINGERPRINT_BYTES = 16
    const val MAX_RELAY_URL_BYTES = 512
    /** 邀请 JSON 文本上限（protocol parseJsonText 使用 LIMITS.MAX_TEXT_BYTES=32KiB，字段 "qr"）。 */
    const val MAX_INVITE_TEXT_BYTES = 32 * 1024
}

/** v2 pair 帧 `pake_error.reason` 枚举（线缆取值与 protocol PAKE_ERROR_REASONS 一致）。 */
enum class PakeErrorReason(val wire: String) {
    PAKE_CONFIRM_FAILED("pake_confirm_failed"),
    PAKE_FAILED("pake_failed"),
    PAIRING_ATTEMPTS_EXHAUSTED("pairing_attempts_exhausted"),
    PAIRING_EXPIRED("pairing_expired"),
    PAIRING_SUPERSEDED("pairing_superseded"),
    PAIRING_NOT_FOUND("pairing_not_found"),
    PAIRING_USED("pairing_used"),
    PAIRING_STATE("pairing_state"),
    SUITE_UNSUPPORTED("suite_unsupported"),
    SCHEMA_INVALID("schema_invalid"),
    PAKE_UNAVAILABLE("pake_unavailable");

    companion object {
        private val BY_WIRE: Map<String, PakeErrorReason> = entries.associateBy { it.wire }

        fun fromWire(value: String): PakeErrorReason? = BY_WIRE[value]
    }
}
