/**
 * DshMobile 协议 v1 常量。
 *
 * 本文件是「方案未指定细节」的规范化落点：所有盐 / info 字符串 / 长度上限 /
 * 方法白名单 / 错误码都在这里固化，手机端（ArkTS）与网关必须逐字节对齐。
 */

export const PROTOCOL_VERSION = 1 as const;
export const ENVELOPE_TYPE = "e2e" as const;
export const ALG_SUITE = "x25519-hkdf-sha256-aes256gcm-v1" as const;
export type Suite = typeof ALG_SUITE;

/** 业务方法白名单（§5.3 + §10.3）。req.method 只接受这些值。 */
export const BUSINESS_METHODS = [
  "session.list",
  "session.create",
  "session.history",
  "session.prompt",
  "session.await",
  "voice.transcribe",
  "attachments.get",
  "session.archive",
  "session.attachments.list",
  "session.pin",
  "session.unpin",
  "session.pinSet",
] as const;
export type BusinessMethod = (typeof BUSINESS_METHODS)[number];

/** 事件投影方法（§5.3 预留，MVP 不开放流式推送；仅 evt 内层可用）。 */
export const EVENT_METHODS = ["session.events"] as const;
export type EventMethod = (typeof EVENT_METHODS)[number];

export const IMAGE_MEDIA_TYPES = [
  "image/png",
  "image/jpeg",
  "image/webp",
  "image/gif",
] as const;
export type ImageMediaType = (typeof IMAGE_MEDIA_TYPES)[number];

/** session.list archived filter modes (default `all` when omitted). */
export const SESSION_ARCHIVED_MODES = ["all", "active", "archived", "none"] as const;
export type SessionArchivedMode = (typeof SESSION_ARCHIVED_MODES)[number];

/** session.list workspace scope filter modes (default `all` when omitted). */
export const SESSION_WORKSPACE_SCOPES = ["all", "phone", "pc"] as const;
export type SessionWorkspaceScope = (typeof SESSION_WORKSPACE_SCOPES)[number];

/**
 * 置顶能力探测哨兵（四端统一字面量）：作为 session.list 的 `query` 发送。
 * 旧网关（0.2.4）E2E 接受任意合法 query 字符串并正常返回列表结果（无 pinSupported），
 * 不触发未知方法/未知参数；新网认识别该哨兵后返回最小列表 + `pinSupported`。
 */
export const PIN_PROBE_QUERY = "__dsh_pin_probe_7f3c2a9e__" as const;

/** §5.5 错误码全部 + §5.2 的 version_unsupported。 */
export const WIRE_ERROR_CODES = [
  "invalid_argument",
  "unauthenticated",
  "forbidden",
  "not_found",
  "conflict",
  "too_large",
  "rate_limited",
  "peer_offline",
  "timeout",
  "input-required",
  "voice_unavailable",
  "gateway_restarted",
  "internal",
  "version_unsupported",
] as const;
export type WireErrorCode = (typeof WIRE_ERROR_CODES)[number];

/** 错误码默认重试语义（§5.5）。 */
export const WIRE_ERROR_RETRYABLE: Readonly<Record<WireErrorCode, boolean>> = {
  invalid_argument: false,
  unauthenticated: false,
  forbidden: false,
  not_found: false,
  conflict: false,
  too_large: false,
  rate_limited: true,
  peer_offline: true,
  timeout: true,
  "input-required": false,
  voice_unavailable: false,
  gateway_restarted: true,
  internal: true,
  version_unsupported: false,
};

/**
 * 默认 retryable 允许按错误实例覆写的错误码。
 * 目前只有 conflict：Host `session/agent-busy` / `session/writer-held` 映射为
 * `conflict, retryable:true`，而参数/幂等冲突默认 `retryable:false`。
 * 其它错误码的 `retryable` 必须严格等于 `WIRE_ERROR_RETRYABLE`。
 */
export const WIRE_ERROR_RETRYABLE_OVERRIDABLE = ["conflict"] as const;
export type RetryableOverridableCode = (typeof WIRE_ERROR_RETRYABLE_OVERRIDABLE)[number];

/**
 * 线缆错误消息目录：发送端只能使用这里的固定字符串，UI 按 code 本地化。
 * 这样「错误消息不回显用户正文」（§4.5）由 schema 校验强制保证。
 */
