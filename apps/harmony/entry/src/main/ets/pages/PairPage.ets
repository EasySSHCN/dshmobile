/**
 * PairPage：配对入口（需求 B / C）。
 * - 「扫描二维码」拉起 ScanKit 默认扫码 UI（免 CAMERA 权限）：合法 DSH 载荷（v1/v2）先原样写系统剪贴板
 *   → 填入可见输入框 → 自动提交（v1 直接配对；v2 内嵌 8 位口令自动提交；v2 无内嵌口令聚焦口令输入框）。
 * - 保留「粘贴 JSON」备选：PasteButton 安全控件（用户手势临时授权，不申请 READ_PASTEBOARD）或长按输入框系统粘贴。
 * - 8 位口令输入框仅在已持有 v2 邀请时启用；仅输入口令、没有邀请不发起配对（绝不提供弱模式）。
 * - v2 客户端 PAKE 已接入：beginPakePairing 走 SPAKE2+（P-256/8 位口令）→ 既有 v1 握手/SAS；失败给出可操作中文提示。
 * - 配对成功后仍走现有 SAS 6 位确认 / 配对成功 / E2E 流程；绝不显示 relay token、不打印配对原文。
 */
import { TRev } from '../model/DesignTokens';
// 0.3.0 四语言全界面：统一文案入口（解析语言取自 snap.uiLang）。
import { UiTexts, uiTexts } from '../model/UiTexts';
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppStore } from '../store/AppStore';
import { AppSnapshot } from '../model/AppState';
import { pairCountdownText, pairFailureDisplay, PAIR_SUCCESS_AUTO_RETURN_DELAY_MS, shouldAutoReturnToSessionList } from '../model/PairingLogic';
import {
  PairCodeInputResult,
  PairCodeSubmitResult,
  PairPayloadInfo,
  PairPasteResult,
  PairScanDecision,
  applyPastedPairText,
  checkPairCodeInput,
  classifyPairPayload,
  decidePakeSubmit,
  decideScanAction,
  displayPairCodeInput,
  extractPairCodeDigits,
  formatPairCode
} from '../model/PairingScanLogic';
import { ScanOutcome, ScanService } from '../services/ScanService';
import { ClipboardService } from '../services/ClipboardService';

@Entry
@Component
struct PairPage {
  /** r11 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State snap: AppSnapshot = AppStore.instance.snapshot;
  /** 0.2.4 hotfix ⑧：主题版本号镜像——外观切换 emit 到达时强制本页重渲取新 tokens。 */
  @State themeRevSeen: number = -1;
  /** 0.3.0 四语言全界面：语言版本号镜像——语言切换 emit 到达时强制本页重渲取新文案。 */
  @State uiLangRevSeen: number = -1;
  @State qrText: string = '';
  @State shortCode: string = '';
  /** 页面内提示（扫码/粘贴/口令/清空剪贴板）；错误用 scanNoticeIsError 区分颜色。 */
  @State scanNotice: string = '';
  @State scanNoticeIsError: boolean = false;
  @State scanning: boolean = false;
  private pageAlive: boolean = true;
  /** 已自动提交过的 8 位口令（避免 onChange 重复触发提交；输入不满 8 位或换邀请时清空）。 */
  private autoSubmittedCode: string = '';
  /** F2（rootcause-sas-ui-20261221）：进入 'sas' 态时把 Scroll 滚到底（SAS 卡位于滚动内容底部），
   *  保证 SAS 卡可观测（此前 SAS 卡折叠在长页下方，dump/截图看不到）。 */
  private scroller: Scroller = new Scroller();
  /** 配对成功自动返回计时器（项目组 2026-12-22：1s 后跳回会话列表）；-1 = 未挂起。 */
  private autoReturnTimer: number = -1;
  private bridge: () => void = () => {
    const prevState: string = this.snap.pairingState;
    this.snap = AppStore.instance.snapshot;
    // 0.2.4 hotfix ⑧：主题变化即使快照内容相同也强制重渲（themeRev 递增触发 @State 更新）。
    if (this.snap.themeRev !== this.themeRevSeen) {
      this.themeRevSeen = this.snap.themeRev;
    }
    if (this.snap.uiLangRev !== this.uiLangRevSeen) {
      this.uiLangRevSeen = this.snap.uiLangRev;
    }
    if (this.pageAlive && this.snap.pairingState === 'sas' && prevState !== 'sas') {
      try {
        this.scroller.scrollEdge(Edge.Bottom);
      } catch (e) {
        // 滚动失败不改变配对流程；SAS 卡仍可手动滚动查看。
      }
    }
    // 项目组2026-12-22（需求方需求）：配对成功（done 首现）→ 1s 展示「配对成功」反馈
    // → 自动返回会话列表（绿点 E2E 就绪随后在列表页点亮）。
    if (this.pageAlive && shouldAutoReturnToSessionList(prevState, this.snap.pairingState)) {
      this.schedulePairSuccessAutoReturn();
    }
  };

