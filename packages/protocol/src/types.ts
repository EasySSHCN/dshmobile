import type {
  BusinessMethod,
  EventMethod,
  ImageMediaType,
  PakeErrorReason,
  SessionArchivedMode,
  SessionWorkspaceScope,
  Suite,
  WireErrorCode,
} from "./constants.js";

/** JSON 值（用于未逐字段建模的 result 载荷）。 */
export type JsonValue =
  | string
  | number
  | boolean
  | null
  | JsonValue[]
  | { [key: string]: JsonValue };

/** 外层信封（§5.2）：中继/桥接可见，仅够路由。 */
export type OuterEnvelope = {
  v: 1;
  t: "e2e";
  to: string;
  seq: number;
  kid: string;
  n: string;
  ct: string;
};

export type WireError = {
  code: WireErrorCode;
  message: string;
  retryable: boolean;
  /** 可选：建议重试前等待的最少毫秒数（正整数），rate_limited 等使用。 */
  retryAfterMs?: number;
};

/** 内层请求参数（§5.3 + §10.3 的协议侧契约）。 */
export type TextContent = { type: "text"; text: string };
export type ImageContent = {
  type: "image";
  mediaType: ImageMediaType;
  /** 标准 base64（带 = 填充），解码后受图片字节上限约束。 */
  data: string;
  name?: string;
};
export type PromptContent = TextContent | ImageContent;

export type SessionListParams = {
  cursor?: string;
  /** 归档过滤模式；缺省 `all`（旧客户端行为不变）。 */
  archived?: SessionArchivedMode;
  /** 标题搜索（NFKC + 小写 + 子串，网关在分页前过滤）；空/全空白视为无过滤。 */
  query?: string;
  /**
   * 工作区归属范围（0.2.1）：`all` 缺省；`phone` = 手机端 workspace；`pc` = 非手机端
   * （含无归属会话）。仅当请求显式携带本字段时，结果项才下发 workspace* 字段。
   */
  workspaceScope?: SessionWorkspaceScope;
};
export type SessionCreateParams = { requestId: string };
export type SessionArchiveParams = {
  sessionId: string;
  /** 缺省 `true`（归档）；`false` 取消归档。 */
  archived?: boolean;
};
export type SessionHistoryParams = {
  sessionId: string;
  beforeSeq?: number;
  limit?: number;
};
export type SessionPromptParams = {
  sessionId: string;
  requestId: string;
  mode: "queue";
  content: PromptContent[];
};
export type SessionAwaitParams = {
  sessionId: string;
  afterSeq?: number;
  timeoutMs?: number;
};
export type VoiceTranscribeParams = {
  mediaType: "audio/wav";
  /** 标准 base64 的 16kHz/单声道/PCM16 WAV。 */
  data: string;
  durationMs?: number;
};
export type AttachmentsGetParams = {
  sessionId: string;
  attachmentRef: string;
  maxBytes?: number;
};
export type SessionAttachmentsListParams = { sessionId: string };
/** 置顶联动（0.3.0+）：请求恰好 `{sessionId}`；结果 `{pinnedSessionIds}`。 */
export type SessionPinParams = { sessionId: string };
export type SessionUnpinParams = { sessionId: string };
/** 请求恰好 `{}`（无键）；结果 `{pinnedSessionIds}`（完整集，最近钉住最前）。 */
export type SessionPinSetParams = Record<string, never>;
export type SessionPinResult = { pinnedSessionIds: string[] };
export type SessionUnpinResult = { pinnedSessionIds: string[] };
export type SessionPinSetResult = { pinnedSessionIds: string[] };

/** 桥接→网关控制面帧（设备上下线），不是内层业务消息。 */
export type ControlFrameStep = "device_connected" | "device_disconnected";
export type ControlFrame = {
  v: 1;
  t: "ctrl";
  step: ControlFrameStep;
  deviceId: string;
};

export type RequestParamsMap = {
  "session.list": SessionListParams;
  "session.create": SessionCreateParams;
  "session.history": SessionHistoryParams;
  "session.prompt": SessionPromptParams;
  "session.await": SessionAwaitParams;
  "voice.transcribe": VoiceTranscribeParams;
  "attachments.get": AttachmentsGetParams;
  "session.archive": SessionArchiveParams;
  "session.attachments.list": SessionAttachmentsListParams;
  "session.pin": SessionPinParams;
  "session.unpin": SessionUnpinParams;
  "session.pinSet": SessionPinSetParams;
};
export type RequestParamsFor<M extends BusinessMethod> = RequestParamsMap[M];
export type AnyRequestParams = RequestParamsMap[BusinessMethod];

/** 内层请求（§5.2）。 */
export type InnerRequest = {
  [M in BusinessMethod]: {
    v: 1;
    id: string;
    kind: "req";
    method: M;
    params: RequestParamsMap[M];
    ts: number;
  };
}[BusinessMethod];

