/**
 * PairingScanLogic：手机端扫码/粘贴配对载荷、剪贴板回填、自动提交决策与 8 位口令校验的纯逻辑
 * （主机测试可直接复算，不依赖 ArkUI / Kit；真机 SDK 调用在 services/ScanService.ets、services/ClipboardService.ets）。
 *
 * 约定（对齐《下一版-C-PAKE实现说明-20261219》§2 与 protocol src/schema.ts validatePakeQrPayloadV2 的最终定稿）：
 *  - v1 QR：{v:1, relay, pid, offer, hostPub, hostFp, exp}（复用 Protocol.parseQrJson 校验）；扫码后自动提交 v1 配对。
 *  - v2 PAKE 邀请：严格键集 {v:2, mode:"pake", relay, pid, hostPub, hostFp, exp,
 *    pake:{suite,salt,idP,idV,mhf}, code?}（**没有 embedCode 字段**）；含 code 时扫码自动提交，
 *    省略 code 时等待用户输入 8 位口令后提交。hostFp 必须等于 SHA-256(hostPub)[0:16] base64url，
 *    idP/idV 必须分别等于 dsh-mobile/v2|device|<pid> / dsh-mobile/v2|host|<pid>。
 *  - 8 位口令：8 位 ASCII 数字；显示可格式化为 XXXX-XXXX；只接受数字，拒绝其它字符与短口令。
 *  - 绝不提供“仅 8 位口令、没有邀请 JSON/扫码邀请”的入口：没有 v2 邀请时 decidePakeSubmit 恒拒绝。
 *  - 只有校验通过的 DSH 载荷才写系统剪贴板（避免任意二维码覆盖剪贴板）；写剪贴板使用原始 raw 文本，
 *    不做 trim/重新序列化，保证与扫码结果逐字节一致。
 */
import { errorCodeOf } from '../common/Errors';
import { Limits } from '../common/Limits';
import { isRelayUrlAllowed } from '../common/RelayUrlPolicy';
import {
  base64Decode,
  base64UrlEncode,
  isSafeId,
  isValidBase64UrlId,
  parseQrJson,
  utf8ByteLength
} from './Protocol';
import { nobleSha256 } from '../crypto/NobleHashes';
import { activeUiTexts, uiFormat } from './UiTexts';

/** 扫码/粘贴载荷长度上限（字节，UTF-8）：v1/v2 邀请 JSON 均远小于该值。 */
export const PAIR_SCAN_MAX_BYTES: number = 4096;
/** 8 位口令的位数。 */
export const PAIR_CODE_DIGITS: number = 8;
/** v2 PAKE 套件（与 protocol PAKE_SUITE / @cipherman/pake-js SUITE_NAME 一致）。 */
export const PAKE_V2_SUITE: string = 'SPAKE2PLUS-P256-SHA256-HKDF-SHA256-HMAC-SHA256';
export const PAKE_V2_MHF_NAME: string = 'scrypt';
export const PAKE_V2_MHF_N: number = 16384;
export const PAKE_V2_MHF_R: number = 8;
export const PAKE_V2_MHF_P: number = 1;
export const PAKE_V2_MHF_DKLEN: number = 80;
/** MHF 规范串（进入 SPAKE2+ context transcript，两端逐字节一致）。 */
export const PAKE_V2_MHF_CANONICAL: string = 'scrypt:N=16384,r=8,p=1,dkLen=80';
/** SPAKE2+ context transcript 域。 */
export const PAKE_V2_CONTEXT_DOMAIN: string = 'dsh-mobile/v2|pake';
/** MHF 输入域前缀。 */
export const PAKE_V2_PW_DOMAIN: string = 'dsh-mobile/v2|pake-pw|';
/** prover/verifier 身份前缀（后接 pid）。 */
export const PAKE_V2_ID_PROVER_PREFIX: string = 'dsh-mobile/v2|device|';
export const PAKE_V2_ID_VERIFIER_PREFIX: string = 'dsh-mobile/v2|host|';
/** pairingSecret HKDF info（salt=SHA-256(context)，长度 16B）。 */
export const PAKE_V2_PAIRING_SECRET_INFO: string = 'dsh-mobile/v2|pairing-secret';
/** 线缆 pake_error.reason 枚举（与 protocol PAKE_ERROR_REASONS 一致）。 */
export const PAKE_ERROR_REASONS: string[] = [
  'pake_confirm_failed',
  'pake_failed',
  'pairing_attempts_exhausted',
  'pairing_expired',
  'pairing_superseded',
  'pairing_not_found',
  'pairing_used',
  'pairing_state',
  'suite_unsupported',
  'schema_invalid',
  'pake_unavailable'
];

