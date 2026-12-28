import {
  WIRE_ERROR_MESSAGES,
  WIRE_ERROR_RETRYABLE,
  isAllowedWireErrorMessage,
  type WireErrorCode,
} from "./constants.js";
import type { WireError } from "./types.js";

/** 协议内部失败码（不是线缆错误码；通过 `toWireError` 映射到 §5.5 表）。 */
export type ProtocolFailureCode =
  | "invalid_json"
  | "schema_invalid"
  | "base64_invalid"
  | "key_invalid"
  | "nonce_invalid"
  | "limit_exceeded"
  | "aead_auth_failed"
  | "seq_replayed"
  | "kid_mismatch"
  | "recipient_mismatch"
  | "rekey_required"
  | "version_unsupported"
  | "suite_unsupported"
  | "pairing_unknown"
  | "pairing_expired"
  | "pairing_used"
  | "pairing_bad_proof"
  | "pairing_attempts_exhausted"
  | "pairing_state"
  | "pairing_bad_qr"
  | "pairing_sas_not_confirmed"
  | "pairing_payload_invalid"
  | "pairing_superseded"
  | "pairing_busy"
  | "pake_unavailable"
  | "pake_failed"
  | "device_unknown"
  | "device_revoked"
  | "device_key_mismatch"
  | "device_name_changed"
  | "device_exists"
  | "host_fingerprint_mismatch"
  | "host_proof_invalid"
  | "device_proof_invalid"
  | "handshake_state"
  | "relay_token_invalid";

/** 内部失败码对应的固定安全消息（永不拼接用户输入 / 正文 / 密钥）。 */
const FAILURE_MESSAGES: Readonly<Record<ProtocolFailureCode, string>> = {
  invalid_json: "Invalid JSON.",
  schema_invalid: "Schema validation failed.",
  base64_invalid: "Invalid encoding.",
  key_invalid: "Invalid key material.",
  nonce_invalid: "Invalid nonce.",
  limit_exceeded: "Limit exceeded.",
  aead_auth_failed: "Message authentication failed.",
  seq_replayed: "Sequence number rejected.",
  kid_mismatch: "Key identifier mismatch.",
  recipient_mismatch: "Recipient mismatch.",
  rekey_required: "Re-keying is required.",
  version_unsupported: "Unsupported protocol version.",
  suite_unsupported: "Unsupported algorithm suite.",
  pairing_unknown: "Pairing offer not found.",
  pairing_expired: "Pairing offer expired.",
  pairing_used: "Pairing offer already used.",
  pairing_bad_proof: "Pairing proof verification failed.",
  pairing_attempts_exhausted: "Pairing attempts exhausted.",
  pairing_state: "Invalid pairing state transition.",
  pairing_bad_qr: "Invalid pairing QR payload.",
  pairing_sas_not_confirmed: "SAS confirmation is required.",
  pairing_payload_invalid: "Invalid pairing payload.",
  pairing_superseded: "Pairing offer was superseded.",
  pairing_busy: "Another pairing offer is active.",
  pake_unavailable: "Short-code PAKE pairing is not implemented.",
  pake_failed: "PAKE exchange failed.",
  device_unknown: "Unknown device.",
  device_revoked: "Device revoked.",
  device_key_mismatch: "Device key mismatch.",
  device_name_changed: "Device name changed.",
  device_exists: "Device already registered.",
  host_fingerprint_mismatch: "Host fingerprint mismatch.",
  host_proof_invalid: "Host proof verification failed.",
  device_proof_invalid: "Device proof verification failed.",
  handshake_state: "Invalid handshake state transition.",
  relay_token_invalid: "Invalid relay token.",
};

function wireCodeFor(code: ProtocolFailureCode): WireErrorCode {
  switch (code) {
    case "invalid_json":
    case "schema_invalid":
    case "base64_invalid":
    case "key_invalid":
    case "pairing_bad_qr":
    case "pairing_state":
    case "pake_unavailable":
    case "pake_failed":
      return "invalid_argument";
    case "nonce_invalid":
      return "invalid_argument";
    case "limit_exceeded":
      return "too_large";
    case "aead_auth_failed":
    case "seq_replayed":
    case "kid_mismatch":
    case "recipient_mismatch":
    case "rekey_required":
    case "pairing_unknown":
    case "pairing_expired":
    case "pairing_used":
    case "pairing_bad_proof":
    case "pairing_payload_invalid":
    case "device_unknown":
    case "device_revoked":
    case "device_key_mismatch":
    case "host_fingerprint_mismatch":
    case "host_proof_invalid":
    case "device_proof_invalid":
    case "relay_token_invalid":
      return "unauthenticated";
    case "pairing_attempts_exhausted":
    case "pairing_sas_not_confirmed":
    case "device_name_changed":
      return "forbidden";
    case "pairing_superseded":
    case "pairing_busy":
      return "conflict";
    case "device_exists":
    case "handshake_state":
      return "conflict";
    case "version_unsupported":
    case "suite_unsupported":
      return "version_unsupported";
  }
}

/**
 * 协议异常。message 只来自固定目录；field/rule 也是固定字面量，
 * 绝不包含用户输入或正文（schema 校验器在抛出时保证这一点）。
 */
export class ProtocolError extends Error {
  readonly code: ProtocolFailureCode;
  readonly wireCode: WireErrorCode;
  readonly field: string | undefined;
  readonly rule: string | undefined;

  constructor(code: ProtocolFailureCode, opts?: { field?: string; rule?: string }) {
    super(FAILURE_MESSAGES[code]);
    this.name = "ProtocolError";
    this.code = code;
    this.wireCode = wireCodeFor(code);
    this.field = opts?.field;
    this.rule = opts?.rule;
  }
}

export function isProtocolError(value: unknown): value is ProtocolError {
  return value instanceof ProtocolError;
}

/** 将任意异常映射为可上线缆的固定错误对象（绝不带原始 message / 正文）。 */
export function toWireError(error: unknown): WireError {
  if (error instanceof ProtocolError) {
    const code = error.wireCode;
    return {
      code,
      message: WIRE_ERROR_MESSAGES[code],
      retryable: WIRE_ERROR_RETRYABLE[code],
    };
  }
  return {
    code: "internal",
    message: WIRE_ERROR_MESSAGES.internal,
    retryable: WIRE_ERROR_RETRYABLE.internal,
  };
}

/** 构造一个规范的线缆错误（仅来自目录）。conflict 允许按实例覆写 retryable。 */
export function makeWireError(
  code: WireErrorCode,
  opts: { readonly retryable?: boolean; readonly retryAfterMs?: number; readonly message?: string } = {},
): WireError {
  const retryable = code === "conflict" && opts.retryable !== undefined
    ? opts.retryable
    : WIRE_ERROR_RETRYABLE[code];
  const message = opts.message !== undefined && isAllowedWireErrorMessage(code, opts.message)
    ? opts.message
    : WIRE_ERROR_MESSAGES[code];
  const error: WireError = { code, message, retryable };
  if (
    opts.retryAfterMs !== undefined
    && Number.isSafeInteger(opts.retryAfterMs)
    && opts.retryAfterMs >= 1
  ) {
    error.retryAfterMs = opts.retryAfterMs;
  }
  return error;
}