export type InnerResponseSuccess = {
  v: 1;
  id: string;
  kind: "res";
  ok: true;
  result: JsonValue;
  ts: number;
};
export type InnerResponseFailure = {
  v: 1;
  id: string;
  kind: "res";
  ok: false;
  error: WireError;
  ts: number;
};
export type InnerResponse = InnerResponseSuccess | InnerResponseFailure;

/** 事件投影（§5.4 + §10.3），仅 session.events 预留使用。 */
export type ProjectedImage = {
  attachmentRef: string;
  mediaType: ImageMediaType;
  width?: number;
  height?: number;
  size?: number;
};
export type ProjectedMessage = {
  type: "message";
  seq: number;
  role: "user" | "assistant";
  time: number;
  text: string;
  requestId?: string;
  truncated?: boolean;
  /** assistant 消息的 Host interrupted 标记直通（方案 §5.4）。 */
  interrupted?: boolean;
  attachments?: number;
  images?: ProjectedImage[];
};
export type ProjectedTurnEnd = {
  type: "turn_end";
  seq: number;
  turn: number;
  reason: "completed" | "failed" | "cancelled" | "interrupted";
};
export type ProjectedItem = ProjectedMessage | ProjectedTurnEnd;

export type InnerEvent = {
  v: 1;
  id: string;
  kind: "evt";
  method: EventMethod;
  params: { item: ProjectedItem };
  ts: number;
};

export type InnerMessage = InnerRequest | InnerResponse | InnerEvent;

/** 各业务方法的 result 形状（协议侧补全，待网关实现对齐）。 */
export type SessionSummary = {
  sessionId: string;
  title?: string;
  updatedAt: number;
  running: boolean;
  agentAvailable: boolean;
  /** 可选：仅当请求带 `archived` 时网关下发。 */
  archived?: boolean;
  /**
   * 可选工作区归属（0.2.1）：仅当请求带 `workspaceScope` 时下发；仅当会话归属
   * 某个 workspace 时出现（无归属则省略，客户端按“未知/未分组”处理）。
   */
  workspaceId?: string;
  workspaceTitle?: string;
  workspacePath?: string;
};
export type SessionListResult = {
  items: SessionSummary[];
  nextCursor: string | null;
  /** 可选：仅当请求带 `archived` 时网关下发；Host 无归档能力时为 false。 */
  archiveSupported?: boolean;
  /** 可选：仅当请求 `query === PIN_PROBE_QUERY`（哨兵探测）时由新网关下发；Host 无置顶能力时为 false。 */
  pinSupported?: boolean;
};
export type SessionCreateResult = { sessionId: string; agentPreset?: string };
export type SessionHistoryResult = {
  items: ProjectedItem[];
  hasMore: boolean;
  /** 下一页 beforeSeq（最旧返回项的 seq）；无更多时可省略或为 null。 */
  nextCursor?: number | null;
};
export type SessionPromptResult = {
  accepted: true;
  requestId: string;
  sessionId: string;
};
export type SessionAwaitResult = {
  status: "idle" | "input-required" | "timeout";
  /** 不透明安全字符串（1..128B），客户端不得解析其内部结构。 */
  state: string;
  items: ProjectedItem[];
  /** Host wait output 是否因 maxMessages 省略了更早的助手消息。 */
  truncated?: boolean;
};
export type VoiceTranscribeResult = { text: string; language?: string };
export type AttachmentsGetResult = {
  attachmentRef: string;
  mediaType: ImageMediaType;
  data: string;
  size: number;
};
export type SessionArchiveResult = {
  sessionId: string;
  archived: boolean;
};
/** session.attachments.list 的单条图片引用（不含图片字节）。 */
export type SessionAttachmentImage = {
  seq: number;
  attachmentRef: string;
  mediaType: ImageMediaType;
  width?: number;
  height?: number;
  size?: number;
};
export type SessionAttachmentsListResult = {
  images: SessionAttachmentImage[];
};

export type ResultMap = {
  "session.list": SessionListResult;
  "session.create": SessionCreateResult;
  "session.history": SessionHistoryResult;
  "session.prompt": SessionPromptResult;
  "session.await": SessionAwaitResult;
  "voice.transcribe": VoiceTranscribeResult;
  "attachments.get": AttachmentsGetResult;
  "session.archive": SessionArchiveResult;
  "session.attachments.list": SessionAttachmentsListResult;
  "session.pin": SessionPinResult;
  "session.unpin": SessionUnpinResult;
  "session.pinSet": SessionPinSetResult;
};

/** 二维码内容（§4.3）：offer 即 128 位配对秘密（base64url，无填充）。 */
export type QrPayload = {
  v: 1;
  relay: string;
  pid: string;
  offer: string;
  hostPub: string;
  hostFp: string;
  exp: number;
  /** A1 opt-in local confirmation gate marker (absent/false = legacy auto-confirm); not part of transcript vectors. */
  requireLocalSasConfirm?: boolean;
};

/** v2 PAKE 邀请（MHF 参数）。 */
export type PakeMhfParams = {
  name: "scrypt";
  N: 16384;
  r: 8;
  p: 1;
  dkLen: 80;
};

