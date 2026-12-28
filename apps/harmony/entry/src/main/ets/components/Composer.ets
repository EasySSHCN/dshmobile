/**
 * Composer：输入栏固定“文字 / 语音 / 图片”三入口。
 * 0.2.1 语音发送改版：语音入口由点击切换改为“按住说话”（onTouch Down/Move/Up/Cancel）；
 * 按下即由页面开始录音，上滑超过阈值进入“松开取消”态，松开后自动转写并自动发送（无编辑确认页/无二次点击）。
 * 2026-12-24：TextInput → TextArea 多行自适应（≥6 行高度后内部滚动）；32 KiB 发送上限；
 * 「回复」引用接入（appendQuote + 光标置末尾 + toast）；按会话草稿初始化/回调（设计记录 §2.4/§2.5/§2.3/§7）。
 */
import { promptAction } from '@kit.ArkUI';
import { TRev } from '../model/DesignTokens';
// 0.3.0 四语言全界面：统一文案入口（页面经 lang prop 传入当前解析语言）。
import { UiTexts, uiTexts } from '../model/UiTexts';
import {
  voiceButtonLabelForMode,
  tapVoiceAction,
  VOICE_MODE_TAP,
  VOICE_PHASE_IDLE,
  VOICE_PHASE_RECORDING,
  VOICE_PHASE_TRANSCRIBING
} from '../model/VoiceSendLogic';
// 2026-12-24 输入框纯逻辑：引用拼接 + 32KiB 发送上限 + 引用事件类型。
import { canSendText, appendQuote, QuoteEvent } from '../model/ComposerLogic';

@Component
export struct Composer {
  /** r11 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State text: string = '';
  /** 0.3.0 四语言全界面：当前解析语言（zh-Hans/zh-TW/en/ko；默认 zh-Hans）。 */
  @Prop lang: string = 'zh-Hans';
  @Prop usable: boolean = true;
  @Prop voicePhase: string = VOICE_PHASE_IDLE;
  @Prop voiceCancelArmed: boolean = false;
  /** 2026-12-24 语音发送方式：hold（按住说话，默认）/ tap（按一下说话）。 */
  @Prop @Watch('onVoiceModeChanged') voiceMode: string = 'hold';
  /** 2026-12-24 草稿记忆：进入/切换会话时的初始草稿与重载序号（draftSeq 变化才重载，避免覆盖正在输入）。 */
  @Prop initialDraft: string = '';
  @Prop @Watch('onDraftSeqChanged') draftSeq: number = 0;
  /**
   * 2026-12-24 回复引用（N1 加固）：单一 @Prop 事件对象（seq/text/truncated 原子更新），
   * @Watch 只读本对象，不依赖兄弟 @Prop 的同帧更新顺序；父页每次点击构造新对象并递增 seq。
   */
  @Prop @Watch('onQuoteEventChanged') quoteEvent: QuoteEvent = { seq: 0, text: '', truncated: false };
  onSendText: (text: string) => void = (text: string) => {};
  onPickImage: () => void = () => {};
  /** 输入变化回调（用于清空旧错误横幅；传入当前文本长度）。 */
  onTextChange: (length: number) => void = (length: number) => {};
  /** 2026-12-24 草稿记忆：输入文本变化（原始文本，含引用追加/草稿重载；页面去抖保存）。 */
  onDraftChange: (text: string) => void = (text: string) => {};
  /** 语音：按下（页面检查权限并开始录音）。 */
  onVoiceDown: () => void = () => {};
  /** 语音：按住移动（dy 为相对按下位置的 windowY 位移，向上为负）。 */
  onVoiceMove: (dy: number) => void = (dy: number) => {};
  /** 语音：松手（未取消 → 转写并自动发送；上滑取消 → 丢弃）。 */
  onVoiceUp: () => void = () => {};
  /** 语音：系统手势打断（TouchType.Cancel → 丢弃并提示已取消）。 */
  onVoiceCancel: () => void = () => {};

  private voiceTouchActive: boolean = false;
  private voiceDownY: number = 0;
  /** tap 模式：本次触摸是否刚开启录音（首次抬起只清标志，不停止）。 */
  private tapStartedThisTouch: boolean = false;
  /** tap 模式：本次触摸是否在录音中（抬起时调用 onVoiceUp 停止录音并进入转写）。 */
  private tapStopArmed: boolean = false;
  /** 多行输入控制器：引用/草稿重载后光标置末尾。 */
  private controller: TextAreaController = new TextAreaController();
  /** 已处理的引用事件序号（同一 seq 不重复追加）。 */
  private lastQuoteSeq: number = 0;