export const WIRE_ERROR_MESSAGES: Readonly<Record<WireErrorCode, string>> = {
  invalid_argument: "The request is invalid.",
  unauthenticated: "Authentication failed.",
  forbidden: "The action is not allowed.",
  not_found: "The resource was not found.",
  conflict: "The request conflicts with existing state.",
  too_large: "The payload is too large.",
  rate_limited: "Too many requests.",
  peer_offline: "The peer is offline.",
  timeout: "The request timed out.",
  "input-required": "The session requires attention on the computer.",
  voice_unavailable: "Voice transcription is unavailable on the computer.",
  gateway_restarted: "The gateway restarted.",
  internal: "Internal error.",
  version_unsupported: "Unsupported protocol version.",
};

/**
 * 固定目录之外、允许随特定错误码上线的安全固定消息（仅 invalid_argument）。
 * 全部是固定字面量，不回显任何用户数据；供手机端识别业务/能力状态：
 * - `archived`：已归档会话不可置顶（session.pin）
 * - `pin_unsupported`：Host workspaceRegistry 无 pin 能力（session.pin/unpin/pinSet）
 * - `unknown method`：旧网关不认识的方法（session.pinSet 能力探测用）
 */
export const WIRE_ERROR_SAFE_MESSAGES: Readonly<Partial<Record<WireErrorCode, readonly string[]>>> = {
  invalid_argument: ["archived", "pin_unsupported", "unknown method"],
};

/** 线缆错误消息是否合法：固定目录，或该错误码允许的安全固定消息。 */
export function isAllowedWireErrorMessage(code: WireErrorCode, message: string): boolean {
  return message === WIRE_ERROR_MESSAGES[code]
    || (WIRE_ERROR_SAFE_MESSAGES[code]?.includes(message) ?? false);
}

/** 协议长度 / 数量上限（§4.5 + §5.4 + §10.2）。 */
export const LIMITS = {
  /** 文字 ≤ 32KiB UTF-8（单条文本项与单条 prompt 文本总和）。 */
  MAX_TEXT_BYTES: 32 * 1024,
  /** 图片最多 4 张。 */
  MAX_IMAGES: 4,
  /** 单张解码后 ≤ 4MiB。 */
  MAX_IMAGE_BYTES: 4 * 1024 * 1024,
  /** 合计解码后 ≤ 8MiB。 */
  MAX_TOTAL_IMAGE_BYTES: 8 * 1024 * 1024,
  /** 单条明文 JSON ≤ 12MiB。 */
  MAX_PLAINTEXT_JSON_BYTES: 12 * 1024 * 1024,
  /** WSS 单帧 ≤ 16MiB。 */
  MAX_WSS_FRAME_BYTES: 16 * 1024 * 1024,
  /** 音频单段 ≤ 60s（16kHz / 单声道 / PCM16 WAV）。 */
  MAX_AUDIO_MS: 60_000,
  AUDIO_SAMPLE_RATE: 16_000,
  AUDIO_CHANNELS: 1,
  AUDIO_BITS_PER_SAMPLE: 16,
  MAX_AUDIO_DATA_BYTES: 60 * 16_000 * 2,
  /** WAV 头 + 数据的安全上界（头 ≤ 64KiB）。 */
  MAX_AUDIO_WAV_BYTES: 60 * 16_000 * 2 + 64 * 1024,
  /** prompt.content 条目数上限（协议补全点）。 */
  MAX_CONTENT_ITEMS: 16,
  /** session.history / session.await 每页投影项上限（§5.4）。 */
  MAX_PROJECTED_ITEMS: 50,
  /** 助手投影文本上限（§5.4，超限截断并置 truncated）。 */
  MAX_PROJECTED_TEXT_BYTES: 16 * 1024,
  /** 设备名 UTF-8 ≤ 64B。 */
  MAX_DEVICE_NAME_BYTES: 64,
  /** session.list 单页条目上限（协议补全点）。 */
  MAX_LIST_ITEMS: 100,
  /** 会话标题 UTF-8 上限。 */
  MAX_TITLE_BYTES: 256,
  /** Workspace id UTF-8 上限（DSH 为 uuid；留余量）。 */
  MAX_WORKSPACE_ID_BYTES: 128,
  /** Workspace 规范路径 UTF-8 上限。 */
  MAX_WORKSPACE_PATH_BYTES: 1024,
  /** session.list 标题搜索 query 的 UTF-8 字节上限。 */
  MAX_QUERY_BYTES: 128,
  /** 转写 language 标签上限。 */
  MAX_LANGUAGE_BYTES: 32,
  /** 会话 ID / 游标 / 附件引用字符串上限。 */
  MAX_SESSION_ID_BYTES: 128,
  MAX_CURSOR_BYTES: 512,
  MAX_ATTACHMENT_REF_BYTES: 512,
  /** session.attachments.list 单次返回的图片引用上限。 */
  MAX_ATTACHMENT_LIST_IMAGES: 256,
  /** session.pinSet / pin / unpin 返回的置顶会话 id 上限（唯一，顺序保留）。 */
  MAX_PINNED_SESSIONS: 1000,
  /** 中继 URL 字符串上限。 */
  MAX_RELAY_URL_BYTES: 512,
  /** 单条错误消息长度上限（目录固定，长度只是校验冗余）。 */
  MAX_ERROR_MESSAGE_BYTES: 256,
  /** 错误对象 retryAfterMs 上限（24h）。 */
  MAX_RETRY_AFTER_MS: 24 * 60 * 60 * 1000,
} as const;

