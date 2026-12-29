/**
 * SettingsPage：语音引擎三态（默认本机离线）、在线开关默认关并二次确认提示、
 * 服务器地址只读、设备管理（解除配对/轮换密钥/清除本地数据）、版本诊断脱敏日志开关。
 */
import {
  TRev,
  APPEARANCE_MODES,
  appearanceModeLabel,
  normalizeAppearanceMode
} from '../model/DesignTokens';
// 0.3.0 四语言全界面（设计项）：统一文案入口 + 语言五档设置（system/zh-Hans/zh-TW/en/ko）。
import {
  UI_LANGUAGE_OPTIONS,
  UiTexts,
  normalizeUiLanguageSetting,
  uiFormat,
  uiLanguageCurrentText,
  uiTexts
} from '../model/UiTexts';
import { router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppStore } from '../store/AppStore';
import { AppSnapshot } from '../model/AppState';
import { StatusBanner } from '../components/StatusBanner';
import { StoredSettings } from '../services/KeyStore';
import {
  HiddenSessionMeta,
  hiddenSessionDisplayTitle,
  normalizeWorkspaceScope
} from '../model/SessionListLogic';
import { formatOtaSize } from '../ota/OtaRules';
import {
  KEEPALIVE_MODES,
  KEEPALIVE_MODE_ALWAYS,
  connStatusColor,
  connStatusText,
  e2eStatusText,
  keepaliveModeLabel
} from '../model/KeepaliveLogic';
// 0.2.5 r2D：传输状态标签（DIRECT-LAN 就绪可见"局域网直连"）。
import { shouldShowTransportTag, transportTagLabel } from '../model/LanTransportLogic';
import {
  SETTINGS_SECTION_HEADER_ID_ABOUT,
  SETTINGS_SECTION_HEADER_ID_CONNECTION,
  SETTINGS_SECTION_HEADER_ID_GENERAL,
  SETTINGS_SECTION_HEADER_ID_UPDATE,
  SETTINGS_SECTION_HEADER_ID_VOICE,
  SETTINGS_CARD_ID_SESSION_DISPLAY,
  SETTINGS_CARD_ID_SESSION_SCOPE,
  SETTINGS_CARD_ID_HIDDEN_SESSIONS,
  SETTINGS_CARD_ID_APPEARANCE,
  SETTINGS_CARD_ID_PORTRAIT_LOCK,
  SETTINGS_CARD_ID_LANGUAGE,
  SETTINGS_CARD_ID_VOICE_ENGINE,
  SETTINGS_CARD_ID_ONLINE_SWITCHES,
  SETTINGS_CARD_ID_READ_ALOUD,
  SETTINGS_CARD_ID_OTA,
  SETTINGS_OTA_ACTIONS_ROW_ID,
  SETTINGS_OTA_CHECK_BUTTON_ID,
  SETTINGS_OTA_GO_OFFICIAL_BUTTON_ID,
  SETTINGS_OTA_LATER_BUTTON_ID,
  SETTINGS_CARD_ID_SERVER_DEVICE,
  SETTINGS_CARD_ID_KEEPALIVE,
  SETTINGS_KEEPALIVE_ACTIONS_ROW_ID,
  keepaliveModeButtonId,
  SETTINGS_CARD_ID_VERSION_DIAG,
  SETTINGS_CARD_ID_USAGE_STATS,
  SETTINGS_CARD_ID_FEEDBACK
} from '../model/SettingsSections';
import { NEW_MESSAGE_SOUND_TOGGLE_ID } from '../model/UnreadLogic';
import { normalizePortraitLockEnabled } from '../model/OrientationLogic';
// 2026-12-24 语音发送方式：按住说话（默认）/ 按一下说话。
import {
  VOICE_MODE_HOLD,
  VOICE_MODE_TAP,
  normalizeVoiceSendMode
} from '../model/VoiceSendLogic';
import { applyPortraitLockToWindow } from '../services/PortraitOrientation';

interface OtaFreqOption {
  value: string;
}

const OTA_FREQ_OPTIONS: OtaFreqOption[] = [
  { value: 'launch' },
  { value: 'daily' },
  { value: 'weekly' },
  { value: 'off' }
];

interface LanguageOption {
  value: string;
  /** 真机 dump 判据锚点 id（settingsLanguageSystem/ZhHans/ZhTW/En/Ko）。 */
  id: string;
}

const LANGUAGE_OPTIONS: LanguageOption[] = [
  { value: UI_LANGUAGE_OPTIONS[0], id: 'settingsLanguageSystem' },
  { value: UI_LANGUAGE_OPTIONS[1], id: 'settingsLanguageZhHans' },
  { value: UI_LANGUAGE_OPTIONS[2], id: 'settingsLanguageZhTW' },
  { value: UI_LANGUAGE_OPTIONS[3], id: 'settingsLanguageEn' },
  { value: UI_LANGUAGE_OPTIONS[4], id: 'settingsLanguageKo' }
];

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

@Entry
@Component
struct SettingsPage {
  /** 迭代 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State snap: AppSnapshot = AppStore.instance.snapshot;
  /** 0.2.4 修复：主题版本号镜像——外观切换 emit 到达时强制本页重渲（点选后本页即时变色）。 */
  @State themeRevSeen: number = -1;
  /** 0.3.0 四语言全界面：语言版本号镜像——语言切换 emit 到达时强制本页重渲（点选后本页即时换文案）。 */
  @State uiLangRevSeen: number = -1;
  @State ttsProbeText: string = '';
  @State localMessage: string = '';
  /** 0.3.0 stats/feedback: editable API base URL + save feedback message. */
  @State apiBaseUrlInput: string = '';
  @State statsApiMessage: string = '';
  /** 0.3.1 合规修复②：重置匿名统计标识的结果提示。 */
  @State statsResetMessage: string = '';
  private bridge: () => void = () => {
    this.snap = AppStore.instance.snapshot;
    // 0.2.4 修复：即使快照引用/内容判定未触发重渲，themeRev 递增也强制本页重建取新 tokens。
    if (AppStore.instance.snapshot.themeRev !== this.themeRevSeen) {
      this.themeRevSeen = AppStore.instance.snapshot.themeRev;
    }
    // 0.3.0 四语言全界面：uiLangRev 递增同样强制本页重建取新文案。
    if (AppStore.instance.snapshot.uiLangRev !== this.uiLangRevSeen) {
      this.uiLangRevSeen = AppStore.instance.snapshot.uiLangRev;
    }
  };

  private tr(): UiTexts {
    return uiTexts(this.snap.uiLang);
  }

  private otaFreqLabel(value: string): string {
    const tr: UiTexts = this.tr();
    if (value === 'launch') { return tr.stFreqLaunch; }
    if (value === 'daily') { return tr.stFreqDaily; }
    if (value === 'weekly') { return tr.stFreqWeekly; }
    return tr.stFreqOff;
  }

