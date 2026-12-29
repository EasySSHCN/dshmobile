/**
 * UiTexts（0.3.0 四语言全界面）：Harmony 侧统一文案入口。
 *
 * 口径（docs/盘点-四语言全界面-0.3.0-20261222.md，已批）：
 *  - 语言五档：system（跟随系统）/ zh-Hans / zh-TW / en / ko；解析结果四档。
 *  - resolveUiLang(setting, systemLang) 纯函数：system 档按系统 locale 前缀匹配
 *    （zh-TW/HK/MO/Hant→繁中，其余 zh→简中；ja 收编映射→简中；ko→韩文；en→英文；未命中→简中）；
 *    显式档不受系统影响。
 *  - uiTexts(lang) 统一入口：收编外观表（原 DesignTokens APPEARANCE_TEXTS_*）与 WorkspaceNames
 *    四语言表（zh/en/ja/zh_TW → 统一五档，ja 映射 zh-Hans），消除 zh_TW/ko 语言集不一致。
 *  - 本文件不依赖 ArkUI/Kit，主机单测可直接复算。
 *  - 品牌词（DSH / DSH手控）/动态串（版本号、IP、指纹）/锚点 id/机器日志串不入表（排除口径 N1/N3/N4/N5）。
 */

export const UI_LANGUAGE_KEY: string = 'uiLanguage';
export const UI_LANGUAGE_DEFAULT: string = 'system';
export const UI_LANG_ZH_HANS: string = 'zh-Hans';
export const UI_LANG_ZH_TW: string = 'zh-TW';
export const UI_LANG_EN: string = 'en';
export const UI_LANG_KO: string = 'ko';
export const UI_LANG_SYSTEM: string = 'system';
/** 设置页五档（顺序即按钮顺序；与 一致）。 */
export const UI_LANGUAGE_OPTIONS: string[] = ['system', 'zh-Hans', 'zh-TW', 'en', 'ko'];
/** 解析结果四档（uiTexts 可返回的全部语言表）。 */
export const UI_RESOLVED_LANGS: string[] = ['zh-Hans', 'zh-TW', 'en', 'ko'];

/** 归一化设置值：仅五档合法值原样返回，其余（缺省/损坏/老数据）回落默认 system。 */
export function normalizeUiLanguageSetting(v: string | undefined | null): string {
  if (typeof v !== 'string') { return UI_LANGUAGE_DEFAULT; }
  return UI_LANGUAGE_OPTIONS.indexOf(v) >= 0 ? v : UI_LANGUAGE_DEFAULT;
}

function lowerLocale(systemLang: string | undefined | null): string {
  if (typeof systemLang !== 'string') { return ''; }
  return systemLang.trim().toLowerCase().replace(/_/g, '-');
}

/** 系统 locale → 解析语言（四档）：zh 前缀分繁简；ja 收编映射 zh-Hans；未命中保守回落 zh-Hans。 */
function resolveSystemLang(systemLang: string | undefined | null): string {
  const l: string = lowerLocale(systemLang);
  if (l.startsWith('zh')) {
    if (l.indexOf('hant') >= 0 || l.indexOf('-tw') >= 0 || l.indexOf('-hk') >= 0 || l.indexOf('-mo') >= 0) {
      return UI_LANG_ZH_TW;
    }
    return UI_LANG_ZH_HANS;
  }
  if (l.startsWith('ja')) { return UI_LANG_ZH_HANS; }
  if (l.startsWith('ko')) { return UI_LANG_KO; }
  if (l.startsWith('en')) { return UI_LANG_EN; }
  return UI_LANG_ZH_HANS;
}

/** 设置值 + 系统 locale → 解析语言（四档）；显式档不受系统影响。 */
export function resolveUiLang(setting: string | undefined | null, systemLang: string | undefined | null): string {
  const s: string = normalizeUiLanguageSetting(setting);
  if (s === UI_LANG_SYSTEM) { return resolveSystemLang(systemLang); }
  return s;
}

/** 任意语言标签 → 四档表（ja 收编映射 zh-Hans；未命中回落 zh-Hans）。 */
export function normalizeLangForTexts(lang: string | undefined | null): string {
  const l: string = lowerLocale(lang);
  if (l.startsWith('zh')) {
    if (l.indexOf('hant') >= 0 || l.indexOf('-tw') >= 0 || l.indexOf('-hk') >= 0 || l.indexOf('-mo') >= 0) {
      return UI_LANG_ZH_TW;
    }
    return UI_LANG_ZH_HANS;
  }
  if (l.startsWith('en')) { return UI_LANG_EN; }
  if (l.startsWith('ko')) { return UI_LANG_KO; }
  return UI_LANG_ZH_HANS;
}

export interface UiTexts {
  appBack: string;
  appCancel: string;
  appRetry: string;
  appRefresh: string;
  appLater: string;
  appGotIt: string;
  appClear: string;
  appClearAction: string;
  appDelete: string;
  appArchive: string;
  appArchived: string;
  /** 2026-12-24 会话列表拖拽排序 + 左滑置顶（设计记录 §4）。 */
  appPin: string;
  appUnpin: string;
  pinnedSection: string;
  sessionDragHint: string;
  sessionPinnedToast: string;
  sessionUnpinnedToast: string;
  sessionDragging: string;
  /** 0.3.3 设置页「会话列表局部刷新（实验）」开关（默认关闭；四语言与 Android SessionDiffCopy 对齐）。 */
  sessionListDiffTitle: string;
  sessionListDiffDesc: string;
  /** 2026-12-24 置顶联动（Host 模式错误 / 旧网关本地模式一次性提示）。 */
  pinArchived: string;
  pinFailed: string;
  unpinFailed: string;
  pinLocalOnlyHint: string;
  appSettings: string;
  appPair: string;
  appAll: string;
  parenOpen: string;
  parenClose: string;
  appearanceTitle: string;
  appearanceDesc: string;
  portraitLockTitle: string;
  portraitLockDesc: string;
  appearanceLight: string;
  appearanceDark: string;
  appearanceSystem: string;
  appearanceAppliedLight: string;
  appearanceAppliedDark: string;
  appearanceAppliedSystem: string;
  workspaceDefault: string;
  sectionGeneral: string;
  sectionVoice: string;
  sectionUpdate: string;
  sectionConnection: string;
  sectionAbout: string;
  langTitle: string;
  langDesc: string;
  langSystem: string;
  langZhHans: string;
  langZhTw: string;
  langEn: string;
  langKo: string;
  langCurrentPrefix: string;
  langCurrentSystemPrefix: string;
  composerPlaceholder: string;
  composerImage: string;
  composerSend: string;
  /** 2026-12-24 消息选择复制与回复引用 + 草稿记忆（设计记录 §2.7 / §7）。 */
  msgReply: string;
  composerTooLong: string;
  quoteDoneHint: string;
  quoteAppendedHint: string;
  quoteTruncatedHint: string;
  draftTooLongHint: string;
  /** 2026-12-24 语音发送方式（按住说话 / 按一下说话）。 */
  voiceSendModeTitle: string;
  voiceSendModeHold: string;
  voiceSendModeTap: string;
  voiceTapStopLabel: string;
  voiceBtnIdle: string;
  voiceBtnA11y: string;
  voiceBtnSend: string;
  voiceBtnCancel: string;
  voiceBtnTranscribing: string;
  voiceRecordHint: string;
  voiceTapRecordHint: string;
  voiceCancelHint: string;
  voiceTranscribingDetail: string;
  voiceAutoSendHint: string;
  voicePermissionNote: string;
  voiceEmptyResult: string;
  voicePermissionDenied: string;
  voiceStartFailed: string;
  voiceEmptyCapture: string;
  voiceTooShort: string;
  voiceCancelled: string;
  voiceTranscribeOffline: string;
  voiceTranscribeTimeout: string;
  voiceTranscribeUnavailable: string;
  voiceTranscribeFailed: string;
  voiceBlockedReadonly: string;
  voiceBlockedUnavailable: string;
  voiceTranscribeAuthFailed: string;
  voiceTranscribeRateLimited: string;
  voiceTranscribeGatewayRestarted: string;
  voiceTranscribeFailedCode: string;
  pickerFailed: string;
  pickerProcessing: string;
  pickerChoose: string;
  msgStateSending: string;
  msgStateSubmitted: string;
  msgStateProcessing: string;
  msgStateReplied: string;
  msgStateInputRequired: string;
  msgStateTimeout: string;
  msgStateFailed: string;
  msgStateCancelled: string;
  msgImage: string;
  msgImageHistorySuffix: string;
  msgTruncated: string;
  msgInterrupted: string;
  msgCloseImage: string;
  msgRetry: string;
  msgRetryTimeoutNote: string;
  msgRetryFailedNote: string;
  msgReadAloud: string;
  msgStop: string;
  msgAutoReadOn: string;
  msgPaused: string;
  msgSpeaking: string;
  senderSelf: string;
  senderDsh: string;
  senderSystem: string;
  timeJustNow: string;
  timeMinutesAgo: string;
  timeHoursAgo: string;
  newMessages: string;
  backToBottom: string;
  noMessages: string;
  olderNoMore: string;
  olderLoading: string;
  olderHint: string;
  chatPullRefresh: string;
  chatReleaseRefresh: string;
  chatRefreshing: string;
  chatRefreshFailed: string;
  pendingInputRequired: string;
  pendingSendFailed: string;
  pendingTimeout: string;
  pendingProcessing: string;
  pendingSubmitted: string;
  pendingSending: string;
  sessionStatusRunning: string;
  sessionStatusIdle: string;
  countTotal: string;
  countItems: string;
  phoneWorkspace: string;
  groupExpanded: string;
  groupRecentPreview: string;
  groupCollapse: string;
  groupExpandAll: string;
  groupUngrouped: string;
  lastActivePrefix: string;
  generatingNow: string;
  listDemoBanner: string;
  listUnpairedTitle: string;
  listUnpairedDesc: string;
  listGoPair: string;
  listPcOffline: string;
  listConnectingPc: string;
  listRelayNoQueue: string;
  /** 0.3.2 P0：已配对断连但有缓存列表时的横幅（不清空列表，仅标注显示的是上次列表）。 */
  listCachedOfflineHint: string;
  listReconnect: string;
  listNewSession: string;
  listSearchPlaceholder: string;
  listGoSettings: string;
  listLoadFailedHint: string;
  listLoadMore: string;
  filtersHidden: string;
  noMatchPrefix: string;
  noMatchSuffix: string;
  archiveUnavailableArchived: string;
  archiveUnavailableActive: string;
  legacyScopeUnsupported: string;
  legacySearchUnsupported: string;
  allHidden: string;
  scopeEmpty: string;
  noSessions: string;
  noDemoData: string;
  pullUpdate: string;
  pullRelease: string;
  pullRefreshing: string;
  pullFailed: string;
  hideToast: string;
  restoreToast: string;
  archiveConfirmTitle: string;
  archiveConfirmText: string;
  archiveSuccess: string;
  alreadyArchived: string;
  archiveBusy: string;
  archiveLegacy: string;
  archiveFailed: string;
  archNotFound: string;
  archConflict: string;
  archForbidden: string;
  archPeerOffline: string;
  archTimeout: string;
  archRateLimited: string;
  archPrecheckPeerOffline: string;
  sessionUnreadable: string;
  archivedReadonly: string;
  scopeAll: string;
  scopePhone: string;
  scopePc: string;
  keepaliveLabelOff: string;
  keepaliveLabelHours: string;
  keepaliveLabelDays: string;
  keepaliveLabelWeeks: string;
  keepaliveLabelAlways: string;
  connGreen: string;
  /** 0.3.3 P0：E2E 就绪状态文案（设置保活卡/列表异常警告共用；按既有 connStatus 判定，不新造状态）。 */
  connE2eReady: string;
  connE2eNotReady: string;
  connRed: string;
  connReconnecting: string;
  connHandshaking: string;
  connConnecting: string;
  connDisconnectedWithLast: string;
  connDisconnected: string;
  transportDirectLan: string;
  transportDirectRemote: string;
  transportRelay: string;
  soundTitle: string;
  soundDesc: string;
  fastPairingTitle: string;
  fastPairingDesc: string;
  pairTimeoutMessage: string;
  pairCountdown: string;
  pairFailPrefix: string;
  pairFailRetry: string;
  stFreqLaunch: string;
  stFreqDaily: string;
  stFreqWeekly: string;
  stFreqOff: string;
  stRestoreAllTitle: string;
  stRestoreAllDesc: string;
  stRestoreAllDone: string;
  stOnlineVoiceTitle: string;
  stOnlineVoiceDesc: string;
  stOnlineTtsTitle: string;
  stOnlineTtsDesc: string;
  stUnpairTitle: string;
  stUnpairDesc: string;
  stUnpairDone: string;
  stRotateTitle: string;
  stRotateDesc: string;
  stRotateDone: string;
  stClearDataTitle: string;
  stClearDataDesc: string;
  stClearDataDone: string;
  stNewVersionDialogTitle: string;
  stSizeLabel: string;
  stStageADialogNote: string;
  stGoOfficial: string;
  stTtsUnavailable: string;
  stTtsVoicesPrefix: string;
  stTtsVoicesSep: string;
  stTtsVoicesUnavailable: string;
  stTtsProbeFailed: string;
  stSessionDisplayTitle: string;
  stShowActive: string;
  stShowActiveDesc: string;
  stShowArchived: string;
  stShowArchivedDesc: string;
  stBothOffHint: string;
  stScopeTitle: string;
  stScopeDesc: string;
  stScopeTail: string;
  stHiddenTitle: string;
  stHiddenDesc: string;
  stHiddenEmpty: string;
  stHiddenCount: string;
  stRestoreAll: string;
  stSessionIdPrefix: string;
  stRestore: string;
  stVoiceEngineTitle: string;
  stVoiceEngineDesc: string;
  stVoicePcOffline: string;
  stVoicePhoneOffline: string;
  stVoiceOnline: string;
  stPhoneOfflineToast: string;
  stVoiceEngineHint: string;
  stOnlineSwitchTitle: string;
  stOnlineAsr: string;
  stOnlineAsrDesc: string;
  stOnlineTtsSwitch: string;
  stOnlineTtsSwitchDesc: string;
  stOnlineConfirmHint: string;
  stReadAloudTitle: string;
  stReadAloudDesc: string;
  stReadOff: string;
  stReadManual: string;
  stReadAuto: string;
  stProbeTts: string;
  stOtaCheckTitle: string;
  stOtaTrustPending: string;
  stOtaCurrentVersion: string;
  stOtaTrustPendingHint: string;
  stOtaNotChecked: string;
  stOtaLastCheck: string;
  stOtaNewVersion: string;
  stOtaChannelSize: string;
  stOtaChannelBeta: string;
  stOtaChannelStable: string;
  stOtaReleaseNotes: string;
  stOtaCompat: string;
  stOtaStageANote: string;
  stOtaChecking: string;
  stOtaOfficialManual: string;
  stOtaOfficialUrl: string;
  stOtaAutoCheck: string;
  stOtaAutoCheckDesc: string;
  stOtaBeta: string;
  stOtaBetaDesc: string;
  stOtaWifiOnly: string;
  stOtaWifiOnlyDesc: string;
  stServerTitle: string;
  stServerUnpaired: string;
  stDeviceNamePrefix: string;
  stHostFpPrefix: string;
  stDeviceIdPrefix: string;
  stLanDirect: string;
  stLanDirectDesc: string;
  stSrflx: string;
  stSrflxDesc: string;
  stKeepaliveTitle: string;
  stKeepaliveDesc: string;
  stKeepaliveAlwaysNote: string;
  stKeepaliveHintSuffix: string;
  stVersionDiagTitle: string;
  stVersionLine: string;
  stProtocolLine: string;
  stDiagLog: string;
  stDiagLogDesc: string;
  stDemoData: string;
  stDemoDataDesc: string;
  pairScannedWritten: string;
  pairScannedWriteFailed: string;
  pairInviteFilledV2: string;
  pairClipboardReadFailed: string;
  pairNeedInviteFirst: string;
  pairVersionUnsupported: string;
  pairClipboardCleared: string;
  pairClipboardClearFailed: string;
  pairCodePrefix: string;
  pairTitle: string;
  pairDeviceNamePrefix: string;
  pairScanning: string;
  pairScanQr: string;
  pairContentLabel: string;
  pairPasteNoAuth: string;
  pairBusy: string;
  pairStart: string;
  pairPasteHint: string;
  pairCodeSectionTitle: string;
  pairCodeSectionDesc: string;
  pairCodePlaceholder: string;
  pairCodeNeedV2: string;
  pairGuideTitle: string;
  pairGuideBody: string;
  pairClearClipboard: string;
  pairWaitingHost: string;
  pairWaitingTimeoutNote: string;
  pairSasCheck: string;
  pairLocalConfirmHint: string;
  pairHostFpPrefix: string;
  pairSasMismatchWarn: string;
  pairSasMismatch: string;
  pairSasMatch: string;
  pairConfirming: string;
  pairSuccess: string;
  pairSuccessDesc1: string;
  pairSuccessDesc2: string;
  pairGoList: string;
  pairFailedRetryHint: string;
  detailTitle: string;
  detailNoSession: string;
  /** 会话详情头部主题行兜底（title 为空/加载中/无会话时显示）。 */
  detailSessionFallback: string;
  detailLoadingHistory: string;
  detailPickLimit: string;
  detailImageOverLimit: string;
  detailTtsPaused: string;
  detailTtsSpeaking: string;
  detailPendingPrefix: string;
  detailPendingNote: string;
  detailBigPreviewHint: string;
  detailSendImage: string;
  lastOnlinePrefix: string;
  lastOnlineWrapped: string;
  errInvalidArgument: string;
  errAuthFailed: string;
  errNotFound: string;
  errConflict: string;
  errTooLarge: string;
  errRateLimited: string;
  errPeerOffline: string;
  errTimeout: string;
  errInputRequired: string;
  errVoiceUnavailable: string;
  errGatewayRestarted: string;
  errVersionUnsupported: string;
  errSuiteUnsupported: string;
  errHostFingerprintMismatch: string;
  errPairingExpired: string;
  errPairingBadProof: string;
  errPairingAttemptsExhausted: string;
  errHostHelloTimeout: string;
  errPairingUsed: string;
  errSeqReplayed: string;
  errAeadAuthFailed: string;
  errRekeyRequired: string;
  errFailedCode: string;
  pairCodeOnlyDigits: string;
  pairCodeLength: string;
  pairBadQrFields: string;
  pairTooLarge: string;
  pairQrExpired: string;
  pairInviteV2BadFields: string;
  pairHostFpMismatch: string;
  pairSuiteUnsupported: string;
  pairMhfUnsupported: string;
  pairEmbeddedCodeBad: string;
  pairEmptyPayload: string;
  pairNotJson: string;
  pairNotDsh: string;
  pairNotCodeInvite: string;
  pairClipboardEmpty: string;
  pairFilledButPrefix: string;
  pairCheckRetrySuffix: string;
  pairFilledTapStart: string;
  pairNeedInviteFirstShort: string;
  pairDirectQrNoCode: string;
  pairCodeMismatch: string;
  pairEnterCode: string;
  pairCodeEightDigits: string;
  pairScanCancelled: string;
  pairScanServiceError: string;
  pairScanParamError: string;
  pairScanFailedCode: string;
  pairScanFailed: string;
  pairScanEmpty: string;
  pairFailShort: string;
  pairBadErrorFrame: string;
  pairCodeWrongProof: string;
  pairUnsupportedVersionPrefix: string;
  pakeErrConfirmFailed: string;
  pakeErrRemaining: string;
  pakeErrAttemptsExhausted: string;
  pakeErrExpired: string;
  pakeErrSuperseded: string;
  pakeErrNotFound: string;
  pakeErrUsed: string;
  pakeErrState: string;
  pakeErrSchemaInvalid: string;
  pakeErrFailed: string;
  pakeErrUnavailable: string;
  pakeErrGeneric: string;
  listTimeoutRetrying: string;
  listTimeoutRetryHint: string;
  listRateLimitedRetrying: string;
  listRateLimitedRetryHint: string;
  stLoadSettingsFailed: string;
  errConfirmFailed: string;
  errSavedCredentialInvalid: string;
  errDeviceKeyUnavailable: string;
  errConnectRetry: string;
  errPcNotConnected: string;
  errLoadFailed: string;
  errNewSessionFailed: string;
  errHistoryLoadFailed: string;
  errContentEmpty: string;
  errPcNotConnectedRetry: string;
  errTooManyImages: string;
  errImageTooLarge: string;
  errImagesTotalTooLarge: string;
  errImageDataGone: string;
  errMessageContentGone: string;
  errPcNotConnectedImage: string;
  errImageReadFailed: string;
  demoSessionReview: string;
  demoSessionBuild: string;
  demoWorkspace: string;
  demoMessageProgress: string;
  demoReplySummary: string;
  ttsOfflineFailCode: string;
  ttsInitUnavailable: string;
  ttsNotInitialized: string;
  ttsReadFailed: string;
  ttsPauseFailed: string;
  ttsResumeFailed: string;
  stStatsTitle: string;
  stStatsDesc: string;
  stStatsNote: string;
  stStatsApiLabel: string;
  stStatsApiDesc: string;
  stStatsApiSave: string;
  stStatsApiSaved: string;
  stStatsApiInvalid: string;
  stStatsResetLabel: string;
  stStatsResetDone: string;
  stStatsResetFailed: string;
  stFeedbackTitle: string;
  stFeedbackDesc: string;
  stFeedbackButton: string;
  fbPageTitle: string;
  fbPrivacyNote: string;
  fbTypeLabel: string;
  fbTypeBug: string;
  fbTypeFeature: string;
  fbTypeOther: string;
  fbContentLabel: string;
  fbContentPlaceholder: string;
  fbContentCount: string;
  fbContactLabel: string;
  fbContactPlaceholder: string;
  fbAttachmentsLabel: string;
  fbPickImage: string;
  fbRemoveImage: string;
  fbSubmit: string;
  fbSubmitting: string;
  fbUploading: string;
  fbSuccess: string;
  fbMyTitle: string;
  fbMyEmpty: string;
  fbMyRefreshAll: string;
  fbMyQuery: string;
  fbMyQuerying: string;
  fbMyStatusNew: string;
  fbMyStatusTriaged: string;
  fbMyStatusReplied: string;
  fbMyStatusClosed: string;
  fbMyStatusSpam: string;
  fbMyStatusUnknown: string;
  fbMyReplyLabel: string;
  fbMyCreatedAt: string;
  fbMyUpdatedAt: string;
  fbMyRepliedAt: string;
  fbMyQueryFailed: string;
  fbDelete: string;
  fbDeleteTitle: string;
  fbDeleteConfirm: string;
  fbDeleteDone: string;
  fbErrContent: string;
  fbErrType: string;
  fbErrContact: string;
  fbErrTooMany: string;
  fbErrImageSize: string;
  fbErrAnon: string;
  fbErrNetwork: string;
  fbErrRateLimited: string;
  fbErrMedia: string;
  fbErrNotFound: string;
  fbErrInvalid: string;
  fbErrServer: string;
  fbErrBadResponse: string;
  fbErrUnknown: string;
  fbErrUploadPrefix: string;
  fbErrQueryPrefix: string;
  // 0.4.0 首启隐私政策弹窗（四语言；摘要 + 全文链接 + 同意/不同意退出）。
  privacyTitle: string;
  privacyBody: string;
  privacyLinkText: string;
  privacyAgree: string;
  privacyDecline: string;
}