/** 密钥 / nonce / 序号 / 配对参数（§4.2–§4.4）。 */
export const CRYPTO = {
  KEY_BYTES: 32,
  PUBLIC_KEY_BYTES: 32,
  NONCE_BYTES: 12,
  NONCE_PREFIX_BYTES: 4,
  NONCE_COUNTER_BYTES: 8,
  GCM_TAG_BYTES: 16,
  /** 每 2^31 帧强制重新握手（§4.4）。 */
  MAX_FRAMES_PER_KEY: 2 ** 31,
  /** 每 1 小时强制重新握手（§4.4）。 */
  REKEY_MAX_AGE_MS: 60 * 60 * 1000,
  SEQ_START: 1,
  MAX_FRAME_SEQ: Number.MAX_SAFE_INTEGER,
  /** 128-bit 随机 ID（消息 id / requestId / pairingId / deviceId）。 */
  ID_BYTES: 16,
  /** 连接/客户端/服务端随机数。 */
  CONNECTION_NONCE_BYTES: 16,
  /** 公钥指纹截断长度（SHA-256 前 16 字节）。 */
  FINGERPRINT_BYTES: 16,
  /** HMAC 证明长度。 */
  PROOF_BYTES: 32,
  /** 一次性配对 TTL 5 分钟。 */
  PAIRING_TTL_MS: 5 * 60 * 1000,
  /** 每个 pairingId 的尝试次数上限。 */
  PAIRING_MAX_ATTEMPTS: 5,
  /** 二维码路径 128 位配对秘密。 */
  PAIRING_SECRET_BYTES: 16,
  /** SAS 十进制位数。 */
  SAS_DIGITS: 6,
  SAS_MODULUS: 1_000_000,
  /** 短口令长度（8 位）——仅常量，PAKE 本轮未实现，见 README。 */
  SHORT_CODE_LENGTH: 8,
  /** relay token 256 位。 */
  RELAY_TOKEN_BYTES: 32,
} as const;

/** HKDF / KDF 字符串（规范补全点，全部 UTF-8）。 */
export const KDF_INFO = {
  SALT: "dsh-mobile/v1|hkdf-salt",
  HANDSHAKE_MASTER: "dsh-mobile/v1|e2e|handshake",
  REQUEST_KEY: "dsh-mobile/v1|e2e|key|request",
  RESPONSE_KEY: "dsh-mobile/v1|e2e|key|response",
  KID: "dsh-mobile/v1|e2e|kid",
  HOST_PROOF_KEY: "dsh-mobile/v1|e2e|auth|host",
  DEVICE_PROOF_KEY: "dsh-mobile/v1|e2e|auth|device",
  KID_BYTES: 9,
  PAIRING_SALT: "dsh-mobile/v1|pairing-salt",
  PAIRING_MASTER: "dsh-mobile/v1|pairing|master",
  PAIRING_MASTER_KEY: "dsh-mobile/v1|pairing|master-key",
  PAIRING_PROOF_KEY_HOST: "dsh-mobile/v1|pairing|proof|host",
  PAIRING_PROOF_KEY_DEVICE: "dsh-mobile/v1|pairing|proof|device",
  PAIRING_SAS: "dsh-mobile/v1|pairing|sas",
  PAIRING_REQUEST_KEY: "dsh-mobile/v1|pairing|key|request",
  PAIRING_RESPONSE_KEY: "dsh-mobile/v1|pairing|key|response",
  PAIRING_KID: "dsh-mobile/v1|pairing|kid",
  RELAY_TOKEN_HASH: "dsh-mobile/v1|relay-token|",
  RECONNECT_TRANSCRIPT: "dsh-mobile/v1|reconnect",
  PAIRING_TRANSCRIPT: "dsh-mobile/v1|pairing",
} as const;

