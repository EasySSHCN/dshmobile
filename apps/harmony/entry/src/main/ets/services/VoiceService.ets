/**
 * VoiceService：
 * 1) 上行语音（默认本机转写，方案 §6.5）：录音（16kHz/单声道/PCM16）→ 封 WAV → E2E voice.transcribe
 *    → 返回文字；0.2.1 起由页面在文本非空时直接走文字 session.prompt 自动发送（无编辑确认/无二次点击）。
 *    本服务只负责转写（不落盘音频），发送由页面调用 AppStore.sendText 完成。
 * 2) 下行 TTS 朗读（方案 §10.5，定稿）：Core Speech Kit textToSpeech 端侧离线合成与播放；
 *    支持初始化、语言/音色选择、播放/停止/暂停/恢复/进度状态、离线可用性检测、失败降级提示。
 * 0.2.2 TTS 停止刷新修复：状态迁入 TtsStateStore（不可变快照 + version）；
 * 初始化与回调以 generation/requestId 校验，旧 engine 迟到回调不覆盖新状态；stop 立即清 speaking。
 */
import { textToSpeech } from '@kit.CoreSpeechKit';
import { Limits } from '../common/Limits';
import { base64Encode } from '../model/Protocol';
import { buildWav as buildWavBytes, pcmDurationMs } from '../model/AudioFormat';
import { TtsStateStore, TtsStatus, TTS_DEFAULT_LANGUAGE, TTS_DEFAULT_PERSON } from '../model/TtsState';
import { SessionService } from './SessionService';
import { activeUiTexts, uiFormat } from '../model/UiTexts';

export type TtsStatusCallback = (status: TtsStatus) => void;

class DshSpeakListener implements textToSpeech.SpeakListener {
  readonly onStartCb: (requestId: string) => void;
  readonly onCompleteCb: (requestId: string) => void;
  readonly onStopCb: (requestId: string) => void;
  readonly onErrorCb: (requestId: string, errorCode: number, errorMessage: string) => void;

  constructor(
    onStartCb: (requestId: string) => void,
    onCompleteCb: (requestId: string) => void,
    onStopCb: (requestId: string) => void,
    onErrorCb: (requestId: string, errorCode: number, errorMessage: string) => void
  ) {
    this.onStartCb = onStartCb;
    this.onCompleteCb = onCompleteCb;
    this.onStopCb = onStopCb;
    this.onErrorCb = onErrorCb;
  }

  onStart(requestId: string, response: textToSpeech.StartResponse): void {
    this.onStartCb(requestId);
  }

  onComplete(requestId: string, response: textToSpeech.CompleteResponse): void {
    this.onCompleteCb(requestId);
  }

  onStop(requestId: string, response: textToSpeech.StopResponse): void {
    this.onStopCb(requestId);
  }

  onError(requestId: string, errorCode: number, errorMessage: string): void {
    this.onErrorCb(requestId, errorCode, errorMessage);
  }
}

export class VoiceService {
  private engine?: textToSpeech.TextToSpeechEngine;
  private readonly tts: TtsStateStore = new TtsStateStore();
  private listener?: TtsStatusCallback;
  private readonly sessionService: SessionService;
  /** 初始化代数与在途 Promise：并发 ensureTts 合流；generation 变化后旧结果/旧回调失效。 */
  private initGen: number = -1;
  private initInFlight?: Promise<boolean>;
  private initLanguage: string = '';
  private initPerson: number = 0;

  constructor(sessionService: SessionService) {
    this.sessionService = sessionService;
  }

  setTtsListener(cb: TtsStatusCallback): void {
    this.listener = cb;
  }

  /** 返回不可变快照对象（每次状态变化为新对象，绝不原地修改）。 */
  getTtsStatus(): TtsStatus {
    return this.tts.snapshot();
  }

  private emit(): void {
    if (this.listener !== undefined) {
      this.listener(this.tts.snapshot());
    }
  }