/** 扫码/粘贴载荷分类结果（ok=false 时 errorKey/message 说明原因）。 */
export interface PairPayloadInfo {
  ok: boolean;
  /** 0=非 DSH/非法；1=v1 QR；2=v2 PAKE 邀请。 */
  version: number;
  /** 'qr'（v1）| 'pake'（v2）| '' */
  mode: string;
  /** 原始文本（未 trim，用于剪贴板原样写入与输入框回填）。 */
  raw: string;
  /** 仅用于校验/解析的 trim 后文本。 */
  trimmed: string;
  relay: string;
  pid: string;
  exp: number;
  /** v2 内嵌 8 位口令（无内嵌时为空串）。 */
  embeddedCode: string;
  /** v2 且未内嵌口令：需要用户输入 8 位口令。 */
  needsCode: boolean;
  /** '' | 'empty' | 'too_large' | 'not_json' | 'not_dsh' | 'version_unsupported' | 'bad_fields' |
   *  'suite_unsupported' | 'mhf_unsupported' | 'bad_code' | 'expired' */
  errorKey: string;
  message: string;
}

/** 扫码成功后的行为决策（纯函数，页面按此写剪贴板/填框/自动提交）。 */
export interface PairScanDecision {
  writeClipboard: boolean;
  fillInvite: boolean;
  codeToFill: string;
  autoSubmit: boolean;
  /** 'v1' | 'v2_embedded' | 'await_code' | 'none' */
  submitKind: string;
  focusCode: boolean;
  error: string;
}

/** 粘贴备选（用户手势读取剪贴板后的回填结果；不自动提交）。 */
export interface PairPasteResult {
  fillInvite: boolean;
  text: string;
  codeToFill: string;
  info: PairPayloadInfo;
  message: string;
  isError: boolean;
}

/** 8 位口令输入校验结果。 */
export interface PairCodeInputResult {
  ok: boolean;
  code: string;
  formatted: string;
  message: string;
}

/** 8 位口令提交决策（手动点“开始配对”或输入满 8 位自动提交共用）。 */
export interface PairCodeSubmitResult {
  canSubmit: boolean;
  code: string;
  info: PairPayloadInfo;
  message: string;
}

/** ScanKit 失败分类（取消不复位输入、不报错）。 */
export interface ScanFailureInfo {
  cancelled: boolean;
  message: string;
}

interface PairJsonMhf {
  name?: string;
  N?: number;
  r?: number;
  p?: number;
  dkLen?: number;
}

interface PairJsonPake {
  suite?: string;
  salt?: string;
  idP?: string;
  idV?: string;
  mhf?: PairJsonMhf;
}

interface PairJsonRaw {
  v?: number;
  mode?: string;
  relay?: string;
  pid?: string;
  hostPub?: string;
  hostFp?: string;
  exp?: number;
  pake?: PairJsonPake;
  code?: string;
  requireLocalSasConfirm?: boolean;
}

function buildInfo(raw: string, trimmed: string, ok: boolean, version: number, mode: string,
  relay: string, pid: string, exp: number, embeddedCode: string, needsCode: boolean,
  errorKey: string, message: string): PairPayloadInfo {
  return {
    ok: ok, version: version, mode: mode, raw: raw, trimmed: trimmed, relay: relay, pid: pid,
    exp: exp, embeddedCode: embeddedCode, needsCode: needsCode, errorKey: errorKey, message: message
  };
}

function rejected(raw: string, trimmed: string, version: number, errorKey: string,
  message: string): PairPayloadInfo {
  return buildInfo(raw, trimmed, false, version, '', '', '', 0, '', false, errorKey, message);
}

function isValidRelayUrl(relay: string): boolean {
  // 与 Protocol.parseQrJson 同一策略：wss:// 始终允许；调试构建额外允许 ws://127.0.0.1[:port]。
  return isRelayUrlAllowed(relay);
}

/** 8 位 ASCII 数字（口令内嵌形式必须严格 8 位数字）。 */
export function isEightDigits(value: string): boolean {
  return typeof value === 'string' && value.length === PAIR_CODE_DIGITS && /^[0-9]{8}$/.test(value);
}

