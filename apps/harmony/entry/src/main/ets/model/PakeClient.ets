/**
 * PakeClient：手机端（prover）SPAKE2+ 客户端状态机 + v2 邀请/PAKE 帧严格校验。
 *
 * 角色与帧（对齐《下一版-C-PAKE实现说明》§2.4，protocol PairingDeviceV2）：
 *   手机 = prover（持 w1；shareP = x·G + w0·M），网关 = verifier（shareV = y·G + w0·N，L = w1·G）。
 *   {v:2,t:"pair",step:"pake_start",pairingId,suite,shareP}
 *   {v:2,t:"pair",step:"pake_verify",pairingId,suite,shareV,confirmV}
 *   {v:2,t:"pair",step:"pake_confirm",pairingId,suite,confirmP}
 *   {v:2,t:"pair",step:"pake_error",pairingId,reason,attemptsRemaining?}
 *
 * 安全：confirmV 先于发送 confirmP 做常量时间校验；失败立即 failed（不发 confirm）。
 * 成功后 pairingSecret (16B) 作为 synthetic v1 offer 交给既有 PairingDevice，v1 握手/E2E 不变。
 */
import { AppError, errorCodeOf } from '../common/Errors';
import { Limits } from '../common/Limits';
import {
  base64Decode,
  base64UrlEncode,
  isSafeId,
  isValidBase64UrlId,
  QrPayload,
  utf8Encode
} from './Protocol';
import {
  PAKE_ERROR_REASONS,
  PAKE_V2_ID_PROVER_PREFIX,
  PAKE_V2_ID_VERIFIER_PREFIX,
  PAKE_V2_SUITE,
  classifyPairPayload,
  hasOnlyKeys,
  normalizeInviteCode
} from './PairingScanLogic';
import {
  PakeInviteV2,
  PakeKeySchedule,
  buildPakeContext,
  derivePakeKeys,
  derivePakeMhf,
  derivePakeScalars,
  derivePairingSecret,
  expectedPakeIdP,
  expectedPakeIdV,
  pakeBytesEqual,
  pakeClientFinish,
  pakeStartWithScalar,
  samplePakeScalar
} from './PakeCrypto';
import { activeUiTexts, uiFormat } from './UiTexts';

export interface PakeStartFrame {
  v: number;
  t: string;
  step: string;
  pairingId: string;
  suite: string;
  shareP: string;
}

export interface PakeVerifyFrame {
  v: number;
  t: string;
  step: string;
  pairingId: string;
  suite: string;
  shareV: string;
  confirmV: string;
}

export interface PakeConfirmFrame {
  v: number;
  t: string;
  step: string;
  pairingId: string;
  suite: string;
  confirmP: string;
}

export interface PakeErrorFrame {
  v: number;
  t: string;
  step: string;
  pairingId: string;
  reason: string;
  attemptsRemaining?: number;
}

export interface PakeClientOptions {
  now?: () => number;
  randomBytes?: (n: number) => Uint8Array;
  /** 仅测试/确定性向量：32B 大端非零标量 x。 */
  xScalar?: Uint8Array;
}

interface PakeJsonMhf {
  name?: string;
  N?: number;
  r?: number;
  p?: number;
  dkLen?: number;
}

interface PakeJsonParams {
  suite?: string;
  salt?: string;
  idP?: string;
  idV?: string;
  mhf?: PakeJsonMhf;
}

interface PakeJsonInvite {
  v?: number;
  mode?: string;
  relay?: string;
  pid?: string;
  hostPub?: string;
  hostFp?: string;
  exp?: number;
  pake?: PakeJsonParams;
  code?: string;
}

/**
 * 解析并严格校验 v2 邀请（复用 PairingScanLogic 的最终 schema 校验：严格键集/指纹/绑定/过期）。
 * 调用方必须已用 codeInput 完成 8 位口令归一化/校验（PakeClient 不再访问 UI 输入）。
 */
export function parsePakeInviteV2(text: string, nowMs: number): PakeInviteV2 {
  const info = classifyPairPayload(text, nowMs);
  if (!info.ok) {
    const code: string = info.errorKey === 'expired' ? 'pairing_expired'
      : (info.errorKey === 'suite_unsupported' ? 'suite_unsupported' : 'pairing_bad_qr');
    throw new AppError(code, info.message);
  }
  if (info.version !== 2 || info.mode !== 'pake') {
    throw new AppError('pairing_bad_qr', activeUiTexts().pairNotCodeInvite);
  }
  const obj: PakeJsonInvite = JSON.parse(info.trimmed) as PakeJsonInvite;
  const pake: PakeJsonParams = obj.pake as PakeJsonParams;
  return {
    v: 2,
    mode: 'pake',
    relay: obj.relay as string,
    pid: obj.pid as string,
    hostPub: obj.hostPub as string,
    hostFp: obj.hostFp as string,
    exp: obj.exp as number,
    suite: pake.suite as string,
    salt: pake.salt as string,
    idP: pake.idP as string,
    idV: pake.idV as string,
    embeddedCode: info.embeddedCode
  };
}

