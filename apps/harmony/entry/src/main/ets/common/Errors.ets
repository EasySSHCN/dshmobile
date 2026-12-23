/**
 * 通用错误定义与线缆错误码目录（与 DshMobile/packages/protocol/src/constants.ts 对齐）。
 * 纯 TS 子集，便于主机侧用同一份源码做纯函数/向量复算。
 */
import { activeUiTexts, uiFormat, uiTexts, UiTexts } from '../model/UiTexts';

export class AppError extends Error {
  readonly code: string;
  readonly retryable: boolean;
  readonly retryAfterMs: number;

  constructor(code: string, message: string, retryable: boolean = false, retryAfterMs: number = 0) {
    super(message);
    this.name = 'AppError';
    this.code = code;
    this.retryable = retryable;
    this.retryAfterMs = retryAfterMs;
  }
}

export const WIRE_ERROR_CODES: string[] = [
  'invalid_argument',
  'unauthenticated',
  'forbidden',
  'not_found',
  'conflict',
  'too_large',
  'rate_limited',
  'peer_offline',
  'timeout',
  'input-required',
  'voice_unavailable',
  'gateway_restarted',
  'internal',
  'version_unsupported'
];

export const WIRE_ERROR_MESSAGES: string[] = [
  'The request is invalid.',
  'Authentication failed.',
  'The action is not allowed.',
  'The resource was not found.',
  'The request conflicts with existing state.',
  'The payload is too large.',
  'Too many requests.',
  'The peer is offline.',
  'The request timed out.',
  'The session requires attention on the computer.',
  'Voice transcription is unavailable on the computer.',
  'The gateway restarted.',
  'Internal error.',
  'Unsupported protocol version.'
];

export const WIRE_ERROR_RETRYABLE: boolean[] = [
  false, false, false, false, false, false, true, true, true, false, false, true, true, false
];

export function isWireErrorCode(code: string): boolean {
  return WIRE_ERROR_CODES.indexOf(code) >= 0;
}

export function wireErrorMessage(code: string): string {
  const i: number = WIRE_ERROR_CODES.indexOf(code);
  return i >= 0 ? WIRE_ERROR_MESSAGES[i] : WIRE_ERROR_MESSAGES[12];
}

export function wireErrorRetryable(code: string): boolean {
  const i: number = WIRE_ERROR_CODES.indexOf(code);
  return i >= 0 ? WIRE_ERROR_RETRYABLE[i] : false;
}

/** ArkTS 不鼓励跨模块 instanceof 自定义 Error 子类；统一用 name + 显式 cast 识别。 */
export function errorCodeOf(e: Error, fallback: string = 'internal'): string {
  const err: AppError = e as AppError;
  if (err !== null && err !== undefined && err.name === 'AppError' && typeof err.code === 'string') {
    return err.code;
  }
  return fallback;
}

/** 读取 AppError.retryAfterMs（协议 WireError 的可选正整数；缺失/非法返回 0）。 */
export function retryAfterMsOf(e: Error): number {
  const err: AppError = e as AppError;
  if (err !== null && err !== undefined && err.name === 'AppError'
    && typeof err.retryAfterMs === 'number' && Number.isFinite(err.retryAfterMs)
    && err.retryAfterMs > 0) {
    return err.retryAfterMs;
  }
  return 0;
}

export function userMessageForError(e: Error, fallback: string, lang: string = ''): string {
  const code: string = errorCodeOf(e, '');
  return code.length > 0 ? userMessageFor(code, lang) : fallback;
}

/** 用户可读提示（四语言；lang 缺省取活动语言；不回显正文/内部堆栈）。 */
export function userMessageFor(code: string, lang: string = ''): string {
  const t: UiTexts = lang.length > 0 ? uiTexts(lang) : activeUiTexts();
  if (code === 'invalid_argument') { return t.errInvalidArgument; }
  if (code === 'unauthenticated' || code === 'forbidden') { return t.errAuthFailed; }
  if (code === 'not_found') { return t.errNotFound; }
  if (code === 'conflict') { return t.errConflict; }
  if (code === 'too_large') { return t.errTooLarge; }
  if (code === 'rate_limited') { return t.errRateLimited; }
  if (code === 'peer_offline') { return t.errPeerOffline; }
  if (code === 'timeout') { return t.errTimeout; }
  if (code === 'input-required') { return t.errInputRequired; }
  if (code === 'voice_unavailable') { return t.errVoiceUnavailable; }
  if (code === 'gateway_restarted') { return t.errGatewayRestarted; }
  if (code === 'version_unsupported') { return t.errVersionUnsupported; }
  if (code === 'suite_unsupported') { return t.errSuiteUnsupported; }
  if (code === 'host_fingerprint_mismatch') { return t.errHostFingerprintMismatch; }
  if (code === 'pairing_expired') { return t.errPairingExpired; }
  if (code === 'pairing_bad_proof' || code === 'pairing_payload_invalid') { return t.errPairingBadProof; }
  if (code === 'pairing_attempts_exhausted') { return t.errPairingAttemptsExhausted; }
  if (code === 'host_hello_timeout') { return t.errHostHelloTimeout; }
  if (code === 'pairing_used') { return t.errPairingUsed; }
  if (code === 'seq_replayed') { return t.errSeqReplayed; }
  if (code === 'aead_auth_failed') { return t.errAeadAuthFailed; }
  if (code === 'rekey_required') { return t.errRekeyRequired; }
  return uiFormat(t.errFailedCode, 'code', code);
}
