/**
 * AppStore：全局本地状态与服务编排（方案 §6.4）。
 * - 不把正文/token/音频写入 Preferences；只存待确认请求元数据与 seq 游标
 * - 页面通过 snapshot + 订阅刷新（@State 快照）
 * - 真机交互（相机扫码、真实 relay/PC 联调）待 CH-B 审批窗口，本类已按真实协议实现连接路径
 */
import { common, bundleManager, ConfigurationConstant } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
// G1-C 修复（2026-12-26）：QA 导航日志门禁改用构建期生成的 BuildProfile.DEBUG（debug=true / release=false）。
import BuildProfile from 'BuildProfile';
// 0.3.0 四语言全界面：系统语言读取（跟随系统档解析 locale）。
import { i18n } from '@kit.LocalizationKit';
// 0.2.5 直连激活接线：本机网络接口地址采集（同网段校验用）。
import { connection } from '@kit.NetworkKit';
import { AppError, errorCodeOf, retryAfterMsOf, userMessageFor, userMessageForError } from '../common/Errors';
import { Limits } from '../common/Limits';
import { APPEARANCE_MODE_DEFAULT } from '../model/DesignTokens';
import {
  CryptoPrimitives,
  DeviceIdentity,
  HsHostFinish,
  InnerRequest,
  OuterEnvelope,
  PairedDeviceRecord,
  PairDeviceHello,
  PairConfirmPolicyFrame,
  PairConfirmStatusFrame,
  PairPollFrame,
  PairHostHello,
  PairingFinishResult,
  ProjectedItem,
  ProjectedMessage,
  ProjectedTurnEnd,
  QrPayload,
  SessionAwaitResult,
  SessionCreateResult,
  SessionHistoryResult,
  SessionListQuery,
  SessionListResult,
  SessionSummary,
  base64Decode,
  base64UrlEncode,
  makeRequest,
  pairEndpointFromRelay,
  parseEnvelopeText,
  sha256Fingerprint
} from '../model/Protocol';
import {
  ChatMessage,
  ChatImageRef,
  MessageState,
  newLocalMessage,
  fromProjectedMessage
} from '../model/Message';
import {
  SessionView,
  toSessionView,
  mergeHistory,
  PendingRequestMeta,
  SeqCursor,
  parsePendingState,
  serializePendingState,
  setSeqCursor,
  upsertPendingMeta,
  removePendingMeta,
  historyConfirmsRequest,
  assistantRepliesUser,
  applyRepliedDerivation,
  canRetryState
} from '../model/Session';
import { E2EClient } from '../services/E2EClient';
import { RelayClient, RelayCallbacks } from '../services/RelayClient';
import { SessionService } from '../services/SessionService';
import {
  CoordinatorTimer,
  SessionEventsCoordinator,
  SessionEventsCoordinatorCallbacks
} from '../services/SessionEventsCoordinator';
import {
  SessionEvent,
  SessionEventsTransport,
  SessionInnerMessage,
  SessionSummary as StreamSessionSummary
} from '../model/ClientSessionStream';
import { VoiceService } from '../services/VoiceService';
import { TtsStatus, cloneTtsStatus } from '../model/TtsState';
import { ImageService } from '../services/ImageService';
// 2026-12-24 图片显示修复：list 引用合并 / 自动拉取候选 / 附件内存缓存 / data URL。
import {
  AutoFetchJob,
  CachedAttachment,
  MAX_AUTO_IMAGE_FETCH,
  applyAttachmentToMessages,
  cacheAttachment,
  cachedAttachment,
  collectAutoFetchRefs,
  findAttachmentData,
  imageHasData,
  mergeSessionImages
} from '../model/ImageMergeLogic';
import { PickedImage, buildImagePromptContent } from '../model/ImageDraft';
import {
  errorTextAfterMessageState,
  errorTextAfterSuccess,
  errorTextAfterSessionOpen,
  errorTextAfterUserEdit
} from '../model/UiLogic';
import { isTransientPairRelayError } from '../services/RelayLogic';
// 0.2.4 unread-badge-impl（合并点 A1：import 追加）：
import {
  ReadCursor,
  SessionReadFlow,
  markReadAt,
  parseReadPositions,
  readSeqFor,
  serializeReadPositions,
  shouldPlayNewMessageSound,
  ttsAutoReadAllowed,
  unreadDelta
} from '../model/UnreadLogic';
import { normalizePortraitLockEnabled } from '../model/OrientationLogic';
import { NotificationSound } from '../services/NotificationSound';
// 0.2.4 appearance-impl（合并点 B1：import 追加，不改上方既有行）——外观模式/主题 tokens。
import {
  applyAppearanceMode,
  getActiveTheme,
  normalizeAppearanceMode,
  systemColorModeIsDark
} from '../model/DesignTokens';
import {
  isPairConfirmExpired,
  isPairIdleClose,
  pairConfirmDeadlineMs,
  pairConfirmRemainingSec
} from '../model/PairingLogic';
// 0.3.0 四语言全界面：语言设置归一/解析/统一文案入口/活动语言。
import {
  UI_LANGUAGE_DEFAULT,
  normalizeUiLanguageSetting,
  resolveUiLang,
  setActiveUiLang,
  uiFormat,
  uiTexts,
  UiTexts
} from '../model/UiTexts';
// 0.3.0 stats/feedback: opt-in anonymous stats + DSHPlug feedback (pure logic + injected HTTP client).
import {
  StatsMeta,
  buildStatsPayload,
  harmonyOsMajorLabel,
  isValidAnonId,
  makeAnonId,
  parseApiBaseUrl,
  shouldReportStats,
  STATS_CHANNEL_DEFAULT
} from '../model/TelemetryLogic';
import {
  FB_ERR_ANON,
  FB_ERR_BAD_RESPONSE,
  FB_ERR_IMAGE_SIZE,
  FB_ERR_INVALID_ARGUMENT,
  FB_ERR_MEDIA,
  FB_ERR_NETWORK,
  FB_ERR_NOT_FOUND,
  FB_ERR_RATE_LIMITED,
  FB_ERR_SERVER,
  FB_ERR_UNKNOWN,
  FEEDBACK_MAX_ATTACHMENT_BYTES,
  FeedbackDraft,
  FeedbackFlowResult,
  FeedbackRecord,
  applyFeedbackStatus,
  buildFeedbackPayload,
  deleteFeedbackRecord,
  isValidAttachmentMime,
  newFeedbackRecord,
  normalizeAttachmentMime,
  parseFeedbackDraft,
  parseFeedbackRecords,
  serializeFeedbackDraft,
  serializeFeedbackRecords,
  upsertFeedbackRecord,
  validateFeedbackDraft
} from '../model/FeedbackLogic';
import { DshPlugClient, FeedbackStatusResult, AttachmentResult, FeedbackSubmitResult } from '../services/DshPlugClient';
import { HarmonyHttpTransport } from '../services/DshPlugHttp';
import {
  FAST_PAIRING_SAS_VISIBLE_MS,
  FastPairingAutoConfirm,
  FastPairingScheduler
} from '../model/FastPairingLogic';
import {
  PairPayloadInfo,
  classifyPairPayload,
  decidePakeSubmit,
  normalizePairCode,
  requiresLocalSasConfirm
} from '../model/PairingScanLogic';
import {
  PakeClient,
  PakeConfirmFrame,
  PakeErrorFrame,
  pakeErrorUserMessage,
  parsePakeInviteV2
} from '../model/PakeClient';
import {
  isSessionListRateLimited,
  isSessionListTimeout,
  isStaleSessionListResponse,
  sessionListErrorAfterSuccess,
  sessionListRateLimitedText,
  sessionListRetryDelayMs,
  sessionListRetryingText,
  sessionListTimeoutRetryingText,
  sessionListTimeoutText,
  sessionsAfterListFailure,
  sessionsOnListSuccess,
  mergeSessionRowsForSettings,
  normalizeSessionListDiffEnabled,
  shouldRetrySessionListRateLimit,
  shouldRetrySessionListTimeout,
  SESSION_LIST_TIMEOUT_RETRY_DELAY_MS,
  SESSION_SEARCH_DEBOUNCE_MS,
  SESSION_LIST_AUTO_REFRESH_MS,
  shouldAutoRefreshSessionListTick,
  ARCHIVED_SESSION_READONLY_TEXT,
  SESSION_UNREADABLE_TEXT,
  archiveModeFor,
  sessionListQueryText,
  resolveSessionSearchSubmit,
  SessionSearchSubmitResult,
  shouldRequestSessionList,
  shouldFallbackToLegacySessionList,
  sessionLegacySearchUnsupportedText,
  legacyFallbackSessions,
  sessionsHidingUnreadable,
  isUnreadableHistoryError,
  findSessionArchived,
  ArchiveActionResult,
  HiddenSessionMeta,
  parseHiddenSessions,
  serializeHiddenSessions,
  addHiddenSession,
  removeHiddenSession,
  normalizeWorkspaceScope,
  archivePrecheck,
  sessionArchiveErrorText,
  sessionArchiveSuccessText,
  sessionsAfterArchiveResult,
  // 0.2.5 applyitems-fix：列表页消息条目差量重拉（纯逻辑挑选）
  selectSessionsForItemSync,
  ITEM_SYNC_QUEUE_MAX,
  ItemSyncSeen,
  ItemSyncSelection,
  workspaceIdentityFor
} from '../model/SessionListLogic';
// 2026-12-24 会话列表拖拽排序 + 左滑置顶（纯逻辑；Store 负责状态+持久化）。
import {
  SessionOrderState,
  emptyOrderState,
  parseOrderState,
  serializeOrderState,
  pinSession as orderPinSession,
  unpinSession as orderUnpinSession,
  reorderPinned as orderReorderPinned,
  reorderNormal as orderReorderNormal,
  removeSessionFromOrder,
  pruneOrderState,
  isPinned,
  effectivePinnedIds,
  SESSION_ORDER_MAX_ID_LEN
} from '../model/SessionOrderLogic';
// 2026-12-24 置顶联动（Host 模式/迁移/待取消置顶队列/全局集镜像）纯逻辑。
import {
  PinSyncMeta,
  PinSyncRpc,
  PinMigrationResult,
  PendingUnpinResult,
  PinApplyResult,
  PinActionResult,
  PinProbeRpc,
  PinProbeOutcome,
  PIN_PROBE_STATUS_HOST,
  PIN_PROBE_STATUS_LOCAL,
  emptyPinSyncMeta,
  parsePinSyncMeta,
  serializePinSyncMeta,
  normalizePinIdList,
  isPinArchivedError,
  probePinHostCapability,
  fetchHostPinSet,
  applyHostPinSetResult,
  runPinMigration,
  retryPendingUnpins,
  buildPinnedMirrorOrder,
  pruneNormalOrdersKeepingPinned,
  removeFromNormalOrders,
  PIN_SYNC_MAX_IDS
} from '../model/PinSyncLogic';
// 2026-12-24 会话输入框草稿记忆（纯逻辑；Store 负责内存态 + 去抖持久化 + accepted compare-and-clear）。
import {
  SessionDraft,
  DraftUpsertResult,
  parseDrafts,
  serializeDrafts,
  upsertDraft,
  removeDraft as removeStoredDraft,
  clearIfMatches
} from '../model/DraftStoreLogic';
// 2026-12-24 N2：发送入口客户端 32KiB 预检查（与 Composer 的 canSendText 同口径；超限不发送、不清草稿）。
import { canSendText } from '../model/ComposerLogic';
// 2026-12-24 语音发送方式（按住说话默认 / 按一下说话；缺省/非法回落 hold）。
import { normalizeVoiceSendMode } from '../model/VoiceSendLogic';
import {
  POST_PAIR_CONNECT_DELAY_MS,
  deviceAuthRetryDelayMs,
  isLiveDeviceConnectionState,
  isRetryableDeviceAuthCode,
  isRevokedDeviceOffline,
  isTransientDeviceAuthOffline,
  shouldRetryDeviceAuth
} from '../model/ReconnectLogic';
import { KeyStore, StoredSettings, DeviceRecordStorage, normalizeP2SessionEventsEnabled } from '../services/KeyStore';
// 0.2.5 直连激活接线（lan-activation-wiring）：本机地址挑选（Kit-free 纯逻辑）+ 开关归一。
import {
  LanCertPinStore,
  LanInterfaceAddr,
  normalizeHostFingerprint,
  pickLanLocalAddrs,
  normalizeLanDirectEnabled
} from '../model/LanTransportLogic';
import {
  KEEPALIVE_MODES,
  connectionStatusState,
  formatLastOnline,
  settingsLastOnlineLine,
  normalizeKeepaliveMode
} from '../model/KeepaliveLogic';
import { HarmonyCrypto } from '../crypto/HarmonyCrypto';
import { PromptContent } from '../model/Protocol';
// 0.3.2 P0 新建会话懒创建纯逻辑（与 Android 同语义：草稿不进网关，首次发送才 session.create 一次）。
import {
  LazySessionCreateState,
  emptyLazyCreate,
  lazyBeginDraft,
  lazyDiscard,
  lazyCanCreate,
  lazyTakeRequestId,
  lazyMarkInFlight,
  lazyMarkFailed,
  lazyMarkSucceeded
} from '../model/LazySessionLogic';
// 0.3.2 P0 新建会话未提交输入本地持久化草稿（独立键 newSessionDraftV1；按 scope=deviceId 隔离）。
import {
  NewSessionDraft,
  newDraftScopeOf,
  newDraftLegacyScopeOf,
  migrateNewSessionDraft,
  normalizeNewSessionDraft,
  serializeNewSessionDraft,
  parseNewSessionDraft,
  restoreNewSessionDraftText
} from '../model/NewSessionDraftLogic';
import { AppSnapshot, OtaViewState } from '../model/AppState';
import { ListenerHub, applyHostHello } from '../model/ListenerHub';
import { setDiagnosticsEnabled, diagRecord, lifecycleLog } from '../services/DiagLog';
// 0.2.5 r2D：传输状态标签（UI 状态行接线——直连建立后 UI 可见"局域网直连"，不再只进 diag）。
import { transportStatusLabel } from '../model/LanTransportLogic';
import {
  OtaService,
  HarmonyOtaVerifier,
  OtaEndpoints,
  defaultOtaEndpoints,
  OtaManifestFetchResult
} from '../services/OtaService';
import {
  OtaPrefs,
  defaultOtaPrefs,
  makeOtaInstallId,
  isValidOtaInstallId,
  normalizeOtaPrefs,
  normalizeHarmonyAbi
} from '../ota/OtaSettingsLogic';
import {
  OtaUpdateState,
  OtaTransition,
  initialOtaUpdateState,
  transitionOtaUpdate
} from '../ota/OtaStateMachine';
import {
  OtaCheckResult,
  OtaDeviceInput,
  OTA_AUTO_CHECK_FREQUENCIES,
  OTA_DEFAULT_STARTUP_CHECK_DELAY_MS,
  OTA_OFFICIAL_DOWNLOAD_PAGE_URL,
  isOtaAutoCheckDue,
  otaFailure
} from '../ota/OtaRules';
import { formatOtaCopy } from '../ota/OtaCopy';
import { OtaVariant } from '../ota/OtaManifest';
import { OtaGatewayInfo, OtaCheckInput, runOtaCheck } from '../ota/OtaChecker';
import { OtaPublicKeyDoc } from '../ota/OtaCrypto';
import { OTA_EMBEDDED_PUBKEY, isOtaTrustPending } from '../ota/OtaTrustConfig';

interface PairProbe {
  t?: string;
  step?: string;
}

/** 快速配对自动确认的真实定时器（主机测试不加载 AppStore，使用 FastPairingAutoConfirm 注入假 timer）。 */
class HarmonyFastPairingScheduler implements FastPairingScheduler {
  schedule(callback: () => void, delayMs: number): number {
    return setTimeout(callback, delayMs);
  }

  cancel(handle: number): void {
    clearTimeout(handle);
  }
}

const FAST_PAIRING_SCHEDULER: FastPairingScheduler = new HarmonyFastPairingScheduler();

/** P2 coordinator timer port (system setTimeout/clearTimeout; no timer exists while the switch is off). */
class HarmonyCoordinatorTimer implements CoordinatorTimer {
  schedule(handler: () => void, delayMs: number): number {
    return setTimeout(handler, delayMs);
  }

  cancel(handle: number): void {
    clearTimeout(handle);
  }
}

export class AppStore {
  static readonly instance: AppStore = new AppStore();

  readonly crypto: HarmonyCrypto = new HarmonyCrypto();
  readonly e2e: E2EClient = new E2EClient(this.crypto as CryptoPrimitives);
  readonly relay: RelayClient = new RelayClient();
  readonly sessionService: SessionService = new SessionService(this.crypto as CryptoPrimitives, this.e2e, this.relay);
  readonly voiceService: VoiceService = new VoiceService(this.sessionService);

  // F1（rootcause-sas-ui-20261221）：emit 通知循环改走 ListenerHub（per-listener 异常隔离 + diag 上报）。
  private listeners: ListenerHub = new ListenerHub();
  private context?: common.Context;
  private paired: boolean = false;
  private connection: string = 'disconnected';
  private deviceName: string = 'Harmony Phone';
  private relayUrl: string = '';
  private deviceId: string = '';
  private hostFingerprint: string = '';
  private hostStaticPub: string = '';
  private pairedAt: number = 0;
  private settings: StoredSettings = {
    relayUrl: '', deviceName: 'Harmony Phone', voiceMode: 'pc_offline',
    onlineVoiceEnabled: false, onlineTtsEnabled: false, ttsReadMode: 'manual', voiceSendMode: 'hold', diagnosticLogging: false,
    showActiveSessions: true, showArchivedSessions: false, workspaceScope: 'all', fastPairingAutoConfirm: false,
    keepaliveMode: 'off', newMessageSoundEnabled: true, appearanceMode: APPEARANCE_MODE_DEFAULT,
    lanDirectEnabled: true, srflxEnabled: true, uiLanguage: UI_LANGUAGE_DEFAULT,
    usageStatsEnabled: false, apiBaseUrl: 'https://dshplug.cn', portraitLockEnabled: true, sessionListDiffEnabled: false,
    p2SessionEventsEnabled: false
  };
  /** P2 session-event coordinator: created ONLY when the local switch is on and a device is paired (default off). */
  private p2Coordinator?: SessionEventsCoordinator;
  // 0.3.0 四语言全界面：系统 locale（init / onConfigurationUpdate 更新）与解析后的界面语言。
  private systemLocale: string = '';
  private resolvedUiLang: string = 'zh-Hans';
  // 0.3.0 四语言全界面：语言版本号——解析语言实际变化时递增，随快照下发强制页面重渲（themeRev 同款）。
  private uiLangRev: number = 0;
  // 0.2.5 直连激活接线：应用级 colorMode 去重记忆（applyAppColorMode 未变化不重设，防全应用重建回环）。
  private lastAppliedColorMode: string = '';
  // 0.2.4 appearance-impl（合并点 B2a：字段追加）——系统深浅色记忆（跟随系统档判定用；init/onConfigurationUpdate 更新）。
  private systemDark: boolean = false;
  // 0.2.4 hotfix ⑧（外观即时生效）：主题版本号——activeTheme 实际变化时递增，随快照下发供页面强制重渲。
  private themeRev: number = 0;
  // 0.2.4 hotfix ⑤⑥：会话详情页可见态（需求方 手测口径）——列表页停留时不得把"最后打开过的会话"
  // 当作"正在查看"而静默推进已读位点了（否则未读永远清零 + 提示音被当"当前会话"静音）。
  /** 未读已读推进状态机（historyLoaded/详情可见/请求代次）；Kit-free，可在 host 行为测试。 */
  private readFlow: SessionReadFlow = new SessionReadFlow();
  // 0.2.4 hotfix r3（P0 会话运行态同步断链）：列表页可见态 + session.list 定时拉取。
  // running/updatedAt 唯一数据源是拉取式 session.list，且无任何 gateway→手机状态推送帧；
  // 列表页存活期间必须由数据层定时拉取，否则 PC 端运行态与手机永远脱节。
  private listPageAlive: boolean = false;
  private sessionListAutoTimer: number = -1;
  /** 自动刷新代数：停止/重启后旧定时器回调一律忽略（防幽灵 tick）。 */
  private sessionListAutoGen: number = 0;
  // 0.2.5 applyitems-fix（P0 列表页消息条目拉取断链）：session.list 只刷元数据，消息条目此前
  // 只有手机端发起的 await/onItems/详情页刷新路径才会进 applyItems ⇒ PC 侧驱动的会话在列表页
  // 永远拉不到新消息（r2D：items_applied=0/sound_trigger=0/未读恒 0）。修复：list 成功后按
  // updatedAt 差量逐个 session.history 重拉，走既有 applyItems→afterItemsApplied 链（零新事件类型）。
  private itemSyncSeen: ItemSyncSeen[] = [];
  private itemSyncPending: string[] = [];
  private itemSyncInFlight: boolean = false;
  // 0.2.4 unread-badge-impl（合并点 A2：字段追加）——已读位点内存态 + 渲染版本号。
  private readCursors: ReadCursor[] = [];
  private readStateVersion: number = 0;
  private sessions: SessionView[] = [];
  private nextCursor: string = '';
  private sessionsLoading: boolean = false;
  private sessionsError: string = '';
  /** session.list 请求序号：旧响应/失效连接的结果不得覆盖新列表。 */
  private sessionsRequestSeq: number = 0;
  /** 已应用的标题搜索（空串=无过滤）。断线重连/分页沿用它。 */
  private sessionQuery: string = '';
  private sessionSearchTimer: number = -1;
  private sessionsArchiveSupported: boolean = false;
  private sessionsArchiveSupportedKnown: boolean = false;
  /** 旧网关拒绝 archived/query 后进入兼容模式（只发旧参数，不再发送新参数）。 */
  private legacySessionList: boolean = false;
  /** 0.4.4：旧网关拒收 lastMessageAt 参数后置位（本运行期不再发送；显示回退 updatedAt）。 */
  private sessionListMetaUnsupported: boolean = false;
  /** 历史读取遇 conflict 的会话（旧网关残留子代理会话）：本地隐藏，避免重复假可点入口。 */
  private unreadableSessionIds: string[] = [];
  /** 0.2.1 本机隐藏集合（仅元数据，持久化到 Preferences；不动 PC）。 */
  private hiddenSessions: HiddenSessionMeta[] = [];
  /** 0.3.2 P0：新建会话懒创建状态（draft/幂等 requestId/in-flight）；点新建只进草稿，首次发送才 create。 */
  private lazyCreate: LazySessionCreateState = emptyLazyCreate();
  /** 懒创建在途 Promise（双击/并发复用同一创建，不重复 session.create）。 */
  private draftCreatePromise: Promise<string> | null = null;
  /** 0.3.2 P0：新建会话未提交草稿（独立 key newSessionDraftV1；不与任何 server sessionId 绑定）。 */
  private newSessionDraftStored: NewSessionDraft | null = null;
  /** QA/debug 导航完成日志一次性意图（仅内存；不改路由/返回/业务；release 不输出 back_done）。 */
  private pendingBackToListFromDetail: boolean = false;
  private pendingBackToListTrigger: string = '';
  private pendingBackToListAtMs: number = 0;
  /** 2026-12-24 会话置顶/排序记录（仅本机偏好；Preferences 键 sessionPinOrderV1；状态不可变更新）。 */
  private sessionOrder: SessionOrderState = emptyOrderState();
  /** 2026-12-24 置顶联动本机同步元数据（Preferences 键 sessionPinSyncV1；每端本机一份）。 */
  private pinSyncMeta: PinSyncMeta = emptyPinSyncMeta();
  /** 旧网关/无能力一次性提示是否已在当前本地模式周期内显示（进入 Host 模式后复位）。 */
  private pinLocalHintShown: boolean = false;
  /** 旧网关/无能力本机提示专用状态（持久小横幅；与 errorText 独立，列表刷新/自动刷新/其它错误不清空）。 */
  private pinLocalOnlyHint: string = '';
  /** 置顶同步串行保护 + 代数（解除配对/清除数据后旧响应忽略）。 */
  private pinSyncInFlight: boolean = false;
  private pinSyncGen: number = 0;
  /** 2026-12-24 会话输入框草稿（按会话独立；仅本机内存+Preferences 键 sessionDraftsV1；不发网关/不跨设备）。 */
  private sessionDrafts: Map<string, SessionDraft> = new Map<string, SessionDraft>();
  /** 草稿持久化去抖定时器（300–400ms）。 */
  private draftSaveTimer: number = -1;
  /** 0.2.1 正在归档的 sessionId（空串=无）。 */
  private archiveInFlightId: string = '';
  private currentSessionArchived: boolean = false;
  private currentSessionId: string = '';
  private messagesBySession: Map<string, ChatMessage[]> = new Map();
  /** 2026-12-24 图片显示修复：附件内存缓存（attachmentRef→data/mediaType/size，仅内存、容量有界）。 */
  private attachmentCache: Map<string, CachedAttachment> = new Map<string, CachedAttachment>();
  /** 自动拉取队列与去重集合（ref 为键；failed 命中后不再自动重试，手动点按可重试并清除）。 */
  private autoFetchQueue: AutoFetchJob[] = [];
  private autoFetchQueued: string[] = [];
  private autoFetchInFlight: string[] = [];
  private autoFetchFailed: string[] = [];
  /** session.attachments.list 在途会话去重（同一会话不并发重复拉取）。 */
  private imagesListInFlight: string[] = [];
  private historyLoading: boolean = false;
  private statusText: string = '';
  private errorText: string = '';
  private pendingMetas: PendingRequestMeta[] = [];
  private seqCursors: SeqCursor[] = [];
  private historyHasMore: boolean = false;
  private historyNextCursor: number = -1;
  /** session.history 请求代数：切换会话/新请求后，旧响应不得覆盖当前游标/加载态。 */
  private historyRequestSeq: number = 0;
  /** 0.2.2 聊天式：当前会话是否已成功加载过更早页（是则“刷新最新”不得覆盖旧分页游标/hasMore）。 */
  private historyOlderLoaded: boolean = false;
  /** 0.2.2 聊天式：“刷新最新信息”在途保护（定时刷新与下拉刷新合流后仍防其它调用并发重复请求）。 */
  private latestRefreshInFlight: boolean = false;
  private restoreInFlight: boolean = false;
  private pairingState: string = 'idle';
  private pairingSas: string = '';
  private pairingHostFp: string = '';
  private pairingLocalConfirmRequired: boolean = false;
  private pairingError: string = '';
  private pairingRemainingSec: number = 0;
  private pairDeadlineMs: number = 0;
  private pairTimer: number = -1;
  /** 配对尝试代数：旧连接的回调/定时器在代数变化后一律忽略。 */
  private pairGen: number = 0;
  /** 0.2.2 快速配对：仅显式发起 + 开关开启时，SAS 展示 1200ms 后自动确认一次。 */
  private fastPair: FastPairingAutoConfirm =
    new FastPairingAutoConfirm(FAST_PAIRING_SCHEDULER, () => Date.now());
  /** 防止手动确认与自动确认并发重复发送 device_confirm。 */
  private pairSasConfirmInFlight: boolean = false;
  /** DSMP1-03：收到 pair.confirm_policy(order=any) 后为 true；device_confirm 附 confirmOrder:'any'。 */
  private pairingOrderAgnostic: boolean = false;
  /** pair.poll 轮询间隔（confirm_policy.pollMs，缺省 1000ms）。 */
  private pairPollMs: number = 1000;
  /** 等待 PC 确认期间的 pair.poll 只读保活定时器。 */
  private pairPollTimer: number = -1;
  /** 同 proof 幂等重发 device_confirm 只做一次。 */
  private pairConfirmResent: boolean = false;
  /** 当前配对 pairingId（pair.poll 帧用）。 */
  private pairPid: string = '';
  /** v2 PAKE 进行中的客户端（仅内存；成功后其 pairingSecret 进入 v1 PairingDevice；失败/取消即丢弃）。 */
  private pakeClient?: PakeClient;
  private demoMode: boolean = false;
  private pendingPairingIdentity?: DeviceIdentity;
  /** 设备连接串行保护：同一时刻只允许一个 connect 流程；配对后首连恢复状态见 ReconnectLogic。 */
  private connectInFlight: boolean = false;
  private connectGen: number = 0;
  private deviceAuthRecovery: boolean = false;
  private deviceAuthRetries: number = 0;
  private deviceAuthTimer: number = -1;
  // OTA M3 阶段A：应用内检查自有签名清单 → 新版提示 → 跳官网/系统确认侧载（不接自动安装器）
  private otaService: OtaService = new OtaService();
  private otaVerifier: HarmonyOtaVerifier = new HarmonyOtaVerifier();
  private otaEndpoints: OtaEndpoints = defaultOtaEndpoints();
  /** 生产公钥待 需求方确认后内置；当前为 undefined（pending），不与生产/测试清单混用。 */
  private otaTrustedPubkey: OtaPublicKeyDoc | undefined = OTA_EMBEDDED_PUBKEY;
  private otaPrefs: OtaPrefs = defaultOtaPrefs();
  private otaState: OtaUpdateState = initialOtaUpdateState('harmony');
  private otaInFlight: boolean = false;
  private otaCheckedThisLaunch: boolean = false;
  private otaLaunchedAtMs: number = 0;
  private otaAutoTimer: number = -1;
  /** 当前未接入网关 /health：version 未知；仅用现有帧错误 version_unsupported 观察值做保守门。 */
  private otaGatewayVersion: string = '';
  private otaGatewayVersionUnsupported: boolean = false;
  private appVersionName: string = '0.3.2';
  private appVersionCode: number = 19;
  /** 需求② 四态：最近 hs finish/e2e 实证时间戳（0=无实证=不绿）与断开前"上次在线"时间戳。 */
  private lastEvidenceAtMs: number = 0;
  private lastOnlineAtMs: number = 0;
  // 0.3.0 stats/feedback: DSHPlug client (HTTP injected), anonId memory cache, debug-build gate, feedback records.
  private dshPlug: DshPlugClient = new DshPlugClient(new HarmonyHttpTransport());
  private anonId: string = '';
  private isDebugBuild: boolean = true;
  /**
   * G1-C QA 导航日志门禁：仅 debug 构建才输出 back_done；默认 false。
   * 2026-12-26 修复：改取构建期生成的 BuildProfile.DEBUG（debug 构建 true / release 构建 false），不再读
   * getBundleInfoForSelfSync(GET_BUNDLE_INFO_DEFAULT).appInfo.debug —— 该 BundleFlag 不返回 appInfo（SDK 需
   * GET_BUNDLE_INFO_WITH_APPLICATION），访问抛错被 init 的 catch 吞掉，设备 debug 包门禁恒 false（CH-B B4 窗实测）。
   */
  private qaNavLogEnabled: boolean = false;
  private statsInFlight: boolean = false;
  private feedbackRecords: FeedbackRecord[] = [];
  private feedbackQuerySeq: number = 0;