export const UI_TEXTS_ZH_HANS: UiTexts = {
  privacyTitle: "隐私政策",
  privacyBody: "欢迎使用 DSH手控。使用前请阅读并同意《隐私政策》：\n\n· 配对与会话数据经端到端加密传输，本机不存储会话正文以外的敏感信息；\n· 统计与反馈功能默认关闭，仅在您显式开启后匿名上报；\n· 隐私政策全文（含数据收集范围与您的权利）见下方链接。",
  privacyLinkText: "《隐私政策》全文（dshplug.cn/privacy.html）",
  privacyAgree: "同意并继续",
  privacyDecline: "不同意退出",
  appBack: "返回",
  appCancel: "取消",
  appRetry: "重试",
  appRefresh: "刷新",
  appLater: "稍后",
  appGotIt: "知道了",
  appClear: "清空",
  appClearAction: "清除",
  appDelete: "删除",
  appArchive: "归档",
  appArchived: "已归档",
  appPin: "置顶",
  appUnpin: "取消置顶",
  pinnedSection: "置顶",
  sessionDragHint: "长按会话拖动排序；左滑可置顶",
  sessionPinnedToast: "已置顶",
  sessionUnpinnedToast: "已取消置顶",
  sessionDragging: "拖动中",
  sessionListDiffTitle: "会话列表局部刷新（实验）",
  sessionListDiffDesc: "默认关闭；开启后仅更新有变化的会话卡片，关闭即回退整表刷新（仅本机，不改电脑端与协议）",
  pinArchived: "该会话已归档，无法置顶",
  pinFailed: "置顶失败，请稍后重试",
  unpinFailed: "取消置顶失败，请稍后重试",
  pinLocalOnlyHint: "电脑端版本较旧，置顶仅在本机生效",
  appSettings: "设置",
  appPair: "配对",
  appAll: "全部",
  parenOpen: "（",
  parenClose: "）",
  appearanceTitle: "外观模式",
  appearanceDesc: "选择浅色/深色/跟随系统；切换即时生效，无需重启。",
  portraitLockTitle: "锁定竖屏",
  portraitLockDesc: "开启后锁定屏幕为竖屏；关闭后恢复跟随系统，可旋转屏幕。",
  appearanceLight: "浅色",
  appearanceDark: "深色",
  appearanceSystem: "跟随系统",
  appearanceAppliedLight: "外观已切换：浅色",
  appearanceAppliedDark: "外观已切换：深色",
  appearanceAppliedSystem: "外观已切换：跟随系统",
  workspaceDefault: "默认工作区",
  sectionGeneral: "通用",
  sectionVoice: "语音",
  sectionUpdate: "更新",
  sectionConnection: "连接",
  sectionAbout: "关于",
  langTitle: "语言",
  langDesc: "选择界面显示语言；切换即时生效，无需重启。",
  langSystem: "跟随系统",
  langZhHans: "简体中文",
  langZhTw: "繁體中文",
  langEn: "English",
  langKo: "한국어",
  langCurrentPrefix: "当前：",
  langCurrentSystemPrefix: "当前（跟随系统）：",
  composerPlaceholder: "输入消息…",
  composerImage: "图片",
  composerSend: "发送",
  msgReply: "回复",
  composerTooLong: "内容超过 32 KiB 上限，请删减后再发送",
  quoteDoneHint: "已引用到输入框",
  quoteAppendedHint: "已追加引用（保留原有草稿）",
  quoteTruncatedHint: "该消息已截断，仅引用当前可用正文",
  draftTooLongHint: "草稿过长，仅保存前 256 KiB",
  voiceSendModeTitle: "语音发送方式",
  voiceSendModeHold: "按住说话",
  voiceSendModeTap: "按一下说话",
  voiceTapStopLabel: "再按一下发送",
  voiceBtnIdle: "语音",
  voiceBtnA11y: "按住说话",
  voiceBtnSend: "松开发送",
  voiceBtnCancel: "松开取消",
  voiceBtnTranscribing: "转写中…",
  voiceRecordHint: "松开发送，上滑取消",
  voiceTapRecordHint: "再按一下语音按钮停止并发送",
  voiceCancelHint: "松开取消",
  voiceTranscribingDetail: "转写中…（音频经 E2E 发送到电脑端本机 SenseVoice，不保存到本机）",
  voiceAutoSendHint: "转写后自动发送；需编辑可改发文字",
  voicePermissionNote: "权限说明：仅用于录制语音转写音频；音频经端到端加密发送到你的电脑端转写，不保存到相册/本地文件。",
  voiceEmptyResult: "未识别到语音内容，请重试",
  voicePermissionDenied: "未授予麦克风，语音入口不可用；文字/图片仍可使用",
  voiceStartFailed: "录音启动失败（设备/权限限制）",
  voiceEmptyCapture: "未采集到音频数据（麦克风未返回数据），请重试",
  voiceTooShort: "按住时间过短，请长按说话后松开",
  voiceCancelled: "已取消录音",
  voiceTranscribeOffline: "电脑端离线或尚未配对，无法转写；请重连/配对后重试",
  voiceTranscribeTimeout: "转写超时，请重试；也可改用文字输入",
  voiceTranscribeUnavailable: "电脑端语音转写不可用，请重试或改用文字输入",
  voiceTranscribeFailed: "转写失败，请重试；也可改用文字输入",
  voiceBlockedReadonly: "已归档会话仅可查看历史，请在电脑端取消归档后再发送",
  voiceBlockedUnavailable: "当前会话不可发送语音",
  voiceTranscribeAuthFailed: "设备认证失败，请重新配对",
  voiceTranscribeRateLimited: "请求过于频繁，请稍后再试",
  voiceTranscribeGatewayRestarted: "网关已重启，请重试",
  voiceTranscribeFailedCode: "操作失败（{code}），请重试；也可改用文字输入",
  pickerFailed: "取图失败",
  pickerProcessing: "处理中…",
  pickerChoose: "选择图片",
  msgStateSending: "发送中…",
  msgStateSubmitted: "已提交",
  msgStateProcessing: "处理中…",
  msgStateReplied: "已回复",
  msgStateInputRequired: "需回 PC 处理",
  msgStateTimeout: "超时",
  msgStateFailed: "失败",
  msgStateCancelled: "已取消",
  msgImage: "图片",
  msgImageHistorySuffix: "（历史仅显示数量）",
  msgTruncated: "内容过长，已截断显示",
  msgInterrupted: "该回复被中断",
  msgCloseImage: "点击关闭大图",
  msgRetry: "重试",
  msgRetryTimeoutNote: "超时（同一 requestId 重试）",
  msgRetryFailedNote: "失败（同一 requestId 重试）",
  msgReadAloud: "朗读",
  msgStop: "停止",
  msgAutoReadOn: "自动朗读已开启",
  msgPaused: "已暂停",
  msgSpeaking: "朗读中",
  senderSelf: "我",
  senderDsh: "DSH",
  senderSystem: "系统",
  timeJustNow: "刚刚",
  timeMinutesAgo: "{n}分钟前",
  timeHoursAgo: "{n}小时前",
  newMessages: "有新消息",
  backToBottom: "回到底部",
  noMessages: "暂无消息",
  olderNoMore: "已到最早",
  olderLoading: "正在加载更早…",
  olderHint: "上滑加载更早消息",
  chatPullRefresh: "上拉刷新",
  chatReleaseRefresh: "松开刷新",
  chatRefreshing: "正在刷新…",
  chatRefreshFailed: "刷新失败，请重试",
  pendingInputRequired: "需回电脑处理（智能体在等待 PC 端输入，手机不代答）",
  pendingSendFailed: "发送失败：可重试（同一 requestId 幂等）",
  pendingTimeout: "等待超时：可重试或刷新历史，不会自动重复提交",
  pendingProcessing: "处理中…",
  pendingSubmitted: "已提交，等待回复…",
  pendingSending: "发送中…",
  sessionStatusRunning: "运行中",
  sessionStatusIdle: "空闲",
  countTotal: "共 {n} 条",
  countItems: "{n} 条",
  phoneWorkspace: "手机端",
  groupExpanded: "已展开",
  groupRecentPreview: "最近 {n} 条",
  groupCollapse: "收起",
  groupExpandAll: "展开全部({n})",
  groupUngrouped: "未分组",
  lastActivePrefix: "最后活动：",
  generatingNow: "● 正在生成",
  listDemoBanner: "演示数据（占位，仅用于界面预览，不是真实会话）",
  listUnpairedTitle: "尚未配对电脑端",
  listUnpairedDesc: "请在电脑端 DSH 生成一次性二维码（仅本机回环显示），把二维码内容粘贴到配对页并确认 SAS。",
  listGoPair: "去配对",
  listPcOffline: "电脑端离线",
  listConnectingPc: "正在连接电脑端",
  listRelayNoQueue: "中继不排队消息；连接恢复后请刷新会话列表，不会自动重发未确认请求。",
  listCachedOfflineHint: "离线/连接中，显示上次列表",
  listReconnect: "重新连接",
  listNewSession: "新建会话",
  listSearchPlaceholder: "搜索会话标题（空格分隔多关键词，回车搜索）",
  listGoSettings: "去设置",
  listLoadFailedHint: "会话列表尚未加载成功，请点击“刷新”重试（不会显示为“暂无会话”）。",
  listLoadMore: "加载更多",
  filtersHidden: "已隐藏全部会话，请在设置中打开“显示未归档会话”或“显示已归档会话”",
  noMatchPrefix: "没有匹配“",
  noMatchSuffix: "”的会话",
  archiveUnavailableArchived: "电脑端未提供归档状态，无法显示已归档会话",
  archiveUnavailableActive: "电脑端未提供归档状态，已归档会话可能未正确隐藏",
  legacyScopeUnsupported: "电脑端网关版本较旧，不支持按会话范围筛选，请升级电脑端后重试",
  legacySearchUnsupported: "电脑端网关版本较旧，不支持按标题搜索，请升级电脑端后重试",
  allHidden: "会话已全部在本机隐藏，可在设置中的“已隐藏的会话”恢复",
  scopeEmpty: "当前范围内暂无会话",
  noSessions: "暂无会话",
  noDemoData: "无演示数据",
  pullUpdate: "下拉更新",
  pullRelease: "松开更新",
  pullRefreshing: "正在更新…",
  pullFailed: "更新失败，请重试",
  hideToast: "仅在本机隐藏，可从设置恢复",
  restoreToast: "已恢复显示",
  archiveConfirmTitle: "归档会话",
  archiveConfirmText: "归档后电脑端也将归档（只读）",
  archiveSuccess: "已归档，电脑端同步归档",
  alreadyArchived: "该会话已归档",
  archiveBusy: "正在归档，请稍候",
  archiveLegacy: "电脑端网关版本较旧，不支持归档，请升级电脑端后重试",
  archiveFailed: "归档失败，请稍后重试",
  archNotFound: "会话不存在或已被隐藏",
  archConflict: "会话正在运行，无法归档，请稍后再试",
  archForbidden: "该会话不可归档（子代理会话请在电脑端处理）",
  archPeerOffline: "电脑端离线，无法归档",
  archTimeout: "归档请求超时，请稍后重试",
  archRateLimited: "请求过于频繁，请稍后再试",
  archPrecheckPeerOffline: "电脑端离线",
  sessionUnreadable: "该会话不可读（可能是子代理会话），请在电脑端查看",
  archivedReadonly: "已归档会话仅可查看历史，请在电脑端取消归档后再发送",
  scopeAll: "全部",
  scopePhone: "仅手机端",
  scopePc: "仅电脑端",
  keepaliveLabelOff: "关",
  keepaliveLabelHours: "12小时",
  keepaliveLabelDays: "24小时",
  keepaliveLabelWeeks: "7天",
  keepaliveLabelAlways: "永久",
  connGreen: "已连接",
  connE2eReady: "端到端加密已就绪",
  connE2eNotReady: "端到端加密未就绪",
  connRed: "电脑端离线",
  connReconnecting: "重连中…",
  connHandshaking: "握手中…",
  connConnecting: "正在连接…",
  connDisconnectedWithLast: "未连接（上次在线 {time}）",
  connDisconnected: "未连接",
  transportDirectLan: "局域网直连",
  transportDirectRemote: "跨网直连",
  transportRelay: "中继连接",
  soundTitle: "新消息提示音",
  soundDesc: "收到新回复时播放短提示音（当前会话与非当前会话均生效；短滴声与自动朗读分开，可并存）；仅前台播放，后台/息屏不保证发声。",
  fastPairingTitle: "快速配对（自动确认 SAS）",
  fastPairingDesc: "扫码/粘贴提交后自动确认 SAS，跳过人工核对；仅可信环境使用。",
  pairTimeoutMessage: "配对超时：请在 2 分钟内确认配对；请重新生成二维码后重试",
  pairCountdown: "请在 {n} 秒内确认配对（超时请重新生成二维码）",
  pairFailPrefix: "配对失败：",
  pairFailRetry: "配对失败：请重试",
  stFreqLaunch: "每次启动",
  stFreqDaily: "每天",
  stFreqWeekly: "每周",
  stFreqOff: "关闭",
  stRestoreAllTitle: "恢复全部已隐藏会话",
  stRestoreAllDesc: "将把本机隐藏的全部会话恢复到列表中（仅本机操作，不影响电脑端）。",
  stRestoreAllDone: "已恢复全部已隐藏的会话",
  stOnlineVoiceTitle: "在线语音识别（未配置）",
  stOnlineVoiceDesc: "音频将离开设备，发送至所配置的在线识别服务。当前未配置在线引擎，开关保持关闭；请先在后续版本中配置服务后再开启。",
  stOnlineTtsTitle: "在线语音合成（未配置）",
  stOnlineTtsDesc: "待朗读文本将离开设备，发送至所配置的在线 TTS 服务。默认关闭；当前未配置在线 TTS，开关保持关闭。",
  stUnpairTitle: "解除配对",
  stUnpairDesc: "将删除本机 relay token 与 HUKS 设备密钥；之后需在电脑端重新生成二维码配对。",
  stUnpairDone: "已解除配对",
  stRotateTitle: "轮换密钥",
  stRotateDesc: "将删除 HUKS 中不可导出的设备静态密钥并解除配对，需要重新配对（新密钥）。",
  stRotateDone: "设备密钥已轮换，请重新配对",
  stClearDataTitle: "清除本地数据",
  stClearDataDesc: "将清除本机以下数据：\n• 配对信息：中继令牌、设备密钥、配对元数据、待确认请求\n• 全部设置与偏好（含匿名统计开关、界面语言、外观、语音/更新/直连设置；更新安装 ID 会重新生成）\n• 本机会话记录：输入草稿、隐藏会话、已读位点、置顶/排序与置顶同步元数据，以及内存中的会话列表与消息\n• 隐私数据：匿名统计标识及上报去抖状态、反馈草稿、加密保存的本机反馈回执及其密钥\n\n不会清除：电脑端（PC Host）的会话、归档与工作区数据；已提交到 DSHPlug 服务端的统计与反馈数据；其他应用、账号或服务器的数据。如需删除服务端数据，请按隐私说明联系开发者。",
  stClearDataDone: "本地数据已清除",
  stNewVersionDialogTitle: "发现新版本 v{version}",
  stSizeLabel: "大小：{size}",
  stStageADialogNote: "阶段A：前往官网下载并手动安装（不自动下载/安装、不强制重启）。",
  stGoOfficial: "前往官网下载",
  stTtsUnavailable: "离线 TTS 不可用：已降级为仅显示文字",
  stTtsVoicesPrefix: "可用离线音色：",
  stTtsVoicesSep: "，",
  stTtsVoicesUnavailable: "离线音色不可用，仅显示文字",
  stTtsProbeFailed: "离线音色探测失败，仅显示文字",
  stSessionDisplayTitle: "会话列表显示",
  stShowActive: "显示未归档会话",
  stShowActiveDesc: "默认开启；关闭后列表不显示未归档会话",
  stShowArchived: "显示已归档会话",
  stShowArchivedDesc: "默认关闭；归档会话仅可查看历史，电脑端取消归档后再发送",
  stBothOffHint: "两项都关闭时会话列表显示“已隐藏全部会话”，不会误报“暂无会话”。",
  stScopeTitle: "会话范围",
  stScopeDesc: "按 workspace 归属筛选：全部（默认）/ 仅手机端 / 仅电脑端。切换后重置分页并刷新，保留标题搜索与归档显示条件。",
  stScopeTail: "。手机端为电脑上 DshMobile/phone-sessions 对应的 workspace。",
  stHiddenTitle: "已隐藏的会话",
  stHiddenDesc: "左滑“删除”仅在本机隐藏，不会改动电脑端；恢复后回到会话列表。本机只保存会话 ID 与标题。",
  stHiddenEmpty: "暂无已隐藏的会话",
  stHiddenCount: "共 {n} 条",
  stRestoreAll: "全部恢复",
  stSessionIdPrefix: "会话 ID：",
  stRestore: "恢复",
  stVoiceEngineTitle: "语音引擎",
  stVoiceEngineDesc: "默认：本机离线（按住说话 → E2E 到电脑端 → 本机 SenseVoice 转写 → 自动发送；需编辑可改发文字）",
  stVoicePcOffline: "本机离线（默认）",
  stVoicePhoneOffline: "手机端离线",
  stVoiceOnline: "在线",
  stPhoneOfflineToast: "手机端离线识别未接入（Core Speech Kit 能力探测与适配待后续版本）",
  stVoiceEngineHint: "手机端离线识别：设备支持时可选（当前未接入）；在线：未配置在线引擎，置灰并保持关闭。",
  stOnlineSwitchTitle: "在线能力开关（默认关闭）",
  stOnlineAsr: "在线语音识别",
  stOnlineAsrDesc: "未配置在线引擎（开关保持关闭，不自动降级到在线）",
  stOnlineTtsSwitch: "在线语音合成（回复朗读）",
  stOnlineTtsSwitchDesc: "未配置在线 TTS（仅端侧离线 TTS 可用）",
  stOnlineConfirmHint: "开启在线能力前必须二次确认并明示“音频/文本将离开设备”；当前未配置故不可开启。",
  stReadAloudTitle: "回复朗读（端侧离线 TTS，默认手动点读）",
  stReadAloudDesc: "自动模式：新的助手回复到达时自动朗读；失败降级为仅显示文字并提示。",
  stReadOff: "关",
  stReadManual: "手动点读",
  stReadAuto: "自动",
  stProbeTts: "检测本机离线 TTS 可用性",
  stOtaCheckTitle: "检查更新",
  stOtaTrustPending: "内部候选（更新公钥待确认）",
  stOtaCurrentVersion: "当前版本：v{version}（{code}）",
  stOtaTrustPendingHint: "当前为内部候选版本：正式更新公钥待确认，在线检查更新会失败并提示；不会误报“已是最新版本”。",
  stOtaNotChecked: "尚未检查更新",
  stOtaLastCheck: "上次检查：{time}",
  stOtaNewVersion: "发现新版本 v{version}（{code}）",
  stOtaChannelSize: "渠道：{channel} · 大小：{size}",
  stOtaChannelBeta: "内测渠道",
  stOtaChannelStable: "稳定渠道",
  stOtaReleaseNotes: "更新说明",
  stOtaCompat: "兼容要求：电脑端网关 ≥ v{minGateway}；协议 app {app} / 网关 {gw}",
  stOtaStageANote: "阶段A：仅提示新版本并跳转官网下载页，由你手动下载并经系统确认安装；不自动下载/安装、不强制重启。",
  stOtaChecking: "正在检查更新…",
  stOtaOfficialManual: "官网手动下载",
  stOtaOfficialUrl: "官网下载页地址：{url}（可能尚未上线；如打不开请稍后重试）",
  stOtaAutoCheck: "自动检查更新",
  stOtaAutoCheckDesc: "默认每天检查一次；启动后延迟检查，可在下方修改频率（失败不打扰，仅在卡片显示原因）。",
  stOtaBeta: "内测渠道",
  stOtaBetaDesc: "开启后可收到内测版本更新",
  stOtaWifiOnly: "仅 Wi-Fi 下载",
  stOtaWifiOnlyDesc: "开启后仅在连接 Wi-Fi 时下载更新（建议开启）；阶段A仅检查清单，不下载安装包，该开关用于后续下载策略",
  stServerTitle: "服务器地址（配对后只读，改地址需重新配对）",
  stServerUnpaired: "未配对（无服务器地址）",
  stDeviceNamePrefix: "本机设备名：",
  stHostFpPrefix: "PC 指纹：",
  stDeviceIdPrefix: "设备 ID：",
  stLanDirect: "局域网直连",
  stLanDirectDesc: "与电脑端同处一个局域网时，自动优先走局域网直连传输（更省流量、延迟更低）；探测失败自动回退中继，不影响使用。未配对时不生效。",
  stSrflx: "跨网直连",
  stSrflxDesc: "电脑不在同一局域网时，通过 STUN 探测自动尝试跨网打洞直连（更省流量、延迟更低）；探测失败自动回退中继，不影响使用。需同时开启“局域网直连”；未配对时不生效。",
  stKeepaliveTitle: "连接保活",
  stKeepaliveDesc: "保活=「自动重连 + 周期探测」的持续时间上限，不等于保证在线；息屏期如实显示“上次在线”。",
  stKeepaliveAlwaysNote: "永久档：息屏/断网恢复后将持续自动重连并按 5 分钟节奏探测（连接尝试即探测，不发多余应用帧），可能增加耗电与流量。",
  stKeepaliveHintSuffix: "档为最高档；未选择档位时保持现状（前台事件驱动退避重连）。",
  stVersionDiagTitle: "版本与诊断",
  stVersionLine: "DSH手控 {version}（bundleName show.trae.dshmobile）",
  stProtocolLine: "协议 v1 / 套件 x25519-hkdf-sha256-aes256gcm-v1",
  stDiagLog: "脱敏诊断日志",
  stDiagLogDesc: "仅记录事件/错误码/字节数；不记录 token、正文、图片、音频、配对秘密",
  stDemoData: "本地演示数据（占位，仅 UI 预览）",
  stDemoDataDesc: "开启后会话列表显示“演示数据”标记，不代表真实会话",
  pairScannedWritten: "已识别配对内容并填入输入框；完整内容已写入系统剪贴板。配对完成后可清空剪贴板，勿转发或截图。",
  pairScannedWriteFailed: "已识别配对内容并填入输入框，但写入系统剪贴板失败；可直接提交，或稍后重试扫码/手动粘贴。",
  pairInviteFilledV2: "已填入 v2 配对邀请，请输入电脑端显示的 8 位口令（输入满 8 位后自动提交）。",
  pairClipboardReadFailed: "读取剪贴板失败，请长按输入框使用系统粘贴",
  pairNeedInviteFirst: "请先扫描电脑端二维码或粘贴邀请 JSON；仅输入 8 位口令不会发起配对",
  pairVersionUnsupported: "配对内容版本不受支持，请升级 APP 后重试",
  pairClipboardCleared: "已清空系统剪贴板",
  pairClipboardClearFailed: "清空剪贴板失败，请手动清除",
  pairCodePrefix: "口令：",
  pairTitle: "配对电脑端",
  pairDeviceNamePrefix: "本机设备名：",
  pairScanning: "正在扫码…",
  pairScanQr: "扫描二维码",
  pairContentLabel: "配对内容（JSON）：扫码自动填入，也可粘贴/手输",
  pairPasteNoAuth: "未获得粘贴授权，请长按输入框使用系统粘贴",
  pairBusy: "配对中…",
  pairStart: "开始配对",
  pairPasteHint: "粘贴备选：没有相机或扫码失败时，点上方「粘贴」把刚复制的配对邀请 JSON 填入输入框，再点「开始配对」。粘贴内容需用户亲手触发，APP 不会后台读取剪贴板。",
  pairCodeSectionTitle: "8 位口令配对（需先扫码或粘贴邀请 JSON）",
  pairCodeSectionDesc: "电脑端二维码/邀请未内嵌口令时，输入电脑端显示的 8 位口令；输入满 8 位后自动开始配对（显示为 XXXX-XXXX）。",
  pairCodePlaceholder: "电脑端显示的 8 位口令（XXXX-XXXX）",
  pairCodeNeedV2: "请先扫描二维码或粘贴 v2 邀请 JSON；仅输入 8 位口令不会发起配对（不提供无邀请的弱模式）。",
  pairGuideTitle: "使用简介",
  pairGuideBody: "1. 电脑端发起配对，显示二维码（默认含 8 位口令，也可只给邀请 JSON 与口令）。\n2. 手机点「扫描二维码」：扫码成功后自动把完整配对内容写入系统剪贴板、填入输入框并提交配对。\n3. 二维码/邀请不含口令时，输入电脑端显示的 8 位口令（满 8 位自动提交）。\n4. 核对电脑端与手机显示的 6 位 SAS 一致后点「一致，确认配对」。\n5. 没有相机时可点「粘贴」回填剪贴板里的配对内容，再点「开始配对」。\n提示：剪贴板与输入框中的配对内容是一次性秘密，配对完成后请点「清空剪贴板」，勿转发、勿截图。",
  pairClearClipboard: "清空配对剪贴板",
  pairWaitingHost: "等待电脑端响应…",
  pairWaitingTimeoutNote: "连接建立后约 2 分钟未确认会超时，请及时在电脑端完成确认。",
  pairSasCheck: "请核对电脑端与手机显示的 6 位 SAS 是否一致",
  pairLocalConfirmHint: "本机确认门已启用：请先在电脑端一次性核对卡片确认 SAS；电脑端确认后再点「一致，确认配对」。",
  pairHostFpPrefix: "PC 指纹：",
  pairSasMismatchWarn: "若电脑端显示的 SAS 与此处不一致，请立即取消（可能存在中间人）。",
  pairSasMismatch: "不一致，取消",
  pairSasMatch: "一致，确认配对",
  pairConfirming: "已确认 SAS，等待电脑端完成配对并下发设备凭据…",
  pairSuccess: "配对成功",
  pairSuccessDesc1: "设备记录已保存；relay token 存入 Asset Store Kit（不显示、不写 Preferences）。",
  pairSuccessDesc2: "一次性配对内容仍在剪贴板中；可点「清空配对剪贴板」移除。",
  pairGoList: "进入会话列表",
  pairFailedRetryHint: "可修改上方配对内容/口令后点击“重试”，或重新生成二维码/邀请后扫码或粘贴再试。",
  detailTitle: "会话详情",
  detailNoSession: "未选择会话",
  detailSessionFallback: "会话",
  detailLoadingHistory: "加载历史…",
  detailPickLimit: "未添加图片：已达上限（最多 4 张、单张 ≤4MiB、合计 ≤8MiB）",
  detailImageOverLimit: "图片超出限制（最多 4 张、单张 ≤4MiB、合计 ≤8MiB）",
  detailTtsPaused: "朗读已暂停",
  detailTtsSpeaking: "正在朗读助手回复（离线 TTS）",
  detailPendingPrefix: "待发送图片 ",
  detailPendingNote: "（JPEG ≤2048px，已移除 EXIF/GPS）",
  detailBigPreviewHint: "大图预览（点按此处或再次点按缩略图关闭）",
  detailSendImage: "发送图片",
  lastOnlinePrefix: "上次在线 ",
  lastOnlineWrapped: "（上次在线 {time}）",
  errInvalidArgument: "请求参数不合法",
  errAuthFailed: "设备认证失败，请重新配对",
  errNotFound: "会话不存在或已被隐藏",
  errConflict: "会话忙碌或请求冲突，请稍后重试",
  errTooLarge: "内容超过大小限制",
  errRateLimited: "请求过于频繁，请稍后再试",
  errPeerOffline: "电脑端离线",
  errTimeout: "请求超时",
  errInputRequired: "需回电脑处理",
  errVoiceUnavailable: "电脑端语音转写不可用",
  errGatewayRestarted: "网关已重启，请重试",
  errVersionUnsupported: "协议版本不兼容",
  errSuiteUnsupported: "加密套件不兼容",
  errHostFingerprintMismatch: "电脑指纹不匹配，已中止配对",
  errPairingExpired: "配对已过期，请在电脑端重新生成",
  errPairingBadProof: "配对校验失败，请重试",
  errPairingAttemptsExhausted: "配对尝试次数已用尽，请重新生成",
  errHostHelloTimeout: "配对处理超时，请重新开始配对",
  errPairingUsed: "配对码已使用，请重新生成",
  errSeqReplayed: "检测到重放帧，连接已中断",
  errAeadAuthFailed: "消息认证失败",
  errRekeyRequired: "会话密钥需重新协商",
  errFailedCode: "操作失败（{code}）",
  pairCodeOnlyDigits: "口令只能包含 8 位数字（0-9）",
  pairCodeLength: "口令需为 8 位数字（当前 {n} 位）",
  pairBadQrFields: "不是有效的 DSH 配对二维码（字段缺失或格式不正确）",
  pairTooLarge: "二维码内容过长，不是 DSH 配对二维码",
  pairQrExpired: "配对二维码已过期，请在电脑端重新生成",
  pairInviteV2BadFields: "不是有效的 DSH 配对邀请（v2 字段缺失或格式不正确）",
  pairHostFpMismatch: "配对邀请的主机指纹校验失败，请重新生成",
  pairSuiteUnsupported: "配对邀请的加密套件不受支持，请升级 APP 或重新生成",
  pairMhfUnsupported: "配对邀请的口令派生参数不受支持，请升级 APP 或重新生成",
  pairEmbeddedCodeBad: "二维码内嵌口令格式不正确，请在电脑端重新生成",
  pairEmptyPayload: "未识别到配对内容，请重试或改用“粘贴 JSON”",
  pairNotJson: "不是有效的 DSH 配对二维码（内容不是 JSON）",
  pairNotDsh: "不是 DSH 配对二维码",
  pairNotCodeInvite: "不是 8 位口令配对邀请",
  pairClipboardEmpty: "剪贴板为空或读取失败，请长按输入框使用系统粘贴",
  pairFilledButPrefix: "已填入内容，但",
  pairCheckRetrySuffix: "；请检查后重试",
  pairFilledTapStart: "已填入配对内容，请点击“开始配对”提交",
  pairNeedInviteFirstShort: "请先扫码或粘贴电脑端邀请 JSON；仅输入 8 位口令不会发起配对",
  pairDirectQrNoCode: "该内容为直接配对二维码，无需输入 8 位口令，请点击“开始配对”",
  pairCodeMismatch: "输入的口令与二维码内嵌口令不一致，请重新扫码或核对口令",
  pairEnterCode: "请输入电脑端显示的 8 位口令",
  pairCodeEightDigits: "口令需为 8 位数字",
  pairScanCancelled: "已取消扫码",
  pairScanServiceError: "扫码服务异常，请重试或改用“粘贴 JSON”",
  pairScanParamError: "扫码参数异常，请重试或改用“粘贴 JSON”",
  pairScanFailedCode: "扫码失败（错误码 {code}），请重试或改用“粘贴 JSON”",
  pairScanFailed: "扫码失败，请重试或改用“粘贴 JSON”",
  pairScanEmpty: "未识别到二维码内容，请重试或改用“粘贴 JSON”",
  pairFailShort: "配对失败",
  pairBadErrorFrame: "配对失败：收到无效的配对错误消息，请在电脑端重新生成邀请",
  pairCodeWrongProof: "口令错误或电脑端身份校验失败，请核对 8 位口令后重试",
  pairUnsupportedVersionPrefix: "当前版本尚未接入",
  pakeErrConfirmFailed: "8 位口令不正确或配对校验失败，请核对电脑端显示的口令后重试",
  pakeErrRemaining: "（剩余 {n} 次尝试）",
  pakeErrAttemptsExhausted: "配对尝试次数已用尽，请在电脑端重新生成配对邀请",
  pakeErrExpired: "配对邀请已过期，请在电脑端重新生成",
  pakeErrSuperseded: "配对邀请已被新的邀请替代，请重新扫码或粘贴最新邀请",
  pakeErrNotFound: "配对邀请无效或已失效，请在电脑端重新生成",
  pakeErrUsed: "配对邀请已使用，请在电脑端重新生成",
  pakeErrState: "配对状态异常，请取消后重试",
  pakeErrSchemaInvalid: "配对消息格式不受支持，请升级 APP 或重新生成",
  pakeErrFailed: "口令配对校验失败，请核对 8 位口令后重试",
  pakeErrUnavailable: "电脑端当前未启用 8 位口令配对，请改用二维码配对",
  pakeErrGeneric: "配对失败，请在电脑端重新生成配对邀请",
  listTimeoutRetrying: "请求超时，正在重试…",
  listTimeoutRetryHint: "请求超时，请点击“刷新”重试",
  listRateLimitedRetrying: "请求过于频繁，正在重试…",
  listRateLimitedRetryHint: "请求过于频繁，请稍后点击“刷新”重试",
  stLoadSettingsFailed: "本地设置读取失败",
  errConfirmFailed: "确认失败",
  errSavedCredentialInvalid: "已保存的配对凭证缺失或无效，请重新配对",
  errDeviceKeyUnavailable: "设备密钥不可用",
  errConnectRetry: "连接失败，正在自动重试",
  errPcNotConnected: "电脑端未连接",
  errLoadFailed: "加载失败",
  errNewSessionFailed: "新建失败",
  errHistoryLoadFailed: "历史加载失败",
  errContentEmpty: "内容为空",
  errPcNotConnectedRetry: "电脑端未连接，稍后可按同一请求重试",
  errTooManyImages: "最多 4 张图片",
  errImageTooLarge: "单张图片超过 4MiB",
  errImagesTotalTooLarge: "图片合计超过 8MiB",
  errImageDataGone: "图片内容已不在内存中，请重新选择图片发送",
  errMessageContentGone: "消息内容已不可用，请重新输入",
  errPcNotConnectedImage: "电脑端未连接，暂时无法读取图片",
  errImageReadFailed: "图片读取失败",
  demoSessionReview: "演示会话：方案评审",
  demoSessionBuild: "演示会话：构建排查",
  demoWorkspace: "演示工作区",
  demoMessageProgress: "请总结一下今天的进度。",
  demoReplySummary: "**进度摘要**\\n- 已完成协议对齐\\n- 当前：图片与语音联调",
  ttsOfflineFailCode: "离线朗读失败（{code}），已降级为仅显示文字",
  ttsInitUnavailable: "本机离线 TTS 不可用，仅显示文字",
  ttsNotInitialized: "离线朗读未初始化，仅显示文字",
  ttsReadFailed: "朗读失败，已降级为仅显示文字",
  ttsPauseFailed: "暂停失败",
  ttsResumeFailed: "恢复失败",
  stStatsTitle: "匿名使用统计",
  stStatsDesc: "仅在你开启后上报：应用版本、平台、系统主版本、语言、发行渠道、匿名安装 ID 与时间；不采集地域、不采集行为。默认关闭。",
  stStatsNote: "开启后不会立即上报：满 24 小时后的首次启动或版本更新时上报一次；失败静默、不阻塞使用。",
  stStatsApiLabel: "接口地址",
  stStatsApiDesc: "自定义 DSHPlug API 地址（默认 https://dshplug.cn；仅支持 https，本机调试可用 http://127.0.0.1）。",
  stStatsApiSave: "保存地址",
  stStatsApiSaved: "接口地址已保存",
  stStatsApiInvalid: "接口地址无效：仅支持 https（本机调试可用 http://127.0.0.1 或 http://localhost）",
  stStatsResetLabel: "重置匿名统计标识",
  stStatsResetDone: "匿名统计标识已重置；统计开关保持当前设置；下次上报使用新标识",
  stStatsResetFailed: "重置失败，请稍后重试",
  stFeedbackTitle: "用户反馈",
  stFeedbackDesc: "提交问题、建议或其他反馈；仅在 App 内提交，不会公开。",
  stFeedbackButton: "打开用户反馈",
  fbPageTitle: "用户反馈",
  fbPrivacyNote: "说明：反馈内容仅用于改进 DSH手控，不会公开。提交时会联网上传你填写的正文、可选联系方式与所选图片（服务端会去除图片元数据）；图片经系统选择器选取，不申请相册权限。请勿填写密码、密钥等敏感信息。",
  fbTypeLabel: "反馈类型",
  fbTypeBug: "问题反馈",
  fbTypeFeature: "功能建议",
  fbTypeOther: "其他",
  fbContentLabel: "反馈内容（5–2000 字）",
  fbContentPlaceholder: "请描述你遇到的问题或建议…",
  fbContentCount: "{n}/2000",
  fbContactLabel: "联系方式（选填，最多 120 字符）",
  fbContactPlaceholder: "邮箱或其他联系方式",
  fbAttachmentsLabel: "图片附件（最多 3 张，每张不超过 5 MB）",
  fbPickImage: "选择图片",
  fbRemoveImage: "移除",
  fbSubmit: "提交反馈",
  fbSubmitting: "提交中…",
  fbUploading: "正在上传图片 {n}/{total}…",
  fbSuccess: "反馈已提交，编号 {id}；可在「我的反馈」查看状态与回复。",
  fbMyTitle: "我的反馈",
  fbMyEmpty: "暂无反馈记录",
  fbMyRefreshAll: "刷新全部状态",
  fbMyQuery: "查询状态",
  fbMyQuerying: "查询中…",
  fbMyStatusNew: "待处理",
  fbMyStatusTriaged: "已分拣",
  fbMyStatusReplied: "已回复",
  fbMyStatusClosed: "已关闭",
  fbMyStatusSpam: "垃圾信息",
  fbMyStatusUnknown: "未知状态",
  fbMyReplyLabel: "回复：",
  fbMyCreatedAt: "提交时间：{time}",
  fbMyUpdatedAt: "更新时间：{time}",
  fbMyRepliedAt: "回复时间：{time}",
  fbMyQueryFailed: "状态查询失败",
  fbDelete: "删除本机记录",
  fbDeleteTitle: "删除本机反馈回执",
  fbDeleteConfirm: "仅删除本机反馈回执，不影响已提交到服务端的反馈。删除后本机不再保留该回执与状态查询凭据；如需删除服务端数据，请按隐私说明中的联系方式联系开发者。",
  fbDeleteDone: "本机反馈回执已删除",
  fbErrContent: "反馈内容需为 5–2000 字",
  fbErrType: "请选择反馈类型",
  fbErrContact: "联系方式不能超过 120 字符",
  fbErrTooMany: "最多 3 张图片",
  fbErrImageSize: "单张图片不能超过 5 MB",
  fbErrAnon: "匿名标识不可用，请重启应用后再试",
  fbErrNetwork: "网络不可用或连接超时，草稿已保留，可稍后重试",
  fbErrRateLimited: "请求过于频繁，请在 {sec} 秒后重试；草稿已保留",
  fbErrMedia: "图片格式不受支持，请更换图片",
  fbErrNotFound: "反馈不存在或校验失败",
  fbErrInvalid: "提交内容不符合要求，请检查后重试",
  fbErrServer: "服务暂时不可用，请稍后重试；草稿已保留",
  fbErrBadResponse: "服务返回异常，请稍后重试；草稿已保留",
  fbErrUnknown: "提交失败（{code}）；草稿已保留",
  fbErrUploadPrefix: "上传图片失败：",
  fbErrQueryPrefix: "状态查询失败：",
};