function invalid(message: string): AppError {
  return new AppError('schema_invalid', message);
}

/** 校验 pair.pake_verify（严格键集；共享/确认字段 canonical base64url 且长度正确）。 */
export function validatePakeVerify(input: Object, expectedPid: string): PakeVerifyFrame {
  if (!hasOnlyKeys(input, ['v', 't', 'step', 'pairingId', 'suite', 'shareV', 'confirmV'])) {
    throw invalid('pake_verify keys');
  }
  const m: PakeVerifyFrame = input as PakeVerifyFrame;
  if (m.v !== 2 || m.t !== 'pair' || m.step !== 'pake_verify') { throw invalid('pake_verify header'); }
  if (typeof m.pairingId !== 'string' || m.pairingId !== expectedPid) { throw invalid('pake_verify pairingId'); }
  if (typeof m.suite !== 'string' || m.suite !== PAKE_V2_SUITE) {
    throw new AppError('suite_unsupported', 'pake_verify suite');
  }
  if (typeof m.shareV !== 'string' || !isValidBase64UrlId(m.shareV, Limits.PAKE_SHARE_BYTES)) {
    throw invalid('pake_verify shareV');
  }
  const shareVBytes: Uint8Array = base64Decode(m.shareV, true);
  if (shareVBytes[0] !== 0x04) { throw invalid('pake_verify shareV prefix'); }
  if (typeof m.confirmV !== 'string' || !isValidBase64UrlId(m.confirmV, Limits.PAKE_CONFIRM_BYTES)) {
    throw invalid('pake_verify confirmV');
  }
  return { v: 2, t: 'pair', step: 'pake_verify', pairingId: m.pairingId, suite: m.suite,
    shareV: m.shareV, confirmV: m.confirmV };
}

/** 校验 pair.pake_error（严格键集；reason 必须在协议枚举内）。 */
export function validatePakeError(input: Object, expectedPid: string): PakeErrorFrame {
  if (!hasOnlyKeys(input, ['v', 't', 'step', 'pairingId', 'reason', 'attemptsRemaining'])) {
    throw invalid('pake_error keys');
  }
  const m: PakeErrorFrame = input as PakeErrorFrame;
  if (m.v !== 2 || m.t !== 'pair' || m.step !== 'pake_error') { throw invalid('pake_error header'); }
  if (typeof m.pairingId !== 'string' || m.pairingId !== expectedPid) { throw invalid('pake_error pairingId'); }
  if (typeof m.reason !== 'string' || PAKE_ERROR_REASONS.indexOf(m.reason) < 0) {
    throw invalid('pake_error reason');
  }
  const out: PakeErrorFrame = {
    v: 2, t: 'pair', step: 'pake_error', pairingId: m.pairingId, reason: m.reason
  };
  if (m.attemptsRemaining !== undefined) {
    if (typeof m.attemptsRemaining !== 'number' || !Number.isSafeInteger(m.attemptsRemaining)
      || m.attemptsRemaining < 0 || m.attemptsRemaining > 1000) {
      throw invalid('pake_error attemptsRemaining');
    }
    out.attemptsRemaining = m.attemptsRemaining;
  }
  return out;
}

/** 线缆 reason → 可操作提示（四语言，取活动语言；Terminal 失败一律提示重新生成邀请，不提供弱模式）。 */
export function pakeErrorUserMessage(reason: string, attemptsRemaining?: number): string {
  const t = activeUiTexts();
  if (reason === 'pake_confirm_failed') {
    let msg: string = t.pakeErrConfirmFailed;
    if (attemptsRemaining !== undefined) { msg += uiFormat(t.pakeErrRemaining, 'n', String(attemptsRemaining)); }
    return msg;
  }
  if (reason === 'pairing_attempts_exhausted') {
    return t.pakeErrAttemptsExhausted;
  }
  if (reason === 'pairing_expired') { return t.pakeErrExpired; }
  if (reason === 'pairing_superseded') { return t.pakeErrSuperseded; }
  if (reason === 'pairing_not_found') { return t.pakeErrNotFound; }
  if (reason === 'pairing_used') { return t.pakeErrUsed; }
  if (reason === 'pairing_state') { return t.pakeErrState; }
  if (reason === 'suite_unsupported') { return t.pairSuiteUnsupported; }
  if (reason === 'schema_invalid') { return t.pakeErrSchemaInvalid; }
  if (reason === 'pake_failed') { return t.pakeErrFailed; }
  if (reason === 'pake_unavailable') { return t.pakeErrUnavailable; }
  return t.pakeErrGeneric;
}

