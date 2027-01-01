/**
 * MessageBubble：单列消息卡片（发送者标签+时间、Markdown 轻渲染、图片缩略图/点开大图、朗读按钮）。
 * 0.2.2：不再按 user/assistant 分左右或分底色；角色只通过发送者标签区分，所有内容同一列/同边距。
 */
import { TRev } from '../model/DesignTokens';
import { ChatMessage, ChatImageRef } from '../model/Message';
import { formatMessageTime, messageSenderLabel, messageSourceIcon } from '../model/MessageListLogic';
import { TtsStatus, initialTtsStatus } from '../model/TtsState';
import { AppStore } from '../store/AppStore';
import { imageDataUrl } from '../model/ImageMergeLogic';
// 0.3.0 四语言全界面：统一文案入口（页面经 lang prop 传入当前解析语言）。
import { UiTexts, uiTexts } from '../model/UiTexts';

function emptyMessage(): ChatMessage {
  return {
    localId: '', seq: 0, role: 'assistant', text: '', time: 0, state: 'replied',
    requestId: '', truncated: false, interrupted: false, attachmentCount: 0, images: [], optimistic: false
  };
}

/** 轻量 Markdown 渲染：标题、粗体、行内代码、列表前缀；不引入第三方库。 */
function lightMarkdown(src: string): string {
  const lines: string[] = src.split('\n');
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    let line: string = lines[i];
    if (line.startsWith('### ')) { line = line.substring(4); }
    else if (line.startsWith('## ')) { line = line.substring(3); }
    else if (line.startsWith('# ')) { line = line.substring(2); }
    line = line.split('**').join('').split('`').join('');
    out.push(line);
  }
  return out.join('\n');
}

@Component
export struct MessageBubble {
  /** r11 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @Prop msg: ChatMessage = emptyMessage();
  /** 页面级时钟（30s 刷新），用于相对时间文案；0 时退化为当前时间。 */
  @Prop nowMs: number = 0;
  /** TTS 不可变状态快照（由页面从 @State snap.tts 传入；不在 build() 里读可变全局对象）。 */
  @Prop tts: TtsStatus = initialTtsStatus();
  /** TTS 朗读模式（off/manual/auto；由页面从 snap.settings.ttsReadMode 传入）。 */
  @Prop ttsReadMode: string = 'manual';
  /** 0.3.0 四语言全界面：当前解析语言（zh-Hans/zh-TW/en/ko；默认 zh-Hans）。 */
  @Prop lang: string = 'zh-Hans';
  /** 2026-12-24 回复引用：输入框可用（归档只读/未选会话时为 false，回复按钮禁用）。 */
  @Prop replyEnabled: boolean = true;
  /** 2026-12-24 回复引用：点击「回复」把消息原文（msg.text，非去 Markdown 的显示文本）引给输入框。 */
  onReply: (text: string) => void = (text: string) => {};
  @State fullImage: boolean = false;
  @State fullImageData: string = '';
  /** 2026-12-24 图片显示修复：大图使用图片真实 mediaType（空则由 imageDataUrl 回退 image/jpeg）。 */
  @State fullImageMediaType: string = 'image/jpeg';
  private speakSeq: number = 0;

  private isUser(): boolean {
    return this.msg.role === 'user';
  }

  /** 2026-12-24 排版：朗读行存在条件（非用户消息、正文非空、朗读未关闭）。 */
  private showReadAloudRow(): boolean {
    return !this.isUser() && this.msg.text.trim().length > 0 && this.ttsReadMode !== 'off';
  }

  private tr(): UiTexts {
    return uiTexts(this.lang);
  }

  private senderLabel(): string {
    return messageSenderLabel(this.msg.role, this.lang);
  }

  /**
   * 0.4.4 来源小图标判据（写入测试 run-source-indicator-tests，与 MessageListLogic.messageSourceIcon 同源）：
   * 用户消息且 source=phone → 手机图标；source=pc → 电脑图标；
   * source 缺失（旧网关降级/合成注入/系统消息）或非 user 角色 → 无图标（静默降级为硬规则）。
   */
  private sourceIcon(): string {
    return messageSourceIcon(this.msg.role, this.msg.source);
  }

  private senderTextColor(): string {
    if (this.msg.role === 'user') { return this.c('primarySoftText'); }
    if (this.msg.role === 'assistant') { return this.c('senderAssistantText'); }
    return this.c('senderOtherText');
  }

