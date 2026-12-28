package com.dshmobile.core.protocol

/**
 * 协议 v1 常量（与 DshMobile/packages/protocol/src/constants.ts 逐字对齐）。
 * 只固化 M0 加密/向量所需的子集；方法白名单/错误目录等 M1 再随协议模块补齐。
 */
object V1 {
    const val PROTOCOL_VERSION = 1
    const val ENVELOPE_TYPE = "e2e"
    const val ALG_SUITE = "x25519-hkdf-sha256-aes256gcm-v1"

    // 连接密钥 KDF（§4.2）
    const val KDF_SALT = "dsh-mobile/v1|hkdf-salt"
    const val KDF_HANDSHAKE_MASTER = "dsh-mobile/v1|e2e|handshake"
    const val KDF_REQUEST_KEY = "dsh-mobile/v1|e2e|key|request"
    const val KDF_RESPONSE_KEY = "dsh-mobile/v1|e2e|key|response"
    const val KDF_KID = "dsh-mobile/v1|e2e|kid"
    const val KDF_HOST_PROOF_KEY = "dsh-mobile/v1|e2e|auth|host"
    const val KDF_DEVICE_PROOF_KEY = "dsh-mobile/v1|e2e|auth|device"
    const val KID_BYTES = 9

    // 配对密钥 KDF（二维码路径）
    const val KDF_PAIRING_SALT = "dsh-mobile/v1|pairing-salt"
    const val KDF_PAIRING_MASTER = "dsh-mobile/v1|pairing|master"
    const val KDF_PAIRING_MASTER_KEY = "dsh-mobile/v1|pairing|master-key"
    const val KDF_PAIRING_PROOF_KEY_HOST = "dsh-mobile/v1|pairing|proof|host"
    const val KDF_PAIRING_PROOF_KEY_DEVICE = "dsh-mobile/v1|pairing|proof|device"
    const val KDF_PAIRING_SAS = "dsh-mobile/v1|pairing|sas"
    const val KDF_PAIRING_REQUEST_KEY = "dsh-mobile/v1|pairing|key|request"
    const val KDF_PAIRING_RESPONSE_KEY = "dsh-mobile/v1|pairing|key|response"
    const val KDF_PAIRING_KID = "dsh-mobile/v1|pairing|kid"
    const val RELAY_TOKEN_HASH_DOMAIN = "dsh-mobile/v1|relay-token|"

    // transcript 域
    const val TRANSCRIPT_PAIRING = "dsh-mobile/v1|pairing"
    const val TRANSCRIPT_RECONNECT = "dsh-mobile/v1|reconnect"

    // AAD 前缀（§5.2）
    const val AAD_PREFIX = "dsh-mobile/v1|e2e"

    // 长度 / 上限
    const val KEY_BYTES = 32
    const val PUBLIC_KEY_BYTES = 32
    const val NONCE_BYTES = 12
    const val NONCE_PREFIX_BYTES = 4
    const val GCM_TAG_BYTES = 16
    const val FINGERPRINT_BYTES = 16
    const val PROOF_BYTES = 32
    const val RELAY_TOKEN_BYTES = 32
    const val PAIRING_SECRET_BYTES = 16
    const val SAS_DIGITS = 6
    const val SAS_MODULUS = 1_000_000L
    const val MAX_FRAMES_PER_KEY = 2_147_483_648L // 2^31
    const val REKEY_MAX_AGE_MS = 60L * 60L * 1000L
    const val MAX_FRAME_SEQ = 9_007_199_254_740_991L // 2^53 - 1
    const val MAX_PLAINTEXT_JSON_BYTES = 12 * 1024 * 1024
    const val MAX_WSS_FRAME_BYTES = 16 * 1024 * 1024
}
