/**
 * VoiceSendLogic：0.2.1 语音发送改版（按住说话 → 松开自动转写 → 自动发送）的纯逻辑状态机与文案决策。
 * 不依赖 @kit.* / ArkUI，主机测试可原样复制为 .ts。
 *
 * 交互口径：
 *  - 输入栏语音按钮“按住说话”：按下开始录音（16kHz 单声道 PCM16，≤60s）；按住时显示计时/波形与“松开发送，上滑取消”。
 *  - 上滑超过阈值（dy <= -60vp）进入“松开取消”态；此时松手丢弃音频，不转写、不发送。
 *  - 松开（未取消）或达到 60s 上限自动停止 → 转写中… → 转写文本非空则自动作为一条用户消息发送（无确认页/无二次点击）。
 *  - 转写为空 → “未识别到语音内容，请重试”；转写/发送失败沿用既有错误提示；均可再次按住重试。
 *  - 60s 自动停止后松手不得重复停止/重复发送（release 在非 recording 阶段返回 none）。
 *  - 会话归档只读/不可用时按住语音不开始录音、不发送（沿用 Composer.usable 守卫）。
 *
 * 状态迁移：
 *   idle --pressStart()--> recording
 *   recording --move(dy)--> recording（cancelArmed 随 dy 更新）
 *   recording --release()--> transcribing（未取消）/ idle（已取消）
 *   recording --autoStop()--> transcribing（未取消）/ idle（已取消）
 *   transcribing --transcribeSucceeded(text, token)--> idle（非空=自动发送；空=提示重试）
 *   transcribing --transcribeFailed(code, token)--> idle（明确错误提示）
 */

// 0.3.0 四语言全界面：统一文案入口（lang 缺省时取活动语言；活动语言缺省 zh-Hans，既有单测行为不变）。
import { activeUiLang, activeUiTexts, uiFormat, uiTexts } from './UiTexts';

export const VOICE_PHASE_IDLE: string = 'idle';
export const VOICE_PHASE_RECORDING: string = 'recording';
export const VOICE_PHASE_TRANSCRIBING: string = 'transcribing';

/** 语音发送方式：hold（按住说话，默认）/ tap（按一下说话）。 */
export const VOICE_MODE_HOLD: string = 'hold';
export const VOICE_MODE_TAP: string = 'tap';

/** 上滑取消阈值（vp，负值表示向上滑动）。 */
export const VOICE_CANCEL_DISTANCE_VP: number = 60;

export const VOICE_BUTTON_IDLE_TEXT: string = uiTexts('zh-Hans').voiceBtnIdle;
export const VOICE_BUTTON_RECORDING_TEXT: string = uiTexts('zh-Hans').voiceBtnSend;
export const VOICE_BUTTON_CANCEL_TEXT: string = uiTexts('zh-Hans').voiceBtnCancel;
export const VOICE_BUTTON_TRANSCRIBING_TEXT: string = uiTexts('zh-Hans').voiceBtnTranscribing;

export const VOICE_RECORD_HINT_TEXT: string = uiTexts('zh-Hans').voiceRecordHint;
export const VOICE_CANCEL_HINT_TEXT: string = uiTexts('zh-Hans').voiceCancelHint;
export const VOICE_TRANSCRIBING_TEXT: string = uiTexts('zh-Hans').voiceBtnTranscribing;
export const VOICE_TRANSCRIBING_DETAIL_TEXT: string = uiTexts('zh-Hans').voiceTranscribingDetail;
export const VOICE_AUTO_SEND_HINT_TEXT: string = uiTexts('zh-Hans').voiceAutoSendHint;
export const VOICE_RECORD_PERMISSION_NOTE_TEXT: string = uiTexts('zh-Hans').voicePermissionNote;

export const VOICE_EMPTY_RESULT_TEXT: string = uiTexts('zh-Hans').voiceEmptyResult;
export const VOICE_PERMISSION_DENIED_TEXT: string = uiTexts('zh-Hans').voicePermissionDenied;
export const VOICE_START_FAILED_TEXT: string = uiTexts('zh-Hans').voiceStartFailed;
export const VOICE_EMPTY_CAPTURE_TEXT: string = uiTexts('zh-Hans').voiceEmptyCapture;
export const VOICE_TOO_SHORT_TEXT: string = uiTexts('zh-Hans').voiceTooShort;
export const VOICE_CANCELLED_TEXT: string = uiTexts('zh-Hans').voiceCancelled;
export const VOICE_TRANSCRIBE_OFFLINE_TEXT: string = uiTexts('zh-Hans').voiceTranscribeOffline;
export const VOICE_TRANSCRIBE_TIMEOUT_TEXT: string = uiTexts('zh-Hans').voiceTranscribeTimeout;
export const VOICE_TRANSCRIBE_UNAVAILABLE_TEXT: string = uiTexts('zh-Hans').voiceTranscribeUnavailable;
export const VOICE_TRANSCRIBE_FAILED_TEXT: string = uiTexts('zh-Hans').voiceTranscribeFailed;
export const VOICE_SEND_BLOCKED_READONLY_TEXT: string = uiTexts('zh-Hans').voiceBlockedReadonly;
export const VOICE_SEND_BLOCKED_UNAVAILABLE_TEXT: string = uiTexts('zh-Hans').voiceBlockedUnavailable;