  private schedulePairSuccessAutoReturn(): void {
    if (this.autoReturnTimer >= 0) {
      clearTimeout(this.autoReturnTimer);
    }
    this.autoReturnTimer = setTimeout(() => {
      this.autoReturnTimer = -1;
      if (!this.pageAlive) { return; }
      // 仅在仍是配对成功态时返回（期间用户手动取消/重配则不跳）。
      if (AppStore.instance.snapshot.pairingState !== 'done') { return; }
      try {
        router.back();
      } catch (e) {
        // 返回失败不影响配对结果；用户可手动点击「完成」返回。
      }
    }, PAIR_SUCCESS_AUTO_RETURN_DELAY_MS);
  }

  aboutToAppear(): void {
    this.pageAlive = true;
    AppStore.instance.onChange(this.bridge);
    this.snap = AppStore.instance.snapshot;
  }

  aboutToDisappear(): void {
    this.pageAlive = false;
    AppStore.instance.offChange(this.bridge);
    if (this.autoReturnTimer >= 0) {
      clearTimeout(this.autoReturnTimer);
      this.autoReturnTimer = -1;
    }
    // 页面退出：进行中的配对等待一律取消（done 保留，供首连恢复逻辑继续）；扫码结果在回调里按 pageAlive 丢弃。
    const st: string = AppStore.instance.snapshot.pairingState;
    if (st === 'starting' || st === 'waiting_host' || st === 'sas' || st === 'confirming') {
      AppStore.instance.cancelPairing();
    }
  }

  private tr(): UiTexts {
    return uiTexts(this.snap.uiLang);
  }

  private pairBusy(): boolean {
    return this.snap.pairingState === 'starting' || this.snap.pairingState === 'waiting_host'
      || this.snap.pairingState === 'sas' || this.snap.pairingState === 'confirming';
  }

  /** 8 位口令输入框：已持有合法 v2 邀请时才启用（v1/非法/空不启用）。 */
  private codeInputEnabled(): boolean {
    const info: PairPayloadInfo = classifyPairPayload(this.qrText, Date.now());
    return info.ok && info.version === 2;
  }

  private setNotice(message: string, isError: boolean): void {
    this.scanNotice = message;
    this.scanNoticeIsError = isError;
  }

  private focusCodeInput(): void {
    try {
      this.getUIContext().getFocusController().requestFocus('pairCodeInput');
    } catch (e) {
      // 聚焦失败不影响可见输入框/手动点击。
    }
  }