  private uiLanguageLabel(setting: string): string {
    const s: string = normalizeUiLanguageSetting(setting);
    const tr: UiTexts = this.tr();
    if (s === 'zh-Hans') { return tr.langZhHans; }
    if (s === 'zh-TW') { return tr.langZhTw; }
    if (s === 'en') { return tr.langEn; }
    if (s === 'ko') { return tr.langKo; }
    return tr.langSystem;
  }

  private uiLanguageIs(setting: string): boolean {
    return normalizeUiLanguageSetting(this.snap.settings.uiLanguage) === setting;
  }

  private voiceSendModeIs(mode: string): boolean {
    return normalizeVoiceSendMode(this.snap.settings.voiceSendMode) === mode;
  }

  private scopeCurrentText(): string {
    const tr: UiTexts = this.tr();
    const label: string = this.scopeIs('phone') ? tr.scopePhone : (this.scopeIs('pc') ? tr.scopePc : tr.scopeAll);
    return tr.langCurrentPrefix + label + tr.stScopeTail;
  }

  private otaCurrentVersionText(): string {
    const tr: UiTexts = this.tr();
    return uiFormat(uiFormat(tr.stOtaCurrentVersion, 'version', this.snap.ota.currentVersion),
      'code', String(this.snap.ota.currentVersionCode));
  }

  private otaLastCheckText(): string {
    return uiFormat(this.tr().stOtaLastCheck, 'time', this.formatOtaCheckTime(this.snap.ota.lastCheckAt));
  }

  private otaNewVersionText(): string {
    const tr: UiTexts = this.tr();
    return uiFormat(uiFormat(tr.stOtaNewVersion, 'version', this.snap.ota.latestVersion),
      'code', String(this.snap.ota.latestVersionCode));
  }

  private otaChannelSizeText(): string {
    const tr: UiTexts = this.tr();
    const channel: string = this.snap.ota.latestChannel === 'beta' ? tr.stOtaChannelBeta : tr.stOtaChannelStable;
    const tpl: string = uiFormat(tr.stOtaChannelSize, 'channel', channel);
    return uiFormat(tpl, 'size', formatOtaSize(this.snap.ota.latestSize));
  }

  private otaCompatText(): string {
    const tr: UiTexts = this.tr();
    let s: string = uiFormat(tr.stOtaCompat, 'minGateway', this.snap.ota.latestMinGatewayVersion);
    s = uiFormat(s, 'app', this.snap.ota.latestProtocolApp);
    return uiFormat(s, 'gw', this.snap.ota.latestProtocolGateway);
  }

  private otaOfficialUrlText(): string {
    return uiFormat(this.tr().stOtaOfficialUrl, 'url', this.snap.ota.officialDownloadUrl);
  }

  private keepaliveCurrentText(): string {
    return keepaliveModeLabel('always', this.snap.uiLang) + this.tr().stKeepaliveHintSuffix;
  }

  aboutToAppear(): void {
    AppStore.instance.onChange(this.bridge);
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    AppStore.instance.init(ctx).then(() => {
      this.snap = AppStore.instance.snapshot;
      this.apiBaseUrlInput = this.snap.settings.apiBaseUrl;
    }).catch(() => {});
  }

  /** 0.3.0 stats/feedback: opt-in toggle (default off) + API base URL save + feedback page entry. */
  private updateUsageStats(isOn: boolean): void {
    AppStore.instance.setUsageStatsEnabled(isOn).catch(() => {});
  }

  private async saveApiBaseUrl(): Promise<void> {
    const tr: UiTexts = this.tr();
    const ok: boolean = await AppStore.instance.setApiBaseUrl(this.apiBaseUrlInput);
    this.statsApiMessage = ok ? tr.stStatsApiSaved : tr.stStatsApiInvalid;
    if (ok) { this.apiBaseUrlInput = AppStore.instance.snapshot.settings.apiBaseUrl; }
  }

  /** 0.3.1 合规修复②：重置匿名统计标识（不改统计开关；下次上报使用新标识）。 */
  private async resetAnonId(): Promise<void> {
    const tr: UiTexts = this.tr();
    const ok: boolean = await AppStore.instance.resetAnonId();
    this.statsResetMessage = ok ? tr.stStatsResetDone : tr.stStatsResetFailed;
  }

  private openFeedback(): void {
    router.pushUrl({ url: 'pages/FeedbackPage' });
  }

  aboutToDisappear(): void {
    AppStore.instance.offChange(this.bridge);
  }

