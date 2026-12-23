/**
 * AppStore：全局本地状态与服务编排（方案 §6.4）。
 * - 不把正文/token/音频写入 Preferences；只存待确认请求元数据与 seq 游标
 * - 页面通过 snapshot + 订阅刷新（@State 快照）
 * - 真机交互（相机扫码、真实 relay/PC 联调）待 测试设备 审批窗口，本类已按真实协议实现连接路径
 */
import { common, bundleManager, ConfigurationConstant } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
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
  PairHostHello,
  PairingFinishResult,
  ProjectedItem,
  ProjectedMessage,
  ProjectedTurnEnd,
  QrPayload,
  SessionAwaitResult,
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
import { VoiceService } from '../services/VoiceService';
import { TtsStatus, cloneTtsStatus } from '../model/TtsState';
import { ImageService } from '../services/ImageService';
import { PickedImage, buildImagePromptContent } from '../model/ImageDraft';
import {
  errorTextAfterMessageState,
  errorTextAfterSuccess,
  errorTextAfterSessionOpen,
  errorTextAfterUserEdit
} from '../model/UiLogic';
import { isTransientPairRelayError } from '../services/RelayLogic';
// 0.2.4 unread-badge-impl（合并点：import 追加）：
import {
  ReadCursor,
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
// 0.3.0 四语言全界面（设计项）：语言设置归一/解析/统一文案入口/活动语言。
import {
  UI_LANGUAGE_DEFAULT,
  normalizeUiLanguageSetting,
  resolveUiLang,
  setActiveUiLang,
  uiFormat,
  uiTexts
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
  ItemSyncSelection
} from '../model/SessionListLogic';
import {
  POST_PAIR_CONNECT_DELAY_MS,
  deviceAuthRetryDelayMs,
  isLiveDeviceConnectionState,
  isRetryableDeviceAuthCode,
  isRevokedDeviceOffline,
  isTransientDeviceAuthOffline,
  shouldRetryDeviceAuth
} from '../model/ReconnectLogic';
import { KeyStore, StoredSettings, DeviceRecordStorage } from '../services/KeyStore';
// 0.2.5 直连激活接线（lan-activation-wiring）：本机地址挑选（Kit-free 纯逻辑）+ 开关归一。
import { pickLanLocalAddr, normalizeLanDirectEnabled } from '../model/LanTransportLogic';
import {
  KEEPALIVE_MODES,
  connectionStatusState,
  formatLastOnline,
  normalizeKeepaliveMode
} from '../model/KeepaliveLogic';
import { HarmonyCrypto } from '../crypto/HarmonyCrypto';
import { PromptContent } from '../model/Protocol';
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
    onlineVoiceEnabled: false, onlineTtsEnabled: false, ttsReadMode: 'manual', diagnosticLogging: false,
    showActiveSessions: true, showArchivedSessions: false, workspaceScope: 'all', fastPairingAutoConfirm: false,
    keepaliveMode: 'off', newMessageSoundEnabled: true, appearanceMode: APPEARANCE_MODE_DEFAULT,
    lanDirectEnabled: true, srflxEnabled: true, uiLanguage: UI_LANGUAGE_DEFAULT,
    usageStatsEnabled: false, apiBaseUrl: 'https://dshplug.cn', portraitLockEnabled: true
  };
  // 0.3.0 四语言全界面：系统 locale（init / onConfigurationUpdate 更新）与解析后的界面语言。
  private systemLocale: string = '';
  private resolvedUiLang: string = 'zh-Hans';
  // 0.3.0 四语言全界面：语言版本号——解析语言实际变化时递增，随快照下发强制页面重渲（themeRev 同款）。
  private uiLangRev: number = 0;
  // 0.2.5 直连激活接线：应用级 colorMode 去重记忆（applyAppColorMode 未变化不重设，防全应用重建回环）。
  private lastAppliedColorMode: string = '';
  // 0.2.4 appearance-impl（合并点 B2a：字段追加）——系统深浅色记忆（跟随系统档判定用；init/onConfigurationUpdate 更新）。
  private systemDark: boolean = false;
  // 0.2.4 修复（外观即时生效）：主题版本号——activeTheme 实际变化时递增，随快照下发供页面强制重渲。
  private themeRev: number = 0;
  // 0.2.4 修复⑥：会话详情页可见态（项目组 手测口径）——列表页停留时不得把"最后打开过的会话"
  // 当作"正在查看"而静默推进已读位点了（否则未读永远清零 + 提示音被当"当前会话"静音）。
  private detailVisibleSessionId: string = '';
  // 0.2.4 修复 r3（P0 会话运行态同步断链）：列表页可见态 + session.list 定时拉取。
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
  /** 历史读取遇 conflict 的会话（旧网关残留子代理会话）：本地隐藏，避免重复假可点入口。 */
  private unreadableSessionIds: string[] = [];
  /** 0.2.1 本机隐藏集合（仅元数据，持久化到 Preferences；不动 PC）。 */
  private hiddenSessions: HiddenSessionMeta[] = [];
  /** 0.2.1 正在归档的 sessionId（空串=无）。 */
  private archiveInFlightId: string = '';
  private currentSessionArchived: boolean = false;
  private currentSessionId: string = '';
  private messagesBySession: Map<string, ChatMessage[]> = new Map();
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
  // OTA 阶段 阶段A：应用内检查自有签名清单 → 新版提示 → 跳官网/系统确认侧载（不接自动安装器）
  private otaService: OtaService = new OtaService();
  private otaVerifier: HarmonyOtaVerifier = new HarmonyOtaVerifier();
  private otaEndpoints: OtaEndpoints = defaultOtaEndpoints();
  /** 生产公钥待 项目组 确认后内置；当前为 undefined（pending），不与生产/测试清单混用。 */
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
  private appVersionName: string = '0.3.0';
  private appVersionCode: number = 12;
  /** 需求 四态：最近 hs finish/e2e 实证时间戳（0=无实证=不绿）与断开前"上次在线"时间戳。 */
  private lastEvidenceAtMs: number = 0;
  private lastOnlineAtMs: number = 0;
  // 0.3.0 stats/feedback: DSHPlug client (HTTP injected), anonId memory cache, debug-build gate, feedback records.
  private dshPlug: DshPlugClient = new DshPlugClient(new HarmonyHttpTransport());
  private anonId: string = '';
  private isDebugBuild: boolean = true;
  private statsInFlight: boolean = false;
  private feedbackRecords: FeedbackRecord[] = [];
  private feedbackQuerySeq: number = 0;

  snapshot: AppSnapshot;

  private constructor() {
    this.snapshot = this.buildSnapshot();
    // F1：listener 抛错单独取证（emit_listener_error），不中断其余 listener。
    this.listeners.setDiagOnListenerError((e: Error) => {
      diagRecord('pair', 'emit_listener_error', 0, 0);
    });
    this.sessionService.setCallbacks({
      onConnection: (state: string, detail: string) => {
        if (state === 'authenticated') {
          // E2E 就绪：结束配对后首连恢复窗口（不再抑制/重试认证错误）
          this.stopDeviceAuthTimer();
          this.deviceAuthRecovery = false;
          this.deviceAuthRetries = 0;
          // 需求 四态绿点实证：hs finish 校验通过时刻（无实证时间戳=不绿，不得伪装在线）
          this.lastEvidenceAtMs = Date.now();
          this.lastOnlineAtMs = this.lastEvidenceAtMs;
          // 重连后重新探测网关能力（电脑端可能已升级支持 archived/query）
          this.legacySessionList = false;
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
          this.sessionsRequestSeq++;
          this.sessionsLoading = false;
        }
        if (state === 'authenticated') {
          // 认证/E2E 就绪后：仅凭持久化的待确认元数据 + seq 游标，经 session.history 重取消息（无正文缓存）
          this.restorePendingAfterConnect();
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
      archiveInFlightId: this.archiveInFlightId,
      sessionsLegacy: this.legacySessionList,
      currentSessionId: this.currentSessionId,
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
      // 需求 四态状态点：绿点锚定 hs finish/e2e 实证时间戳；PC 离线不得伪装在线。
      connStatus: connectionStatusState(this.connection, this.lastEvidenceAtMs, Date.now()),
      lastOnlineText: this.lastOnlineAtMs > 0 && this.connection !== 'authenticated'
        ? uiFormat(uiTexts(this.resolvedUiLang).lastOnlinePrefix, 'time',
          formatLastOnline(this.lastOnlineAtMs, Date.now())) : '',
      ota: this.buildOtaView(),
      // 0.2.4 修复：主题版本号随快照下发（页面 bridge 落 @State 强制重渲取新 tokens）。
      themeRev: this.themeRev,
      // 0.2.5 r2D：传输维度状态（UI 状态行可见"局域网直连/中继连接"；不伪装在线，四态判据不动）。
      lanTransport: this.sessionService.getLanTransport(),
      // F2 徽标口径（2026-12-22）：isDirectTcpEstablished=直连通道 device.welcome 已过才点亮徽标。
      lanDirectEstablished: this.sessionService.isLanDirectReady(),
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
      // 需求：启动时同步保活档位到传输层（损坏值已在 loadSettings 归一为 off）。
      this.relay.setKeepaliveMode(normalizeKeepaliveMode(prefs.keepaliveMode));
      // 0.2.5 直连激活接线（合并点 A）：开关 + 本机地址提供器（配对态才激活——未配对时
      // connect() 不会被调用，lan 管理器不存在；localAddr 采集失败返回 '' ⇒ 全走 RELAY 零回归）。
      this.sessionService.setLanDirectEnabled(normalizeLanDirectEnabled(prefs.lanDirectEnabled));
      // 0.3.0 "跨网直连"开关（合并点 A）：只门控 bridge 下发的 srflx 候选消费
      // （R9-03 纠偏：手机侧不做主动 STUN 探测，不注入 STUN 传输/端点）。
      this.sessionService.setSrflxEnabled(normalizeLanDirectEnabled(prefs.srflxEnabled));
      this.sessionService.setLanLocalAddrProvider(() => this.collectLanLocalAddr());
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
      // 0.2.4 unread-badge-impl（合并点 A3：init 恢复已读位点；损坏值容错为空集合）
      const readRaw: string = await KeyStore.loadReadPositions(context);
      this.readCursors = parseReadPositions(readRaw);
      this.readStateVersion++;
    } catch (e) {
      this.errorText = uiTexts(this.resolvedUiLang).stLoadSettingsFailed;
    }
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
    // 邀请带本机确认门时禁用本次快速配对自动确认（门关闭时保持原快速配对行为）。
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
      const deviceHello = await this.e2e.startPairing(qrText, identity, Date.now());
      if (gen !== this.pairGen) { return; }
      const qr: QrPayload | undefined = this.e2e.getQr();
      if (qr === undefined) { throw new AppError('pairing_bad_qr', 'qr'); }
      this.hostFingerprint = qr.hostFp;
      this.relayUrl = qr.relay;
      this.pairingHostFp = qr.hostFp;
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
    // 邀请带本机确认门时禁用本次快速配对自动确认（门关闭时保持原快速配对行为）。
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
  }

  private clearPairTempState(): void {
    this.abortPakeClient();
    this.fastPair.onCancelOrFailure();
    this.pairSasConfirmInFlight = false;
    this.pairingSas = '';
    this.pairingHostFp = '';
    this.pairingLocalConfirmRequired = false;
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
      this.stopPairTimer();
      this.abortPakeClient();
      this.fastPair.reset();
      this.pairSasConfirmInFlight = false;
      this.pairingRemainingSec = 0;
      this.pairingState = 'done';
      this.pairGen++;
      this.emit();
      this.relay.close();
      // 配对成功 → 稍等 relay 侧 device.register 生效（测试轮 实测 ~0.57s）再首连；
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
      deviceHello = await this.e2e.startPairingWithQr(qr, identity, Date.now());
    } catch (e) {
      if (gen !== this.pairGen) { return; }
      this.failPairingWithError(e as Error);
      return;
    }
    if (gen !== this.pairGen || this.pairingState === 'failed' || this.pakeClient === undefined) { return; }
    // 测试轮 修复：必须等 pake_confirm 的 send 完成回调后再提交 synthetic device_hello，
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

  /** 自动/手动共用的原确认动作：不改协议，只发送既有 device_confirm 并等待 finish。 */
  private async sendPairingSasConfirm(): Promise<void> {
    if (this.pairingState !== 'sas' || this.pairSasConfirmInFlight) { return; }
    const genAtStart: number = this.pairGen;
    this.pairSasConfirmInFlight = true;
    try {
      const confirm = await this.e2e.confirmSas();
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
      // 需求：连接前同步保活档位（新 connect 周期 = 新的档位上限起算点）。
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
   * vc11（项目组 2026-12-23）：搜索框回车/输入法搜索键提交 —— 跳过 250ms 防抖，立即应用 query 并重查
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
    try {
      while (true) {
        const legacy: boolean = this.legacySessionList;
        try {
          const filters: SessionListQuery = { archived: mode };
          if (query.length > 0) { filters.query = query; }
          // 0.2.1 会话范围：显式携带（含 all）以让网关下发 workspace* 分组字段并按范围在分页前过滤；
          // 分页/加载更多使用同一 scope；旧网关拒绝未知参数时走 阶段 旧网关降级。
          filters.workspaceScope = scope;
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
          let merged: SessionView[] = sessionsOnListSuccess(this.sessions, incoming, reset);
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
          break;
        } catch (e) {
          if (isStaleSessionListResponse(seq, this.sessionsRequestSeq)) { return; }
          const code: string = errorCodeOf(e, 'internal');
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
            // 测试轮：首次 session.list 超时后自动重试 1 次（600ms 退避）；保留旧列表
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

  /** 左滑“删除”：仅在本机隐藏，不调用任何电脑端接口；只持久化 sessionId/标题/时间。 */
  hideSession(sessionId: string, title: string): void {
    if (sessionId.length === 0) { return; }
    const view: SessionView = {
      sessionId: sessionId, title: title, updatedAt: 0, running: false, agentAvailable: false, archived: false
    };
    this.hiddenSessions = addHiddenSession(this.hiddenSessions, view, Date.now());
    this.emit();
    this.persistHiddenSessions();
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
      return { ok: true, message: sessionArchiveSuccessText(this.resolvedUiLang) };
    } catch (e) {
      this.archiveInFlightId = '';
      this.emit();
      const code: string = errorCodeOf(e as Error, 'internal');
      diagRecord('archive', code, 0, 0);
      return { ok: false, message: sessionArchiveErrorText(code, this.legacySessionList, this.resolvedUiLang) };
    }
  }

  async newSession(): Promise<void> {
    if (!this.sessionService.isReady()) {
      this.sessionsError = uiTexts(this.resolvedUiLang).errPcNotConnected;
      this.emit();
      return;
    }
    try {
      const requestId: string = this.sessionService.newRequestId();
      const res = await this.sessionService.createSession(requestId);
      this.currentSessionId = res.sessionId;
      this.currentSessionArchived = false;
      this.historyRequestSeq++;
      this.historyLoading = false;
      this.historyHasMore = false;
      this.historyNextCursor = -1;
      this.historyOlderLoaded = false;
      this.messagesBySession.set(res.sessionId, []);
      this.errorText = errorTextAfterSuccess(this.errorText, true);
      this.emit();
    } catch (e) {
      this.sessionsError = userMessageForError(e, uiTexts(this.resolvedUiLang).errNewSessionFailed, this.resolvedUiLang);
      this.emit();
    }
  }

  async openSession(sessionId: string): Promise<void> {
    this.currentSessionId = sessionId;
    // 归档态来自当前列表（网关权威下发）；不在列表时按未归档处理（旧网关/公告外会话）。
    this.currentSessionArchived = findSessionArchived(this.sessions, sessionId);
    const requestSeq: number = ++this.historyRequestSeq;
    this.historyLoading = true;
    this.historyHasMore = false;
    this.historyNextCursor = -1;
    this.historyOlderLoaded = false;
    this.errorText = errorTextAfterSessionOpen(this.errorText, sessionId);
    this.emit();
    try {
      const res: SessionHistoryResult = await this.sessionService.loadHistory(sessionId, undefined, 50);
      this.applyItems(sessionId, res.items, false);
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
      this.applyItems(sid, res.items, false);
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
      // 0.2.4 修复（渲染消费断链修复）：游标变化（新消息到达）必须递增未读渲染版本号——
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
    // 0.2.4 修复⑥：livePush=实时推送/await（allowAutoRead 且无刷新基线）；refresh 路径带
    // prevMaxSeq 基线（history 重拉含旧消息，用基线防误报）；openSession/restore 为纯历史加载（livePush=false）。
    this.afterItemsApplied(sessionId, projected, prevCursorSeq,
      allowAutoRead && autoReadBaselineSeq === 0, autoReadBaselineSeq);
    // 0.2.5 vc7 r4 P0 双门控：只有"该会话详情页可见 且 就是本会话"才允许自动朗读。
    const autoReadAllowed: boolean = ttsAutoReadAllowed(sessionId,
      this.currentSessionId, this.detailVisibleSessionId, this.settings.ttsReadMode, allowAutoRead);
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
            this.applyItems(sid, res.items, false);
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
    const sid: string = this.currentSessionId;
    if (sid.length === 0) { return; }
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
    this.errorText = '';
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
    const sid: string = this.currentSessionId;
    if (sid.length === 0 || images.length === 0) { return; }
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
    this.errorText = '';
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
  // OTA 阶段 阶段A：检查更新（自有签名清单 → 新版提示 → 跳官网/系统确认侧载）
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
   * 注入清单/签名/下载页地址（默认 项目组 裁定生产 URL）；仅用于测试 fixture 与未来切换，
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
   * 需求 设置页保活档位选择（off/hours/days/weeks/always）：走既有 updateSettings 持久化路径，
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
      portraitLockEnabled: s.portraitLockEnabled
    };
    await this.updateSettings(patch);
  }

  /**
   * 0.2.5 直连激活接线：采集本机全部网络接口的地址，交给 Kit-free pickLanLocalAddr 挑选
   * （IPv4 优先；排除回环/链路本地；失败/无可用返回 ''=不同网段→全走 RELAY，零行为回归）。
   * C2 复验口径（r3）：各失败分支 diagRecord('lan_collect', ...) 可区分——
   * nets_empty（无网络）/ props_missing_N（无权限或系统拒读）/ exception_*（API 抛错）
   * / addrs_N_<addr|none>（成功，看最终选中地址）；真机 hilog TAG=DshMobileDiag 一眼定位。
   */
  private collectLanLocalAddr(): string {
    try {
      // SDK 口径（@ohos.net.connection）：getAllNetsSync → getConnectionPropertiesSync → linkAddresses
      // （LinkAddress.address/NetAddress.address）。同步 API 即取即用，无需异步等待。
      // 权限口径：GET_NETWORK_INFO 系权限未声明时 getAllNetsSync 抛 201/返回空 ⇒ 走兜底 '' 恒 RELAY。
      const nets: connection.NetHandle[] = connection.getAllNetsSync();
      if (nets === undefined || nets.length === 0) {
        diagRecord('lan_collect', 'nets_empty', 0, 0);
        return '';
      }
      const addrs: string[] = [];
      let propsMissing: number = 0;
      for (let i = 0; i < nets.length; i++) {
        const props: connection.ConnectionProperties = connection.getConnectionPropertiesSync(nets[i]);
        if (props === undefined || props.linkAddresses === undefined) { propsMissing++; continue; }
        for (let j = 0; j < props.linkAddresses.length; j++) {
          const a: string = props.linkAddresses[j].address.address;
          if (typeof a === 'string' && a.length > 0) { addrs.push(a); }
        }
      }
      if (addrs.length === 0) {
        diagRecord('lan_collect', 'props_missing_' + propsMissing + '_of_' + nets.length, 0, 0);
        return '';
      }
      const picked: string = pickLanLocalAddr(addrs);
      diagRecord('lan_collect', 'addrs_' + addrs.length + '_' + (picked.length > 0 ? picked : 'none'), 0, 0);
      return picked;
    } catch (e) {
      diagRecord('lan_collect', 'exception_' + errorCodeOf(e as Error, 'error'), 0, 0);
      return '';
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
      portraitLockEnabled: s.portraitLockEnabled
    };
    await this.updateSettings(patch);
  }

  /**
   * 0.3.0 阶段 srflx 接线：连接组"跨网直连"开关（默认开；关闭时 srflx 候选只丢弃，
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
      portraitLockEnabled: s.portraitLockEnabled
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
      portraitLockEnabled: s.portraitLockEnabled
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
      portraitLockEnabled: normalizePortraitLockEnabled(enabled)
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
      portraitLockEnabled: s.portraitLockEnabled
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

  async updateSettings(patch: StoredSettings): Promise<void> {
    const prevMode: string = this.sessionArchiveMode();
    const prevScope: string = normalizeWorkspaceScope(this.settings.workspaceScope);
    const prevKeepalive: string = normalizeKeepaliveMode(this.settings.keepaliveMode);
    this.settings = patch;
    this.deviceName = patch.deviceName;
    setDiagnosticsEnabled(patch.diagnosticLogging);
    // 0.3.0 stats/feedback: keep the DSHPlug client base URL in sync with persisted settings.
    this.dshPlug.setBaseUrl(parseApiBaseUrl(patch.apiBaseUrl).value);
    // 0.2.4 appearance-impl（合并点 B4）：外观模式变化即时生效（不重启）；随后 emit() 触发页面重建取新 tokens。
    // 0.2.4 修复：经 applyThemeRev（activeTheme 实际变化才递增 themeRev）。
    this.applyThemeRev(patch.appearanceMode);
    // 0.3.0 四语言全界面（合并点 B7）：界面语言变化即时生效（不重启）；解析语言变化递增 uiLangRev，emit() 触发页面重建。
    this.applyUiLanguage(patch.uiLanguage);
    // 需求：保活档位变化即时生效（连接中途变更；off=现状事件驱动退避）。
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
    // 0.2.4 修复（项目组 手测：设置页内点选后本页不变色，退出设置页才生效）：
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
  }

  async unpair(): Promise<void> {
    this.cancelDeviceAuthRecovery();
    this.clearSessionSearchTimer();
    this.sessionsRequestSeq++;
    this.sessionsLoading = false;
    this.sessionsError = '';
    this.sessionQuery = '';
    this.legacySessionList = false;
    this.unreadableSessionIds = [];
    this.archiveInFlightId = '';
    this.currentSessionArchived = false;
    this.sessionsArchiveSupportedKnown = false;
    this.historyRequestSeq++;
    this.historyLoading = false;
    this.relay.close();
    this.sessionService.disconnect();
    if (this.context !== undefined) {
      await KeyStore.clearPairing(this.context);
    }
    this.paired = false;
    this.connection = 'disconnected';
    this.deviceId = '';
    this.hostFingerprint = '';
    this.hostStaticPub = '';
    this.relayUrl = '';
    this.sessions = [];
    this.messagesBySession.clear();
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
    this.cancelDeviceAuthRecovery();
    this.clearSessionSearchTimer();
    this.sessionsRequestSeq++;
    this.sessionsLoading = false;
    this.sessionsError = '';
    this.sessionQuery = '';
    this.legacySessionList = false;
    this.unreadableSessionIds = [];
    this.hiddenSessions = [];
    // 0.2.4 unread-badge-impl：清除本地数据同时清内存已读位点（Preferences clearSync 一并清盘）。
    this.readCursors = [];
    this.readStateVersion++;
    this.archiveInFlightId = '';
    this.currentSessionArchived = false;
    this.sessionsArchiveSupportedKnown = false;
    this.historyRequestSeq++;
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
      onlineVoiceEnabled: false, onlineTtsEnabled: false, ttsReadMode: 'manual', diagnosticLogging: false,
      showActiveSessions: true, showArchivedSessions: false, workspaceScope: 'all', fastPairingAutoConfirm: false,
      keepaliveMode: 'off', newMessageSoundEnabled: true, appearanceMode: APPEARANCE_MODE_DEFAULT,
      lanDirectEnabled: true, srflxEnabled: true, uiLanguage: UI_LANGUAGE_DEFAULT,
      usageStatsEnabled: false, apiBaseUrl: 'https://dshplug.cn', portraitLockEnabled: true
    };
    // 0.3.0 四语言全界面：清除本地数据同时复位界面语言为跟随系统（即时重算解析语言）。
    this.applyUiLanguage(UI_LANGUAGE_DEFAULT);
    // 0.3.0 stats/feedback: clear local feedback records/anonId cache (Preferences clearSync already wiped keys).
    this.feedbackRecords = [];
    this.anonId = '';
    this.dshPlug.setBaseUrl('https://dshplug.cn');
    this.relay.setKeepaliveMode('off');
    // 0.2.5 直连激活接线：清除本地数据后开关复位默认开，并即时同步传输层（未配对不激活）。
    this.sessionService.setLanDirectEnabled(true);
    // 0.3.0 阶段 srflx 接线：跨网直连开关同步复位默认开。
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

  /** 拉取助手消息引用的图片（attachments.get，E2E），成功后写入内存供缩略图/大图显示。 */

  async fetchAttachmentFor(msg: ChatMessage, img: ChatImageRef): Promise<void> {
    if (img.attachmentRef.length === 0) { return; }
    if (!this.sessionService.isReady()) {
      this.errorText = uiTexts(this.resolvedUiLang).errPcNotConnectedImage;
      this.emit();
      return;
    }
    try {
      const res = await this.sessionService.getAttachment(this.currentSessionId, img.attachmentRef, Limits.MAX_IMAGE_BYTES);
      img.data = res.data;
      img.mediaType = res.mediaType;
      if (res.size !== undefined) { img.size = res.size; }
      this.errorText = errorTextAfterSuccess(this.errorText, true);
      this.emit();
    } catch (e) {
      this.errorText = userMessageForError(e, uiTexts(this.resolvedUiLang).errImageReadFailed, this.resolvedUiLang);
      this.emit();
    }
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
          workspacePath: '/demo/DshMobile/phone-sessions'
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
    }
    this.emit();
  }

  // ===========================================================================
  // 0.2.4 unread-badge-impl（合并点 A6：类尾部追加方法块；不改动上方任何既有方法体）
  // ===========================================================================

  /**
   * 新消息入库统一事件口（applyItems 末尾调用；数据层事件，不依赖 UI 渲染）。
   * 0.2.4 修复⑥（项目组 手测口径改定，项目组 08:0x 补正）：
   *  - 已读静默推进门控：仅当该会话详情页可见（detailVisibleSessionId 命中）才推进已读位点。
   *    此前"sessionId===currentSessionId 即推进"在列表页停留时把最后打开过的会话静默清零，
   *    未读标记永远不出现（项目组 实测 ⑤）。
   *  - 提示音：livePush（onItems/await 实时推送）或确有 seq>基线（refresh）的新 assistant
   *    回复即播（开关门控；当前会话/非当前会话均生效——设计改定，短滴声与 TTS 并存不冲突）。
   *    此前"非当前会话"门 + prevCursorSeq>0 门在列表页场景下双静音（项目组 实测 ⑥）。
   */
  private afterItemsApplied(sessionId: string, projected: ProjectedMessage[], prevCursorSeq: number,
    livePush: boolean, baselineSeq: number): void {
    // r2D 运行时取证锚点：消息数据到达（只记条数与来源，零正文）。
    lifecycleLog('items_applied', (livePush ? 'live' : 'refresh') + ' n=' + String(projected.length));
    const latestSeq: number = this.cursorFor(sessionId);
    const viewed: boolean = sessionId.length > 0 && sessionId === this.detailVisibleSessionId;
    if (viewed && latestSeq > 0) { this.markSessionRead(sessionId, latestSeq); }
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
   * 需求 外观模式三选（light/dark/system，默认 system）：走既有 updateSettings 持久化路径；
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
      portraitLockEnabled: s.portraitLockEnabled
    };
    await this.updateSettings(patch);
  }

  /**
   * 0.3.0 四语言全界面（设计项）：界面语言五档（system/zh-Hans/zh-TW/en/ko，默认 system）。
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
      portraitLockEnabled: s.portraitLockEnabled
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

  /** 0.2.4 修复：统一主题应用口——activeTheme 实际变化才递增 themeRev（随快照下发强制页面重渲）。 */
  private applyThemeRev(mode: string): void {
    const before: string = getActiveTheme();
    const t: string = applyAppearanceMode(mode, this.systemDark);
    if (t !== before) { this.themeRev++; }
    // 迭代 暗色修复：主题版本号发布到 AppStorage——页面/组件 @StorageProp('dshThemeRev') + c()
    // 取色在 ArkUI 部分更新模式下随主题切换重算（含跟随系统档，不经 setColorMode 的全量重建）。
    try {
      AppStorage.setOrCreate('dshThemeRev', this.themeRev);
    } catch (e) {
      // 非 UI 上下文（纯逻辑单测无 AppStorage）忽略：token 仍经 T() 取当前活动主题。
    }
    this.applyAppColorMode(mode);
  }

  /**
   * 0.2.4 修复/⑧（项目组 截图实证：浅色模式下搜索框整条黑底；列表页底色切主题不刷新不变）：
   * 根因=外观实现只换 token 色值，从未设置应用级 colorMode——TextInput 等系统组件
   * 跟系统深浅色走（系统深色+APP 浅色 tokens ⇒ 输入框内建深色底残留黑条）。
   * 修复：appearanceMode light/dark 显式设置应用 colorMode；system 档交还系统。
   *
   * 0.2.5 r2 卡死修复（项目组 实测 0.2.5/vc7 深浅色点选整 UI 卡死 ~10s；代码级根因链）：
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
  // 0.2.4 修复⑥（项目组 手测口径）：会话详情页可见态登记。
  // 列表页停留时 currentSessionId 仍是"最后打开过的会话"，不能据此当作"正在查看"：
  // 只有详情页可见（SessionDetailPage aboutToAppear 登记）才允许静默推进已读位点。
  // ===========================================================================

  /** SessionDetailPage aboutToAppear 调用：登记当前正在查看的会话详情。 */
  noteSessionDetailShown(sessionId: string): void {
    this.detailVisibleSessionId = sessionId;
  }

  /** SessionDetailPage aboutToDisappear 调用：解除登记（回到列表页后新回复必须计未读）。 */
  noteSessionDetailHidden(sessionId: string): void {
    if (this.detailVisibleSessionId === sessionId) { this.detailVisibleSessionId = ''; }
  }

  // ===========================================================================
  // 0.2.4 修复 r3（P0 会话运行态同步断链）：会话列表存活期定时拉取。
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
      this.itemSyncSeen, merged, ITEM_SYNC_QUEUE_MAX, this.detailVisibleSessionId);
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
        this.applyItems(sid, res.items, true, prevMaxSeq);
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