export const UI_TEXTS_ZH_TW: UiTexts = {
  privacyTitle: "隱私政策",
  privacyBody: "歡迎使用 DSH手控。使用前請閱讀並同意《隱私政策》：\n\n· 配對與會話資料經端對端加密傳輸，本機不儲存會話內文以外的敏感資訊；\n· 統計與回饋功能預設關閉，僅在您明確開啟後匿名上報；\n· 隱私政策全文（含資料蒐集範圍與您的權利）見下方連結。",
  privacyLinkText: "《隱私政策》全文（dshplug.cn/privacy.html）",
  privacyAgree: "同意並繼續",
  privacyDecline: "不同意退出",
  appBack: "返回",
  appCancel: "取消",
  appRetry: "重試",
  appRefresh: "重新整理",
  appLater: "稍後",
  appGotIt: "知道了",
  appClear: "清除",
  appClearAction: "清除",
  appDelete: "刪除",
  appArchive: "封存",
  appArchived: "已封存",
  appPin: "置頂",
  appUnpin: "取消置頂",
  pinnedSection: "置頂",
  sessionDragHint: "長按會話拖曳排序；左滑可置頂",
  sessionPinnedToast: "已置頂",
  sessionUnpinnedToast: "已取消置頂",
  sessionDragging: "拖曳中",
  sessionListDiffTitle: "會話列表局部刷新（實驗）",
  sessionListDiffDesc: "預設關閉；開啟後僅更新有變化的會話卡片，關閉即回退整表刷新（僅本機，不改電腦端與協定）",
  pinArchived: "該會話已封存，無法置頂",
  pinFailed: "置頂失敗，請稍後重試",
  unpinFailed: "取消置頂失敗，請稍後重試",
  pinLocalOnlyHint: "電腦端版本較舊，置頂僅在本機生效",
  appSettings: "設定",
  appPair: "配對",
  appAll: "全部",
  parenOpen: "（",
  parenClose: "）",
  appearanceTitle: "外觀模式",
  appearanceDesc: "選擇淺色/深色/跟隨系統；切換即時生效，無需重新啟動。",
  portraitLockTitle: "鎖定直向",
  portraitLockDesc: "開啟後將螢幕鎖定為直向；關閉後恢復跟隨系統，可旋轉螢幕。",
  appearanceLight: "淺色",
  appearanceDark: "深色",
  appearanceSystem: "跟隨系統",
  appearanceAppliedLight: "外觀已切換：淺色",
  appearanceAppliedDark: "外觀已切換：深色",
  appearanceAppliedSystem: "外觀已切換：跟隨系統",
  workspaceDefault: "預設工作區",
  sectionGeneral: "通用",
  sectionVoice: "語音",
  sectionUpdate: "更新",
  sectionConnection: "連線",
  sectionAbout: "關於",
  langTitle: "語言",
  langDesc: "選擇介面顯示語言；切換即時生效，無需重新啟動。",
  langSystem: "跟隨系統",
  langZhHans: "簡體中文",
  langZhTw: "繁體中文",
  langEn: "English",
  langKo: "한국어",
  langCurrentPrefix: "目前：",
  langCurrentSystemPrefix: "目前（跟隨系統）：",
  composerPlaceholder: "輸入訊息…",
  composerImage: "圖片",
  composerSend: "傳送",
  msgReply: "回覆",
  composerTooLong: "內容超過 32 KiB 上限，請刪減後再傳送",
  quoteDoneHint: "已引用至輸入框",
  quoteAppendedHint: "已附加引用（保留原有草稿）",
  quoteTruncatedHint: "該訊息已截斷，僅引用目前可用正文",
  draftTooLongHint: "草稿過長，僅儲存前 256 KiB",
  voiceSendModeTitle: "語音傳送方式",
  voiceSendModeHold: "按住說話",
  voiceSendModeTap: "按一下說話",
  voiceTapStopLabel: "再按一下傳送",
  voiceBtnIdle: "語音",
  voiceBtnA11y: "按住說話",
  voiceBtnSend: "鬆開發送",
  voiceBtnCancel: "鬆開取消",
  voiceBtnTranscribing: "轉寫中…",
  voiceRecordHint: "鬆開發送，上滑取消",
  voiceTapRecordHint: "再按一下語音按鈕停止並傳送",
  voiceCancelHint: "鬆開取消",
  voiceTranscribingDetail: "轉寫中…（音訊經 E2E 傳送到電腦端本機 SenseVoice，不儲存到本機）",
  voiceAutoSendHint: "轉寫後自動傳送；需編輯可改發文字",
  voicePermissionNote: "權限說明：僅用於錄製語音轉寫音訊；音訊經端對端加密傳送到你的電腦端轉寫，不儲存到相簿/本機檔案。",
  voiceEmptyResult: "未識別到語音內容，請重試",
  voicePermissionDenied: "未授予麥克風，語音入口不可用；文字/圖片仍可使用",
  voiceStartFailed: "錄音啟動失敗（裝置/權限限制）",
  voiceEmptyCapture: "未擷取到音訊資料（麥克風未回傳資料），請重試",
  voiceTooShort: "按住時間過短，請長按說話後鬆開",
  voiceCancelled: "已取消錄音",
  voiceTranscribeOffline: "電腦端離線或尚未配對，無法轉寫；請重連/配對後重試",
  voiceTranscribeTimeout: "轉寫逾時，請重試；也可改用文字輸入",
  voiceTranscribeUnavailable: "電腦端語音轉寫不可用，請重試或改用文字輸入",
  voiceTranscribeFailed: "轉寫失敗，請重試；也可改用文字輸入",
  voiceBlockedReadonly: "已封存會話僅可檢視歷史，請在電腦端取消封存後再傳送",
  voiceBlockedUnavailable: "目前會話不可傳送語音",
  voiceTranscribeAuthFailed: "裝置認證失敗，請重新配對",
  voiceTranscribeRateLimited: "請求過於頻繁，請稍後再試",
  voiceTranscribeGatewayRestarted: "閘道已重新啟動，請重試",
  voiceTranscribeFailedCode: "操作失敗（{code}），請重試；也可改用文字輸入",
  pickerFailed: "取圖失敗",
  pickerProcessing: "處理中…",
  pickerChoose: "選擇圖片",
  msgStateSending: "傳送中…",
  msgStateSubmitted: "已提交",
  msgStateProcessing: "處理中…",
  msgStateReplied: "已回覆",
  msgStateInputRequired: "需回 PC 處理",
  msgStateTimeout: "逾時",
  msgStateFailed: "失敗",
  msgStateCancelled: "已取消",
  msgImage: "圖片",
  msgImageHistorySuffix: "（歷史僅顯示數量）",
  msgTruncated: "內容過長，已截斷顯示",
  msgInterrupted: "該回覆被中斷",
  msgCloseImage: "點擊關閉大圖",
  msgRetry: "重試",
  msgRetryTimeoutNote: "逾時（同一 requestId 重試）",
  msgRetryFailedNote: "失敗（同一 requestId 重試）",
  msgReadAloud: "朗讀",
  msgStop: "停止",
  msgAutoReadOn: "自動朗讀已開啟",
  msgPaused: "已暫停",
  msgSpeaking: "朗讀中",
  senderSelf: "我",
  senderDsh: "DSH",
  senderSystem: "系統",
  timeJustNow: "剛剛",
  timeMinutesAgo: "{n}分鐘前",
  timeHoursAgo: "{n}小時前",
  newMessages: "有新訊息",
  backToBottom: "回到最底",
  noMessages: "暫無訊息",
  olderNoMore: "已到最早",
  olderLoading: "正在載入更早…",
  olderHint: "上滑載入更早訊息",
  chatPullRefresh: "上拉重新整理",
  chatReleaseRefresh: "鬆開重新整理",
  chatRefreshing: "正在重新整理…",
  chatRefreshFailed: "重新整理失敗，請重試",
  pendingInputRequired: "需回電腦處理（智慧體在等待 PC 端輸入，手機不代答）",
  pendingSendFailed: "傳送失敗：可重試（同一 requestId 冪等）",
  pendingTimeout: "等待逾時：可重試或重新整理歷史，不會自動重複提交",
  pendingProcessing: "處理中…",
  pendingSubmitted: "已提交，等待回覆…",
  pendingSending: "傳送中…",
  sessionStatusRunning: "執行中",
  sessionStatusIdle: "閒置",
  countTotal: "共 {n} 條",
  countItems: "{n} 條",
  phoneWorkspace: "手機端",
  groupExpanded: "已展開",
  groupRecentPreview: "最近 {n} 條",
  groupCollapse: "收合",
  groupExpandAll: "展開全部({n})",
  groupUngrouped: "未分組",
  lastActivePrefix: "最後活動：",
  generatingNow: "● 正在生成",
  listDemoBanner: "示範資料（佔位，僅用於介面預覽，不是真實會話）",
  listUnpairedTitle: "尚未配對電腦端",
  listUnpairedDesc: "請在電腦端 DSH 產生一次性 QR 碼（僅本機迴環顯示），把 QR 碼內容貼到配對頁並確認 SAS。",
  listGoPair: "去配對",
  listPcOffline: "電腦端離線",
  listConnectingPc: "正在連線電腦端",
  listRelayNoQueue: "中繼不排隊訊息；連線恢復後請重新整理會話清單，不會自動重送未確認請求。",
  listCachedOfflineHint: "離線/連線中，顯示上次列表",
  listReconnect: "重新連線",
  listNewSession: "新建會話",
  listSearchPlaceholder: "搜尋會話標題（空格分隔多關鍵詞，Enter 搜尋）",
  listGoSettings: "去設定",
  listLoadFailedHint: "會話清單尚未載入成功，請點擊「重新整理」重試（不會顯示為「暫無會話」）。",
  listLoadMore: "載入更多",
  filtersHidden: "已隱藏全部會話，請在設定中開啟「顯示未封存會話」或「顯示已封存會話」",
  noMatchPrefix: "沒有符合「",
  noMatchSuffix: "」的會話",
  archiveUnavailableArchived: "電腦端未提供封存狀態，無法顯示已封存會話",
  archiveUnavailableActive: "電腦端未提供封存狀態，已封存會話可能未正確隱藏",
  legacyScopeUnsupported: "電腦端閘道版本較舊，不支援按會話範圍篩選，請升級電腦端後重試",
  legacySearchUnsupported: "電腦端閘道版本較舊，不支援按標題搜尋，請升級電腦端後重試",
  allHidden: "會話已全部在本機隱藏，可在設定中的「已隱藏的會話」恢復",
  scopeEmpty: "目前範圍內暫無會話",
  noSessions: "暫無會話",
  noDemoData: "無示範資料",
  pullUpdate: "下拉更新",
  pullRelease: "鬆開更新",
  pullRefreshing: "正在更新…",
  pullFailed: "更新失敗，請重試",
  hideToast: "僅在本機隱藏，可從設定恢復",
  restoreToast: "已恢復顯示",
  archiveConfirmTitle: "封存會話",
  archiveConfirmText: "封存後電腦端也將封存（唯讀）",
  archiveSuccess: "已封存，電腦端同步封存",
  alreadyArchived: "該會話已封存",
  archiveBusy: "正在封存，請稍候",
  archiveLegacy: "電腦端閘道版本較舊，不支援封存，請升級電腦端後重試",
  archiveFailed: "封存失敗，請稍後重試",
  archNotFound: "會話不存在或已被隱藏",
  archConflict: "會話正在執行，無法封存，請稍後再試",
  archForbidden: "該會話不可封存（子代理會話請在電腦端處理）",
  archPeerOffline: "電腦端離線，無法封存",
  archTimeout: "封存請求逾時，請稍後重試",
  archRateLimited: "請求過於頻繁，請稍後再試",
  archPrecheckPeerOffline: "電腦端離線",
  sessionUnreadable: "該會話不可讀（可能是子代理會話），請在電腦端檢視",
  archivedReadonly: "已封存會話僅可檢視歷史，請在電腦端取消封存後再傳送",
  scopeAll: "全部",
  scopePhone: "僅手機端",
  scopePc: "僅電腦端",
  keepaliveLabelOff: "關",
  keepaliveLabelHours: "12小時",
  keepaliveLabelDays: "24小時",
  keepaliveLabelWeeks: "7天",
  keepaliveLabelAlways: "永久",
  connGreen: "已連線",
  connE2eReady: "端對端加密已就緒",
  connE2eNotReady: "端對端加密未就緒",
  connRed: "電腦端離線",
  connReconnecting: "重連中…",
  connHandshaking: "握手中…",
  connConnecting: "正在連線…",
  connDisconnectedWithLast: "未連線（上次線上 {time}）",
  connDisconnected: "未連線",
  transportDirectLan: "區域網路直連",
  transportDirectRemote: "跨網直連",
  transportRelay: "中繼連線",
  soundTitle: "新訊息提示音",
  soundDesc: "收到新回覆時播放短提示音（目前會話與非目前會話均生效；短滴聲與自動朗讀分開，可並存）；僅前景播放，背景/息屏不保證發聲。",
  fastPairingTitle: "快速配對（自動確認 SAS）",
  fastPairingDesc: "掃碼/貼上提交後自動確認 SAS，跳過人工核對；僅可信環境使用。",
  pairTimeoutMessage: "配對逾時：請在 2 分鐘內確認配對；請重新產生 QR 碼後重試",
  pairCountdown: "請在 {n} 秒內確認配對（逾時請重新產生 QR 碼）",
  pairFailPrefix: "配對失敗：",
  pairFailRetry: "配對失敗：請重試",
  stFreqLaunch: "每次啟動",
  stFreqDaily: "每天",
  stFreqWeekly: "每週",
  stFreqOff: "關閉",
  stRestoreAllTitle: "恢復全部已隱藏會話",
  stRestoreAllDesc: "將把本機隱藏的全部會話恢復到清單中（僅本機操作，不影響電腦端）。",
  stRestoreAllDone: "已恢復全部已隱藏的會話",
  stOnlineVoiceTitle: "線上語音辨識（未設定）",
  stOnlineVoiceDesc: "音訊將離開裝置，傳送至所設定的線上辨識服務。目前未設定線上引擎，開關保持關閉；請先在後續版本中設定服務後再開啟。",
  stOnlineTtsTitle: "線上語音合成（未設定）",
  stOnlineTtsDesc: "待朗讀文字將離開裝置，傳送至所設定的線上 TTS 服務。預設關閉；目前未設定線上 TTS，開關保持關閉。",
  stUnpairTitle: "解除配對",
  stUnpairDesc: "將刪除本機 relay token 與 HUKS 裝置金鑰；之後需在電腦端重新產生 QR 碼配對。",
  stUnpairDone: "已解除配對",
  stRotateTitle: "輪換金鑰",
  stRotateDesc: "將刪除 HUKS 中不可匯出的裝置靜態金鑰並解除配對，需要重新配對（新金鑰）。",
  stRotateDone: "裝置金鑰已輪換，請重新配對",
  stClearDataTitle: "清除本機資料",
  stClearDataDesc: "將清除本機以下資料：\n• 配對資訊：中繼權杖、裝置金鑰、配對中繼資料、待確認請求\n• 全部設定與偏好（含匿名統計開關、介面語言、外觀、語音/更新/直連設定；更新安裝 ID 會重新產生）\n• 本機會話紀錄：輸入草稿、隱藏會話、已讀位點、置頂/排序與置頂同步中繼資料，以及記憶體中的會話列表與訊息\n• 隱私資料：匿名統計識別碼及上報去抖狀態、回饋草稿、加密保存的本機回饋回執及其金鑰\n\n不會清除：電腦端（PC Host）的會話、封存與工作區資料；已提交到 DSHPlug 伺服器的統計與回饋資料；其他應用程式、帳號或伺服器的資料。如需刪除伺服器資料，請依隱私說明聯絡開發者。",
  stClearDataDone: "本機資料已清除",
  stNewVersionDialogTitle: "發現新版本 v{version}",
  stSizeLabel: "大小：{size}",
  stStageADialogNote: "階段A：前往官網下載並手動安裝（不自動下載/安裝、不強制重新啟動）。",
  stGoOfficial: "前往官網下載",
  stTtsUnavailable: "離線 TTS 不可用：已降級為僅顯示文字",
  stTtsVoicesPrefix: "可用離線音色：",
  stTtsVoicesSep: "，",
  stTtsVoicesUnavailable: "離線音色不可用，僅顯示文字",
  stTtsProbeFailed: "離線音色探測失敗，僅顯示文字",
  stSessionDisplayTitle: "會話清單顯示",
  stShowActive: "顯示未封存會話",
  stShowActiveDesc: "預設開啟；關閉後清單不顯示未封存會話",
  stShowArchived: "顯示已封存會話",
  stShowArchivedDesc: "預設關閉；封存會話僅可檢視歷史，電腦端取消封存後再傳送",
  stBothOffHint: "兩項都關閉時會話清單顯示「已隱藏全部會話」，不會誤報「暫無會話」。",
  stScopeTitle: "會話範圍",
  stScopeDesc: "按 workspace 歸屬篩選：全部（預設）/ 僅手機端 / 僅電腦端。切換後重設分頁並重新整理，保留標題搜尋與封存顯示條件。",
  stScopeTail: "。手機端為電腦上 DshMobile/phone-sessions 對應的 workspace。",
  stHiddenTitle: "已隱藏的會話",
  stHiddenDesc: "左滑「刪除」僅在本機隱藏，不會改動電腦端；恢復後回到會話清單。本機只儲存會話 ID 與標題。",
  stHiddenEmpty: "暫無已隱藏的會話",
  stHiddenCount: "共 {n} 條",
  stRestoreAll: "全部恢復",
  stSessionIdPrefix: "會話 ID：",
  stRestore: "恢復",
  stVoiceEngineTitle: "語音引擎",
  stVoiceEngineDesc: "預設：本機離線（按住說話 → E2E 到電腦端 → 本機 SenseVoice 轉寫 → 自動傳送；需編輯可改發文字）",
  stVoicePcOffline: "本機離線（預設）",
  stVoicePhoneOffline: "手機端離線",
  stVoiceOnline: "線上",
  stPhoneOfflineToast: "手機端離線辨識未接入（Core Speech Kit 能力探測與適配待後續版本）",
  stVoiceEngineHint: "手機端離線辨識：裝置支援時可選（目前未接入）；線上：未設定線上引擎，置灰並保持關閉。",
  stOnlineSwitchTitle: "線上能力開關（預設關閉）",
  stOnlineAsr: "線上語音辨識",
  stOnlineAsrDesc: "未設定線上引擎（開關保持關閉，不自動降級到線上）",
  stOnlineTtsSwitch: "線上語音合成（回覆朗讀）",
  stOnlineTtsSwitchDesc: "未設定線上 TTS（僅端側離線 TTS 可用）",
  stOnlineConfirmHint: "開啟線上能力前必須二次確認並明示「音訊/文字將離開裝置」；目前未設定故不可開啟。",
  stReadAloudTitle: "回覆朗讀（端側離線 TTS，預設手動點讀）",
  stReadAloudDesc: "自動模式：新的助手回覆到達時自動朗讀；失敗降級為僅顯示文字並提示。",
  stReadOff: "關",
  stReadManual: "手動點讀",
  stReadAuto: "自動",
  stProbeTts: "檢測本機離線 TTS 可用性",
  stOtaCheckTitle: "檢查更新",
  stOtaTrustPending: "內部候選（更新公鑰待確認）",
  stOtaCurrentVersion: "目前版本：v{version}（{code}）",
  stOtaTrustPendingHint: "目前為內部候選版本：正式更新公鑰待確認，線上檢查更新會失敗並提示；不會誤報「已是最新版本」。",
  stOtaNotChecked: "尚未檢查更新",
  stOtaLastCheck: "上次檢查：{time}",
  stOtaNewVersion: "發現新版本 v{version}（{code}）",
  stOtaChannelSize: "通道：{channel} · 大小：{size}",
  stOtaChannelBeta: "內測通道",
  stOtaChannelStable: "穩定通道",
  stOtaReleaseNotes: "更新說明",
  stOtaCompat: "相容要求：電腦端閘道 ≥ v{minGateway}；協定 app {app} / 閘道 {gw}",
  stOtaStageANote: "階段A：僅提示新版本並跳轉官網下載頁，由你手動下載並經系統確認安裝；不自動下載/安裝、不強制重新啟動。",
  stOtaChecking: "正在檢查更新…",
  stOtaOfficialManual: "官網手動下載",
  stOtaOfficialUrl: "官網下載頁地址：{url}（可能尚未上線；如打不開請稍後重試）",
  stOtaAutoCheck: "自動檢查更新",
  stOtaAutoCheckDesc: "預設每天檢查一次；啟動後延遲檢查，可在下方修改頻率（失敗不打擾，僅在卡片顯示原因）。",
  stOtaBeta: "內測通道",
  stOtaBetaDesc: "開啟後可收到內測版本更新",
  stOtaWifiOnly: "僅 Wi-Fi 下載",
  stOtaWifiOnlyDesc: "開啟後僅在連線 Wi-Fi 時下載更新（建議開啟）；階段A僅檢查清單，不下載安裝包，該開關用於後續下載策略",
  stServerTitle: "伺服器位址（配對後唯讀，改位址需重新配對）",
  stServerUnpaired: "未配對（無伺服器位址）",
  stDeviceNamePrefix: "本機裝置名稱：",
  stHostFpPrefix: "PC 指紋：",
  stDeviceIdPrefix: "裝置 ID：",
  stLanDirect: "區域網路直連",
  stLanDirectDesc: "與電腦端同處一個區域網路時，自動優先走區域網路直連傳輸（更省流量、延遲更低）；探測失敗自動回退中繼，不影響使用。未配對時不生效。",
  stSrflx: "跨網直連",
  stSrflxDesc: "電腦不在同一區域網路時，透過 STUN 探測自動嘗試跨網打洞直連（更省流量、延遲更低）；探測失敗自動回退中繼，不影響使用。需同時開啟「區域網路直連」；未配對時不生效。",
  stKeepaliveTitle: "連線保活",
  stKeepaliveDesc: "保活=「自動重連 + 週期探測」的持續時間上限，不等於保證線上；息屏期如實顯示「上次線上」。",
  stKeepaliveAlwaysNote: "永久檔：息屏/斷網恢復後將持續自動重連並按 5 分鐘節奏探測（連線嘗試即探測，不發多餘應用幀），可能增加耗電與流量。",
  stKeepaliveHintSuffix: "檔為最高檔；未選擇檔位時保持現狀（前景事件驅動退避重連）。",
  stVersionDiagTitle: "版本與診斷",
  stVersionLine: "DSH手控 {version}（bundleName show.trae.dshmobile）",
  stProtocolLine: "協定 v1 / 套件 x25519-hkdf-sha256-aes256gcm-v1",
  stDiagLog: "去識別化診斷日誌",
  stDiagLogDesc: "僅記錄事件/錯誤碼/位元組數；不記錄 token、正文、圖片、音訊、配對秘密",
  stDemoData: "本機示範資料（佔位，僅 UI 預覽）",
  stDemoDataDesc: "開啟後會話清單顯示「示範資料」標記，不代表真實會話",
  pairScannedWritten: "已識別配對內容並填入輸入框；完整內容已寫入系統剪貼簿。配對完成後可清空剪貼簿，勿轉發或截圖。",
  pairScannedWriteFailed: "已識別配對內容並填入輸入框，但寫入系統剪貼簿失敗；可直接提交，或稍後重試掃碼/手動貼上。",
  pairInviteFilledV2: "已填入 v2 配對邀請，請輸入電腦端顯示的 8 位口令（輸入滿 8 位後自動提交）。",
  pairClipboardReadFailed: "讀取剪貼簿失敗，請長按輸入框使用系統貼上",
  pairNeedInviteFirst: "請先掃描電腦端 QR 碼或貼上邀請 JSON；僅輸入 8 位口令不會發起配對",
  pairVersionUnsupported: "配對內容版本不受支援，請升級 APP 後重試",
  pairClipboardCleared: "已清空系統剪貼簿",
  pairClipboardClearFailed: "清空剪貼簿失敗，請手動清除",
  pairCodePrefix: "口令：",
  pairTitle: "配對電腦端",
  pairDeviceNamePrefix: "本機裝置名稱：",
  pairScanning: "正在掃碼…",
  pairScanQr: "掃描 QR 碼",
  pairContentLabel: "配對內容（JSON）：掃碼自動填入，也可貼上/手輸",
  pairPasteNoAuth: "未獲得貼上授權，請長按輸入框使用系統貼上",
  pairBusy: "配對中…",
  pairStart: "開始配對",
  pairPasteHint: "貼上備選：沒有相機或掃碼失敗時，點上方「貼上」把剛複製的配對邀請 JSON 填入輸入框，再點「開始配對」。貼上內容需使用者親手觸發，APP 不會背景下讀取剪貼簿。",
  pairCodeSectionTitle: "8 位口令配對（需先掃碼或貼上邀請 JSON）",
  pairCodeSectionDesc: "電腦端 QR 碼/邀請未內嵌口令時，輸入電腦端顯示的 8 位口令；輸入滿 8 位後自動開始配對（顯示為 XXXX-XXXX）。",
  pairCodePlaceholder: "電腦端顯示的 8 位口令（XXXX-XXXX）",
  pairCodeNeedV2: "請先掃描 QR 碼或貼上 v2 邀請 JSON；僅輸入 8 位口令不會發起配對（不提供無邀請的弱模式）。",
  pairGuideTitle: "使用簡介",
  pairGuideBody: "1. 電腦端發起配對，顯示 QR 碼（預設含 8 位口令，也可只給邀請 JSON 與口令）。\n2. 手機點「掃描 QR 碼」：掃碼成功後自動把完整配對內容寫入系統剪貼簿、填入輸入框並提交配對。\n3. QR 碼/邀請不含口令時，輸入電腦端顯示的 8 位口令（滿 8 位自動提交）。\n4. 核對電腦端與手機顯示的 6 位 SAS 一致後點「一致，確認配對」。\n5. 沒有相機時可點「貼上」回填剪貼簿裡的配對內容，再點「開始配對」。\n提示：剪貼簿與輸入框中的配對內容是一次性秘密，配對完成後請點「清空剪貼簿」，勿轉發、勿截圖。",
  pairClearClipboard: "清空配對剪貼簿",
  pairWaitingHost: "等待電腦端回應…",
  pairWaitingTimeoutNote: "連線建立後約 2 分鐘未確認會逾時，請及時在電腦端完成確認。",
  pairSasCheck: "請核對電腦端與手機顯示的 6 位 SAS 是否一致",
  pairLocalConfirmHint: "本機確認門已啟用：請先在電腦端一次性核對卡片確認 SAS；電腦端確認後再點「一致，確認配對」。",
  pairHostFpPrefix: "PC 指紋：",
  pairSasMismatchWarn: "若電腦端顯示的 SAS 與此處不一致，請立即取消（可能存在中間人）。",
  pairSasMismatch: "不一致，取消",
  pairSasMatch: "一致，確認配對",
  pairConfirming: "已確認 SAS，等待電腦端完成配對並下發裝置憑證…",
  pairSuccess: "配對成功",
  pairSuccessDesc1: "裝置記錄已儲存；relay token 存入 Asset Store Kit（不顯示、不寫 Preferences）。",
  pairSuccessDesc2: "一次性配對內容仍在剪貼簿中；可點「清空配對剪貼簿」移除。",
  pairGoList: "進入會話清單",
  pairFailedRetryHint: "可修改上方配對內容/口令後點擊「重試」，或重新產生 QR 碼/邀請後掃碼或貼上再試。",
  detailTitle: "會話詳情",
  detailNoSession: "未選擇會話",
  detailSessionFallback: "會話",
  detailLoadingHistory: "載入歷史…",
  detailPickLimit: "未新增圖片：已達上限（最多 4 張、單張 ≤4MiB、合計 ≤8MiB）",
  detailImageOverLimit: "圖片超出限制（最多 4 張、單張 ≤4MiB、合計 ≤8MiB）",
  detailTtsPaused: "朗讀已暫停",
  detailTtsSpeaking: "正在朗讀助手回覆（離線 TTS）",
  detailPendingPrefix: "待傳送圖片 ",
  detailPendingNote: "（JPEG ≤2048px，已移除 EXIF/GPS）",
  detailBigPreviewHint: "大圖預覽（點按此處或再次點按縮圖關閉）",
  detailSendImage: "傳送圖片",
  lastOnlinePrefix: "上次線上 ",
  lastOnlineWrapped: "（上次線上 {time}）",
  errInvalidArgument: "請求參數不合法",
  errAuthFailed: "裝置驗證失敗，請重新配對",
  errNotFound: "會話不存在或已被隱藏",
  errConflict: "會話忙碌或請求衝突，請稍後重試",
  errTooLarge: "內容超過大小限制",
  errRateLimited: "請求過於頻繁，請稍後再試",
  errPeerOffline: "電腦端離線",
  errTimeout: "請求逾時",
  errInputRequired: "需回電腦處理",
  errVoiceUnavailable: "電腦端語音轉寫不可用",
  errGatewayRestarted: "閘道已重新啟動，請重試",
  errVersionUnsupported: "協定版本不相容",
  errSuiteUnsupported: "加密套件不相容",
  errHostFingerprintMismatch: "電腦指紋不符，已中止配對",
  errPairingExpired: "配對已過期，請在電腦端重新產生",
  errPairingBadProof: "配對校驗失敗，請重試",
  errPairingAttemptsExhausted: "配對嘗試次數已用盡，請重新產生",
  errHostHelloTimeout: "配對處理逾時，請重新開始配對",
  errPairingUsed: "配對碼已使用，請重新產生",
  errSeqReplayed: "偵測到重放訊框，連線已中斷",
  errAeadAuthFailed: "訊息驗證失敗",
  errRekeyRequired: "會話金鑰需重新協商",
  errFailedCode: "操作失敗（{code}）",
  pairCodeOnlyDigits: "口令只能包含 8 位數字（0-9）",
  pairCodeLength: "口令需為 8 位數字（目前 {n} 位）",
  pairBadQrFields: "不是有效的 DSH 配對 QR 碼（欄位缺失或格式不正確）",
  pairTooLarge: "QR 碼內容過長，不是 DSH 配對 QR 碼",
  pairQrExpired: "配對 QR 碼已過期，請在電腦端重新產生",
  pairInviteV2BadFields: "不是有效的 DSH 配對邀請（v2 欄位缺失或格式不正確）",
  pairHostFpMismatch: "配對邀請的主機指紋校驗失敗，請重新產生",
  pairSuiteUnsupported: "配對邀請的加密套件不受支援，請升級 APP 或重新產生",
  pairMhfUnsupported: "配對邀請的口令衍生參數不受支援，請升級 APP 或重新產生",
  pairEmbeddedCodeBad: "QR 碼內嵌口令格式不正確，請在電腦端重新產生",
  pairEmptyPayload: "未辨識到配對內容，請重試或改用「貼上 JSON」",
  pairNotJson: "不是有效的 DSH 配對 QR 碼（內容不是 JSON）",
  pairNotDsh: "不是 DSH 配對 QR 碼",
  pairNotCodeInvite: "不是 8 位口令配對邀請",
  pairClipboardEmpty: "剪貼簿為空或讀取失敗，請長按輸入框使用系統貼上",
  pairFilledButPrefix: "已填入內容，但",
  pairCheckRetrySuffix: "；請檢查後重試",
  pairFilledTapStart: "已填入配對內容，請點擊「開始配對」提交",
  pairNeedInviteFirstShort: "請先掃碼或貼上電腦端邀請 JSON；僅輸入 8 位口令不會發起配對",
  pairDirectQrNoCode: "該內容為直接配對 QR 碼，無需輸入 8 位口令，請點擊「開始配對」",
  pairCodeMismatch: "輸入的口令與 QR 碼內嵌口令不一致，請重新掃碼或核對口令",
  pairEnterCode: "請輸入電腦端顯示的 8 位口令",
  pairCodeEightDigits: "口令需為 8 位數字",
  pairScanCancelled: "已取消掃碼",
  pairScanServiceError: "掃碼服務異常，請重試或改用「貼上 JSON」",
  pairScanParamError: "掃碼參數異常，請重試或改用「貼上 JSON」",
  pairScanFailedCode: "掃碼失敗（錯誤碼 {code}），請重試或改用「貼上 JSON」",
  pairScanFailed: "掃碼失敗，請重試或改用「貼上 JSON」",
  pairScanEmpty: "未辨識到 QR 碼內容，請重試或改用「貼上 JSON」",
  pairFailShort: "配對失敗",
  pairBadErrorFrame: "配對失敗：收到無效的配對錯誤訊息，請在電腦端重新產生邀請",
  pairCodeWrongProof: "口令錯誤或電腦端身分校驗失敗，請核對 8 位口令後重試",
  pairUnsupportedVersionPrefix: "目前版本尚未接入",
  pakeErrConfirmFailed: "8 位口令不正確或配對校驗失敗，請核對電腦端顯示的口令後重試",
  pakeErrRemaining: "（剩餘 {n} 次嘗試）",
  pakeErrAttemptsExhausted: "配對嘗試次數已用盡，請在電腦端重新產生配對邀請",
  pakeErrExpired: "配對邀請已過期，請在電腦端重新產生",
  pakeErrSuperseded: "配對邀請已被新的邀請替代，請重新掃碼或貼上最新邀請",
  pakeErrNotFound: "配對邀請無效或已失效，請在電腦端重新產生",
  pakeErrUsed: "配對邀請已使用，請在電腦端重新產生",
  pakeErrState: "配對狀態異常，請取消後重試",
  pakeErrSchemaInvalid: "配對訊息格式不受支援，請升級 APP 或重新產生",
  pakeErrFailed: "口令配對校驗失敗，請核對 8 位口令後重試",
  pakeErrUnavailable: "電腦端目前未啟用 8 位口令配對，請改用 QR 碼配對",
  pakeErrGeneric: "配對失敗，請在電腦端重新產生配對邀請",
  listTimeoutRetrying: "請求逾時，正在重試…",
  listTimeoutRetryHint: "請求逾時，請點擊「重新整理」重試",
  listRateLimitedRetrying: "請求過於頻繁，正在重試…",
  listRateLimitedRetryHint: "請求過於頻繁，請稍後點擊「重新整理」重試",
  stLoadSettingsFailed: "本機設定讀取失敗",
  errConfirmFailed: "確認失敗",
  errSavedCredentialInvalid: "已儲存的配對憑證缺失或無效，請重新配對",
  errDeviceKeyUnavailable: "裝置金鑰不可用",
  errConnectRetry: "連線失敗，正在自動重試",
  errPcNotConnected: "電腦端未連線",
  errLoadFailed: "載入失敗",
  errNewSessionFailed: "新建失敗",
  errHistoryLoadFailed: "歷史載入失敗",
  errContentEmpty: "內容為空",
  errPcNotConnectedRetry: "電腦端未連線，稍後可按同一請求重試",
  errTooManyImages: "最多 4 張圖片",
  errImageTooLarge: "單張圖片超過 4MiB",
  errImagesTotalTooLarge: "圖片合計超過 8MiB",
  errImageDataGone: "圖片內容已不在記憶體中，請重新選擇圖片傳送",
  errMessageContentGone: "訊息內容已不可用，請重新輸入",
  errPcNotConnectedImage: "電腦端未連線，暫時無法讀取圖片",
  errImageReadFailed: "圖片讀取失敗",
  demoSessionReview: "示範會話：方案評審",
  demoSessionBuild: "示範會話：建置排查",
  demoWorkspace: "示範工作區",
  demoMessageProgress: "請總結一下今天的進度。",
  demoReplySummary: "**進度摘要**\\n- 已完成協定對齊\\n- 目前：圖片與語音聯調",
  ttsOfflineFailCode: "離線朗讀失敗（{code}），已降級為僅顯示文字",
  ttsInitUnavailable: "本機離線 TTS 不可用，僅顯示文字",
  ttsNotInitialized: "離線朗讀未初始化，僅顯示文字",
  ttsReadFailed: "朗讀失敗，已降級為僅顯示文字",
  ttsPauseFailed: "暫停失敗",
  ttsResumeFailed: "恢復失敗",
  stStatsTitle: "匿名使用統計",
  stStatsDesc: "僅在你開啟後上報：應用版本、平台、系統主版本、語言、發行管道、匿名安裝 ID 與時間；不蒐集地區、不蒐集行為。預設關閉。",
  stStatsNote: "開啟後不會立即上報：滿 24 小時後首次啟動或版本更新時上報一次；失敗時靜默、不阻塞使用。",
  stStatsApiLabel: "介面位址",
  stStatsApiDesc: "自訂 DSHPlug API 位址（預設 https://dshplug.cn；僅支援 https，本機偵錯可用 http://127.0.0.1）。",
  stStatsApiSave: "儲存位址",
  stStatsApiSaved: "介面位址已儲存",
  stStatsApiInvalid: "介面位址無效：僅支援 https（本機偵錯可用 http://127.0.0.1 或 http://localhost）",
  stStatsResetLabel: "重設匿名統計識別碼",
  stStatsResetDone: "匿名統計識別碼已重設；統計開關維持目前的設定；下次上報使用新識別碼",
  stStatsResetFailed: "重設失敗，請稍後再試",
  stFeedbackTitle: "使用者回饋",
  stFeedbackDesc: "提交問題、建議或其他回饋；僅在 App 內提交，不會公開。",
  stFeedbackButton: "開啟使用者回饋",
  fbPageTitle: "使用者回饋",
  fbPrivacyNote: "說明：回饋內容僅用於改進 DSH手控，不會公開。提交時會連網上傳你填寫的內文、可選聯絡方式與所選圖片（伺服器會移除圖片中繼資料）；圖片經系統選擇器選取，不申請相簿權限。請勿填寫密碼、金鑰等敏感資訊。",
  fbTypeLabel: "回饋類型",
  fbTypeBug: "問題回報",
  fbTypeFeature: "功能建議",
  fbTypeOther: "其他",
  fbContentLabel: "回饋內容（5–2000 字）",
  fbContentPlaceholder: "請描述你遇到的問題或建議…",
  fbContentCount: "{n}/2000",
  fbContactLabel: "聯絡方式（選填，最多 120 字元）",
  fbContactPlaceholder: "電子郵件或其他聯絡方式",
  fbAttachmentsLabel: "圖片附件（最多 3 張，每張不超過 5 MB）",
  fbPickImage: "選擇圖片",
  fbRemoveImage: "移除",
  fbSubmit: "提交回饋",
  fbSubmitting: "提交中…",
  fbUploading: "正在上傳圖片 {n}/{total}…",
  fbSuccess: "回饋已提交，編號 {id}；可在「我的回饋」查看狀態與回覆。",
  fbMyTitle: "我的回饋",
  fbMyEmpty: "暫無回饋紀錄",
  fbMyRefreshAll: "重新整理全部狀態",
  fbMyQuery: "查詢狀態",
  fbMyQuerying: "查詢中…",
  fbMyStatusNew: "待處理",
  fbMyStatusTriaged: "已分類",
  fbMyStatusReplied: "已回覆",
  fbMyStatusClosed: "已關閉",
  fbMyStatusSpam: "垃圾訊息",
  fbMyStatusUnknown: "未知狀態",
  fbMyReplyLabel: "回覆：",
  fbMyCreatedAt: "提交時間：{time}",
  fbMyUpdatedAt: "更新時間：{time}",
  fbMyRepliedAt: "回覆時間：{time}",
  fbMyQueryFailed: "狀態查詢失敗",
  fbDelete: "刪除本機紀錄",
  fbDeleteTitle: "刪除本機回饋回執",
  fbDeleteConfirm: "僅刪除本機回饋回執，不影響已提交到伺服器的回饋。刪除後本機不再保留該回執與狀態查詢憑證；如需刪除伺服器資料，請依隱私說明中的聯絡方式聯絡開發者。",
  fbDeleteDone: "本機回饋回執已刪除",
  fbErrContent: "回饋內容需為 5–2000 字",
  fbErrType: "請選擇回饋類型",
  fbErrContact: "聯絡方式不能超過 120 字元",
  fbErrTooMany: "最多 3 張圖片",
  fbErrImageSize: "單張圖片不能超過 5 MB",
  fbErrAnon: "匿名識別碼不可用，請重新啟動應用程式後再試",
  fbErrNetwork: "網路不可用或連線逾時，草稿已保留，可稍後重試",
  fbErrRateLimited: "請求過於頻繁，請在 {sec} 秒後重試；草稿已保留",
  fbErrMedia: "圖片格式不受支援，請更換圖片",
  fbErrNotFound: "回饋不存在或驗證失敗",
  fbErrInvalid: "提交內容不符合要求，請檢查後重試",
  fbErrServer: "服務暫時不可用，請稍後重試；草稿已保留",
  fbErrBadResponse: "服務回傳異常，請稍後重試；草稿已保留",
  fbErrUnknown: "提交失敗（{code}）；草稿已保留",
  fbErrUploadPrefix: "上傳圖片失敗：",
  fbErrQueryPrefix: "狀態查詢失敗：",
};