  /**
   * 初始化端侧离线 TTS 引擎；只使用 offline 模式（online=1），不自动切在线。
   * - 相同参数的在途初始化直接复用同一 Promise，避免自动/手动同时首次点读创建两个 engine；
   * - 每次新的初始化 generation+1；旧 generation 的迟到 createEngine 结果直接 shutdown 丢弃；
   * - 旧 engine 先 shutdown，其回调即使迟到也因 generation/requestId 不匹配被忽略。
   */
  initTts(language: string = TTS_DEFAULT_LANGUAGE, person: number = TTS_DEFAULT_PERSON): Promise<boolean> {
    if (this.initInFlight !== undefined && this.initLanguage === language
      && this.initPerson === person) {
      return this.initInFlight;
    }
    const gen: number = this.tts.beginInit(language, person);
    this.initGen = gen;
    this.initLanguage = language;
    this.initPerson = person;
    this.emit();
    if (this.engine !== undefined) {
      const old: textToSpeech.TextToSpeechEngine = this.engine;
      this.engine = undefined;
      try { old.shutdown(); } catch (e) { /* ignore */ }
    }
    const promise: Promise<boolean> = this.doInit(gen, language, person).then((ok: boolean): boolean => {
      if (this.initGen === gen) {
        this.initInFlight = undefined;
      }
      return ok;
    });
    this.initInFlight = promise;
    return promise;
  }

  private async doInit(gen: number, language: string, person: number): Promise<boolean> {
    let created: textToSpeech.TextToSpeechEngine | undefined = undefined;
    try {
      const params: textToSpeech.CreateEngineParams = {
        language: language,
        person: person,
        online: 1
      };
      created = await textToSpeech.createEngine(params);
      // 迟到结果：更新一代初始化已开始/已 shutdown，旧 engine 不安装 listener、不写状态。
      if (!this.tts.isGenerationCurrent(gen)) {
        try { created.shutdown(); } catch (e) { /* ignore */ }
        return false;
      }
      const engine: textToSpeech.TextToSpeechEngine = created;
      const listener: DshSpeakListener = new DshSpeakListener(
        (requestId: string) => {
          if (this.tts.markStart(gen, requestId)) { this.emit(); }
        },
        (requestId: string) => {
          if (this.tts.markComplete(gen, requestId)) { this.emit(); }
        },
        (requestId: string) => {
          if (this.tts.markStopped(gen, requestId)) { this.emit(); }
        },
        (requestId: string, errorCode: number, errorMessage: string) => {
          const msg: string = uiFormat(activeUiTexts().ttsOfflineFailCode, 'code', String(errorCode));
          if (this.tts.markError(gen, requestId, msg)) { this.emit(); }
        }
      );
      engine.setListener(listener);
      this.engine = engine;
      if (!this.tts.completeInit(gen)) {
        if (this.engine === engine) { this.engine = undefined; }
        try { engine.shutdown(); } catch (e) { /* ignore */ }
        return false;
      }
      this.emit();
      return true;
    } catch (e) {
      if (created !== undefined) {
        if (this.engine === created) { this.engine = undefined; }
        try { created.shutdown(); } catch (ee) { /* ignore */ }
      }
      if (this.tts.failInit(gen, activeUiTexts().ttsInitUnavailable)) {
        this.emit();
      }
      return false;
    }
  }

  /** 可用性检测：查询离线中文音色列表；空列表或异常视为不可用。 */
  async probeTts(): Promise<string[]> {
    const result: string[] = [];
    let probeGen: number = -1;
    try {
      if (this.engine === undefined) {
        const ok: boolean = await this.initTts();
        if (!ok || this.engine === undefined) { return result; }
      }
      probeGen = this.tts.currentGeneration();
      const query: textToSpeech.VoiceQuery = { requestId: 'probe', online: 1 };
      const voices: textToSpeech.VoiceInfo[] = await this.engine.listVoices(query);
      if (!this.tts.isGenerationCurrent(probeGen)) { return result; }
      for (let i = 0; i < voices.length; i++) {
        result.push(voices[i].language + ':' + voices[i].person);
      }
      if (this.tts.setProbeResult(probeGen, result.length > 0, '')) { this.emit(); }
    } catch (e) {
      // 旧 probe 失败（例如 engine 已被新初始化替换）不得给新 generation 写错误态。
      if (probeGen >= 0 && this.tts.isGenerationCurrent(probeGen)
        && this.tts.setProbeResult(probeGen, false, activeUiTexts().stTtsVoicesUnavailable)) {
        this.emit();
      }
    }
    return result;
  }