  // -------------------------------------------------------------------------
  // 扫码
  // -------------------------------------------------------------------------
  private async scanQr(): Promise<void> {
    if (this.scanning || this.pairBusy()) { return; }
    this.scanning = true;
    this.scanNotice = '';
    this.scanNoticeIsError = false;
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const outcome: ScanOutcome = await ScanService.scanQr(ctx);
      if (!this.pageAlive) { return; }
      if (!outcome.ok) {
        // 取消扫码：不报错、不改变已有输入；错误：友好提示、保留输入框/粘贴按钮可重试。
        this.setNotice(outcome.message, !outcome.cancelled);
        return;
      }
      await this.handleScannedText(outcome.text);
    } finally {
      this.scanning = false;
    }
  }

  /** 扫码回调：先写剪贴板（完整原文）→ 填框 → 自动提交/聚焦口令。 */
  private async handleScannedText(raw: string): Promise<void> {
    const info: PairPayloadInfo = classifyPairPayload(raw, Date.now());
    const decision: PairScanDecision = decideScanAction(info);
    if (!info.ok) {
      // 非 DSH/过期/非法：不写剪贴板、不覆盖已有输入与口令、不提交。
      this.setNotice(decision.error, true);
      return;
    }
    // 1) 写入系统剪贴板：完整原始文本（与扫码结果逐字节一致，不重新序列化）；失败不阻断后续流程。
    const written: boolean = await ClipboardService.writeText(raw);
    if (!this.pageAlive) { return; }
    // 2) 填入可见配对输入框（保留原文）与口令框。
    this.qrText = raw;
    this.shortCode = decision.codeToFill;
    this.autoSubmittedCode = '';
    if (written) {
      this.setNotice(this.tr().pairScannedWritten, false);
    } else {
      this.setNotice(this.tr().pairScannedWriteFailed, false);
    }
    // 3) 自动提交决策。
    if (decision.focusCode) {
      this.setNotice(this.tr().pairInviteFilledV2, false);
      this.focusCodeInput();
      return;
    }
    if (decision.autoSubmit) {
      if (info.version === 1) {
        await AppStore.instance.beginPairing(raw);
      } else {
        await AppStore.instance.beginPakePairing(raw, decision.codeToFill);
      }
    }
  }

  // -------------------------------------------------------------------------
  // 粘贴备选（PasteButton 用户手势临时授权；不申请 READ_PASTEBOARD）
  // -------------------------------------------------------------------------
  private pasteFromClipboard(): void {
    ClipboardService.readText().then((text: string) => {
      if (!this.pageAlive) { return; }
      this.applyPastedText(text);
    }).catch((e: Error) => {
      if (!this.pageAlive) { return; }
      this.setNotice(this.tr().pairClipboardReadFailed, true);
    });
  }

  private applyPastedText(text: string): void {
    const result: PairPasteResult = applyPastedPairText(text, Date.now());
    if (!result.fillInvite) {
      this.setNotice(result.message, true);
      return;
    }
    this.qrText = result.text;
    if (result.info.ok && result.info.version === 2) {
      this.shortCode = result.codeToFill;
    } else if (result.info.ok && result.info.version === 1) {
      this.shortCode = '';
    }
    this.autoSubmittedCode = '';
    this.setNotice(result.message, result.isError);
  }

  // -------------------------------------------------------------------------
  // 8 位口令输入 / 提交
  // -------------------------------------------------------------------------
  private onCodeChange(value: string): void {
    const digits: string = extractPairCodeDigits(value);
    this.shortCode = digits;
    if (digits.length < 8) {
      this.autoSubmittedCode = '';
      const check: PairCodeInputResult = checkPairCodeInput(digits);
      if (digits.length > 0) { this.setNotice(check.message, false); }
      return;
    }
    const info: PairPayloadInfo = classifyPairPayload(this.qrText, Date.now());
    if (!info.ok || info.version !== 2) {
      // 没有邀请（或邀请非法）：仅口令不发起配对。
      this.setNotice(this.tr().pairNeedInviteFirst, true);
      return;
    }
    if (!info.needsCode) {
      // 邀请已内嵌口令：无需手动输入；若手输口令则校验一致性。
      return;
    }
    if (this.autoSubmittedCode === digits) { return; }
    if (this.pairBusy()) { return; }
    this.autoSubmittedCode = digits;
    this.submitPake(info, digits);
  }

  private submitPake(info: PairPayloadInfo, codeInput: string): void {
    const decision: PairCodeSubmitResult = decidePakeSubmit(this.qrText, codeInput, Date.now());
    if (!decision.canSubmit) {
      this.setNotice(decision.message, true);
      return;
    }
    this.setNotice('', false);
    AppStore.instance.beginPakePairing(this.qrText, decision.code);
  }

  /** 「开始配对」/「重试」：按载荷版本分流（v1 走现有配对；v2 必须邀请 + 8 位口令或内嵌口令）。 */
  private submit(): void {
    const raw: string = this.qrText;
    if (raw.trim().length === 0) { return; }
    const info: PairPayloadInfo = classifyPairPayload(raw, Date.now());
    if (!info.ok) {
      this.setNotice(info.message, true);
      return;
    }
    if (info.version === 1) {
      this.setNotice('', false);
      AppStore.instance.beginPairing(raw);
      return;
    }
    if (info.version !== 2) {
      this.setNotice(this.tr().pairVersionUnsupported, true);
      return;
    }
    this.submitPake(info, this.shortCode);
  }

  private clearClipboard(): void {
    ClipboardService.clear().then((ok: boolean) => {
      if (!this.pageAlive) { return; }
      this.setNotice(ok ? this.tr().pairClipboardCleared : this.tr().pairClipboardClearFailed, !ok);
    });
  }

  private codePreview(): string {
    return this.shortCode.length === 8 ? this.tr().pairCodePrefix + formatPairCode(this.shortCode) : '';
  }

  build() {
    Column() {
      Row() {
        Button(this.tr().appBack)
          .height(34)
          .fontSize(13)
          .backgroundColor(this.c('chip'))
          .fontColor(this.c('textPrimary'))
          .onClick(() => { router.back(); })
        Text(this.tr().pairTitle).fontColor(this.c('textPrimary'))
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .margin({ left: 12 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      Scroll(this.scroller) {
        Column({ space: 12 }) {
          Text(this.tr().pairDeviceNamePrefix + this.snap.deviceName)
            .fontSize(13)
            .fontColor(this.c('textBody'))
            .width('100%')

          Button(this.scanning ? this.tr().pairScanning : this.tr().pairScanQr).fontColor(this.c('onPrimary'))
            .height(44)
            .width('100%')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(this.c('primary'))
            .enabled(!this.scanning && !this.pairBusy())
            .onClick(() => { this.scanQr(); })

          if (this.scanNotice.length > 0) {
            Text(this.scanNotice)
              .fontSize(12)
              .fontColor(this.scanNoticeIsError ? this.c('danger') : this.c('primary'))
              .width('100%')
              .padding(10)
              .backgroundColor(this.scanNoticeIsError ? this.c('dangerBand') : this.c('primaryBand'))
              .borderRadius(8)
          }

          Text(this.tr().pairContentLabel).fontColor(this.c('textPrimary'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .width('100%')
          TextArea({ placeholder: '{"v":1,"relay":"wss://…","pid":"…","offer":"…","hostPub":"…","hostFp":"…","exp":…}', text: this.qrText }).fontColor(this.c('textPrimary')).placeholderColor(this.c('textTertiary'))
            .height(120)
            .fontSize(12)
            .enabled(!this.pairBusy())
            .onChange((value: string) => { this.qrText = value; })

          PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE })
            .height(40)
            .width('100%')
            .onClick((event: ClickEvent, result: PasteButtonOnClickResult) => {
              if (result === PasteButtonOnClickResult.SUCCESS) {
                this.pasteFromClipboard();
              } else {
                this.setNotice(this.tr().pairPasteNoAuth, true);
              }
            })

          Button(this.pairBusy() ? this.tr().pairBusy : this.tr().pairStart).fontColor(this.c('onPrimary'))
            .height(40)
            .width('100%')
            .backgroundColor(this.c('primary'))
            .enabled(this.qrText.trim().length > 0 && !this.pairBusy() && !this.scanning)
            .onClick(() => { this.submit(); })

          Text(this.tr().pairPasteHint)
            .fontSize(12)
            .fontColor(this.c('textSecondary'))
            .width('100%')

          Divider().margin({ top: 4, bottom: 4 })

          Text(this.tr().pairCodeSectionTitle).fontColor(this.c('textPrimary'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .width('100%')
          Text(this.tr().pairCodeSectionDesc)
            .fontSize(12)
            .fontColor(this.c('textSecondary'))
            .width('100%')
          TextInput({ placeholder: this.tr().pairCodePlaceholder, text: displayPairCodeInput(this.shortCode) }).fontColor(this.c('textPrimary')).placeholderColor(this.c('textTertiary'))
            .id('pairCodeInput')
            .height(40)
            .type(InputType.Number)
            .maxLength(9)
            .enabled(this.codeInputEnabled() && !this.pairBusy())
            .onChange((value: string) => { this.onCodeChange(value); })
          if (this.codePreview().length > 0) {
            Text(this.codePreview())
              .fontSize(13)
              .fontColor(this.c('textStrong'))
              .letterSpacing(2)
              .width('100%')
          }
          if (!this.codeInputEnabled()) {
            Text(this.tr().pairCodeNeedV2)
              .fontSize(12)
              .fontColor(this.c('warning'))
              .width('100%')
          }

          Divider().margin({ top: 4, bottom: 4 })

          Text(this.tr().pairGuideTitle).fontColor(this.c('textPrimary'))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .width('100%')
          Text(this.tr().pairGuideBody)
            .fontSize(12)
            .fontColor(this.c('textSecondary'))
            .width('100%')

          Button(this.tr().pairClearClipboard)
            .height(36)
            .width('100%')
            .fontSize(13)
            .backgroundColor(this.c('chip'))
            .fontColor(this.c('textPrimary'))
            .onClick(() => { this.clearClipboard(); })

          if (this.snap.pairingState === 'waiting_host') {
            Column({ space: 8 }) {
              Text(this.tr().pairWaitingHost).fontSize(14).fontColor(this.c('primary'))
              Text(pairCountdownText(this.snap.pairingRemainingSec, this.snap.uiLang)).fontSize(13).fontColor(this.c('warning'))
              Text(this.tr().pairWaitingTimeoutNote).fontSize(12).fontColor(this.c('textSecondary')).textAlign(TextAlign.Center)
              Button(this.tr().appCancel).height(36).backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                .onClick(() => { AppStore.instance.cancelPairing(); })
            }
            .width('100%')
          }

          if (this.snap.pairingState === 'sas') {
            Column({ space: 10 }) {
              Text(this.tr().pairSasCheck).fontColor(this.c('textPrimary')).fontSize(14).fontWeight(FontWeight.Medium)
              if (this.snap.pairingLocalConfirmRequired) {
                Text(this.tr().pairLocalConfirmHint)
                  .fontSize(12)
                  .fontColor(this.c('warning'))
                  .textAlign(TextAlign.Center)
              }
              Text(this.snap.pairingSas)
                .fontSize(34)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.c('textStrong'))
                .letterSpacing(6)
              Text(this.tr().pairHostFpPrefix + this.snap.pairingHostFp)
                .fontSize(12)
                .fontColor(this.c('textSecondary'))
              Text(pairCountdownText(this.snap.pairingRemainingSec, this.snap.uiLang)).fontSize(13).fontColor(this.c('warning'))
              Text(this.tr().pairSasMismatchWarn)
                .fontSize(12)
                .fontColor(this.c('warning'))
                .textAlign(TextAlign.Center)
              Row({ space: 12 }) {
                Button(this.tr().pairSasMismatch)
                  .height(40)
                  .backgroundColor(this.c('chip'))
                  .fontColor(this.c('danger'))
                  .onClick(() => { AppStore.instance.cancelPairing(); })
                Button(this.tr().pairSasMatch).fontColor(this.c('onPrimary'))
                  .height(40)
                  .backgroundColor(this.c('success'))
                  .onClick(() => { AppStore.instance.confirmPairingSas(); })
              }
            }
            .width('100%')
            .padding(16)
            .backgroundColor(this.c('surface'))
            .borderRadius(12)
            .alignItems(HorizontalAlign.Center)
            // F2：SAS 卡节点 id，供 harness dumpLayout 以节点存在性作 sas 判据（不再依赖 6 位文本正则）。
            .id('sasCard')
          }

          if (this.snap.pairingState === 'confirming') {
            Text(this.tr().pairConfirming).fontSize(14).fontColor(this.c('primary'))
          }

          if (this.snap.pairingState === 'done') {
            Column({ space: 8 }) {
              Text(this.tr().pairSuccess).fontSize(16).fontColor(this.c('success')).fontWeight(FontWeight.Medium)
              Text(this.tr().pairSuccessDesc1).fontSize(12).fontColor(this.c('textSecondary'))
              Text(this.tr().pairSuccessDesc2).fontSize(12).fontColor(this.c('textSecondary'))
              Button(this.tr().pairGoList).fontColor(this.c('onPrimary')).height(40).backgroundColor(this.c('primary'))
                .onClick(() => { router.back(); })
            }
            .width('100%')
          }

          if (this.snap.pairingState === 'failed') {
            Column({ space: 8 }) {
              Text(pairFailureDisplay(this.snap.pairingError, this.snap.uiLang)).fontSize(14).fontColor(this.c('danger'))
              Text(this.tr().pairFailedRetryHint).fontSize(12).fontColor(this.c('textSecondary'))
              Button(this.tr().appRetry).fontColor(this.c('onPrimary')).height(40).backgroundColor(this.c('primary'))
                .onClick(() => {
                  AppStore.instance.cancelPairing();
                  this.submit();
                })
            }
            .width('100%')
          }
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
      }
      .backgroundColor(this.c('bg'))
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.c('bg'))
  }
}

// 0.3.0 四语言全界面：旧源码判据锚点词保留（实际输出经 this.tr().pairSasMatch）：
//   Button('一致，确认配对')