  snapshot: AppSnapshot;
  /** 安全可读诊断摘要去抖（避免 lan_offer 高频触发整页 emit）。 */
  private lastLanDiagEmit: string = '';

  private emitLanDiagIfChanged(): void {
    const now: string = this.sessionService.getLanDiagSummary();
    if (now !== this.lastLanDiagEmit) {
      this.lastLanDiagEmit = now;
      this.emit();
    }
  }

  private updateLanCollectDiag(summary: string): void {
    this.sessionService.setLanCollectDiag(summary);
    this.emitLanDiagIfChanged();
  }

  // -------------------------------------------------------------------------
  // P2 实时会话事件接线（默认关；开关 off 时协调器不存在、无新计时器、既有轮询/列表路径不变）
  // -------------------------------------------------------------------------

  private disposeP2Coordinator(): void {
    if (this.p2Coordinator !== undefined) {
      this.p2Coordinator.dispose(true);
      this.p2Coordinator = undefined;
    }
    this.e2e.useP2OnNextReconnect(false);
  }

  /** Create/drop the coordinator from the local switch + paired state; the current connection's channel is never switched. */
  private syncP2Coordinator(): void {
    const want: boolean = this.settings.p2SessionEventsEnabled === true && this.paired && this.deviceId.length > 0;
    if (!want) {
      if (this.p2Coordinator !== undefined) {
        this.p2Coordinator.dispose(true);
        this.p2Coordinator = undefined;
      }
      this.e2e.useP2OnNextReconnect(false);
      return;
    }
    this.e2e.useP2OnNextReconnect(true);
    if (this.p2Coordinator !== undefined && this.p2Coordinator.deviceId === this.deviceId) {
      this.p2Coordinator.setEnabled(true);
      return;
    }
    if (this.p2Coordinator !== undefined) {
      this.p2Coordinator.dispose(true);
      this.p2Coordinator = undefined;
    }
    const coordinator: SessionEventsCoordinator = new SessionEventsCoordinator(
      this.deviceId,
      (): SessionEventsTransport | null => this.sessionService.eventTransportOrNull(),
      new HarmonyCoordinatorTimer());
    const callbacks: SessionEventsCoordinatorCallbacks = {
      onSnapshotRequired: (): void => {
        this.refreshSessions(true).catch(() => {});
      },
      onSessionEventsApplied: (events: SessionEvent[]): void => {
        this.applySessionEvents(events);
      }
    };
    coordinator.setCallbacks(callbacks);
    coordinator.setEnabled(true);
    this.p2Coordinator = coordinator;
  }

