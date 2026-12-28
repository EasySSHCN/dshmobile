/**
 * 本机离线 TTS 的可观察状态模型（不依赖 Harmony Kit，可主机侧测试）。
 *
 * 设计目标（0.2.2 TTS 停止刷新修复）：
 * - 状态快照不可变：每次变化生成新 TtsStatus 对象并递增 version；
 * - 事件按 generation + 活动 requestId 校验：旧 engine 的迟到 onStart/onComplete/onStop/onError
 *   以及旧初始化结果都不能覆盖新状态；
 * - stop/shutdown 立即清除 speaking / speakingMessageId / busy，不依赖 engine 回调到达；
 * - 失败与完成同样清理说话态，避免“朗读中”残留。
 */

export const TTS_DEFAULT_LANGUAGE: string = 'zh-CN';
export const TTS_DEFAULT_PERSON: number = 13;

export interface TtsStatus {
  available: boolean;
  speaking: boolean;
  paused: boolean;
  progress: number;
  language: string;
  person: number;
  error: string;
  /** 状态版本：仅当可见状态字段变化时递增（用于快照/渲染键/调试）。 */
  version: number;
  /** 正在朗读的消息 localId；空串=当前无朗读消息（停止/完成/失败后立即清空）。 */
  speakingMessageId: string;
  /** 是否有 TTS 初始化或朗读请求在途（enabled 可观察；不用于文案）。 */
  busy: boolean;
}

export function initialTtsStatus(): TtsStatus {
  return {
    available: false,
    speaking: false,
    paused: false,
    progress: 0,
    language: TTS_DEFAULT_LANGUAGE,
    person: TTS_DEFAULT_PERSON,
    error: '',
    version: 0,
    speakingMessageId: '',
    busy: false
  };
}

/** 供 buildSnapshot 使用：始终生成独立的快照对象（不在页面间共享 VoiceService 内部对象）。 */
export function cloneTtsStatus(s: TtsStatus): TtsStatus {
  return {
    available: s.available,
    speaking: s.speaking,
    paused: s.paused,
    progress: s.progress,
    language: s.language,
    person: s.person,
    error: s.error,
    version: s.version,
    speakingMessageId: s.speakingMessageId,
    busy: s.busy
  };
}

/**
 * TTS 状态机（VoiceService 持有；对外只暴露不可变快照）。
 *
 * 状态迁移：
 * - beginInit → completeInit / failInit（generation 递增，旧 generation 回调全部忽略）
 * - startRequest（本地发起朗读）→ markStart / markComplete / markStopped / markError
 * - stopLocal（用户停止/取消/切新请求前）→ 立即清空说话态与 activeRequestId，之后迟到回调失效
 */
export class TtsStateStore {
  private available: boolean = false;
  private speaking: boolean = false;
  private paused: boolean = false;
  private progress: number = 0;
  private language: string = TTS_DEFAULT_LANGUAGE;
  private person: number = TTS_DEFAULT_PERSON;
  private error: string = '';
  private speakingMessageId: string = '';
  private busy: boolean = false;
  private version: number = 0;
  private generation: number = 0;
  private activeRequestId: string = '';
  private snap: TtsStatus = initialTtsStatus();

  snapshot(): TtsStatus {
    return this.snap;
  }

  currentGeneration(): number {
    return this.generation;
  }

  activeRequest(): string {
    return this.activeRequestId;
  }

  isGenerationCurrent(gen: number): boolean {
    return gen === this.generation;
  }

  isActiveRequest(gen: number, requestId: string): boolean {
    return gen === this.generation && this.activeRequestId.length > 0
      && this.activeRequestId === requestId;
  }

  /** 字段有变化才生成新快照并递增 version；无变化返回 false，避免无意义重绘。 */
  private commit(): boolean {
    const s: TtsStatus = this.snap;
    if (s.available === this.available && s.speaking === this.speaking && s.paused === this.paused
      && s.progress === this.progress && s.language === this.language && s.person === this.person
      && s.error === this.error && s.speakingMessageId === this.speakingMessageId
      && s.busy === this.busy) {
      return false;
    }
    this.version += 1;
    this.snap = {
      available: this.available,
      speaking: this.speaking,
      paused: this.paused,
      progress: this.progress,
      language: this.language,
      person: this.person,
      error: this.error,
      version: this.version,
      speakingMessageId: this.speakingMessageId,
      busy: this.busy
    };
    return true;
  }

  /**
   * 开始（或重建）引擎初始化：generation 递增使旧 engine/旧 init 的迟到回调失效；
   * 原朗读状态立即清空。
   */
  beginInit(language: string, person: number): number {
    this.generation += 1;
    this.activeRequestId = '';
    this.language = language;
    this.person = person;
    this.available = false;
    this.speaking = false;
    this.paused = false;
    this.progress = 0;
    this.error = '';
    this.speakingMessageId = '';
    this.busy = true;
    this.commit();
    return this.generation;
  }