export const UI_TEXTS_EN: UiTexts = {
  privacyTitle: "Privacy Policy",
  privacyBody: "Welcome to DSH. Please read and accept the Privacy Policy before use:\n\n· Pairing and session data are transferred end-to-end encrypted; no sensitive data beyond session content handling is stored locally;\n· Statistics and feedback are off by default and only report anonymously after you explicitly enable them;\n· Full Privacy Policy (data scope and your rights) via the link below.",
  privacyLinkText: "Full Privacy Policy (dshplug.cn/privacy.html)",
  privacyAgree: "Agree and Continue",
  privacyDecline: "Decline and Exit",
  appBack: "Back",
  appCancel: "Cancel",
  appRetry: "Retry",
  appRefresh: "Refresh",
  appLater: "Later",
  appGotIt: "Got it",
  appClear: "Clear",
  appClearAction: "Clear",
  appDelete: "Delete",
  appArchive: "Archive",
  appArchived: "Archived",
  appPin: "Pin",
  appUnpin: "Unpin",
  pinnedSection: "Pinned",
  sessionDragHint: "Long-press a session to drag and reorder; swipe left to pin",
  sessionPinnedToast: "Pinned",
  sessionUnpinnedToast: "Unpinned",
  sessionDragging: "Dragging",
  sessionListDiffTitle: "Incremental session list refresh (experimental)",
  sessionListDiffDesc: "Off by default; when on, only changed session cards update. Turn off to fall back to full-list refresh (local only; no PC or protocol change).",
  pinArchived: "Archived sessions can't be pinned",
  pinFailed: "Failed to pin; try again later",
  unpinFailed: "Failed to unpin; try again later",
  pinLocalOnlyHint: "PC version is older; pins apply to this device only",
  appSettings: "Settings",
  appPair: "Pair",
  appAll: "All",
  parenOpen: " (",
  parenClose: ")",
  appearanceTitle: "Appearance",
  appearanceDesc: "Choose Light / Dark / Follow system; applies instantly, no restart needed.",
  portraitLockTitle: "Lock portrait",
  portraitLockDesc: "On: lock the screen to portrait. Off: follow the system and allow rotation.",
  appearanceLight: "Light",
  appearanceDark: "Dark",
  appearanceSystem: "Follow system",
  appearanceAppliedLight: "Appearance switched: Light",
  appearanceAppliedDark: "Appearance switched: Dark",
  appearanceAppliedSystem: "Appearance switched: Follow system",
  workspaceDefault: "Default workspace",
  sectionGeneral: "General",
  sectionVoice: "Voice",
  sectionUpdate: "Updates",
  sectionConnection: "Connection",
  sectionAbout: "About",
  langTitle: "Language",
  langDesc: "Choose the display language; applies instantly, no restart needed.",
  langSystem: "Follow system",
  langZhHans: "Simplified Chinese",
  langZhTw: "Traditional Chinese",
  langEn: "English",
  langKo: "Korean",
  langCurrentPrefix: "Current: ",
  langCurrentSystemPrefix: "Current (follow system): ",
  composerPlaceholder: "Type a message…",
  composerImage: "Image",
  composerSend: "Send",
  msgReply: "Reply",
  composerTooLong: "Content exceeds the 32 KiB limit; shorten it before sending",
  quoteDoneHint: "Quoted into the composer",
  quoteAppendedHint: "Quote appended (existing draft kept)",
  quoteTruncatedHint: "This message is truncated; only the available text is quoted",
  draftTooLongHint: "Draft too long; only the first 256 KiB is saved",
  voiceSendModeTitle: "Voice send mode",
  voiceSendModeHold: "Hold to talk",
  voiceSendModeTap: "Tap to talk",
  voiceTapStopLabel: "Tap to send",
  voiceBtnIdle: "Voice",
  voiceBtnA11y: "Hold to talk",
  voiceBtnSend: "Release to send",
  voiceBtnCancel: "Release to cancel",
  voiceBtnTranscribing: "Transcribing…",
  voiceRecordHint: "Release to send, swipe up to cancel",
  voiceTapRecordHint: "Tap the voice button again to stop and send",
  voiceCancelHint: "Release to cancel",
  voiceTranscribingDetail: "Transcribing… (audio is sent via E2E to SenseVoice on your PC; not saved on this device)",
  voiceAutoSendHint: "Sends automatically after transcription; send text instead if you need to edit",
  voicePermissionNote: "Permission note: used only to record audio for transcription; audio is sent encrypted end-to-end to your PC and is not saved to the gallery or local files.",
  voiceEmptyResult: "No speech recognized. Please try again.",
  voicePermissionDenied: "Microphone not granted; voice input is unavailable. Text and images still work.",
  voiceStartFailed: "Failed to start recording (device/permission restriction)",
  voiceEmptyCapture: "No audio data captured (microphone returned nothing). Please try again.",
  voiceTooShort: "Hold too briefly; press and hold while speaking, then release",
  voiceCancelled: "Recording cancelled",
  voiceTranscribeOffline: "PC is offline or not paired; transcription is unavailable. Reconnect or pair and try again.",
  voiceTranscribeTimeout: "Transcription timed out. Try again or use text input.",
  voiceTranscribeUnavailable: "PC transcription is unavailable. Try again or use text input.",
  voiceTranscribeFailed: "Transcription failed. Try again or use text input.",
  voiceBlockedReadonly: "Archived sessions are read-only; unarchive on the PC before sending",
  voiceBlockedUnavailable: "Voice cannot be sent in this session",
  voiceTranscribeAuthFailed: "Device authentication failed. Pair again.",
  voiceTranscribeRateLimited: "Too many requests; please try again later",
  voiceTranscribeGatewayRestarted: "Gateway restarted. Please try again.",
  voiceTranscribeFailedCode: "Operation failed ({code}). Try again or use text input.",
  pickerFailed: "Failed to pick image",
  pickerProcessing: "Processing…",
  pickerChoose: "Choose image",
  msgStateSending: "Sending…",
  msgStateSubmitted: "Submitted",
  msgStateProcessing: "Processing…",
  msgStateReplied: "Replied",
  msgStateInputRequired: "Needs PC input",
  msgStateTimeout: "Timed out",
  msgStateFailed: "Failed",
  msgStateCancelled: "Cancelled",
  msgImage: "Image",
  msgImageHistorySuffix: " (history shows count only)",
  msgTruncated: "Content too long; truncated for display",
  msgInterrupted: "This reply was interrupted",
  msgCloseImage: "Tap to close the image",
  msgRetry: "Retry",
  msgRetryTimeoutNote: "Timed out (retries with the same requestId)",
  msgRetryFailedNote: "Failed (retries with the same requestId)",
  msgReadAloud: "Read aloud",
  msgStop: "Stop",
  msgAutoReadOn: "Auto read-aloud is on",
  msgPaused: "Paused",
  msgSpeaking: "Reading aloud",
  senderSelf: "Me",
  senderDsh: "DSH",
  senderSystem: "System",
  timeJustNow: "Just now",
  timeMinutesAgo: "{n} min ago",
  timeHoursAgo: "{n} h ago",
  newMessages: "New messages",
  backToBottom: "Back to bottom",
  noMessages: "No messages",
  olderNoMore: "Beginning reached",
  olderLoading: "Loading earlier messages…",
  olderHint: "Swipe up to load earlier messages",
  chatPullRefresh: "Pull up to refresh",
  chatReleaseRefresh: "Release to refresh",
  chatRefreshing: "Refreshing…",
  chatRefreshFailed: "Refresh failed. Please try again.",
  pendingInputRequired: "Needs PC handling (the agent is waiting for input on the PC; the phone does not answer for it)",
  pendingSendFailed: "Send failed: retry is safe (same requestId is idempotent)",
  pendingTimeout: "Timed out: retry or refresh history; it does not resubmit automatically",
  pendingProcessing: "Processing…",
  pendingSubmitted: "Submitted; waiting for a reply…",
  pendingSending: "Sending…",
  sessionStatusRunning: "Running",
  sessionStatusIdle: "Idle",
  countTotal: "{n} total",
  countItems: "{n}",
  phoneWorkspace: "Phone",
  groupExpanded: "Expanded",
  groupRecentPreview: "Latest {n}",
  groupCollapse: "Collapse",
  groupExpandAll: "Show all ({n})",
  groupUngrouped: "Ungrouped",
  lastActivePrefix: "Last active: ",
  generatingNow: "● Generating",
  listDemoBanner: "Demo data (placeholder for UI preview only; not real sessions)",
  listUnpairedTitle: "Not paired with a PC yet",
  listUnpairedDesc: "Generate a one-time QR code in DSH on your PC (shown on the PC only), paste its contents into the pairing page, and confirm the SAS.",
  listGoPair: "Pair now",
  listPcOffline: "PC offline",
  listConnectingPc: "Connecting to your PC",
  listRelayNoQueue: "The relay does not queue messages; refresh the session list after reconnecting. Unconfirmed requests are not resent automatically.",
  listCachedOfflineHint: "Offline/connecting — showing last loaded list",
  listReconnect: "Reconnect",
  listNewSession: "New session",
  listSearchPlaceholder: "Search session titles (space-separated keywords, Enter to search)",
  listGoSettings: "Open settings",
  listLoadFailedHint: "The session list has not loaded yet. Tap “Refresh” to retry (it will not be shown as “No sessions”).",
  listLoadMore: "Load more",
  filtersHidden: "All sessions are hidden. Turn on “Show active sessions” or “Show archived sessions” in Settings.",
  noMatchPrefix: "No sessions matching “",
  noMatchSuffix: "”",
  archiveUnavailableArchived: "The PC did not provide archive status; archived sessions cannot be shown",
  archiveUnavailableActive: "The PC did not provide archive status; archived sessions may not be hidden correctly",
  legacyScopeUnsupported: "The PC gateway is too old to filter by session scope. Update the PC and try again.",
  legacySearchUnsupported: "The PC gateway is too old to search by title. Update the PC and try again.",
  allHidden: "All sessions are hidden on this device. Restore them in Settings under “Hidden sessions”.",
  scopeEmpty: "No sessions in the current scope",
  noSessions: "No sessions",
  noDemoData: "No demo data",
  pullUpdate: "Pull down to refresh",
  pullRelease: "Release to refresh",
  pullRefreshing: "Refreshing…",
  pullFailed: "Update failed. Please try again.",
  hideToast: "Hidden on this device only; restore from Settings",
  restoreToast: "Restored",
  archiveConfirmTitle: "Archive session",
  archiveConfirmText: "Archiving also archives it on the PC (read-only)",
  archiveSuccess: "Archived and synced to the PC",
  alreadyArchived: "This session is already archived",
  archiveBusy: "Archiving, please wait",
  archiveLegacy: "The PC gateway is too old to archive. Update the PC and try again.",
  archiveFailed: "Archive failed. Please try again later.",
  archNotFound: "Session not found or already hidden",
  archConflict: "The session is running and cannot be archived. Try again later.",
  archForbidden: "This session cannot be archived (handle subagent sessions on the PC)",
  archPeerOffline: "PC is offline; cannot archive",
  archTimeout: "Archive request timed out. Please try again later.",
  archRateLimited: "Too many requests; please try again later",
  archPrecheckPeerOffline: "PC offline",
  sessionUnreadable: "This session is unreadable (possibly a subagent session). View it on the PC.",
  archivedReadonly: "Archived sessions are read-only; unarchive on the PC before sending",
  scopeAll: "All",
  scopePhone: "Phone only",
  scopePc: "PC only",
  keepaliveLabelOff: "Off",
  keepaliveLabelHours: "12h",
  keepaliveLabelDays: "24h",
  keepaliveLabelWeeks: "7d",
  keepaliveLabelAlways: "Forever",
  connGreen: "Connected",
  connE2eReady: "End-to-end encryption ready",
  connE2eNotReady: "End-to-end encryption not ready",
  connRed: "PC offline",
  connReconnecting: "Reconnecting…",
  connHandshaking: "Handshaking…",
  connConnecting: "Connecting…",
  connDisconnectedWithLast: "Disconnected (last online {time})",
  connDisconnected: "Disconnected",
  transportDirectLan: "LAN direct",
  transportDirectRemote: "Cross-network direct",
  transportRelay: "Relay connection",
  soundTitle: "New message sound",
  soundDesc: "Play a short sound when a new reply arrives (in the current or other sessions; separate from auto read-aloud and can coexist). Foreground only; background/locked-screen playback is not guaranteed.",
  fastPairingTitle: "Quick pairing (auto-confirm SAS)",
  fastPairingDesc: "Automatically confirms the SAS after scan/paste submit, skipping manual comparison; use only in trusted environments.",
  pairTimeoutMessage: "Pairing timed out: confirm within 2 minutes; regenerate the QR code and try again",
  pairCountdown: "Confirm pairing within {n} s (regenerate the QR code if it times out)",
  pairFailPrefix: "Pairing failed: ",
  pairFailRetry: "Pairing failed: please try again",
  stFreqLaunch: "On launch",
  stFreqDaily: "Daily",
  stFreqWeekly: "Weekly",
  stFreqOff: "Off",
  stRestoreAllTitle: "Restore all hidden sessions",
  stRestoreAllDesc: "Restore all sessions hidden on this device to the list (local only; the PC is unaffected).",
  stRestoreAllDone: "Restored all hidden sessions",
  stOnlineVoiceTitle: "Online speech recognition (not configured)",
  stOnlineVoiceDesc: "Audio would leave the device and be sent to the configured online recognition service. No online engine is configured, so the switch stays off; configure a service in a later step before enabling it.",
  stOnlineTtsTitle: "Online speech synthesis (not configured)",
  stOnlineTtsDesc: "Text to be read aloud would leave the device and be sent to the configured online TTS service. Off by default; no online TTS is configured, so the switch stays off.",
  stUnpairTitle: "Unpair",
  stUnpairDesc: "Deletes the relay token and HUKS device key on this device; you will need to generate a new QR code on the PC to pair again.",
  stUnpairDone: "Unpaired",
  stRotateTitle: "Rotate key",
  stRotateDesc: "Deletes the non-exportable static device key in HUKS and unpairs; pair again with the new key.",
  stRotateDone: "Device key rotated. Pair again.",
  stClearDataTitle: "Clear local data",
  stClearDataDesc: "Clears the following data on this device:\n• Pairing: relay token, device key, pairing metadata, pending requests\n• All settings and preferences (including the anonymous stats switch, UI language, appearance, voice/update/direct-connect settings; the update install ID is regenerated)\n• Local session records: drafts, hidden sessions, read positions, pin/order and pin-sync metadata, plus in-memory session list and messages\n• Privacy data: anonymous stats ID and report debounce state, feedback draft, encrypted local feedback receipts and their key\n\nNot cleared: sessions, archives and workspace data on your PC (PC Host); stats and feedback already submitted to the DSHPlug server; data of other apps, accounts or servers. To delete server-side data, contact the developer as described in the privacy notice.",
  stClearDataDone: "Local data cleared",
  stNewVersionDialogTitle: "New version available: v{version}",
  stSizeLabel: "Size: {size}",
  stStageADialogNote: "Stage A: download from the official site and install manually (no automatic download/install, no forced restart).",
  stGoOfficial: "Download from official site",
  stTtsUnavailable: "Offline TTS unavailable: showing text only",
  stTtsVoicesPrefix: "Available offline voices: ",
  stTtsVoicesSep: ", ",
  stTtsVoicesUnavailable: "Offline voices unavailable; showing text only",
  stTtsProbeFailed: "Offline voice detection failed; showing text only",
  stSessionDisplayTitle: "Session list display",
  stShowActive: "Show active sessions",
  stShowActiveDesc: "On by default; when off, active sessions are hidden from the list",
  stShowArchived: "Show archived sessions",
  stShowArchivedDesc: "Off by default; archived sessions are history-only until unarchived on the PC",
  stBothOffHint: "With both off, the list shows “All sessions are hidden” rather than “No sessions”.",
  stScopeTitle: "Session scope",
  stScopeDesc: "Filter by workspace ownership: All (default) / Phone only / PC only. Changing it resets paging and refreshes while keeping the title search and archive display settings.",
  stScopeTail: ". The Phone scope is the workspace mapped to DshMobile/phone-sessions on the PC.",
  stHiddenTitle: "Hidden sessions",
  stHiddenDesc: "Swipe-left “Delete” hides the session on this device only and leaves the PC untouched; restoring brings it back to the list. Only the session ID and title are stored here.",
  stHiddenEmpty: "No hidden sessions",
  stHiddenCount: "{n} total",
  stRestoreAll: "Restore all",
  stSessionIdPrefix: "Session ID: ",
  stRestore: "Restore",
  stVoiceEngineTitle: "Voice engine",
  stVoiceEngineDesc: "Default: PC offline (hold to talk → E2E to PC → SenseVoice on PC transcribes → auto-send; send text instead if you need to edit)",
  stVoicePcOffline: "PC offline (default)",
  stVoicePhoneOffline: "Phone offline",
  stVoiceOnline: "Online",
  stPhoneOfflineToast: "Phone offline recognition is not available yet (Core Speech Kit detection and adaptation are planned for a later version)",
  stVoiceEngineHint: "Phone offline recognition: available when supported (not wired yet); Online: no online engine configured, so it is greyed out and off.",
  stOnlineSwitchTitle: "Online capabilities (off by default)",
  stOnlineAsr: "Online speech recognition",
  stOnlineAsrDesc: "No online engine configured (switch stays off; no automatic fallback to online)",
  stOnlineTtsSwitch: "Online speech synthesis (reply read-aloud)",
  stOnlineTtsSwitchDesc: "No online TTS configured (only on-device offline TTS is available)",
  stOnlineConfirmHint: "Enabling online capabilities requires a second confirmation stating that “audio/text will leave the device”; it cannot be enabled while unconfigured.",
  stReadAloudTitle: "Reply read-aloud (on-device offline TTS; manual by default)",
  stReadAloudDesc: "Auto mode: reads new assistant replies aloud when they arrive; failures fall back to text with a notice.",
  stReadOff: "Off",
  stReadManual: "Manual",
  stReadAuto: "Auto",
  stProbeTts: "Check on-device offline TTS availability",
  stOtaCheckTitle: "Check for updates",
  stOtaTrustPending: "Internal candidate (update public key pending)",
  stOtaCurrentVersion: "Current version: v{version} ({code})",
  stOtaTrustPendingHint: "This is an internal candidate build: the official update key is pending, so online update checks fail with a notice instead of falsely reporting “up to date”.",
  stOtaNotChecked: "Not checked yet",
  stOtaLastCheck: "Last checked: {time}",
  stOtaNewVersion: "New version available: v{version} ({code})",
  stOtaChannelSize: "Channel: {channel} · Size: {size}",
  stOtaChannelBeta: "Beta channel",
  stOtaChannelStable: "Stable channel",
  stOtaReleaseNotes: "Release notes",
  stOtaCompat: "Compatibility: PC gateway ≥ v{minGateway}; protocol app {app} / gateway {gw}",
  stOtaStageANote: "Stage A: only notifies of a new version and opens the official download page; you download manually and confirm the system install. No automatic download/install or forced restart.",
  stOtaChecking: "Checking for updates…",
  stOtaOfficialManual: "Official site download",
  stOtaOfficialUrl: "Official download page: {url} (may not be live yet; try again later if it does not open)",
  stOtaAutoCheck: "Automatic update checks",
  stOtaAutoCheckDesc: "Checks once a day by default, delayed after launch; change the frequency below. Failures are shown only in this card.",
  stOtaBeta: "Beta channel",
  stOtaBetaDesc: "Receive beta updates when enabled",
  stOtaWifiOnly: "Wi-Fi only downloads",
  stOtaWifiOnlyDesc: "Download updates only over Wi-Fi (recommended). Stage A checks the manifest only and downloads nothing; this switch is for the later download flow.",
  stServerTitle: "Server address (read-only after pairing; changing it requires pairing again)",
  stServerUnpaired: "Not paired (no server address)",
  stDeviceNamePrefix: "Device name: ",
  stHostFpPrefix: "PC fingerprint: ",
  stDeviceIdPrefix: "Device ID: ",
  stLanDirect: "LAN direct",
  stLanDirectDesc: "When on the same LAN as the PC, prefer direct LAN transfer (less data, lower latency); falls back to the relay automatically if probing fails. Inactive until paired.",
  stSrflx: "Cross-network direct",
  stSrflxDesc: "When the PC is not on the same LAN, STUN probing tries a direct cross-network connection (less data, lower latency); falls back to the relay automatically. Requires “LAN direct” to be on; inactive until paired.",
  stKeepaliveTitle: "Connection keepalive",
  stKeepaliveDesc: "Keepalive is the time limit for “auto-reconnect + periodic probing”, not a guarantee of staying online; while the screen is off it shows “last online” honestly.",
  stKeepaliveAlwaysNote: "Forever mode: keeps reconnecting automatically after screen-off/network loss and probes every 5 minutes (a connection attempt is a probe; no extra app frames). May increase battery and data use.",
  stKeepaliveHintSuffix: " is the highest tier; with no tier selected, behavior stays as before (foreground event-driven backoff reconnect).",
  stVersionDiagTitle: "Version & diagnostics",
  stVersionLine: "DSH手控 {version} (bundleName show.trae.dshmobile)",
  stProtocolLine: "Protocol v1 / suite x25519-hkdf-sha256-aes256gcm-v1",
  stDiagLog: "Redacted diagnostic logs",
  stDiagLogDesc: "Logs only events/error codes/byte counts; no tokens, message bodies, images, audio, or pairing secrets",
  stDemoData: "Local demo data (placeholder, UI preview only)",
  stDemoDataDesc: "When on, the session list shows a “Demo data” marker; these are not real sessions",
  pairScannedWritten: "Pairing content recognized and filled in; the full content was copied to the system clipboard. Clear the clipboard after pairing; do not forward it or take screenshots.",
  pairScannedWriteFailed: "Pairing content recognized and filled in, but writing to the system clipboard failed; submit directly or retry scanning/pasting later.",
  pairInviteFilledV2: "v2 pairing invite filled in; enter the 8-digit code shown on the PC (submits automatically after 8 digits).",
  pairClipboardReadFailed: "Could not read the clipboard; long-press the input box to paste via the system",
  pairNeedInviteFirst: "Scan the PC QR code or paste the invite JSON first; entering only an 8-digit code will not start pairing",
  pairVersionUnsupported: "Unsupported pairing content version; update the app and try again",
  pairClipboardCleared: "System clipboard cleared",
  pairClipboardClearFailed: "Failed to clear the clipboard; clear it manually",
  pairCodePrefix: "Code: ",
  pairTitle: "Pair with PC",
  pairDeviceNamePrefix: "Device name: ",
  pairScanning: "Scanning…",
  pairScanQr: "Scan QR code",
  pairContentLabel: "Pairing content (JSON): filled by scanning, or paste/type manually",
  pairPasteNoAuth: "Paste permission was not granted; long-press the input box to paste via the system",
  pairBusy: "Pairing…",
  pairStart: "Start pairing",
  pairPasteHint: "Paste fallback: without a camera or if scanning fails, tap “Paste” above to fill the copied pairing invite JSON into the box, then tap “Start pairing”. Pasting is always user-triggered; the app never reads the clipboard in the background.",
  pairCodeSectionTitle: "8-digit code pairing (scan or paste the invite JSON first)",
  pairCodeSectionDesc: "When the PC QR code/invite has no embedded code, enter the 8-digit code shown on the PC; pairing starts automatically after 8 digits (shown as XXXX-XXXX).",
  pairCodePlaceholder: "8-digit code shown on the PC (XXXX-XXXX)",
  pairCodeNeedV2: "Scan the QR code or paste the v2 invite JSON first; entering only an 8-digit code will not start pairing (no invite-less weak mode).",
  pairGuideTitle: "How to use",
  pairGuideBody: "1. Start pairing on the PC and show the QR code (it includes an 8-digit code by default, or the invite JSON and code can be shown separately).\n2. On the phone tap “Scan QR code”: after a successful scan the full pairing content is copied to the system clipboard, filled in, and submitted.\n3. If the QR code/invite has no code, enter the 8-digit code shown on the PC (submits automatically at 8 digits).\n4. Check that the 6-digit SAS matches on the PC and phone, then tap “Match, confirm pairing”.\n5. Without a camera, tap “Paste” to fill the clipboard content and tap “Start pairing”.\nNote: the pairing content in the clipboard/input box is a one-time secret; tap “Clear pairing clipboard” after pairing and do not forward it or take screenshots.",
  pairClearClipboard: "Clear pairing clipboard",
  pairWaitingHost: "Waiting for the PC…",
  pairWaitingTimeoutNote: "Pairing times out about 2 minutes after the connection is established; confirm on the PC in time.",
  pairSasCheck: "Check that the 6-digit SAS matches between the PC and the phone",
  pairLocalConfirmHint: "Local confirmation is required: confirm the SAS on the one-time PC card first, then tap “Match, confirm pairing” on the phone.",
  pairHostFpPrefix: "PC fingerprint: ",
  pairSasMismatchWarn: "If the SAS on the PC does not match, cancel immediately (a man-in-the-middle may be present).",
  pairSasMismatch: "They differ, cancel",
  pairSasMatch: "They match, confirm",
  pairConfirming: "SAS confirmed; waiting for the PC to finish pairing and issue device credentials…",
  pairSuccess: "Paired",
  pairSuccessDesc1: "Device record saved; the relay token is stored in Asset Store Kit (never displayed or written to Preferences).",
  pairSuccessDesc2: "One-time pairing content is still in the clipboard; tap “Clear pairing clipboard” to remove it.",
  pairGoList: "Go to session list",
  pairFailedRetryHint: "Edit the pairing content/code above and tap “Retry”, or regenerate the QR code/invite and scan or paste again.",
  detailTitle: "Session",
  detailNoSession: "No session selected",
  detailSessionFallback: "Session",
  detailLoadingHistory: "Loading history…",
  detailPickLimit: "Image not added: limit reached (max 4 images, ≤4 MiB each, ≤8 MiB total)",
  detailImageOverLimit: "Images exceed the limit (max 4 images, ≤4 MiB each, ≤8 MiB total)",
  detailTtsPaused: "Reading paused",
  detailTtsSpeaking: "Reading the assistant reply aloud (offline TTS)",
  detailPendingPrefix: "Images to send ",
  detailPendingNote: " (JPEG ≤2048px, EXIF/GPS removed)",
  detailBigPreviewHint: "Image preview (tap here or the thumbnail again to close)",
  detailSendImage: "Send images",
  lastOnlinePrefix: "last online ",
  lastOnlineWrapped: " (last online {time})",
  errInvalidArgument: "Invalid request parameters.",
  errAuthFailed: "Device authentication failed. Pair again.",
  errNotFound: "The session does not exist or is hidden.",
  errConflict: "The session is busy or the request conflicts. Try again later.",
  errTooLarge: "The content exceeds the size limit.",
  errRateLimited: "Too many requests. Try again later.",
  errPeerOffline: "The computer is offline.",
  errTimeout: "The request timed out.",
  errInputRequired: "Requires action on the computer.",
  errVoiceUnavailable: "Voice transcription is unavailable on the computer.",
  errGatewayRestarted: "The gateway restarted. Try again.",
  errVersionUnsupported: "Incompatible protocol version.",
  errSuiteUnsupported: "Incompatible cipher suite.",
  errHostFingerprintMismatch: "The computer fingerprint did not match. Pairing was stopped.",
  errPairingExpired: "Pairing expired. Regenerate it on the computer.",
  errPairingBadProof: "Pairing verification failed. Try again.",
  errPairingAttemptsExhausted: "Pairing attempts exhausted. Regenerate the invite.",
  errHostHelloTimeout: "Pairing timed out. Start pairing again.",
  errPairingUsed: "The pairing code was already used. Regenerate it.",
  errSeqReplayed: "A replayed frame was detected. The connection was closed.",
  errAeadAuthFailed: "Message authentication failed.",
  errRekeyRequired: "The session key must be renegotiated.",
  errFailedCode: "Operation failed ({code}).",
  pairCodeOnlyDigits: "The code may contain only 8 digits (0-9).",
  pairCodeLength: "The code must be 8 digits (currently {n}).",
  pairBadQrFields: "Not a valid DSH pairing QR code (missing or malformed fields).",
  pairTooLarge: "The QR code content is too long to be a DSH pairing QR code.",
  pairQrExpired: "The pairing QR code expired. Regenerate it on the computer.",
  pairInviteV2BadFields: "Not a valid DSH pairing invite (v2 fields missing or malformed).",
  pairHostFpMismatch: "The host fingerprint check for the pairing invite failed. Regenerate it.",
  pairSuiteUnsupported: "The pairing invite's cipher suite is unsupported. Update the app or regenerate it.",
  pairMhfUnsupported: "The pairing invite's code derivation parameters are unsupported. Update the app or regenerate it.",
  pairEmbeddedCodeBad: "The code embedded in the QR code is malformed. Regenerate it on the computer.",
  pairEmptyPayload: "No pairing content recognized. Try again or use \"Paste JSON\".",
  pairNotJson: "Not a valid DSH pairing QR code (content is not JSON).",
  pairNotDsh: "This is not a DSH pairing QR code.",
  pairNotCodeInvite: "This is not an 8-digit code pairing invite.",
  pairClipboardEmpty: "The clipboard is empty or could not be read. Long-press the input box to use system paste.",
  pairFilledButPrefix: "Content filled, but ",
  pairCheckRetrySuffix: "; check it and try again.",
  pairFilledTapStart: "Pairing content filled. Tap \"Start pairing\" to submit.",
  pairNeedInviteFirstShort: "Scan or paste the computer's invite JSON first; entering only an 8-digit code will not start pairing.",
  pairDirectQrNoCode: "This is a direct pairing QR code; no 8-digit code is needed. Tap \"Start pairing\".",
  pairCodeMismatch: "The entered code does not match the code embedded in the QR code. Scan again or check the code.",
  pairEnterCode: "Enter the 8-digit code shown on the computer.",
  pairCodeEightDigits: "The code must be 8 digits.",
  pairScanCancelled: "Scan cancelled.",
  pairScanServiceError: "The scan service failed. Try again or use \"Paste JSON\".",
  pairScanParamError: "Invalid scan parameters. Try again or use \"Paste JSON\".",
  pairScanFailedCode: "Scan failed (error code {code}). Try again or use \"Paste JSON\".",
  pairScanFailed: "Scan failed. Try again or use \"Paste JSON\".",
  pairScanEmpty: "No QR code content recognized. Try again or use \"Paste JSON\".",
  pairFailShort: "Pairing failed.",
  pairBadErrorFrame: "Pairing failed: an invalid pairing error message was received. Regenerate the invite on the computer.",
  pairCodeWrongProof: "Wrong code or computer identity verification failed. Check the 8-digit code and try again.",
  pairUnsupportedVersionPrefix: "This version is not supported yet",
  pakeErrConfirmFailed: "Incorrect 8-digit code or pairing verification failed. Check the code shown on the computer and try again.",
  pakeErrRemaining: " ({n} attempts left)",
  pakeErrAttemptsExhausted: "Pairing attempts exhausted. Regenerate the pairing invite on the computer.",
  pakeErrExpired: "The pairing invite expired. Regenerate it on the computer.",
  pakeErrSuperseded: "The pairing invite was replaced by a newer one. Scan or paste the latest invite.",
  pakeErrNotFound: "The pairing invite is invalid or no longer valid. Regenerate it on the computer.",
  pakeErrUsed: "The pairing invite was already used. Regenerate it on the computer.",
  pakeErrState: "Unexpected pairing state. Cancel and try again.",
  pakeErrSchemaInvalid: "Unsupported pairing message format. Update the app or regenerate it.",
  pakeErrFailed: "Code pairing verification failed. Check the 8-digit code and try again.",
  pakeErrUnavailable: "8-digit code pairing is not enabled on the computer. Use QR code pairing instead.",
  pakeErrGeneric: "Pairing failed. Regenerate the pairing invite on the computer.",
  listTimeoutRetrying: "Request timed out. Retrying…",
  listTimeoutRetryHint: "Request timed out. Tap \"Refresh\" to retry.",
  listRateLimitedRetrying: "Too many requests. Retrying…",
  listRateLimitedRetryHint: "Too many requests. Tap \"Refresh\" later to retry.",
  stLoadSettingsFailed: "Failed to read local settings.",
  errConfirmFailed: "Confirmation failed.",
  errSavedCredentialInvalid: "The saved pairing credential is missing or invalid. Pair again.",
  errDeviceKeyUnavailable: "The device key is unavailable.",
  errConnectRetry: "Connection failed. Retrying automatically.",
  errPcNotConnected: "The computer is not connected.",
  errLoadFailed: "Failed to load.",
  errNewSessionFailed: "Failed to create.",
  errHistoryLoadFailed: "Failed to load history.",
  errContentEmpty: "Content is empty.",
  errPcNotConnectedRetry: "The computer is not connected. Retry the same request later.",
  errTooManyImages: "At most 4 images.",
  errImageTooLarge: "Each image must be 4 MiB or less.",
  errImagesTotalTooLarge: "Total images must be 8 MiB or less.",
  errImageDataGone: "The image data is no longer in memory. Select the image again to send.",
  errMessageContentGone: "The message content is no longer available. Enter it again.",
  errPcNotConnectedImage: "The computer is not connected. Images cannot be read right now.",
  errImageReadFailed: "Failed to read the image.",
  demoSessionReview: "Demo session: Plan review",
  demoSessionBuild: "Demo session: Build troubleshooting",
  demoWorkspace: "Demo workspace",
  demoMessageProgress: "Please summarize today's progress.",
  demoReplySummary: "**Progress summary**\\n- Protocol alignment complete\\n- Current: image and voice integration",
  ttsOfflineFailCode: "Offline speech failed ({code}); showing text only.",
  ttsInitUnavailable: "On-device offline TTS is unavailable; showing text only.",
  ttsNotInitialized: "Offline speech is not initialized; showing text only.",
  ttsReadFailed: "Speech failed; showing text only.",
  ttsPauseFailed: "Failed to pause.",
  ttsResumeFailed: "Failed to resume.",
  stStatsTitle: "Anonymous usage stats",
  stStatsDesc: "Sent only after you turn this on: app version, platform, OS major version, language, release channel, anonymous install ID and time. No location or behaviour data. Off by default.",
  stStatsNote: "Nothing is sent immediately after enabling: one report on the first launch after 24 hours or when the version changes. Failures are silent and never block the app.",
  stStatsApiLabel: "API base URL",
  stStatsApiDesc: "Custom DSHPlug API base URL (default https://dshplug.cn; https only, http://127.0.0.1 is allowed for local debugging).",
  stStatsApiSave: "Save URL",
  stStatsApiSaved: "API base URL saved",
  stStatsApiInvalid: "Invalid URL: use https (http://127.0.0.1 or http://localhost for local debugging).",
  stStatsResetLabel: "Reset anonymous stats ID",
  stStatsResetDone: "Anonymous stats ID reset; the stats switch keeps its current setting; the next report will use the new ID.",
  stStatsResetFailed: "Reset failed. Try again later.",
  stFeedbackTitle: "Send feedback",
  stFeedbackDesc: "Report a bug, suggest a feature or send other feedback. Submitted in-app only and never published.",
  stFeedbackButton: "Open feedback",
  fbPageTitle: "Feedback",
  fbPrivacyNote: "Note: feedback is used only to improve DSH手控 and is never published. Submitting uploads your text, optional contact and selected images (the server strips image metadata). Images are chosen with the system picker, no gallery permission is requested. Do not include passwords or keys.",
  fbTypeLabel: "Feedback type",
  fbTypeBug: "Bug report",
  fbTypeFeature: "Feature request",
  fbTypeOther: "Other",
  fbContentLabel: "Feedback (5-2000 characters)",
  fbContentPlaceholder: "Describe the problem or suggestion...",
  fbContentCount: "{n}/2000",
  fbContactLabel: "Contact (optional, up to 120 characters)",
  fbContactPlaceholder: "Email or other contact",
  fbAttachmentsLabel: "Image attachments (up to 3, max 5 MB each)",
  fbPickImage: "Choose images",
  fbRemoveImage: "Remove",
  fbSubmit: "Submit feedback",
  fbSubmitting: "Submitting...",
  fbUploading: "Uploading image {n}/{total}...",
  fbSuccess: "Feedback submitted, ID {id}. Check status and replies in My feedback.",
  fbMyTitle: "My feedback",
  fbMyEmpty: "No feedback yet",
  fbMyRefreshAll: "Refresh all statuses",
  fbMyQuery: "Check status",
  fbMyQuerying: "Checking...",
  fbMyStatusNew: "New",
  fbMyStatusTriaged: "Triaged",
  fbMyStatusReplied: "Replied",
  fbMyStatusClosed: "Closed",
  fbMyStatusSpam: "Spam",
  fbMyStatusUnknown: "Unknown status",
  fbMyReplyLabel: "Reply:",
  fbMyCreatedAt: "Submitted: {time}",
  fbMyUpdatedAt: "Updated: {time}",
  fbMyRepliedAt: "Replied: {time}",
  fbMyQueryFailed: "Status check failed",
  fbDelete: "Delete local record",
  fbDeleteTitle: "Delete local feedback receipt",
  fbDeleteConfirm: "Deletes only the local feedback receipt; feedback already submitted to the server is not affected. The receipt and its status-query credential are removed from this device. To delete server-side data, contact the developer using the details in the privacy notice.",
  fbDeleteDone: "Local feedback receipt deleted",
  fbErrContent: "Feedback must be 5-2000 characters",
  fbErrType: "Choose a feedback type",
  fbErrContact: "Contact must be 120 characters or fewer",
  fbErrTooMany: "Up to 3 images",
  fbErrImageSize: "Each image must be 5 MB or smaller",
  fbErrAnon: "Anonymous ID is unavailable. Restart the app and try again.",
  fbErrNetwork: "No network or timed out. Your draft is kept; try again later.",
  fbErrRateLimited: "Too many requests. Try again in {sec} s; your draft is kept.",
  fbErrMedia: "Unsupported image format. Choose another image.",
  fbErrNotFound: "Feedback was not found or verification failed",
  fbErrInvalid: "The submission was rejected. Check it and try again.",
  fbErrServer: "Service unavailable. Try again later; your draft is kept.",
  fbErrBadResponse: "Unexpected response. Try again later; your draft is kept.",
  fbErrUnknown: "Submission failed ({code}); your draft is kept",
  fbErrUploadPrefix: "Image upload failed: ",
  fbErrQueryPrefix: "Status check failed: ",
};