/** 上滑是否进入“松开取消”态（dy 为相对按下时的纵向位移，向上为负；达到 -60vp 即取消）。 */
export function voiceCancelArmed(dy: number): boolean {
  if (!Number.isFinite(dy)) { return false; }
  return dy <= -VOICE_CANCEL_DISTANCE_VP;
}

/** 语音发送方式归一化：仅 tap 生效，缺省/空/非法值一律回落 hold。 */
export function normalizeVoiceSendMode(raw: string | undefined | null): string {
  return raw === VOICE_MODE_TAP ? VOICE_MODE_TAP : VOICE_MODE_HOLD;
}

/** tap 模式点击动作：idle 开始、recording 停止、其它（含 transcribing）忽略。 */
export function tapVoiceAction(phase: string): string {
  if (phase === VOICE_PHASE_IDLE) { return 'start'; }
  if (phase === VOICE_PHASE_RECORDING) { return 'stop'; }
  return 'ignore';
}

/** 输入栏语音按钮当前文案。 */
export function voiceButtonLabel(phase: string, cancelArmed: boolean, lang: string = ''): string {
  const t = lang.length > 0 ? uiTexts(lang) : activeUiTexts();
  if (phase === VOICE_PHASE_RECORDING) {
    return cancelArmed ? t.voiceBtnCancel : t.voiceBtnSend;
  }
  if (phase === VOICE_PHASE_TRANSCRIBING) { return t.voiceBtnTranscribing; }
  return t.voiceBtnIdle;
}

/**
 * 按语音发送方式取按钮文案：
 *  - tap：idle=语音、recording=再按一下发送（不区分 cancelArmed）、transcribing=转写中…；
 *  - hold：沿用 voiceButtonLabel（按住/上滑取消/转写旧文案不变）。
 */
export function voiceButtonLabelForMode(phase: string, cancelArmed: boolean, mode: string,
  lang: string = ''): string {
  if (normalizeVoiceSendMode(mode) !== VOICE_MODE_TAP) {
    return voiceButtonLabel(phase, cancelArmed, lang);
  }
  const t = lang.length > 0 ? uiTexts(lang) : activeUiTexts();
  if (phase === VOICE_PHASE_RECORDING) { return t.voiceTapStopLabel; }
  if (phase === VOICE_PHASE_TRANSCRIBING) { return t.voiceBtnTranscribing; }
  return t.voiceBtnIdle;
}

/** 录音面板提示（按住态）。 */
export function voiceRecordHint(cancelArmed: boolean, lang: string = ''): string {
  const t = lang.length > 0 ? uiTexts(lang) : activeUiTexts();
  return cancelArmed ? t.voiceCancelHint : t.voiceRecordHint;
}

/**
 * 按语音发送方式取录音面板提示：
 *  - tap：录音中显示 tap 专属提示（再按一下语音按钮停止并发送）；
 *  - hold：沿用 voiceRecordHint（松开发送，上滑取消 / 松开取消）。
 */
export function voiceRecordHintForMode(cancelArmed: boolean, mode: string, lang: string = ''): string {
  if (normalizeVoiceSendMode(mode) !== VOICE_MODE_TAP) {
    return voiceRecordHint(cancelArmed, lang);
  }
  const t = lang.length > 0 ? uiTexts(lang) : activeUiTexts();
  return t.voiceTapRecordHint;
}

/** 录音计时显示：“mm:ss / 01:00”（封顶 60s）。 */
export function voiceProgressLabel(elapsedMs: number): string {
  let ms: number = Number.isFinite(elapsedMs) && elapsedMs > 0 ? elapsedMs : 0;
  if (ms > 60000) { ms = 60000; }
  const total: number = Math.floor(ms / 1000);
  const s: number = total % 60;
  const m: number = Math.floor(total / 60);
  const ss: string = s < 10 ? '0' + s : '' + s;
  const mm: string = m < 10 ? '0' + m : '' + m;
  return mm + ':' + ss + ' / 01:00';
}