  /** 仅当前 generation 的初始化完成才生效。 */
  completeInit(gen: number): boolean {
    if (gen !== this.generation) { return false; }
    this.available = true;
    this.busy = false;
    this.error = '';
    return this.commit();
  }

  /** 仅当前 generation 的初始化失败才生效。 */
  failInit(gen: number, error: string): boolean {
    if (gen !== this.generation) { return false; }
    this.activeRequestId = '';
    this.available = false;
    this.speaking = false;
    this.paused = false;
    this.progress = 0;
    this.speakingMessageId = '';
    this.busy = false;
    this.error = error;
    return this.commit();
  }

  /** 本地发起一次朗读：设置新的活动 requestId；旧 request 的迟到回调随即失效。 */
  startRequest(requestId: string, messageId: string): boolean {
    this.activeRequestId = requestId;
    this.speaking = true;
    this.paused = false;
    this.progress = 0.05;
    this.error = '';
    this.speakingMessageId = messageId;
    this.busy = true;
    return this.commit();
  }

  /** engine onStart：仅当前 generation 且 requestId 匹配时生效。 */
  markStart(gen: number, requestId: string): boolean {
    if (!this.isActiveRequest(gen, requestId)) { return false; }
    this.speaking = true;
    this.paused = false;
    this.progress = 0.05;
    this.error = '';
    this.busy = true;
    return this.commit();
  }

  /** engine onComplete：仅当前请求；清空 speaking/speakingMessageId。 */
  markComplete(gen: number, requestId: string): boolean {
    if (!this.isActiveRequest(gen, requestId)) { return false; }
    this.activeRequestId = '';
    this.speaking = false;
    this.paused = false;
    this.progress = 1;
    this.speakingMessageId = '';
    this.busy = false;
    return this.commit();
  }

  /** engine onStop（取消/被替换）：仅当前请求；清空 speaking/speakingMessageId。 */
  markStopped(gen: number, requestId: string): boolean {
    if (!this.isActiveRequest(gen, requestId)) { return false; }
    this.activeRequestId = '';
    this.speaking = false;
    this.paused = false;
    this.progress = 0;
    this.speakingMessageId = '';
    this.busy = false;
    return this.commit();
  }

  /** engine onError：仅当前请求；清空说话态并写入降级提示。 */
  markError(gen: number, requestId: string, error: string): boolean {
    if (!this.isActiveRequest(gen, requestId)) { return false; }
    this.activeRequestId = '';
    this.speaking = false;
    this.paused = false;
    this.progress = 0;
    this.speakingMessageId = '';
    this.busy = false;
    this.error = error;
    return this.commit();
  }

  /**
   * 本地停止（含未初始化/engine 已丢失的情况）：立即清空说话态与活动 requestId；
   * 随后的 engine onStop 因 requestId 不再匹配而不会重复/回写状态。
   */
  stopLocal(): boolean {
    this.activeRequestId = '';
    this.speaking = false;
    this.paused = false;
    this.progress = 0;
    this.speakingMessageId = '';
    this.busy = false;
    return this.commit();
  }

  /** 本地报错（未初始化/朗读调用失败）：清空说话态并记录错误。 */
  setError(error: string): boolean {
    this.activeRequestId = '';
    this.speaking = false;
    this.paused = false;
    this.progress = 0;
    this.speakingMessageId = '';
    this.busy = false;
    this.error = error;
    return this.commit();
  }

  /** 仅更新错误文案（暂停/恢复失败时保留当前说话态，与原行为一致）。 */
  setErrorOnly(error: string): boolean {
    this.error = error;
    return this.commit();
  }

  setPaused(gen: number, value: boolean): boolean {
    if (gen !== this.generation || !this.speaking) { return false; }
    this.paused = value;
    return this.commit();
  }

  /** probeTts 结果：仅当前 generation 生效；空列表/异常按不可用处理。 */
  setProbeResult(gen: number, available: boolean, error: string): boolean {
    if (gen !== this.generation) { return false; }
    this.available = available;
    if (available) {
      this.error = '';
    } else if (error.length > 0) {
      this.error = error;
    }
    return this.commit();
  }

  /** 关闭引擎：generation 递增，所有旧回调失效；保留既有 error 文案（与原行为一致）。 */
  shutdown(): boolean {
    this.generation += 1;
    this.activeRequestId = '';
    this.available = false;
    this.speaking = false;
    this.paused = false;
    this.progress = 0;
    this.speakingMessageId = '';
    this.busy = false;
    return this.commit();
  }
}