export const UI_TEXTS_KO: UiTexts = {
  privacyTitle: "개인정보 처리방침",
  privacyBody: "DSH手控 사용을 환영합니다. 사용 전 개인정보 처리방침을 읽고 동의해 주세요:\n\n· 페어링 및 세션 데이터는 종단 간 암호화되어 전송되며, 세션 본문 외 민감 정보는 기기에 저장하지 않습니다;\n· 통계·피드백 기능은 기본 비활성이며, 명시적으로 동의한 경우에만 익명으로 수집됩니다;\n· 전체 개인정보 처리방침(수집 범위 및 권리)은 아래 링크에서 확인하세요.",
  privacyLinkText: "개인정보 처리방침 전문 (dshplug.cn/privacy.html)",
  privacyAgree: "동의하고 계속",
  privacyDecline: "동의하지 않고 종료",
  appBack: "뒤로",
  appCancel: "취소",
  appRetry: "다시 시도",
  appRefresh: "새로고침",
  appLater: "나중에",
  appGotIt: "확인",
  appClear: "지우기",
  appClearAction: "지우기",
  appDelete: "삭제",
  appArchive: "보관",
  appArchived: "보관됨",
  appPin: "고정",
  appUnpin: "고정 해제",
  pinnedSection: "고정됨",
  sessionDragHint: "세션을 길게 눌러 끌어서 정렬하고, 왼쪽으로 밀어 고정하세요",
  sessionPinnedToast: "고정됨",
  sessionUnpinnedToast: "고정 해제됨",
  sessionDragging: "끄는 중",
  sessionListDiffTitle: "세션 목록 부분 새로고침(실험)",
  sessionListDiffDesc: "기본 꺼짐; 켜면 변경된 세션 카드만 업데이트합니다. 끄면 전체 목록 새로고침으로 되돌아갑니다(로컬 전용, PC/프로토콜 변경 없음).",
  pinArchived: "보관된 세션은 고정할 수 없습니다",
  pinFailed: "고정하지 못했습니다. 나중에 다시 시도하세요",
  unpinFailed: "고정을 해제하지 못했습니다. 나중에 다시 시도하세요",
  pinLocalOnlyHint: "PC 버전이 오래되어 고정이 이 기기에만 적용됩니다",
  appSettings: "설정",
  appPair: "페어링",
  appAll: "전체",
  parenOpen: " (",
  parenClose: ")",
  appearanceTitle: "화면 모드",
  appearanceDesc: "라이트/다크/시스템 따르기를 선택하세요. 전환 즉시 적용되며 재시작이 필요 없습니다.",
  portraitLockTitle: "세로 화면 잠금",
  portraitLockDesc: "켜면 화면을 세로 방향으로 고정합니다. 끄면 시스템 설정을 따르며 화면이 회전할 수 있습니다.",
  appearanceLight: "라이트",
  appearanceDark: "다크",
  appearanceSystem: "시스템 따르기",
  appearanceAppliedLight: "화면 모드 변경: 라이트",
  appearanceAppliedDark: "화면 모드 변경: 다크",
  appearanceAppliedSystem: "화면 모드 변경: 시스템 따르기",
  workspaceDefault: "기본 작업 공간",
  sectionGeneral: "일반",
  sectionVoice: "음성",
  sectionUpdate: "업데이트",
  sectionConnection: "연결",
  sectionAbout: "정보",
  langTitle: "언어",
  langDesc: "표시 언어를 선택하세요. 전환 즉시 적용되며 재시작이 필요 없습니다.",
  langSystem: "시스템 따르기",
  langZhHans: "중국어(간체)",
  langZhTw: "중국어(번체)",
  langEn: "영어",
  langKo: "한국어",
  langCurrentPrefix: "현재: ",
  langCurrentSystemPrefix: "현재(시스템 따르기): ",
  composerPlaceholder: "메시지 입력…",
  composerImage: "이미지",
  composerSend: "전송",
  msgReply: "답장",
  composerTooLong: "내용이 32 KiB 제한을 초과했습니다. 줄인 후 보내세요",
  quoteDoneHint: "입력창에 인용했습니다",
  quoteAppendedHint: "인용을 추가했습니다(기존 초안 유지)",
  quoteTruncatedHint: "이 메시지는 잘려 있어 현재 제공된 본문만 인용합니다",
  draftTooLongHint: "초안이 너무 길어 처음 256 KiB만 저장됩니다",
  voiceSendModeTitle: "음성 전송 방식",
  voiceSendModeHold: "누르고 말하기",
  voiceSendModeTap: "한 번 눌러 말하기",
  voiceTapStopLabel: "다시 눌러 보내기",
  voiceBtnIdle: "음성",
  voiceBtnA11y: "눌러서 말하기",
  voiceBtnSend: "놓아서 전송",
  voiceBtnCancel: "놓아서 취소",
  voiceBtnTranscribing: "변환 중…",
  voiceRecordHint: "놓아서 전송, 위로 밀어 취소",
  voiceTapRecordHint: "음성 버튼을 다시 눌러서 중지하고 보내기",
  voiceCancelHint: "놓아서 취소",
  voiceTranscribingDetail: "변환 중…(오디오는 E2E로 PC의 SenseVoice에 전송되며 이 기기에 저장되지 않습니다)",
  voiceAutoSendHint: "변환 후 자동 전송; 편집이 필요하면 텍스트로 전송하세요",
  voicePermissionNote: "권한 안내: 음성 변환용 오디오 녹음에만 사용됩니다. 오디오는 종단간 암호화되어 PC로 전송되며 앨범/로컬 파일에 저장되지 않습니다.",
  voiceEmptyResult: "음성을 인식하지 못했습니다. 다시 시도하세요.",
  voicePermissionDenied: "마이크 권한이 없어 음성 입력을 사용할 수 없습니다. 텍스트/이미지는 계속 사용할 수 있습니다.",
  voiceStartFailed: "녹음 시작 실패(기기/권한 제한)",
  voiceEmptyCapture: "오디오 데이터를 수집하지 못했습니다(마이크 응답 없음). 다시 시도하세요.",
  voiceTooShort: "누른 시간이 너무 짧습니다. 길게 누르며 말한 뒤 놓으세요",
  voiceCancelled: "녹음이 취소되었습니다",
  voiceTranscribeOffline: "PC가 오프라인이거나 페어링되지 않아 변환할 수 없습니다. 다시 연결/페어링 후 재시도하세요",
  voiceTranscribeTimeout: "변환 시간 초과. 다시 시도하거나 텍스트로 입력하세요",
  voiceTranscribeUnavailable: "PC 음성 변환이 불가합니다. 다시 시도하거나 텍스트로 입력하세요",
  voiceTranscribeFailed: "변환 실패. 다시 시도하거나 텍스트로 입력하세요",
  voiceBlockedReadonly: "보관된 세션은 읽기 전용입니다. PC에서 보관을 해제한 후 전송하세요",
  voiceBlockedUnavailable: "현재 세션에서는 음성을 전송할 수 없습니다",
  voiceTranscribeAuthFailed: "기기 인증에 실패했습니다. 다시 페어링하세요",
  voiceTranscribeRateLimited: "요청이 너무 많습니다. 잠시 후 다시 시도하세요",
  voiceTranscribeGatewayRestarted: "게이트웨이가 재시작되었습니다. 다시 시도하세요",
  voiceTranscribeFailedCode: "작업 실패({code}). 다시 시도하거나 텍스트로 입력하세요",
  pickerFailed: "이미지 선택 실패",
  pickerProcessing: "처리 중…",
  pickerChoose: "이미지 선택",
  msgStateSending: "전송 중…",
  msgStateSubmitted: "제출됨",
  msgStateProcessing: "처리 중…",
  msgStateReplied: "응답됨",
  msgStateInputRequired: "PC에서 처리 필요",
  msgStateTimeout: "시간 초과",
  msgStateFailed: "실패",
  msgStateCancelled: "취소됨",
  msgImage: "이미지",
  msgImageHistorySuffix: " (기록은 수량만 표시)",
  msgTruncated: "내용이 너무 길어 잘라서 표시합니다",
  msgInterrupted: "이 응답은 중단되었습니다",
  msgCloseImage: "탭하여 큰 이미지 닫기",
  msgRetry: "다시 시도",
  msgRetryTimeoutNote: "시간 초과(같은 requestId로 재시도)",
  msgRetryFailedNote: "실패(같은 requestId로 재시도)",
  msgReadAloud: "읽어주기",
  msgStop: "중지",
  msgAutoReadOn: "자동 읽어주기 켜짐",
  msgPaused: "일시정지됨",
  msgSpeaking: "읽는 중",
  senderSelf: "나",
  senderDsh: "DSH",
  senderSystem: "시스템",
  timeJustNow: "방금",
  timeMinutesAgo: "{n}분 전",
  timeHoursAgo: "{n}시간 전",
  newMessages: "새 메시지",
  backToBottom: "맨 아래로",
  noMessages: "메시지 없음",
  olderNoMore: "처음에 도달",
  olderLoading: "이전 메시지 불러오는 중…",
  olderHint: "위로 밀어 이전 메시지 불러오기",
  chatPullRefresh: "위로 당겨 새로고침",
  chatReleaseRefresh: "놓아서 새로고침",
  chatRefreshing: "새로고침 중…",
  chatRefreshFailed: "새로고침 실패. 다시 시도하세요.",
  pendingInputRequired: "PC 처리 필요(에이전트가 PC 입력을 기다리는 중이며 휴대폰이 대신 응답하지 않습니다)",
  pendingSendFailed: "전송 실패: 재시도 가능(같은 requestId는 멱등)",
  pendingTimeout: "대기 시간 초과: 재시도하거나 기록을 새로고침하세요. 자동으로 다시 제출하지 않습니다",
  pendingProcessing: "처리 중…",
  pendingSubmitted: "제출됨, 응답 대기 중…",
  pendingSending: "전송 중…",
  sessionStatusRunning: "실행 중",
  sessionStatusIdle: "대기",
  countTotal: "총 {n}개",
  countItems: "{n}개",
  phoneWorkspace: "휴대폰",
  groupExpanded: "펼쳐짐",
  groupRecentPreview: "최근 {n}개",
  groupCollapse: "접기",
  groupExpandAll: "모두 펼치기({n})",
  groupUngrouped: "그룹 없음",
  lastActivePrefix: "마지막 활동: ",
  generatingNow: "● 생성 중",
  listDemoBanner: "데모 데이터(자리 표시자, UI 미리보기용이며 실제 세션이 아닙니다)",
  listUnpairedTitle: "아직 PC와 페어링되지 않음",
  listUnpairedDesc: "PC의 DSH에서 일회용 QR 코드를 생성한 뒤(PC에서만 표시), QR 내용을 페어링 페이지에 붙여넣고 SAS를 확인하세요.",
  listGoPair: "페어링하기",
  listPcOffline: "PC 오프라인",
  listConnectingPc: "PC에 연결 중",
  listRelayNoQueue: "릴레이는 메시지를 대기열에 넣지 않습니다. 연결이 복구되면 세션 목록을 새로고침하세요. 미확인 요청은 자동으로 재전송되지 않습니다.",
  listCachedOfflineHint: "오프라인/연결 중 — 마지막 목록 표시",
  listReconnect: "다시 연결",
  listNewSession: "새 세션",
  listSearchPlaceholder: "세션 제목 검색 (공백으로 여러 키워드 구분, Enter로 검색)",
  listGoSettings: "설정으로",
  listLoadFailedHint: "세션 목록을 아직 불러오지 못했습니다. \"새로고침\"을 눌러 다시 시도하세요(\"세션 없음\"으로 표시되지 않습니다).",
  listLoadMore: "더 불러오기",
  filtersHidden: "모든 세션이 숨겨졌습니다. 설정에서 \"보관되지 않은 세션 표시\" 또는 \"보관된 세션 표시\"를 켜세요.",
  noMatchPrefix: "일치하는 세션 없음 “",
  noMatchSuffix: "”",
  archiveUnavailableArchived: "PC가 보관 상태를 제공하지 않아 보관된 세션을 표시할 수 없습니다",
  archiveUnavailableActive: "PC가 보관 상태를 제공하지 않아 보관된 세션이 올바르게 숨겨지지 않을 수 있습니다",
  legacyScopeUnsupported: "PC 게이트웨이 버전이 오래되어 세션 범위 필터를 지원하지 않습니다. PC를 업데이트한 후 다시 시도하세요.",
  legacySearchUnsupported: "PC 게이트웨이 버전이 오래되어 제목 검색을 지원하지 않습니다. PC를 업데이트한 후 다시 시도하세요.",
  allHidden: "모든 세션이 이 기기에서 숨겨졌습니다. 설정의 \"숨긴 세션\"에서 복원하세요.",
  scopeEmpty: "현재 범위에 세션이 없습니다",
  noSessions: "세션 없음",
  noDemoData: "데모 데이터 없음",
  pullUpdate: "아래로 당겨 업데이트",
  pullRelease: "놓아서 업데이트",
  pullRefreshing: "업데이트 중…",
  pullFailed: "업데이트 실패. 다시 시도하세요.",
  hideToast: "이 기기에서만 숨겨졌습니다. 설정에서 복원할 수 있습니다",
  restoreToast: "표시가 복원되었습니다",
  archiveConfirmTitle: "세션 보관",
  archiveConfirmText: "보관하면 PC에서도 보관됩니다(읽기 전용)",
  archiveSuccess: "보관되었으며 PC와 동기화되었습니다",
  alreadyArchived: "이 세션은 이미 보관되었습니다",
  archiveBusy: "보관 중입니다. 잠시 기다리세요",
  archiveLegacy: "PC 게이트웨이 버전이 오래되어 보관을 지원하지 않습니다. PC를 업데이트한 후 다시 시도하세요.",
  archiveFailed: "보관 실패. 잠시 후 다시 시도하세요.",
  archNotFound: "세션이 없거나 숨겨졌습니다",
  archConflict: "세션이 실행 중이라 보관할 수 없습니다. 잠시 후 다시 시도하세요.",
  archForbidden: "이 세션은 보관할 수 없습니다(하위 에이전트 세션은 PC에서 처리하세요)",
  archPeerOffline: "PC가 오프라인이라 보관할 수 없습니다",
  archTimeout: "보관 요청 시간 초과. 잠시 후 다시 시도하세요.",
  archRateLimited: "요청이 너무 많습니다. 잠시 후 다시 시도하세요",
  archPrecheckPeerOffline: "PC 오프라인",
  sessionUnreadable: "이 세션을 읽을 수 없습니다(하위 에이전트 세션일 수 있음). PC에서 확인하세요.",
  archivedReadonly: "보관된 세션은 읽기 전용입니다. PC에서 보관을 해제한 후 전송하세요",
  scopeAll: "전체",
  scopePhone: "휴대폰만",
  scopePc: "PC만",
  keepaliveLabelOff: "끄기",
  keepaliveLabelHours: "12시간",
  keepaliveLabelDays: "24시간",
  keepaliveLabelWeeks: "7일",
  keepaliveLabelAlways: "영구",
  connGreen: "연결됨",
  connE2eReady: "종단간 암호화 준비됨",
  connE2eNotReady: "종단간 암호화 준비되지 않음",
  connRed: "PC 오프라인",
  connReconnecting: "다시 연결 중…",
  connHandshaking: "핸드셰이크 중…",
  connConnecting: "연결 중…",
  connDisconnectedWithLast: "연결 끊김(마지막 온라인 {time})",
  connDisconnected: "연결 끊김",
  transportDirectLan: "LAN 직접 연결",
  transportDirectRemote: "교차 네트워크 직접 연결",
  transportRelay: "릴레이 연결",
  soundTitle: "새 메시지 알림음",
  soundDesc: "새 응답이 도착하면 짧은 알림음을 재생합니다(현재 세션과 다른 세션 모두 적용; 자동 읽어주기와 별개이며 함께 사용 가능). 포그라운드에서만 재생되며 백그라운드/잠금 화면에서는 보장되지 않습니다.",
  fastPairingTitle: "빠른 페어링(SAS 자동 확인)",
  fastPairingDesc: "스캔/붙여넣기 제출 후 SAS를 자동 확인하여 수동 비교를 건너뜁니다. 신뢰할 수 있는 환경에서만 사용하세요.",
  pairTimeoutMessage: "페어링 시간 초과: 2분 내에 확인하세요. QR 코드를 다시 생성한 후 재시도하세요",
  pairCountdown: "{n}초 안에 페어링을 확인하세요(시간 초과 시 QR 코드를 다시 생성하세요)",
  pairFailPrefix: "페어링 실패: ",
  pairFailRetry: "페어링 실패: 다시 시도하세요",
  stFreqLaunch: "시작 시",
  stFreqDaily: "매일",
  stFreqWeekly: "매주",
  stFreqOff: "끄기",
  stRestoreAllTitle: "숨긴 세션 모두 복원",
  stRestoreAllDesc: "이 기기에서 숨긴 모든 세션을 목록으로 복원합니다(이 기기에서만 적용되며 PC에는 영향 없음).",
  stRestoreAllDone: "숨긴 세션을 모두 복원했습니다",
  stOnlineVoiceTitle: "온라인 음성 인식(미설정)",
  stOnlineVoiceDesc: "오디오가 기기를 떠나 설정된 온라인 인식 서비스로 전송됩니다. 현재 온라인 엔진이 설정되지 않아 스위치는 꺼져 있으며, 서비스를 설정한 후에 켤 수 있습니다.",
  stOnlineTtsTitle: "온라인 음성 합성(미설정)",
  stOnlineTtsDesc: "읽을 텍스트가 기기를 떠나 설정된 온라인 TTS 서비스로 전송됩니다. 기본값은 꺼짐이며, 온라인 TTS가 설정되지 않아 스위치는 꺼져 있습니다.",
  stUnpairTitle: "페어링 해제",
  stUnpairDesc: "이 기기의 relay token과 HUKS 기기 키를 삭제합니다. 이후 PC에서 QR 코드를 다시 생성해 페어링해야 합니다.",
  stUnpairDone: "페어링이 해제되었습니다",
  stRotateTitle: "키 교체",
  stRotateDesc: "HUKS의 내보낼 수 없는 정적 기기 키를 삭제하고 페어링을 해제합니다. 새 키로 다시 페어링해야 합니다.",
  stRotateDone: "기기 키가 교체되었습니다. 다시 페어링하세요.",
  stClearDataTitle: "로컬 데이터 지우기",
  stClearDataDesc: "이 기기에서 다음 데이터를 지웁니다:\n• 페어링 정보: 릴레이 토큰, 기기 키, 페어링 메타데이터, 대기 중인 요청\n• 모든 설정과 기본 설정(익명 통계 스위치, UI 언어, 화면 모드, 음성/업데이트/직접 연결 설정 포함; 업데이트 설치 ID는 다시 생성됨)\n• 기기 내 세션 기록: 입력 초안, 숨긴 세션, 읽음 위치, 고정/정렬 및 고정 동기화 메타데이터, 메모리 내 세션 목록과 메시지\n• 개인정보 데이터: 익명 통계 ID와 보고 디바운스 상태, 피드백 초안, 암호화 저장된 기기 내 피드백 영수증과 키\n\n지우지 않음: PC(PC Host)의 세션·보관·작업 공간 데이터, DSHPlug 서버에 이미 제출된 통계·피드백 데이터, 다른 앱·계정·서버의 데이터. 서버 데이터를 삭제하려면 개인정보 안내의 연락처로 개발자에게 문의하세요.",
  stClearDataDone: "로컬 데이터가 삭제되었습니다",
  stNewVersionDialogTitle: "새 버전 발견: v{version}",
  stSizeLabel: "크기: {size}",
  stStageADialogNote: "단계 A: 공식 사이트에서 다운로드하여 수동으로 설치하세요(자동 다운로드/설치 없음, 강제 재시작 없음).",
  stGoOfficial: "공식 사이트에서 다운로드",
  stTtsUnavailable: "오프라인 TTS를 사용할 수 없어 텍스트만 표시합니다",
  stTtsVoicesPrefix: "사용 가능한 오프라인 음색: ",
  stTtsVoicesSep: ", ",
  stTtsVoicesUnavailable: "오프라인 음색을 사용할 수 없어 텍스트만 표시합니다",
  stTtsProbeFailed: "오프라인 음색 감지 실패, 텍스트만 표시합니다",
  stSessionDisplayTitle: "세션 목록 표시",
  stShowActive: "보관되지 않은 세션 표시",
  stShowActiveDesc: "기본값 켜짐. 끄면 목록에 보관되지 않은 세션이 표시되지 않습니다",
  stShowArchived: "보관된 세션 표시",
  stShowArchivedDesc: "기본값 꺼짐. 보관된 세션은 기록만 볼 수 있으며 PC에서 보관을 해제한 후 전송할 수 있습니다",
  stBothOffHint: "둘 다 끄면 세션 목록에 \"모든 세션이 숨겨짐\"이 표시되며 \"세션 없음\"으로 잘못 표시되지 않습니다.",
  stScopeTitle: "세션 범위",
  stScopeDesc: "workspace 소유 기준으로 필터링합니다: 전체(기본) / 휴대폰만 / PC만. 전환하면 페이지를 초기화하고 새로고침하며 제목 검색과 보관 표시 조건은 유지됩니다.",
  stScopeTail: ". 휴대폰 범위는 PC의 DshMobile/phone-sessions에 해당하는 workspace입니다.",
  stHiddenTitle: "숨긴 세션",
  stHiddenDesc: "왼쪽으로 밀어 \"삭제\"하면 이 기기에서만 숨겨지며 PC는 변경되지 않습니다. 복원하면 세션 목록으로 돌아옵니다. 이 기기에는 세션 ID와 제목만 저장됩니다.",
  stHiddenEmpty: "숨긴 세션이 없습니다",
  stHiddenCount: "총 {n}개",
  stRestoreAll: "모두 복원",
  stSessionIdPrefix: "세션 ID: ",
  stRestore: "복원",
  stVoiceEngineTitle: "음성 엔진",
  stVoiceEngineDesc: "기본: PC 오프라인(눌러서 말하기 → E2E로 PC 전송 → PC의 SenseVoice 변환 → 자동 전송; 편집이 필요하면 텍스트로 전송)",
  stVoicePcOffline: "PC 오프라인(기본)",
  stVoicePhoneOffline: "휴대폰 오프라인",
  stVoiceOnline: "온라인",
  stPhoneOfflineToast: "휴대폰 오프라인 인식은 아직 지원되지 않습니다(Core Speech Kit 감지 및 적응은 후속 버전 예정)",
  stVoiceEngineHint: "휴대폰 오프라인 인식: 기기가 지원하면 선택 가능(현재 미연결); 온라인: 온라인 엔진 미설정으로 비활성화되어 꺼져 있습니다.",
  stOnlineSwitchTitle: "온라인 기능 스위치(기본 꺼짐)",
  stOnlineAsr: "온라인 음성 인식",
  stOnlineAsrDesc: "온라인 엔진이 설정되지 않았습니다(스위치 꺼짐 유지, 온라인으로 자동 전환 없음)",
  stOnlineTtsSwitch: "온라인 음성 합성(응답 읽어주기)",
  stOnlineTtsSwitchDesc: "온라인 TTS가 설정되지 않았습니다(기기 내 오프라인 TTS만 사용 가능)",
  stOnlineConfirmHint: "온라인 기능을 켜기 전에 \"오디오/텍스트가 기기를 떠납니다\"라는 안내와 재확인이 필요하며, 현재 미설정이라 켤 수 없습니다.",
  stReadAloudTitle: "응답 읽어주기(기기 내 오프라인 TTS, 기본 수동 읽기)",
  stReadAloudDesc: "자동 모드: 새 어시스턴트 응답이 도착하면 자동으로 읽어줍니다. 실패하면 텍스트만 표시하고 알립니다.",
  stReadOff: "끄기",
  stReadManual: "수동",
  stReadAuto: "자동",
  stProbeTts: "기기 내 오프라인 TTS 사용 가능 여부 확인",
  stOtaCheckTitle: "업데이트 확인",
  stOtaTrustPending: "내부 후보(업데이트 공개 키 확인 대기)",
  stOtaCurrentVersion: "현재 버전: v{version}({code})",
  stOtaTrustPendingHint: "현재 내부 후보 빌드입니다. 공식 업데이트 키 확인 대기 중이라 온라인 업데이트 확인이 실패하며 \"최신 버전\"으로 잘못 표시되지 않습니다.",
  stOtaNotChecked: "아직 확인하지 않음",
  stOtaLastCheck: "마지막 확인: {time}",
  stOtaNewVersion: "새 버전 발견: v{version}({code})",
  stOtaChannelSize: "채널: {channel} · 크기: {size}",
  stOtaChannelBeta: "베타 채널",
  stOtaChannelStable: "안정 채널",
  stOtaReleaseNotes: "업데이트 노트",
  stOtaCompat: "호환 요건: PC 게이트웨이 ≥ v{minGateway}; 프로토콜 app {app} / 게이트웨이 {gw}",
  stOtaStageANote: "단계 A: 새 버전을 알리고 공식 다운로드 페이지로 이동합니다. 수동으로 다운로드하고 시스템 설치를 확인하세요. 자동 다운로드/설치 및 강제 재시작은 없습니다.",
  stOtaChecking: "업데이트 확인 중…",
  stOtaOfficialManual: "공식 사이트 수동 다운로드",
  stOtaOfficialUrl: "공식 다운로드 페이지: {url}(아직 열리지 않았을 수 있으며, 열리지 않으면 나중에 다시 시도하세요)",
  stOtaAutoCheck: "자동 업데이트 확인",
  stOtaAutoCheckDesc: "기본적으로 하루에 한 번 확인하며 시작 후 지연 실행됩니다. 아래에서 주기를 변경할 수 있습니다(실패 시 방해하지 않고 카드에만 표시).",
  stOtaBeta: "베타 채널",
  stOtaBetaDesc: "켜면 베타 버전 업데이트를 받습니다",
  stOtaWifiOnly: "Wi-Fi에서만 다운로드",
  stOtaWifiOnlyDesc: "Wi-Fi에 연결된 경우에만 업데이트를 다운로드합니다(권장). 단계 A는 목록만 확인하고 설치 패키지를 다운로드하지 않으며, 이 스위치는 향후 다운로드 정책용입니다",
  stServerTitle: "서버 주소(페어링 후 읽기 전용, 주소 변경 시 다시 페어링 필요)",
  stServerUnpaired: "페어링되지 않음(서버 주소 없음)",
  stDeviceNamePrefix: "기기 이름: ",
  stHostFpPrefix: "PC 지문: ",
  stDeviceIdPrefix: "기기 ID: ",
  stLanDirect: "LAN 직접 연결",
  stLanDirectDesc: "PC와 같은 LAN에 있으면 LAN 직접 전송을 우선 사용합니다(데이터 절약, 지연 감소). 감지 실패 시 자동으로 릴레이로 전환되며 사용에는 영향이 없습니다. 페어링 전에는 적용되지 않습니다.",
  stSrflx: "교차 네트워크 직접 연결",
  stSrflxDesc: "PC가 같은 LAN에 없으면 STUN 감지로 교차 네트워크 직접 연결을 시도합니다(데이터 절약, 지연 감소). 감지 실패 시 자동으로 릴레이로 전환됩니다. \"LAN 직접 연결\"을 함께 켜야 하며 페어링 전에는 적용되지 않습니다.",
  stKeepaliveTitle: "연결 유지",
  stKeepaliveDesc: "연결 유지는 \"자동 재연결 + 주기적 감지\"의 지속 시간 상한이며 온라인 보장이 아닙니다. 화면이 꺼진 동안에는 \"마지막 온라인\"을 그대로 표시합니다.",
  stKeepaliveAlwaysNote: "영구 모드: 화면 꺼짐/네트워크 복구 후 계속 자동 재연결하며 5분 간격으로 감지합니다(연결 시도 자체가 감지이며 별도 앱 프레임 없음). 배터리와 데이터 사용이 늘어날 수 있습니다.",
  stKeepaliveHintSuffix: " 단계가 최고 단계입니다. 선택하지 않으면 기존 상태를 유지합니다(포그라운드 이벤트 기반 백오프 재연결).",
  stVersionDiagTitle: "버전 및 진단",
  stVersionLine: "DSH手控 {version}(bundleName show.trae.dshmobile)",
  stProtocolLine: "프로토콜 v1 / 제품군 x25519-hkdf-sha256-aes256gcm-v1",
  stDiagLog: "비식별 진단 로그",
  stDiagLogDesc: "이벤트/오류 코드/바이트 수만 기록합니다. token, 본문, 이미지, 오디오, 페어링 비밀은 기록하지 않습니다",
  stDemoData: "로컬 데모 데이터(자리 표시자, UI 미리보기 전용)",
  stDemoDataDesc: "켜면 세션 목록에 \"데모 데이터\" 표시가 나타나며 실제 세션이 아닙니다",
  pairScannedWritten: "페어링 내용을 인식하여 입력했습니다. 전체 내용이 시스템 클립보드에 복사되었습니다. 페어링 후 클립보드를 지우고 전달하거나 캡처하지 마세요.",
  pairScannedWriteFailed: "페어링 내용을 인식하여 입력했지만 시스템 클립보드에 쓰지 못했습니다. 바로 제출하거나 나중에 스캔/수동 붙여넣기를 다시 시도하세요.",
  pairInviteFilledV2: "v2 페어링 초대를 입력했습니다. PC에 표시된 8자리 코드를 입력하세요(8자리 입력 시 자동 제출).",
  pairClipboardReadFailed: "클립보드를 읽지 못했습니다. 입력란을 길게 눌러 시스템 붙여넣기를 사용하세요",
  pairNeedInviteFirst: "먼저 PC의 QR 코드를 스캔하거나 초대 JSON을 붙여넣으세요. 8자리 코드만 입력하면 페어링이 시작되지 않습니다",
  pairVersionUnsupported: "지원되지 않는 페어링 콘텐츠 버전입니다. 앱을 업데이트한 후 다시 시도하세요",
  pairClipboardCleared: "시스템 클립보드를 비웠습니다",
  pairClipboardClearFailed: "클립보드를 비우지 못했습니다. 수동으로 지우세요",
  pairCodePrefix: "코드: ",
  pairTitle: "PC와 페어링",
  pairDeviceNamePrefix: "기기 이름: ",
  pairScanning: "스캔 중…",
  pairScanQr: "QR 코드 스캔",
  pairContentLabel: "페어링 내용(JSON): 스캔하면 자동 입력되며 붙여넣기/직접 입력도 가능",
  pairPasteNoAuth: "붙여넣기 권한이 없습니다. 입력란을 길게 눌러 시스템 붙여넣기를 사용하세요",
  pairBusy: "페어링 중…",
  pairStart: "페어링 시작",
  pairPasteHint: "붙여넣기 대체: 카메라가 없거나 스캔에 실패하면 위의 \"붙여넣기\"를 눌러 복사한 페어링 초대 JSON을 입력한 뒤 \"페어링 시작\"을 누르세요. 붙여넣기는 항상 사용자가 직접 실행하며 앱이 백그라운드에서 클립보드를 읽지 않습니다.",
  pairCodeSectionTitle: "8자리 코드 페어링(먼저 QR 스캔 또는 초대 JSON 붙여넣기 필요)",
  pairCodeSectionDesc: "PC QR 코드/초대에 코드가 포함되지 않은 경우 PC에 표시된 8자리 코드를 입력하세요. 8자리를 입력하면 자동으로 페어링이 시작됩니다(XXXX-XXXX 형식).",
  pairCodePlaceholder: "PC에 표시된 8자리 코드(XXXX-XXXX)",
  pairCodeNeedV2: "먼저 QR 코드를 스캔하거나 v2 초대 JSON을 붙여넣으세요. 8자리 코드만 입력하면 페어링이 시작되지 않습니다(초대 없는 약한 모드 미지원).",
  pairGuideTitle: "사용 안내",
  pairGuideBody: "1. PC에서 페어링을 시작하고 QR 코드를 표시합니다(기본적으로 8자리 코드가 포함되며 초대 JSON과 코드를 따로 표시할 수도 있음).\n2. 휴대폰에서 \"QR 코드 스캔\"을 탭하면 스캔 성공 후 전체 페어링 내용이 시스템 클립보드에 복사되고 입력된 뒤 제출됩니다.\n3. QR 코드/초대에 코드가 없으면 PC에 표시된 8자리 코드를 입력하세요(8자리 입력 시 자동 제출).\n4. PC와 휴대폰에 표시된 6자리 SAS가 일치하는지 확인한 뒤 \"일치, 페어링 확인\"을 탭하세요.\n5. 카메라가 없으면 \"붙여넣기\"를 탭해 클립보드 내용을 채운 뒤 \"페어링 시작\"을 탭하세요.\n참고: 클립보드와 입력란의 페어링 내용은 일회용 비밀입니다. 페어링 후 \"페어링 클립보드 비우기\"를 탭하고 전달하거나 캡처하지 마세요.",
  pairClearClipboard: "페어링 클립보드 비우기",
  pairWaitingHost: "PC 응답 대기 중…",
  pairWaitingTimeoutNote: "연결 후 약 2분 내에 확인하지 않으면 시간이 초과되므로 PC에서 제때 확인하세요.",
  pairSasCheck: "PC와 휴대폰에 표시된 6자리 SAS가 일치하는지 확인하세요",
  pairLocalConfirmHint: "로컬 확인이 필요합니다. PC의 일회성 확인 카드에서 SAS를 먼저 확인한 뒤 휴대폰에서 ‘일치, 확인’을 누르세요.",
  pairHostFpPrefix: "PC 지문: ",
  pairSasMismatchWarn: "PC에 표시된 SAS가 여기와 다르면 즉시 취소하세요(중간자 공격 가능성).",
  pairSasMismatch: "불일치, 취소",
  pairSasMatch: "일치, 확인",
  pairConfirming: "SAS를 확인했습니다. PC가 페어링을 완료하고 기기 자격 증명을 발급하기를 기다리는 중…",
  pairSuccess: "페어링 완료",
  pairSuccessDesc1: "기기 기록이 저장되었습니다. relay token은 Asset Store Kit에 저장됩니다(표시하거나 Preferences에 쓰지 않음).",
  pairSuccessDesc2: "일회용 페어링 내용이 아직 클립보드에 있습니다. \"페어링 클립보드 비우기\"를 눌러 제거하세요.",
  pairGoList: "세션 목록으로",
  pairFailedRetryHint: "위의 페어링 내용/코드를 수정한 뒤 \"다시 시도\"를 누르거나, QR 코드/초대를 다시 생성해 스캔 또는 붙여넣기로 재시도하세요.",
  detailTitle: "세션 상세",
  detailNoSession: "선택된 세션 없음",
  detailSessionFallback: "세션",
  detailLoadingHistory: "기록 불러오는 중…",
  detailPickLimit: "이미지를 추가하지 않았습니다: 한도 도달(최대 4장, 장당 ≤4MiB, 합계 ≤8MiB)",
  detailImageOverLimit: "이미지가 한도를 초과했습니다(최대 4장, 장당 ≤4MiB, 합계 ≤8MiB)",
  detailTtsPaused: "읽어주기 일시정지",
  detailTtsSpeaking: "어시스턴트 응답을 읽는 중(오프라인 TTS)",
  detailPendingPrefix: "전송할 이미지 ",
  detailPendingNote: " (JPEG ≤2048px, EXIF/GPS 제거됨)",
  detailBigPreviewHint: "이미지 미리보기(여기를 탭하거나 썸네일을 다시 탭해 닫기)",
  detailSendImage: "이미지 전송",
  lastOnlinePrefix: "마지막 온라인 ",
  lastOnlineWrapped: " (마지막 온라인 {time})",
  errInvalidArgument: "요청 매개변수가 올바르지 않습니다.",
  errAuthFailed: "기기 인증에 실패했습니다. 다시 페어링하세요.",
  errNotFound: "세션이 존재하지 않거나 숨겨져 있습니다.",
  errConflict: "세션이 사용 중이거나 요청이 충돌했습니다. 잠시 후 다시 시도하세요.",
  errTooLarge: "콘텐츠가 크기 제한을 초과했습니다.",
  errRateLimited: "요청이 너무 많습니다. 잠시 후 다시 시도하세요.",
  errPeerOffline: "컴퓨터가 오프라인입니다.",
  errTimeout: "요청 시간이 초과되었습니다.",
  errInputRequired: "컴퓨터에서 처리해야 합니다.",
  errVoiceUnavailable: "컴퓨터에서 음성 전사를 사용할 수 없습니다.",
  errGatewayRestarted: "게이트웨이가 다시 시작되었습니다. 다시 시도하세요.",
  errVersionUnsupported: "프로토콜 버전이 호환되지 않습니다.",
  errSuiteUnsupported: "암호화 스위트가 호환되지 않습니다.",
  errHostFingerprintMismatch: "컴퓨터 지문이 일치하지 않아 페어링을 중단했습니다.",
  errPairingExpired: "페어링이 만료되었습니다. 컴퓨터에서 다시 생성하세요.",
  errPairingBadProof: "페어링 검증에 실패했습니다. 다시 시도하세요.",
  errPairingAttemptsExhausted: "페어링 시도 횟수를 모두 사용했습니다. 다시 생성하세요.",
  errHostHelloTimeout: "페어링 시간이 초과되었습니다. 페어링을 다시 시작하세요.",
  errPairingUsed: "페어링 코드가 이미 사용되었습니다. 다시 생성하세요.",
  errSeqReplayed: "재전송 프레임이 감지되어 연결이 끊어졌습니다.",
  errAeadAuthFailed: "메시지 인증에 실패했습니다.",
  errRekeyRequired: "세션 키를 다시 협상해야 합니다.",
  errFailedCode: "작업 실패({code}).",
  pairCodeOnlyDigits: "코드는 8자리 숫자(0-9)만 포함할 수 있습니다.",
  pairCodeLength: "코드는 8자리 숫자여야 합니다(현재 {n}자리).",
  pairBadQrFields: "유효한 DSH 페어링 QR 코드가 아닙니다(필드 누락 또는 형식 오류).",
  pairTooLarge: "QR 코드 내용이 너무 길어 DSH 페어링 QR 코드가 아닙니다.",
  pairQrExpired: "페어링 QR 코드가 만료되었습니다. 컴퓨터에서 다시 생성하세요.",
  pairInviteV2BadFields: "유효한 DSH 페어링 초대가 아닙니다(v2 필드 누락 또는 형식 오류).",
  pairHostFpMismatch: "페어링 초대의 호스트 지문 검증에 실패했습니다. 다시 생성하세요.",
  pairSuiteUnsupported: "페어링 초대의 암호화 스위트가 지원되지 않습니다. 앱을 업데이트하거나 다시 생성하세요.",
  pairMhfUnsupported: "페어링 초대의 코드 파생 매개변수가 지원되지 않습니다. 앱을 업데이트하거나 다시 생성하세요.",
  pairEmbeddedCodeBad: "QR 코드에 포함된 코드 형식이 올바르지 않습니다. 컴퓨터에서 다시 생성하세요.",
  pairEmptyPayload: "페어링 내용을 인식하지 못했습니다. 다시 시도하거나 \"JSON 붙여넣기\"를 사용하세요.",
  pairNotJson: "유효한 DSH 페어링 QR 코드가 아닙니다(내용이 JSON이 아님).",
  pairNotDsh: "DSH 페어링 QR 코드가 아닙니다.",
  pairNotCodeInvite: "8자리 코드 페어링 초대가 아닙니다.",
  pairClipboardEmpty: "클립보드가 비어 있거나 읽지 못했습니다. 입력 상자를 길게 눌러 시스템 붙여넣기를 사용하세요.",
  pairFilledButPrefix: "내용을 입력했지만 ",
  pairCheckRetrySuffix: "; 확인 후 다시 시도하세요.",
  pairFilledTapStart: "페어링 내용을 입력했습니다. \"페어링 시작\"을 눌러 제출하세요.",
  pairNeedInviteFirstShort: "먼저 QR 코드를 스캔하거나 컴퓨터의 초대 JSON을 붙여넣으세요. 8자리 코드만 입력하면 페어링이 시작되지 않습니다.",
  pairDirectQrNoCode: "직접 페어링 QR 코드이므로 8자리 코드가 필요 없습니다. \"페어링 시작\"을 누르세요.",
  pairCodeMismatch: "입력한 코드가 QR 코드에 포함된 코드와 다릅니다. 다시 스캔하거나 코드를 확인하세요.",
  pairEnterCode: "컴퓨터에 표시된 8자리 코드를 입력하세요.",
  pairCodeEightDigits: "코드는 8자리 숫자여야 합니다.",
  pairScanCancelled: "스캔을 취소했습니다.",
  pairScanServiceError: "스캔 서비스에 오류가 발생했습니다. 다시 시도하거나 \"JSON 붙여넣기\"를 사용하세요.",
  pairScanParamError: "스캔 매개변수가 올바르지 않습니다. 다시 시도하거나 \"JSON 붙여넣기\"를 사용하세요.",
  pairScanFailedCode: "스캔 실패(오류 코드 {code}). 다시 시도하거나 \"JSON 붙여넣기\"를 사용하세요.",
  pairScanFailed: "스캔에 실패했습니다. 다시 시도하거나 \"JSON 붙여넣기\"를 사용하세요.",
  pairScanEmpty: "QR 코드 내용을 인식하지 못했습니다. 다시 시도하거나 \"JSON 붙여넣기\"를 사용하세요.",
  pairFailShort: "페어링 실패",
  pairBadErrorFrame: "페어링 실패: 잘못된 페어링 오류 메시지를 받았습니다. 컴퓨터에서 초대를 다시 생성하세요.",
  pairCodeWrongProof: "코드가 틀렸거나 컴퓨터 신원 검증에 실패했습니다. 8자리 코드를 확인한 후 다시 시도하세요.",
  pairUnsupportedVersionPrefix: "현재 버전에서는 아직 지원되지 않습니다",
  pakeErrConfirmFailed: "8자리 코드가 올바르지 않거나 페어링 검증에 실패했습니다. 컴퓨터에 표시된 코드를 확인한 후 다시 시도하세요.",
  pakeErrRemaining: " (남은 시도 {n}회)",
  pakeErrAttemptsExhausted: "페어링 시도 횟수를 모두 사용했습니다. 컴퓨터에서 페어링 초대를 다시 생성하세요.",
  pakeErrExpired: "페어링 초대가 만료되었습니다. 컴퓨터에서 다시 생성하세요.",
  pakeErrSuperseded: "페어링 초대가 새 초대로 대체되었습니다. 다시 스캔하거나 최신 초대를 붙여넣으세요.",
  pakeErrNotFound: "페어링 초대가 유효하지 않거나 만료되었습니다. 컴퓨터에서 다시 생성하세요.",
  pakeErrUsed: "페어링 초대가 이미 사용되었습니다. 컴퓨터에서 다시 생성하세요.",
  pakeErrState: "페어링 상태가 비정상입니다. 취소한 후 다시 시도하세요.",
  pakeErrSchemaInvalid: "페어링 메시지 형식이 지원되지 않습니다. 앱을 업데이트하거나 다시 생성하세요.",
  pakeErrFailed: "코드 페어링 검증에 실패했습니다. 8자리 코드를 확인한 후 다시 시도하세요.",
  pakeErrUnavailable: "컴퓨터에서 8자리 코드 페어링이 활성화되어 있지 않습니다. 대신 QR 코드 페어링을 사용하세요.",
  pakeErrGeneric: "페어링에 실패했습니다. 컴퓨터에서 페어링 초대를 다시 생성하세요.",
  listTimeoutRetrying: "요청 시간이 초과되어 다시 시도하는 중…",
  listTimeoutRetryHint: "요청 시간이 초과되었습니다. \"새로 고침\"을 눌러 다시 시도하세요.",
  listRateLimitedRetrying: "요청이 너무 많아 다시 시도하는 중…",
  listRateLimitedRetryHint: "요청이 너무 많습니다. 잠시 후 \"새로 고침\"을 눌러 다시 시도하세요.",
  stLoadSettingsFailed: "로컬 설정을 읽지 못했습니다.",
  errConfirmFailed: "확인 실패",
  errSavedCredentialInvalid: "저장된 페어링 자격 증명이 없거나 유효하지 않습니다. 다시 페어링하세요.",
  errDeviceKeyUnavailable: "기기 키를 사용할 수 없습니다.",
  errConnectRetry: "연결에 실패하여 자동으로 다시 시도하는 중입니다.",
  errPcNotConnected: "컴퓨터에 연결되어 있지 않습니다.",
  errLoadFailed: "불러오기 실패",
  errNewSessionFailed: "새로 만들기 실패",
  errHistoryLoadFailed: "기록을 불러오지 못했습니다.",
  errContentEmpty: "내용이 비어 있습니다.",
  errPcNotConnectedRetry: "컴퓨터에 연결되어 있지 않습니다. 나중에 같은 요청으로 다시 시도할 수 있습니다.",
  errTooManyImages: "최대 4장의 이미지.",
  errImageTooLarge: "이미지 한 장은 4MiB를 초과할 수 없습니다.",
  errImagesTotalTooLarge: "이미지 합계는 8MiB를 초과할 수 없습니다.",
  errImageDataGone: "이미지 내용이 더 이상 메모리에 없습니다. 이미지를 다시 선택해 전송하세요.",
  errMessageContentGone: "메시지 내용을 더 이상 사용할 수 없습니다. 다시 입력하세요.",
  errPcNotConnectedImage: "컴퓨터에 연결되어 있지 않아 지금은 이미지를 읽을 수 없습니다.",
  errImageReadFailed: "이미지를 읽지 못했습니다.",
  demoSessionReview: "데모 세션: 계획 검토",
  demoSessionBuild: "데모 세션: 빌드 문제 해결",
  demoWorkspace: "데모 작업 공간",
  demoMessageProgress: "오늘 진행 상황을 요약해 주세요.",
  demoReplySummary: "**진행 요약**\\n- 프로토콜 정렬 완료\\n- 현재: 이미지 및 음성 연동",
  ttsOfflineFailCode: "오프라인 읽기에 실패({code})하여 텍스트만 표시합니다.",
  ttsInitUnavailable: "기기 오프라인 TTS를 사용할 수 없어 텍스트만 표시합니다.",
  ttsNotInitialized: "오프라인 읽기가 초기화되지 않아 텍스트만 표시합니다.",
  ttsReadFailed: "읽기에 실패하여 텍스트만 표시합니다.",
  ttsPauseFailed: "일시 중지 실패",
  ttsResumeFailed: "다시 시작 실패",
  stStatsTitle: "익명 사용 통계",
  stStatsDesc: "켜면 다음 항목만 전송합니다: 앱 버전, 플랫폼, OS 주 버전, 언어, 배포 채널, 익명 설치 ID와 시간. 지역·행동 데이터는 수집하지 않습니다. 기본 꺼짐.",
  stStatsNote: "켠 직후에는 전송하지 않습니다. 24시간 후 첫 실행 또는 버전 변경 시 한 번 전송하며, 실패는 조용히 처리되고 사용에 지장을 주지 않습니다.",
  stStatsApiLabel: "API 주소",
  stStatsApiDesc: "사용자 지정 DSHPlug API 주소(기본 https://dshplug.cn, https만 지원, 로컬 디버그용 http://127.0.0.1 허용).",
  stStatsApiSave: "주소 저장",
  stStatsApiSaved: "API 주소가 저장되었습니다",
  stStatsApiInvalid: "잘못된 주소입니다. https를 사용하세요(로컬 디버그용 http://127.0.0.1 또는 http://localhost).",
  stStatsResetLabel: "익명 통계 ID 재설정",
  stStatsResetDone: "익명 통계 ID가 재설정되었습니다. 통계 스위치는 현재 설정을 유지하며, 다음 보고에는 새 ID가 사용됩니다.",
  stStatsResetFailed: "재설정에 실패했습니다. 나중에 다시 시도하세요.",
  stFeedbackTitle: "사용자 피드백",
  stFeedbackDesc: "버그, 기능 제안 또는 기타 의견을 보냅니다. 앱 안에서만 제출되며 공개되지 않습니다.",
  stFeedbackButton: "피드백 열기",
  fbPageTitle: "사용자 피드백",
  fbPrivacyNote: "안내: 피드백은 DSH手控 개선에만 사용되며 공개되지 않습니다. 제출 시 작성한 내용, 선택 연락처, 선택한 이미지가 업로드됩니다(서버에서 이미지 메타데이터를 제거). 이미지는 시스템 선택기로 고르며 앨범 권한을 요청하지 않습니다. 비밀번호나 키를 적지 마세요.",
  fbTypeLabel: "피드백 유형",
  fbTypeBug: "버그 신고",
  fbTypeFeature: "기능 제안",
  fbTypeOther: "기타",
  fbContentLabel: "피드백 내용 (5–2000자)",
  fbContentPlaceholder: "문제나 제안을 설명해 주세요...",
  fbContentCount: "{n}/2000",
  fbContactLabel: "연락처 (선택, 최대 120자)",
  fbContactPlaceholder: "이메일 또는 기타 연락처",
  fbAttachmentsLabel: "이미지 첨부 (최대 3장, 장당 5MB 이하)",
  fbPickImage: "이미지 선택",
  fbRemoveImage: "삭제",
  fbSubmit: "피드백 제출",
  fbSubmitting: "제출 중...",
  fbUploading: "이미지 업로드 중 {n}/{total}...",
  fbSuccess: "피드백이 제출되었습니다. 번호 {id}. '내 피드백'에서 상태와 답변을 확인하세요.",
  fbMyTitle: "내 피드백",
  fbMyEmpty: "아직 피드백이 없습니다",
  fbMyRefreshAll: "전체 상태 새로고침",
  fbMyQuery: "상태 확인",
  fbMyQuerying: "확인 중...",
  fbMyStatusNew: "접수",
  fbMyStatusTriaged: "분류됨",
  fbMyStatusReplied: "답변됨",
  fbMyStatusClosed: "종료",
  fbMyStatusSpam: "스팸",
  fbMyStatusUnknown: "알 수 없음",
  fbMyReplyLabel: "답변:",
  fbMyCreatedAt: "제출: {time}",
  fbMyUpdatedAt: "수정: {time}",
  fbMyRepliedAt: "답변: {time}",
  fbMyQueryFailed: "상태 확인 실패",
  fbDelete: "기기 내 기록 삭제",
  fbDeleteTitle: "기기 내 피드백 영수증 삭제",
  fbDeleteConfirm: "기기 내 피드백 영수증만 삭제하며, 서버에 이미 제출된 피드백에는 영향을 주지 않습니다. 삭제 후 이 기기에 영수증과 상태 조회 자격 증명이 남지 않습니다. 서버 데이터를 삭제하려면 개인정보 안내의 연락처로 개발자에게 문의하세요.",
  fbDeleteDone: "기기 내 피드백 영수증이 삭제되었습니다",
  fbErrContent: "피드백은 5–2000자여야 합니다",
  fbErrType: "피드백 유형을 선택하세요",
  fbErrContact: "연락처는 120자 이하여야 합니다",
  fbErrTooMany: "이미지는 최대 3장입니다",
  fbErrImageSize: "이미지 한 장은 5MB 이하여야 합니다",
  fbErrAnon: "익명 ID를 사용할 수 없습니다. 앱을 다시 시작한 후 시도하세요.",
  fbErrNetwork: "네트워크가 없거나 시간 초과되었습니다. 초안은 보관되며 나중에 다시 시도할 수 있습니다.",
  fbErrRateLimited: "요청이 너무 많습니다. {sec}초 후 다시 시도하세요. 초안은 보관됩니다.",
  fbErrMedia: "지원하지 않는 이미지 형식입니다. 다른 이미지를 선택하세요.",
  fbErrNotFound: "피드백을 찾을 수 없거나 확인에 실패했습니다",
  fbErrInvalid: "제출 내용이 요구 사항에 맞지 않습니다. 확인 후 다시 시도하세요.",
  fbErrServer: "서비스를 일시적으로 사용할 수 없습니다. 나중에 다시 시도하세요. 초안은 보관됩니다.",
  fbErrBadResponse: "서비스 응답이 비정상입니다. 나중에 다시 시도하세요. 초안은 보관됩니다.",
  fbErrUnknown: "제출 실패 ({code}). 초안은 보관됩니다",
  fbErrUploadPrefix: "이미지 업로드 실패: ",
  fbErrQueryPrefix: "상태 확인 실패: ",
};

