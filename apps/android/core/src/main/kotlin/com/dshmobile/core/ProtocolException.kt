package com.dshmobile.core

/**
 * 协议错误（与 DshMobile/packages/protocol 的 ProtocolError 错误码对齐）。
 * 错误码语义：aead_auth_failed / key_invalid / nonce_invalid / base64_invalid /
 * schema_invalid / invalid_json / limit_exceeded / rekey_required / kid_mismatch /
 * recipient_mismatch / seq_replayed 等。
 */
class ProtocolException(
    val code: String,
    val field: String? = null,
    val rule: String? = null,
    message: String = buildString {
        append(code)
        if (field != null) append(" field=").append(field)
        if (rule != null) append(" rule=").append(rule)
    },
) : RuntimeException(message)