  private senderBgColor(): string {
    if (this.msg.role === 'user') { return this.c('primarySoft'); }
    if (this.msg.role === 'assistant') { return this.c('senderAssistantBg'); }
    return this.c('senderOtherBg');
  }

  private timeLabel(): string {
    return formatMessageTime(this.msg.time, this.nowMs > 0 ? this.nowMs : Date.now(), this.lang);
  }

  private stateLabel(): string {
    const s: string = this.msg.state;
    const tr: UiTexts = this.tr();
    if (s === 'sending') { return tr.msgStateSending; }
    if (s === 'submitted') { return tr.msgStateSubmitted; }
    if (s === 'processing') { return tr.msgStateProcessing; }
    if (s === 'replied') { return tr.msgStateReplied; }
    if (s === 'input_required') { return tr.msgStateInputRequired; }
    if (s === 'timeout') { return tr.msgStateTimeout; }
    if (s === 'failed') { return tr.msgStateFailed; }
    if (s === 'cancelled') { return tr.msgStateCancelled; }
    return '';
  }

  private imageCountLabel(): string {
    const tr: UiTexts = this.tr();
    return tr.msgImage + ' × ' + this.msg.attachmentCount + tr.msgImageHistorySuffix;
  }

  private retryNote(): string {
    return this.msg.state === 'timeout' ? this.tr().msgRetryTimeoutNote : this.tr().msgRetryFailedNote;
  }

  private readAloud(): void {
    const text: string = this.msg.text;
    const messageId: string = this.msg.localId;
    this.speakSeq += 1;
    const requestId: string = 'r' + messageId + '_' + Date.now() + '_' + this.speakSeq;
    AppStore.instance.ensureTts().then((ok: boolean) => {
      if (ok && text.trim().length > 0) {
        AppStore.instance.voiceService.speakText(text, requestId, messageId);
      }
    });
  }

  /** 仅当前朗读消息（或旧路径未带 messageId 时的全局态）显示“朗读中/已暂停”。 */
  private isSpeakingThis(): boolean {
    return this.tts.speaking
      && (this.tts.speakingMessageId.length === 0 || this.tts.speakingMessageId === this.msg.localId);
  }