/**
 * 按下语音按钮的前置门禁：
 *  - 'blocked-archived'：当前会话已归档只读（提示只读文案，不录音不发送）；
 *  - 'blocked-unusable'：当前会话不可用（未选择会话等）；
 *  - 'blocked-busy'：正在录音或转写中（忽略重复按下）；
 *  - 'start'：允许开始录音。
 */
export function voicePressGate(usable: boolean, archived: boolean, phase: string): string {
  if (archived) { return 'blocked-archived'; }
  if (!usable) { return 'blocked-unusable'; }
  if (phase !== VOICE_PHASE_IDLE) { return 'blocked-busy'; }
  return 'start';
}

export function voicePressBlockedMessage(gate: string, lang: string = ''): string {
  const t = lang.length > 0 ? uiTexts(lang) : activeUiTexts();
  if (gate === 'blocked-archived') { return t.voiceBlockedReadonly; }
  if (gate === 'blocked-unusable') { return t.voiceBlockedUnavailable; }
  return '';
}

/** 转写失败错误码 → 用户可读提示（保留既有超时/断线/未配对/voice_unavailable 错误语义）。 */
export function voiceTranscribeErrorText(code: string, lang: string = ''): string {
  const t = lang.length > 0 ? uiTexts(lang) : activeUiTexts();
  if (code === 'peer_offline') { return t.voiceTranscribeOffline; }
  if (code === 'timeout') { return t.voiceTranscribeTimeout; }
  if (code === 'voice_unavailable') { return t.voiceTranscribeUnavailable; }
  if (code === 'unauthenticated' || code === 'forbidden') { return t.voiceTranscribeAuthFailed; }
  if (code === 'rate_limited') { return t.voiceTranscribeRateLimited; }
  if (code === 'gateway_restarted') { return t.voiceTranscribeGatewayRestarted; }
  if (code === 'internal' || code.length === 0) { return t.voiceTranscribeFailed; }
  return uiFormat(t.voiceTranscribeFailedCode, 'code', code);
}

/**
 * 语音发送状态机（纯逻辑）。
 * - pressStart() 仅在 idle 成功；
 * - release()/autoStop() 仅 recording 成功（另一条路径已进入 transcribing 时返回 'none'，用于松手去重）；
 * - transcribeSucceeded/transcribeFailed 必须携带进入转写时的 token；token 不匹配（页面退出/重新录音等）返回 'ignore'，不发送。
 */
export class VoiceSendMachine {
  private phase: string = VOICE_PHASE_IDLE;
  private cancelArmed: boolean = false;
  private feedback: string = '';
  private feedbackKind: string = 'none';
  private transcribeToken: number = 0;

  current(): string {
    return this.phase;
  }

  isRecording(): boolean {
    return this.phase === VOICE_PHASE_RECORDING;
  }

  isTranscribing(): boolean {
    return this.phase === VOICE_PHASE_TRANSCRIBING;
  }

  isCancelArmed(): boolean {
    return this.cancelArmed;
  }

  feedbackText(): string {
    return this.feedback;
  }

  feedbackKindText(): string {
    return this.feedbackKind;
  }

  /** 当前这次转写会话的 token（进入转写时递增；回调需携带该 token）。 */
  activeToken(): number {
    return this.transcribeToken;
  }

  /** 按下：仅 idle 可进入 recording；清空旧提示与取消态。 */
  pressStart(): boolean {
    if (this.phase !== VOICE_PHASE_IDLE) { return false; }
    this.phase = VOICE_PHASE_RECORDING;
    this.cancelArmed = false;
    this.feedback = '';
    this.feedbackKind = 'none';
    return true;
  }

  /** 按住移动：仅录制中更新取消态；返回当前是否处于“松开取消”态。 */
  move(dy: number): boolean {
    if (this.phase !== VOICE_PHASE_RECORDING) { return false; }
    this.cancelArmed = voiceCancelArmed(dy);
    return this.cancelArmed;
  }

  /**
   * 松手：
   *  - 非录制阶段（已取消/已转写/60s 自动停止后）→ 'none'（不去重停止/不重复发送）；
   *  - 上滑取消态 → 'cancel'（丢弃音频，提示已取消）；
   *  - 正常松开 → 'transcribe'（进入转写，分配新 token）。
   */
  release(): string {
    if (this.phase !== VOICE_PHASE_RECORDING) { return 'none'; }
    if (this.cancelArmed) {
      this.phase = VOICE_PHASE_IDLE;
      this.cancelArmed = false;
      this.feedback = activeUiTexts().voiceCancelled;
      this.feedbackKind = 'info';
      return 'cancel';
    }
    this.phase = VOICE_PHASE_TRANSCRIBING;
    this.cancelArmed = false;
    this.transcribeToken++;
    return 'transcribe';
  }