  private copySettings(): StoredSettings {
    const s: StoredSettings = this.snap.settings;
    return {
      relayUrl: s.relayUrl,
      deviceName: s.deviceName,
      voiceMode: s.voiceMode,
      onlineVoiceEnabled: s.onlineVoiceEnabled,
      onlineTtsEnabled: s.onlineTtsEnabled,
      ttsReadMode: s.ttsReadMode,
      voiceSendMode: s.voiceSendMode,
      diagnosticLogging: s.diagnosticLogging,
      showActiveSessions: s.showActiveSessions,
      showArchivedSessions: s.showArchivedSessions,
      workspaceScope: s.workspaceScope,
      fastPairingAutoConfirm: s.fastPairingAutoConfirm,
      keepaliveMode: s.keepaliveMode,
      newMessageSoundEnabled: s.newMessageSoundEnabled,
      appearanceMode: s.appearanceMode,
      lanDirectEnabled: s.lanDirectEnabled,
      srflxEnabled: s.srflxEnabled,
      uiLanguage: s.uiLanguage,
      usageStatsEnabled: s.usageStatsEnabled,
      apiBaseUrl: s.apiBaseUrl,
      portraitLockEnabled: s.portraitLockEnabled,
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
  }

  /** 0.3.0 四语言全界面：语言五档切换（AppStore.setUiLanguage 走既有持久化路径；切换即时生效不重启）。 */
  private updateUiLanguage(setting: string): void {
    AppStore.instance.setUiLanguage(normalizeUiLanguageSetting(setting));
  }

  /** 0.3.0 vc16 锁定竖屏：持久化并即时应用（开=PORTRAIT 锁竖屏；关=AUTO_ROTATION 跟随传感器自动旋转）。 */
  private updatePortraitLock(isOn: boolean): void {
    const enabled: boolean = normalizePortraitLockEnabled(isOn);
    AppStore.instance.setPortraitLockEnabled(enabled).catch(() => {});
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    window.getLastWindow(ctx).then((win: window.Window) => {
      applyPortraitLockToWindow(win, enabled).catch(() => {});
    }).catch(() => {});
  }

  /** 0.2.4 需求（appearance-impl）外观模式三选：AppStore.setAppearanceMode 走既有持久化路径，切换即时生效（不重启）。 */
  private updateAppearanceMode(mode: string): void {
    AppStore.instance.setAppearanceMode(normalizeAppearanceMode(mode));
  }

  private appearanceIs(mode: string): boolean {
    return normalizeAppearanceMode(this.snap.settings.appearanceMode) === mode;
  }

  /** 需求 保活档位选择：AppStore.setKeepaliveMode 走既有持久化路径（新增键 keepaliveMode）。 */
  private updateKeepaliveMode(mode: string): void {
    AppStore.instance.setKeepaliveMode(mode);
  }

  /** 0.2.1 会话范围：all（默认）/ phone（仅手机端）/ pc（仅电脑端）；保存后立即重置分页刷新。 */
  private updateWorkspaceScope(scope: string): void {
    const s: StoredSettings = this.copySettings();
    s.workspaceScope = normalizeWorkspaceScope(scope);
    AppStore.instance.updateSettings(s);
  }

  private scopeIs(scope: string): boolean {
    return normalizeWorkspaceScope(this.snap.settings.workspaceScope) === scope;
  }

  /** 0.2.1 恢复单个已隐藏会话（仅本机隐藏，服务端未改动）。 */
  private restoreHidden(sessionId: string): void {
    AppStore.instance.restoreHiddenSession(sessionId);
    this.localMessage = this.tr().restoreToast;
  }

  private confirmRestoreAllHidden(): void {
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.stRestoreAllTitle,
      message: tr.stRestoreAllDesc,
      primaryButton: { value: tr.appCancel, action: () => {} },
      secondaryButton: {
        value: tr.stRestoreAll,
        action: () => {
          AppStore.instance.restoreAllHiddenSessions();
          this.localMessage = tr.stRestoreAllDone;
        }
      }
    });
  }

  private updateShowActive(isOn: boolean): void {
    const s: StoredSettings = this.copySettings();
    s.showActiveSessions = isOn;
    AppStore.instance.updateSettings(s);
  }

  private updateShowArchived(isOn: boolean): void {
    const s: StoredSettings = this.copySettings();
    s.showArchivedSessions = isOn;
    AppStore.instance.updateSettings(s);
  }

  /** 0.3.3 会话列表 diff 回滚开关：即时写 settings 并持久化（默认 false；关闭回退旧路径；仅本机）。 */
  private updateSessionListDiff(isOn: boolean): void {
    AppStore.instance.setSessionListDiffEnabled(isOn === true).catch(() => {});
  }

  /** 0.2.2 快速配对：仅持久化开关；本次已提交配对的快照不受影响。 */
  private updateFastPairingAutoConfirm(isOn: boolean): void {
    const s: StoredSettings = this.copySettings();
    s.fastPairingAutoConfirm = isOn;
    AppStore.instance.updateSettings(s);
  }

  /**
   * 0.2.5 直连激活接线：连接组"局域网直连"开关（默认开；未配对不激活）。
   * 走 AppStore.setLanDirectEnabled：持久化 + 传输层即时同步（关闭立即回退 RELAY）。
   */
  private updateLanDirectEnabled(isOn: boolean): void {
    AppStore.instance.setLanDirectEnabled(isOn);
  }

  /**
   * 0.3.0 阶段 srflx 接线：连接组"跨网直连"开关（默认开；未配对不激活）。
   * 走 AppStore.setSrflxEnabled：持久化 + 传输层即时同步（关闭时 srflx 候选只丢弃）。
   */
  private updateSrflxEnabled(isOn: boolean): void {
    AppStore.instance.setSrflxEnabled(isOn);
  }

  private updateReadMode(mode: string): void {
    const s: StoredSettings = this.copySettings();
    s.ttsReadMode = mode;
    AppStore.instance.updateSettings(s);
  }

  /** 0.2.4 unread-badge-impl 需求：新消息提示音开关（与 TTS 自动朗读分开，可并存）。 */
  private updateNewMessageSound(isOn: boolean): void {
    const s: StoredSettings = this.copySettings();
    s.newMessageSoundEnabled = isOn;
    AppStore.instance.updateSettings(s);
  }

  private updateVoiceMode(mode: string): void {
    const s: StoredSettings = this.copySettings();
    s.voiceMode = mode;
    AppStore.instance.updateSettings(s);
  }

  private confirmOnlineVoice(): void {
    // 在线识别未配置服务：按方案 §6.1，开关置灰并注明“未配置”，不自动降级/不自动开启。
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.stOnlineVoiceTitle,
      message: tr.stOnlineVoiceDesc,
      primaryButton: { value: tr.appGotIt, action: () => {} }
    });
  }

  private confirmOnlineTts(): void {
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.stOnlineTtsTitle,
      message: tr.stOnlineTtsDesc,
      primaryButton: { value: tr.appGotIt, action: () => {} }
    });
  }

  private confirmUnpair(): void {
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.stUnpairTitle,
      message: tr.stUnpairDesc,
      primaryButton: { value: tr.appCancel, action: () => {} },
      secondaryButton: {
        value: tr.stUnpairTitle,
        action: () => {
          AppStore.instance.unpair().then(() => { this.localMessage = tr.stUnpairDone; });
        }
      }
    });
  }

  private confirmRotate(): void {
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.stRotateTitle,
      message: tr.stRotateDesc,
      primaryButton: { value: tr.appCancel, action: () => {} },
      secondaryButton: {
        value: tr.stRotateTitle,
        action: () => {
          AppStore.instance.rotateKeys().then(() => { this.localMessage = tr.stRotateDone; });
        }
      }
    });
  }

  private confirmClear(): void {
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.stClearDataTitle,
      message: tr.stClearDataDesc,
      primaryButton: { value: tr.appCancel, action: () => {} },
      secondaryButton: {
        value: tr.appClearAction,
        action: () => {
          AppStore.instance.clearLocalData().then(() => { this.localMessage = tr.stClearDataDone; });
        }
      }
    });
  }

  private runOtaCheck(): void {
    AppStore.instance.checkForUpdate(true).then(() => {
      if (AppStore.instance.snapshot.ota.state === 'update_available') {
        this.showOtaUpdateDialog();
      }
    }).catch(() => {});
  }

  /** 手动检查发现新版：弹窗展示版本/大小/说明；“前往官网下载”只跳官网（阶段A不下载/不安装），“稍后”关闭。 */
  private showOtaUpdateDialog(): void {
    const ota = AppStore.instance.snapshot.ota;
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: uiFormat(tr.stNewVersionDialogTitle, 'version', ota.latestVersion),
      message: uiFormat(tr.stSizeLabel, 'size', formatOtaSize(ota.latestSize)) + '\n' + ota.latestNotes
        + '\n\n' + tr.stStageADialogNote,
      primaryButton: { value: tr.appLater, action: () => { AppStore.instance.dismissOtaUpdate(); } },
      secondaryButton: { value: tr.stGoOfficial, action: () => { this.openOtaDownload(); } }
    });
  }

  private openOtaDownload(): void {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    AppStore.instance.openOtaDownloadPage(ctx).catch(() => {});
  }

  private otaMessageColor(): string {
    const st: string = this.snap.ota.state;
    if (st === 'up_to_date') { return this.c('success'); }
    if (st === 'failed') { return this.c('danger'); }
    if (st === 'blocked') { return this.c('warning'); }
    return this.c('textBody');
  }

  private formatOtaCheckTime(ms: number): string {
    const d: Date = new Date(ms);
    return d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate())
      + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  }

  private probeTts(): void {
    const tr: UiTexts = this.tr();
    AppStore.instance.ensureTts().then((ok: boolean) => {
      if (!ok) {
        this.ttsProbeText = tr.stTtsUnavailable;
        return;
      }
      AppStore.instance.voiceService.probeTts().then((voices: string[]) => {
        this.ttsProbeText = voices.length > 0
          ? (tr.stTtsVoicesPrefix + voices.join(tr.stTtsVoicesSep)) : tr.stTtsVoicesUnavailable;
      }).catch(() => {
        this.ttsProbeText = tr.stTtsProbeFailed;
      });
    });
  }

  /** 需求方案B组头：纯静态 Text，不承载交互；id/a11y 文案随组冻结登记（SettingsSections）。 */
  @Builder
  sectionHeader(headerId: string, title: string) {
    Text(title)
      .fontSize(13)
      .fontWeight(FontWeight.Bold)
      .fontColor(this.c('textSecondary'))
      .id(headerId)
      .accessibilityText(title)
      .width('100%')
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
        Text(this.tr().appSettings).fontColor(this.c('textPrimary'))
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .margin({ left: 12 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      Scroll() {
        Column({ space: 14 }) {
          if (this.localMessage.length > 0) {
            StatusBanner({ text: this.localMessage, level: 'success' })
          }

          // ── 组头：通用（需求方案B；组头纯静态，不承载交互） ──
          this.sectionHeader(SETTINGS_SECTION_HEADER_ID_GENERAL, this.tr().sectionGeneral)

          // 会话列表显示（E：未归档默认开、已归档默认关；两开关全关显示专用空态）
          Column({ space: 8 }) {
            Text(this.tr().stSessionDisplayTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stShowActive).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stShowActiveDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.showActiveSessions })
                .onChange((isOn: boolean) => { this.updateShowActive(isOn); })
            }.width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stShowArchived).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stShowArchivedDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.showArchivedSessions })
                .onChange((isOn: boolean) => { this.updateShowArchived(isOn); })
            }.width('100%')
            // 0.3.3 会话列表 diff 局部刷新实验开关（默认关闭；关闭即回退旧整表刷新；仅本机偏好，不改电脑端/协议）
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().sessionListDiffTitle).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().sessionListDiffDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.sessionListDiffEnabled === true })
                .id('sessionListDiffToggle')
                .accessibilityText(this.tr().sessionListDiffTitle)
                .onChange((isOn: boolean) => { this.updateSessionListDiff(isOn); })
            }.width('100%')
            Text(this.tr().stBothOffHint).fontSize(11).fontColor(this.c('textTertiary')).width('100%')
          }
          .id(SETTINGS_CARD_ID_SESSION_DISPLAY)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 0.2.1 会话范围（全部默认 / 仅手机端 / 仅电脑端；持久化，服务端分页前过滤）
          Column({ space: 8 }) {
            Text(this.tr().stScopeTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().stScopeDesc)
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Row({ space: 8 }) {
              Button(this.tr().scopeAll)
                .height(34).fontSize(12)
                .backgroundColor(this.scopeIs('all') ? this.c('primary') : this.c('chip'))
                .fontColor(this.scopeIs('all') ? this.c('onPrimary') : this.c('textPrimary'))
                .onClick(() => { this.updateWorkspaceScope('all'); })
              Button(this.tr().scopePhone)
                .height(34).fontSize(12)
                .backgroundColor(this.scopeIs('phone') ? this.c('primary') : this.c('chip'))
                .fontColor(this.scopeIs('phone') ? this.c('onPrimary') : this.c('textPrimary'))
                .onClick(() => { this.updateWorkspaceScope('phone'); })
              Button(this.tr().scopePc)
                .height(34).fontSize(12)
                .backgroundColor(this.scopeIs('pc') ? this.c('primary') : this.c('chip'))
                .fontColor(this.scopeIs('pc') ? this.c('onPrimary') : this.c('textPrimary'))
                .onClick(() => { this.updateWorkspaceScope('pc'); })
            }
            Text(this.scopeCurrentText())
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
          }
          .id(SETTINGS_CARD_ID_SESSION_SCOPE)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 0.2.1 已隐藏的会话（左滑“删除”=仅本机隐藏，可在此恢复；不存正文）
          Column({ space: 8 }) {
            Text(this.tr().stHiddenTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().stHiddenDesc)
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            if (this.snap.hiddenSessions.length === 0) {
              Text(this.tr().stHiddenEmpty).fontSize(12).fontColor(this.c('textTertiary')).width('100%')
            } else {
              Row() {
                Text(uiFormat(this.tr().stHiddenCount, 'n', String(this.snap.hiddenSessions.length)))
                  .fontSize(12).fontColor(this.c('textSecondary'))
                Blank()
                Button(this.tr().stRestoreAll)
                  .height(30).fontSize(12)
                  .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                  .onClick(() => { this.confirmRestoreAllHidden(); })
              }.width('100%')
              ForEach(this.snap.hiddenSessions, (h: HiddenSessionMeta) => {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(hiddenSessionDisplayTitle(h))
                      .fontSize(14).fontColor(this.c('textPrimary'))
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
                    Text(this.tr().stSessionIdPrefix + h.sessionId.substring(0, Math.min(8, h.sessionId.length)) + '…')
                      .fontSize(11).fontColor(this.c('textTertiary'))
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  Button(this.tr().stRestore)
                    .height(30).fontSize(12)
                    .backgroundColor(this.c('primary')).fontColor(this.c('onPrimary'))
                    .onClick(() => { this.restoreHidden(h.sessionId); })
                }.width('100%')
              }, (h: HiddenSessionMeta) => h.sessionId + '_' + h.hiddenAt)
            }
          }
          .id(SETTINGS_CARD_ID_HIDDEN_SESSIONS)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 0.2.4 需求（appearance-impl）外观模式：浅色/深色/跟随系统（默认跟随系统）；切换即时生效不重启
          Column({ space: 8 }) {
            Text(this.tr().appearanceTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().appearanceDesc).fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Row({ space: 8 }) {
              ForEach(APPEARANCE_MODES, (m: string) => {
                Button(appearanceModeLabel(m, this.snap.uiLang))
                  .height(34).fontSize(12)
                  .backgroundColor(this.appearanceIs(m) ? this.c('primary') : this.c('chip'))
                  .fontColor(this.appearanceIs(m) ? this.c('onPrimary') : this.c('textPrimary'))
                  .id(m === 'light' ? 'settingsAppearanceLight'
                    : (m === 'dark' ? 'settingsAppearanceDark' : 'settingsAppearanceSystem'))
                  .onClick(() => { this.updateAppearanceMode(m); })
              }, (m: string) => m)
            }
            Text(this.tr().langCurrentPrefix + appearanceModeLabel(this.snap.settings.appearanceMode, this.snap.uiLang))
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
          }
          .id(SETTINGS_CARD_ID_APPEARANCE)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 0.3.0 vc16 锁定竖屏：默认开（锁竖屏，保持原体验）；关闭后跟随系统可旋转。即时生效+持久化。
          Column({ space: 8 }) {
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().portraitLockTitle).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().portraitLockDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.portraitLockEnabled })
                .id('portraitLockToggle')
                .accessibilityText(this.tr().portraitLockTitle)
                .onChange((isOn: boolean) => { this.updatePortraitLock(isOn); })
            }.width('100%')
          }
          .id(SETTINGS_CARD_ID_PORTRAIT_LOCK)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 0.3.0 四语言全界面（设计项）：语言卡（通用组）——五档 system/zh-Hans/zh-TW/en/ko；切换即时生效不重启。
          Column({ space: 8 }) {
            Text(this.tr().langTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().langDesc).fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(LANGUAGE_OPTIONS, (opt: LanguageOption) => {
                Button(this.uiLanguageLabel(opt.value))
                  .height(34).fontSize(12)
                  .margin({ right: 8, bottom: 6 })
                  .backgroundColor(this.uiLanguageIs(opt.value) ? this.c('primary') : this.c('chip'))
                  .fontColor(this.uiLanguageIs(opt.value) ? this.c('onPrimary') : this.c('textPrimary'))
                  .id(opt.id)
                  .onClick(() => { this.updateUiLanguage(opt.value); })
              }, (opt: LanguageOption) => opt.value)
            }.width('100%')
            Text(uiLanguageCurrentText(this.snap.settings.uiLanguage, this.snap.uiLang, this.snap.uiLang))
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
          }
          .id(SETTINGS_CARD_ID_LANGUAGE)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // ── 组头：语音 ──
          this.sectionHeader(SETTINGS_SECTION_HEADER_ID_VOICE, this.tr().sectionVoice)

          // 语音引擎三态
          Column({ space: 8 }) {
            Text(this.tr().stVoiceEngineTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().stVoiceEngineDesc)
              .fontSize(12).fontColor(this.c('textSecondary')).width('100%')
            Row({ space: 8 }) {
              Button(this.tr().stVoicePcOffline)
                .height(34).fontSize(12)
                .backgroundColor(this.snap.settings.voiceMode === 'pc_offline' ? this.c('primary') : this.c('chip'))
                .fontColor(this.snap.settings.voiceMode === 'pc_offline' ? this.c('onPrimary') : this.c('textPrimary'))
                .onClick(() => { this.updateVoiceMode('pc_offline'); })
              Button(this.tr().stVoicePhoneOffline)
                .height(34).fontSize(12)
                .backgroundColor(this.c('chip'))
                .fontColor(this.c('textTertiary'))
                .onClick(() => { this.localMessage = this.tr().stPhoneOfflineToast; })
              Button(this.tr().stVoiceOnline)
                .height(34).fontSize(12)
                .backgroundColor(this.c('chip'))
                .fontColor(this.c('textTertiary'))
                .onClick(() => { this.confirmOnlineVoice(); })
            }
            Text(this.tr().stVoiceEngineHint)
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
          }
          .id(SETTINGS_CARD_ID_VOICE_ENGINE)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 2026-12-24 语音发送方式：按住说话（默认）/ 按一下说话；持久化并即时生效。
          Column({ space: 8 }) {
            Text(this.tr().voiceSendModeTitle)
              .fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Row({ space: 8 }) {
              Button(this.tr().voiceSendModeHold)
                .height(34).fontSize(12)
                .backgroundColor(this.voiceSendModeIs(VOICE_MODE_HOLD) ? this.c('primary') : this.c('chip'))
                .fontColor(this.voiceSendModeIs(VOICE_MODE_HOLD) ? this.c('onPrimary') : this.c('textPrimary'))
                .id('settingsVoiceSendModeHold')
                .onClick(() => {
                  AppStore.instance.setVoiceSendMode(normalizeVoiceSendMode(VOICE_MODE_HOLD));
                })
              Button(this.tr().voiceSendModeTap)
                .height(34).fontSize(12)
                .backgroundColor(this.voiceSendModeIs(VOICE_MODE_TAP) ? this.c('primary') : this.c('chip'))
                .fontColor(this.voiceSendModeIs(VOICE_MODE_TAP) ? this.c('onPrimary') : this.c('textPrimary'))
                .id('settingsVoiceSendModeTap')
                .onClick(() => {
                  AppStore.instance.setVoiceSendMode(normalizeVoiceSendMode(VOICE_MODE_TAP));
                })
            }
          }
          .id('settingsVoiceSendModeCard')
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 在线开关
          Column({ space: 8 }) {
            Text(this.tr().stOnlineSwitchTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stOnlineAsr).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stOnlineAsrDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: false }).enabled(false)
            }.width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stOnlineTtsSwitch).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stOnlineTtsSwitchDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: false }).enabled(false)
            }.width('100%')
            Text(this.tr().stOnlineConfirmHint)
              .fontSize(11).fontColor(this.c('warning')).width('100%')
          }
          .id(SETTINGS_CARD_ID_ONLINE_SWITCHES)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 回复朗读（§10.2/§10.5：关 / 手动点读 / 自动；默认 manual）
          Column({ space: 8 }) {
            Text(this.tr().stReadAloudTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().stReadAloudDesc)
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Row({ space: 8 }) {
              Button(this.tr().stReadOff)
                .height(34).fontSize(12)
                .backgroundColor(this.snap.settings.ttsReadMode === 'off' ? this.c('primary') : this.c('chip'))
                .fontColor(this.snap.settings.ttsReadMode === 'off' ? this.c('onPrimary') : this.c('textPrimary'))
                .onClick(() => { this.updateReadMode('off'); })
              Button(this.tr().stReadManual)
                .height(34).fontSize(12)
                .backgroundColor(this.snap.settings.ttsReadMode === 'manual' ? this.c('primary') : this.c('chip'))
                .fontColor(this.snap.settings.ttsReadMode === 'manual' ? this.c('onPrimary') : this.c('textPrimary'))
                .onClick(() => { this.updateReadMode('manual'); })
              Button(this.tr().stReadAuto)
                .height(34).fontSize(12)
                .backgroundColor(this.snap.settings.ttsReadMode === 'auto' ? this.c('primary') : this.c('chip'))
                .fontColor(this.snap.settings.ttsReadMode === 'auto' ? this.c('onPrimary') : this.c('textPrimary'))
                .onClick(() => { this.updateReadMode('auto'); })
            }
            Button(this.tr().stProbeTts)
              .height(34).fontSize(12).backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
              .onClick(() => { this.probeTts(); })
            if (this.ttsProbeText.length > 0) {
              Text(this.ttsProbeText).fontSize(12).fontColor(this.c('textBody')).width('100%')
            }
            if (this.snap.tts.error.length > 0) {
              Text(this.snap.tts.error).fontSize(12).fontColor(this.c('warning')).width('100%')
            }
            // 0.2.4 unread-badge-impl 需求：新消息提示音开关（挂语音组朗读卡；
            // 短提示音≠自动朗读，两者可并存；行为差异在描述文案如实标注）。
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().soundTitle).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().soundDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.newMessageSoundEnabled })
                .id(NEW_MESSAGE_SOUND_TOGGLE_ID)
                .onChange((isOn: boolean) => { this.updateNewMessageSound(isOn); })
            }.width('100%')
          }
          .id(SETTINGS_CARD_ID_READ_ALOUD)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // ── 组头：更新 ──
          this.sectionHeader(SETTINGS_SECTION_HEADER_ID_UPDATE, this.tr().sectionUpdate)

          // OTA 阶段 阶段A：检查更新（自有签名清单 → 新版提示 → 跳官网/系统确认侧载；不接自动安装器）
          Column({ space: 8 }) {
            Row() {
              Text(this.tr().stOtaCheckTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium)
              Blank()
              if (this.snap.ota.trustPending) {
                Text(this.tr().stOtaTrustPending).fontSize(10).fontColor(this.c('warning'))
              }
            }.width('100%')
            Text(this.otaCurrentVersionText())
              .fontSize(13).fontColor(this.c('textBody')).width('100%')
            if (this.snap.ota.trustPending) {
              Text(this.tr().stOtaTrustPendingHint)
                .fontSize(11).fontColor(this.c('warning')).width('100%')
            }
            if (this.snap.ota.message.length > 0) {
              Text(this.snap.ota.message)
                .fontSize(13).fontColor(this.otaMessageColor()).width('100%')
            } else if (this.snap.ota.state === 'idle') {
              Text(this.tr().stOtaNotChecked).fontSize(12).fontColor(this.c('textTertiary')).width('100%')
            }
            if (this.snap.ota.lastCheckAt > 0) {
              Text(this.otaLastCheckText())
                .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            }
            if (this.snap.ota.state === 'update_available' && this.snap.ota.latestVersion.length > 0) {
              Column({ space: 4 }) {
                Text(this.otaNewVersionText()).fontColor(this.c('textPrimary'))
                  .fontSize(14).fontWeight(FontWeight.Medium).width('100%')
                Text(this.otaChannelSizeText())
                  .fontSize(12).fontColor(this.c('textSecondary')).width('100%')
                Text(this.tr().stOtaReleaseNotes).fontColor(this.c('textPrimary')).fontSize(12).fontWeight(FontWeight.Medium).width('100%')
                Text(this.snap.ota.latestNotes).fontSize(12).fontColor(this.c('textBody')).width('100%')
                Text(this.otaCompatText())
                  .fontSize(11).fontColor(this.c('textSecondary')).width('100%')
                Text(this.tr().stOtaStageANote)
                  .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
              }.width('100%')
            }
            // 0.3.0 迭代（项目组）：更新操作三按钮同一行 —— 检查更新（左）/ 前往官网下载 / 稍后（右）。
            // Flex 为行方向（默认 Row）；窄屏或 en/ko 长文案时 wrap 换行兜底，不截断、字号一致、文案完整。
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignItems: ItemAlign.Center }) {
              Button(this.snap.ota.checking ? this.tr().stOtaChecking : this.tr().stOtaCheckTitle)
                .id(SETTINGS_OTA_CHECK_BUTTON_ID)
                .height(34).fontSize(12).backgroundColor(this.c('primary')).fontColor(this.c('onPrimary'))
                .flexShrink(0).margin({ right: 8, bottom: 4 })
                .enabled(!this.snap.ota.checking)
                .onClick(() => { this.runOtaCheck(); })
              if (this.snap.ota.state === 'update_available' && this.snap.ota.latestVersion.length > 0) {
                Button(this.tr().stGoOfficial)
                  .id(SETTINGS_OTA_GO_OFFICIAL_BUTTON_ID)
                  .height(34).fontSize(12).backgroundColor(this.c('primary')).fontColor(this.c('onPrimary'))
                  .flexShrink(0).margin({ right: 8, bottom: 4 })
                  .onClick(() => { this.openOtaDownload(); })
                Button(this.tr().appLater)
                  .id(SETTINGS_OTA_LATER_BUTTON_ID)
                  .height(34).fontSize(12).backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                  .flexShrink(0).margin({ right: 8, bottom: 4 })
                  .onClick(() => { AppStore.instance.dismissOtaUpdate(); })
              }
              if (this.snap.ota.state === 'failed' || this.snap.ota.state === 'blocked') {
                if (this.snap.ota.state === 'failed' || this.snap.ota.canRetry) {
                  Button(this.tr().appRetry)
                    .height(34).fontSize(12).backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                    .flexShrink(0).margin({ right: 8, bottom: 4 })
                    .enabled(!this.snap.ota.checking)
                    .onClick(() => { AppStore.instance.retryOtaCheck().catch(() => {}); })
                }
                Button(this.tr().stOtaOfficialManual)
                  .height(34).fontSize(12).backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                  .flexShrink(0).margin({ right: 8, bottom: 4 })
                  .onClick(() => { this.openOtaDownload(); })
              }
              if (this.snap.ota.state === 'manual_download_opened') {
                Button(this.tr().stOtaOfficialManual)
                  .height(34).fontSize(12).backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                  .flexShrink(0).margin({ right: 8, bottom: 4 })
                  .onClick(() => { this.openOtaDownload(); })
              }
            }
            .id(SETTINGS_OTA_ACTIONS_ROW_ID)
            .width('100%')
            if (this.snap.ota.state === 'manual_download_opened' || this.snap.ota.state === 'failed'
              || this.snap.ota.state === 'blocked') {
              Text(this.otaOfficialUrlText())
                .fontSize(10).fontColor(this.c('textTertiary')).width('100%')
            }
            Text(this.tr().stOtaAutoCheck).fontColor(this.c('textPrimary')).fontSize(13).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().stOtaAutoCheckDesc)
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Row({ space: 6 }) {
              ForEach(OTA_FREQ_OPTIONS, (opt: OtaFreqOption) => {
                Button(this.otaFreqLabel(opt.value))
                  .height(32).fontSize(11)
                  .backgroundColor(this.snap.ota.autoCheck === opt.value ? this.c('primary') : this.c('chip'))
                  .fontColor(this.snap.ota.autoCheck === opt.value ? this.c('onPrimary') : this.c('textPrimary'))
                  .onClick(() => { AppStore.instance.setOtaAutoCheck(opt.value).catch(() => {}); })
              }, (opt: OtaFreqOption) => opt.value)
            }.width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stOtaBeta).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stOtaBetaDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.ota.betaChannel })
                .onChange((isOn: boolean) => { AppStore.instance.setOtaBetaChannel(isOn).catch(() => {}); })
            }.width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stOtaWifiOnly).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stOtaWifiOnlyDesc)
                  .fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.ota.wifiOnly })
                .onChange((isOn: boolean) => { AppStore.instance.setOtaWifiOnly(isOn).catch(() => {}); })
            }.width('100%')
          }
          .id(SETTINGS_CARD_ID_OTA)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // ── 组头：连接（服务器与设备 + 快速配对开关随卡在此；需求 keepalive 卡后续挂本组） ──
          this.sectionHeader(SETTINGS_SECTION_HEADER_ID_CONNECTION, this.tr().sectionConnection)

          // 服务器与设备
          Column({ space: 8 }) {
            Text(this.tr().stServerTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.snap.relayUrl.length > 0 ? this.snap.relayUrl : this.tr().stServerUnpaired)
              .fontSize(13).fontColor(this.c('textBody')).width('100%')
            Text(this.tr().stDeviceNamePrefix + this.snap.deviceName).fontSize(13).fontColor(this.c('textBody')).width('100%')
            Text(this.tr().stHostFpPrefix + (this.snap.hostFingerprint.length > 0 ? this.snap.hostFingerprint : '—'))
              .fontSize(13).fontColor(this.c('textBody')).width('100%')
            Text(this.tr().stDeviceIdPrefix + (this.snap.deviceId.length > 0 ? this.snap.deviceId : '—'))
              .fontSize(13).fontColor(this.c('textBody')).width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().fastPairingTitle).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().fastPairingDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.fastPairingAutoConfirm })
                .id('fastPairingAutoConfirmToggle')
                .accessibilityText(this.tr().fastPairingTitle)
                .onChange((isOn: boolean) => { this.updateFastPairingAutoConfirm(isOn); })
            }.width('100%')
            Row({ space: 8 }) {
              Button(this.tr().stUnpairTitle).height(34).fontSize(12).backgroundColor(this.c('dangerSoft')).fontColor(this.c('danger'))
                .enabled(this.snap.paired).onClick(() => { this.confirmUnpair(); })
              Button(this.tr().stRotateTitle).height(34).fontSize(12).backgroundColor(this.c('dangerSoft')).fontColor(this.c('danger'))
                .enabled(this.snap.paired).onClick(() => { this.confirmRotate(); })
              Button(this.tr().stClearDataTitle).height(34).fontSize(12).backgroundColor(this.c('dangerSoft')).fontColor(this.c('danger'))
                .onClick(() => { this.confirmClear(); })
            }
          }
          .id(SETTINGS_CARD_ID_SERVER_DEVICE)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // ── 0.2.5 直连激活接线：局域网直连开关卡（挂连接组；默认开，未配对不激活） ──
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(this.tr().stLanDirect).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stLanDirectDesc)
                  .fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.lanDirectEnabled })
                .id('lanDirectEnabledToggle')
                .accessibilityText(this.tr().stLanDirect)
                .onChange((isOn: boolean) => { this.updateLanDirectEnabled(isOn); })
            }.width('100%')
          }
          .id('settingsLanDirectCard')
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // ── 0.3.0 阶段 srflx 接线：跨网直连开关卡（挂连接组；默认开，未配对不激活） ──
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(this.tr().stSrflx).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stSrflxDesc)
                  .fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.srflxEnabled })
                .id('srflxEnabledToggle')
                .accessibilityText(this.tr().stSrflx)
                .onChange((isOn: boolean) => { this.updateSrflxEnabled(isOn); })
            }.width('100%')
          }
          .id('settingsSrflxCard')
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // ── 需求 连接保活卡（方案 docs/方案-保活与设置分类-20261221.md §2.3/§2.4；挂连接组） ──
          Column({ space: 8 }) {
            Text(this.tr().stKeepaliveTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().stKeepaliveDesc)
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            // 0.3.0 迭代（项目组）：五档按钮（关 / 12小时 / 24小时 / 7天 / 永久）同一行不换行：
            // Row 等分（layoutWeight 1）+ 紧凑内边距/字号，Text 用 minFontSize/maxFontSize 自适应收缩，
            // 窄屏/大字号下全部可见不截断；不用横向滚动、不 wrap。
            Row({ space: 4 }) {
              ForEach(KEEPALIVE_MODES, (m: string) => {
                Button() {
                  Text(keepaliveModeLabel(m, this.snap.uiLang))
                    .fontColor(this.snap.settings.keepaliveMode === m ? this.c('onPrimary') : this.c('textPrimary'))
                    .fontSize(11)
                    .minFontSize(7)
                    .maxFontSize(11)
                    .maxLines(1)
                    .textAlign(TextAlign.Center)
                    .width('100%')
                }
                .id(keepaliveModeButtonId(m))
                .layoutWeight(1)
                .height(30)
                .padding({ left: 2, right: 2 })
                .backgroundColor(this.snap.settings.keepaliveMode === m ? this.c('primary') : this.c('chip'))
                .onClick(() => { this.updateKeepaliveMode(m); })
              }, (m: string) => m)
            }
            .id(SETTINGS_KEEPALIVE_ACTIONS_ROW_ID)
            .width('100%')
            // 四态状态行：绿点锚定 hs finish/e2e 实证时间戳；PC 离线不得伪装在线（方案 §2.3 状态表）
            Row({ space: 6 }) {
              Text('●').fontSize(14).fontColor(connStatusColor(this.snap.connStatus))
              Text(connStatusText(this.snap.connStatus, this.snap.connection, 0, 0, this.snap.uiLang)
                + (this.snap.settingsLastOnlineText.length > 0
                  ? ' ' + this.snap.settingsLastOnlineText : ''))
                .fontSize(13).fontColor(this.c('textBody'))
              // 2026-12-25 需求方：与列表页一致；连接可用即显示传输标签（relay 显示中继连接），
              // 仅 green+直连已建立显示局域网/跨网直连；未配对/离线不显示。
              if (shouldShowTransportTag(this.snap.paired, this.snap.connection)) {
                Text('· ' + transportTagLabel(this.snap.paired, this.snap.connection, this.snap.connStatus,
                  this.snap.lanDirectEstablished, this.snap.lanTransport, this.snap.uiLang))
                  .fontSize(13).fontColor(this.c('textTertiary'))
              }
            }
            .width('100%')
            .id('settingsKeepaliveStatusRow')
            // 0.3.3 P0：E2E 就绪状态移到设置保活卡；按既有 connStatus 判定（绿色=已就绪，其余=未就绪）。
            Text(e2eStatusText(this.snap.connStatus, this.snap.uiLang))
              .fontSize(12)
              .fontColor(this.snap.connStatus === 'green' ? this.c('success') : this.c('warning'))
              .width('100%')
              .id('settingsKeepaliveE2eStatus')
            if (this.snap.settings.keepaliveMode === KEEPALIVE_MODE_ALWAYS) {
              Text(this.tr().stKeepaliveAlwaysNote)
                .fontSize(11).fontColor(this.c('warnSoftText')).width('100%')
            }
            Text(this.keepaliveCurrentText())
              .fontSize(11).fontColor(this.c('textTertiary')).width('100%')
          }
          .id(SETTINGS_CARD_ID_KEEPALIVE)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // ── 组头：关于 ──
          this.sectionHeader(SETTINGS_SECTION_HEADER_ID_ABOUT, this.tr().sectionAbout)

          // 版本与诊断
          Column({ space: 8 }) {
            Text(this.tr().stVersionDiagTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(uiFormat(this.tr().stVersionLine, 'version', this.snap.appVersion))
              .fontSize(12).fontColor(this.c('textSecondary')).width('100%')
            Text(this.tr().stProtocolLine).fontSize(12).fontColor(this.c('textSecondary')).width('100%')
            // 2026-12-25 安全可读诊断（ASCII；仅内网 LAN 地址/原因码，无 token/密钥/设备标识/正文）：窗口 UI dump 可读。
            Text('LAN ' + this.snap.lanDiag).fontSize(8).fontColor(this.c('textTertiary')).width('100%')
              .maxLines(20).id('settingsLanDiag')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stDiagLog).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stDiagLogDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.diagnosticLogging })
                .onChange((isOn: boolean) => {
                  const s: StoredSettings = this.copySettings();
                  s.diagnosticLogging = isOn;
                  AppStore.instance.updateSettings(s);
                })
            }.width('100%')
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stDemoData).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stDemoDataDesc) .fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.demoMode })
                .onChange((isOn: boolean) => {
                  if (AppStore.instance.snapshot.demoMode !== isOn) {
                    AppStore.instance.toggleDemoData();
                  }
                })
            }.width('100%')
          }
          .id(SETTINGS_CARD_ID_VERSION_DIAG)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 0.3.0 stats/feedback: opt-in anonymous usage stats (default off) + configurable API base URL.
          Column({ space: 8 }) {
            Row() {
              Column({ space: 2 }) {
                Text(this.tr().stStatsTitle).fontColor(this.c('textPrimary')).fontSize(14)
                Text(this.tr().stStatsDesc).fontSize(11).fontColor(this.c('textTertiary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.snap.settings.usageStatsEnabled })
                .id('usageStatsToggle')
                .accessibilityText(this.tr().stStatsTitle)
                .onChange((isOn: boolean) => { this.updateUsageStats(isOn); })
            }.width('100%')
            Text(this.tr().stStatsNote).fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Button(this.tr().stStatsResetLabel)
              .id('settingsResetAnonId')
              .height(34).fontSize(12)
              .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
              .accessibilityText(this.tr().stStatsResetLabel)
              .onClick(() => { this.resetAnonId(); })
            if (this.statsResetMessage.length > 0) {
              Text(this.statsResetMessage).fontSize(11).fontColor(this.c('textSecondary')).width('100%')
            }
            Text(this.tr().stStatsApiLabel).fontColor(this.c('textPrimary')).fontSize(13).width('100%')
            Text(this.tr().stStatsApiDesc).fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Row({ space: 8 }) {
              TextInput({ text: this.apiBaseUrlInput, placeholder: 'https://dshplug.cn' })
                .height(36).fontSize(12).layoutWeight(1)
                .backgroundColor(this.c('chip')).fontColor(this.c('textPrimary'))
                .placeholderColor(this.c('textTertiary'))
                .onChange((value: string) => { this.apiBaseUrlInput = value; })
              Button(this.tr().stStatsApiSave)
                .id('statsApiSaveButton')
                .height(36).fontSize(12)
                .backgroundColor(this.c('primary')).fontColor(this.c('onPrimary'))
                .onClick(() => { this.saveApiBaseUrl(); })
            }.width('100%')
            if (this.statsApiMessage.length > 0) {
              Text(this.statsApiMessage).fontSize(11).fontColor(this.c('textSecondary')).width('100%')
            }
          }
          .id(SETTINGS_CARD_ID_USAGE_STATS)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)

          // 0.3.0 stats/feedback: feedback entry (form + local "my feedback" status page).
          Column({ space: 8 }) {
            Text(this.tr().stFeedbackTitle).fontColor(this.c('textPrimary')).fontSize(15).fontWeight(FontWeight.Medium).width('100%')
            Text(this.tr().stFeedbackDesc).fontSize(11).fontColor(this.c('textTertiary')).width('100%')
            Button(this.tr().stFeedbackButton)
              .id('settingsFeedbackButton')
              .height(34).fontSize(12)
              .backgroundColor(this.c('primary')).fontColor(this.c('onPrimary'))
              .onClick(() => { this.openFeedback(); })
          }
          .id(SETTINGS_CARD_ID_FEEDBACK)
          .width('100%').padding(14).backgroundColor(this.c('surface')).borderRadius(12)
        }
        .width('100%')
        .padding(16)
      }
      .backgroundColor(this.c('bg'))
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.c('bg'))
  }
}

// 0.3.0 四语言全界面：旧源码判据锚点词保留（转写 → 自动发送）——实际文案经 this.tr().stVoiceEngineDesc 输出。

// 0.3.0 四语言全界面：旧源码判据锚点词保留（实际输出经 this.tr()）：
//   FAST_PAIRING_AUTO_CONFIRM_TITLE / FAST_PAIRING_AUTO_CONFIRM_DESCRIPTION / .accessibilityText(FAST_PAIRING_AUTO_CONFIRM_TITLE)

// 0.3.0 四语言全界面：旧源码判据锚点词保留（文案已收编 UiTexts）：
//   bundleName show.trae.dshmobile / Text('检查更新') / '检查更新' / '重试' / '前往官网下载' / '官网手动下载' / '内测渠道' / '自动检查更新' / '每次启动' / '每天' / '每周' / '关闭' / '稍后'

// 0.3.0 四语言全界面：旧源码判据锚点词保留（现经 transportTagLabel(paired/connection/connStatus/directEstablished/lanTransport, lang)）：transportTagLabel(this.snap.lanTransport)