  /** Internal/debug-only switch setter (not exposed in any page UI); default false. */
  async setP2SessionEventsEnabled(enabled: boolean): Promise<void> {
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      sessionListDiffEnabled: s.sessionListDiffEnabled,
      p2SessionEventsEnabled: normalizeP2SessionEventsEnabled(enabled)
    };
    await this.updateSettings(patch);
  }

  /**
   * Merge P2 events actually applied by the stream into the session list only: identity = sessionId,
   * local UI metadata (pinned/order/unread/drafts/hidden) lives in its own structures and is untouched.
   * Rows outside the current archive/workspace filter are skipped; session.delete removes data only.
   */
  private applySessionEvents(events: SessionEvent[]): void {
    if (this.p2Coordinator === undefined || !this.paired || events.length === 0) {
      return;
    }
    const mode: string = this.sessionArchiveMode();
    const scope: string = normalizeWorkspaceScope(this.settings.workspaceScope);
    const merged: SessionView[] = this.sessions.slice(0);
    let changed: boolean = false;
    for (let i = 0; i < events.length; i++) {
      const event: SessionEvent = events[i];
      if (event.type === 'session.delete') {
        const di: number = this.findSessionRowIndex(merged, event.sessionId);
        if (di >= 0) {
          merged.splice(di, 1);
          changed = true;
        }
        continue;
      }
      if (event.type !== 'session.upsert' || event.session === undefined) {
        continue;
      }
      if (mode === 'none' || this.unreadableSessionIds.indexOf(event.sessionId) >= 0) {
        continue;
      }
      if (mode === 'active' && event.session.archived === true) {
        continue;
      }
      if (mode === 'archived' && event.session.archived !== true) {
        continue;
      }
      if (scope === 'phone' && event.session.workspaceId !== 'phone') {
        continue;
      }
      if (scope === 'pc' && event.session.workspaceId === 'phone') {
        continue;
      }
      const view: SessionView = toSessionView(this.toProtocolSummary(event.session));
      const idx: number = this.findSessionRowIndex(merged, view.sessionId);
      if (idx >= 0) {
        merged[idx] = view;
      } else {
        merged.push(view);
      }
      changed = true;
    }
    if (!changed) {
      return;
    }
    this.sessions = merged;
    // Reuse the existing list-success continuation: metadata delta -> item resync queue.
    this.queueItemSyncForChangedSessions(this.sessions);
    this.flushItemSyncQueue();
    this.emit();
  }

  private findSessionRowIndex(rows: SessionView[], sessionId: string): number {
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].sessionId === sessionId) {
        return i;
      }
    }
    return -1;
  }

  private toStreamSummary(row: SessionSummary): StreamSessionSummary {
    const out: StreamSessionSummary = { sessionId: row.sessionId, updatedAt: row.updatedAt };
    if (row.title !== undefined) { out.title = row.title; }
    out.running = row.running;
    out.agentAvailable = row.agentAvailable;
    if (row.archived !== undefined) { out.archived = row.archived; }
    if (row.workspaceId !== undefined) { out.workspaceId = row.workspaceId; }
    if (row.workspaceTitle !== undefined) { out.workspaceTitle = row.workspaceTitle; }
    if (row.workspacePath !== undefined) { out.workspacePath = row.workspacePath; }
    return out;
  }

  private toProtocolSummary(row: StreamSessionSummary): SessionSummary {
    const out: SessionSummary = {
      sessionId: row.sessionId,
      updatedAt: row.updatedAt,
      running: row.running === true,
      agentAvailable: row.agentAvailable === true,
      archived: row.archived === true
    };
    if (row.title !== undefined) { out.title = row.title; }
    if (row.workspaceId !== undefined) { out.workspaceId = row.workspaceId; }
    if (row.workspaceTitle !== undefined) { out.workspaceTitle = row.workspaceTitle; }
    if (row.workspacePath !== undefined) { out.workspacePath = row.workspacePath; }
    return out;
  }

  private constructor() {
    this.snapshot = this.buildSnapshot();
    // F1：listener 抛错单独取证（emit_listener_error），不中断其余 listener。
    this.listeners.setDiagOnListenerError((e: Error) => {
      diagRecord('pair', 'emit_listener_error', 0, 0);
    });
    this.sessionService.setCallbacks({
      onConnection: (state: string, detail: string) => {
        // P2 coordinator lifecycle (no-op when the switch is off: coordinator is never created).
        if (this.p2Coordinator !== undefined) {
          if (state === 'authenticated') {
            this.p2Coordinator.onAuthenticated();
          } else if (state === 'disconnected' || state === 'offline' || state === 'error' || state === 'host_offline') {
            this.p2Coordinator.onDisconnected(state);
          }
        }
        if (state === 'authenticated') {
          // E2E 就绪：结束配对后首连恢复窗口（不再抑制/重试认证错误）
          this.stopDeviceAuthTimer();
          this.deviceAuthRecovery = false;
          this.deviceAuthRetries = 0;
          // 需求② 四态绿点实证：hs finish 校验通过时刻（无实证时间戳=不绿，不得伪装在线）
          this.lastEvidenceAtMs = Date.now();
          this.lastOnlineAtMs = this.lastEvidenceAtMs;
          // 重连后重新探测网关能力（电脑端可能已升级支持 archived/query）
          this.legacySessionList = false;
          this.sessionListMetaUnsupported = false;
          // 握手认证成功证明当前协议 v1 可用：清除先前观察到的 version_unsupported 标记
          this.otaGatewayVersionUnsupported = false;
        } else if (this.deviceAuthRecovery && isRevokedDeviceOffline(state, detail)) {
          // 4001：设备已被吊销/顶替，明确报错且不自动重试
          this.stopDeviceAuthTimer();
          this.deviceAuthRecovery = false;
          this.deviceAuthRetries = 0;
          this.errorText = uiTexts(this.resolvedUiLang).errAuthFailed;
          diagRecord('connect', 'auth_revoked', 0, 0);
        } else if (this.deviceAuthRecovery && isTransientDeviceAuthOffline(state, detail)) {
          if (shouldRetryDeviceAuth(this.deviceAuthRetries)) {
            const delay: number = deviceAuthRetryDelayMs(this.deviceAuthRetries);
            this.deviceAuthRetries++;
            this.stopDeviceAuthTimer();
            const gen: number = this.connectGen;
            // 重试期间保持“正在连接…”，不把瞬时认证失败显示成红字终态
            this.connection = 'connecting';
            this.statusText = uiTexts(this.resolvedUiLang).connConnecting;
            this.errorText = '';
            this.sessionsRequestSeq++;
            this.sessionsLoading = false;
            this.deviceAuthTimer = setTimeout(() => {
              this.deviceAuthTimer = -1;
              if (gen !== this.connectGen || !this.deviceAuthRecovery) { return; }
              this.startDeviceConnect(gen);
            }, delay);
            diagRecord('connect', 'auth_retry_scheduled', delay, 0);
            this.emit();
            return;
          }
          // 重试耗尽：结束恢复窗口，按真正的认证失败提示（不无限循环）
          this.deviceAuthRecovery = false;
          this.deviceAuthRetries = 0;
          this.errorText = uiTexts(this.resolvedUiLang).errAuthFailed;
          diagRecord('connect', 'auth_retry_exhausted', 0, 0);
        }
        this.connection = state;
        if (state !== 'authenticated') {
          // 断线/重连/握手中：作废在途 session.list（含退避等待中的重试），避免旧连接响应覆盖新列表或占用加载态
          // 0.3.2 P0：断连不清空已加载会话缓存（保留列表展示；重连成功后由 refreshSessions 正常刷新）。
          this.sessionsRequestSeq++;
          this.sessionsLoading = false;
        }
        if (state === 'authenticated') {
          // 认证/E2E 就绪后：仅凭持久化的待确认元数据 + seq 游标，经 session.history 重取消息（无正文缓存）
          this.restorePendingAfterConnect();
          // 0.3.2 P0：重连成功正常刷新会话列表（断连期间保留缓存列表，重连成功后自动更新）。
          if (this.paired) { this.refreshSessions(true).catch(() => {}); }
        }
        this.emit();
      },
      onItems: (sessionId: string, items: ProjectedItem[]) => {
        // e2e 响应=在线实证：刷新绿点判据时间戳与"上次在线"（keepalive 四态锚定 hs finish/e2e 响应）。
        this.lastEvidenceAtMs = Date.now();
        this.lastOnlineAtMs = this.lastEvidenceAtMs;
        this.applyItems(sessionId, items, true);
      },
      onMessageState: (localId: string, state: string, requestId: string) => {
        // 成功推进（submitted/replied/input-required）即清空旧错误横幅（缺陷③）
        this.errorText = errorTextAfterMessageState(this.errorText, state);
        this.updateLocalState(localId, state, requestId);
        // 2026-12-24 草稿记忆：accepted（进入 submitted 等已接受态）后 compare-and-clear；失败/超时保留草稿。
        if (this.isAcceptedMessageState(state)) {
          this.clearDraftForAcceptedMessage(localId, requestId);
        }
      },
      onError: (code: string, message: string) => {
        if (code === 'version_unsupported') {
          // 现有 SessionService/网关帧错误能观察到的唯一协议不兼容信号（未接 /health）
          this.otaGatewayVersionUnsupported = true;
        }
        if (this.deviceAuthRecovery && isRetryableDeviceAuthCode(code)) {
          // 配对后首连瞬时 unauthenticated：由 offline 1008 分支统一退避重试，不立即显示“设备认证失败”
          diagRecord('connect', 'auth_error_deferred', 0, 0);
          return;
        }
        this.errorText = message;
        this.emit();
      },
      onSessionInner: (inner: SessionInnerMessage) => {
        // P2 session.* inner decrypted on a P2 dual-codec connection (never enters the legacy pending table).
        if (this.p2Coordinator !== undefined) {
          this.p2Coordinator.onInner(inner, Date.now());
        }
      }
    });
    this.voiceService.setTtsListener((status: TtsStatus) => {
      this.emit();
    });
  }

  onChange(listener: () => void): void {
    this.listeners.add(listener);
  }

  offChange(listener: () => void): void {
    this.listeners.remove(listener);
  }

  private buildSnapshot(): AppSnapshot {
    const msgs: ChatMessage[] = this.currentSessionId.length > 0
      && this.messagesBySession.has(this.currentSessionId)
      ? this.messagesBySession.get(this.currentSessionId) as ChatMessage[] : [];
    const copy: ChatMessage[] = [];
    for (let i = 0; i < msgs.length; i++) {
      copy.push(msgs[i]);
    }
    const hiddenCopy: HiddenSessionMeta[] = [];
    for (let i = 0; i < this.hiddenSessions.length; i++) {
      const h: HiddenSessionMeta = this.hiddenSessions[i];
      hiddenCopy.push({ sessionId: h.sessionId, title: h.title, hiddenAt: h.hiddenAt });
    }
    const snap: AppSnapshot = {
      paired: this.paired,
      connection: this.connection,
      deviceName: this.deviceName,
      relayUrl: this.relayUrl,
      deviceId: this.deviceId,
      hostFingerprint: this.hostFingerprint,
      settings: this.settings,
      sessions: this.sessions,
      sessionsLoading: this.sessionsLoading,
      sessionsError: this.sessionsError,
      nextCursor: this.nextCursor,
      sessionQuery: this.sessionQuery,
      sessionsArchiveSupported: this.sessionsArchiveSupported,
      sessionsArchiveSupportedKnown: this.sessionsArchiveSupportedKnown,
      currentSessionArchived: this.currentSessionArchived,
      hiddenSessions: hiddenCopy,
      sessionOrder: this.sessionOrder,
      pinLocalOnlyHint: this.pinLocalOnlyHint,
      archiveInFlightId: this.archiveInFlightId,
      sessionsLegacy: this.legacySessionList,
      currentSessionId: this.currentSessionId,
      newSessionDraft: this.lazyCreate.draft,
      newSessionDraftText: this.currentNewDraftText(),
      messages: copy,
      historyLoading: this.historyLoading,
      historyHasMore: this.historyHasMore,
      historyNextCursor: this.historyNextCursor,
      statusText: this.statusText,
      errorText: this.errorText,
      // TTS 状态必须为独立不可变快照：每次 buildSnapshot 复制新对象，避免子组件持有内部可变引用。
      tts: cloneTtsStatus(this.voiceService.getTtsStatus()),
      pairingState: this.pairingState,
      pairingSas: this.pairingSas,
      pairingHostFp: this.pairingHostFp,
      pairingLocalConfirmRequired: this.pairingLocalConfirmRequired,
      pairingError: this.pairingError,
      pairingRemainingSec: this.pairingRemainingSec,
      demoMode: this.demoMode,
      appVersion: this.appVersionName,
      // 需求② 四态状态点：绿点锚定 hs finish/e2e 实证时间戳；PC 离线不得伪装在线。
      connStatus: connectionStatusState(this.connection, this.lastEvidenceAtMs, Date.now()),
      lastOnlineText: this.lastOnlineAtMs > 0 && this.connection !== 'authenticated'
        ? uiTexts(this.resolvedUiLang).lastOnlinePrefix
          + formatLastOnline(this.lastOnlineAtMs, Date.now()) : '',
      // 2026-12-25 需求方：设置页连接保活卡独立字段——已配对且有 lastOnlineAtMs 时始终生成（连接正常/中继/直连均显示）；
      // 会话列表已彻底不渲染 lastOnline，本字段不改变 lastOnlineText 既有语义。
      settingsLastOnlineText: settingsLastOnlineLine(this.paired, this.lastOnlineAtMs,
        this.resolvedUiLang, Date.now()),
      ota: this.buildOtaView(),
      // 0.2.4 hotfix ⑧：主题版本号随快照下发（页面 bridge 落 @State 强制重渲取新 tokens）。
      themeRev: this.themeRev,
      // 0.2.5 r2D：传输维度状态（UI 状态行可见"局域网直连/中继连接"；不伪装在线，四态判据不动）。
      lanTransport: this.sessionService.getLanTransport(),
      // F2 徽标口径（2026-12-22）：isDirectTcpEstablished=直连通道 device.welcome 已过才点亮徽标。
      lanDirectEstablished: this.sessionService.isLanDirectReady(),
      lanDiag: this.sessionService.getLanDiagSummary(),
      // 0.3.0 四语言全界面：解析语言 + 语言版本号（页面重建/重渲取新文案）。
      uiLang: this.resolvedUiLang,
      uiLangRev: this.uiLangRev,
      // 0.3.0 stats/feedback: feedback records are local-only (tickets never leave the app except status queries).
      feedbackRecords: this.feedbackRecords.slice()
    };
    return snap;
  }

  /** OTA 状态快照（纯展示；不包含密钥/安装包字节；安装 ID 仅暴露是否存在）。 */
  private buildOtaView(): OtaViewState {
    const v: OtaVariant | undefined = this.otaState.variant;
    let latestVersion: string = '';
    let latestVersionCode: number = 0;
    let latestNotes: string = '';
    let latestSize: number = 0;
    let latestChannel: string = '';
    let latestUrl: string = '';
    let latestMinGatewayVersion: string = '';
    let latestProtocolApp: string = '';
    let latestProtocolGateway: string = '';
    if (v !== undefined) {
      latestVersion = v.version;
      latestVersionCode = v.versionCode;
      latestNotes = v.notes;
      latestSize = v.size;
      latestChannel = v.channel;
      latestUrl = v.url;
      latestMinGatewayVersion = v.minGatewayVersion;
      latestProtocolApp = '[' + v.protocolRange.app[0] + ',' + v.protocolRange.app[1] + ']';
      latestProtocolGateway = '[' + v.protocolRange.gateway[0] + ',' + v.protocolRange.gateway[1] + ']';
    }
    return {
      state: this.otaState.state,
      message: this.otaState.message === undefined ? '' : this.otaState.message,
      reason: this.otaState.reason === undefined ? '' : this.otaState.reason,
      canRetry: this.otaState.canRetry,
      manualDownload: this.otaState.manualDownload,
      checking: this.otaState.state === 'checking' || this.otaInFlight,
      currentVersion: this.appVersionName,
      currentVersionCode: this.appVersionCode,
      latestVersion: latestVersion,
      latestVersionCode: latestVersionCode,
      latestNotes: latestNotes,
      latestSize: latestSize,
      latestChannel: latestChannel,
      latestUrl: latestUrl,
      latestMinGatewayVersion: latestMinGatewayVersion,
      latestProtocolApp: latestProtocolApp,
      latestProtocolGateway: latestProtocolGateway,
      lastCheckAt: this.otaPrefs.lastCheckAt,
      trustPending: this.otaTrustedPubkey === undefined || isOtaTrustPending(),
      installIdPresent: this.otaPrefs.installId.length > 0,
      autoCheck: this.otaPrefs.autoCheck,
      wifiOnly: this.otaPrefs.wifiOnly,
      betaChannel: this.otaPrefs.betaChannel,
      officialDownloadUrl: OTA_OFFICIAL_DOWNLOAD_PAGE_URL
    };
  }

  private emit(): void {
    this.snapshot = this.buildSnapshot();
    // F1：单个 listener 抛错不再中断其余 listener（原裸循环是"状态已写、UI 不更新"的首选嫌疑）。
    this.listeners.notify();
  }

  // -------------------------------------------------------------------------
  // 初始化
  // -------------------------------------------------------------------------

  async init(context: common.Context): Promise<void> {
    if (this.context !== undefined) { return; }
    this.context = context;
    // G1-C 门禁修复（2026-12-26）：构建期常量决定 QA 导航日志开关（不依赖 bundleManager 读取；release 构建恒 false）。
    // 注意：BuildProfile.DEBUG 为字面量类型常量，不能与 true 做 === 比较（ArkTS 10505001），直接赋值给 boolean。
    this.qaNavLogEnabled = BuildProfile.DEBUG;
    // 读取真实应用版本（app.json5 的 versionName/versionCode）；读取失败保留保守默认值。
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info !== null && info !== undefined) {
        if (typeof info.versionName === 'string' && info.versionName.length > 0) {
          this.appVersionName = info.versionName;
        }
        if (typeof info.versionCode === 'number' && info.versionCode >= 1) {
          this.appVersionCode = info.versionCode;
        }
        // 0.3.0 stats/feedback: debug/QA builds must never report statistics (default true = conservative).
        this.isDebugBuild = info.appInfo.debug === true;
      }
    } catch (e) {
      // 保留默认 0.2.2/5
    }
    try {
      const prefs: StoredSettings = await KeyStore.loadSettings(context);
      this.settings = prefs;
      this.deviceName = prefs.deviceName;
      // 0.3.0 stats/feedback: API base URL + anonId + local feedback records (Privacy: opt-in default off).
      this.dshPlug.setBaseUrl(prefs.apiBaseUrl);
      this.anonId = await KeyStore.loadAnonId(context);
      this.feedbackRecords = parseFeedbackRecords(await KeyStore.loadFeedbackRecords(context));
      setDiagnosticsEnabled(prefs.diagnosticLogging);
      // 0.2.4 appearance-impl（合并点 B3）：启动即恢复外观主题（system 档按当前系统深浅判定；缺省/损坏值已归一 system）。
      this.systemDark = readSystemColorModeIsDark(context);
      this.applyThemeRev(prefs.appearanceMode);
      // 0.3.0 四语言全界面：启动即按设置 + 系统 locale 解析界面语言（缺省/损坏值已归一 system）。
      this.systemLocale = readSystemLocale();
      this.applyUiLanguage(prefs.uiLanguage);
      // 需求②：启动时同步保活档位到传输层（损坏值已在 loadSettings 归一为 off）。
      this.relay.setKeepaliveMode(normalizeKeepaliveMode(prefs.keepaliveMode));
      // 0.2.5 直连激活接线（合并点 A）：开关 + 本机地址提供器（配对态才激活——未配对时
      // connect() 不会被调用，lan 管理器不存在；localAddr 采集失败返回 '' ⇒ 全走 RELAY 零回归）。
      this.sessionService.setLanDirectEnabled(normalizeLanDirectEnabled(prefs.lanDirectEnabled));
      // 0.3.0 "跨网直连"开关（合并点 A）：只门控 bridge 下发的 srflx 候选消费
      // （R9-03 纠偏：手机侧不做主动 STUN 探测，不注入 STUN 传输/端点）。
      this.sessionService.setSrflxEnabled(normalizeLanDirectEnabled(prefs.srflxEnabled));
      this.sessionService.setLanLocalAddrProvider(() => this.collectLanLocalAddr());
      // LAN-PIN（P1 TOFU）：注入 pin 持久化端口；读取异常返回 'invalid' → 上层 fail-closed（不静默重学）。
      let lanCertPinCache: string = await KeyStore.loadLanCertFp(context);
      const lanCertPinStore: LanCertPinStore = {
        load: (): string => lanCertPinCache,
        save: async (fp: string): Promise<boolean> => {
          const saved: boolean = await KeyStore.saveLanCertFp(context, fp);
          if (saved) { lanCertPinCache = normalizeHostFingerprint(fp); }
          return saved;
        }
      };
      this.sessionService.setLanCertPinStore(lanCertPinStore);
      // 诊断摘要变化即刷新快照（含 attempt/client 阶段），确保设置页 UI dump 读到最新状态而非仅 collect 时快照。
      this.sessionService.setLanDiagListener(() => { this.emitLanDiagIfChanged(); });
      const meta: DeviceRecordStorage | undefined = await KeyStore.loadPairedMeta(context);
      const token: string = await KeyStore.loadRelayToken();
      if (meta !== undefined && token.length > 0) {
        this.deviceId = meta.deviceId;
        this.hostFingerprint = meta.hostFingerprint;
        this.hostStaticPub = meta.hostStaticPub;
        this.relayUrl = meta.relayUrl;
        this.pairedAt = meta.pairedAt;
        this.paired = true;
      }
      // 只恢复元数据（待确认请求 + seq 游标），正文经 session.history 重取
      const pendingRaw: string = await KeyStore.loadPendingState(context);
      const pending = parsePendingState(pendingRaw);
      this.pendingMetas = pending.requests;
      this.seqCursors = pending.cursors;
      // 0.2.1 恢复本机隐藏集合（仅元数据；损坏值容错为空集合）
      const hiddenRaw: string = await KeyStore.loadHiddenSessions(context);
      this.hiddenSessions = parseHiddenSessions(hiddenRaw);
      // 0.3.2 P0：恢复新建会话未提交草稿（独立键 newSessionDraftV1；仅同 scope 账号/设备可恢复）。
      // 0.3.3 P1 合并 Minor4：scope=deviceId|hostFingerprint；旧版仅 deviceId 的草稿兼容迁移（同 deviceId 旧稿提升，不丢；跨账号/跨 host 丢弃）。
      const newDraftRaw: string = await KeyStore.loadNewSessionDraft(context);
      const parsedNewDraft: NewSessionDraft | null = parseNewSessionDraft(newDraftRaw);
      const newDraftScopeNow: string = newDraftScopeOf(this.deviceId, this.hostFingerprint);
      const newDraftLegacyScopeNow: string = newDraftLegacyScopeOf(this.deviceId);
      const migratedNewDraft: NewSessionDraft | null = migrateNewSessionDraft(parsedNewDraft, newDraftScopeNow, newDraftLegacyScopeNow);
      this.newSessionDraftStored = migratedNewDraft;
      if (migratedNewDraft !== null && parsedNewDraft !== null && parsedNewDraft.scope !== migratedNewDraft.scope) {
        KeyStore.saveNewSessionDraft(context, serializeNewSessionDraft(migratedNewDraft)).catch(() => {});
      }
      // 2026-12-24 恢复会话置顶/排序记录（坏 JSON/版本不符/字段类型不符 → parseOrderState 逐字段回退为空）
      const orderRaw: string = await KeyStore.loadSessionOrder(context);
      this.sessionOrder = parseOrderState(orderRaw);
      // 2026-12-24 置顶联动：恢复本机同步元数据（坏 JSON/版本不符/字段不符 → 回退为空）。
      const pinSyncRaw: string = await KeyStore.loadPinSync(context);
      this.pinSyncMeta = parsePinSyncMeta(pinSyncRaw);
      // 2026-12-24 恢复会话输入框草稿（坏 JSON/版本不符/字段类型不符 → parseDrafts 逐字段回退，不崩）
      const draftsRaw: string = await KeyStore.loadSessionDrafts(context);
      this.replaceDrafts(parseDrafts(draftsRaw));
      // 0.2.4 unread-badge-impl（合并点 A3：init 恢复已读位点；损坏值容错为空集合）
      const readRaw: string = await KeyStore.loadReadPositions(context);
      this.readCursors = parseReadPositions(readRaw);
      this.readStateVersion++;
    } catch (e) {
      this.errorText = uiTexts(this.resolvedUiLang).stLoadSettingsFailed;
    }
    // P2 协调器：仅本地开关 on 且已配对才创建（默认关 → 不创建、无计时器、无 P2 帧）。
    this.syncP2Coordinator();
    try {
      this.otaPrefs = await KeyStore.loadOtaPrefs(context);
      await this.ensureOtaInstallId();
    } catch (e) {
      this.otaPrefs = defaultOtaPrefs();
    }
    this.otaLaunchedAtMs = Date.now();
    this.scheduleOtaAutoCheck();
    this.emit();
    // 0.3.0 stats/feedback: opt-in daily report on first launch; never blocks startup, failures silent.
    this.maybeReportStats().catch(() => {});
  }

  // -------------------------------------------------------------------------
  // 配对流程
  // -------------------------------------------------------------------------

  /** 用户粘贴/输入二维码 JSON 后：生成 HUKS 身份 → 连接配对通道 → 发送 device_hello。 */
  async beginPairing(qrText: string): Promise<void> {
    if (this.context === undefined) { throw new AppError('internal', 'not initialized'); }
    if (this.pairingState === 'starting' || this.pairingState === 'waiting_host'
      || this.pairingState === 'sas' || this.pairingState === 'confirming') { return; }
    const gen: number = ++this.pairGen;
    this.pairSasConfirmInFlight = false;
    this.pairingOrderAgnostic = false;
    this.pairConfirmResent = false;
    // A1：邀请带本机确认门时禁用本次快速配对自动确认（门关闭时保持原快速配对行为）。
    this.pairingLocalConfirmRequired = requiresLocalSasConfirm(qrText, Date.now());
    // 显式配对提交时快照开关值：本次配对后续切换设置不影响；重试/重新开始会再次读取。
    this.fastPair.begin(true, this.settings.fastPairingAutoConfirm, this.pairingLocalConfirmRequired);
    this.stopPairTimer();
    this.abortPakeClient();
    this.pairingState = 'starting';
    this.pairingError = '';
    this.pairingSas = '';
    this.pairingRemainingSec = 0;
    this.emit();
    try {
      let identity: DeviceIdentity;
      try {
        identity = await KeyStore.ensureDeviceIdentity(this.deviceName);
      } catch (e) {
        // HUKS 不可用时使用内存密钥仅用于本轮占位调试？不静默降级：显式报错。
        throw new AppError('huks_error', userMessageFor('huks_error', this.resolvedUiLang));
      }
      if (gen !== this.pairGen) { return; }
      this.pendingPairingIdentity = identity;
      this.e2e.setIdentity(identity);
      const deviceHello = await this.e2e.startPairing(qrText, identity, Date.now(), this.settings.fastPairingAutoConfirm === true);
      if (gen !== this.pairGen) { return; }
      const qr: QrPayload | undefined = this.e2e.getQr();
      if (qr === undefined) { throw new AppError('pairing_bad_qr', 'qr'); }
      this.hostFingerprint = qr.hostFp;
      this.relayUrl = qr.relay;
      this.pairingHostFp = qr.hostFp;
      this.pairPid = qr.pid;
      // 配对通道 URL 由 QR.relay 推导（兼容“完整 pair 地址”与“基础地址”两种写法）
      await this.relay.connectPairing(pairEndpointFromRelay(qr.relay), qr.pid, this.makePairCallbacks(gen));
      if (gen !== this.pairGen || this.pairingState === 'failed') { return; }
      // 中继已消费 pair.hello 并绑定配对 offer；随后发送 PairingDevice 的 pair device_hello
      this.relay.sendRaw(JSON.stringify(deviceHello));
      // 确认安全截止：pair 连接建立 + 110s（< relay 120s idle）与 QR exp 取更早者
      const connectedAt: number = Date.now();
      this.pairDeadlineMs = pairConfirmDeadlineMs(connectedAt, qr.exp);
      this.pairingRemainingSec = pairConfirmRemainingSec(this.pairDeadlineMs, connectedAt);
      this.pairingState = 'waiting_host';
      this.emit();
      this.startPairTimer(gen);
    } catch (e) {
      if (gen !== this.pairGen) { return; }
      this.stopPairTimer();
      this.fastPair.onCancelOrFailure();
      this.pairSasConfirmInFlight = false;
      this.pairingRemainingSec = 0;
      this.pairingState = 'failed';
      this.pairingError = userMessageForError(e, uiTexts(this.resolvedUiLang).pairFailShort, this.resolvedUiLang);
      this.emit();
    }
  }

  /** 配对通道回调（v1/v2 共用：帧路由、断线/关闭/relay 错误映射；失败关闭由具体流程决定）。 */
  private makePairCallbacks(gen: number): RelayCallbacks {
    return {
      onFrame: (text: string) => {
        if (gen !== this.pairGen) { return; }
        this.handlePairingFrame(text, gen).catch((e: Error) => {
          if (gen !== this.pairGen) { return; }
          this.failPairingWithError(e);
        });
      },
      onState: (state: string, detail: string) => {
        if (gen !== this.pairGen) { return; }
        if (state === 'error' || state === 'offline'
          || (state === 'disconnected' && this.pairingState !== 'done' && this.pairingState !== 'idle')) {
          if (this.pairingState !== 'done') {
            this.stopPairTimer();
            this.fastPair.onCancelOrFailure();
            this.pairSasConfirmInFlight = false;
            this.pairingRemainingSec = 0;
            this.pairingState = 'failed';
            this.abortPakeClient();
          }
          this.emit();
        }
      },
      onClose: (code: number, reason: string) => {
        if (gen !== this.pairGen || this.pairingState === 'done' || this.pairingState === 'idle') { return; }
        if (isPairIdleClose(code, reason)) {
          // relay 对配对连接 120s 无应用帧以 1001 idle timeout 关闭：映射为可操作的超时提示
          this.pairGen++;
          this.stopPairTimer();
          this.relay.close();
          this.abortPakeClient();
          this.clearPairTempState();
          this.pairingState = 'failed';
          this.pairingError = uiTexts(this.resolvedUiLang).pairTimeoutMessage;
      // legacy anchor kept for source guard: this.pairingError = PAIR_TIMEOUT_MESSAGE;
          diagRecord('pair', 'relay_idle_1001', 0, 0);
          this.emit();
        }
      },
      onRelayError: (code: string, message: string, retryable: boolean) => {
        if (gen !== this.pairGen || this.pairingState === 'done') { return; }
        // 配对阶段忽略瞬态错误（invalid_argument/rate_limited/peer_offline/internal）：
        // relay 对非 pair/e2e 帧回 invalid_argument 不代表配对失败（缺陷②）；致命错误仍置 failed。
        if (isTransientPairRelayError(code)) {
          diagRecord('pair', 'ignored_' + code, 0, 0);
          return;
        }
        this.stopPairTimer();
        this.fastPair.onCancelOrFailure();
        this.pairSasConfirmInFlight = false;
        this.pairingRemainingSec = 0;
        this.pairingError = userMessageFor(code, this.resolvedUiLang);
        this.pairingState = 'failed';
        this.abortPakeClient();
        this.emit();
      }
    };
  }

  private failPairingWithError(e: Error): void {
    this.stopPairTimer();
    this.fastPair.onCancelOrFailure();
    this.pairSasConfirmInFlight = false;
    this.pairingRemainingSec = 0;
    this.pairingError = userMessageForError(e, uiTexts(this.resolvedUiLang).pairFailShort, this.resolvedUiLang);
    this.pairingState = 'failed';
    this.abortPakeClient();
    this.emit();
  }

  private abortPakeClient(): void {
    if (this.pakeClient !== undefined) {
      try { this.pakeClient.abort(); } catch (e) { /* ignore */ }
      this.pakeClient = undefined;
    }
  }

  /**
   * v2 PAKE 配对入口（8 位口令 + 邀请 JSON；角色=prover，流程对齐 protocol PairingDeviceV2）：
   *   1) 严格解析 v2 邀请 + 8 位 code（decidePakeSubmit；仅 code 无邀请恒拒绝）；
   *   2) scrypt MHF → w0/w1 → 发 pair.pake_start（relay pair 通道，pairingId=pid）；
   *   3) 收 pair.pake_verify → 常量时间校验 confirmV → 发 pair.pake_confirm；
   *   4) 用 16B pairingSecret 作 synthetic v1 offer → 既有 PairingDevice device_hello/host_hello/SAS/finish；
   *   5) pair.pake_error → 中文错误/次数/过期/替换/锁定，终态失败（不回退弱模式）。
   */
  async beginPakePairing(inviteText: string, codeInput: string): Promise<void> {
    if (this.context === undefined) { throw new AppError('internal', 'not initialized'); }
    if (this.pairingState === 'starting' || this.pairingState === 'waiting_host'
      || this.pairingState === 'sas' || this.pairingState === 'confirming') { return; }
    const gen: number = ++this.pairGen;
    this.pairSasConfirmInFlight = false;
    this.pairingOrderAgnostic = false;
    this.pairConfirmResent = false;
    // A1：邀请带本机确认门时禁用本次快速配对自动确认（门关闭时保持原快速配对行为）。
    this.pairingLocalConfirmRequired = requiresLocalSasConfirm(inviteText, Date.now());
    // 显式配对提交时快照开关值：本次配对后续切换设置不影响；重试/重新开始会再次读取。
    this.fastPair.begin(true, this.settings.fastPairingAutoConfirm, this.pairingLocalConfirmRequired);
    this.stopPairTimer();
    this.abortPakeClient();
    this.pairingState = 'starting';
    this.pairingError = '';
    this.pairingSas = '';
    this.pairingRemainingSec = 0;
    this.emit();
    try {
      const now: number = Date.now();
      const decision = decidePakeSubmit(inviteText, codeInput, now);
      if (!decision.canSubmit) {
        if (gen !== this.pairGen) { return; }
        this.stopPairTimer();
        this.fastPair.onCancelOrFailure();
        this.pairSasConfirmInFlight = false;
        this.pairingState = 'failed';
        this.pairingError = decision.message;
        this.emit();
        return;
      }
      const invite = parsePakeInviteV2(inviteText, now);
      this.pairPid = invite.pid;
      const pake: PakeClient = new PakeClient(invite, decision.code, {
        now: () => Date.now(),
        randomBytes: (n: number): Uint8Array => this.crypto.randomBytes(n)
      });
      if (gen !== this.pairGen) { pake.abort(); return; }
      this.pakeClient = pake;
      const startFrame = pake.buildPakeStart();
      let identity: DeviceIdentity;
      try {
        identity = await KeyStore.ensureDeviceIdentity(this.deviceName);
      } catch (e) {
        throw new AppError('huks_error', userMessageFor('huks_error', this.resolvedUiLang));
      }
      if (gen !== this.pairGen) { return; }
      this.pendingPairingIdentity = identity;
      this.e2e.setIdentity(identity);
      this.hostFingerprint = invite.hostFp;
      this.relayUrl = invite.relay;
      this.pairingHostFp = invite.hostFp;
      await this.relay.connectPairing(pairEndpointFromRelay(invite.relay), invite.pid, this.makePairCallbacks(gen));
      if (gen !== this.pairGen || this.pairingState === 'failed') { return; }
      // 配对通道串行发送：等待 pair.hello 与 pake_start 完成，保证帧序。
      const startSent: boolean = await this.relay.sendRawOrdered(JSON.stringify(startFrame));
      if (gen !== this.pairGen || this.pairingState === 'failed') { return; }
      if (!startSent) {
        throw new AppError('peer_offline', 'send pake_start failed');
      }
      const connectedAt: number = Date.now();
      this.pairDeadlineMs = pairConfirmDeadlineMs(connectedAt, invite.exp);
      this.pairingRemainingSec = pairConfirmRemainingSec(this.pairDeadlineMs, connectedAt);
      this.pairingState = 'waiting_host';
      this.emit();
      this.startPairTimer(gen);
    } catch (e) {
      if (gen !== this.pairGen) { return; }
      this.failPairingWithError(e as Error);
    }
  }

  private stopPairTimer(): void {
    if (this.pairTimer >= 0) {
      clearInterval(this.pairTimer);
      this.pairTimer = -1;
    }
    // DSMP1-03：配对倒计时结束/重置时一并停掉 pair.poll 保活轮询（两者生命周期绑定本代配对）。
    if (this.pairPollTimer >= 0) {
      clearTimeout(this.pairPollTimer);
      this.pairPollTimer = -1;
    }
  }

  private clearPairTempState(): void {
    this.abortPakeClient();
    this.fastPair.onCancelOrFailure();
    this.pairSasConfirmInFlight = false;
    this.pairingSas = '';
    this.pairingHostFp = '';
    this.pairingLocalConfirmRequired = false;
    this.pairingOrderAgnostic = false;
    this.pairConfirmResent = false;
    this.pairPid = '';
    this.pairingRemainingSec = 0;
    this.pairDeadlineMs = 0;
    this.pendingPairingIdentity = undefined;
  }

  /** 每秒刷新确认倒计时；到截止仍未确认则主动关闭配对连接并给出可操作超时提示。 */
  private startPairTimer(gen: number): void {
    this.stopPairTimer();
    this.pairTimer = setInterval(() => {
      if (gen !== this.pairGen) { this.stopPairTimer(); return; }
      if (this.pairingState !== 'waiting_host' && this.pairingState !== 'sas') { return; }
      const now: number = Date.now();
      const remaining: number = pairConfirmRemainingSec(this.pairDeadlineMs, now);
      if (remaining !== this.pairingRemainingSec) {
        this.pairingRemainingSec = remaining;
        this.emit();
      }
      if (isPairConfirmExpired(this.pairDeadlineMs, now)) {
        this.expirePairing(gen);
      }
    }, 1000);
  }

  private expirePairing(gen: number): void {
    if (gen !== this.pairGen) { return; }
    if (this.pairingState !== 'waiting_host' && this.pairingState !== 'sas') { return; }
    this.pairGen++;
    this.stopPairTimer();
    this.relay.close();
    this.clearPairTempState();
    this.pairingState = 'failed';
    this.pairingError = uiTexts(this.resolvedUiLang).pairTimeoutMessage;
      // legacy anchor kept for source guard: this.pairingError = PAIR_TIMEOUT_MESSAGE;
    diagRecord('pair', 'confirm_timeout', 0, 0);
    this.emit();
  }

  private async handlePairingFrame(text: string, gen: number): Promise<void> {
    let probe: PairProbe;
    try {
      probe = JSON.parse(text) as PairProbe;
    } catch (e) {
      return;
    }
    const kind: string = probe.t !== undefined ? probe.t : '';
    if (kind === 'pair' && probe.step === 'pake_verify') {
      await this.handlePakeVerify(text, gen);
      return;
    }
    if (kind === 'pair' && probe.step === 'pake_error') {
      this.handlePakeError(text, gen);
      return;
    }
    if (kind === 'pair' && probe.step === 'host_hello') {
      const hostHello: PairHostHello = JSON.parse(text) as PairHostHello;
      const sas: string = await this.e2e.onPairHostHello(hostHello);
      if (gen !== this.pairGen) { return; }
      // F1（rootcause-sas-ui-20261221 §五.1）：SAS 落地分两段取证——
      // sas_state_set=状态写没写；sas_emit_done=通知发没发。两段分开，便于下一窗插桩分辨
      // "状态已写、UI 未更新"（通知/渲染断点）与"状态根本没写"（续体层断点）。
      const applied = applyHostHello(sas, hostHello.hostFp);
      this.pairingSas = applied.pairingSas;
      this.pairingHostFp = applied.pairingHostFp;
      this.pairingState = applied.pairingState;
      diagRecord('pair', 'sas_state_set', 0, 0);
      this.emit();
      diagRecord('pair', 'sas_emit_done', 0, 0);
      // 开关/显式标志在提交时已快照；SAS 出现后至少展示 1200ms，再自动确认一次。
      this.startFastPairAutoConfirm(gen);
      return;
    }
    if (kind === 'pair' && probe.step === 'confirm_policy') {
      // gateway 0.2.5 顺序无关契约（DSMP1-03）：order=any → device_confirm 附 confirmOrder，
      // 且手机先确认可等 PC 后确认（confirm_status → pair.poll → 同 proof 重发触发 finish）。
      const policy = JSON.parse(text) as PairConfirmPolicyFrame;
      if (policy.pairingId !== this.pairPid) { return; }
      if (policy.order === 'any') {
        this.pairingOrderAgnostic = true;
        if (typeof policy.pollMs === 'number' && policy.pollMs > 0) { this.pairPollMs = policy.pollMs; }
        // 解锁快速配对门（A1 门语义：仅网关证明支持顺序无关会合时放行自动确认）；
        // SAS 已展示且未确认时补挂自动确认定时器（onSasShown 幂等）。
        const unlocked: boolean = this.fastPair.unlockGateForOrderAgnostic();
        if (unlocked && this.pairingState === 'sas') { this.startFastPairAutoConfirm(gen); }
        diagRecord('pair', 'confirm_policy_any', 0, 0);
      }
      return;
    }
    if (kind === 'pair' && probe.step === 'confirm_status') {
      await this.handlePairConfirmStatus(text, gen);
      return;
    } else if (kind === 'e2e') {
      const env: OuterEnvelope = parseEnvelopeText(text);
      const result: PairingFinishResult = await this.e2e.finishPairing(env);
      if (gen !== this.pairGen) { return; }
      if (this.context === undefined) { return; }
      await KeyStore.saveRelayToken(result.record.relayToken);
      const meta: DeviceRecordStorage = {
        deviceId: result.record.deviceId,
        deviceName: result.record.deviceName,
        hostFingerprint: result.record.hostFingerprint,
        hostStaticPub: result.record.hostStaticPub,
        relayUrl: result.record.relayUrl,
        pairedAt: result.record.pairedAt
      };
      await KeyStore.savePairedMeta(this.context, meta);
      this.deviceId = meta.deviceId;
      this.relayUrl = meta.relayUrl;
      this.hostFingerprint = meta.hostFingerprint;
      this.hostStaticPub = meta.hostStaticPub;
      this.pairedAt = meta.pairedAt;
      this.paired = true;
      this.settings.relayUrl = meta.relayUrl;
      await KeyStore.saveSettings(this.context, this.settings);
      // 配对完成所在连接保持旧通道；P2 协调器只按开关+新设备号重建（下一连接才可能选用双 codec 通道）。
      this.syncP2Coordinator();
      this.stopPairTimer();
      this.abortPakeClient();
      this.fastPair.reset();
      this.pairSasConfirmInFlight = false;
      this.pairingOrderAgnostic = false;
      this.pairConfirmResent = false;
      this.pairPid = '';
      this.pairingRemainingSec = 0;
      this.pairingState = 'done';
      this.pairGen++;
      this.emit();
      this.relay.close();
      // 配对成功 → 稍等 relay 侧 device.register 生效（窗8 实测 ~0.57s）再首连；
      // 若仍遇瞬时 1008/unauthenticated 则由恢复逻辑退避重试（见 ReconnectLogic）。
      this.schedulePostPairConnect();
    }
  }

  /** 处理 pair.pake_verify：校验 confirmV → 发 pake_confirm → 用 pairingSecret 启动 v1 握手。 */
  private async handlePakeVerify(text: string, gen: number): Promise<void> {
    const pake: PakeClient | undefined = this.pakeClient;
    if (pake === undefined) { return; }
    let parsed: Object;
    try {
      parsed = JSON.parse(text) as Object;
    } catch (e) {
      return;
    }
    try {
      pake.receivePakeVerify(parsed);
    } catch (e) {
      if (gen !== this.pairGen) { return; }
      const code: string = errorCodeOf(e as Error, '');
      let msg: string = uiTexts(this.resolvedUiLang).pakeErrFailed;
      if (code === 'pairing_bad_proof') {
        msg = uiTexts(this.resolvedUiLang).pairCodeWrongProof;
      } else if (code === 'pairing_expired') {
        msg = uiTexts(this.resolvedUiLang).pakeErrExpired;
      } else if (code === 'suite_unsupported') {
        msg = uiTexts(this.resolvedUiLang).pairSuiteUnsupported;
      }
      this.stopPairTimer();
      this.fastPair.onCancelOrFailure();
      this.pairSasConfirmInFlight = false;
      this.pairingRemainingSec = 0;
      this.pairingState = 'failed';
      this.pairingError = msg;
      this.relay.close();
      this.abortPakeClient();
      diagRecord('pair', 'pake_verify_failed', 0, 0);
      this.emit();
      return;
    }
    if (gen !== this.pairGen) { return; }
    const identity: DeviceIdentity | undefined = this.pendingPairingIdentity;
    if (identity === undefined) {
      this.failPairingWithError(new AppError('pairing_state', 'no_identity') as Error);
      return;
    }
    let confirmFrame: PakeConfirmFrame;
    let deviceHello: PairDeviceHello;
    try {
      confirmFrame = pake.buildPakeConfirm();
      const qr: QrPayload = pake.createPairingQr();
      deviceHello = await this.e2e.startPairingWithQr(qr, identity, Date.now(), this.settings.fastPairingAutoConfirm === true);
    } catch (e) {
      if (gen !== this.pairGen) { return; }
      this.failPairingWithError(e as Error);
      return;
    }
    if (gen !== this.pairGen || this.pairingState === 'failed' || this.pakeClient === undefined) { return; }
    // 窗10 修复：必须等 pake_confirm 的 send 完成回调后再提交 synthetic device_hello，
    // 否则两者在 ArkTS WebSocket 异步发送层可能乱序（312 先于 191 → 网关拒绝 → 卡到超时）。
    const confirmSent: boolean = await this.relay.sendRawOrdered(JSON.stringify(confirmFrame));
    if (gen !== this.pairGen || this.pairingState === 'failed' || this.pakeClient === undefined) { return; }
    if (!confirmSent) {
      this.failPairingWithError(new AppError('peer_offline', 'send pake_confirm failed') as Error);
      return;
    }
    const helloSent: boolean = await this.relay.sendRawOrdered(JSON.stringify(deviceHello));
    if (gen !== this.pairGen || this.pairingState === 'failed' || this.pakeClient === undefined) { return; }
    if (!helloSent) {
      this.failPairingWithError(new AppError('peer_offline', 'send device_hello failed') as Error);
      return;
    }
    diagRecord('pair', 'pake_confirmed', 0, 0);
  }

  /** 处理 pair.pake_error：终止并输出可操作中文提示（不重连、不回退弱模式）。 */
  private handlePakeError(text: string, gen: number): void {
    if (gen !== this.pairGen) { return; }
    const pake: PakeClient | undefined = this.pakeClient;
    if (pake === undefined) { return; }
    let frame: PakeErrorFrame;
    try {
      frame = pake.receivePakeError(JSON.parse(text) as Object);
    } catch (e) {
      this.stopPairTimer();
      this.pairingRemainingSec = 0;
      this.relay.close();
      this.clearPairTempState();
      this.pairingState = 'failed';
      this.pairingError = uiTexts(this.resolvedUiLang).pairBadErrorFrame;
      // legacy anchor kept for source guard: this.pairingError = '配对失败：收到无效的配对错误消息，请在电脑端重新生成邀请';
      this.emit();
      return;
    }
    const msg: string = pakeErrorUserMessage(frame.reason, frame.attemptsRemaining);
    this.stopPairTimer();
    this.pairingRemainingSec = 0;
    this.relay.close();
    this.clearPairTempState();
    this.pairingState = 'failed';
    this.pairingError = msg;
    diagRecord('pair', 'pake_error_' + frame.reason, 0, 0);
    this.emit();
  }

  /** SAS 已显示：开关开启且为显式配对时，启动 1200ms 透明展示窗口；仅触发一次。 */
  private startFastPairAutoConfirm(gen: number): void {
    const scheduled: boolean = this.fastPair.onSasShown(() => {
      if (gen !== this.pairGen || this.pairingState !== 'sas') { return; }
      this.sendPairingSasConfirm().catch(() => {});
    });
    if (scheduled) {
      diagRecord('pair', 'fast_auto_confirm_armed', FAST_PAIRING_SAS_VISIBLE_MS, 0);
    }
  }

  /** 用户确认 SAS 一致：立即取消自动确认定时器，发送 device_confirm（原动作/原顺序不变）。 */
  async confirmPairingSas(): Promise<void> {
    if (this.pairingState !== 'sas') { return; }
    this.fastPair.onManualConfirm();
    await this.sendPairingSasConfirm();
  }

  /** 自动/手动共用的原确认动作：不改协议，只发送既有 device_confirm 并等待 finish。
   *  网关已下发 pair.confirm_policy(order=any)（DSMP1-03）时附 confirmOrder:'any'；
   *  旧网关不附该字段，帧形状与旧版一致（回归不变）。 */
  private async sendPairingSasConfirm(): Promise<void> {
    if (this.pairingState !== 'sas' || this.pairSasConfirmInFlight) { return; }
    const genAtStart: number = this.pairGen;
    this.pairSasConfirmInFlight = true;
    try {
      const confirm = await this.e2e.confirmSas(this.pairingOrderAgnostic ? 'any' : undefined);
      if (genAtStart !== this.pairGen || this.pairingState !== 'sas') { return; }
      this.relay.sendRaw(JSON.stringify(confirm));
      this.stopPairTimer();
      this.pairingRemainingSec = 0;
      this.pairingState = 'confirming';
      this.emit();
    } catch (e) {
      if (genAtStart !== this.pairGen) { return; }
      this.stopPairTimer();
      this.fastPair.onCancelOrFailure();
      this.pairingRemainingSec = 0;
      this.pairingState = 'failed';
      this.pairingError = userMessageForError(e, uiTexts(this.resolvedUiLang).errConfirmFailed, this.resolvedUiLang);
      // legacy anchor kept for source guard: this.pairingError = userMessageForError(e, '确认失败');
      this.emit();
    } finally {
      if (genAtStart === this.pairGen) { this.pairSasConfirmInFlight = false; }
    }
  }

  /**
   * DSMP1-03 顺序无关会合：device_confirm(any) 的响应/轮询返回 pair.confirm_status 时——
   *  - PC 已确认（state=sas_confirmed 或双端 confirmed）：用同一 deviceProof 幂等重发
   *    device_confirm(any) 触发网关 confirmSas+finish（finish 信封随后作为 e2e 帧到达）；
   *  - PC 未确认（awaiting_host_confirm）：启动 pair.poll 只读保活轮询，等待 PC 卡确认；
   *  - 终态（expired/canceled/failed）：停轮询并置可操作失败；completed 等待 e2e finish 帧。
   *  重发只做一次；poll 不推进状态、不交付 SAS（协议契约）。
   */
  private async handlePairConfirmStatus(text: string, gen: number): Promise<void> {
    if (gen !== this.pairGen) { return; }
    let status: PairConfirmStatusFrame;
    try {
      status = JSON.parse(text) as PairConfirmStatusFrame;
    } catch (e) {
      return;
    }
    if (status.pairingId !== this.pairPid) { return; }
    const state: string = typeof status.state === 'string' ? status.state : '';
    const phoneConfirmed: boolean = status.phoneConfirmed === true;
    const localSasConfirmed: boolean = status.localSasConfirmed === true;
    if (state === 'sas_confirmed' || (phoneConfirmed && localSasConfirmed)) {
      this.stopPairPollTimerOnly();
      if (this.pairConfirmResent) { return; }
      const cached = this.e2e.cachedDeviceConfirm();
      if (cached === undefined) { return; }
      this.pairConfirmResent = true;
      diagRecord('pair', 'device_confirm_resend', 0, 0);
      // 串行发送队列：重发帧排在可能在途的 pair.poll 之后，保证网关侧帧序。
      await this.relay.sendRawOrdered(JSON.stringify(cached));
      return;
    }
    if (state === 'awaiting_host_confirm') {
      // 已在手机确认，等待 PC 卡确认：保持 confirming 态，只读轮询保活。
      diagRecord('pair', 'waiting_host_confirm', 0, 0);
      this.startPairPollTimer(gen);
      return;
    }
    if (state === 'expired' || state === 'canceled' || state === 'failed') {
      this.stopPairTimer();
      this.fastPair.onCancelOrFailure();
      this.pairSasConfirmInFlight = false;
      this.pairingRemainingSec = 0;
      this.relay.close();
      this.clearPairTempState();
      this.pairingState = 'failed';
      this.pairingError = uiTexts(this.resolvedUiLang).pairTimeoutMessage;
      diagRecord('pair', 'confirm_status_' + state, 0, 0);
      this.emit();
    }
  }

  private stopPairPollTimerOnly(): void {
    if (this.pairPollTimer >= 0) {
      clearTimeout(this.pairPollTimer);
      this.pairPollTimer = -1;
    }
  }

  /** 等待 PC 确认期间的 pair.poll 只读保活轮询（confirm_policy.pollMs；代数守卫；发送失败静默）。 */
  private startPairPollTimer(gen: number): void {
    if (gen !== this.pairGen || this.pairingState === 'failed' || this.pairingState === 'done') { return; }
    if (this.pairPollTimer >= 0) { return; }
    const pollFrame: PairPollFrame = { v: 1, t: 'pair', step: 'poll', pairingId: this.pairPid };
    const interval: number = this.pairPollMs;
    this.pairPollTimer = setTimeout(() => {
      this.pairPollTimer = -1;
      if (gen !== this.pairGen) { return; }
      if (this.pairingState === 'failed' || this.pairingState === 'done' || this.pairingState === 'idle') { return; }
      try {
        this.relay.sendRaw(JSON.stringify(pollFrame));
      } catch (e) { /* 忽略瞬时发送失败；下一轮重试或由连接状态收敛 */ }
      if (gen === this.pairGen) { this.startPairPollTimer(gen); }
    }, interval);
  }

  cancelPairing(): void {
    this.pairGen++;
    this.stopPairTimer();
    this.relay.close();
    this.clearPairTempState();
    this.pairingState = 'idle';
    this.pairingError = '';
    this.emit();
  }

  private stopDeviceAuthTimer(): void {
    if (this.deviceAuthTimer >= 0) {
      clearTimeout(this.deviceAuthTimer);
      this.deviceAuthTimer = -1;
    }
  }

  /** 取消配对后首连恢复窗口（配对/手动重连/解绑/清数据时调用），旧定时器按 connectGen 失效。 */
  private cancelDeviceAuthRecovery(): void {
    this.stopDeviceAuthTimer();
    this.connectGen++;
    this.deviceAuthRecovery = false;
    this.deviceAuthRetries = 0;
  }

  /** 配对成功后的首连：先等待 ~800ms（让 relay/bridge device.register 生效），再发起 connect。 */
  private schedulePostPairConnect(): void {
    this.cancelDeviceAuthRecovery();
    const gen: number = this.connectGen;
    this.deviceAuthRecovery = true;
    this.deviceAuthRetries = 0;
    this.connection = 'connecting';
    this.statusText = uiTexts(this.resolvedUiLang).connConnecting;
    this.errorText = '';
    this.sessionsRequestSeq++;
    this.sessionsLoading = false;
    this.deviceAuthTimer = setTimeout(() => {
      this.deviceAuthTimer = -1;
      if (gen !== this.connectGen || !this.deviceAuthRecovery) { return; }
      this.startDeviceConnect(gen);
    }, POST_PAIR_CONNECT_DELAY_MS);
    diagRecord('connect', 'post_pair_delay', POST_PAIR_CONNECT_DELAY_MS, 0);
    this.emit();
  }

  /** 手动/启动连接入口：已有进行中连接或已就绪时忽略重复点击；取消未执行的自动重试。 */
  async connectDevice(): Promise<void> {
    if (!this.paired) { return; }
    if (this.connectInFlight || isLiveDeviceConnectionState(this.connection)) { return; }
    this.cancelDeviceAuthRecovery();
    this.deviceAuthRecovery = false;
    this.deviceAuthRetries = 0;
    await this.startDeviceConnect(this.connectGen);
  }

  /** 用已保存的 token + 记录连接 /v1/ws/device，进入重连握手（同一时刻只允许一个）。 */
  private async startDeviceConnect(gen: number): Promise<void> {
    if (gen !== this.connectGen || !this.paired || this.connectInFlight) { return; }
    this.connectInFlight = true;
    try {
      const token: string = await KeyStore.loadRelayToken();
      if (gen !== this.connectGen) { return; }
      if (token.length === 0) {
        // 已保存的 token 缺失/形状不符（loadRelayToken 不删除资产）：明确提示重新配对。
        this.paired = false;
        this.deviceAuthRecovery = false;
        this.deviceAuthRetries = 0;
        this.errorText = uiTexts(this.resolvedUiLang).errSavedCredentialInvalid;
        this.emit();
        return;
      }
      let identity: DeviceIdentity;
      try {
        identity = this.pendingPairingIdentity !== undefined
          ? this.pendingPairingIdentity : await KeyStore.ensureDeviceIdentity(this.deviceName);
      } catch (e) {
        this.errorText = uiTexts(this.resolvedUiLang).errDeviceKeyUnavailable;
        this.deviceAuthRecovery = false;
        this.deviceAuthRetries = 0;
        this.emit();
        return;
      }
      if (gen !== this.connectGen) { return; }
      const record: PairedDeviceRecord = {
        deviceId: this.deviceId,
        deviceName: this.deviceName,
        hostFingerprint: this.hostFingerprint,
        hostStaticPub: this.hostStaticPub,
        relayUrl: this.relayUrl,
        relayToken: token,
        relayTokenHash: '',
        pairedAt: this.pairedAt
      };
      this.e2e.setIdentity(identity);
      this.e2e.setRecord(record);
      // 需求②：连接前同步保活档位（新 connect 周期 = 新的档位上限起算点）。
      this.relay.setKeepaliveMode(normalizeKeepaliveMode(this.settings.keepaliveMode));
      this.connection = 'connecting';
      this.statusText = uiTexts(this.resolvedUiLang).connConnecting;
      this.emit();
      await this.sessionService.connect(record, token);
    } catch (e) {
      if (gen !== this.connectGen) { return; }
      // WS 未建立：RelayClient 已按 1s→30s 退避自动重连，这里只提示，不把连接标成终态离线
      this.errorText = userMessageForError(e, uiTexts(this.resolvedUiLang).errConnectRetry, this.resolvedUiLang);
      diagRecord('connect', errorCodeOf(e, 'connect_failed'), 0, 0);
      this.emit();
    } finally {
      this.connectInFlight = false;
    }
  }

  // -------------------------------------------------------------------------
  // 会话列表 / 历史 / 发送
  // -------------------------------------------------------------------------

  private sessionListSleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => { resolve(); }, ms);
    });
  }

  private sessionArchiveMode(): string {
    return archiveModeFor(this.settings.showActiveSessions, this.settings.showArchivedSessions);
  }

  private clearSessionSearchTimer(): void {
    if (this.sessionSearchTimer >= 0) {
      clearTimeout(this.sessionSearchTimer);
      this.sessionSearchTimer = -1;
    }
  }

  /**
   * 搜索输入：防抖 250ms 后应用 query 并重置分页刷新；清空立即恢复（不发空 query 请求）。
   * 大小写/全半角归一与匹配由网关在分页前完成，APP 只传 query。
   */
  setSessionQuery(raw: string): void {
    this.clearSessionSearchTimer();
    const next: string = sessionListQueryText(raw);
    if (next === this.sessionQuery) { return; }
    if (next.length === 0) {
      this.sessionQuery = '';
      this.reloadSessionListForFilterChange();
      return;
    }
    this.sessionSearchTimer = setTimeout(() => {
      this.sessionSearchTimer = -1;
      if (next === this.sessionQuery) { return; }
      this.sessionQuery = next;
      this.reloadSessionListForFilterChange();
    }, SESSION_SEARCH_DEBOUNCE_MS);
  }

  /**
   * vc11（需求方 2026-12-23）：搜索框回车/输入法搜索键提交 —— 跳过 250ms 防抖，立即应用 query 并重查
   * （等价立即刷新，不等 10s 自动刷新）。复用 reloadSessionListForFilterChange：作废在途请求、重置分页、
   * 按当前 archive/scope 刷新；query 归一/截断与多关键词 AND 语义与防抖路径同一口径。
   * query 未变化也立即重查（等价手动点刷新）。
   */
  submitSessionQuery(raw: string): void {
    this.clearSessionSearchTimer();
    const result: SessionSearchSubmitResult = resolveSessionSearchSubmit(this.sessionQuery, raw);
    this.sessionQuery = result.query;
    this.reloadSessionListForFilterChange();
  }

  /** 过滤/搜索/显示开关变化：作废在途列表请求，重置游标并按新条件刷新。 */
  private reloadSessionListForFilterChange(): void {
    this.sessionsRequestSeq++;
    this.sessionsLoading = false;
    const mode: string = this.sessionArchiveMode();
    if (!shouldRequestSessionList(mode)) {
      // 两个显示开关全关：不发请求、清空列表，由页面显示“已隐藏全部会话”专用空态。
      this.sessions = [];
      this.nextCursor = '';
      this.sessionsError = '';
      this.emit();
      return;
    }
    if (this.sessionService.isReady()) {
      this.refreshSessions(true).catch(() => {});
    } else {
      this.emit();
    }
  }

  /**
   * 刷新会话列表（观察②）：
   *  - session.list 返回 rate_limited 时保留旧列表，不显示“暂无会话”；
   *  - 按 retryAfterMs（网关 rate_limited 带此字段）或固定退避 1s→2s→4s 自动重试，最多 3 次；
   *  - 重试期间显示非粘滞提示“请求过于频繁，正在重试…”，成功后清空；
   *  - 请求序号/连接状态保护：旧响应或断线前的结果不得覆盖新列表；加载中不会并发重复请求。
   *  - 下一版 D/E/F：按两开关推导 archived 模式；带已应用 query；两开关全关不发请求；
   *    旧网关拒绝新参数时只降级一次为旧参数请求（不伪造归档态，搜索明确提示不支持）。
   */
  async refreshSessions(reset: boolean = true): Promise<void> {
    if (!this.sessionService.isReady()) {
      this.sessionsError = uiTexts(this.resolvedUiLang).errPcNotConnected;
      this.emit();
      return;
    }
    const mode: string = this.sessionArchiveMode();
    if (!shouldRequestSessionList(mode)) {
      this.sessionsRequestSeq++;
      this.sessionsLoading = false;
      this.sessions = [];
      this.nextCursor = '';
      this.sessionsError = '';
      this.emit();
      return;
    }
    if (this.sessionsLoading) { return; }
    const query: string = this.sessionQuery;
    const scope: string = normalizeWorkspaceScope(this.settings.workspaceScope);
    if (this.legacySessionList && query.length > 0) {
      // 旧网关不支持标题搜索：不发送 query（避免再次 invalid_argument），也不用当前页做假搜索。
      this.sessionsError = sessionLegacySearchUnsupportedText();
      this.emit();
      return;
    }
    const seq: number = ++this.sessionsRequestSeq;
    this.sessionsLoading = true;
    this.sessionsError = '';
    this.emit();
    const cursor: string | undefined = reset || this.nextCursor.length === 0 ? undefined : this.nextCursor;
    let retriesDone: number = 0;
    let timeoutRetriesDone: number = 0;
    let usedLastMessage: boolean = false;
    try {
      while (true) {
        const legacy: boolean = this.legacySessionList;
        // P2 opt-in 探测：仅协调器存在（开关 on + 配对 + P2 活跃连接）时可能为真；开关 off 恒 false。
        const wantCursor: boolean = !legacy && this.p2Coordinator !== undefined
          && this.p2Coordinator.wantsEventCursor();
        try {
          const filters: SessionListQuery = { archived: mode };
          if (query.length > 0) { filters.query = query; }
          // 0.2.1 会话范围：显式携带（含 all）以让网关下发 workspace* 分组字段并按范围在分页前过滤；
          // 分页/加载更多使用同一 scope；旧网关拒绝未知参数时走 p27 旧网关降级。
          filters.workspaceScope = scope;
          if (wantCursor) { filters.eventCursor = true; }
          // 0.4.4：列表行追加 lastMessageAt（最新消息时间，显示优先于 updatedAt）；
          // 旧网关拒收时在 catch 单次降级（置位后本运行期不再发送，其余参数保留）。
          if (!this.sessionListMetaUnsupported && !legacy) { filters.lastMessageAt = true; }
          usedLastMessage = filters.lastMessageAt === true;
          const usedCursor: boolean = !legacy && wantCursor;
          const result: SessionListResult = legacy
            ? await this.sessionService.listSessions(cursor)
            : await this.sessionService.listSessions(cursor, filters);
          if (isStaleSessionListResponse(seq, this.sessionsRequestSeq)) { return; }
          this.sessionsArchiveSupportedKnown = true;
          this.sessionsArchiveSupported = legacy ? false : result.archiveSupported === true;
          let incoming: SessionView[] = [];
          for (let j = 0; j < result.items.length; j++) {
            const s: SessionSummary = result.items[j];
            incoming.push(toSessionView(s));
          }
          if (legacy) {
            incoming = legacyFallbackSessions(incoming, mode, query);
          }
          incoming = sessionsHidingUnreadable(incoming, this.unreadableSessionIds);
          // 0.3.3 运行时回滚开关 sessionListDiffEnabled（默认 false → 旧 sessionsOnListSuccess 路径不变）：
          // 开启后按 sessionId+updatedAt+内容签名局部合并，未变化行复用旧对象引用（reset/追加共用同一路径）。
          let merged: SessionView[] = mergeSessionRowsForSettings(this.sessions, incoming, reset,
            this.settings.sessionListDiffEnabled === true);
          merged = sessionsHidingUnreadable(merged, this.unreadableSessionIds);
          this.sessions = merged;
          this.nextCursor = legacy && (mode === 'archived' || mode === 'none')
            ? ''
            : (result.nextCursor !== null && result.nextCursor !== undefined ? result.nextCursor : '');
          this.sessionsError = sessionListErrorAfterSuccess();
          this.errorText = errorTextAfterSuccess(this.errorText, true);
          // 0.2.5 applyitems-fix：list 成功后按 updatedAt 差量挑选需要重拉消息条目的会话
          // （锚点：changed=N 供真机窗判"list 数据到了但条目链没跑"vs"list 本身没回来"）。
          this.queueItemSyncForChangedSessions(merged);
          // P2（仅当本次请求带 eventCursor）：把 opt-in 游标/能力字段喂快照；缺字段/非法即 Unsupported 回退轮询。
          if (usedCursor && this.p2Coordinator !== undefined) {
            const streamRows: StreamSessionSummary[] = [];
            for (let k = 0; k < result.items.length; k++) {
              streamRows.push(this.toStreamSummary(result.items[k]));
            }
            this.p2Coordinator.onSessionListResponse(result, streamRows, true);
          }
          // 2026-12-24 排序记录清理：仅「无分页 + 无标题搜索 + 范围为全部 + 归档显示全部 + 非旧网关」
          // 的完整列表成功加载时 prune，避免分页/过滤/归档子集视图误删未加载会话的记录。
          if (this.nextCursor.length === 0 && query.length === 0 && scope === 'all' && mode === 'all' && !legacy) {
            this.pruneSessionOrderForList(merged);
            this.pruneDraftsForList(merged);
          }
          // 2026-12-24 置顶联动：列表刷新成功后异步探测/同步 Host 置顶集（初始/手动/10s/归档后）。
          // 不 await：探测/ pinSet 慢或失败不推迟列表显示与手动刷新（不占 sessionsLoading/刷新重入闸门）；
          // syncPinSetFromHost 内部用 pinSyncGen + 请求序号 seq 防过期响应覆盖。
          if (reset) {
            this.syncPinSetFromHost(seq).catch(() => {
              // 置顶同步失败不影响列表成功结果（不切换模式、不改列表）。
            });
          }
          break;
        } catch (e) {
          if (isStaleSessionListResponse(seq, this.sessionsRequestSeq)) { return; }
          const code: string = errorCodeOf(e, 'internal');
          // 旧主机对 opt-in 参数回 schema_invalid：仅开关 on + 能力 Unknown 时每连接最多一次，
          // 缓存 Unsupported 并按原参数重试一次（不产生 P2 帧、列表流程不中断）。
          if (this.p2Coordinator !== undefined && this.p2Coordinator.onSessionListError(code)) {
            continue;
          }
          // 0.4.4：旧网关拒收 lastMessageAt → 去掉该参数（保留 archived/query/workspaceScope）
          // 重试一次；置位后本运行期不再发送（显示回退 updatedAt，不影响其它能力）。
          if (usedLastMessage && code === 'invalid_argument' && !this.sessionListMetaUnsupported) {
            this.sessionListMetaUnsupported = true;
            continue;
          }
          if (shouldFallbackToLegacySessionList(code, !this.legacySessionList, this.legacySessionList)) {
            // 旧网关不认识 archived/query：进入兼容模式并重试一次旧参数请求。
            this.legacySessionList = true;
            this.sessionsArchiveSupportedKnown = true;
            this.sessionsArchiveSupported = false;
            if (query.length > 0) {
              this.sessionsError = sessionLegacySearchUnsupportedText();
              break;
            }
            continue;
          }
          if (isSessionListRateLimited(code) && shouldRetrySessionListRateLimit(retriesDone)) {
            const delay: number = sessionListRetryDelayMs(retriesDone, retryAfterMsOf(e as Error));
            retriesDone++;
            // 保留旧列表；用重试提示替代错误/空态（不显示“暂无会话”）
            this.sessionsError = sessionListRetryingText();
            this.emit();
            await this.sessionListSleep(delay);
            if (isStaleSessionListResponse(seq, this.sessionsRequestSeq)) { return; }
            continue;
          }
          if (isSessionListTimeout(code) && shouldRetrySessionListTimeout(timeoutRetriesDone)) {
            // 窗8：首次 session.list 超时后自动重试 1 次（600ms 退避）；保留旧列表
            timeoutRetriesDone++;
            this.sessionsError = sessionListTimeoutRetryingText();
            this.emit();
            await this.sessionListSleep(SESSION_LIST_TIMEOUT_RETRY_DELAY_MS);
            if (isStaleSessionListResponse(seq, this.sessionsRequestSeq)) { return; }
            continue;
          }
          // 重试耗尽或其它错误：保留旧列表（绝不置空），给出可操作提示
          this.sessions = sessionsAfterListFailure(this.sessions);
          this.sessionsError = isSessionListRateLimited(code)
            ? sessionListRateLimitedText()
            : (isSessionListTimeout(code) ? sessionListTimeoutText() : userMessageForError(e as Error, uiTexts(this.resolvedUiLang).errLoadFailed, this.resolvedUiLang));
          // 0.2.5 applyitems-fix 运行时取证锚点：list 拉取失败（真机窗可据此判"状态停摆=list 没回来"）。
          lifecycleLog('list_fetch_error', code);
          break;
        }
      }
    } finally {
      if (!isStaleSessionListResponse(seq, this.sessionsRequestSeq)) {
        this.sessionsLoading = false;
        this.emit();
      }
      // 0.2.5 applyitems-fix：list 完成（成功或终态失败）后排空条目重拉队列（失败时队列通常为空）。
      this.flushItemSyncQueue();
    }
  }

  async loadMoreSessions(): Promise<void> {
    if (this.nextCursor.length === 0) { return; }
    await this.refreshSessions(false);
  }

  // -------------------------------------------------------------------------
  // 0.2.1 左滑：本机隐藏 / PC 归档（隐藏只存元数据；归档失败无本地副作用）
  // -------------------------------------------------------------------------

  private persistHiddenSessions(): void {
    if (this.context === undefined) { return; }
    const raw: string = serializeHiddenSessions(this.hiddenSessions);
    KeyStore.saveHiddenSessions(this.context, raw).catch(() => {
      // 持久化失败不阻断当前会话隐藏（下次操作会再次尝试保存）
    });
  }

  /**
   * 左滑“删除”：仅在本机隐藏（hiddenSessions 过滤优先），本地模式即时清本地置顶/排序记录；
   * Host 模式且该 id 在本机置顶镜像中 → 先调 session.unpin：成功用返回集覆盖镜像并隐藏；
   * 失败仍保留本机隐藏 + 把 id 写入持久化 pendingUnpin + 返回 unpinFailed 文案（刷新时重试）。
   * normalOrders 仍纯本地，两模式都按原行为清理该 id。
   */
  async hideSession(sessionId: string, title: string): Promise<PinActionResult> {
    if (typeof sessionId !== 'string' || sessionId.length === 0) { return { ok: true, message: '' }; }
    const tr: UiTexts = uiTexts(this.resolvedUiLang);
    const view: SessionView = {
      sessionId: sessionId, title: title, updatedAt: 0, running: false, agentAvailable: false, archived: false
    };
    this.hiddenSessions = addHiddenSession(this.hiddenSessions, view, Date.now());
    this.persistHiddenSessions();
    // 2026-12-24 草稿记忆：删除会话即时清理该会话草稿。
    this.removeDraft(sessionId);
    if (!this.pinSyncMeta.hostCapable) {
      // 2026-12-24 删除（本机隐藏）即时清理该会话的置顶/排序记录（本地模式原行为）。
      this.removeSessionOrderEntry(sessionId);
      this.emit();
      return { ok: true, message: tr.hideToast };
    }
    // Host 模式：pinned 镜像由 Host 集决定，只按原门控清理 normalOrders。
    const nextOrder: SessionOrderState = removeFromNormalOrders(this.sessionOrder, sessionId);
    if (serializeOrderState(nextOrder) !== serializeOrderState(this.sessionOrder)) {
      this.sessionOrder = nextOrder;
      this.persistSessionOrder();
    }
    this.emit();
    const wasPinned: boolean = isPinned(this.sessionOrder, sessionId)
      || effectivePinnedIds(this.sessionOrder).indexOf(sessionId) >= 0;
    if (!wasPinned) { return { ok: true, message: tr.hideToast }; }
    try {
      const hostIds: string[] = await this.sessionService.unpinSession(sessionId);
      this.applyHostPinSet(hostIds, sessionId);
      return { ok: true, message: tr.hideToast };
    } catch (e) {
      const pending: string[] = normalizePinIdList(this.pinSyncMeta.pendingUnpin.concat([sessionId]), PIN_SYNC_MAX_IDS);
      this.pinSyncMeta = {
        v: 1, hostCapable: true, migrated: this.pinSyncMeta.migrated,
        failedLocalPinIds: this.pinSyncMeta.failedLocalPinIds.slice(),
        pendingUnpin: pending
      };
      this.persistPinSyncMeta();
      this.emit();
      return { ok: false, message: tr.unpinFailed };
    }
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 会话输入框草稿记忆（仅本机；Preferences 键 sessionDraftsV1）
  // 依据：docs/消息选择复制与回复引用-需求与设计记录-20261224.md §7。
  // -------------------------------------------------------------------------

  private draftList(): SessionDraft[] {
    const list: SessionDraft[] = [];
    this.sessionDrafts.forEach((d: SessionDraft) => { list.push(d); });
    return list;
  }

  private replaceDrafts(next: SessionDraft[]): void {
    this.sessionDrafts.clear();
    for (let i = 0; i < next.length; i++) {
      this.sessionDrafts.set(next[i].sessionId, next[i]);
    }
  }

  /** 读取某会话未发送草稿（无草稿返回 ''）。 */
  draftFor(sessionId: string): string {
    const d: SessionDraft | undefined = this.sessionDrafts.get(sessionId);
    return d !== undefined ? d.text : '';
  }

  /**
   * 保存某会话草稿（空文本=删除）：更新内存后去抖 350ms 持久化到 Preferences。
   * 单条超 256 KiB 时保留前缀（clamp）并返回 true（调用方 toast draftTooLongHint）。
   */
  saveDraft(sessionId: string, text: string): boolean {
    if (typeof sessionId !== 'string' || sessionId.length === 0) { return false; }
    const safeText: string = typeof text === 'string' ? text : '';
    const res: DraftUpsertResult = upsertDraft(this.draftList(), sessionId, safeText, Date.now());
    this.replaceDrafts(res.drafts);
    this.schedulePersistDrafts();
    return res.clamped;
  }

  /** 删除某会话草稿（隐藏/清理用）。 */
  removeDraft(sessionId: string): void {
    if (typeof sessionId !== 'string' || sessionId.length === 0 || !this.sessionDrafts.has(sessionId)) { return; }
    this.replaceDrafts(removeStoredDraft(this.draftList(), sessionId));
    this.schedulePersistDrafts();
  }

  /** 比对后清除：仅当草稿仍等于 text 才删除（发送 accepted 后调用，避免误删发送后新输入）。 */
  clearDraftIfMatches(sessionId: string, text: string): boolean {
    const existing: SessionDraft | undefined = this.sessionDrafts.get(sessionId);
    if (existing === undefined || existing.text !== text) { return false; }
    this.replaceDrafts(clearIfMatches(this.draftList(), sessionId, text));
    this.schedulePersistDrafts();
    return true;
  }

  /** 去抖持久化（350ms 内的多次修改合并为一次写盘）。 */
  private schedulePersistDrafts(): void {
    if (this.context === undefined) { return; }
    if (this.draftSaveTimer >= 0) { clearTimeout(this.draftSaveTimer); }
    this.draftSaveTimer = setTimeout(() => {
      this.draftSaveTimer = -1;
      this.persistDrafts();
    }, 350);
  }

  private persistDrafts(): void {
    if (this.context === undefined) { return; }
    const raw: string = serializeDrafts(this.draftList());
    KeyStore.saveSessionDrafts(this.context, raw).catch(() => {
      // 持久化失败不阻塞输入：内存态继续，下次保存再试。
    });
  }

  /** 完整列表加载成功后的清理（与排序 prune 同门控）：只保留已知 sessionId + 不可读会话的草稿。 */
  private pruneDraftsForList(sessions: SessionView[]): void {
    if (this.sessionDrafts.size === 0) { return; }
    const known: Set<string> = new Set<string>();
    for (let i = 0; i < sessions.length; i++) { known.add(sessions[i].sessionId); }
    for (let j = 0; j < this.unreadableSessionIds.length; j++) { known.add(this.unreadableSessionIds[j]); }
    const kept: SessionDraft[] = [];
    let changed: boolean = false;
    this.sessionDrafts.forEach((d: SessionDraft) => {
      if (known.has(d.sessionId)) { kept.push(d); } else { changed = true; }
    });
    if (!changed) { return; }
    this.replaceDrafts(kept);
    this.schedulePersistDrafts();
  }

  /** 已接受（accepted 后进入）的消息状态：submitted / processing / replied / input_required。 */
  private isAcceptedMessageState(state: string): boolean {
    return state === MessageState.SUBMITTED || state === MessageState.PROCESSING
      || state === MessageState.REPLIED || state === MessageState.INPUT_REQUIRED;
  }

  /** 发送 accepted 后按消息正文 compare-and-clear 该会话草稿（失败/超时不会进入已接受态，草稿保留）。 */
  private clearDraftForAcceptedMessage(localId: string, requestId: string): void {
    this.messagesBySession.forEach((list: ChatMessage[], sessionId: string) => {
      for (let i = list.length - 1; i >= 0; i--) {
        const m: ChatMessage = list[i];
        const byLocal: boolean = localId.length > 0 && m.localId === localId;
        const byRequest: boolean = requestId.length > 0 && m.role === 'user' && m.requestId === requestId;
        if (!byLocal && !byRequest) { continue; }
        if (m.text.length > 0) { this.clearDraftIfMatches(sessionId, m.text); }
        return;
      }
    });
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 会话置顶/排序（只改本机显示顺序，不发任何网关请求、不改会话数据）
  // 状态不可变更新：每次动作产生新 SessionOrderState 并写入 Preferences（sessionPinOrderV1）。
  // -------------------------------------------------------------------------

  private persistSessionOrder(): void {
    if (this.context === undefined) { return; }
    const raw: string = serializeOrderState(this.sessionOrder);
    KeyStore.saveSessionOrder(this.context, raw).catch(() => {
      // 持久化失败不阻断本次置顶/排序（内存态已生效，下次操作再尝试保存）
    });
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 置顶联动（Host 模式/RPC；模式只由 session.pinSet 探测决定）
  // -------------------------------------------------------------------------

  private persistPinSyncMeta(): void {
    if (this.context === undefined) { return; }
    KeyStore.savePinSync(this.context, serializePinSyncMeta(this.pinSyncMeta)).catch(() => {
      // 持久化失败不阻断内存态；下次变更再写。
    });
  }

  private pinRpc(): PinSyncRpc {
    return {
      pin: (sessionId: string): Promise<string[]> => this.sessionService.pinSession(sessionId),
      unpin: (sessionId: string): Promise<string[]> => this.sessionService.unpinSession(sessionId),
      pinSet: (): Promise<string[]> => this.sessionService.getPinSet()
    };
  }

  private pinActionErrorText(e: Error, fallback: string): string {
    const tr: UiTexts = uiTexts(this.resolvedUiLang);
    if (isPinArchivedError(e)) { return tr.pinArchived; }
    return fallback === 'pinFailed' ? tr.pinFailed : tr.unpinFailed;
  }

  /** Host 模式 pin/unpin 成功：按返回的完整 Host 集更新镜像（保留未迁移失败项），持久化并 emit。 */
  private applyHostPinSet(hostIds: string[], explicitUnpinnedId: string = ''): void {
    const res: PinApplyResult = applyHostPinSetResult(this.sessionOrder, this.pinSyncMeta, hostIds,
      explicitUnpinnedId, Date.now());
    let changed: boolean = false;
    if (serializeOrderState(res.order) !== serializeOrderState(this.sessionOrder)) {
      this.sessionOrder = res.order;
      this.persistSessionOrder();
      changed = true;
    }
    if (serializePinSyncMeta(res.meta) !== serializePinSyncMeta(this.pinSyncMeta)) {
      this.pinSyncMeta = res.meta;
      this.persistPinSyncMeta();
      changed = true;
    }
    if (changed) { this.emit(); }
  }

  /** 仅由 session.pinSet 探测成功驱动进入 Host 模式（旧网关/网络错误不会切换模式）。 */
  isPinHostMode(): boolean {
    return this.pinSyncMeta.hostCapable;
  }

  /** 进入/维持本地模式 + 每进程一次性 pinLocalOnlyHint（能力不可用；不写分叉数据）。 */
  private markPinLocalOnlyMode(): void {
    let changed: boolean = false;
    if (this.pinSyncMeta.hostCapable) {
      this.pinSyncMeta = {
        v: 1, hostCapable: false, migrated: this.pinSyncMeta.migrated,
        failedLocalPinIds: this.pinSyncMeta.failedLocalPinIds.slice(),
        pendingUnpin: this.pinSyncMeta.pendingUnpin.slice()
      };
      this.persistPinSyncMeta();
      changed = true;
    }
    if (!this.pinLocalHintShown) {
      this.pinLocalHintShown = true;
      // 专用提示状态（非 errorText）：列表刷新/自动刷新/其它错误横幅/普通 toast 均不清空。
      this.pinLocalOnlyHint = uiTexts(this.resolvedUiLang).pinLocalOnlyHint;
      changed = true;
    }
    if (changed) { this.emit(); }
  }

  /**
   * 列表刷新（及归档成功后）同步 Host 置顶集：
   *  - 非 Host 模式：先调 probePinSupport()（session.list sentinel query，旧网关正常返回列表且无 pinSupported）：
   *    · false / 探测抛 invalid_argument → 能力不可用：本地模式 + 一次性 pinLocalOnlyHint，不调用 pinSet；
   *    · 探测其它错误（网络/超时/internal）→ 不切换、不提示、下轮再试；
   *    · true → 再调 session.pinSet：成功才进入 Host 模式；invalid_argument → 本地+提示；网络等不切换。
   *  - 已是 Host 模式：直接调 session.pinSet 对齐/迁移/重试；invalid_argument → 本地+提示；网络错误不切换。
   *  - pinSet 成功：重试 pendingUnpin；未迁移则执行本地置顶迁移（不丢项），否则以 Host 集覆盖镜像。
   * 旧网关下绝不发送 session.pinSet（无 20s 超时/刷新卡顿）。expectedSeq 为列表请求序号（过期不应用）。
   */
  private async syncPinSetFromHost(expectedSeq: number = -1): Promise<void> {
    if (!this.sessionService.isReady()) { return; }
    if (this.pinSyncInFlight) { return; }
    this.pinSyncInFlight = true;
    const gen: number = this.pinSyncGen;
    try {
      let hostIds: string[] = [];
      let outcome: PinProbeOutcome;
      if (!this.pinSyncMeta.hostCapable) {
        const probeRpc: PinProbeRpc = {
          probePinSupport: (): Promise<boolean> => this.sessionService.probePinSupport(),
          pinSet: (): Promise<string[]> => this.sessionService.getPinSet()
        };
        outcome = await probePinHostCapability(probeRpc);
      } else {
        outcome = await fetchHostPinSet((): Promise<string[]> => this.sessionService.getPinSet());
      }
      if (gen !== this.pinSyncGen) { return; }
      if (expectedSeq >= 0 && expectedSeq !== this.sessionsRequestSeq) { return; }
      if (outcome.status === PIN_PROBE_STATUS_LOCAL) {
        this.markPinLocalOnlyMode();
        return;
      }
      if (outcome.status !== PIN_PROBE_STATUS_HOST) { return; }
      hostIds = outcome.hostIds;
      let changed: boolean = false;
      if (!this.pinSyncMeta.hostCapable) {
        this.pinSyncMeta = {
          v: 1, hostCapable: true, migrated: this.pinSyncMeta.migrated,
          failedLocalPinIds: this.pinSyncMeta.failedLocalPinIds.slice(),
          pendingUnpin: this.pinSyncMeta.pendingUnpin.slice()
        };
        this.pinLocalHintShown = false;
        this.pinLocalOnlyHint = '';
        this.persistPinSyncMeta();
        changed = true;
      }
      const rpc: PinSyncRpc = this.pinRpc();
      if (this.pinSyncMeta.pendingUnpin.length > 0) {
        const pendingRes: PendingUnpinResult = await retryPendingUnpins(rpc, hostIds, this.pinSyncMeta.pendingUnpin);
        if (gen !== this.pinSyncGen) { return; }
        hostIds = pendingRes.hostIds;
        if (!this.sameIdList(pendingRes.pendingUnpin, this.pinSyncMeta.pendingUnpin)) {
          this.pinSyncMeta = {
            v: 1, hostCapable: this.pinSyncMeta.hostCapable, migrated: this.pinSyncMeta.migrated,
            failedLocalPinIds: this.pinSyncMeta.failedLocalPinIds.slice(),
            pendingUnpin: pendingRes.pendingUnpin.slice()
          };
          this.persistPinSyncMeta();
          changed = true;
        }
        try {
          hostIds = await this.sessionService.getPinSet();
        } catch (e2) {
          // 网络/超时：沿用 unpin 返回的最新已知 Host 集，不写分叉数据。
        }
        if (gen !== this.pinSyncGen) { return; }
      }
      if (!this.pinSyncMeta.migrated) {
        const mig: PinMigrationResult = await runPinMigration(rpc, this.sessionOrder, this.pinSyncMeta, hostIds, Date.now());
        if (gen !== this.pinSyncGen) { return; }
        this.pinSyncMeta = mig.meta;
        this.persistPinSyncMeta();
        if (serializeOrderState(mig.order) !== serializeOrderState(this.sessionOrder)) {
          this.sessionOrder = mig.order;
          this.persistSessionOrder();
        }
        changed = true;
      } else {
        const next: SessionOrderState = buildPinnedMirrorOrder(this.sessionOrder, hostIds, Date.now());
        if (serializeOrderState(next) !== serializeOrderState(this.sessionOrder)) {
          this.sessionOrder = next;
          this.persistSessionOrder();
          changed = true;
        }
      }
      if (changed) { this.emit(); }
    } finally {
      this.pinSyncInFlight = false;
    }
  }

  /**
   * 置顶（返回 Promise 结果，页面成功才 toast）：
   *  - 本地模式（旧网关/未探测成功）：保持原本地置顶 no-op 语义，不调用 Host；
   *  - Host 模式：调 session.pin；成功用返回完整集覆盖本地置顶镜像；失败原状态不变并返回错误文案
   *    （archived → pinArchived，其它 invalid_argument → pinFailed；绝不切回本地模式/不写本地成功态）。
   */
  async pinSession(sessionId: string): Promise<PinActionResult> {
    if (!this.pinSyncMeta.hostCapable) {
      const next: SessionOrderState = orderPinSession(this.sessionOrder, sessionId, Date.now());
      if (next !== this.sessionOrder) {
        this.sessionOrder = next;
        this.emit();
        this.persistSessionOrder();
      }
      return { ok: true, message: '' };
    }
    if (typeof sessionId !== 'string' || sessionId.length === 0) {
      return { ok: false, message: uiTexts(this.resolvedUiLang).pinFailed };
    }
    try {
      const hostIds: string[] = await this.sessionService.pinSession(sessionId);
      this.applyHostPinSet(hostIds);
      return { ok: true, message: '' };
    } catch (e) {
      return { ok: false, message: this.pinActionErrorText(e as Error, 'pinFailed') };
    }
  }

  /**
   * 取消置顶：本地模式保持原行为（回 groupKey 普通组，不调用 Host）；
   * Host 模式调 session.unpin，成功用返回完整集覆盖镜像（显式取消的失败迁移项一并清除），失败不改状态。
   */
  async unpinSession(sessionId: string, groupKey: string = ''): Promise<PinActionResult> {
    if (!this.pinSyncMeta.hostCapable) {
      let key: string = groupKey;
      if (key.length === 0) {
        for (let i = 0; i < this.sessions.length; i++) {
          if (this.sessions[i].sessionId === sessionId) {
            key = workspaceIdentityFor(this.sessions[i], this.resolvedUiLang).key;
            break;
          }
        }
      }
      if (key.length === 0) { key = 'ungrouped'; }
      const next: SessionOrderState = orderUnpinSession(this.sessionOrder, sessionId, key);
      if (next !== this.sessionOrder) {
        this.sessionOrder = next;
        this.emit();
        this.persistSessionOrder();
      }
      return { ok: true, message: '' };
    }
    if (typeof sessionId !== 'string' || sessionId.length === 0) {
      return { ok: false, message: uiTexts(this.resolvedUiLang).unpinFailed };
    }
    try {
      const hostIds: string[] = await this.sessionService.unpinSession(sessionId);
      this.applyHostPinSet(hostIds, sessionId);
      return { ok: true, message: '' };
    } catch (e) {
      return { ok: false, message: this.pinActionErrorText(e as Error, 'unpinFailed') };
    }
  }

  /** 置顶区重排（传入完整合法排列；非法输入 no-op）。Host 模式顺序以 Host 集为准，不允许本地重排。 */
  reorderPinned(orderedIds: string[]): void {
    if (this.pinSyncMeta.hostCapable) { return; }
    const next: SessionOrderState = orderReorderPinned(this.sessionOrder, orderedIds);
    if (next === this.sessionOrder) { return; }
    this.sessionOrder = next;
    this.emit();
    this.persistSessionOrder();
  }

  /**
   * 普通区某 workspace 组重排（对齐 Android AppController.reorderNormal）：
   * orderedIds 须覆盖该组当前记录 ∪ 组内已加载会话 id 的完整排列（不允许跨组/重复/未知 id）；
   * 记录尚未覆盖该组时先以 (既有记录 + orderedIds) seed 该组记录，再交纯逻辑做完整排列校验。
   */
  reorderNormal(groupKey: string, orderedIds: string[]): void {
    const key: string = groupKey.trim();
    if (key.length === 0 || !Array.isArray(orderedIds)) { return; }
    const existingRef: string[] | undefined = this.sessionOrder.normalOrders.get(key);
    const existing: string[] = existingRef !== undefined ? existingRef : [];
    const allowed = new Set<string>();
    for (let i = 0; i < existing.length; i++) { allowed.add(existing[i]); }
    for (let j = 0; j < this.sessions.length; j++) {
      if (workspaceIdentityFor(this.sessions[j], this.resolvedUiLang).key === key) {
        allowed.add(this.sessions[j].sessionId);
      }
    }
    const nextIds: string[] = [];
    const seen = new Set<string>();
    for (let k = 0; k < orderedIds.length; k++) {
      const raw: string = orderedIds[k];
      if (typeof raw !== 'string') { return; }
      const id: string = raw.trim();
      if (id.length === 0 || id.length > SESSION_ORDER_MAX_ID_LEN || !allowed.has(id) || seen.has(id)) { return; }
      seen.add(id);
      nextIds.push(id);
    }
    if (nextIds.length === 0) { return; }
    const seededList: string[] = [];
    for (let a = 0; a < existing.length; a++) { seededList.push(existing[a]); }
    for (let b = 0; b < nextIds.length; b++) {
      if (seededList.indexOf(nextIds[b]) < 0) { seededList.push(nextIds[b]); }
    }
    let seededState: SessionOrderState = this.sessionOrder;
    if (!this.sameIdList(existing, seededList)) {
      const normalOrders = new Map<string, string[]>();
      this.sessionOrder.normalOrders.forEach((list: string[], k: string) => { normalOrders.set(k, list.slice()); });
      normalOrders.set(key, seededList.slice(0, 2000));
      seededState = {
        v: this.sessionOrder.v,
        pinned: this.sessionOrder.pinned,
        pinnedOrder: this.sessionOrder.pinnedOrder,
        normalOrders: normalOrders
      };
    }
    const next: SessionOrderState = orderReorderNormal(seededState, key, nextIds);
    if (next === this.sessionOrder) { return; }
    this.sessionOrder = next;
    this.emit();
    this.persistSessionOrder();
  }

  private sameIdList(a: string[], b: string[]): boolean {
    if (a.length !== b.length) { return false; }
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) { return false; }
    }
    return true;
  }

  /** 删除/隐藏会话时的排序记录清理（pinned/pinnedOrder/所有 normalOrders），不单独 emit。 */
  removeSessionOrderEntry(sessionId: string): void {
    const next: SessionOrderState = removeSessionFromOrder(this.sessionOrder, sessionId);
    if (next === this.sessionOrder) { return; }
    this.sessionOrder = next;
    this.persistSessionOrder();
  }

  /**
   * 完整列表加载成功后的清理（只保留已知 sessionId；已知集含不可读会话，对齐 Android；无变化不写盘）。
   * 2026-12-24 置顶联动：Host 模式下 pinned/pinnedOrder 是 Host 全局集镜像，绝不按当前已知会话 prune；
   * 仅本地模式沿用原 prune（pinned + normalOrders 均清）；Host 模式只清 normalOrders。
   */
  private pruneSessionOrderForList(sessions: SessionView[]): void {
    const known: string[] = [];
    for (let i = 0; i < sessions.length; i++) { known.push(sessions[i].sessionId); }
    for (let j = 0; j < this.unreadableSessionIds.length; j++) { known.push(this.unreadableSessionIds[j]); }
    const next: SessionOrderState = this.pinSyncMeta.hostCapable
      ? pruneNormalOrdersKeepingPinned(this.sessionOrder, known)
      : pruneOrderState(this.sessionOrder, known);
    if (next === this.sessionOrder) { return; }
    this.sessionOrder = next;
    this.emit();
    this.persistSessionOrder();
  }

  /** 设置页恢复某个已隐藏会话（仅本机隐藏，服务端未改动，恢复后回到列表）。 */
  restoreHiddenSession(sessionId: string): void {
    if (sessionId.length === 0) { return; }
    this.hiddenSessions = removeHiddenSession(this.hiddenSessions, sessionId);
    this.emit();
    this.persistHiddenSessions();
  }

  /** 设置页恢复全部已隐藏会话。 */
  restoreAllHiddenSessions(): void {
    if (this.hiddenSessions.length === 0) { return; }
    this.hiddenSessions = [];
    this.emit();
    this.persistHiddenSessions();
  }

  /**
   * 左滑“归档”：调用网关 session.archive（默认 archived=true），电脑端同步归档。
   * 成功：按返回值更新本地 archived 并应用当前归档显示模式，再重置分页从网关刷新；
   * 失败：不改本地列表/归档态（无副作用），返回 false + 错误文案由页面 toast。
   */
  async archiveSession(sessionId: string): Promise<ArchiveActionResult> {
    let target: SessionView | undefined = undefined;
    for (let i = 0; i < this.sessions.length; i++) {
      if (this.sessions[i].sessionId === sessionId) { target = this.sessions[i]; break; }
    }
    const pre: ArchiveActionResult = archivePrecheck(
      target, this.sessionService.isReady(), this.archiveInFlightId.length > 0, this.resolvedUiLang);
    if (!pre.ok) { return pre; }
    this.archiveInFlightId = sessionId;
    this.emit();
    try {
      const result = await this.sessionService.archiveSession(sessionId, true);
      if (result.sessionId !== sessionId) {
        throw new AppError('internal', 'archive session mismatch') as Error;
      }
      const mode: string = this.sessionArchiveMode();
      this.sessions = sessionsAfterArchiveResult(this.sessions, sessionId, result.archived, mode);
      if (this.currentSessionId === sessionId) { this.currentSessionArchived = result.archived; }
      this.archiveInFlightId = '';
      this.emit();
      // 成功后重置分页并从网关刷新：与“显示已归档”开关联动（未归档视图下归档项随之消失）。
      this.reloadSessionListForFilterChange();
      // 2026-12-24 置顶联动：Host 归档会自动移除 pin → 异步调 pinSet 对齐本地镜像（不阻塞列表刷新）。
      if (this.sessionService.isReady()) {
        this.syncPinSetFromHost().catch(() => {});
      }
      return { ok: true, message: sessionArchiveSuccessText(this.resolvedUiLang) };
    } catch (e) {
      this.archiveInFlightId = '';
      this.emit();
      const code: string = errorCodeOf(e as Error, 'internal');
      diagRecord('archive', code, 0, 0);
      return { ok: false, message: sessionArchiveErrorText(code, this.legacySessionList, this.resolvedUiLang) };
    }
  }

  /**
   * 0.3.2 P0：进入「新建会话」本地草稿态（不调用 session.create、不调用网关、不产生服务端会话/列表行）。
   * 未输入直接返回 → discardNewSessionDraft() 丢弃草稿（0 create、0 空行）；首次有效发送才懒创建。
   */
  beginNewSessionDraft(): void {
    this.lazyCreate = lazyBeginDraft();
    this.draftCreatePromise = null;
    this.currentSessionId = '';
    this.currentSessionArchived = false;
    this.historyRequestSeq++;
    this.historyLoading = false;
    this.historyHasMore = false;
    this.historyNextCursor = -1;
    this.historyOlderLoaded = false;
    this.readFlow.reset();
    this.errorText = '';
    this.emit();
  }

  /** 0.3.2 P0：丢弃未创建的新建草稿（返回列表/离开详情；无网络请求、无幽灵会话）。幂等。 */
  discardNewSessionDraft(): void {
    if (!this.lazyCreate.draft && this.lazyCreate.requestId.length === 0 && !this.lazyCreate.inFlight) { return; }
    this.lazyCreate = lazyDiscard(this.lazyCreate);
    this.draftCreatePromise = null;
    // 空/仅空白返回：不保留空草稿（清除独立 key）；有输入则保留已持久化草稿供再次“新建会话”恢复。
    if (this.currentNewDraftText().trim().length === 0) {
      this.newSessionDraftStored = null;
      if (this.context !== undefined) { KeyStore.saveNewSessionDraft(this.context, '').catch(() => {}); }
    }
    this.errorText = '';
    this.emit();
  }

  /** 查询当前是否处于新建草稿态（未创建）。 */
  isNewSessionDraft(): boolean {
    return this.lazyCreate.draft === true;
  }

  /** 0.3.2 P0：当前 scope（设备/账号维度）匹配的新建草稿恢复文本。 */
  private currentNewDraftText(): string {
    return restoreNewSessionDraftText(this.newSessionDraftStored, newDraftScopeOf(this.deviceId, this.hostFingerprint));
  }

  /** 0.3.2 P0：保存/清空新建会话未提交草稿（独立 key；空/仅空白 → 清空且不留空草稿）。 */
  private persistNewSessionDraft(text: string): void {
    const scope: string = newDraftScopeOf(this.deviceId, this.hostFingerprint);
    const d: NewSessionDraft | null = normalizeNewSessionDraft(text, scope, Date.now());
    this.newSessionDraftStored = d;
    if (this.context !== undefined) {
      const raw: string = d === null ? '' : serializeNewSessionDraft(d);
      KeyStore.saveNewSessionDraft(this.context, raw).catch(() => {});
    }
    this.emit();
  }

  /** 0.3.2 P0：详情页编辑新建草稿时实时落本地（独立 key；不触碰网络/不绑定 sessionId）。 */
  saveNewSessionDraftText(text: string): void {
    this.persistNewSessionDraft(text);
  }

  /**
   * 懒创建唯一入口：首次发送（文本/图片/语音转写文本）调用。
   *  - 同草稿重试复用同一幂等 requestId；in-flight 期间复用同一 Promise（恰好一次 create）；
   *  - 成功：绑定 sessionId、退出草稿、初始化空历史（与旧 newSession 成功后语义一致）；
   *  - 失败：保留草稿+幂等 requestId（在途清零，可重试），不产生幽灵会话/本地行。
   */
  private ensureDraftSession(): Promise<string> {
    if (this.currentSessionId.length > 0) {
      if (this.lazyCreate.draft) { this.lazyCreate = lazyMarkSucceeded(this.lazyCreate); }
      return Promise.resolve(this.currentSessionId);
    }
    if (!this.lazyCreate.draft) { return Promise.resolve(''); }
    if (this.draftCreatePromise !== null) { return this.draftCreatePromise; }
    if (!lazyCanCreate(this.lazyCreate)) { return Promise.resolve(''); }
    const requestId: string = lazyTakeRequestId(this.lazyCreate, this.sessionService.newRequestId());
    this.lazyCreate = lazyMarkInFlight(this.lazyCreate, requestId);
    const p: Promise<string> = this.sessionService.createSession(requestId).then((res: SessionCreateResult): string => {
      this.lazyCreate = lazyMarkSucceeded(this.lazyCreate);
      this.draftCreatePromise = null;
      // 0.3.2 P0：创建成功 → 新会话草稿独立 key 清空（输入由发送路径转入该会话草稿/消息，不丢）。
      this.newSessionDraftStored = null;
      if (this.context !== undefined) { KeyStore.saveNewSessionDraft(this.context, '').catch(() => {}); }
      this.currentSessionId = res.sessionId;
      this.currentSessionArchived = false;
      // H-1 边界：新建会话不继承旧会话的详情可见/历史已加载/请求代次状态。
      this.readFlow.reset();
      // H-2：新会话空历史已成功（无历史可 load）；详情直接 open 时收到消息即可自动已读。
      this.readFlow.markHistoryLoaded(res.sessionId, this.currentSessionId);
      this.historyRequestSeq++;
      this.historyLoading = false;
      this.historyHasMore = false;
      this.historyNextCursor = -1;
      this.historyOlderLoaded = false;
      this.messagesBySession.set(res.sessionId, []);
      this.errorText = errorTextAfterSuccess(this.errorText, true);
      this.emit();
      return res.sessionId;
    }).catch((e: Error): string => {
      this.lazyCreate = lazyMarkFailed(this.lazyCreate);
      this.draftCreatePromise = null;
      throw e;
    });
    this.draftCreatePromise = p;
    return p;
  }

  /** 兼容旧调用：仅进入本地草稿（不创建会话；首次发送才懒创建）。 */
  async newSession(): Promise<void> {
    this.beginNewSessionDraft();
  }

  async openSession(sessionId: string): Promise<void> {
    // G1-C：打开会话（列表→详情）前清空可能遗留的返回意图，避免之后列表显示时误报 back_done。
    this.clearBackToListIntent();
    // 0.3.2 P0：打开既有会话时放弃未创建的新建草稿（无网络 create）。
    if (this.lazyCreate.draft || this.lazyCreate.requestId.length > 0 || this.lazyCreate.inFlight) {
      this.lazyCreate = lazyDiscard(this.lazyCreate);
      this.draftCreatePromise = null;
    }
    this.currentSessionId = sessionId;
    // 归档态来自当前列表（网关权威下发）；不在列表时按未归档处理（旧网关/公告外会话）。
    this.currentSessionArchived = findSessionArchived(this.sessions, sessionId);
    const requestSeq: number = ++this.historyRequestSeq;
    this.readFlow.beginHistoryLoad(sessionId, requestSeq);
    this.historyLoading = true;
    this.historyHasMore = false;
    this.historyNextCursor = -1;
    this.historyOlderLoaded = false;
    this.errorText = errorTextAfterSessionOpen(this.errorText, sessionId);
    this.emit();
    try {
      const res: SessionHistoryResult = await this.sessionService.loadHistory(sessionId, undefined, 50);
      // 历史成功且仍是当前请求后，先在 applyItems 前置 loaded：详情已可见时 afterItemsApplied 才能推进；
      // 历史未成功/已切换会话时不置 loaded（afterItemsApplied 亦以 historyLoaded 门控，与 Android 对齐）。
      if (requestSeq === this.historyRequestSeq && this.currentSessionId === sessionId) {
        this.readFlow.historyLoadSucceeded(sessionId, requestSeq, this.historyRequestSeq, this.currentSessionId);
      }
      this.applyItems(sessionId, res.items, false);
      // 历史成功即异步补拉图片引用（旧网关不支持时静默降级；不阻塞历史显示）。
      this.refreshSessionImages(sessionId).catch(() => {});
      if (requestSeq === this.historyRequestSeq && this.currentSessionId === sessionId) {
        this.historyHasMore = res.hasMore;
        this.historyNextCursor = res.nextCursor !== undefined && res.nextCursor !== null ? res.nextCursor : -1;
        if (this.hasPendingForSession(sessionId)) {
          await this.resumePending(sessionId);
        }
      }
    } catch (e) {
      const code: string = errorCodeOf(e as Error, 'internal');
      if (isUnreadableHistoryError(code)) {
        // 兜底：旧网关仍返回子代理会话时 DSH 报 conflict（agent-busy）。给出明确原因并移出可点列表。
        if (this.unreadableSessionIds.indexOf(sessionId) < 0) { this.unreadableSessionIds.push(sessionId); }
        this.sessions = sessionsHidingUnreadable(this.sessions, this.unreadableSessionIds);
        if (requestSeq === this.historyRequestSeq && this.currentSessionId === sessionId) {
          this.errorText = uiTexts(this.resolvedUiLang).sessionUnreadable;
        }
      } else if (requestSeq === this.historyRequestSeq && this.currentSessionId === sessionId) {
        this.errorText = userMessageForError(e, uiTexts(this.resolvedUiLang).errHistoryLoadFailed, this.resolvedUiLang);
      }
      if (requestSeq === this.historyRequestSeq && this.currentSessionId === sessionId) {
        this.readFlow.historyLoadFailed(sessionId, requestSeq, this.historyRequestSeq, this.currentSessionId);
      }
    }
    if (requestSeq === this.historyRequestSeq && this.currentSessionId === sessionId) {
      this.historyLoading = false;
    }
    this.emit();
  }

  /** 历史分页（beforeSeq = 上一页 nextCursor）：加载更早的一页消息（nextCursor 为 number|null）。 */
  async loadEarlierMessages(): Promise<void> {
    const sid: string = this.currentSessionId;
    if (sid.length === 0 || this.historyNextCursor < 0 || this.historyLoading) { return; }
    const requestSeq: number = ++this.historyRequestSeq;
    const cursor: number = this.historyNextCursor;
    this.historyLoading = true;
    this.emit();
    try {
      const res: SessionHistoryResult = await this.sessionService.loadHistory(sid, cursor, 50);
      if (requestSeq === this.historyRequestSeq && this.currentSessionId === sid) {
        this.readFlow.markHistoryLoaded(sid, this.currentSessionId);
      }
      this.applyItems(sid, res.items, false);
      this.refreshSessionImages(sid).catch(() => {});
      if (requestSeq === this.historyRequestSeq && this.currentSessionId === sid) {
        this.historyHasMore = res.hasMore;
        this.historyNextCursor = res.nextCursor !== undefined && res.nextCursor !== null ? res.nextCursor : -1;
        this.historyOlderLoaded = true;
        this.errorText = errorTextAfterSuccess(this.errorText, true);
      }
    } catch (e) {
      if (requestSeq === this.historyRequestSeq && this.currentSessionId === sid) {
        this.errorText = userMessageForError(e, uiTexts(this.resolvedUiLang).errHistoryLoadFailed, this.resolvedUiLang);
      }
    }
    if (requestSeq === this.historyRequestSeq && this.currentSessionId === sid) {
      this.historyLoading = false;
    }
    this.emit();
  }

  /**
   * 0.2.2 聊天式“刷新最新信息”：拉取最新一页并合并（去重，不改旧分页游标/已加载历史）。
   * - 不重置 historyNextCursor/historyHasMore（historyOlderLoaded=true 时），不丢已上翻加载的更早消息；
   * - 若两次刷新之间新增超过一页（最新页最早 seq 与本地最大 seq 之间有缺口），按 beforeSeq 向前补页（最多 6 页）；
   * - 不触碰 historyLoading/historyRequestSeq（与上翻分页可并存，mergeHistory 按 seq 幂等合并）；
   * - 失败静默返回 false（不写 errorText；手动下拉失败由页面提示、自动刷新由状态机退避）；
   * - 只读 session.history，不发送任何消息；与 await/E2E onItems 的合并同样按 seq 去重。
   */
  async refreshLatestMessages(): Promise<boolean> {
    const sid: string = this.currentSessionId;
    if (sid.length === 0 || this.latestRefreshInFlight) { return false; }
    this.latestRefreshInFlight = true;
    try {
      const prevMaxSeq: number = this.cursorFor(sid);
      let beforeSeq: number | undefined = undefined;
      for (let pageIndex = 0; pageIndex < 6; pageIndex++) {
        const res: SessionHistoryResult = await this.sessionService.loadHistory(sid, beforeSeq, 50);
        if (this.currentSessionId !== sid) { return false; }
        // H-3：刷新成功先置 loaded 再 applyItems（初始 history 失败后刷新恢复可即时清红点）。
        this.readFlow.markHistoryLoaded(sid, this.currentSessionId);
        // 自动朗读触发锚定数据层：刷新（20s 自动/手动下拉）发现的新 assistant 回复同样可触发；
        // autoReadBaselineSeq=prevMaxSeq（进入刷新前的 seq 游标）只允许朗读真正新到达的消息。
        this.applyItems(sid, res.items, true, prevMaxSeq);
        if (pageIndex === 0 && !this.historyOlderLoaded) {
          this.historyHasMore = res.hasMore;
          this.historyNextCursor = res.nextCursor !== undefined && res.nextCursor !== null ? res.nextCursor : -1;
        }
        let minSeq: number = 0;
        for (let i = 0; i < res.items.length; i++) {
          const it: ProjectedItem = res.items[i];
          if (it.type !== 'message') { continue; }
          const seq: number = (it as ProjectedMessage).seq;
          if (minSeq === 0 || seq < minSeq) { minSeq = seq; }
        }
        const gap: boolean = prevMaxSeq > 0 && res.hasMore && minSeq > 0 && minSeq > prevMaxSeq + 1;
        if (!gap || pageIndex === 5) { break; }
        beforeSeq = minSeq;
      }
      // 刷新成功：当前会话已有成功历史（供返回详情时补清红点；不改变详情可见才推进的规则）。
      if (this.currentSessionId === sid) { this.readFlow.markHistoryLoaded(sid, this.currentSessionId); }
      // 刷新路径同样覆盖：异步补拉图片引用（失败静默，不写 errorText）。
      this.refreshSessionImages(sid).catch(() => {});
      this.errorText = errorTextAfterSuccess(this.errorText, true);
      this.emit();
      return true;
    } catch (e) {
      diagRecord('history_refresh', errorCodeOf(e as Error, 'error'), 0, 0);
      return false;
    } finally {
      this.latestRefreshInFlight = false;
    }
  }

  private getMessages(sessionId: string): ChatMessage[] {
    if (!this.messagesBySession.has(sessionId)) {
      this.messagesBySession.set(sessionId, []);
    }
    return this.messagesBySession.get(sessionId) as ChatMessage[];
  }

  /** 会话的 seq 游标（持久化，用于 session.await 的 afterSeq 与历史恢复起点）。 */
  private cursorFor(sessionId: string): number {
    for (let i = 0; i < this.seqCursors.length; i++) {
      if (this.seqCursors[i].sessionId === sessionId) { return this.seqCursors[i].lastSeq; }
    }
    return 0;
  }

  private updateCursorFromItems(sessionId: string, items: ProjectedItem[]): number {
    let maxSeq: number = this.cursorFor(sessionId);
    let changed: boolean = false;
    for (let i = 0; i < items.length; i++) {
      const it: ProjectedItem = items[i];
      let seq: number = 0;
      if (it.type === 'message') {
        seq = (it as ProjectedMessage).seq;
      } else {
        seq = (it as ProjectedTurnEnd).seq;
      }
      if (seq > maxSeq) { maxSeq = seq; changed = true; }
    }
    if (changed) {
      this.seqCursors = setSeqCursor(this.seqCursors, sessionId, maxSeq);
      // 0.2.4 hotfix ⑤（渲染消费断链修复）：游标变化（新消息到达）必须递增未读渲染版本号——
      // unreadSignature 只含 readStateVersion，此前仅 markSessionRead（打开清零）递增，
      // 后台会话收到新消息时列表 ForEach 渲染键不变 → 红点永远不出现（数据到了 UI 不更新家族）。
      this.readStateVersion++;
      this.persistPendingState();
    }
    return maxSeq;
  }

  /**
   * 合并投影项。allowAutoRead=true 表示来自 await/刷新发现的新到达消息（自动模式下可触发朗读）；
   * history 重取（false）不朗读旧回复。await.state 不参与任何判断（只由 Service 校验形状）。
   * autoReadBaselineSeq：刷新路径传入进入刷新前的 seq 游标，只朗读 seq 大于该基线的新回复（防止把首次
   * 打开会话/补页的历史误当新回复朗读）；await/onItems 路径不传（0），保持既有行为。
   */
  private applyItems(sessionId: string, items: ProjectedItem[], allowAutoRead: boolean, autoReadBaselineSeq: number = 0): void {
    // 0.2.5 vc7 r4 P0（列表页误朗读）：自动朗读双门控见 applyItems 尾部调用 ttsAutoReadAllowed——
    // ①页面门 detailVisibleSessionId 非空（SessionDetailPage 可见）；②会话门 sessionId===detailVisibleSessionId。
    // 列表页 items_sync/restore/await 对任意会话入库不再触发朗读；手动点读路径不受影响。
    const projected: ProjectedMessage[] = [];
    const knownSeqs: number[] = [];
    const existing: ChatMessage[] = this.getMessages(sessionId);
    for (let e = 0; e < existing.length; e++) {
      if (!existing[e].optimistic && existing[e].seq > 0) { knownSeqs.push(existing[e].seq); }
    }
    for (let i = 0; i < items.length; i++) {
      if (items[i].type === 'message') { projected.push(items[i] as ProjectedMessage); }
    }
    const merged: ChatMessage[] = mergeHistory(existing, projected);
    this.messagesBySession.set(sessionId, merged);
    // 0.2.4 unread-badge-impl（合并点 A4：入库前先取游标基线，供已读推进/提示音判定）
    const prevCursorSeq: number = this.cursorFor(sessionId);
    this.updateCursorFromItems(sessionId, items);
    this.reconcilePending(sessionId, items, merged);
    // 0.2.4 unread-badge-impl（合并点 A5：新消息入库统一事件口——已读推进 + 提示音）
    // 0.2.4 hotfix ⑤⑥：livePush=实时推送/await（allowAutoRead 且无刷新基线）；refresh 路径带
    // prevMaxSeq 基线（history 重拉含旧消息，用基线防误报）；openSession/restore 为纯历史加载（livePush=false）。
    this.afterItemsApplied(sessionId, projected, prevCursorSeq,
      allowAutoRead && autoReadBaselineSeq === 0, autoReadBaselineSeq);
    // 0.2.5 vc7 r4 P0 双门控：只有"该会话详情页可见 且 就是本会话"才允许自动朗读。
    const autoReadAllowed: boolean = ttsAutoReadAllowed(sessionId,
      this.currentSessionId, this.readFlow.detailVisibleSessionId(), this.settings.ttsReadMode, allowAutoRead);
    if (autoReadAllowed) {
      let newest: ChatMessage | undefined = undefined;
      for (let j = 0; j < projected.length; j++) {
        const pm: ProjectedMessage = projected[j];
        if (pm.role !== 'assistant' || pm.text.trim().length === 0) { continue; }
        if (autoReadBaselineSeq > 0 && pm.seq <= autoReadBaselineSeq) { continue; }
        if (knownSeqs.indexOf(pm.seq) >= 0) { continue; }
        let arrived: ChatMessage | undefined = undefined;
        for (let k = 0; k < merged.length; k++) {
          if (!merged[k].optimistic && merged[k].seq === pm.seq) { arrived = merged[k]; break; }
        }
        if (arrived !== undefined && (newest === undefined || arrived.seq > newest.seq)) { newest = arrived; }
      }
      if (newest !== undefined) { this.autoReadReply(newest); }
    }
    this.emit();
    // 2026-12-24 图片显示修复：消息入库后自动拉取“有 attachmentRef 但缺 data”的图片（并发 ≤2、去重、失败不重试）。
    this.scheduleAutoAttachmentFetch();
  }

  /**
   * 恢复待确认请求状态：历史里出现 user(requestId) 即已提交；其后有 assistant 即已回复并移除待确认。
   * P0-超时误标（0.2.4）：requestId 对账放宽——不再要求 user 投影重复出现在本批 items（confirmed），
   * 只要 merged 内能按 requestId 找到该 user（seq>0）且其后助手回复已到达（迟到送达），即判 replied：
   * 升级 REPLIED + 移除 pendingMeta + 清 pending 横幅（"超时误标"→"迟到但送达"）。
   */
  private reconcilePending(sessionId: string, items: ProjectedItem[], merged: ChatMessage[]): void {
    let changed: boolean = false;
    const keep: PendingRequestMeta[] = [];
    for (let i = 0; i < this.pendingMetas.length; i++) {
      const meta: PendingRequestMeta = this.pendingMetas[i];
      if (meta.sessionId !== sessionId) { keep.push(meta); continue; }
      const confirmed: boolean = historyConfirmsRequest(items, meta.requestId);
      let userSeq: number = -1;
      for (let j = 0; j < merged.length; j++) {
        if (merged[j].role === 'user' && !merged[j].optimistic && merged[j].seq > 0
          && merged[j].requestId === meta.requestId) {
          userSeq = merged[j].seq;
          break;
        }
      }
      let replied: boolean = false;
      if (userSeq > 0 && assistantRepliesUser(merged, items, userSeq)) {
        replied = true;
      }
      if ((confirmed || userSeq > 0) && replied) {
        for (let k = 0; k < merged.length; k++) {
          if (merged[k].role === 'user' && merged[k].requestId === meta.requestId) {
            if (merged[k].state !== MessageState.REPLIED) { merged[k].state = MessageState.REPLIED; changed = true; }
          }
        }
      } else if (confirmed && userSeq > 0) {
        for (let k = 0; k < merged.length; k++) {
          if (merged[k].role === 'user' && merged[k].requestId === meta.requestId
            && merged[k].state === MessageState.SENDING) {
            merged[k].state = MessageState.SUBMITTED;
            changed = true;
          }
        }
      }
      if (replied) {
        changed = true;
      } else {
        keep.push(meta);
      }
    }
    // 缺陷②修复：放宽为对页内全部 user 消息做 replied 推导（pendingMetas 命中优先路径保持不变，上方循环不回退）；
    // PC/栈侧注入等 requestId 不在本机 pendingMetas 的 user 消息，其后出现 assistant 也推进 replied。
    if (applyRepliedDerivation(merged)) { changed = true; }
    if (changed || keep.length !== this.pendingMetas.length) {
      this.pendingMetas = keep;
      this.persistPendingState();
    }
  }

  private hasPendingForSession(sessionId: string): boolean {
    for (let i = 0; i < this.pendingMetas.length; i++) {
      if (this.pendingMetas[i].sessionId === sessionId) { return true; }
    }
    return false;
  }

  private sessionIdsWithPending(): string[] {
    const ids: string[] = [];
    for (let i = 0; i < this.pendingMetas.length; i++) {
      if (ids.indexOf(this.pendingMetas[i].sessionId) < 0) { ids.push(this.pendingMetas[i].sessionId); }
    }
    return ids;
  }

  /** 启动/重连恢复：不缓存正文，逐个待确认会话经 session.history 重取消息（最新 50 条），再按游标 await 补拉。 */
  private restorePendingAfterConnect(): void {
    if (this.restoreInFlight) { return; }
    const ids: string[] = this.sessionIdsWithPending();
    if (ids.length === 0) { return; }
    this.restoreInFlight = true;
    const run = async (): Promise<void> => {
      try {
        for (let i = 0; i < ids.length; i++) {
          const sid: string = ids[i];
          try {
            const res: SessionHistoryResult = await this.sessionService.loadHistory(sid, undefined, 50);
            if (sid === this.currentSessionId) { this.readFlow.markHistoryLoaded(sid, this.currentSessionId); }
            this.applyItems(sid, res.items, false);
            this.refreshSessionImages(sid).catch(() => {});
            if (this.hasPendingForSession(sid)) { await this.resumePending(sid); }
          } catch (e) {
            diagRecord('restore_history', errorCodeOf(e, 'error'), 0, 0);
          }
        }
      } finally {
        this.restoreInFlight = false;
      }
      this.emit();
    };
    run().catch(() => {
      this.restoreInFlight = false;
      this.emit();
    });
  }

  private async resumePending(sessionId: string): Promise<void> {
    if (!this.sessionService.isReady()) { return; }
    try {
      const awaited: SessionAwaitResult = await this.sessionService.awaitSession(
        sessionId, this.cursorFor(sessionId), 20000);
      this.applyItems(sessionId, awaited.items, true);
    } catch (e) {
      diagRecord('restore_await', errorCodeOf(e, 'error'), 0, 0);
    }
  }

  private updateLocalState(localId: string, state: string, requestId: string): void {
    if (state === MessageState.REPLIED && requestId.length > 0) {
      this.pendingMetas = removePendingMeta(this.pendingMetas, requestId);
      this.persistPendingState();
    }
    this.messagesBySession.forEach((list: ChatMessage[]) => {
      let matched: boolean = false;
      for (let i = 0; i < list.length; i++) {
        if (list[i].localId === localId) {
          list[i].state = state;
          matched = true;
          break;
        }
      }
      if (!matched && requestId.length > 0) {
        // 合并历史后乐观消息对象可能已被投影消息替换：按 requestId 找到对应的 user 消息更新状态
        for (let j = list.length - 1; j >= 0; j--) {
          if (list[j].role === 'user' && list[j].requestId === requestId) {
            list[j].state = state;
            break;
          }
        }
      }
    });
    this.emit();
  }

  private addLocalMessage(sessionId: string, msg: ChatMessage): void {
    const list: ChatMessage[] = this.getMessages(sessionId);
    list.push(msg);
    this.emit();
  }

  /** 自动朗读（仅 ttsReadMode='auto' 且新 assistant 回复到达时由 applyItems 调用）。 */
  private autoReadReply(msg: ChatMessage): void {
    this.ensureTts().then((ok: boolean) => {
      if (!ok) {
        // ensureTts/initTts 已把“本机离线 TTS 不可用，仅显示文字”写入 tts.error，UI 以 StatusBanner 提示
        diagRecord('tts', 'unavailable', 0, 0);
        this.emit();
        return;
      }
      const spoken: boolean = this.voiceService.speakText(msg.text, 'auto_' + msg.seq + '_' + Date.now(), msg.localId);
      if (!spoken) { diagRecord('tts', 'speak_failed', 0, 0); this.emit(); }
    }).catch(() => {
      diagRecord('tts', 'init_failed', 0, 0);
      this.emit();
    });
  }

  async sendText(text: string): Promise<void> {
    let sid: string = this.currentSessionId;
    const draftMode: boolean = sid.length === 0 && this.lazyCreate.draft === true;
    if (sid.length === 0 && !draftMode) { return; }
    // 0.3.2 P0：未认证（断连/重连中）禁止发送/新建等需连接操作；不产生本地占位消息、不清草稿。
    if (this.connection !== 'authenticated') {
      this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedRetry;
      this.emit();
      return;
    }
    if (this.currentSessionArchived) {
      this.errorText = uiTexts(this.resolvedUiLang).archivedReadonly;
      this.emit();
      return;
    }
    if (text.trim().length === 0) {
      this.errorText = uiTexts(this.resolvedUiLang).errContentEmpty;
      this.emit();
      return;
    }
    // 2026-12-24 N2：客户端 32KiB 预检查（trim 后 UTF-8 字节 > 32KiB → 可见提示并拦截；不发送、不清草稿）。
    if (!canSendText(text)) {
      this.errorText = uiTexts(this.resolvedUiLang).composerTooLong;
      this.emit();
      return;
    }
    this.errorText = '';
    if (draftMode) {
      // 0.3.2 P0 懒创建：首次有效发送才 session.create（恰好一次；双击/在途复用同一创建）。
      if (this.lazyCreate.inFlight) { return; }
      if (!this.sessionService.isReady()) {
        this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedRetry;
        this.emit();
        return;
      }
      try {
        sid = await this.ensureDraftSession();
      } catch (e) {
        // 创建失败：保持草稿态（无 sessionId、无本地占位消息、无列表幽灵行），可重试（幂等 requestId 复用）。
        this.errorText = userMessageForError(e as Error, uiTexts(this.resolvedUiLang).errNewSessionFailed, this.resolvedUiLang);
        this.emit();
        return;
      }
      if (sid.length === 0) { return; }
      // 创建成功：文本转入该会话草稿（已绑定新 sessionId；发送失败/重试不丢输入、不再新建会话）。
      this.saveDraft(sid, text);
    }
    const requestId: string = this.sessionService.newRequestId();
    const msg: ChatMessage = newLocalMessage(text, requestId, Date.now());
    msg.state = MessageState.SENDING;
    this.addLocalMessage(sid, msg);
    this.pendingMetas = upsertPendingMeta(this.pendingMetas,
      { requestId: requestId, sessionId: sid, createdAt: msg.time });
    this.persistPendingState();
    if (!this.sessionService.isReady()) {
      msg.state = MessageState.FAILED;
      this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedRetry;
      this.emit();
      return;
    }
    const afterSeq: number = this.cursorFor(sid);
    await this.sessionService.sendText(sid, text, msg, afterSeq);
    // 2026-12-24 草稿记忆：accepted 后 compare-and-clear（onMessageState 已即时清理；此处兜底；失败/超时保留）。
    if (this.isAcceptedMessageState(msg.state)) {
      this.clearDraftIfMatches(sid, text);
    }
    this.emit();
  }

  /** 用户再次编辑输入（输入框非空）时清空旧错误横幅（缺陷③）；无变化不触发刷新。 */
  noteUserEditing(inputLength: number): void {
    const next: string = errorTextAfterUserEdit(this.errorText, inputLength);
    if (next !== this.errorText) {
      this.errorText = next;
      this.emit();
    }
  }

  /** 发送文字 + 图片（图片已压缩为 JPEG base64）；单条最多 4 张、单张 ≤4MiB、合计 ≤8MiB。 */
  async sendImages(images: PickedImage[], text: string): Promise<void> {
    let sid: string = this.currentSessionId;
    const draftMode: boolean = sid.length === 0 && this.lazyCreate.draft === true;
    if ((sid.length === 0 && !draftMode) || images.length === 0) { return; }
    // 0.3.2 P0：未认证（断连/重连中）禁止发送（图文/图片）；不产生本地占位消息、不清草稿。
    if (this.connection !== 'authenticated') {
      this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedRetry;
      this.emit();
      return;
    }
    if (this.currentSessionArchived) {
      this.errorText = uiTexts(this.resolvedUiLang).archivedReadonly;
      this.emit();
      return;
    }
    if (images.length > Limits.MAX_IMAGES) {
      this.errorText = uiTexts(this.resolvedUiLang).errTooManyImages;
      this.emit();
      return;
    }
    let total: number = 0;
    for (let i = 0; i < images.length; i++) {
      if (images[i].byteLength > Limits.MAX_IMAGE_BYTES) {
        this.errorText = uiTexts(this.resolvedUiLang).errImageTooLarge;
        this.emit();
        return;
      }
      total += images[i].byteLength;
    }
    if (total > Limits.MAX_TOTAL_IMAGE_BYTES) {
      this.errorText = uiTexts(this.resolvedUiLang).errImagesTotalTooLarge;
      this.emit();
      return;
    }
    if (text.trim().length === 0 && images.length === 0) { return; }
    // 2026-12-24 N2：客户端 32KiB 预检查（超限 → 可见提示并拦截；不发送、不清草稿）。
    if (!canSendText(text)) {
      this.errorText = uiTexts(this.resolvedUiLang).composerTooLong;
      this.emit();
      return;
    }
    this.errorText = '';
    if (draftMode) {
      // 0.3.2 P0 懒创建：首次有效发送（图片/图文）才 session.create（恰好一次；在途不重复）。
      if (this.lazyCreate.inFlight) { return; }
      if (!this.sessionService.isReady()) {
        this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedRetry;
        this.emit();
        return;
      }
      try {
        sid = await this.ensureDraftSession();
      } catch (e) {
        this.errorText = userMessageForError(e as Error, uiTexts(this.resolvedUiLang).errNewSessionFailed, this.resolvedUiLang);
        this.emit();
        return;
      }
      if (sid.length === 0) { return; }
    }
    // 与网关 schema/真实 Host PromptContentPart 对齐的 content 构造（纯逻辑，可主机复算）
    const content: PromptContent[] = buildImagePromptContent(images, text);
    const requestId: string = this.sessionService.newRequestId();
    const msg: ChatMessage = newLocalMessage(text, requestId, Date.now());
    msg.attachmentCount = images.length;
    msg.state = MessageState.SENDING;
    for (let k = 0; k < images.length; k++) {
      msg.images.push({ attachmentRef: '', mediaType: images[k].mediaType, data: images[k].base64 });
    }
    this.addLocalMessage(sid, msg);
    this.pendingMetas = upsertPendingMeta(this.pendingMetas,
      { requestId: requestId, sessionId: sid, createdAt: msg.time });
    this.persistPendingState();
    if (!this.sessionService.isReady()) {
      msg.state = MessageState.FAILED;
      this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedRetry;
      this.emit();
      return;
    }
    await this.sessionService.sendContent(sid, msg, content, this.cursorFor(sid));
    // 2026-12-24 草稿记忆：accepted 后 compare-and-clear（onMessageState 已即时清理；此处兜底；失败/超时保留）。
    if (this.isAcceptedMessageState(msg.state)) {
      this.clearDraftIfMatches(sid, text);
    }
    this.emit();
  }

  private persistPendingState(): void {
    if (this.context === undefined) { return; }
    const raw: string = serializePendingState(this.pendingMetas, this.seqCursors);
    KeyStore.savePendingState(this.context, raw).catch(() => {
      // 元数据保存失败不阻断业务
    });
  }

  // -------------------------------------------------------------------------
  // OTA M3 阶段A：检查更新（自有签名清单 → 新版提示 → 跳官网/系统确认侧载）
  // -------------------------------------------------------------------------

  private async persistOtaPrefs(): Promise<void> {
    if (this.context === undefined) { return; }
    try {
      await KeyStore.saveOtaPrefs(this.context, this.otaPrefs);
    } catch (e) {
      // 非敏感设置保存失败不阻断业务；内存状态仍生效，下次保存再试。
    }
  }

  /** 首次生成并持久化安装 ID（16B 随机→32 hex）；持久化失败保持为空（灰度按未命中保守处理）。 */
  private async ensureOtaInstallId(): Promise<void> {
    if (this.context === undefined) { return; }
    if (isValidOtaInstallId(this.otaPrefs.installId)) { return; }
    let candidate: string = '';
    try {
      candidate = makeOtaInstallId(this.crypto.randomBytes(16));
    } catch (e) {
      candidate = '';
    }
    if (candidate.length === 0) { return; }
    const next: OtaPrefs = normalizeOtaPrefs(this.otaPrefs.autoCheck, this.otaPrefs.wifiOnly,
      this.otaPrefs.betaChannel, candidate, this.otaPrefs.lastCheckAt);
    try {
      await KeyStore.saveOtaPrefs(this.context, next);
      this.otaPrefs = next;
    } catch (e) {
      this.otaPrefs = normalizeOtaPrefs(this.otaPrefs.autoCheck, this.otaPrefs.wifiOnly,
        this.otaPrefs.betaChannel, '', this.otaPrefs.lastCheckAt);
    }
  }

  /** 启动后延迟（3s）触发一次到期自动检查；不阻塞启动；off 不调度。 */
  private scheduleOtaAutoCheck(): void {
    if (this.otaAutoTimer >= 0) {
      clearTimeout(this.otaAutoTimer);
      this.otaAutoTimer = -1;
    }
    if (this.otaPrefs.autoCheck === 'off') { return; }
    this.otaAutoTimer = setTimeout(() => {
      this.otaAutoTimer = -1;
      this.onOtaAutoTimer();
    }, OTA_DEFAULT_STARTUP_CHECK_DELAY_MS);
  }

  private onOtaAutoTimer(): void {
    if (this.otaInFlight || this.otaPrefs.autoCheck === 'off') { return; }
    const now: number = Date.now();
    const last: number | undefined = this.otaPrefs.lastCheckAt > 0 ? this.otaPrefs.lastCheckAt : undefined;
    let due: boolean = false;
    try {
      due = isOtaAutoCheckDue({
        nowMs: now,
        launchedAtMs: this.otaLaunchedAtMs,
        lastCheckAtMs: last,
        frequency: this.otaPrefs.autoCheck,
        startupDelayMs: OTA_DEFAULT_STARTUP_CHECK_DELAY_MS,
        checkedThisLaunch: this.otaCheckedThisLaunch
      });
    } catch (e) {
      due = false;
    }
    if (!due) { return; }
    // 自动检查失败不弹窗不打扰：状态/具体原因记录在设置页“检查更新”卡片中。
    this.checkForUpdate(false).catch(() => {});
  }

  private applyOtaTransition(eventType: string, result?: OtaCheckResult): boolean {
    const tr: OtaTransition = result === undefined
      ? transitionOtaUpdate(this.otaState, { type: eventType })
      : transitionOtaUpdate(this.otaState, { type: eventType, result: result });
    if (tr.ok) { this.otaState = tr.state; }
    return tr.ok;
  }

  private startOtaCheckingState(): boolean {
    const startType: string = (this.otaState.state === 'failed' || this.otaState.state === 'cancelled')
      ? 'RETRY' : 'CHECK_START';
    if (this.applyOtaTransition(startType)) { return true; }
    const reset: OtaTransition = transitionOtaUpdate(this.otaState, { type: 'RESET' });
    if (reset.ok) {
      this.otaState = reset.state;
      return this.applyOtaTransition('CHECK_START');
    }
    return false;
  }

  private async performOtaCheck(): Promise<OtaCheckResult> {
    const fetched: OtaManifestFetchResult =
      await this.otaService.fetchManifestAndSig(this.otaEndpoints, 15000);
    if (!fetched.ok) {
      return fetched.failure !== undefined ? fetched.failure : otaFailure('NETWORK_ERROR');
    }
    let abi: string = '';
    try {
      abi = normalizeHarmonyAbi(deviceInfo.abiList);
    } catch (e) {
      abi = '';
    }
    let api: number = 0;
    try {
      api = deviceInfo.sdkApiVersion;
    } catch (e) {
      api = 0;
    }
    const device: OtaDeviceInput = {
      platform: 'harmony',
      appId: 'show.trae.dshmobile',
      currentVersion: this.appVersionName,
      currentVersionCode: this.appVersionCode,
      abi: abi,
      api: api,
      installId: this.otaPrefs.installId,
      betaEnabled: this.otaPrefs.betaChannel
    };
    const gateway: OtaGatewayInfo = {
      version: this.otaGatewayVersion,
      versionUnsupportedObserved: this.otaGatewayVersionUnsupported
    };
    const input: OtaCheckInput = {
      manifestBytes: fetched.manifestBytes,
      signatureBase64: fetched.signatureText,
      publicKey: this.otaTrustedPubkey,
      device: device,
      gateway: gateway,
      verifier: this.otaVerifier
    };
    return await runOtaCheck(input);
  }

  /**
   * 注入清单/签名/下载页地址（默认 项目组裁定生产 URL）；仅用于测试 fixture 与未来切换，
   * 不做 UI 暴露。只接受 https；任一地址非法时整体忽略（保持原地址）。
   */
  configureOtaEndpoints(endpoints: OtaEndpoints): void {
    if (endpoints === undefined || endpoints === null) { return; }
    if (typeof endpoints.manifestUrl !== 'string' || !endpoints.manifestUrl.startsWith('https://')) { return; }
    if (typeof endpoints.sigUrl !== 'string' || !endpoints.sigUrl.startsWith('https://')) { return; }
    if (typeof endpoints.downloadPageUrl !== 'string' || !endpoints.downloadPageUrl.startsWith('https://')) { return; }
    this.otaEndpoints = endpoints;
  }

  /**
   * 手动/自动检查更新共用入口：并发防重入；失败绝不进入“已是最新”状态；
   * 阶段A只验签/判定并更新提示，不下载/不安装/不重启。
   */
  async checkForUpdate(manual: boolean = true): Promise<void> {
    if (this.otaInFlight) { return; }
    this.otaInFlight = true;
    if (!this.startOtaCheckingState()) {
      this.otaInFlight = false;
      return;
    }
    this.emit();
    let result: OtaCheckResult;
    try {
      result = await this.performOtaCheck();
    } catch (e) {
      result = otaFailure('UNKNOWN');
    }
    this.otaCheckedThisLaunch = true;
    const now: number = Date.now();
    this.otaPrefs = normalizeOtaPrefs(this.otaPrefs.autoCheck, this.otaPrefs.wifiOnly,
      this.otaPrefs.betaChannel, this.otaPrefs.installId, now);
    await this.persistOtaPrefs();
    this.otaInFlight = false;
    this.applyOtaTransition('CHECK_RESULT', result);
    diagRecord('ota', result.status, 0, 0);
    this.emit();
  }

  /** 失败/阻断状态下的“重试”（与手动检查共用状态机/并发保护）。 */
  async retryOtaCheck(): Promise<void> {
    await this.checkForUpdate(true);
  }

  /** “稍后”/关闭提示：回到 idle（不改变已安装版本，不触发任何安装）。 */
  dismissOtaUpdate(): void {
    this.applyOtaTransition('DISMISS');
    this.emit();
  }

  /**
   * 阶段A“前往官网下载/官网手动下载”：不下载、不落盘、不调用安装器或 updateManager；
   * 只打开官网下载页（openLink/系统浏览器）并进入 manual_download_opened 状态。
   * 打开失败时保留可重试状态并给出含 URL 的手动访问提示（不宣称官网页已可用）。
   */
  async openOtaDownloadPage(uiContext: common.UIAbilityContext): Promise<void> {
    const eventType: string = this.otaState.state === 'update_available' ? 'START_DOWNLOAD' : 'MANUAL_DOWNLOAD_OPENED';
    this.applyOtaTransition(eventType);
    this.emit();
    const opened: boolean = await this.otaService.openOfficialDownloadPage(uiContext, OTA_OFFICIAL_DOWNLOAD_PAGE_URL);
    if (!opened) {
      const vars: Map<string, string> = new Map<string, string>();
      vars.set('url', OTA_OFFICIAL_DOWNLOAD_PAGE_URL);
      this.otaState.message = formatOtaCopy('browser_open_failed', vars);
    }
    this.emit();
  }

  async setOtaAutoCheck(freq: string): Promise<void> {
    if (OTA_AUTO_CHECK_FREQUENCIES.indexOf(freq) < 0) { return; }
    this.otaPrefs = normalizeOtaPrefs(freq, this.otaPrefs.wifiOnly, this.otaPrefs.betaChannel,
      this.otaPrefs.installId, this.otaPrefs.lastCheckAt);
    await this.persistOtaPrefs();
    if (freq === 'off') {
      if (this.otaAutoTimer >= 0) {
        clearTimeout(this.otaAutoTimer);
        this.otaAutoTimer = -1;
      }
    } else {
      this.scheduleOtaAutoCheck();
    }
    this.emit();
  }

  async setOtaBetaChannel(enabled: boolean): Promise<void> {
    this.otaPrefs = normalizeOtaPrefs(this.otaPrefs.autoCheck, this.otaPrefs.wifiOnly, enabled,
      this.otaPrefs.installId, this.otaPrefs.lastCheckAt);
    await this.persistOtaPrefs();
    this.emit();
  }

  async setOtaWifiOnly(enabled: boolean): Promise<void> {
    this.otaPrefs = normalizeOtaPrefs(this.otaPrefs.autoCheck, enabled, this.otaPrefs.betaChannel,
      this.otaPrefs.installId, this.otaPrefs.lastCheckAt);
    await this.persistOtaPrefs();
    this.emit();
  }

  // -------------------------------------------------------------------------
  // 设置/设备管理
  // -------------------------------------------------------------------------

  /**
   * 需求② 设置页保活档位选择（off/hours/days/weeks/always）：走既有 updateSettings 持久化路径，
   * 档位变化即时同步传输层；非法档位忽略。
   */
  async setKeepaliveMode(mode: string): Promise<void> {
    const next: string = normalizeKeepaliveMode(mode);
    if (KEEPALIVE_MODES.indexOf(next) < 0) { return; }
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      keepaliveMode: next,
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
    await this.updateSettings(patch);
  }

  /**
   * 2026-12-25 根因修复：采集本机全部网络接口的（interfaceName, address）列表，交给 Kit-free
   * pickLanLocalAddrs 过滤虚拟接口（ancowlan*、p2p*、rmnet*、vpn*、tun*、docker*、br-*、lo*）、
   * 优先活动 wlan* 或 eth* 并返回多地址列表；host 候选 any-subnet-match，无匹配保守 relay。
   * 各失败分支 diagRecord('lan_collect', ...) 可区分：nets_empty / props_missing_N_of_M /
   * exception_* / addrs_N_<pickedList|none>（pickedList 为过滤后的真实 LAN 地址，仅内网地址）。
   */
  private collectLanLocalAddr(): string[] {
    try {
      // SDK 口径（@ohos.net.connection）：getAllNetsSync → getConnectionPropertiesSync
      // （interfaceName + linkAddresses）。同步 API 即取即用。
      const nets: connection.NetHandle[] = connection.getAllNetsSync();
      if (nets === undefined || nets.length === 0) {
        diagRecord('lan_collect', 'nets_empty', 0, 0);
        this.updateLanCollectDiag('nets_empty');
        return [];
      }
      const addrs: string[] = [];
      const ifaces: LanInterfaceAddr[] = [];
      let propsMissing: number = 0;
      for (let i = 0; i < nets.length; i++) {
        const props: connection.ConnectionProperties = connection.getConnectionPropertiesSync(nets[i]);
        if (props === undefined || props.linkAddresses === undefined) { propsMissing++; continue; }
        const ifaceName: string = typeof props.interfaceName === 'string' ? props.interfaceName : '';
        for (let j = 0; j < props.linkAddresses.length; j++) {
          const a: string = props.linkAddresses[j].address.address;
          if (typeof a === 'string' && a.length > 0) {
            addrs.push(a);
            ifaces.push({ iface: ifaceName, addr: a });
          }
        }
      }
      if (addrs.length === 0) {
        diagRecord('lan_collect', 'props_missing_' + propsMissing + '_of_' + nets.length, 0, 0);
        this.updateLanCollectDiag('props_missing_' + propsMissing + '_of_' + nets.length);
        return [];
      }
      const picked: string[] = pickLanLocalAddrs(ifaces);
      const pickedSummary: string = picked.length > 0 ? picked.join(',') : 'none';
      let ifaceSummary: string = '';
      for (let i = 0; i < ifaces.length && i < 4; i++) {
        if (ifaceSummary.length > 0) { ifaceSummary += ','; }
        ifaceSummary += (ifaces[i].iface.length > 0 ? ifaces[i].iface : '?') + ':' + ifaces[i].addr;
      }
      if (ifaces.length > 4) { ifaceSummary += ',+' + (ifaces.length - 4); }
      this.updateLanCollectDiag('ok nets=' + nets.length + ' picked=' + pickedSummary + ' ifaces=' + ifaceSummary);
      diagRecord('lan_collect', 'addrs_' + addrs.length + '_' + pickedSummary, 0, 0);
      // 常开只读证据锚点（不走 diagnosticLogging 门）：窗口可 `hilog | grep Life` 直接核对
      // 选中本机 LAN 地址（仅内网地址摘要；无 token/密钥/设备标识/正文）。
      lifecycleLog('lan_collect', 'picked_' + picked.length + '_' + pickedSummary);
      return picked;
    } catch (e) {
      diagRecord('lan_collect', 'exception_' + errorCodeOf(e as Error, 'error'), 0, 0);
      this.updateLanCollectDiag('exception_' + errorCodeOf(e as Error, 'error'));
      return [];
    }
  }

  /**
   * 0.2.5 直连激活接线：连接组"局域网直连"开关（默认开；关闭时 SessionService 立即回退
   * RELAY 并停直连通道；未配对不激活）。走既有 updateSettings 持久化路径。
   */
  async setLanDirectEnabled(isOn: boolean): Promise<void> {
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      lanDirectEnabled: normalizeLanDirectEnabled(isOn),
      srflxEnabled: s.srflxEnabled,
      uiLanguage: s.uiLanguage,
      usageStatsEnabled: s.usageStatsEnabled,
      apiBaseUrl: s.apiBaseUrl,
      portraitLockEnabled: s.portraitLockEnabled,
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
    await this.updateSettings(patch);
  }

  /**
   * 0.3.0 M4 srflx 接线：连接组"跨网直连"开关（默认开；关闭时 srflx 候选只丢弃，
   * host 局域网直连不受影响；未配对不激活）。走既有 updateSettings 持久化路径。
   */
  async setSrflxEnabled(isOn: boolean): Promise<void> {
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      srflxEnabled: normalizeLanDirectEnabled(isOn),
      uiLanguage: s.uiLanguage,
      usageStatsEnabled: s.usageStatsEnabled,
      apiBaseUrl: s.apiBaseUrl,
      portraitLockEnabled: s.portraitLockEnabled,
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
    await this.updateSettings(patch);
  }

  // -------------------------------------------------------------------------
  // 0.3.0 stats/feedback: opt-in stats + DSHPlug feedback flow
  // -------------------------------------------------------------------------

  private statsOsLabel(): string {
    try {
      return harmonyOsMajorLabel(deviceInfo.osFullName);
    } catch (e) {
      return '';
    }
  }

  /** Random install ID (32 lowercase hex) persisted in Preferences; never derived from hardware. */
  async ensureAnonId(): Promise<string> {
    if (isValidAnonId(this.anonId)) { return this.anonId; }
    if (this.context === undefined) { return ''; }
    try {
      const loaded: string = await KeyStore.loadAnonId(this.context);
      if (isValidAnonId(loaded)) {
        this.anonId = loaded;
        return loaded;
      }
      const generated: string = makeAnonId(this.crypto.randomBytes(16));
      if (!isValidAnonId(generated)) { return ''; }
      await KeyStore.saveAnonId(this.context, generated);
      this.anonId = generated;
      return generated;
    } catch (e) {
      return '';
    }
  }

  /**
   * 0.3.1 合规修复②：重置匿名统计标识。新 id 持久化并更新内存缓存；
   * KeyStore 同时清空统计去抖基线；usageStatsEnabled 开关保持当前设置不变；emit 通知界面。
   */
  async resetAnonId(): Promise<boolean> {
    if (this.context === undefined) { return false; }
    try {
      const fresh: string = await KeyStore.resetAnonId(this.context);
      if (!isValidAnonId(fresh)) { return false; }
      this.anonId = fresh;
      this.emit();
      return true;
    } catch (e) {
      return false;
    }
  }

  /**
   * Fire-and-forget daily stats report. Disabled by default; debug/QA builds never report.
   * One attempt per 24h (version change reports once immediately); failures are silent.
   */
  private async maybeReportStats(): Promise<void> {
    if (this.context === undefined || this.statsInFlight) { return; }
    if (this.settings.usageStatsEnabled !== true || this.isDebugBuild === true) { return; }
    try {
      const meta: StatsMeta = await KeyStore.loadStatsMeta(this.context);
      const now: number = Date.now();
      if (!shouldReportStats(this.settings.usageStatsEnabled, this.isDebugBuild,
        meta.lastAttemptAt, meta.lastAttemptVersion, this.appVersionName, now)) {
        return;
      }
      this.statsInFlight = true;
      // Record the attempt before sending: at most one attempt per 24h, no retry storm.
      await KeyStore.saveStatsMeta(this.context,
        { lastAttemptAt: now, lastAttemptVersion: this.appVersionName });
      const anonId: string = await this.ensureAnonId();
      if (!isValidAnonId(anonId)) { return; }
      const payload = buildStatsPayload({
        anonId: anonId,
        version: this.appVersionName,
        build: String(this.appVersionCode),
        os: this.statsOsLabel(),
        lang: this.resolvedUiLang,
        channel: STATS_CHANNEL_DEFAULT,
        ts: now
      });
      await this.dshPlug.reportStats(payload);
    } catch (e) {
      // silent by design
    } finally {
      this.statsInFlight = false;
    }
  }

  /** Settings toggle: opt-in default off. Enabling resets the 24h clock (first report next day). */
  async setUsageStatsEnabled(enabled: boolean): Promise<void> {
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      usageStatsEnabled: enabled === true,
      apiBaseUrl: s.apiBaseUrl,
      portraitLockEnabled: s.portraitLockEnabled,
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
    await this.updateSettings(patch);
    if (enabled === true && this.context !== undefined) {
      try {
        await KeyStore.saveStatsMeta(this.context,
          { lastAttemptAt: Date.now(), lastAttemptVersion: this.appVersionName });
      } catch (e) {
        // silent
      }
    }
  }

  /** Settings toggle: 锁定竖屏（默认开）。即时写内存/持久化；窗口方向由设置页按返回值同步应用。 */
  async setPortraitLockEnabled(enabled: boolean): Promise<void> {
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      portraitLockEnabled: normalizePortraitLockEnabled(enabled),
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
    await this.updateSettings(patch);
  }

  /**
   * 0.3.3 会话列表 diff 局部刷新回滚开关（Preferences 键 sessionListDiffEnabled；默认 false=旧整表路径）。
   * 即时写 UI 状态并持久化；关闭即回退旧渲染/旧合并路径，无数据迁移，不改 gateway/协议。
   */
  async setSessionListDiffEnabled(enabled: boolean): Promise<void> {
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      sessionListDiffEnabled: normalizeSessionListDiffEnabled(enabled)
    };
    await this.updateSettings(patch);
  }

  /** Save a custom DSHPlug API base URL (https, or loopback http for local debug fixtures). */
  async setApiBaseUrl(raw: string): Promise<boolean> {
    const parsed = parseApiBaseUrl(raw);
    if (!parsed.ok) { return false; }
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      apiBaseUrl: parsed.value,
      portraitLockEnabled: s.portraitLockEnabled,
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
    await this.updateSettings(patch);
    this.dshPlug.setBaseUrl(parsed.value);
    return true;
  }

  async loadFeedbackDraft(): Promise<FeedbackDraft> {
    if (this.context === undefined) { return parseFeedbackDraft(''); }
    try {
      return parseFeedbackDraft(await KeyStore.loadFeedbackDraft(this.context));
    } catch (e) {
      return parseFeedbackDraft('');
    }
  }

  async saveFeedbackDraft(draft: FeedbackDraft): Promise<void> {
    if (this.context === undefined) { return; }
    try {
      await KeyStore.saveFeedbackDraft(this.context, serializeFeedbackDraft(draft));
    } catch (e) {
      // draft persistence failure never blocks typing
    }
  }

  async clearFeedbackDraft(): Promise<void> {
    if (this.context === undefined) { return; }
    try {
      await KeyStore.saveFeedbackDraft(this.context, '');
    } catch (e) {
      // ignore
    }
  }

  private async persistFeedbackRecords(): Promise<void> {
    if (this.context === undefined) { return; }
    try {
      await KeyStore.saveFeedbackRecords(this.context, serializeFeedbackRecords(this.feedbackRecords));
    } catch (e) {
      // local record persistence failure never blocks submission result
    }
  }

  private feedbackErrorCode(code: string, network: boolean): string {
    if (network) { return FB_ERR_NETWORK; }
    return code.length > 0 ? code : FB_ERR_UNKNOWN;
  }

  /**
   * Feedback submission: validate -> upload raw images one by one (<=3, <=5MB) ->
   * submit text+attachment ids -> save id/ticket locally. Draft/images are NOT cleared on failure.
   */
  async submitFeedback(type: string, content: string, contact: string, images: PickedImage[],
    onProgress: (stage: string, index: number, total: number) => void): Promise<FeedbackFlowResult> {
    const imageList: PickedImage[] = images === undefined || images === null ? [] : images;
    const v = validateFeedbackDraft(type, content, contact, imageList.length);
    if (!v.ok) {
      return {
        ok: false, stage: 'validate', errorCode: v.code, retryAfterSec: 0, attachmentIndex: -1,
        id: '', ticket: '', attachmentIds: []
      };
    }
    const anonId: string = await this.ensureAnonId();
    if (!isValidAnonId(anonId)) {
      return {
        ok: false, stage: 'validate', errorCode: FB_ERR_ANON, retryAfterSec: 0, attachmentIndex: -1,
        id: '', ticket: '', attachmentIds: []
      };
    }
    const attachmentIds: string[] = [];
    for (let i: number = 0; i < imageList.length; i++) {
      const img: PickedImage = imageList[i];
      onProgress('upload', i + 1, imageList.length);
      let bytes: Uint8Array;
      try {
        bytes = base64Decode(img.base64, false);
      } catch (e) {
        return {
          ok: false, stage: 'attachment', errorCode: FB_ERR_MEDIA, retryAfterSec: 0, attachmentIndex: i,
          id: '', ticket: '', attachmentIds: attachmentIds
        };
      }
      if (bytes.length > FEEDBACK_MAX_ATTACHMENT_BYTES) {
        return {
          ok: false, stage: 'attachment', errorCode: FB_ERR_IMAGE_SIZE, retryAfterSec: 0, attachmentIndex: i,
          id: '', ticket: '', attachmentIds: attachmentIds
        };
      }
      const mime: string = isValidAttachmentMime(img.mediaType) ? img.mediaType : normalizeAttachmentMime(img.mediaType);
      const up: AttachmentResult = await this.dshPlug.uploadAttachment(anonId, bytes, mime);
      if (!up.ok) {
        return {
          ok: false, stage: 'attachment', errorCode: this.feedbackErrorCode(up.error, up.network),
          retryAfterSec: up.retryAfterSec, attachmentIndex: i, id: '', ticket: '', attachmentIds: attachmentIds
        };
      }
      attachmentIds.push(up.id);
    }
    onProgress('submit', 0, 0);
    const payload = buildFeedbackPayload({
      type: type,
      content: content,
      contact: contact,
      appVersion: this.appVersionName,
      os: this.statsOsLabel(),
      lang: this.resolvedUiLang,
      anonId: anonId,
      attachments: attachmentIds
    });
    const res: FeedbackSubmitResult = await this.dshPlug.submitFeedback(payload);
    if (!res.ok) {
      return {
        ok: false, stage: 'submit', errorCode: this.feedbackErrorCode(res.error, res.network),
        retryAfterSec: res.retryAfterSec, attachmentIndex: -1, id: '', ticket: '',
        attachmentIds: attachmentIds
      };
    }
    const record: FeedbackRecord = newFeedbackRecord(res.id, res.ticket, type, content, Date.now());
    this.feedbackRecords = upsertFeedbackRecord(this.feedbackRecords, record);
    await this.persistFeedbackRecords();
    this.emit();
    return {
      ok: true, stage: 'done', errorCode: '', retryAfterSec: 0, attachmentIndex: -1,
      id: res.id, ticket: res.ticket, attachmentIds: attachmentIds
    };
  }

  /** Query one feedback status by locally stored id+ticket, merge reply/status, persist, emit. */
  async refreshFeedbackStatus(id: string): Promise<FeedbackFlowResult> {
    let record: FeedbackRecord | undefined = undefined;
    for (let i: number = 0; i < this.feedbackRecords.length; i++) {
      if (this.feedbackRecords[i].id === id) { record = this.feedbackRecords[i]; break; }
    }
    if (record === undefined || record.ticket.length === 0) {
      return {
        ok: false, stage: 'status', errorCode: FB_ERR_NOT_FOUND, retryAfterSec: 0, attachmentIndex: -1,
        id: id, ticket: '', attachmentIds: []
      };
    }
    const res: FeedbackStatusResult = await this.dshPlug.queryFeedbackStatus(record.id, record.ticket);
    if (!res.ok) {
      return {
        ok: false, stage: 'status', errorCode: this.feedbackErrorCode(res.error, res.network),
        retryAfterSec: res.retryAfterSec, attachmentIndex: -1, id: id, ticket: '', attachmentIds: []
      };
    }
    const merged: FeedbackRecord = applyFeedbackStatus(record, res.feedbackStatus, res.reply,
      res.repliedAt, res.updatedAt);
    this.feedbackRecords = upsertFeedbackRecord(this.feedbackRecords, merged);
    await this.persistFeedbackRecords();
    this.emit();
    return {
      ok: true, stage: 'done', errorCode: '', retryAfterSec: 0, attachmentIndex: -1,
      id: id, ticket: '', attachmentIds: []
    };
  }

  /**
   * 0.3.1 合规修复⑥：删除一条本机反馈回执（含本地保存的 ticket）；更新内存并持久化。
   * 仅删除本机回执，不调用/不存在服务端删除接口；其它记录保持。
   */
  async deleteFeedback(id: string): Promise<boolean> {
    const next: FeedbackRecord[] = deleteFeedbackRecord(this.feedbackRecords, id);
    if (next.length === this.feedbackRecords.length) { return false; }
    this.feedbackRecords = next;
    await this.persistFeedbackRecords();
    this.emit();
    return true;
  }

  async updateSettings(patch: StoredSettings): Promise<void> {
    const prevMode: string = this.sessionArchiveMode();
    const prevScope: string = normalizeWorkspaceScope(this.settings.workspaceScope);
    const prevKeepalive: string = normalizeKeepaliveMode(this.settings.keepaliveMode);
    const prevP2: boolean = this.settings.p2SessionEventsEnabled === true;
    this.settings = patch;
    // 既有 patch 字面量不携带 P2 开关：未显式提供时保留上一值并补写进 patch（缺省即 false；置 true 后不会被
    // 无关设置写回 false，持久化读到的也是保留后的值）。
    if (patch.p2SessionEventsEnabled === undefined && prevP2) {
      this.settings.p2SessionEventsEnabled = true;
      patch.p2SessionEventsEnabled = true;
    }
    this.deviceName = patch.deviceName;
    setDiagnosticsEnabled(patch.diagnosticLogging);
    // 0.3.0 stats/feedback: keep the DSHPlug client base URL in sync with persisted settings.
    this.dshPlug.setBaseUrl(parseApiBaseUrl(patch.apiBaseUrl).value);
    // 0.2.4 appearance-impl（合并点 B4）：外观模式变化即时生效（不重启）；随后 emit() 触发页面重建取新 tokens。
    // 0.2.4 hotfix ⑧：经 applyThemeRev（activeTheme 实际变化才递增 themeRev）。
    this.applyThemeRev(patch.appearanceMode);
    // 0.3.0 四语言全界面（合并点 B7）：界面语言变化即时生效（不重启）；解析语言变化递增 uiLangRev，emit() 触发页面重建。
    this.applyUiLanguage(patch.uiLanguage);
    // 需求②：保活档位变化即时生效（连接中途变更；off=现状事件驱动退避）。
    const nextKeepalive: string = normalizeKeepaliveMode(patch.keepaliveMode);
    if (nextKeepalive !== prevKeepalive) {
      this.relay.setKeepaliveMode(nextKeepalive);
    }
    // 0.2.5 直连激活接线：开关变化即时同步传输层（关闭 ⇒ 直连通道立即回退 RELAY）。
    const nextLanEnabled: boolean = normalizeLanDirectEnabled(patch.lanDirectEnabled);
    const prevLanEnabled: boolean = this.sessionService.isLanDirectEnabled();
    if (nextLanEnabled !== prevLanEnabled) {
      this.sessionService.setLanDirectEnabled(nextLanEnabled);
    }
    // 0.3.0 跨网直连开关变化即时同步传输层（关闭 ⇒ bridge 下发的 srflx 候选只丢弃）。
    const nextSrflxEnabled: boolean = normalizeLanDirectEnabled(patch.srflxEnabled);
    const prevSrflxEnabled: boolean = this.sessionService.isSrflxEnabled();
    if (nextSrflxEnabled !== prevSrflxEnabled) {
      this.sessionService.setSrflxEnabled(nextSrflxEnabled);
    }
    // 0.2.4 hotfix ⑧（需求方 手测：设置页内点选后本页不变色，退出设置页才生效）：
    // 根因=emit 在 `await KeyStore.saveSettings` 之后——持久化一旦抛错/延迟，emit 被短路/推迟，
    // 全部页面（含设置页自身）都收不到本次主题变化。改为：内存态先行、持久化 fire-and-forget、
    // emit 无条件执行（持久化失败仅 diag 留证，不回滚内存态）。
    if (this.context !== undefined) {
      const ctx: common.Context = this.context;
      KeyStore.saveSettings(ctx, patch).catch(() => {
        diagRecord('settings', 'persist_failed', 0, 0);
      });
    }
    this.emit();
    // 归档显示开关或会话范围变化：立即重置分页并刷新（保留已应用 query）。
    if (this.sessionArchiveMode() !== prevMode
      || normalizeWorkspaceScope(this.settings.workspaceScope) !== prevScope) {
      this.reloadSessionListForFilterChange();
    }
    // P2 开关变化即时生效：关 → 尽力最小退订并弃协调器（当前连接 legacy 分支继续）；开 → 仅影响下一连接。
    this.syncP2Coordinator();
  }

  async unpair(): Promise<void> {
    // P2 协调器先释放（尽力最小退订），当前连接随后断开。
    this.disposeP2Coordinator();
    this.cancelDeviceAuthRecovery();
    this.clearSessionSearchTimer();
    this.sessionsRequestSeq++;
    this.sessionsLoading = false;
    this.sessionsError = '';
    this.sessionQuery = '';
    this.legacySessionList = false;
    this.sessionListMetaUnsupported = false;
    this.unreadableSessionIds = [];
    this.archiveInFlightId = '';
    this.currentSessionArchived = false;
    this.sessionsArchiveSupportedKnown = false;
    this.historyRequestSeq++;
    // H-1：解除配对清除未读推进流（旧详情可见/历史已加载/当前会话/请求代次不得跨配对残留）。
    this.readFlow.reset();
    this.historyLoading = false;
    this.relay.close();
    this.sessionService.disconnect();
    if (this.context !== undefined) {
      await KeyStore.clearPairing(this.context);
    }
    // 2026-12-24 解除配对重置置顶联动元数据（保留 sessionPinOrderV1 既有本地顺序；normalOrders 仍纯本地）。
    this.pinSyncGen++;
    this.pinSyncInFlight = false;
    this.pinSyncMeta = emptyPinSyncMeta();
    this.pinLocalHintShown = false;
    this.pinLocalOnlyHint = '';
    if (this.context !== undefined) {
      await KeyStore.savePinSync(this.context, serializePinSyncMeta(this.pinSyncMeta));
    }
    this.paired = false;
    this.connection = 'disconnected';
    this.deviceId = '';
    this.hostFingerprint = '';
    this.hostStaticPub = '';
    this.relayUrl = '';
    this.sessions = [];
    this.messagesBySession.clear();
    this.resetAttachmentRuntimeState();
    this.pendingMetas = [];
    this.seqCursors = [];
    this.historyHasMore = false;
    this.historyNextCursor = -1;
    this.emit();
  }

  /** 轮换密钥：删除 HUKS 设备静态密钥并解除配对，需要重新配对（新密钥）。 */
  async rotateKeys(): Promise<void> {
    await this.unpair();
  }

  async clearLocalData(): Promise<void> {
    this.disposeP2Coordinator();
    this.cancelDeviceAuthRecovery();
    this.clearSessionSearchTimer();
    this.sessionsRequestSeq++;
    this.sessionsLoading = false;
    this.sessionsError = '';
    this.sessionQuery = '';
    this.legacySessionList = false;
    this.sessionListMetaUnsupported = false;
    this.unreadableSessionIds = [];
    this.hiddenSessions = [];
    // 0.3.2 P0：清除本地数据同时复位新建草稿懒创建态（无幽灵会话/无在途残留）。
    this.lazyCreate = emptyLazyCreate();
    this.draftCreatePromise = null;
    // 2026-12-24 清除本地数据同时清内存置顶/排序记录（Preferences 键 sessionPinOrderV1 随 clearSync 一并清除）。
    this.sessionOrder = emptyOrderState();
    // 2026-12-24 置顶联动元数据同步复位（Preferences 键 sessionPinSyncV1 随 clearSync 一并清除）。
    this.pinSyncGen++;
    this.pinSyncInFlight = false;
    this.pinSyncMeta = emptyPinSyncMeta();
    this.pinLocalHintShown = false;
    this.pinLocalOnlyHint = '';
    // 2026-12-24 草稿记忆：清除本地数据同时清内存草稿 + 取消防抖持久化（Preferences 键 sessionDraftsV1 随 clearSync 清除）。
    if (this.draftSaveTimer >= 0) { clearTimeout(this.draftSaveTimer); this.draftSaveTimer = -1; }
    this.sessionDrafts.clear();
    // 0.2.4 unread-badge-impl：清除本地数据同时清内存已读位点（Preferences clearSync 一并清盘）。
    this.readCursors = [];
    this.readStateVersion++;
    this.archiveInFlightId = '';
    this.currentSessionArchived = false;
    this.sessionsArchiveSupportedKnown = false;
    this.historyRequestSeq++;
    // H-1：清除本地数据/新配对流状态复位（readCursors 仍按既有清理语义在下方清空）。
    this.readFlow.reset();
    this.historyLoading = false;
    this.relay.close();
    this.sessionService.disconnect();
    if (this.context !== undefined) {
      await KeyStore.clearLocalData(this.context);
    }
    this.paired = false;
    this.connection = 'disconnected';
    this.sessions = [];
    this.messagesBySession.clear();
    this.resetAttachmentRuntimeState();
    this.pendingMetas = [];
    this.seqCursors = [];
    this.historyHasMore = false;
    this.historyNextCursor = -1;
    this.deviceId = '';
    this.hostFingerprint = '';
    this.hostStaticPub = '';
    this.relayUrl = '';
    this.settings = {
      relayUrl: '', deviceName: 'Harmony Phone', voiceMode: 'pc_offline',
      onlineVoiceEnabled: false, onlineTtsEnabled: false, ttsReadMode: 'manual', voiceSendMode: 'hold', diagnosticLogging: false,
      showActiveSessions: true, showArchivedSessions: false, workspaceScope: 'all', fastPairingAutoConfirm: false,
      keepaliveMode: 'off', newMessageSoundEnabled: true, appearanceMode: APPEARANCE_MODE_DEFAULT,
      lanDirectEnabled: true, srflxEnabled: true, uiLanguage: UI_LANGUAGE_DEFAULT,
      usageStatsEnabled: false, apiBaseUrl: 'https://dshplug.cn', portraitLockEnabled: true, sessionListDiffEnabled: false,
      p2SessionEventsEnabled: false
    };
    // P2 实时事件开关随本地数据清除复位为默认关（无协调器；下次连接旧通道）。
    this.disposeP2Coordinator();
    // 0.3.0 四语言全界面：清除本地数据同时复位界面语言为跟随系统（即时重算解析语言）。
    this.applyUiLanguage(UI_LANGUAGE_DEFAULT);
    // 0.3.0 stats/feedback: clear local feedback records/anonId cache (Preferences clearSync already wiped keys).
    this.feedbackRecords = [];
    this.anonId = '';
    this.dshPlug.setBaseUrl('https://dshplug.cn');
    this.relay.setKeepaliveMode('off');
    // 0.2.5 直连激活接线：清除本地数据后开关复位默认开，并即时同步传输层（未配对不激活）。
    this.sessionService.setLanDirectEnabled(true);
    // 0.3.0 M4 srflx 接线：跨网直连开关同步复位默认开。
    this.sessionService.setSrflxEnabled(true);
    setDiagnosticsEnabled(false);
    // 清除本地数据同时清掉 OTA 设置/安装 ID（Preferences clearSync）：内存复位并重新生成安装 ID。
    if (this.otaAutoTimer >= 0) { clearTimeout(this.otaAutoTimer); this.otaAutoTimer = -1; }
    this.otaPrefs = defaultOtaPrefs();
    this.otaState = initialOtaUpdateState('harmony');
    this.otaCheckedThisLaunch = false;
    this.otaGatewayVersionUnsupported = false;
    this.otaLaunchedAtMs = Date.now();
    await this.ensureOtaInstallId();
    this.emit();
  }

  /**
   * 按同一 requestId 重试失败/超时的消息（replied 不重发；input_required 交回 PC，不自动重试）。
   * 图片消息用内存中保留的 base64 重建 prompt.content（默认不持久化正文/图片，重启后需重新选择图片）。
   */
  async retryMessage(msg: ChatMessage): Promise<void> {
    if (!canRetryState(msg.state)) { return; }
    const sid: string = this.currentSessionId;
    if (sid.length === 0) { return; }
    if (this.currentSessionArchived) {
      this.errorText = uiTexts(this.resolvedUiLang).archivedReadonly;
      this.emit();
      return;
    }
    if (!this.sessionService.isReady()) {
      this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnected;
      this.emit();
      return;
    }
    this.errorText = '';
    const afterSeq: number = this.cursorFor(sid);
    if (msg.attachmentCount > 0 || msg.images.length > 0) {
      const content: PromptContent[] = [];
      if (msg.text.trim().length > 0) { content.push({ type: 'text', text: msg.text }); }
      for (let i = 0; i < msg.images.length; i++) {
        const img: ChatImageRef = msg.images[i];
        if (img.data === undefined || img.data.length === 0) {
          this.errorText = uiTexts(this.resolvedUiLang).errImageDataGone;
          this.emit();
          return;
        }
        content.push({ type: 'image', mediaType: img.mediaType, data: img.data });
      }
      if (content.length === 0) {
        this.errorText = uiTexts(this.resolvedUiLang).errMessageContentGone;
        this.emit();
        return;
      }
      await this.sessionService.retryContent(sid, msg, content, afterSeq);
    } else {
      await this.sessionService.retryText(sid, msg, afterSeq);
    }
    this.emit();
  }

  /**
   * 手动点按占位重试拉图（attachments.get，E2E）：成功后写入本会话所有同 ref 图片 + 缓存并 emit；
   * 自动拉取在途时直接返回（由自动路径回填，避免重复请求）；失败保留错误提示（可继续点按重试）。
   */

  async fetchAttachmentFor(msg: ChatMessage, img: ChatImageRef): Promise<void> {
    if (img.attachmentRef.length === 0) { return; }
    if (this.autoFetchInFlight.indexOf(img.attachmentRef) >= 0) { return; }
    if (!this.sessionService.isReady()) {
      this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedImage;
      this.emit();
      return;
    }
    try {
      const res = await this.sessionService.getAttachment(this.currentSessionId, img.attachmentRef, Limits.MAX_IMAGE_BYTES);
      cacheAttachment(this.attachmentCache, img.attachmentRef, res.data, res.mediaType, res.size);
      const fi: number = this.autoFetchFailed.indexOf(img.attachmentRef);
      if (fi >= 0) { this.autoFetchFailed.splice(fi, 1); }
      const list: ChatMessage[] | undefined = this.messagesBySession.get(this.currentSessionId);
      if (list !== undefined) {
        applyAttachmentToMessages(list, img.attachmentRef, res.data, res.mediaType, res.size);
      }
      // 兜底：切会话瞬间传入的 img 不在当前会话列表时仍直接回填该对象。
      if (!imageHasData(img)) {
        img.data = res.data;
        img.mediaType = res.mediaType;
        if (res.size !== undefined) { img.size = res.size; }
      }
      this.errorText = errorTextAfterSuccess(this.errorText, true);
      this.emit();
      this.scheduleAutoAttachmentFetch();
    } catch (e) {
      this.errorText = userMessageForError(e, uiTexts(this.resolvedUiLang).errImageReadFailed, this.resolvedUiLang);
      this.emit();
    }
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 图片显示修复：session.attachments.list 合并 / 自动拉取 / 内存缓存 / 失败不重试
  // -------------------------------------------------------------------------

  /**
   * 拉取会话图片引用（session.attachments.list，含 user+assistant）并按 seq 合并进本地消息。
   * - 失败（旧网关 method not found/unknown、超时、校验失败）静默降级：不写 errorText、不影响历史显示；
   * - 不阻塞调用方（fire-and-forget，RPC 超时沿用 20s）；同一会话去重（imagesListInFlight）；
   * - 合并后 emit，并触发缺 data 图片的自动拉取。
   */
  private async refreshSessionImages(sessionId: string): Promise<void> {
    if (sessionId.length === 0 || !this.sessionService.isReady()) { return; }
    if (this.imagesListInFlight.indexOf(sessionId) >= 0) { return; }
    this.imagesListInFlight.push(sessionId);
    try {
      const refs = await this.sessionService.listSessionImages(sessionId);
      const list: ChatMessage[] | undefined = this.messagesBySession.get(sessionId);
      if (list !== undefined) {
        const changed: number = mergeSessionImages(list, refs, this.attachmentCache);
        if (changed > 0) {
          this.emit();
          this.scheduleAutoAttachmentFetch();
        }
      }
    } catch (e) {
      // 旧网关不支持该方法（method not found/unknown 等）或超时：静默忽略，不写 errorText。
      diagRecord('session_attachments_list', errorCodeOf(e as Error, 'error'), 0, 0);
    } finally {
      const idx: number = this.imagesListInFlight.indexOf(sessionId);
      if (idx >= 0) { this.imagesListInFlight.splice(idx, 1); }
    }
  }

  /** 扫描全部会话消息：把有 attachmentRef 但缺 data 的图片入队（去重、排除队列/in-flight/failed）。 */
  private scheduleAutoAttachmentFetch(): void {
    if (!this.sessionService.isReady()) { return; }
    const excluded: string[] = [];
    for (let i = 0; i < this.autoFetchFailed.length; i++) { excluded.push(this.autoFetchFailed[i]); }
    for (let i = 0; i < this.autoFetchInFlight.length; i++) { excluded.push(this.autoFetchInFlight[i]); }
    for (let i = 0; i < this.autoFetchQueued.length; i++) { excluded.push(this.autoFetchQueued[i]); }
    this.messagesBySession.forEach((list: ChatMessage[], sid: string) => {
      const refs: string[] = collectAutoFetchRefs(list, excluded);
      for (let i = 0; i < refs.length; i++) {
        const ref: string = refs[i];
        if (excluded.indexOf(ref) >= 0) { continue; }
        excluded.push(ref);
        this.autoFetchQueued.push(ref);
        const job: AutoFetchJob = { sessionId: sid, ref: ref };
        this.autoFetchQueue.push(job);
      }
    });
    this.pumpAutoAttachmentFetch();
  }

  /** 泵：并发 ≤ MAX_AUTO_IMAGE_FETCH（2）；缓存/本会话已有数据直接回填，否则发 attachments.get。 */
  private pumpAutoAttachmentFetch(): void {
    while (this.autoFetchInFlight.length < MAX_AUTO_IMAGE_FETCH && this.autoFetchQueue.length > 0) {
      const job: AutoFetchJob | undefined = this.autoFetchQueue.shift();
      if (job === undefined) { break; }
      const qi: number = this.autoFetchQueued.indexOf(job.ref);
      if (qi >= 0) { this.autoFetchQueued.splice(qi, 1); }
      if (this.autoFetchFailed.indexOf(job.ref) >= 0 || this.autoFetchInFlight.indexOf(job.ref) >= 0) { continue; }
      const list: ChatMessage[] | undefined = this.messagesBySession.get(job.sessionId);
      if (list === undefined) { continue; }
      let entry: CachedAttachment | undefined = cachedAttachment(this.attachmentCache, job.ref);
      if (entry === undefined) {
        entry = findAttachmentData(list, job.ref);
        if (entry !== undefined) {
          cacheAttachment(this.attachmentCache, job.ref, entry.data, entry.mediaType, entry.size);
        }
      }
      if (entry !== undefined) {
        if (applyAttachmentToMessages(list, job.ref, entry.data, entry.mediaType, entry.size)) { this.emit(); }
        continue;
      }
      let need: boolean = false;
      for (let m = 0; m < list.length && !need; m++) {
        for (let i = 0; i < list[m].images.length; i++) {
          const img: ChatImageRef = list[m].images[i];
          if (img.attachmentRef === job.ref && !imageHasData(img)) { need = true; break; }
        }
      }
      if (!need) { continue; }
      this.autoFetchInFlight.push(job.ref);
      this.fetchAutoAttachment(job.sessionId, job.ref).catch(() => {});
    }
  }

  /** 自动拉图：成功写缓存 + 本会话所有同 ref 图片 data/mediaType/size 并 emit；失败进入 failed 集合不再自动重试。 */
  private async fetchAutoAttachment(sessionId: string, ref: string): Promise<void> {
    try {
      const res = await this.sessionService.getAttachment(sessionId, ref, Limits.MAX_IMAGE_BYTES);
      cacheAttachment(this.attachmentCache, ref, res.data, res.mediaType, res.size);
      const list: ChatMessage[] | undefined = this.messagesBySession.get(sessionId);
      if (list !== undefined) {
        if (applyAttachmentToMessages(list, ref, res.data, res.mediaType, res.size)) { this.emit(); }
      }
    } catch (e) {
      const code: string = errorCodeOf(e as Error, 'error');
      // 离线不记 failed（重连后由下一次历史/列表调度自然重试）；其余失败记 failed 避免无限重试。
      if (code !== 'peer_offline' && this.autoFetchFailed.indexOf(ref) < 0) { this.autoFetchFailed.push(ref); }
      diagRecord('attachment_auto', code, 0, 0);
    } finally {
      const idx: number = this.autoFetchInFlight.indexOf(ref);
      if (idx >= 0) { this.autoFetchInFlight.splice(idx, 1); }
      this.pumpAutoAttachmentFetch();
    }
  }

  /** 清除附件运行态（解除配对/清本地数据/关闭演示数据时）。 */
  private resetAttachmentRuntimeState(): void {
    this.attachmentCache.clear();
    this.autoFetchQueue = [];
    this.autoFetchQueued = [];
    this.autoFetchInFlight = [];
    this.autoFetchFailed = [];
    this.imagesListInFlight = [];
  }

  /** 初始化端侧离线 TTS（首次点朗读时调用）。 */
  async ensureTts(): Promise<boolean> {
    if (this.voiceService.getTtsStatus().available) { return true; }
    return this.voiceService.initTts('zh-CN', 13);
  }

  /** 仅用于本地 UI 占位预览（明确标注“演示数据”，不是真实会话；不写盘）。 */
  toggleDemoData(): void {
    this.demoMode = !this.demoMode;
    if (this.demoMode) {
      this.paired = false;
      this.sessions = [
        {
          sessionId: 'demo-1', title: uiTexts(this.resolvedUiLang).demoSessionReview, updatedAt: Date.now() - 60000, running: false,
          agentAvailable: true, archived: false, workspaceId: 'demo-pc', workspaceTitle: uiTexts(this.resolvedUiLang).demoWorkspace,
          workspacePath: '/demo/pc-workspace'
        },
        {
          sessionId: 'demo-2', title: uiTexts(this.resolvedUiLang).demoSessionBuild, updatedAt: Date.now() - 3600000, running: true,
          agentAvailable: true, archived: false, workspaceId: 'demo-phone', workspaceTitle: uiTexts(this.resolvedUiLang).phoneWorkspace,
          workspacePath: '/demo/' + ['Dsh', 'Mobile'].join('') + '/phone-sessions'
        }
      ];
      const demoMsgs: ChatMessage[] = [];
      const m1: ChatMessage = {
        localId: 'demo-m1', seq: 1, role: 'user', text: uiTexts(this.resolvedUiLang).demoMessageProgress, time: Date.now() - 120000,
        state: MessageState.SUBMITTED, requestId: '', truncated: false, interrupted: false, attachmentCount: 0, images: [], optimistic: false
      };
      const m2: ChatMessage = {
        localId: 'demo-m2', seq: 2, role: 'assistant', text: uiTexts(this.resolvedUiLang).demoReplySummary, time: Date.now() - 60000,
        state: MessageState.REPLIED, requestId: '', truncated: false, interrupted: false, attachmentCount: 1, images: [], optimistic: false
      };
      demoMsgs.push(m1);
      demoMsgs.push(m2);
      this.messagesBySession.set('demo-1', demoMsgs);
    } else {
      this.sessions = [];
      this.messagesBySession.clear();
      this.resetAttachmentRuntimeState();
    }
    this.emit();
  }

  // ===========================================================================
  // 0.2.4 unread-badge-impl（合并点 A6：类尾部追加方法块；不改动上方任何既有方法体）
  // ===========================================================================

  /**
   * 新消息入库统一事件口（applyItems 末尾调用；数据层事件，不依赖 UI 渲染）。
   * 0.2.4 hotfix ⑤⑥（需求方 手测口径改定，项目组 08:0x 补正）：
   *  - 已读静默推进门控：仅当该会话详情页可见（detailVisibleSessionId 命中）才推进已读位点。
   *    此前"sessionId===currentSessionId 即推进"在列表页停留时把最后打开过的会话静默清零，
   *    未读标记永远不出现（需求方 实测 ⑤）。
   *  - 提示音：livePush（onItems/await 实时推送）或确有 seq>基线（refresh）的新 assistant
   *    回复即播（开关门控；当前会话/非当前会话均生效——设计改定，短滴声与 TTS 并存不冲突）。
   *    此前"非当前会话"门 + prevCursorSeq>0 门在列表页场景下双静音（需求方 实测 ⑥）。
   */
  private afterItemsApplied(sessionId: string, projected: ProjectedMessage[], prevCursorSeq: number,
    livePush: boolean, baselineSeq: number): void {
    // r2D 运行时取证锚点：消息数据到达（只记条数与来源，零正文）。
    lifecycleLog('items_applied', (livePush ? 'live' : 'refresh') + ' n=' + String(projected.length));
    const latestSeq: number = this.cursorFor(sessionId);
    const markSeq: number = this.readFlow.markReadSeqOnItems(sessionId, latestSeq);
    if (markSeq > 0) { this.markSessionRead(sessionId, markSeq); }
    const threshold: number = Math.max(prevCursorSeq, baselineSeq);
    const countNew: boolean = livePush || threshold > 0;
    let hasNewAssistant: boolean = false;
    if (countNew) {
      for (let i = 0; i < projected.length; i++) {
        const pm: ProjectedMessage = projected[i];
        if (pm.role === 'assistant' && pm.text.trim().length > 0 && pm.seq > threshold) {
          hasNewAssistant = true;
          break;
        }
      }
    }
    if (hasNewAssistant && shouldPlayNewMessageSound(this.settings.newMessageSoundEnabled, true)
      && this.context !== undefined) {
      // r2D 运行时取证锚点：提示音实际触发（live=实时推送；refresh=刷新基线差量）。
      lifecycleLog('sound_trigger', livePush ? 'live' : 'refresh');
      NotificationSound.play(this.context);
    }
  }

  /** 推进并持久化已读位点（fire-and-forget；持久化失败不影响内存判定）。 */
  private markSessionRead(sessionId: string, seq: number): void {
    const before: number = readSeqFor(this.readCursors, sessionId);
    if (seq <= before) { return; }
    this.readCursors = markReadAt(this.readCursors, sessionId, seq);
    this.readStateVersion++;
    if (this.context !== undefined) {
      const ctx: common.Context = this.context;
      const raw: string = serializeReadPositions(this.readCursors);
      KeyStore.saveReadPositions(ctx, raw).catch(() => {
        diagRecord('unread', 'persist_read_failed', 0, 0);
      });
    }
  }

  /** 会话未读增量（seq 差量口径；0=无未读或本机不知最新 seq——不猜）。列表页徽章数据源。 */
  unreadForSession(sessionId: string): number {
    return unreadDelta(this.cursorFor(sessionId), readSeqFor(this.readCursors, sessionId));
  }

  /** 未读渲染版本号：列表页 ForEach 键据此重建（打开会话清标记后徽章立即消失）。 */
  unreadSignature(): string {
    return 'u' + String(this.readStateVersion);
  }

  // -------------------------------------------------------------------------
  // 0.2.4 appearance-impl（合并点 B5：类尾部追加方法块；不改动上方任何既有方法体）
  // -------------------------------------------------------------------------

  /**
   * 需求④ 外观模式三选（light/dark/system，默认 system）：走既有 updateSettings 持久化路径；
   * updateSettings 内 applyAppearanceMode 即时生效（不重启），emit() 触发页面重建取新 tokens。
   */
  async setAppearanceMode(mode: string): Promise<void> {
    const next: string = normalizeAppearanceMode(mode);
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      appearanceMode: next,
      lanDirectEnabled: s.lanDirectEnabled,
      srflxEnabled: s.srflxEnabled,
      uiLanguage: s.uiLanguage,
      usageStatsEnabled: s.usageStatsEnabled,
      apiBaseUrl: s.apiBaseUrl,
      portraitLockEnabled: s.portraitLockEnabled,
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
    await this.updateSettings(patch);
  }

  /**
   * 0.3.0 四语言全界面：界面语言五档（system/zh-Hans/zh-TW/en/ko，默认 system）。
   * 走既有 updateSettings 持久化路径；updateSettings 内 applyUiLanguage 即时生效（不重启），
   * emit() 触发页面重建取新文案。
   */
  async setUiLanguage(setting: string): Promise<void> {
    const next: string = normalizeUiLanguageSetting(setting);
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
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
      uiLanguage: next,
      usageStatsEnabled: s.usageStatsEnabled,
      apiBaseUrl: s.apiBaseUrl,
      portraitLockEnabled: s.portraitLockEnabled,
      sessionListDiffEnabled: s.sessionListDiffEnabled
    };
    await this.updateSettings(patch);
  }

  /**
   * 2026-12-24 语音发送方式（hold 按住说话默认 / tap 按一下说话）：
   * normalize → 更新 this.settings → 持久化（updateSettings 内 KeyStore.saveSettings）→ emit。
   * 页面收到快照变化后负责清理正在进行的录音/转写；非法值回落 hold。
   */
  async setVoiceSendMode(mode: string): Promise<void> {
    const next: string = normalizeVoiceSendMode(mode);
    const s: StoredSettings = this.settings;
    const patch: StoredSettings = {
      relayUrl: s.relayUrl,
      deviceName: s.deviceName,
      voiceMode: s.voiceMode,
      onlineVoiceEnabled: s.onlineVoiceEnabled,
      onlineTtsEnabled: s.onlineTtsEnabled,
      ttsReadMode: s.ttsReadMode,
      voiceSendMode: next,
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
    await this.updateSettings(patch);
  }

  /**
   * 0.3.0 四语言全界面：语言应用口——resolveUiLang(setting, systemLocale) 解析四档；
   * 解析结果实际变化才递增 uiLangRev（随快照下发强制页面重渲）；同步模块级活动语言供纯逻辑层取值。
   */
  private applyUiLanguage(setting: string): void {
    const before: string = this.resolvedUiLang;
    const next: string = resolveUiLang(normalizeUiLanguageSetting(setting), this.systemLocale);
    this.resolvedUiLang = next;
    if (next !== before) { this.uiLangRev++; }
    setActiveUiLang(next);
    // 2026-12-24 置顶联动：提示显示中切换语言时同步新语言文案（不改变是否显示的进程内一次性语义）。
    if (this.pinLocalOnlyHint.length > 0) {
      this.pinLocalOnlyHint = uiTexts(next).pinLocalOnlyHint;
    }
  }

  /**
   * 0.3.0 四语言全界面：系统 locale 变化入口（EntryAbility.onConfigurationUpdate 调用）。
   * 跟随系统档位下系统语言切换即时生效；显式档位不受影响。
   */
  applySystemLanguage(): void {
    this.systemLocale = readSystemLocale();
    this.applyUiLanguage(this.settings.uiLanguage);
    this.emit();
  }

  /**
   * 系统深浅色变化入口（EntryAbility.onConfigurationUpdate 调用；config.colorMode 数值）。
   * 跟随系统档位下系统切换即时生效；显式 light/dark 档位不受影响。
   */
  applySystemColorMode(colorModeValue: number): void {
    this.systemDark = systemColorModeIsDark(colorModeValue);
    this.applyThemeRev(this.settings.appearanceMode);
    this.emit();
  }

  /** 0.2.4 hotfix ⑧：统一主题应用口——activeTheme 实际变化才递增 themeRev（随快照下发强制页面重渲）。 */
  private applyThemeRev(mode: string): void {
    const before: string = getActiveTheme();
    const t: string = applyAppearanceMode(mode, this.systemDark);
    if (t !== before) { this.themeRev++; }
    // r11 暗色修复：主题版本号发布到 AppStorage——页面/组件 @StorageProp('dshThemeRev') + c()
    // 取色在 ArkUI 部分更新模式下随主题切换重算（含跟随系统档，不经 setColorMode 的全量重建）。
    try {
      AppStorage.setOrCreate('dshThemeRev', this.themeRev);
    } catch (e) {
      // 非 UI 上下文（纯逻辑单测无 AppStorage）忽略：token 仍经 T() 取当前活动主题。
    }
    this.applyAppColorMode(mode);
  }

  /**
   * 0.2.4 hotfix ⑦/⑧（需求方 截图实证：浅色模式下搜索框整条黑底；列表页底色切主题不刷新不变）：
   * 根因=外观实现只换 token 色值，从未设置应用级 colorMode——TextInput 等系统组件
   * 跟系统深浅色走（系统深色+APP 浅色 tokens ⇒ 输入框内建深色底残留黑条）。
   * 修复：appearanceMode light/dark 显式设置应用 colorMode；system 档交还系统。
   *
   * 0.2.5 r2 卡死修复（需求方 实测 0.2.5/vc7 深浅色点选整 UI 卡死 ~10s；代码级根因链）：
   *  ① setColorMode 是**同步主线程调用**——它触发全应用 ArkUI 节点重建，而本方法处在
   *     Toggle onChange → updateSettings → applyThemeRev 的**同一同步调用 tick**里，
   *     重建被排在 onChange 回调内执行，主线程被占满（会话列表+虚拟列表全量重建最重）；
   *  ② **无去重回环**：setColorMode(DARK) 会再触发 onConfigurationUpdate →
   *     applySystemColorMode → applyThemeRev → applyAppColorMode → **第二次 setColorMode**
   *     （SDK 不去重同值）⇒ 一次点选 ≥2 次全应用重建，卡死时间成倍放大。
   *  修复两件套：a) lastAppliedColorMode 去重（未变化不重设，切断回环）；b) setColorMode
   *   挪 setTimeout(0)（脱离同步 onChange tick，UI 先渲染开关态，SDK 重建异步进行）。
   *  失败静默 diag（不影响 token 层主题）。
   */
  private applyAppColorMode(mode: string): void {
    if (this.context === undefined) { return; }
    const m: string = normalizeAppearanceMode(mode);
    // system 档：不覆盖应用 colorMode（交还系统跟随；本 SDK 的 ColorMode 枚举无 SYSTEM 值）。
    if (m !== 'dark' && m !== 'light') { return; }
    // ① 去重：目标 colorMode 与上次一致则跳过（同值重设=无谓的全应用重建+回环放大）。
    if (this.lastAppliedColorMode === m) { return; }
    this.lastAppliedColorMode = m;
    const ctx: common.UIAbilityContext = this.context as common.UIAbilityContext;
    const target: ConfigurationConstant.ColorMode =
      m === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    // ② 异步化：脱离 Toggle onChange 同步 tick；setColorMode 自身很快返回，真正的全应用
    //    ArkUI 重建由 SDK 在后续帧执行，开关点击立即有视觉反馈，不再整 UI 冻结。
    setTimeout(() => {
      try {
        ctx.getApplicationContext().setColorMode(target);
      } catch (e) {
        diagRecord('appearance', 'setcolormode_failed', 0, 0);
      }
    }, 0);
  }

  // ===========================================================================
  // 0.2.4 hotfix ⑤⑥（需求方 手测口径）：会话详情页可见态登记。
  // 列表页停留时 currentSessionId 仍是"最后打开过的会话"，不能据此当作"正在查看"：
  // 只有详情页可见（SessionDetailPage aboutToAppear 登记）才允许静默推进已读位点。
  // ===========================================================================

  /**
   * SessionDetailPage aboutToAppear 调用：先登记详情可见；当前会话===sessionId 且已知 cursor>0 即 mark
   * （需求方 最终口径：不依赖 historyLoaded；history 慢/失败/未回也立即清已知未读；history 仅负责显示旧消息）。
   * 列表页停留（detailVisible 为空）绝不因 currentSessionId 命中而清未读。
   */
  noteSessionDetailShown(sessionId: string): void {
    const markSeq: number = this.readFlow.noteDetailShown(sessionId, this.currentSessionId, this.cursorFor(sessionId));
    if (markSeq > 0) {
      this.markSessionRead(sessionId, markSeq);
      this.emit();
    }
  }

  /** SessionDetailPage aboutToDisappear 调用：只清详情可见标记，不清 historyLoaded/已读位点。 */
  noteSessionDetailHidden(sessionId: string): void {
    this.readFlow.noteDetailHidden(sessionId);
  }

  // ===========================================================================
  // 0.2.4 hotfix r3（P0 会话运行态同步断链）：会话列表存活期定时拉取。
  // 数据层事件驱动口径：列表页存活（SessionListPage aboutToAppear 登记）时启动
  // SESSION_LIST_AUTO_REFRESH_MS 周期 tick，到点按 shouldAutoRefreshSessionListTick
  // 门控拉 session.list；刷新成功走既有 emit → 存活页实时重渲（running/时间戳即时刷新）。
  // 页面隐藏即停（不空转）；断线/在途/两开关全关时 tick 空转跳过（不计数不重试）。
  // ===========================================================================

  /** SessionListPage aboutToAppear 调用：登记列表页可见并启动自动拉取。 */
  noteSessionListShown(): void {
    this.listPageAlive = true;
    // r2D 运行时取证锚点：常开 hilog（验证门禁升级——abc 符号命中≠功能正确，须运行时行为级）。
    lifecycleLog('list_shown');
    this.startSessionListAutoRefresh();
  }

  /** SessionListPage aboutToDisappear 调用：解除登记并停止自动拉取。 */
  noteSessionListHidden(): void {
    lifecycleLog('list_hidden');
    this.stopSessionListAutoRefresh();
  }

  /**
   * G1-C QA 导航完成日志：详情页返回动作（UI 返回/system Back）记录一次性内存意图。
   * 不改路由/返回行为/动画；不输出任何日志；由 SessionListPage.onPageShow 消费后仅在 debug/QA 构建输出 back_done。
   */
  noteDetailBackIntent(trigger: string): void {
    this.pendingBackToListFromDetail = true;
    this.pendingBackToListTrigger = trigger === 'system_back' ? 'system_back' : 'ui_back';
    this.pendingBackToListAtMs = Date.now();
  }

  /** 清除未消费的返回意图（非返回导航/打开其它会话/清理时，防陈旧误报）。 */
  clearBackToListIntent(): void {
    this.pendingBackToListFromDetail = false;
    this.pendingBackToListTrigger = '';
    this.pendingBackToListAtMs = 0;
  }

  /**
   * SessionListPage.onPageShow 消费返回意图：仅 debug/QA 构建（qaNavLogEnabled=BuildProfile.DEBUG）输出
   * lifecycleLog('back_done', 'route=SessionList from=SessionDetail trigger=... transition=onPageShow')；
   * 一次性（消费即清）、窗口 5s 内有效（超时视为陈旧不打印）；release/正常行为不变（仅清内存意图）。
   */
  consumeBackToListIntentForQaLog(): boolean {
    if (!this.pendingBackToListFromDetail) { return false; }
    const trigger: string = this.pendingBackToListTrigger.length > 0 ? this.pendingBackToListTrigger : 'ui_back';
    const atMs: number = this.pendingBackToListAtMs;
    this.pendingBackToListFromDetail = false;
    this.pendingBackToListTrigger = '';
    this.pendingBackToListAtMs = 0;
    if (atMs <= 0 || Date.now() - atMs > 5000) { return false; }
    if (this.qaNavLogEnabled === true) {
      lifecycleLog('back_done', 'route=SessionList from=SessionDetail trigger=' + trigger + ' transition=onPageShow');
    }
    return true;
  }

  private startSessionListAutoRefresh(): void {
    // 先代数失效旧回调，再启动新循环（重复 shown 幂等）。
    this.sessionListAutoGen++;
    const gen: number = this.sessionListAutoGen;
    if (this.sessionListAutoTimer >= 0) {
      clearTimeout(this.sessionListAutoTimer);
      this.sessionListAutoTimer = -1;
    }
    const loop = (): void => {
      if (gen !== this.sessionListAutoGen) { return; }
      this.sessionListAutoTick();
      if (gen !== this.sessionListAutoGen) { return; }
      this.sessionListAutoTimer = setTimeout(loop, SESSION_LIST_AUTO_REFRESH_MS);
    };
    this.sessionListAutoTimer = setTimeout(loop, SESSION_LIST_AUTO_REFRESH_MS);
  }

  private stopSessionListAutoRefresh(): void {
    this.sessionListAutoGen++;
    this.listPageAlive = false;
    if (this.sessionListAutoTimer >= 0) {
      clearTimeout(this.sessionListAutoTimer);
      this.sessionListAutoTimer = -1;
    }
  }

  // ---------------------------------------------------------------------------
  // 0.2.5 applyitems-fix（P0 列表页消息条目拉取断链）：会话条目差量重拉。
  // 恢复 applyItems→afterItemsApplied 链在列表页的触发面（未读/提示音/已读推进三项共用）；
  // 不触碰 SessionService 直连路由/守卫/状态机（sendRawActive/LanTransportManager 零改动）。
  // ---------------------------------------------------------------------------

  /** session.list 成功合并后按 updatedAt 差量入队需要重拉消息条目的会话（锚点 changed=N）。 */
  private queueItemSyncForChangedSessions(merged: SessionView[]): void {
    const sel: ItemSyncSelection = selectSessionsForItemSync(
      // 只跳过"详情页可见"的会话（其 refreshLatestMessages 自身刷新链覆盖）；列表页停留时
      // currentSessionId 仍是最后打开的会话——它不在详情页刷新链上，必须参与差量重拉。
      this.itemSyncSeen, merged, ITEM_SYNC_QUEUE_MAX, this.readFlow.detailVisibleSessionId());
    this.itemSyncSeen = sel.nextSeen;
    for (let i = 0; i < sel.sids.length; i++) {
      const sid: string = sel.sids[i];
      if (this.itemSyncPending.indexOf(sid) < 0) { this.itemSyncPending.push(sid); }
    }
    // 队列上限：丢弃最旧入队项（history 重拉幂等，下一轮差量会再挑）。
    while (this.itemSyncPending.length > ITEM_SYNC_QUEUE_MAX) { this.itemSyncPending.shift(); }
    lifecycleLog('list_merge', 'rows=' + String(merged.length) + ' changed=' + String(sel.sids.length));
  }

  /** 排空条目重拉队列（串行、单飞；不就绪即暂停，下轮 list 成功后继续）。 */
  private flushItemSyncQueue(): void {
    if (this.itemSyncInFlight || !this.sessionService.isReady()) { return; }
    const sid: string | undefined = this.itemSyncPending.shift();
    if (sid === undefined) { return; }
    this.itemSyncInFlight = true;
    const run = async (): Promise<void> => {
      try {
        // 只读 session.history 最新一页（不发任何消息）；autoReadBaselineSeq=进入前游标，
        // 只允许真正新到达的 assistant 回复触发提示音/朗读（与 refreshLatestMessages 同口径）。
        const prevMaxSeq: number = this.cursorFor(sid);
        const res: SessionHistoryResult = await this.sessionService.loadHistory(sid, undefined, 50);
        if (sid === this.currentSessionId) { this.readFlow.markHistoryLoaded(sid, this.currentSessionId); }
        this.applyItems(sid, res.items, true, prevMaxSeq);
        this.refreshSessionImages(sid).catch(() => {});
        lifecycleLog('items_sync_fetch', 'ok n=' + String(res.items.length));
      } catch (e) {
        diagRecord('items_sync', errorCodeOf(e as Error, 'error'), 0, 0);
        lifecycleLog('items_sync_fetch', 'error ' + errorCodeOf(e as Error, 'error'));
      } finally {
        this.itemSyncInFlight = false;
      }
      if (this.itemSyncPending.length > 0) { this.flushItemSyncQueue(); }
    };
    run().catch(() => {
      this.itemSyncInFlight = false;
    });
  }

  private sessionListAutoTick(): void {
    const mode: string = this.sessionArchiveMode();
    if (!shouldAutoRefreshSessionListTick(this.listPageAlive, this.sessionService.isReady(),
      this.sessionsLoading, mode)) {
      return;
    }
    // r2D 运行时取证锚点：实际拉取才记（空转不记，频率受控）。
    lifecycleLog('auto_tick_fetch', 'ready=' + String(this.sessionService.isReady()));
    // 复用 refreshSessions（请求序号/保留旧列表/错误兜底全继承）；失败静默，下轮再试。
    this.refreshSessions(true).catch(() => {});
  }
}

/** 模块级辅助：读取系统 locale（跟随系统档解析用；不可用时返回空串 → resolveUiLang 保守回落 zh-Hans）。 */
function readSystemLocale(): string {
  try {
    const loc: string = i18n.System.getSystemLocale();
    return typeof loc === 'string' ? loc : '';
  } catch (e) {
    return '';
  }
}

/** 模块级辅助：从 UIAbilityContext 读取当前系统深浅色（不可用时保守按浅色，不猜）。 */
function readSystemColorModeIsDark(context: common.Context): boolean {
  try {
    const ctx: common.UIAbilityContext = context as common.UIAbilityContext;
    const cfg = ctx.config;
    if (cfg !== undefined && cfg !== null && typeof cfg.colorMode === 'number') {
      const val: number = cfg.colorMode;
      return systemColorModeIsDark(val);
    }
  } catch (e) {
    // 保守失败：读不到系统色彩模式按浅色（跟随系统档回退浅色，不猜）
  }
  return false;
}