export class PakeClient {
  private readonly invite: PakeInviteV2;
  private readonly context: Uint8Array;
  private readonly w0: Uint8Array;
  private readonly w1: Uint8Array;
  private readonly now: () => number;
  private readonly randomBytes?: (n: number) => Uint8Array;
  private readonly xScalar?: Uint8Array;
  private state: string = 'created';
  private x?: Uint8Array;
  private shareP?: Uint8Array;
  private confirmP?: Uint8Array;
  private pairingSecretValue?: Uint8Array;

  constructor(invite: PakeInviteV2, code: string, options?: PakeClientOptions) {
    this.invite = invite;
    this.now = options !== undefined && options.now !== undefined ? options.now : () => Date.now();
    this.randomBytes = options !== undefined ? options.randomBytes : undefined;
    this.xScalar = options !== undefined ? options.xScalar : undefined;
    if (this.invite.exp <= Math.floor(this.now() / 1000)) {
      throw new AppError('pairing_expired', 'qr.exp');
    }
    if (invite.suite !== PAKE_V2_SUITE) { throw new AppError('suite_unsupported', 'suite'); }
    if (invite.idP !== expectedPakeIdP(invite.pid) || invite.idV !== expectedPakeIdV(invite.pid)) {
      throw new AppError('pairing_bad_qr', 'idP/idV binding');
    }
    const normalized: string = normalizeInviteCode(code);
    if (normalized.length !== 8) { throw new AppError('pairing_bad_qr', 'code'); }
    let salt: Uint8Array;
    try {
      salt = base64Decode(invite.salt, true);
    } catch (e) {
      throw new AppError('pairing_bad_qr', 'salt');
    }
    if (salt.length !== Limits.PAKE_SALT_BYTES) { throw new AppError('pairing_bad_qr', 'salt length'); }
    this.context = buildPakeContext(invite);
    let mhfOutput: Uint8Array;
    try {
      mhfOutput = derivePakeMhf(normalized, salt, invite.idP, invite.idV);
    } catch (e) {
      throw new AppError('pake_failed', 'mhf');
    }
    try {
      const material = derivePakeScalars(mhfOutput);
      this.w0 = material.w0;
      this.w1 = material.w1;
    } catch (e) {
      throw new AppError('pake_failed', 'deriveScalars');
    } finally {
      mhfOutput.fill(0);
    }
  }

  getState(): string { return this.state; }
  getInvite(): PakeInviteV2 { return this.invite; }
  getPairingSecret(): Uint8Array | undefined { return this.pairingSecretValue; }

  /** 生成 pair.pake_start（shareP = x·G + w0·M）。 */
  buildPakeStart(): PakeStartFrame {
    if (this.state !== 'created') { throw new AppError('pairing_state', 'expected_created'); }
    if (this.invite.exp <= Math.floor(this.now() / 1000)) {
      this.state = 'failed';
      throw new AppError('pairing_expired', 'qr.exp');
    }
    try {
      let x: Uint8Array;
      if (this.xScalar !== undefined) {
        x = this.xScalar;
      } else if (this.randomBytes !== undefined) {
        x = samplePakeScalar(this.randomBytes);
      } else {
        throw new Error('no rng');
      }
      const started = pakeStartWithScalar(this.w0, x);
      this.x = started.x;
      this.shareP = started.shareP;
      this.state = 'pake_start_sent';
      return {
        v: 2, t: 'pair', step: 'pake_start', pairingId: this.invite.pid,
        suite: PAKE_V2_SUITE, shareP: base64UrlEncode(started.shareP)
      };
    } catch (e) {
      this.state = 'failed';
      throw new AppError('pake_failed', 'client_start');
    }
  }

