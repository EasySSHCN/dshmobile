/**
 * 页面可见的全局状态快照（由 AppStore 构造并通过订阅刷新）。
 * 不包含 token / 密钥 / 正文持久化内容。
 */
import { StoredSettings } from '../services/KeyStore';
import { TtsStatus } from './TtsState';
import { SessionView } from './Session';
import { ChatMessage } from './Message';
import { HiddenSessionMeta } from './SessionListLogic';
import { FeedbackRecord } from './FeedbackLogic';

/**
 * OTA 阶段 阶段A 页面可见状态（纯展示字段；不包含安装包/密钥/敏感信息）。
 * update_available 只表示“已验签清单判定有新版”，阶段A不下载、不安装、不重启。
 */
export interface OtaViewState {
  /** 状态机 state：idle/checking/up_to_date/update_available/manual_download_opened/failed/blocked 等 */
  state: string;
  message: string;
  reason: string;
  canRetry: boolean;
  manualDownload: boolean;
  checking: boolean;
  currentVersion: string;
  currentVersionCode: number;
  latestVersion: string;
  latestVersionCode: number;
  latestNotes: string;
  latestSize: number;
  latestChannel: string;
  latestUrl: string;
  latestMinGatewayVersion: string;
  latestProtocolApp: string;
  latestProtocolGateway: string;
  lastCheckAt: number;
  /** 当前构建未内置正式公钥（内部候选 pending）时为 true。 */
  trustPending: boolean;
  installIdPresent: boolean;
  autoCheck: string;
  wifiOnly: boolean;
  betaChannel: boolean;
  officialDownloadUrl: string;
}

export interface AppSnapshot {
  paired: boolean;
  connection: string;
  deviceName: string;
  relayUrl: string;
  deviceId: string;
  hostFingerprint: string;
  settings: StoredSettings;
  sessions: SessionView[];
  sessionsLoading: boolean;
  sessionsError: string;
  nextCursor: string;
  /** 已应用的标题搜索 query（空串=无过滤）；输入防抖后更新。 */
  sessionQuery: string;
  /** 服务端归档能力：仅在收到带 archived 参数的响应后确定。 */
  sessionsArchiveSupported: boolean;
  sessionsArchiveSupportedKnown: boolean;
  /** 当前打开会话是否已归档（归档会话仅只读历史）。 */
  currentSessionArchived: boolean;
  /** 0.2.1 本机隐藏会话元数据（仅 sessionId/标题/隐藏时间；列表页据此本地过滤，设置页可恢复）。 */
  hiddenSessions: HiddenSessionMeta[];
  /** 0.2.1 正在归档的 sessionId（空串=无）；用于禁用重复归档操作。 */
  archiveInFlightId: string;
  /** 0.2.1 旧网关兼容模式（当前列表为旧参数响应，范围筛选/归档不可用，需要提示）。 */
  sessionsLegacy: boolean;
  currentSessionId: string;
  messages: ChatMessage[];
  historyLoading: boolean;
  /** session.history 分页：hasMore 与 nextCursor（下一页 beforeSeq，-1 表示无更多） */
  historyHasMore: boolean;
  historyNextCursor: number;
  statusText: string;
  errorText: string;
  tts: TtsStatus;
  pairingState: string;
  pairingSas: string;
  pairingHostFp: string;
  /** 本次邀请要求本机确认门（禁用快速配对自动确认，需先在电脑端卡片确认）。 */
  pairingLocalConfirmRequired: boolean;
  pairingError: string;
  /** 配对确认安全截止剩余秒数（等待电脑端响应 / SAS 页显示倒计时；0=无倒计时） */
  pairingRemainingSec: number;
  demoMode: boolean;
  appVersion: string;
  /** 需求 四态状态点（green/yellow/red/gray）：绿点锚定 hs finish/e2e 实证时间戳。 */
  connStatus: string;
  /** 非绿态下的"上次在线 HH:MM"（如实呈现，息屏期不伪装在线；空串=无实证）。 */
  lastOnlineText: string;
  /** OTA 阶段 阶段A：检查更新状态（自有签名清单；跳官网/系统确认侧载）。 */
  ota: OtaViewState;
  /** 0.2.4 修复（外观即时生效）：主题版本号——activeTheme 实际变化时递增；
   *  页面 bridge 将其落入 @State，保证"emit 已到但快照内容相同"时也强制本页重渲取新 tokens。 */
  themeRev: number;
  /** 0.2.5 r2D：传输维度状态（direct-lan/relay；UI 状态行经 transportStatusLabel 展示）。 */
  lanTransport: string;
  /** F2 徽标口径（2026-12-22）：直连 wss/TCP 已建立（device.welcome 已过）——徽标点亮唯一依据。 */
  lanDirectEstablished: boolean;
  /** 0.3.0 四语言全界面：解析后的界面语言（zh-Hans / zh-TW / en / ko）；页面统一 uiTexts(uiLang)。 */
  uiLang: string;
  /** 0.3.0 四语言全界面：语言版本号——解析语言实际变化时递增（themeRev 同款，强制页面重渲取新文案）。 */
  uiLangRev: number;
  /** 0.3.0 stats/feedback: locally stored "my feedback" records (id/ticket/status/reply). */
  feedbackRecords: FeedbackRecord[];
}
