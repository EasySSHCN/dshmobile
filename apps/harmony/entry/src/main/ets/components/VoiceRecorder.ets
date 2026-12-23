/**
 * VoiceRecorder：0.2.1 语音采集控制器（无 UI）。
 * AudioCapturer 录制 16kHz / 单声道 / PCM16（≤60s）；“按住说话”按下开始、松手停止；60s 上限自动停止并回调 onAutoStop。
 * 录音态 UI（计时/波形/“松开发送，上滑取消”）由 SessionDetailPage 渲染；本文件已移除旧的录音按钮 UI（改由输入栏按住说话驱动）。
 * 首次使用请求 MICROPHONE 权限；未授权时回调 onFailed('permission_denied', 文案)，不录音。
 * 音频只在内存中流转，不写盘；页面退出/取消/permission 拒绝时释放 capturer。
 *
 * P-04 要点保留：
 *  - readData 的 ArrayBuffer 是可复用原生缓冲：每块深拷贝后累积（PcmAccumulator）；
 *  - 不在 readData 回调内调用 stop/release（setTimeout 0 脱离回调）；
 *  - 墙钟 60s 或累计 1,920,000B 任一到达即自动停止并回调 onAutoStop，由页面决定进入转写（或上滑态取消）；
 *  - 取消/新录制会递增 generation，使在途的 start/finish 回调失效（不误报旧录音）。
 */
import { audio } from '@kit.AudioKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { Limits } from '../common/Limits';
// 0.3.0 四语言全界面：录音失败提示按活动语言输出（AppStore.applyUiLanguage 同步）。
import { activeUiTexts } from '../model/UiTexts';
import {
  PcmAccumulator,
  VoicePhaseMachine,
  pcmDurationMs,
  shouldAutoStop
} from '../model/AudioFormat';

const RECORD_TIMER_MS: number = 100;

export interface VoiceRecorderCallbacks {
  /** 计时 tick（墙钟毫秒，封顶 60s）。 */
  onElapsed: (elapsedMs: number) => void;
  /** 音量电平 0..1（波形用）。 */
  onLevel: (level: number) => void;
  /** 60s 上限（墙钟或数据量）自动停止；页面据此走与松手相同的转写流程（或取消态丢弃）。 */
  onAutoStop: () => void;
  /** 正常停止且采到数据（封装完整 PCM 与时长）。 */
  onRecorded: (pcm: Uint8Array, durationMs: number) => void;
  /** 启动/权限/空采集/过短等失败（kind: permission_denied | start_failed | empty | too_short）。 */
  onFailed: (kind: string, message: string) => void;
}

export class VoiceRecorder {
  private callbacks?: VoiceRecorderCallbacks;
  private capturer?: audio.AudioCapturer;
  private dataCallback?: (buffer: ArrayBuffer) => void;
  private accumulator: PcmAccumulator = new PcmAccumulator();
  private phase: VoicePhaseMachine = new VoicePhaseMachine();
  private timer: number = -1;
  private finishTimer: number = -1;
  private startedAt: number = 0;
  private state: string = 'idle'; // idle | starting | recording | finishing
  private generation: number = 0;
  private stopRequested: boolean = false;
  private cancelRequested: boolean = false;
  private autoStopNotified: boolean = false;

  setCallbacks(callbacks: VoiceRecorderCallbacks): void {
    this.callbacks = callbacks;
  }

  isRecording(): boolean {
    return this.state === 'recording';
  }