/** v2 PAKE 公开参数（不含口令；随邀请 JSON/二维码下发）。 */
export type PakeParams = {
  suite: string;
  /** 16B 随机盐，base64url 无填充。 */
  salt: string;
  /** prover（手机）身份：`dsh-mobile/v2|device|<pid>`。 */
  idP: string;
  /** verifier（网关）身份：`dsh-mobile/v2|host|<pid>`。 */
  idV: string;
  mhf: PakeMhfParams;
};

/**
 * v2 PAKE 邀请（v2 QR/粘贴邀请 JSON）。
 * `code` 仅在 embedCode=true 时内嵌（8 位 ASCII 数字，可带空格/连字符由解析器归一化）；
 * 永远不进入 relay/bridge/日志/审计。
 */
export type PakeQrPayloadV2 = {
  v: 2;
  mode: "pake";
  relay: string;
  pid: string;
  hostPub: string;
  hostFp: string;
  exp: number;
  pake: PakeParams;
  code?: string;
  /** A1 opt-in local confirmation gate marker (absent/false = legacy auto-confirm). */
  requireLocalSasConfirm?: boolean;
};

/** 解析后的任何版本邀请。 */
export type QrPayloadAny = QrPayload | PakeQrPayloadV2;

/** v2 PAKE 帧（PAKE 预认证层；之后进入 v1 的 device_hello 等帧）。 */
export type PairPakeStart = {
  v: 2;
  t: "pair";
  step: "pake_start";
  pairingId: string;
  suite: string;
  /** P-256 未压缩点 65B，base64url。 */
  shareP: string;
};
export type PairPakeVerify = {
  v: 2;
  t: "pair";
  step: "pake_verify";
  pairingId: string;
  suite: string;
  shareV: string;
  confirmV: string;
};
export type PairPakeConfirm = {
  v: 2;
  t: "pair";
  step: "pake_confirm";
  pairingId: string;
  suite: string;
  confirmP: string;
};
export type PairPakeError = {
  v: 2;
  t: "pair";
  step: "pake_error";
  pairingId: string;
  reason: PakeErrorReason;
  attemptsRemaining?: number;
};
export type PairPakeFrame = PairPakeStart | PairPakeVerify | PairPakeConfirm | PairPakeError;

/** 配对成功后 E2E 下发的载荷（§4.3）。 */
export type PairingPayload = {
  deviceId: string;
  relayToken: string;
  hostFingerprint: string;
  deviceName: string;
};

export type PairDeviceHello = {
  v: 1;
  t: "pair";
  step: "device_hello";
  suite: Suite;
  pairingId: string;
  deviceStaticPub: string;
  deviceEphPub: string;
  deviceName: string;
  clientNonce: string;
};
export type PairHostHello = {
  v: 1;
  t: "pair";
  step: "host_hello";
  suite: Suite;
  pairingId: string;
  hostStaticPub: string;
  hostEphPub: string;
  hostFp: string;
  serverNonce: string;
  exp: number;
  hostProof: string;
};
export type PairDeviceConfirm = {
  v: 1;
  t: "pair";
  step: "device_confirm";
  suite: Suite;
  pairingId: string;
  deviceProof: string;
  /** Optional order-agnostic opt-in after host confirm_policy (protocol-decision-03). */
  confirmOrder?: "any";
};

export type PairConfirmPolicy = {
  v: 1;
  t: "pair";
  step: "confirm_policy";
  pairingId: string;
  order: "any";
  pollMs: number;
  confirmWindowMs: number;
};

export type PairConfirmStatusState =
  | "awaiting_host_confirm"
  | "awaiting_phone_confirm"
  | "sas_confirmed"
  | "completed"
  | "canceled"
  | "expired"
  | "failed";

export type PairConfirmStatus = {
  v: 1;
  t: "pair";
  step: "confirm_status";
  pairingId: string;
  state: PairConfirmStatusState;
  phoneConfirmed: boolean;
  localSasConfirmed: boolean;
  expiresAtMs: number;
  confirmDeadlineAtMs: number | null;
  reason?: string;
};

export type PairPoll = {
  v: 1;
  t: "pair";
  step: "poll";
  pairingId: string;
};

export type PairCancel = {
  v: 1;
  t: "pair";
  step: "cancel";
  pairingId: string;
  deviceProof: string;
};

export type HsHostHello = {
  v: 1;
  t: "hs";
  step: "host_hello";
  suite: Suite;
  connId: string;
  hostStaticPub: string;
  hostEphPub: string;
  hostFp: string;
};
export type HsDeviceHello = {
  v: 1;
  t: "hs";
  step: "device_hello";
  suite: Suite;
  connId: string;
  deviceId: string;
  deviceStaticPub: string;
  deviceEphPub: string;
  deviceName: string;
  deviceProof: string;
};
export type HsHostFinish = {
  v: 1;
  t: "hs";
  step: "finish";
  suite: Suite;
  connId: string;
  kid: string;
  hostProof: string;
};