  /**
   * 处理 pair.pake_verify：算 Z/V/K，先常量时间校验 confirmV；失败立即 failed 且不产生 confirmP。
   */
  receivePakeVerify(input: Object): void {
    if (this.state !== 'pake_start_sent' || this.x === undefined || this.shareP === undefined) {
      throw new AppError('pairing_state', 'expected_pake_start_sent');
    }
    let msg: PakeVerifyFrame;
    try {
      msg = validatePakeVerify(input, this.invite.pid);
    } catch (e) {
      this.state = 'failed';
      throw e as Error;
    }
    if (this.invite.exp <= Math.floor(this.now() / 1000)) {
      this.state = 'failed';
      throw new AppError('pairing_expired', 'qr.exp');
    }
    let shareV: Uint8Array | undefined;
    let receivedConfirmV: Uint8Array | undefined;
    let Z: Uint8Array | undefined;
    let V: Uint8Array | undefined;
    let keys: PakeKeySchedule | undefined;
    try {
      shareV = base64Decode(msg.shareV, true);
      receivedConfirmV = base64Decode(msg.confirmV, true);
      const finished = pakeClientFinish(this.w0, this.w1, this.x, shareV);
      Z = finished.Z;
      V = finished.V;
      const shareVBytes: Uint8Array = shareV as Uint8Array;
      keys = derivePakeKeys(this.context, utf8Encode(this.invite.idP), utf8Encode(this.invite.idV),
        this.w0, this.shareP, shareVBytes, Z, V);
      const verified: boolean = pakeBytesEqual(keys.confirmV, receivedConfirmV as Uint8Array);
      if (!verified) {
        this.state = 'failed';
        throw new AppError('pairing_bad_proof', 'confirmV');
      }
      this.confirmP = keys.confirmP;
      this.pairingSecretValue = derivePairingSecret(keys.K_shared, this.context);
      this.state = 'pake_verified';
    } catch (e) {
      const code: string = errorCodeOf(e as Error, '');
      if (code !== 'pairing_bad_proof' && code !== 'pairing_expired') { this.state = 'failed'; }
      if (code.length > 0) { throw e as Error; }
      this.state = 'failed';
      throw new AppError('pake_failed', 'pake_verify');
    } finally {
      if (Z !== undefined) { Z.fill(0); }
      if (V !== undefined) { V.fill(0); }
      if (keys !== undefined) {
        keys.K_main.fill(0);
        keys.K_confirmP.fill(0);
        keys.K_confirmV.fill(0);
        keys.K_shared.fill(0);
      }
      if (shareV !== undefined) { shareV.fill(0); }
      if (receivedConfirmV !== undefined) { receivedConfirmV.fill(0); }
    }
  }

  /** 生成 pair.pake_confirm（confirmP = HMAC(K_confirmP, shareV)）。 */
  buildPakeConfirm(): PakeConfirmFrame {
    if (this.state !== 'pake_verified' || this.confirmP === undefined) {
      throw new AppError('pairing_state', 'expected_pake_verified');
    }
    const confirmP: Uint8Array = this.confirmP;
    this.confirmP = undefined;
    this.state = 'pake_confirmed';
    return {
      v: 2, t: 'pair', step: 'pake_confirm', pairingId: this.invite.pid,
      suite: PAKE_V2_SUITE, confirmP: base64UrlEncode(confirmP)
    };
  }

  /** 处理 pair.pake_error：配对失败（终态）。 */
  receivePakeError(input: Object): PakeErrorFrame {
    const msg: PakeErrorFrame = validatePakeError(input, this.invite.pid);
    this.state = 'failed';
    return msg;
  }

  /**
   * pake_confirmed 后构造 synthetic v1 QR：offer = b64url(pairingSecret)（仅内存），
   * 复用现有 PairingDevice（device_hello/host_hello/SAS/finish）与 E2E。
   */
  createPairingQr(): QrPayload {
    if (this.state !== 'pake_confirmed' || this.pairingSecretValue === undefined) {
      throw new AppError('pairing_state', 'expected_pake_confirmed');
    }
    return {
      v: 1,
      relay: this.invite.relay,
      pid: this.invite.pid,
      offer: base64UrlEncode(this.pairingSecretValue),
      hostPub: this.invite.hostPub,
      hostFp: this.invite.hostFp,
      exp: this.invite.exp
    };
  }

  /** 取消/超时/失败时清除内存中的 PAKE 材料。 */
  abort(): void {
    this.state = 'failed';
    this.x = undefined;
    this.shareP = undefined;
    this.confirmP = undefined;
    this.pairingSecretValue = undefined;
    this.w0.fill(0);
    this.w1.fill(0);
  }
}

/** 供测试/诊断：导出 id 前缀（与 protocol 一致）。 */
export const PAKE_CLIENT_ID_PROVER_PREFIX: string = PAKE_V2_ID_PROVER_PREFIX;
export const PAKE_CLIENT_ID_VERIFIER_PREFIX: string = PAKE_V2_ID_VERIFIER_PREFIX;