  /**
   * 朗读助手文本（手动点读/自动朗读共用）；长文本截断到 10000 字符内（引擎上限）。
   * messageId 用于把“朗读中/已暂停”限定到触发朗读的消息气泡（避免所有气泡都显示旧状态）。
   */
  speakText(text: string, requestId: string, messageId: string = ''): boolean {
    if (this.engine === undefined) {
      if (this.tts.setError(activeUiTexts().ttsNotInitialized)) { this.emit(); }
      return false;
    }
    if (text.trim().length === 0) { return false; }
    let content: string = text;
    if (content.length > 10000) { content = content.substring(0, 10000); }
    try {
      if (this.engine.isBusy()) { this.engine.stop(); }
      const params: textToSpeech.SpeakParams = { requestId: requestId };
      this.tts.startRequest(requestId, messageId);
      this.engine.speak(content, params);
      this.emit();
      return true;
    } catch (e) {
      if (this.tts.setError(activeUiTexts().ttsReadFailed)) { this.emit(); }
      return false;
    }
  }

  /** 停止朗读：无论 engine 是否已丢失都先立即清理 speaking 状态；旧 onStop 回调随后被忽略。 */
  stopTts(): void {
    const changed: boolean = this.tts.stopLocal();
    if (this.engine !== undefined) {
      try { this.engine.stop(); } catch (e) { /* ignore */ }
    }
    if (changed) { this.emit(); }
  }

  pauseTts(): void {
    if (this.engine === undefined || !this.tts.snapshot().speaking) { return; }
    const gen: number = this.tts.currentGeneration();
    try {
      this.engine.pause();
      if (this.tts.setPaused(gen, true)) { this.emit(); }
    } catch (e) {
      if (this.tts.setErrorOnly(activeUiTexts().ttsPauseFailed)) { this.emit(); }
    }
  }

  resumeTts(): void {
    if (this.engine === undefined || !this.tts.snapshot().paused) { return; }
    const gen: number = this.tts.currentGeneration();
    try {
      this.engine.resume();
      if (this.tts.setPaused(gen, false)) { this.emit(); }
    } catch (e) {
      if (this.tts.setErrorOnly(activeUiTexts().ttsResumeFailed)) { this.emit(); }
    }
  }

  shutdown(): void {
    this.initGen = -1;
    this.initInFlight = undefined;
    if (this.engine !== undefined) {
      const old: textToSpeech.TextToSpeechEngine = this.engine;
      this.engine = undefined;
      try { old.shutdown(); } catch (e) { /* ignore */ }
    }
    if (this.tts.shutdown()) { this.emit(); }
  }

  // -------------------------------------------------------------------------
  // 上行语音：WAV 封装与转写（默认本机离线转写路径）
  // -------------------------------------------------------------------------

  /** 把 16kHz 单声道 PCM16 数据封装为 WAV（44 字节头）；纯逻辑在 model/AudioFormat。 */
  buildWav(pcm: Uint8Array, sampleRate: number = Limits.AUDIO_SAMPLE_RATE): Uint8Array {
    return buildWavBytes(pcm, sampleRate);
  }

  /** 发送转写给电脑端（E2E）；返回转写文本（0.2.1 起页面在文本非空时自动发送 prompt）。 */
  async transcribePcm(pcm: Uint8Array, durationMs: number): Promise<string> {
    const wav: Uint8Array = this.buildWav(pcm);
    const safeDuration: number = durationMs > 0 ? Math.min(Limits.MAX_AUDIO_MS, durationMs) : pcmDurationMs(pcm.length);
    const result = await this.sessionService.transcribe(base64Encode(wav), Math.max(1, safeDuration));
    return result.text;
  }
}