/** 输入框过滤：仅保留数字，最多 8 位（可接受粘贴的 XXXX-XXXX 形式）。 */
export function extractPairCodeDigits(input: string): string {
  if (typeof input !== 'string') { return ''; }
  let out: string = '';
  for (let i = 0; i < input.length; i++) {
    const ch: string = input.charAt(i);
    if (ch >= '0' && ch <= '9') {
      out += ch;
      if (out.length >= PAIR_CODE_DIGITS) { break; }
    }
  }
  return out;
}

/** 规范化 8 位口令：允许空格/连字符分隔，必须恰好 8 位 ASCII 数字，其它字符/长度一律返回 ''。 */
export function normalizePairCode(input: string): string {
  if (typeof input !== 'string') { return ''; }
  let out: string = '';
  for (let i = 0; i < input.length; i++) {
    const ch: string = input.charAt(i);
    if (ch === ' ' || ch === '-' || ch === '\t' || ch === '\n' || ch === '\r') { continue; }
    if (ch < '0' || ch > '9') { return ''; }
    out += ch;
  }
  return out.length === PAIR_CODE_DIGITS ? out : '';
}

/** 输入框显示格式化：超过 4 位时在第 4 位后显示连字符（12345 -> 1234-5；满 8 位 -> 1234-5678）。 */
export function displayPairCodeInput(input: string): string {
  const digits: string = extractPairCodeDigits(input);
  if (digits.length <= 4) { return digits; }
  return digits.substring(0, 4) + '-' + digits.substring(4);
}

/** 显示格式化：8 位 -> XXXX-XXXX；否则返回 ''。 */
export function formatPairCode(code: string): string {
  const digits: string = normalizePairCode(code);
  if (digits.length !== PAIR_CODE_DIGITS) { return ''; }
  return digits.substring(0, 4) + '-' + digits.substring(4);
}

/** 8 位口令输入校验（用于 UI 提示/手动提交前校验；空输入不算错误）。 */
export function checkPairCodeInput(input: string): PairCodeInputResult {
  const trimmed: string = typeof input === 'string' ? input.trim() : '';
  if (trimmed.length === 0) {
    return { ok: false, code: '', formatted: '', message: '' };
  }
  const digits: string = normalizePairCode(trimmed);
  if (digits.length === PAIR_CODE_DIGITS) {
    return { ok: true, code: digits, formatted: formatPairCode(digits), message: '' };
  }
  let count: number = 0;
  let hasOther: boolean = false;
  for (let i = 0; i < trimmed.length; i++) {
    const ch: string = trimmed.charAt(i);
    if (ch >= '0' && ch <= '9') { count++; }
    else if (ch !== ' ' && ch !== '-' && ch !== '\t' && ch !== '\n' && ch !== '\r') { hasOther = true; }
  }
  const t = activeUiTexts();
  if (hasOther) {
    return { ok: false, code: '', formatted: '', message: t.pairCodeOnlyDigits };
  }
  const formatted: string = count === PAIR_CODE_DIGITS ? formatPairCode(extractPairCodeDigits(trimmed)) : '';
  return { ok: false, code: '', formatted: formatted,
    message: uiFormat(t.pairCodeLength, 'n', String(count)) };
}

function classifyV1(raw: string, trimmed: string, nowMs: number): PairPayloadInfo {
  const t = activeUiTexts();
  let relay: string = '';
  let pid: string = '';
  let exp: number = 0;
  try {
    const qr = parseQrJson(trimmed);
    relay = qr.relay;
    pid = qr.pid;
    exp = qr.exp;
  } catch (e) {
    const code: string = errorCodeOf(e as Error, '');
    if (code === 'version_unsupported') {
      return rejected(raw, trimmed, 1, 'version_unsupported', t.pairVersionUnsupported);
    }
    if (code === 'schema_invalid') {
      return rejected(raw, trimmed, 1, 'too_large', t.pairTooLarge);
    }
    return rejected(raw, trimmed, 1, 'bad_fields', t.pairBadQrFields);
  }
  if (exp <= Math.floor(nowMs / 1000)) {
    return rejected(raw, trimmed, 1, 'expired', t.pairQrExpired);
  }
  return buildInfo(raw, trimmed, true, 1, 'qr', relay, pid, exp, '', false, '', '');
}