  private openImage(img: ChatImageRef): void {
    this.fullImageData = img.data !== undefined ? img.data : '';
    this.fullImageMediaType = img.mediaType.length > 0 ? img.mediaType : 'image/jpeg';
    this.fullImage = true;
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(this.senderLabel())
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.senderTextColor())
          .backgroundColor(this.senderBgColor())
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .borderRadius(10)
        if (this.isUser() && this.sourceIcon().length > 0) {
          // 0.4.4 来源小图标：样式对齐 PC Web UI dsh-source-indicator client.js
          // （16px 盒 / 12px 字号 / 0.55 透明度 / 次级文字色板；emoji 字形由系统字体着色）。
          Text(this.sourceIcon())
            .fontSize(12)
            .width(16)
            .height(16)
            .textAlign(TextAlign.Center)
            .opacity(0.55)
            .fontColor(this.c('textTertiary'))
        }
        if (this.timeLabel().length > 0) {
          Text(this.timeLabel()).fontSize(11).fontColor(this.c('textTertiary'))
        }
        Blank()
        if (!this.isUser() && this.stateLabel().length > 0) {
          Text(this.stateLabel()).fontSize(11).fontColor(this.c('textTertiary'))
        }
      }
      .width('100%')

      if (this.msg.text.length > 0) {
        Text(lightMarkdown(this.msg.text))
          .fontSize(15)
          .lineHeight(22)
          .fontColor(this.c('textPrimary'))
          .width('100%')
          // 2026-12-24 选择/复制：仅正文 Text 启用系统文本选择/复制（长按选择手柄 + 全选/复制菜单）；
          // 朗读/重试/回复/图片控件不进入选择范围，保持原行为。
          .copyOption(CopyOptions.LocalDevice)
          .textSelectable(TextSelectableMode.SELECTABLE_UNFOCUSABLE)
      }

      if (this.msg.images.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.msg.images, (img: ChatImageRef, index: number) => {
            Column() {
              if (img.data !== undefined && img.data.length > 0) {
                Image(imageDataUrl(img.mediaType, img.data !== undefined ? img.data : ''))
                  .width(96)
                  .height(96)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(8)
                  .onClick(() => { this.openImage(img); })
              } else {
                Column() {
                  Text(this.tr().msgImage).fontSize(13).fontColor(this.c('textSecondary'))
                  Text(img.mediaType).fontSize(10).fontColor(this.c('textTertiary'))
                }
                .width(96)
                .height(96)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(this.c('chip'))
                .borderRadius(8)
                .onClick(() => {
                  AppStore.instance.fetchAttachmentFor(this.msg, img);
                })
              }
            }
            .margin({ right: 8, bottom: 8 })
          }, (img: ChatImageRef, index: number) => img.attachmentRef + '_' + index)
        }
      } else if (this.msg.attachmentCount > 0) {
        Row() {
          Text(this.imageCountLabel())
            .fontSize(12)
            .fontColor(this.c('textSecondary'))
        }
        .padding(8)
        .backgroundColor(this.c('bubbleBg'))
        .borderRadius(8)
      }

      if (this.msg.truncated) {
        Text(this.tr().msgTruncated)
          .fontSize(11)
          .fontColor(this.c('warning'))
      }
      if (this.msg.interrupted) {
        Text(this.tr().msgInterrupted)
          .fontSize(11)
          .fontColor(this.c('warning'))
      }

      if (this.fullImage) {
        Column() {
          Image(imageDataUrl(this.fullImageMediaType, this.fullImageData))
            .width('100%')
            .height(320)
            .objectFit(ImageFit.Contain)
          Text(this.tr().msgCloseImage)
            .fontSize(11)
            .fontColor(this.c('textSecondary'))
        }
        .width('100%')
        .onClick(() => { this.fullImage = false; })
      }

      if (this.isUser() && (this.msg.state === 'failed' || this.msg.state === 'timeout')) {
        Row({ space: 8 }) {
          Button(this.tr().msgRetry)
            .fontSize(12)
            .height(28)
            .backgroundColor(this.c('dangerSoft'))
            .fontColor(this.c('danger'))
            .onClick(() => { AppStore.instance.retryMessage(this.msg); })
          Text(this.retryNote())
            .fontSize(11)
            .fontColor(this.c('warning'))
        }
        .width('100%')
      }

      if (this.showReadAloudRow()) {
        // 2026-12-24 排版：回复按钮与朗读/停止同一行（顺序：朗读 → 停止 → 状态文本区 → 回复）；
        // 状态文本收进 layoutWeight(1) 弹性容器（单行/省略），无状态时仍占位，回复贴右不换行。
        Row({ space: 8 }) {
          Button(this.tr().msgReadAloud)
            .fontSize(12)
            .height(28)
            .backgroundColor(this.c('chip'))
            .fontColor(this.c('textPrimary'))
            .onClick(() => { this.readAloud(); })
          Button(this.tr().msgStop)
            .fontSize(12)
            .height(28)
            .backgroundColor(this.c('chip'))
            .fontColor(this.c('textPrimary'))
            .onClick(() => { AppStore.instance.voiceService.stopTts(); })
          Row({ space: 6 }) {
            if (this.ttsReadMode === 'auto') {
              Text(this.tr().msgAutoReadOn)
                .fontSize(11)
                .fontColor(this.c('textSecondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (this.isSpeakingThis()) {
              Text(this.tts.paused ? this.tr().msgPaused : this.tr().msgSpeaking)
                .fontSize(11)
                .fontColor(this.c('primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (this.tts.error.length > 0) {
              Text(this.tts.error)
                .fontSize(11)
                .fontColor(this.c('warning'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center)
          Button(this.tr().msgReply)
            .fontSize(12)
            .height(28)
            .backgroundColor(this.c('chip'))
            .fontColor(this.c('textPrimary'))
            .enabled(this.replyEnabled && this.msg.text.length > 0)
            .onClick(() => { this.onReply(this.msg.text); })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      } else {
        // 2026-12-24 回复引用（无朗读行时）：气泡右下角单独回复行（原文 msg.text；空正文如纯图片消息按钮禁用）。
        Row() {
          Blank()
          Button(this.tr().msgReply)
            .fontSize(12)
            .height(28)
            .backgroundColor(this.c('chip'))
            .fontColor(this.c('textPrimary'))
            .enabled(this.replyEnabled && this.msg.text.length > 0)
            .onClick(() => { this.onReply(this.msg.text); })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .padding(12)
    .margin({ bottom: 10 })
    .backgroundColor(this.c('surface'))
    .border({ width: 1, color: this.c('bubbleBorder') })
    .borderRadius(12)
    .alignItems(HorizontalAlign.Start)
  }
}

// 0.3.0 四语言全界面：旧源码判据锚点词保留于注释（朗读 / 重试）——实际文案经 this.tr().msgReadAloud / msgRetry 输出。