  /** 请求麦克风权限并开始采集；结果经 callbacks（onFailed/onRecorded/onAutoStop）异步通知。 */
  async start(ctx: common.UIAbilityContext): Promise<void> {
    if (this.state !== 'idle') { return; }
    this.state = 'starting';
    this.generation++;
    const gen: number = this.generation;
    this.stopRequested = false;
    this.cancelRequested = false;
    this.autoStopNotified = false;
    this.accumulator = new PcmAccumulator();
    const granted: boolean = await this.ensurePermission(ctx);
    if (gen !== this.generation) { return; }
    if (!granted) {
      this.state = 'idle';
      this.fireFailed('permission_denied', activeUiTexts().voicePermissionDenied);
      return;
    }
    if (this.cancelRequested || this.stopRequested) {
      const cancelled: boolean = this.cancelRequested;
      this.state = 'idle';
      this.cancelRequested = false;
      this.stopRequested = false;
      if (cancelled) { return; } // 页面已复位，无需回调
      this.fireFailed('too_short', activeUiTexts().voiceTooShort);
      return;
    }
    let capturer: audio.AudioCapturer;
    try {
      const streamInfo: audio.AudioStreamInfo = {
        samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
      };
      const capturerInfo: audio.AudioCapturerInfo = {
        source: audio.SourceType.SOURCE_TYPE_MIC,
        capturerFlags: 0
      };
      const options: audio.AudioCapturerOptions = { streamInfo: streamInfo, capturerInfo: capturerInfo };
      capturer = await audio.createAudioCapturer(options);
    } catch (e) {
      if (gen !== this.generation) { return; }
      this.state = 'idle';
      this.fireFailed('start_failed', activeUiTexts().voiceStartFailed);
      return;
    }
    if (gen !== this.generation || this.cancelRequested || this.stopRequested) {
      try { await capturer.release(); } catch (e) { /* ignore */ }
      if (gen !== this.generation) { return; }
      const cancelled: boolean = this.cancelRequested;
      this.state = 'idle';
      this.cancelRequested = false;
      this.stopRequested = false;
      if (!cancelled) { this.fireFailed('too_short', activeUiTexts().voiceTooShort); }
      return;
    }
    this.capturer = capturer;
    const callback: (buffer: ArrayBuffer) => void = (buffer: ArrayBuffer) => { this.onAudioData(buffer); };
    this.dataCallback = callback;
    try {
      capturer.on('readData', callback);
    } catch (e) {
      this.state = 'idle';
      await this.releaseCapturer();
      this.fireFailed('start_failed', activeUiTexts().voiceStartFailed);
      return;
    }
    try {
      await capturer.start();
    } catch (e) {
      if (gen !== this.generation) { return; }
      this.state = 'idle';
      await this.releaseCapturer();
      this.fireFailed('start_failed', activeUiTexts().voiceStartFailed);
      return;
    }
    if (gen !== this.generation || this.cancelRequested) {
      if (gen === this.generation) { this.cancelRequested = false; }
      this.state = 'idle';
      await this.releaseCapturer();
      return;
    }
    this.state = 'recording';
    this.phase = new VoicePhaseMachine();
    this.phase.begin();
    this.startedAt = Date.now();
    if (this.stopRequested) {
      // 启动期间用户已松手：直接进入与松手相同的结束流程（数据为空则明确提示重试）
      this.stopRequested = false;
      this.beginFinish();
      return;
    }
    this.timer = setInterval(() => { this.onTimerTick(); }, RECORD_TIMER_MS);
  }

  /** 松手停止（未取消）：进入结束流程，稍后 onRecorded 或 onFailed('empty')。 */
  stop(): void {
    if (this.state === 'starting') {
      this.stopRequested = true;
      return;
    }
    if (this.state !== 'recording') { return; }
    this.beginFinish();
  }

  /** 取消/页面退出：丢弃已采数据并释放 capturer；在途 start/finish 回调因 generation 变化而失效。 */
  async cancel(): Promise<void> {
    this.generation++;
    this.cancelRequested = false;
    this.stopRequested = false;
    this.state = 'idle';
    this.accumulator.reset();
    if (this.phase.current() !== 'idle') { this.phase.cancel(); }
    await this.releaseCapturer();
  }

  private async ensurePermission(ctx: common.UIAbilityContext): Promise<boolean> {
    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const perm: Permissions = 'ohos.permission.MICROPHONE';
      const result = await atManager.requestPermissionsFromUser(ctx, [perm]);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (e) {
      return false;
    }
  }