/** 语言 → 文案表（唯一统一入口；接受设置值/解析语言/locale 前缀/ja）。 */
export function uiTexts(lang: string | undefined | null): UiTexts {
  const l: string = normalizeLangForTexts(lang);
  if (l === UI_LANG_ZH_TW) { return UI_TEXTS_ZH_TW; }
  if (l === UI_LANG_EN) { return UI_TEXTS_EN; }
  if (l === UI_LANG_KO) { return UI_TEXTS_KO; }
  return UI_TEXTS_ZH_HANS;
}

/** 全部四档文案表（单测：键集一致/非空/四份齐全）。 */
export function uiTextsAll(): UiTexts[] {
  return [UI_TEXTS_ZH_HANS, UI_TEXTS_ZH_TW, UI_TEXTS_EN, UI_TEXTS_KO];
}

// ---- 模块级活动语言（AppStore.applyUiLanguage 同步；供纯逻辑层 label/提示函数按当前语言输出） ----
let activeUiLangValue: string = UI_LANG_ZH_HANS;

export function setActiveUiLang(lang: string): void {
  activeUiLangValue = normalizeLangForTexts(lang);
}

export function activeUiLang(): string {
  return activeUiLangValue;
}

export function activeUiTexts(): UiTexts {
  return uiTexts(activeUiLangValue);
}