  aboutToAppear(): void {
    if (this.usable) {
      this.text = this.initialDraft;
    }
  }

  private tr(): UiTexts {
    return uiTexts(this.lang);
  }

  /** 超限提示：trim 后仍有内容且 UTF-8 字节 > 32 KiB（纯空白不算超限）。 */
  private tooLong(): boolean {
    return this.text.trim().length > 0 && !canSendText(this.text);
  }

  /** 语音发送方式变化：清触摸标志（进行中的录音/转写由页面统一取消并复位状态机）。 */
  onVoiceModeChanged(propName: string): void {
    this.voiceTouchActive = false;
    this.voiceDownY = 0;
    this.tapStartedThisTouch = false;
    this.tapStopArmed = false;
  }

  /**
   * tap 模式触摸态机：仅 Down/Up 产生动作，Move 忽略（不武装上滑取消）；
   * 第一次 tap Down 只开始，抬起不清停止；第二次 tap Down 武装、Up 才停止录音并进入转写。
   * Cancel 仅清标志，不中断录音（由 60s/第二次点击/切模式处理）。
   */
  private handleTapVoiceTouch(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      const action: string = tapVoiceAction(this.voicePhase);
      if (action === 'start') {
        this.tapStartedThisTouch = true;
        this.tapStopArmed = false;
        this.onVoiceDown();
      } else if (action === 'stop') {
        this.tapStartedThisTouch = false;
        this.tapStopArmed = true;
      } else {
        this.tapStartedThisTouch = false;
        this.tapStopArmed = false;
      }
      return;
    }
    if (event.type === TouchType.Up) {
      if (this.tapStartedThisTouch) {
        // 首次点击的抬起：只开始录音，不停止、不发送。
        this.tapStartedThisTouch = false;
        this.tapStopArmed = false;
        return;
      }
      if (this.tapStopArmed) {
        this.tapStopArmed = false;
        this.onVoiceUp();
      }
      return;
    }
    if (event.type === TouchType.Cancel) {
      this.tapStartedThisTouch = false;
      this.tapStopArmed = false;
    }
  }

  private handleVoiceTouch(event: TouchEvent): void {
    if (!this.usable) { return; }
    if (this.voiceMode === VOICE_MODE_TAP) {
      this.handleTapVoiceTouch(event);
      return;
    }
    if (event.type === TouchType.Down) {
      if (this.voicePhase !== VOICE_PHASE_IDLE) { return; }
      this.voiceTouchActive = true;
      if (event.touches.length > 0) { this.voiceDownY = event.touches[0].windowY; }
      this.onVoiceDown();
    } else if (event.type === TouchType.Move) {
      if (!this.voiceTouchActive) { return; }
      if (event.touches.length > 0) {
        const dy: number = event.touches[0].windowY - this.voiceDownY;
        this.onVoiceMove(dy);
      }
    } else if (event.type === TouchType.Up) {
      if (!this.voiceTouchActive) { return; }
      this.voiceTouchActive = false;
      this.onVoiceUp();
    } else if (event.type === TouchType.Cancel) {
      if (!this.voiceTouchActive) { return; }
      this.voiceTouchActive = false;
      this.onVoiceCancel();
    }
  }

  private voiceBgColor(): string {
    if (this.voicePhase === VOICE_PHASE_RECORDING) {
      return this.voiceCancelArmed ? this.c('dangerSoft') : this.c('danger');
    }
    if (this.voicePhase === VOICE_PHASE_TRANSCRIBING) { return this.c('primarySoft'); }
    return this.c('chip');
  }

  private voiceFontColor(): string {
    if (this.voicePhase === VOICE_PHASE_RECORDING) {
      return this.voiceCancelArmed ? this.c('danger') : this.c('onPrimary');
    }
    if (this.voicePhase === VOICE_PHASE_TRANSCRIBING) { return this.c('primary'); }
    return this.c('textPrimary');
  }

  /** 光标置末尾并请求输入框焦点（状态更新/布局后再置位，必要时延后一帧）。 */
  private moveCaretToEnd(): void {
    setTimeout(() => {
      try {
        this.controller.caretPosition(this.text.length);
        this.getUIContext().getFocusController().requestFocus('composerInput');
      } catch (e) {
        // 忽略：组件未挂载或当前不可聚焦
      }
    }, 0);
  }

  /** 草稿重载（页面按会话切换时递增 draftSeq；usable=false 只读不追加/不覆盖）。 */
  onDraftSeqChanged(propName: string): void {
    if (!this.usable) { return; }
    if (this.text === this.initialDraft) { return; }
    this.text = this.initialDraft;
    this.onTextChange(this.text.trim().length);
    this.onDraftChange(this.text);
    this.moveCaretToEnd();
  }

  /**
   * 收到新的引用事件（单一对象原子读取）：seq 递增才处理（防重复）；
   * 仅 usable 时追加（appendQuote 保留现有草稿原样）；不自动发送；
   * 按 截断 > 已追加 > 正常引用 的优先级给 toast。
   */
  onQuoteEventChanged(propName: string): void {
    const e: QuoteEvent = this.quoteEvent;
    if (e === null || e === undefined) { return; }
    if (e.seq <= this.lastQuoteSeq) { return; }
    this.lastQuoteSeq = e.seq;
    if (!this.usable) { return; }
    if (e.text.length === 0) { return; }
    const existing: string = this.text;
    const next: string = appendQuote(existing, e.text);
    this.text = next;
    this.onTextChange(next.trim().length);
    this.onDraftChange(next);
    this.moveCaretToEnd();
    let hint: string = this.tr().quoteDoneHint;
    if (e.truncated) {
      hint = this.tr().quoteTruncatedHint;
    } else if (existing.length > 0) {
      hint = this.tr().quoteAppendedHint;
    }
    promptAction.showToast({ message: hint });
  }

  build() {
    Column({ space: 6 }) {
      if (this.tooLong()) {
        Text(this.tr().composerTooLong)
          .fontSize(12)
          .fontColor(this.c('danger'))
          .width('100%')
      }
      Row({ space: 8 }) {
        // 多行自适应：不设 maxLength 小上限；高度随内容增长至约 6 行（6*22 + 上下 padding 16 = 148vp），
        // 达到 maxHeight 后由 TextArea 内部滚动查看（不设 maxLines，避免非内联模式下按行截断）。
        TextArea({ placeholder: this.tr().composerPlaceholder, text: this.text, controller: this.controller })
          .fontColor(this.c('textPrimary'))
          .placeholderColor(this.c('textTertiary'))
          .fontSize(15)
          .lineHeight(22)
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .constraintSize({ minHeight: 40, maxHeight: 148 })
          .layoutWeight(1)
          .enabled(this.usable)
          .id('composerInput')
          .onChange((value: string) => {
            this.text = value;
            this.onTextChange(value.trim().length);
            this.onDraftChange(value);
          })
        Button(voiceButtonLabelForMode(this.voicePhase, this.voiceCancelArmed, this.voiceMode, this.lang))
          .height(40)
          .fontSize(13)
          .backgroundColor(this.voiceBgColor())
          .fontColor(this.voiceFontColor())
          .enabled(this.usable)
          .accessibilityText(this.voiceMode === VOICE_MODE_TAP
            ? this.tr().voiceSendModeTap : this.tr().voiceBtnA11y)
          .onTouch((event: TouchEvent) => { this.handleVoiceTouch(event); })
        Button(this.tr().composerImage)
          .height(40)
          .fontSize(13)
          .backgroundColor(this.c('chip'))
          .fontColor(this.c('textPrimary'))
          .enabled(this.usable)
          .onClick(() => { this.onPickImage(); })
        Button(this.tr().composerSend).fontColor(this.c('onPrimary'))
          .height(40)
          .fontSize(13)
          .backgroundColor(this.c('primary'))
          .enabled(this.usable && this.text.trim().length > 0 && canSendText(this.text))
          .onClick(() => {
            if (!this.usable) { return; }
            if (this.text.trim().length === 0) { return; }
            if (!canSendText(this.text)) { return; }
            const t: string = this.text;
            this.text = '';
            this.onSendText(t);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor(this.c('surface'))
    .border({ width: { top: 1 }, color: this.c('bubbleBorder') })
  }
}