/** AAD 固定串前缀（§5.2）：`dsh-mobile/v1|e2e|<to>|<seq>|<kid>|<n>`。 */
export const AAD_PREFIX = "dsh-mobile/v1|e2e" as const;

// ---------------------------------------------------------------------------
// v2 配对邀请（8 位口令 + SPAKE2+ P-256）
// ---------------------------------------------------------------------------

/** RFC 9383 SPAKE2+ P-256 套件名（@cipherman/pake-js p256.SUITE_NAME）。 */
export const PAKE_SUITE = "SPAKE2PLUS-P256-SHA256-HKDF-SHA256-HMAC-SHA256" as const;
export type PakeSuite = typeof PAKE_SUITE;

/** PAKE 常量（跨端逐字节一致；ArkTS 端必须使用同一组值）。 */
export const PAKE = {
  /** 8 位十进制口令（00000000–99999999），熵约 26.57 bit。 */
  CODE_LENGTH: 8,
  CODE_MODULUS: 100_000_000,
  /** 每 offer 随机盐 16B。 */
  SALT_BYTES: 16,
  /** P-256 未压缩点（0x04 || X || Y）= 65B。 */
  SHARE_BYTES: 65,
  /** 确认 MAC 32B。 */
  CONFIRM_BYTES: 32,
  /** scrypt 输出 80B（w0/w1 各取 40B 大端模 n）。 */
  MHF_DK_LEN: 80,
  MHF_N: 16384,
  MHF_R: 8,
  MHF_P: 1,
  MHF_MAXMEM: 64 * 1024 * 1024,
  /** 口令→MHF 输入域前缀。 */
  PW_DOMAIN: "dsh-mobile/v2|pake-pw|",
  /** SPAKE2+ context transcript 域。 */
  CONTEXT_DOMAIN: "dsh-mobile/v2|pake",
  /** 身份字符串前缀：`dsh-mobile/v2|device|<pid>` / `dsh-mobile/v2|host|<pid>`。 */
  ID_PROVER_PREFIX: "dsh-mobile/v2|device|",
  ID_VERIFIER_PREFIX: "dsh-mobile/v2|host|",
  /** MHF 规范串（进入 context transcript）。 */
  MHF_CANONICAL: "scrypt:N=16384,r=8,p=1,dkLen=80",
  /** pairingSecret 派生 HKDF info（salt = SHA-256(context)）。 */
  PAIRING_SECRET_INFO: "dsh-mobile/v2|pairing-secret",
  PAIRING_SECRET_BYTES: 16,
} as const;

/** v2 pair 帧错误 reason 枚举。 */
export const PAKE_ERROR_REASONS = [
  "pake_confirm_failed",
  "pake_failed",
  "pairing_attempts_exhausted",
  "pairing_expired",
  "pairing_superseded",
  "pairing_not_found",
  "pairing_used",
  "pairing_state",
  "suite_unsupported",
  "schema_invalid",
  "pake_unavailable",
] as const;
export type PakeErrorReason = (typeof PAKE_ERROR_REASONS)[number];

/** 中继/插件限流与幂等常量（§4.5 / §5.5，供上层复用）。 */
export const RATE_AND_DEDUPE = {
  DEVICE_REQUESTS_PER_MINUTE: 60,
  DEVICE_BURST: 10,
  PAIRING_ATTEMPTS_PER_IP: 5,
  PAIRING_WINDOW_MS: 5 * 60 * 1000,
  IDEMPOTENCY_TTL_MS: 24 * 60 * 60 * 1000,
  PROCESSED_MSG_ID_TTL_MS: 10 * 60 * 1000,
  CREATE_IDEMPOTENCY_TTL_MS: 5 * 60 * 1000,
  DEFAULT_AWAIT_TIMEOUT_MS: 20_000,
  MAX_AWAIT_TIMEOUT_MS: 60_000,
  MAX_HISTORY_MESSAGES: 50,
  DEFAULT_HISTORY_LIMIT: 50,
} as const;