/** 简单模板替换：把 {name} 替换为 value（无占位符时原样返回）。 */
export function uiFormat(template: string, name: string, value: string): string {
  return template.split('{' + name + '}').join(value);
}

/** 设置值 → 选项显示名（system 显示为“跟随系统”）。 */
export function uiLanguageOptionLabel(setting: string, lang: string): string {
  const t: UiTexts = uiTexts(lang);
  const s: string = normalizeUiLanguageSetting(setting);
  if (s === UI_LANG_ZH_HANS) { return t.langZhHans; }
  if (s === UI_LANG_ZH_TW) { return t.langZhTw; }
  if (s === UI_LANG_EN) { return t.langEn; }
  if (s === UI_LANG_KO) { return t.langKo; }
  return t.langSystem;
}

/** 设置页“当前语言”行：显式档显示“当前：X”；system 档显示“当前（跟随系统）：X(解析结果)”。 */
export function uiLanguageCurrentText(setting: string, resolvedLang: string, lang: string): string {
  const t: UiTexts = uiTexts(lang);
  const s: string = normalizeUiLanguageSetting(setting);
  const resolved: string = resolveUiLang(s, resolvedLang);
  if (s === UI_LANG_SYSTEM) {
    return t.langCurrentSystemPrefix + uiLanguageOptionLabel(resolved, lang);
  }
  return t.langCurrentPrefix + uiLanguageOptionLabel(s, lang);
}

