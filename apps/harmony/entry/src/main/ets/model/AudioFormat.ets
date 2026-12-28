/**
 * AudioFormat：语音上行音频的纯逻辑（不依赖 @kit.*，可被主机侧测试原样复制为 .ts）。
 * 规格：16kHz / 单声道 / PCM16（S16LE）/ 最长 60s（1,920,000 字节数据）；
 * WAV = 44 字节标准 RIFF/WAVE 头 + PCM 数据。音频只在内存中流转，不落盘。
 */
import { AppError } from '../common/Errors';
import { Limits } from '../common/Limits';

/** 16kHz * 单声道 * 2B / 1000 = 32 字节/毫秒。 */
export const PCM_BYTES_PER_MS: number = Limits.AUDIO_SAMPLE_RATE * Limits.AUDIO_CHANNELS * 2 / 1000;

/** PCM 字节数对应的时长（毫秒，向下取整并封顶 60s）。 */
export function pcmDurationMs(bytes: number): number {
  if (bytes <= 0) { return 0; }
  const ms: number = Math.floor(bytes / PCM_BYTES_PER_MS);
  return ms > Limits.MAX_AUDIO_MS ? Limits.MAX_AUDIO_MS : ms;
}

/** 60s 上限对应的 PCM 数据字节数（1,920,000）。 */
export function maxPcmBytes(): number {
  return Limits.MAX_AUDIO_DATA_BYTES;
}

/**
 * 自动停止规则（墙钟与数据量任一达到上限即停）：
 *  - 墙钟 elapsedMs ≥ 60000；
 *  - 累计 PCM 字节 ≥ 1,920,000（16kHz/单声道/16bit 的 60s）。
 * 12.7s 正常采集（≈406,400B）不满足任一条件，不会触发自动停止。
 */
export function shouldAutoStop(elapsedMs: number, pcmBytes: number): boolean {
  return elapsedMs >= Limits.MAX_AUDIO_MS || pcmBytes >= Limits.MAX_AUDIO_DATA_BYTES;
}

/**
 * PCM 累积器：深拷贝每次采集回调的数据块。
 * 注意：AudioCapturer 的 readData ArrayBuffer 指向可复用的原生缓冲（回调返回后即被重新入队），
 * 只保存视图会让所有历史块都被后续帧覆盖，因此必须复制。
 */
export class PcmAccumulator {
  private chunks: Uint8Array[] = [];
  private total: number = 0;
  private dropped: number = 0;

  /** 追加一块 PCM（拷贝）；超出 60s 上限的尾部丢弃。返回实际追加的字节数。 */
  append(source: Uint8Array): number {
    if (source === undefined || source === null || source.length === 0) { return 0; }
    const remaining: number = Limits.MAX_AUDIO_DATA_BYTES - this.total;
    if (remaining <= 0) {
      this.dropped += source.length;
      return 0;
    }
    const take: number = source.length > remaining ? remaining : source.length;
    if (take <= 0) {
      this.dropped += source.length;
      return 0;
    }
    const copy: Uint8Array = new Uint8Array(take);
    copy.set(source.subarray(0, take));
    this.chunks.push(copy);
    this.total += take;
    this.dropped += source.length - take;
    return take;
  }

  byteLength(): number {
    return this.total;
  }

  droppedBytes(): number {
    return this.dropped;
  }

  durationMs(): number {
    return pcmDurationMs(this.total);
  }

  isFull(): boolean {
    return this.total >= Limits.MAX_AUDIO_DATA_BYTES;
  }

  hasData(): boolean {
    return this.total > 0;
  }

  /** 拼接全部已采数据并清空内部引用；PCM16 对齐：奇数尾字节丢弃。 */
  finish(): Uint8Array {
    const usable: number = this.total - (this.total % 2);
    const out: Uint8Array = new Uint8Array(usable);
    let off: number = 0;
    for (let i = 0; i < this.chunks.length && off < usable; i++) {
      const chunk: Uint8Array = this.chunks[i];
      const left: number = usable - off;
      const take: number = chunk.length > left ? left : chunk.length;
      out.set(take === chunk.length ? chunk : chunk.subarray(0, take), off);
      off += take;
    }
    this.chunks = [];
    this.total = 0;
    this.dropped = 0;
    return out;
  }

  reset(): void {
    this.chunks = [];
    this.total = 0;
    this.dropped = 0;
  }
}

/** 把 16kHz 单声道 PCM16 数据封装为标准 WAV（44 字节头）。 */
export function buildWav(pcm: Uint8Array, sampleRate: number = Limits.AUDIO_SAMPLE_RATE): Uint8Array {
  if (sampleRate !== Limits.AUDIO_SAMPLE_RATE) {
    throw new AppError('invalid_argument', 'sampleRate must be 16000');
  }
  if (pcm.length % 2 !== 0) {
    throw new AppError('invalid_argument', 'pcm length must be even (PCM16)');
  }
  if (pcm.length > Limits.MAX_AUDIO_DATA_BYTES) {
    throw new AppError('too_large', 'audio data exceeds 60s limit');
  }
  const out: Uint8Array = new Uint8Array(44 + pcm.length);
  writeAscii(out, 0, 'RIFF');
  writeU32LE(out, 4, 36 + pcm.length);
  writeAscii(out, 8, 'WAVE');
  writeAscii(out, 12, 'fmt ');
  writeU32LE(out, 16, 16);
  writeU16LE(out, 20, 1); // PCM
  writeU16LE(out, 22, Limits.AUDIO_CHANNELS);
  writeU32LE(out, 24, sampleRate);
  writeU32LE(out, 28, sampleRate * Limits.AUDIO_CHANNELS * 2);
  writeU16LE(out, 32, Limits.AUDIO_CHANNELS * 2);
  writeU16LE(out, 34, Limits.AUDIO_BITS_PER_SAMPLE);
  writeAscii(out, 36, 'data');
  writeU32LE(out, 40, pcm.length);
  out.set(pcm, 44);
  return out;
}

/**
 * 录音状态机（纯逻辑，供 VoiceRecorder 使用并可在主机侧单测）：
 *   idle --begin()--> recording --requestStop()--> finishing --complete()--> idle
 * 非法迁移（重复 begin / 重复 stop / 未录音 complete）返回 false，不改变状态。
 */
export class VoicePhaseMachine {
  private phase: string = 'idle';

  current(): string {
    return this.phase;
  }

  isRecording(): boolean {
    return this.phase === 'recording';
  }

  begin(): boolean {
    if (this.phase !== 'idle') { return false; }
    this.phase = 'recording';
    return true;
  }

  requestStop(): boolean {
    if (this.phase !== 'recording') { return false; }
    this.phase = 'finishing';
    return true;
  }

  complete(): boolean {
    if (this.phase !== 'finishing') { return false; }
    this.phase = 'idle';
    return true;
  }

  cancel(): void {
    this.phase = 'idle';
  }
}

function writeAscii(out: Uint8Array, off: number, text: string): void {
  for (let i = 0; i < text.length; i++) { out[off + i] = text.charCodeAt(i) & 0xff; }
}

function writeU16LE(out: Uint8Array, off: number, v: number): void {
  out[off] = v & 255;
  out[off + 1] = (v >>> 8) & 255;
}

function writeU32LE(out: Uint8Array, off: number, v: number): void {
  out[off] = v & 255;
  out[off + 1] = (v >>> 8) & 255;
  out[off + 2] = (v >>> 16) & 255;
  out[off + 3] = (v >>> 24) & 255;
}