  private onAudioData(buffer: ArrayBuffer): void {
    if (this.state !== 'recording') { return; }
    const view: Uint8Array = new Uint8Array(buffer);
    if (view.length === 0) { return; }
    const added: number = this.accumulator.append(view);
    if (added > 0 && this.callbacks !== undefined) {
      this.callbacks.onLevel(this.computeLevel(view));
    }
    if (this.accumulator.isFull()) {
      this.notifyAutoStop();
      return;
    }
  }

  private onTimerTick(): void {
    if (this.state !== 'recording') { return; }
    const elapsed: number = Date.now() - this.startedAt;
    if (this.callbacks !== undefined) {
      this.callbacks.onElapsed(Math.min(Limits.MAX_AUDIO_MS, elapsed));
    }
    if (shouldAutoStop(elapsed, this.accumulator.byteLength())) {
      this.notifyAutoStop();
    }
  }

  /** 60s 上限通知（墙钟或数据量任一到达）；只通知一次；脱离 readData 回调后异步触发。 */
  private notifyAutoStop(): void {
    if (this.autoStopNotified || this.state !== 'recording') { return; }
    this.autoStopNotified = true;
    const cb: VoiceRecorderCallbacks | undefined = this.callbacks;
    setTimeout(() => {
      if (cb !== undefined && this.state === 'recording') {
        cb.onAutoStop();
      }
    }, 0);
  }

  private beginFinish(): void {
    if (this.state !== 'recording' || this.finishTimer >= 0) { return; }
    this.state = 'finishing';
    this.clearTimer();
    if (this.phase.current() !== 'idle') { this.phase.requestStop(); }
    this.finishTimer = setTimeout(() => {
      this.finishTimer = -1;
      this.finishRecording();
    }, 0);
  }

  private async finishRecording(): Promise<void> {
    const gen: number = this.generation;
    const pcm: Uint8Array = this.accumulator.finish();
    const duration: number = pcm.length > 0 ? Math.max(1, pcmDurationMs(pcm.length)) : 0;
    await this.releaseCapturer();
    if (this.phase.current() === 'finishing') { this.phase.complete(); }
    if (gen !== this.generation) { return; }
    this.state = 'idle';
    if (pcm.length === 0) {
      this.fireFailed('empty', activeUiTexts().voiceEmptyCapture);
      return;
    }
    if (this.callbacks !== undefined) {
      this.callbacks.onRecorded(pcm, duration);
    }
  }

  private clearTimer(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private async releaseCapturer(): Promise<void> {
    this.clearTimer();
    if (this.finishTimer >= 0) {
      clearTimeout(this.finishTimer);
      this.finishTimer = -1;
    }
    const capturer: audio.AudioCapturer | undefined = this.capturer;
    const callback: ((buffer: ArrayBuffer) => void) | undefined = this.dataCallback;
    this.capturer = undefined;
    this.dataCallback = undefined;
    if (capturer !== undefined) {
      if (callback !== undefined) {
        try { capturer.off('readData', callback); } catch (e) { /* ignore */ }
      }
      try { await capturer.stop(); } catch (e) { /* not started */ }
      try { await capturer.release(); } catch (e) { /* ignore */ }
    }
    if (this.callbacks !== undefined) { this.callbacks.onLevel(0); }
  }

  private fireFailed(kind: string, message: string): void {
    if (this.callbacks !== undefined) {
      this.callbacks.onFailed(kind, message);
    }
  }

  private computeLevel(chunk: Uint8Array): number {
    let sum: number = 0;
    const n: number = Math.floor(chunk.length / 2);
    const step: number = Math.max(1, Math.floor(n / 64));
    let count: number = 0;
    for (let i = 0; i < n; i += step) {
      const lo: number = chunk[i * 2];
      const hi: number = chunk[i * 2 + 1];
      let v: number = (hi << 8) | lo;
      if (v >= 32768) { v -= 65536; }
      sum += v * v;
      count++;
    }
    if (count === 0) { return 0; }
    const rms: number = Math.sqrt(sum / count);
    return Math.min(1, rms / 8000);
  }
}
