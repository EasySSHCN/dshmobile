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
import { SessionOrderState } from './SessionOrderLogic';

/**
 * OTA M3 阶段A 页面可见状态（纯展示字段；不包含安装包/密钥/敏感信息）。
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
  /** 2026-12-24 会话置顶/排序记录（本机偏好；仅 sessionId/pinnedAt/顺序，不含正文；状态不可变更新）。 */
  sessionOrder: SessionOrderState;
  /** 2026-12-24 置顶联动：旧网关/无能力时的本机专用提示小横幅（独立于 errorText，不被列表刷新清空）。 */
  pinLocalOnlyHint: string;
  /** 0.2.1 正在归档的 sessionId（空串=无）；用于禁用重复归档操作。 */
  archiveInFlightId: string;
  /** 0.2.1 旧网关兼容模式（当前列表为旧参数响应，范围筛选/归档不可用，需要提示）。 */
  sessionsLegacy: boolean;
  currentSessionId: string;
  /** 0.3.2 P0：当前是否处于「新建会话本地草稿」态（无 sessionId、未调用 session.create；首次发送才懒创建）。 */
  newSessionDraft: boolean;
  /** 0.3.2 P0：新建会话草稿恢复文本（独立键 newSessionDraftV1；仅同 scope 账号/设备匹配时非空）。 */
  newSessionDraftText: string;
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
  /** A1：本次邀请要求本机确认门（禁用快速配对自动确认，需先在电脑端卡片确认）。 */
  pairingLocalConfirmRequired: boolean;
  pairingError: string;
  /** 配对确认安全截止剩余秒数（等待电脑端响应 / SAS 页显示倒计时；0=无倒计时） */
  pairingRemainingSec: number;
  demoMode: boolean;
  appVersion: string;
  /** 需求② 四态状态点（green/yellow/red/gray）：绿点锚定 hs finish/e2e 实证时间戳。 */
  connStatus: string;
  /** 非绿态下的"上次在线 HH:MM"（历史字段；列表已不展示；空串=无实证）。 */
  lastOnlineText: string;
  /** 2026-12-25 设置页保活卡专用：已配对且 lastOnlineAtMs>0 时始终生成“上次在线 HH:MM”（连接正常/中继/直连均显示；空串=不显示）。 */
  settingsLastOnlineText: string;
  /** OTA M3 阶段A：检查更新状态（自有签名清单；跳官网/系统确认侧载）。 */
  ota: OtaViewState;
  /** 0.2.4 hotfix（外观即时生效）：主题版本号——activeTheme 实际变化时递增；
   *  页面 bridge 将其落入 @State，保证"emit 已到但快照内容相同"时也强制本页重渲取新 tokens。 */
  themeRev: number;
  /** 0.2.5 r2D：传输维度状态（direct-lan/relay；UI 状态行经 transportStatusLabel 展示）。 */
  lanTransport: string;
  /** F2 徽标口径（2026-12-22）：直连 wss/TCP 已建立（device.welcome 已过）——徽标点亮唯一依据。 */
  lanDirectEstablished: boolean;
  /** 2026-12-25 安全可读诊断：本机 LAN 地址选择/最近 lan_offer 资格摘要（仅内网地址与原因码；无 token/密钥/正文）。 */
  lanDiag: string;
  /** 0.3.0 四语言全界面：解析后的界面语言（zh-Hans / zh-TW / en / ko）；页面统一 uiTexts(uiLang)。 */
  uiLang: string;
  /** 0.3.0 四语言全界面：语言版本号——解析语言实际变化时递增（themeRev 同款，强制页面重渲取新文案）。 */
  uiLangRev: number;
  /** 0.3.0 stats/feedback: locally stored "my feedback" records (id/ticket/status/reply). */
  feedbackRecords: FeedbackRecord[];
}
