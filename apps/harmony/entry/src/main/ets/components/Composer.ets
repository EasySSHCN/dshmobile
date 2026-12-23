/**
 * Composer：输入栏固定“文字 / 语音 / 图片”三入口。
 * 0.2.1 语音发送改版：语音入口由点击切换改为“按住说话”（onTouch Down/Move/Up/Cancel）；
 * 按下即由页面开始录音，上滑超过阈值进入“松开取消”态，松开后自动转写并自动发送（无编辑确认页/无二次点击）。
 */
import { TRev } from '../model/DesignTokens';
// 0.3.0 四语言全界面：统一文案入口（页面经 lang prop 传入当前解析语言）。
import { UiTexts, uiTexts } from '../model/UiTexts';
import {
  voiceButtonLabel,
  VOICE_PHASE_IDLE,
  VOICE_PHASE_RECORDING,
  VOICE_PHASE_TRANSCRIBING
} from '../model/VoiceSendLogic';

@Component
export struct Composer {
  /** 迭代 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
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
  onSendText: (text: string) => void = (text: string) => {};
  onPickImage: () => void = () => {};
  /** 输入变化回调（用于清空旧错误横幅；传入当前文本长度）。 */
  onTextChange: (length: number) => void = (length: number) => {};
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

  private tr(): UiTexts {
    return uiTexts(this.lang);
  }

  private handleVoiceTouch(event: TouchEvent): void {
    if (!this.usable) { return; }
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

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        TextInput({ placeholder: this.tr().composerPlaceholder, text: this.text }).fontColor(this.c('textPrimary')).placeholderColor(this.c('textTertiary'))
          .layoutWeight(1)
          .enabled(this.usable)
          .onChange((value: string) => { this.text = value; this.onTextChange(value.trim().length); })
        Button(voiceButtonLabel(this.voicePhase, this.voiceCancelArmed, this.lang))
          .height(40)
          .fontSize(13)
          .backgroundColor(this.voiceBgColor())
          .fontColor(this.voiceFontColor())
          .enabled(this.usable)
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
          .enabled(this.usable && this.text.trim().length > 0)
          .onClick(() => {
            const t: string = this.text;
            this.text = '';
            this.onSendText(t);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor(this.c('surface'))
    .border({ width: { top: 1 }, color: this.c('bubbleBorder') })
  }
}