/** 严格键集检查（v2 邀请/pake/mhf 均拒绝未知键；embedCode 不是 v2 邀请字段）。 */
export function hasOnlyKeys(obj: Object, allowed: string[]): boolean {
  const keys: string[] = Object.keys(obj);
  for (let i = 0; i < keys.length; i++) {
    if (allowed.indexOf(keys[i]) < 0) { return false; }
  }
  return true;
}

/** v2 邀请内 code 归一化：与 protocol normalizePakeCode 一致——仅去掉 ASCII 空格与 '-'，恰好 8 位数字。 */
export function normalizeInviteCode(value: string): string {
  if (typeof value !== 'string') { return ''; }
  const digits: string = value.split(' ').join('').split('-').join('');
  return /^[0-9]{8}$/.test(digits) ? digits : '';
}

function classifyV2(raw: string, trimmed: string, obj: PairJsonRaw, nowMs: number): PairPayloadInfo {
  const t = activeUiTexts();
  const badFields: string = t.pairInviteV2BadFields;
  const rawObj: Object = obj as Object;
  if (!hasOnlyKeys(rawObj, ['v', 'mode', 'relay', 'pid', 'hostPub', 'hostFp', 'exp', 'pake', 'code', 'requireLocalSasConfirm'])) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (obj.requireLocalSasConfirm !== undefined && typeof obj.requireLocalSasConfirm !== 'boolean') {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (obj.mode !== 'pake') {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (typeof obj.relay !== 'string' || !isValidRelayUrl(obj.relay)) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  const relay: string = obj.relay;
  if (typeof obj.pid !== 'string' || !isSafeId(obj.pid)) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  const pid: string = obj.pid;
  if (typeof obj.hostPub !== 'string' || !isValidBase64UrlId(obj.hostPub, Limits.PUBLIC_KEY_BYTES)
    || typeof obj.hostFp !== 'string' || !isValidBase64UrlId(obj.hostFp, Limits.FINGERPRINT_BYTES)) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  // hostFp 必须等于 SHA-256(hostPub)[0:16] base64url（与 protocol parsePakeInvite 一致）。
  let hostPubBytes: Uint8Array = new Uint8Array(0);
  try {
    hostPubBytes = base64Decode(obj.hostPub, true);
  } catch (e) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (hostPubBytes.length !== Limits.PUBLIC_KEY_BYTES
    || base64UrlEncode(nobleSha256(hostPubBytes).subarray(0, Limits.FINGERPRINT_BYTES)) !== obj.hostFp) {
    return rejected(raw, trimmed, 2, 'bad_fields', t.pairHostFpMismatch);
  }
  if (typeof obj.exp !== 'number' || !Number.isSafeInteger(obj.exp) || obj.exp < 1) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  const exp: number = obj.exp;
  const pake: PairJsonPake | undefined = obj.pake;
  if (pake === undefined || pake === null || typeof pake !== 'object' || Array.isArray(pake)) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (!hasOnlyKeys(pake as Object, ['suite', 'salt', 'idP', 'idV', 'mhf'])) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (typeof pake.suite !== 'string' || pake.suite.length === 0) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (pake.suite !== PAKE_V2_SUITE) {
    return rejected(raw, trimmed, 2, 'suite_unsupported', t.pairSuiteUnsupported);
  }
  if (typeof pake.salt !== 'string' || !isValidBase64UrlId(pake.salt, 16)) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (typeof pake.idP !== 'string' || typeof pake.idV !== 'string'
    || pake.idP !== PAKE_V2_ID_PROVER_PREFIX + pid
    || pake.idV !== PAKE_V2_ID_VERIFIER_PREFIX + pid) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  const mhf: PairJsonMhf | undefined = pake.mhf;
  if (mhf === undefined || mhf === null || typeof mhf !== 'object' || Array.isArray(mhf)) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (!hasOnlyKeys(mhf as Object, ['name', 'N', 'r', 'p', 'dkLen'])) {
    return rejected(raw, trimmed, 2, 'bad_fields', badFields);
  }
  if (mhf.name !== PAKE_V2_MHF_NAME || mhf.N !== PAKE_V2_MHF_N || mhf.r !== PAKE_V2_MHF_R
    || mhf.p !== PAKE_V2_MHF_P || mhf.dkLen !== PAKE_V2_MHF_DKLEN) {
    return rejected(raw, trimmed, 2, 'mhf_unsupported', t.pairMhfUnsupported);
  }
  let embeddedCode: string = '';
  let needsCode: boolean = true;
  if (obj.code !== undefined) {
    const normalizedCode: string = typeof obj.code === 'string' ? normalizeInviteCode(obj.code) : '';
    if (normalizedCode.length !== PAIR_CODE_DIGITS) {
      return rejected(raw, trimmed, 2, 'bad_code', t.pairEmbeddedCodeBad);
    }
    embeddedCode = normalizedCode;
    needsCode = false;
  }
  if (exp <= Math.floor(nowMs / 1000)) {
    return rejected(raw, trimmed, 2, 'expired', t.pairQrExpired);
  }
  return buildInfo(raw, trimmed, true, 2, 'pake', relay, pid, exp, embeddedCode, needsCode, '', '');
}


/**
 * A1：邀请是否要求本机确认门。只有通过完整校验的 v1/v2 邀请才读取该标记；
 * 缺省、非法或旧网关邀请一律返回 false（保持快速配对/自动确认行为）。
 */
export function requiresLocalSasConfirm(raw: string, nowMs: number): boolean {
  if (!classifyPairPayload(raw, nowMs).ok) { return false; }
  try {
    const obj: PairJsonRaw = JSON.parse(raw.trim()) as PairJsonRaw;
    return obj.requireLocalSasConfirm === true;
  } catch (e) {
    return false;
  }
}

/**
 * 分类并校验扫码/粘贴文本（不抛异常）。raw 原样保留，校验使用 trim 后的文本。
 * nowMs 用于本地过期预判（exp 为 Unix 秒；exp <= now 视为过期）。
 */
export function classifyPairPayload(raw: string, nowMs: number): PairPayloadInfo {
  const t = activeUiTexts();
  const original: string = typeof raw === 'string' ? raw : '';
  const trimmed: string = original.trim();
  if (trimmed.length === 0) {
    return rejected(original, trimmed, 0, 'empty', t.pairEmptyPayload);
  }
  if (utf8ByteLength(trimmed) > PAIR_SCAN_MAX_BYTES) {
    return rejected(original, trimmed, 0, 'too_large', t.pairTooLarge);
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(trimmed) as Object;
  } catch (e) {
    return rejected(original, trimmed, 0, 'not_json', t.pairNotJson);
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return rejected(original, trimmed, 0, 'not_dsh', t.pairNotDsh);
  }
  const obj: PairJsonRaw = parsed as PairJsonRaw;
  if (typeof obj.v !== 'number') {
    return rejected(original, trimmed, 0, 'not_dsh', t.pairNotDsh);
  }
  if (obj.v === 1) {
    return classifyV1(original, trimmed, nowMs);
  }
  if (obj.v === 2) {
    return classifyV2(original, trimmed, obj, nowMs);
  }
  return rejected(original, trimmed, 0, 'version_unsupported', t.pairVersionUnsupported);
}

/**
 * 扫码成功后的行为决策：
 *  - 仅合法 v1/v2 才写剪贴板 + 填输入框；
 *  - v1 自动提交；v2 含内嵌 code 自动提交；v2 无内嵌 code 聚焦口令输入不自动提交；
 *  - 非法/过期：不写剪贴板、不填框、不提交。
 */
export function decideScanAction(info: PairPayloadInfo): PairScanDecision {
  if (!info.ok) {
    return {
      writeClipboard: false, fillInvite: false, codeToFill: '', autoSubmit: false,
      submitKind: 'none', focusCode: false, error: info.message
    };
  }
  if (info.version === 1) {
    return {
      writeClipboard: true, fillInvite: true, codeToFill: '', autoSubmit: true,
      submitKind: 'v1', focusCode: false, error: ''
    };
  }
  if (info.version === 2 && info.mode === 'pake') {
    if (!info.needsCode && info.embeddedCode.length === PAIR_CODE_DIGITS) {
      return {
        writeClipboard: true, fillInvite: true, codeToFill: info.embeddedCode, autoSubmit: true,
        submitKind: 'v2_embedded', focusCode: false, error: ''
      };
    }
    return {
      writeClipboard: true, fillInvite: true, codeToFill: '', autoSubmit: false,
      submitKind: 'await_code', focusCode: true, error: ''
    };
  }
  return {
    writeClipboard: false, fillInvite: false, codeToFill: '', autoSubmit: false,
    submitKind: 'none', focusCode: false, error: activeUiTexts().pairNotDsh
  };
}

/**
 * 粘贴备选（PasteButton 用户手势/系统粘贴后回填输入框，不自动提交）：
 *  - 非空文本一律原样填入输入框（允许用户手动修改/重试）；
 *  - 合法 v2 内嵌口令时顺带填入口令；非法内容给出可恢复提示（isError=true）。
 */
export function applyPastedPairText(raw: string, nowMs: number): PairPasteResult {
  const t = activeUiTexts();
  const original: string = typeof raw === 'string' ? raw : '';
  const info: PairPayloadInfo = classifyPairPayload(original, nowMs);
  if (original.length === 0) {
    return {
      fillInvite: false, text: '', codeToFill: '', info: info,
      message: t.pairClipboardEmpty, isError: true
    };
  }
  const codeToFill: string = info.ok && info.version === 2 ? info.embeddedCode : '';
  let message: string = '';
  if (!info.ok) {
    message = t.pairFilledButPrefix + info.message + t.pairCheckRetrySuffix;
  } else if (info.version === 2 && info.needsCode) {
    message = t.pairInviteFilledV2;
  } else {
    message = t.pairFilledTapStart;
  }
  return {
    fillInvite: true, text: original, codeToFill: codeToFill, info: info,
    message: message, isError: !info.ok
  };
}

/**
 * 是否应自动提交（输入框 onChange 时使用）：仅 v2 且未内嵌口令、输入恰好 8 位数字时触发；
 * v1 / v2 内嵌口令返回 false（扫描时已自动提交）。
 */
export function shouldAutoSubmitCode(info: PairPayloadInfo, codeInput: string): boolean {
  if (!info.ok || info.version !== 2 || info.mode !== 'pake') { return false; }
  if (!info.needsCode) { return false; }
  return normalizePairCode(codeInput).length === PAIR_CODE_DIGITS;
}

/**
 * 8 位口令提交决策（手动“开始配对”与输入满 8 位自动提交共用）：
 *  - 必须持有合法 v2 邀请 JSON；仅输入口令（无邀请）恒拒绝——绝不提供弱模式；
 *  - v2 无内嵌口令：必须输入恰好 8 位数字；
 *  - v2 有内嵌口令：未输入时用内嵌口令；输入了但与内嵌不一致则拒绝（提示重新扫码）；
 *  - v1 内容提示直接开始配对，不走口令流程。
 */
export function decidePakeSubmit(inviteText: string, codeInput: string, nowMs: number): PairCodeSubmitResult {
  const t = activeUiTexts();
  const info: PairPayloadInfo = classifyPairPayload(inviteText, nowMs);
  if (info.trimmed.length === 0) {
    return {
      canSubmit: false, code: '', info: info,
      message: t.pairNeedInviteFirstShort
    };
  }
  if (!info.ok) {
    return { canSubmit: false, code: '', info: info, message: info.message };
  }
  if (info.version === 1) {
    return {
      canSubmit: false, code: '', info: info,
      message: t.pairDirectQrNoCode
    };
  }
  if (info.version !== 2 || info.mode !== 'pake') {
    return { canSubmit: false, code: '', info: info, message: t.pairNotCodeInvite };
  }
  const typed: string = normalizePairCode(codeInput);
  if (!info.needsCode) {
    if (typed.length > 0 && typed !== info.embeddedCode) {
      return {
        canSubmit: false, code: '', info: info,
        message: t.pairCodeMismatch
      };
    }
    return { canSubmit: true, code: info.embeddedCode, info: info, message: '' };
  }
  if (typed.length !== PAIR_CODE_DIGITS) {
    return {
      canSubmit: false, code: '', info: info,
      message: codeInput.length === 0 ? t.pairEnterCode : t.pairCodeEightDigits
    };
  }
  return { canSubmit: true, code: typed, info: info, message: '' };
}

/** ScanKit 失败分类：1000500002=用户取消扫码（不提示错误、不改输入）；其它给出可操作提示。 */
export function scanFailureInfo(code: number, message: string): ScanFailureInfo {
  const t = activeUiTexts();
  if (code === 1000500002) {
    return { cancelled: true, message: t.pairScanCancelled };
  }
  if (code === 1000500001) {
    return { cancelled: false, message: t.pairScanServiceError };
  }
  if (code === 401) {
    return { cancelled: false, message: t.pairScanParamError };
  }
  if (code > 0) {
    return { cancelled: false, message: uiFormat(t.pairScanFailedCode, 'code', String(code)) };
  }
  return { cancelled: false, message: t.pairScanFailed };
}