/** 选项锚点 id（五档；设置页与真机判据共用）。 */
export function uiLanguageOptionId(setting: string): string {
  const s: string = normalizeUiLanguageSetting(setting);
  if (s === UI_LANG_ZH_HANS) { return 'settingsLanguageZhHans'; }
  if (s === UI_LANG_ZH_TW) { return 'settingsLanguageZhTW'; }
  if (s === UI_LANG_EN) { return 'settingsLanguageEn'; }
  if (s === UI_LANG_KO) { return 'settingsLanguageKo'; }
  return 'settingsLanguageSystem';
}

// ---- 既有四语言表兼容层（appearanceTexts / workspaceNameTexts）：数据以本表为唯一源 ----
// 旧调用方（DesignTokens / WorkspaceNames / 既有主机单测）保持原导出名与默认行为；
// 新增 zh-TW / ko 支持；ja 保留（旧表内容）但 resolveUiLang 已把系统 ja 收编映射到 zh-Hans。
export interface AppearanceTexts {
  title: string;
  desc: string;
  light: string;
  dark: string;
  system: string;
  appliedLight: string;
  appliedDark: string;
  appliedSystem: string;
}

function appearanceOf(t: UiTexts): AppearanceTexts {
  return {
    title: t.appearanceTitle,
    desc: t.appearanceDesc,
    light: t.appearanceLight,
    dark: t.appearanceDark,
    system: t.appearanceSystem,
    appliedLight: t.appearanceAppliedLight,
    appliedDark: t.appearanceAppliedDark,
    appliedSystem: t.appearanceAppliedSystem
  };
}

export const APPEARANCE_TEXTS_ZH: AppearanceTexts = appearanceOf(UI_TEXTS_ZH_HANS);
export const APPEARANCE_TEXTS_TW: AppearanceTexts = appearanceOf(UI_TEXTS_ZH_TW);
export const APPEARANCE_TEXTS_EN: AppearanceTexts = appearanceOf(UI_TEXTS_EN);
export const APPEARANCE_TEXTS_KO: AppearanceTexts = appearanceOf(UI_TEXTS_KO);
/** 旧 ja 表（收编映射前的历史资产；resolveUiLang 不产出 ja；旧 appearanceTexts('ja') 兼容保留）。 */
export const APPEARANCE_TEXTS_JA: AppearanceTexts = {
  title: '外観モード',
  desc: 'ライト/ダーク/システムに従う。切り替えは即時反映（再起動不要）。',
  light: 'ライト',
  dark: 'ダーク',
  system: 'システムに従う',
  appliedLight: '外観を切り替えました：ライト',
  appliedDark: '外観を切り替えました：ダーク',
  appliedSystem: '外観を切り替えました：システムに従う'
};

/** 语言 → 外观文案表（ja 兼容旧表；其余走统一四档表；未命中回落 zh-Hans）。 */
export function appearanceTexts(lang: string | undefined | null): AppearanceTexts {
  const l: string = lowerLocale(lang);
  if (l.startsWith('ja')) { return APPEARANCE_TEXTS_JA; }
  return appearanceOf(uiTexts(lang));
}

export function appearanceTextsAll(): AppearanceTexts[] {
  return [APPEARANCE_TEXTS_ZH, APPEARANCE_TEXTS_EN, APPEARANCE_TEXTS_JA, APPEARANCE_TEXTS_KO];
}

export interface WorkspaceNameTexts {
  defaultWorkspace: string;
}

export const WORKSPACE_TEXTS_ZH: WorkspaceNameTexts = { defaultWorkspace: UI_TEXTS_ZH_HANS.workspaceDefault };
export const WORKSPACE_TEXTS_EN: WorkspaceNameTexts = { defaultWorkspace: UI_TEXTS_EN.workspaceDefault };
export const WORKSPACE_TEXTS_JA: WorkspaceNameTexts = { defaultWorkspace: '既定ワークスペース' };
export const WORKSPACE_TEXTS_TW: WorkspaceNameTexts = { defaultWorkspace: UI_TEXTS_ZH_TW.workspaceDefault };
export const WORKSPACE_TEXTS_KO: WorkspaceNameTexts = { defaultWorkspace: UI_TEXTS_KO.workspaceDefault };

/** 语言 → workspace 文案表（ja 兼容旧表；zh-TW/ko 收编统一表；未命中回落 zh-Hans）。 */
export function workspaceNameTexts(lang: string | undefined | null): WorkspaceNameTexts {
  const l: string = lowerLocale(lang);
  if (l.startsWith('ja')) { return WORKSPACE_TEXTS_JA; }
  if (l.startsWith('ko')) { return WORKSPACE_TEXTS_KO; }
  const resolved: string = normalizeLangForTexts(lang);
  if (resolved === UI_LANG_ZH_TW) { return WORKSPACE_TEXTS_TW; }
  if (resolved === UI_LANG_EN) { return WORKSPACE_TEXTS_EN; }
  return WORKSPACE_TEXTS_ZH;
}