  /**
   * 60s 上限（墙钟或 PCM 达到上限）自动停止：
   *  - 仅录制中响一次；之后松手返回 'none'；
   *  - 处于上滑取消态时按取消处理（不转写/不发送）。
   */
  autoStop(): string {
    if (this.phase !== VOICE_PHASE_RECORDING) { return 'none'; }
    if (this.cancelArmed) {
      this.phase = VOICE_PHASE_IDLE;
      this.cancelArmed = false;
      this.feedback = activeUiTexts().voiceCancelled;
      this.feedbackKind = 'info';
      return 'cancel';
    }
    this.phase = VOICE_PHASE_TRANSCRIBING;
    this.transcribeToken++;
    return 'transcribe';
  }

  /**
   * 麦克风权限被拒绝：回到 idle，给出明确文案，可再次按住重试。
   * 首次权限弹窗期间用户可能已先松手（状态已进入 transcribing），此时拒绝同样要复位为 idle。
   */
  permissionDenied(): string {
    if (this.phase === VOICE_PHASE_IDLE) { return this.feedback; }
    if (this.phase === VOICE_PHASE_TRANSCRIBING) { this.transcribeToken++; }
    this.phase = VOICE_PHASE_IDLE;
    this.cancelArmed = false;
    this.feedback = activeUiTexts().voicePermissionDenied;
    this.feedbackKind = 'error';
    return this.feedback;
  }

  /** 录音层失败（空采集/启动失败/按住过短等）：回到 idle，给出明确文案，可重试。 */
  recorderFailed(message: string): string {
    if (this.phase === VOICE_PHASE_IDLE) { return this.feedback; }
    this.phase = VOICE_PHASE_IDLE;
    this.cancelArmed = false;
    this.feedback = message.length > 0 ? message : activeUiTexts().voiceEmptyCapture;
    this.feedbackKind = 'error';
    return this.feedback;
  }

  /**
   * 转写成功回调：
   *  - token 不匹配 / 非转写阶段 → 'ignore'（过期回调不发送）；
   *  - 文本 trim 后为空 → 'empty'（不自动发送空内容，提示重试）；
   *  - 非空 → 'send'（调用方直接走文字发送路径自动发送一条用户消息）。
   */
  transcribeSucceeded(text: string, token: number): string {
    if (this.phase !== VOICE_PHASE_TRANSCRIBING || token !== this.transcribeToken) { return 'ignore'; }
    this.phase = VOICE_PHASE_IDLE;
    this.cancelArmed = false;
    const trimmed: string = text.trim();
    if (trimmed.length === 0) {
      this.feedback = activeUiTexts().voiceEmptyResult;
      this.feedbackKind = 'error';
      return 'empty';
    }
    this.feedback = '';
    this.feedbackKind = 'none';
    return 'send';
  }

  /** 转写失败回调：token 不匹配/非转写阶段忽略；否则回 idle 并显示对应中文提示。 */
  transcribeFailed(code: string, token: number): string {
    if (this.phase !== VOICE_PHASE_TRANSCRIBING || token !== this.transcribeToken) { return this.feedback; }
    this.phase = VOICE_PHASE_IDLE;
    this.cancelArmed = false;
    this.feedback = voiceTranscribeErrorText(code, activeUiLang());
    this.feedbackKind = 'error';
    return this.feedback;
  }

  /** 极短按住后松手（录音启动前/刚启动）：回 idle 并提示按住过短，可重试。 */
  tooShort(): string {
    if (this.phase === VOICE_PHASE_IDLE) { return this.feedback; }
    this.phase = VOICE_PHASE_IDLE;
    this.cancelArmed = false;
    this.feedback = activeUiTexts().voiceTooShort;
    this.feedbackKind = 'error';
    return this.feedback;
  }

  /** 页面退出/系统打断：静默复位，并使在途转写回调失效（token 递增）。 */
  cancel(): void {
    this.phase = VOICE_PHASE_IDLE;
    this.cancelArmed = false;
    this.transcribeToken++;
    this.feedback = '';
    this.feedbackKind = 'none';
  }

  /** 系统手势取消（TouchType.Cancel）：复位并提示已取消。 */
  cancelByGesture(): void {
    this.phase = VOICE_PHASE_IDLE;
    this.cancelArmed = false;
    this.transcribeToken++;
    this.feedback = activeUiTexts().voiceCancelled;
    this.feedbackKind = 'info';
  }
}
