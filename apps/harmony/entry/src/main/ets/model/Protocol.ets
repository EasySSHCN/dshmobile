/**
 * 协议 v1 —— ArkTS 强类型模型与 E2E 纯逻辑。
 *
 * 对齐基准（只读）：packages/protocol/README.md、src/constants.ts、src/types.ts、
 * src/envelope.ts、src/keys.ts、src/aead.ts、src/pairing.ts 与 vectors/v1.json。
 *
 * 约束：只使用 ArkTS 标准语法子集；不引入 Buffer/crypto 等 Node 专用库；密码原语全部通过
 * CryptoPrimitives 注入（鸿蒙端 = CryptoArchitectureKit / HUKS；主机测试 = Node crypto 适配器）。
 * 本文件不 import 任何 ArkUI 模块或系统 API，便于主机侧用 tsc 转译后逐项复算 vectors/v1.json。
 */
import { AppError, errorCodeOf, WIRE_ERROR_CODES, isWireErrorCode, isAllowedWireErrorMessage, wireErrorRetryable } from '../common/Errors';
import { Limits, KdfInfo } from '../common/Limits';
import { isRelayUrlAllowed } from '../common/RelayUrlPolicy';

export const PROTOCOL_VERSION: number = 1;
export const ENVELOPE_TYPE: string = 'e2e';
export const ALG_SUITE: string = Limits.ALG_SUITE;

export const BUSINESS_METHODS: string[] = [
  'session.list',
  'session.create',
  'session.history',
  'session.prompt',
  'session.await',
  'session.archive',
  'voice.transcribe',
  'attachments.get',
  'session.attachments.list',
  'session.pin',
  'session.unpin',
  'session.pinSet'
];
export const EVENT_METHODS: string[] = ['session.events'];
export const IMAGE_MEDIA_TYPES: string[] = ['image/png', 'image/jpeg', 'image/webp', 'image/gif'];
export const TURN_END_REASONS: string[] = ['completed', 'failed', 'cancelled', 'interrupted'];
export const AWAIT_STATUSES: string[] = ['idle', 'input-required', 'timeout'];
export const CONTROL_STEPS: string[] = ['device_connected', 'device_disconnected'];

// ---------------------------------------------------------------------------
// 线缆类型
// ---------------------------------------------------------------------------

export interface OuterEnvelope {
  v: number;
  t: string;
  to: string;
  seq: number;
  kid: string;
  n: string;
  ct: string;
}

export interface WireError {
  code: string;
  message: string;
  retryable: boolean;
  retryAfterMs?: number;
}

export interface TextContent {
  type: string;
  text: string;
}

export interface ImageContent {
  type: string;
  mediaType: string;
  data: string;
  name?: string;
}

export type PromptContent = TextContent | ImageContent;

/**
 * 2026-12-24 置顶能力探测 sentinel query（与 shared 统一字面量）。
 * 旧网关接受任意 query 并正常返回列表（无 pinSupported → false）；新网关识别该 query 返回 pinSupported。
 */
export const PIN_PROBE_QUERY: string = '__dsh_pin_probe_7f3c2a9e__';

/** session.list 归档过滤模式（缺省 all；与网关/协议一致）。 */
export type SessionArchivedMode = 'all' | 'active' | 'archived' | 'none';
/** 0.2.1：会话范围（全部/仅手机端/仅电脑端；缺省 all，网关在分页前过滤并绑定游标）。 */
export type SessionWorkspaceScope = 'all' | 'phone' | 'pc';

export interface SessionListParams {
  cursor?: string;
  /** 归档过滤模式；旧网关不识别时会返回 invalid_argument，APP 走兼容降级。 */
  archived?: string;
  /** 标题搜索关键词（网关做 NFKC + 小写 + 子串，分页前过滤）。 */
  query?: string;
  /** 0.2.1 会话范围（旧网关不识别时同样走 invalid_argument 降级；all 可省略不发送）。 */
  workspaceScope?: string;
  /** P2 opt-in（默认不发送）：请求追加可选事件游标字段，旧客户端/开关关路径形状不变。 */
  eventCursor?: boolean;
  /** 0.3.0 列表最后活动 opt-in（缺省不发送，行形状与旧版完全一致）。 */
  lastMessageAt?: boolean;
}

export interface SessionListQuery {
  archived?: string;
  query?: string;
  workspaceScope?: string;
  eventCursor?: boolean;
  /** 0.3.0 列表最后活动 opt-in（缺省不发送，行形状与旧版完全一致）。 */
  lastMessageAt?: boolean;
}
export interface SessionCreateParams {
  requestId: string;
}
export interface SessionHistoryParams {
  sessionId: string;
  beforeSeq?: number;
  limit?: number;
  /**
   * 0.4.4 消息来源标记：opt-in 请求来源标注；仅接受 boolean true 或字符串 "1"
   * （网关线缆层统一归一化为 true，其余任何值 fail-closed 拒收）。默认由 SessionService.history
   * 发送 true；旧网关白名单拒收回 invalid_argument 时 APP 单次降级并不再发送该参。
   */
  includeSource?: boolean | string;
}

/** 0.4.4 消息来源枚举：仅 role=user 的 message 项可带 source；assistant/turn_end 永不携带。 */
export const MESSAGE_SOURCES: string[] = ['phone', 'pc'];
export interface SessionPromptParams {
  sessionId: string;
  requestId: string;
  mode: string;
  content: PromptContent[];
}
export interface SessionAwaitParams {
  sessionId: string;
  afterSeq?: number;
  timeoutMs?: number;
}
export interface VoiceTranscribeParams {
  mediaType: string;
  data: string;
  durationMs?: number;
}
export interface AttachmentsGetParams {
  sessionId: string;
  attachmentRef: string;
  maxBytes?: number;
}

/** 可选 RPC session.attachments.list（旧网关可能不支持；不支持时客户端静默降级）。 */
export interface SessionAttachmentsListParams {
  sessionId: string;
}

/** list 结果中的单张图片引用（与 ProjectedImage 同形，额外带消息 seq；不含字节）。 */
export interface SessionImageRef {
  seq: number;
  attachmentRef: string;
  mediaType: string;
  width?: number;
  height?: number;
  size?: number;
}

export interface SessionAttachmentsListResult {
  images: SessionImageRef[];
}

/** session.attachments.list 结果最多 256 条图片引用（含 user+assistant，按 seq 升序）。 */
export const MAX_SESSION_ATTACHMENT_LIST_IMAGES: number = 256;

export interface InnerRequest {
  v: number;
  id: string;
  kind: string;
  method: string;
  params: Object;
  ts: number;
}

export interface InnerResponseSuccess {
  v: number;
  id: string;
  kind: string;
  ok: boolean;
  result: Object;
  ts: number;
}

export interface InnerResponseFailure {
  v: number;
  id: string;
  kind: string;
  ok: boolean;
  error: WireError;
  ts: number;
}

export type InnerResponse = InnerResponseSuccess | InnerResponseFailure;

export interface InnerEvent {
  v: number;
  id: string;
  kind: string;
  method: string;
  params: Object;
  ts: number;
}

/** 仅用于校验 evt.params 的 `{item}` 形状。 */
export interface EventParamsView {
  item: Object;
}

export type InnerMessage = InnerRequest | InnerResponseSuccess | InnerResponseFailure | InnerEvent;

export interface ProjectedImage {
  attachmentRef: string;
  mediaType: string;
  width?: number;
  height?: number;
  size?: number;
}

export interface ProjectedMessage {
  type: string;
  seq: number;
  role: string;
  time: number;
  text: string;
  requestId?: string;
  /**
   * 0.4.4：仅当请求带 includeSource 时由网关下发（'phone'|'pc'，仅 user 项；
   * 不带参请求响应形状逐字节不变——本键不存在）。
   */
  source?: string;
  truncated?: boolean;
  interrupted?: boolean;
  attachments?: number;
  images?: ProjectedImage[];
}

export interface ProjectedTurnEnd {
  type: string;
  seq: number;
  turn: number;
  reason: string;
}

export type ProjectedItem = ProjectedMessage | ProjectedTurnEnd;

export interface SessionSummary {
  sessionId: string;
  title?: string;
  updatedAt: number;
  /**
   * 0.3.0 列表时间增量：仅当请求带 lastMessageAt 且会话有消息时由网关下发
   * （该会话最新可投影消息的 event.time，ms）；缺失回退 updatedAt 显示。
   */
  lastMessageAt?: number;
  running: boolean;
  agentAvailable: boolean;
  /** 仅当请求带 archived 时由网关下发。 */
  archived?: boolean;
  /** 0.2.1 workspace 归属（网关从 workspaceRegistry 读取；旧网关不提供）。 */
  workspaceId?: string;
  workspaceTitle?: string;
  workspacePath?: string;
}

/** 0.2.1：session.archive 请求/结果（默认 archived=true 归档；失败无副作用）。 */
export interface SessionArchiveParams {
  sessionId: string;
  archived?: boolean;
}

export interface SessionArchiveResult {
  sessionId: string;
  archived: boolean;
}

/** 2026-12-24 置顶联动：session.pin / session.unpin / session.pinSet 结果（Host 权威完整集，最近钉住在前）。 */
export const MAX_PINNED_SESSION_IDS: number = 1000;

export interface SessionPinResult {
  pinnedSessionIds: string[];
}

/** session.pin / session.unpin 请求参数（session.pinSet 无键）。 */
export interface SessionPinParams {
  sessionId: string;
}

export interface SessionListEventsCapability {
  v?: number;
  maxBatchEvents?: number;
  maxBatchBytes?: number;
}

export interface SessionListResult {
  items: SessionSummary[];
  nextCursor: string | null;
  /** 仅当请求带 archived 时由网关下发；Host 无归档能力时为 false。 */
  archiveSupported?: boolean;
  /** 2026-12-24 置顶联动：仅 PIN_PROBE_QUERY 探测请求由新网关下发；普通 list 无此字段。 */
  pinSupported?: boolean;
  /** P2 opt-in 事件游标（仅请求带 eventCursor:true 时由新网关追加；是否合规由能力解析器严格判定）。 */
  eventEpoch?: string;
  streamRevision?: number;
  sessionEvents?: SessionListEventsCapability;
}

export interface SessionCreateResult {
  sessionId: string;
  agentPreset?: string;
}

export interface SessionHistoryResult {
  items: ProjectedItem[];
  hasMore: boolean;
  nextCursor?: number | null;
}

export interface SessionPromptResult {
  accepted: boolean;
  requestId: string;
  sessionId: string;
}

export interface SessionAwaitResult {
  status: string;
  state: string;
  items: ProjectedItem[];
  truncated?: boolean;
}

export interface VoiceTranscribeResult {
  text: string;
  language?: string;
}

export interface AttachmentsGetResult {
  attachmentRef: string;
  mediaType: string;
  data: string;
  size: number;
}

export interface QrPayload {
  v: number;
  relay: string;
  pid: string;
  offer: string;
  hostPub: string;
  hostFp: string;
  exp: number;
  /** A1 本机确认门标记（邀请携带；缺省/旧网关=false 保持自动确认流程）。 */
  requireLocalSasConfirm?: boolean;
}

export interface PairingPayload {
  deviceId: string;
  relayToken: string;
  hostFingerprint: string;
  deviceName: string;
}

export interface PairDeviceHello {
  v: number;
  t: string;
  step: string;
  suite: string;
  pairingId: string;
  deviceStaticPub: string;
  deviceEphPub: string;
  deviceName: string;
  clientNonce: string;
  /** 0.4.2：手机权威快速配对标志（FastPairingAutoConfirm 设置开启时携带 true；旧 APP 不带）。 */
  fastPairing?: boolean;
}

export interface PairHostHello {
  v: number;
  t: string;
  step: string;
  suite: string;
  pairingId: string;
  hostStaticPub: string;
  hostEphPub: string;
  hostFp: string;
  serverNonce: string;
  exp: number;
  hostProof: string;
}

export interface PairDeviceConfirm {
  v: number;
  t: string;
  step: string;
  suite: string;
  pairingId: string;
  deviceProof: string;
  /** gateway 0.2.5 顺序无关契约（DSMP1-03）：收到 pair.confirm_policy(order=any) 后置 'any'。 */
  confirmOrder?: string;
  /** 0.4.2：手机权威快速配对标志（设置开启时携带 true；旧 APP 不带）。 */
  fastPairing?: boolean;
}

/** pair.confirm_policy 帧（gateway 0.2.5，DSMP1-03 顺序无关契约）。 */
export interface PairConfirmPolicyFrame {
  v: number;
  t: string;
  step: string;
  pairingId: string;
  order: string;
  pollMs: number;
  confirmWindowMs: number;
}

/** pair.confirm_status 帧（device_confirm(any) 响应 / pair.poll 响应）。 */
export interface PairConfirmStatusFrame {
  v: number;
  t: string;
  step: string;
  pairingId: string;
  state: string;
  phoneConfirmed: boolean;
  localSasConfirmed: boolean;
  expiresAtMs: number;
  confirmDeadlineAtMs?: number;
  reason?: string;
}

/** pair.poll 帧（只读保活轮询；不推进状态、不交付 SAS）。 */
export interface PairPollFrame {
  v: number;
  t: string;
  step: string;
  pairingId: string;
}

export interface HsHostHello {
  v: number;
  t: string;
  step: string;
  suite: string;
  connId: string;
  hostStaticPub: string;
  hostEphPub: string;
  hostFp: string;
}

export interface HsDeviceHello {
  v: number;
  t: string;
  step: string;
  suite: string;
  connId: string;
  deviceId: string;
  deviceStaticPub: string;
  deviceEphPub: string;
  deviceName: string;
  deviceProof: string;
}

export interface HsHostFinish {
  v: number;
  t: string;
  step: string;
  suite: string;
  connId: string;
  kid: string;
  hostProof: string;
}

export interface PairedDeviceRecord {
  deviceId: string;
  deviceName: string;
  hostFingerprint: string;
  hostStaticPub: string;
  relayUrl: string;
  relayToken: string;
  relayTokenHash: string;
  pairedAt: number;
}

/** 桥接↔网关控制面帧（protocol §3.9）：设备上下线触发主机侧重连握手。 */
export interface ControlFrame {
  v: number;
  t: string;
  step: string;
  deviceId: string;
}

/** 中继错误帧（relay README §2.2）：`{v:1,t:"error",code,message,retryable,ref?,retryAfterMs?}`。 */
export interface RelayErrorFrame {
  v: number;
  t: string;
  code: string;
  message: string;
  retryable: boolean;
  ref?: string;
  retryAfterMs?: number;
}

// ---------------------------------------------------------------------------
// 编码工具（不依赖 Buffer / util）
// ---------------------------------------------------------------------------

const UTF8_ENCODE_ERROR: string = 'utf8_invalid';
const B64_ALPHABET: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

export function utf8Encode(text: string): Uint8Array {
  const out: number[] = [];
  for (let i = 0; i < text.length; i++) {
    let code: number = text.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff) {
      if (i + 1 >= text.length) {
        throw new AppError('schema_invalid', UTF8_ENCODE_ERROR);
      }
      const low: number = text.charCodeAt(i + 1);
      if (low < 0xdc00 || low > 0xdfff) {
        throw new AppError('schema_invalid', UTF8_ENCODE_ERROR);
      }
      code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
      i++;
    } else if (code >= 0xdc00 && code <= 0xdfff) {
      throw new AppError('schema_invalid', UTF8_ENCODE_ERROR);
    }
    if (code < 0x80) {
      out.push(code);
    } else if (code < 0x800) {
      out.push(0xc0 | (code >> 6));
      out.push(0x80 | (code & 0x3f));
    } else if (code < 0x10000) {
      out.push(0xe0 | (code >> 12));
      out.push(0x80 | ((code >> 6) & 0x3f));
      out.push(0x80 | (code & 0x3f));
    } else {
      out.push(0xf0 | (code >> 18));
      out.push(0x80 | ((code >> 12) & 0x3f));
      out.push(0x80 | ((code >> 6) & 0x3f));
      out.push(0x80 | (code & 0x3f));
    }
  }
  const result: Uint8Array = new Uint8Array(out.length);
  for (let j = 0; j < out.length; j++) {
    result[j] = out[j];
  }
  return result;
}

export function utf8Decode(bytes: Uint8Array): string {
  let out: string = '';
  let i: number = 0;
  while (i < bytes.length) {
    const b0: number = bytes[i++];
    if (b0 < 0x80) {
      out += String.fromCharCode(b0);
    } else if (b0 >= 0xc2 && b0 <= 0xdf) {
      if (i >= bytes.length) { throw new AppError('schema_invalid', UTF8_ENCODE_ERROR); }
      const b1: number = bytes[i++];
      if ((b1 & 0xc0) !== 0x80) { throw new AppError('schema_invalid', UTF8_ENCODE_ERROR); }
      out += String.fromCharCode(((b0 & 0x1f) << 6) | (b1 & 0x3f));
    } else if (b0 >= 0xe0 && b0 <= 0xef) {
      if (i + 1 >= bytes.length) { throw new AppError('schema_invalid', UTF8_ENCODE_ERROR); }
      const b1: number = bytes[i++];
      const b2: number = bytes[i++];
      if ((b1 & 0xc0) !== 0x80 || (b2 & 0xc0) !== 0x80) { throw new AppError('schema_invalid', UTF8_ENCODE_ERROR); }
      const cp: number = ((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f);
      if (cp < 0x800 || (cp >= 0xd800 && cp <= 0xdfff)) { throw new AppError('schema_invalid', UTF8_ENCODE_ERROR); }
      out += String.fromCharCode(cp);
    } else if (b0 >= 0xf0 && b0 <= 0xf4) {
      if (i + 2 >= bytes.length) { throw new AppError('schema_invalid', UTF8_ENCODE_ERROR); }
      const b1: number = bytes[i++];
      const b2: number = bytes[i++];
      const b3: number = bytes[i++];
      if ((b1 & 0xc0) !== 0x80 || (b2 & 0xc0) !== 0x80 || (b3 & 0xc0) !== 0x80) {
        throw new AppError('schema_invalid', UTF8_ENCODE_ERROR);
      }
      const cp2: number = ((b0 & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
      if (cp2 < 0x10000 || cp2 > 0x10ffff) { throw new AppError('schema_invalid', UTF8_ENCODE_ERROR); }
      const v: number = cp2 - 0x10000;
      out += String.fromCharCode(0xd800 + (v >> 10));
      out += String.fromCharCode(0xdc00 + (v & 0x3ff));
    } else {
      throw new AppError('schema_invalid', UTF8_ENCODE_ERROR);
    }
  }
  return out;
}

export function utf8ByteLength(text: string): number {
  return utf8Encode(text).length;
}

function b64CharValue(c: string): number {
  return B64_ALPHABET.indexOf(c);
}

export function base64Encode(bytes: Uint8Array): string {
  let out: string = '';
  let i: number = 0;
  while (i + 2 < bytes.length) {
    const n: number = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    out += B64_ALPHABET.charAt((n >> 18) & 63) + B64_ALPHABET.charAt((n >> 12) & 63)
      + B64_ALPHABET.charAt((n >> 6) & 63) + B64_ALPHABET.charAt(n & 63);
    i += 3;
  }
  if (i < bytes.length) {
    const rem: number = bytes.length - i;
    const n2: number = (bytes[i] << 16) | (rem === 2 ? (bytes[i + 1] << 8) : 0);
    out += B64_ALPHABET.charAt((n2 >> 18) & 63) + B64_ALPHABET.charAt((n2 >> 12) & 63);
    if (rem === 2) {
      out += B64_ALPHABET.charAt((n2 >> 6) & 63) + '=';
    } else {
      out += '==';
    }
  }
  return out;
}

export function base64UrlEncode(bytes: Uint8Array): string {
  let s: string = base64Encode(bytes);
  s = s.split('+').join('-').split('/').join('_');
  while (s.endsWith('=')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/** 严格解码；url=true 时接受 base64url 无填充，url=false 时要求标准 base64（可带 = 填充）。 */
export function base64Decode(input: string, url: boolean): Uint8Array {
  if (typeof input !== 'string' || input.length === 0) {
    throw new AppError('schema_invalid', 'base64_empty');
  }
  let s: string = input;
  if (url) {
    if (s.indexOf('+') >= 0 || s.indexOf('/') >= 0 || s.indexOf('=') >= 0) {
      throw new AppError('schema_invalid', 'base64url_charset');
    }
    s = s.split('-').join('+').split('_').join('/');
    const mod: number = s.length % 4;
    if (mod === 1) { throw new AppError('schema_invalid', 'base64url_length'); }
    while (s.length % 4 !== 0) { s += '='; }
  } else {
    if (s.length % 4 !== 0) { throw new AppError('schema_invalid', 'base64_length'); }
  }
  let pad: number = 0;
  while (pad < s.length && s.charAt(s.length - 1 - pad) === '=') { pad++; }
  if (pad > 2) { throw new AppError('schema_invalid', 'base64_padding'); }
  const bodyLen: number = s.length - pad;
  const outLen: number = Math.floor(bodyLen / 4) * 3 + (bodyLen % 4 === 2 ? 1 : (bodyLen % 4 === 3 ? 2 : 0));
  if (bodyLen % 4 === 1) { throw new AppError('schema_invalid', 'base64_length'); }
  const out: Uint8Array = new Uint8Array(outLen);
  let o: number = 0;
  for (let i = 0; i < bodyLen; i += 4) {
    const c0: number = b64CharValue(s.charAt(i));
    const c1: number = b64CharValue(s.charAt(i + 1));
    if (c0 < 0 || c1 < 0) { throw new AppError('schema_invalid', 'base64_charset'); }
    const c2: string = i + 2 < bodyLen ? s.charAt(i + 2) : 'A';
    const c3: string = i + 3 < bodyLen ? s.charAt(i + 3) : 'A';
    const v2: number = b64CharValue(c2);
    const v3: number = b64CharValue(c3);
    if (v2 < 0 || v3 < 0) { throw new AppError('schema_invalid', 'base64_charset'); }
    const n: number = (c0 << 18) | (c1 << 12) | (v2 << 6) | v3;
    out[o++] = (n >> 16) & 255;
    if (o < outLen) { out[o++] = (n >> 8) & 255; }
    if (o < outLen) { out[o++] = n & 255; }
  }
  return out;
}

export function concatBytes(arrays: Uint8Array[]): Uint8Array {
  let total: number = 0;
  for (let i = 0; i < arrays.length; i++) { total += arrays[i].length; }
  const out: Uint8Array = new Uint8Array(total);
  let off: number = 0;
  for (let j = 0; j < arrays.length; j++) {
    out.set(arrays[j], off);
    off += arrays[j].length;
  }
  return out;
}

export function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) { return false; }
  let diff: number = 0;
  for (let i = 0; i < a.length; i++) { diff |= a[i] ^ b[i]; }
  return diff === 0;
}

export function bytesToHex(bytes: Uint8Array): string {
  let s: string = '';
  for (let i = 0; i < bytes.length; i++) {
    const h: string = bytes[i].toString(16);
    s += h.length === 1 ? '0' + h : h;
  }
  return s;
}

export function hexToBytes(hex: string): Uint8Array {
  if (hex.length % 2 !== 0) { throw new AppError('schema_invalid', 'hex_length'); }
  const out: Uint8Array = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    const v: number = parseInt(hex.substring(i * 2, i * 2 + 2), 16);
    if (isNaN(v)) { throw new AppError('schema_invalid', 'hex_charset'); }
    out[i] = v;
  }
  return out;
}

// ---------------------------------------------------------------------------
// 协议校验与序列化
// ---------------------------------------------------------------------------

export function isSafeId(value: string): boolean {
  return typeof value === 'string' && value.length === 22 && /^[A-Za-z0-9_-]{22}$/.test(value);
}

export function isValidBase64UrlId(value: string, bytes: number): boolean {
  try {
    const raw: Uint8Array = base64Decode(value, true);
    // canonical：无填充 base64url 重编码必须逐字等于原串（拒绝非规范尾比特/多余填充）。
    return raw.length === bytes && base64UrlEncode(raw) === value;
  } catch (e) {
    return false;
  }
}

export function isRecipientHandle(to: string): boolean {
  if (to.indexOf('|') >= 0) { return false; }
  if (to.startsWith('d:')) { return isSafeId(to.substring(2)); }
  if (to.startsWith('pair:')) { return isSafeId(to.substring(5)); }
  return false;
}

export function isKid(value: string): boolean {
  return typeof value === 'string' && value.length >= 1 && value.length <= 64
    && value.indexOf('|') < 0 && /^[A-Za-z0-9_-]+$/.test(value);
}

// ---------------------------------------------------------------------------
// 通用字段校验（对齐 protocol src/schema.ts 的严格键集/枚举/长度规则）
// ---------------------------------------------------------------------------

function assertExactKeys(value: Object, required: string[], optional: string[], path: string): void {
  const keys: string[] = Object.keys(value as Object);
  for (let i = 0; i < keys.length; i++) {
    if (required.indexOf(keys[i]) < 0 && optional.indexOf(keys[i]) < 0) {
      throw new AppError('schema_invalid', path + '.unknown_field');
    }
  }
  for (let j = 0; j < required.length; j++) {
    if (keys.indexOf(required[j]) < 0) { throw new AppError('schema_invalid', path + '.' + required[j]); }
  }
}

function needText(value: Object | undefined, path: string, minBytes: number, maxBytes: number): string {
  if (typeof value !== 'string') { throw new AppError('schema_invalid', path); }
  const len: number = utf8ByteLength(value);
  if (len < minBytes || len > maxBytes) { throw new AppError('schema_invalid', path); }
  return value;
}

function needInt(value: Object | undefined, path: string, min: number, max: number): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < min || value > max) {
    throw new AppError('schema_invalid', path);
  }
  return value;
}

function needBool(value: Object | undefined, path: string): boolean {
  if (typeof value !== 'boolean') { throw new AppError('schema_invalid', path); }
  return value;
}

function needEnum(value: Object | undefined, path: string, allowed: string[]): string {
  if (typeof value !== 'string' || allowed.indexOf(value) < 0) { throw new AppError('schema_invalid', path); }
  return value;
}

function needObject(value: Object | undefined, path: string): Object {
  if (value === undefined || value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw new AppError('schema_invalid', path);
  }
  return value;
}

function needArray(value: Object | undefined, path: string, maxItems: number): Object[] {
  if (!Array.isArray(value)) { throw new AppError('schema_invalid', path); }
  const arr: Object[] = value as Object[];
  if (arr.length > maxItems) { throw new AppError('schema_invalid', path); }
  return arr;
}

function isSessionIdString(value: string): boolean {
  return value.length >= 1 && value.length <= Limits.MAX_SESSION_ID_BYTES && /^[A-Za-z0-9_.:-]+$/.test(value);
}

function isSafeRefString(value: string): boolean {
  return value.length >= 1 && value.length <= Limits.MAX_ATTACHMENT_REF_BYTES && /^[A-Za-z0-9_.:-]+$/.test(value);
}

function isOpaqueStateString(value: string): boolean {
  return value.length >= 1 && value.length <= 128 && /^[A-Za-z0-9_.:-]+$/.test(value);
}

function validateImageMagic(mediaType: string, bytes: Uint8Array, path: string): void {
  let ok: boolean = false;
  if (mediaType === 'image/png') {
    ok = bytes.length >= 8 && bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47
      && bytes[4] === 0x0d && bytes[5] === 0x0a && bytes[6] === 0x1a && bytes[7] === 0x0a;
  } else if (mediaType === 'image/jpeg') {
    ok = bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
  } else if (mediaType === 'image/gif') {
    ok = bytes.length >= 6 && bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x38
      && (bytes[4] === 0x37 || bytes[4] === 0x39) && bytes[5] === 0x61;
  } else if (mediaType === 'image/webp') {
    ok = bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46
      && bytes[8] === 0x57 && bytes[9] === 0x45 && bytes[10] === 0x42 && bytes[11] === 0x50;
  }
  if (!ok) { throw new AppError('schema_invalid', path); }
}

export function validateOuterEnvelope(env: OuterEnvelope): OuterEnvelope {
  const rec: OuterEnvelope = needObject(env as Object, 'envelope') as OuterEnvelope;
  assertExactKeys(rec, ['v', 't', 'to', 'seq', 'kid', 'n', 'ct'], [], 'envelope');
  if (rec.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
  if (env.t !== 'e2e') { throw new AppError('schema_invalid', 'envelope.t'); }
  if (!isRecipientHandle(env.to)) { throw new AppError('schema_invalid', 'envelope.to'); }
  if (!Number.isSafeInteger(env.seq) || env.seq < 1 || env.seq > Limits.MAX_FRAME_SEQ) {
    throw new AppError('schema_invalid', 'envelope.seq');
  }
  if (!isKid(env.kid)) { throw new AppError('schema_invalid', 'envelope.kid'); }
  if (!isValidBase64UrlId(env.n, Limits.NONCE_BYTES)) { throw new AppError('schema_invalid', 'envelope.n'); }
  if (base64Decode(env.ct, true).length < Limits.GCM_TAG_BYTES) { throw new AppError('schema_invalid', 'envelope.ct'); }
  return env;
}

export function buildAadString(to: string, seq: number, kid: string, n: string): string {
  return KdfInfo.AAD_PREFIX + '|' + to + '|' + seq + '|' + kid + '|' + n;
}

export function serializeEnvelope(env: OuterEnvelope): string {
  validateOuterEnvelope(env);
  const ordered: OuterEnvelope = {
    v: env.v, t: env.t, to: env.to, seq: env.seq, kid: env.kid, n: env.n, ct: env.ct
  };
  const json: string = JSON.stringify(ordered);
  if (utf8ByteLength(json) > Limits.MAX_WSS_FRAME_BYTES) {
    throw new AppError('too_large', 'The payload is too large.');
  }
  return json;
}

export function parseEnvelopeText(text: string): OuterEnvelope {
  if (utf8ByteLength(text) > Limits.MAX_WSS_FRAME_BYTES) {
    throw new AppError('too_large', 'The payload is too large.');
  }
  let parsed: OuterEnvelope;
  try {
    parsed = JSON.parse(text) as OuterEnvelope;
  } catch (e) {
    throw new AppError('schema_invalid', 'envelope_json');
  }
  return validateOuterEnvelope(parsed);
}

export function serializeInnerMessage(inner: InnerMessage): string {
  const json: string = JSON.stringify(inner);
  if (utf8ByteLength(json) > Limits.MAX_PLAINTEXT_JSON_BYTES) {
    throw new AppError('too_large', 'The payload is too large.');
  }
  return json;
}

export function validateWireError(err: WireError): WireError {
  needObject(err as Object, 'error');
  assertExactKeys(err as Object, ['code', 'message', 'retryable'], ['retryAfterMs'], 'error');
  if (typeof err.code !== 'string' || !isWireErrorCode(err.code)) {
    throw new AppError('schema_invalid', 'error.code');
  }
  // 2026-12-24 兼容 shared protocol 白名单：invalid_argument 允许固定目录 message 及精确
  // archived / pin_unsupported / unknown method；其它 code 仍严格按固定目录，未知 message 拒绝。
  if (!isAllowedWireErrorMessage(err.code, err.message)) {
    throw new AppError('schema_invalid', 'error.message');
  }
  const defaultRetry: boolean = wireErrorRetryable(err.code);
  if (typeof err.retryable !== 'boolean' || (err.retryable !== defaultRetry && err.code !== 'conflict')) {
    throw new AppError('schema_invalid', 'error.retryable');
  }
  if (err.retryAfterMs !== undefined) {
    if (!Number.isSafeInteger(err.retryAfterMs) || err.retryAfterMs < 1 || err.retryAfterMs > Limits.MAX_RETRY_AFTER_MS) {
      throw new AppError('schema_invalid', 'error.retryAfterMs');
    }
  }
  return err;
}

export function validateInnerMessage(value: InnerMessage): InnerMessage {
  const rec: InnerMessage = needObject(value as Object, 'inner') as InnerMessage;
  if (rec.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
  if (!isValidBase64UrlId(rec.id, Limits.ID_BYTES)) { throw new AppError('schema_invalid', 'inner.id'); }
  if (rec.kind === 'req') {
    const req: InnerRequest = rec as InnerRequest;
    assertExactKeys(req as Object, ['v', 'id', 'kind', 'method', 'params', 'ts'], [], 'inner.request');
    if (BUSINESS_METHODS.indexOf(req.method) < 0) { throw new AppError('schema_invalid', 'inner.method'); }
    if (typeof req.params !== 'object' || req.params === null || Array.isArray(req.params)) {
      throw new AppError('schema_invalid', 'inner.params');
    }
    if (!Number.isSafeInteger(req.ts) || req.ts < 0) { throw new AppError('schema_invalid', 'inner.ts'); }
    validateRequestParams(req.method, req.params as Object);
    return value;
  }
  if (rec.kind === 'res') {
    const res: InnerResponse = rec as InnerResponse;
    if (typeof res.ok !== 'boolean') { throw new AppError('schema_invalid', 'res.ok'); }
    if (res.ok) {
      const okRes: InnerResponseSuccess = rec as InnerResponseSuccess;
      assertExactKeys(okRes as Object, ['v', 'id', 'kind', 'ok', 'result', 'ts'], [], 'inner.response');
      if (typeof okRes.result !== 'object' || okRes.result === null || Array.isArray(okRes.result)) {
        throw new AppError('schema_invalid', 'res.result');
      }
    } else {
      const failure: InnerResponseFailure = rec as InnerResponseFailure;
      assertExactKeys(failure as Object, ['v', 'id', 'kind', 'ok', 'error', 'ts'], [], 'inner.response');
      validateWireError(failure.error);
    }
    if (!Number.isSafeInteger(rec.ts) || rec.ts < 0) { throw new AppError('schema_invalid', 'res.ts'); }
    return value;
  }
  if (rec.kind === 'evt') {
    const evt: InnerEvent = rec as InnerEvent;
    assertExactKeys(evt as Object, ['v', 'id', 'kind', 'method', 'params', 'ts'], [], 'inner.event');
    if (EVENT_METHODS.indexOf(evt.method) < 0) { throw new AppError('schema_invalid', 'evt.method'); }
    if (typeof evt.ts !== 'number' || !Number.isSafeInteger(evt.ts) || evt.ts < 0) {
      throw new AppError('schema_invalid', 'evt.ts');
    }
    const evtParams: Object = needObject(evt.params as Object, 'evt.params');
    assertExactKeys(evtParams, ['item'], [], 'evt.params');
    const evtParamView: EventParamsView = evtParams as EventParamsView;
    validateProjectedItem(needObject(evtParamView.item, 'evt.params.item'));
    return value;
  }
  throw new AppError('schema_invalid', 'inner.kind');
}

/** 严格校验请求参数（与 protocol src/schema.ts validateRequestParams 对齐：未知字段报错）。 */
export function validateRequestParams(method: string, value: Object): Object {
  const obj: Object = needObject(value, 'params');
  if (method === 'session.list') {
    assertExactKeys(obj, [], ['cursor', 'archived', 'query', 'workspaceScope', 'eventCursor', 'lastMessageAt'], 'session.list.params');
    const p: SessionListParams = obj as SessionListParams;
    if (p.cursor !== undefined) {
      const cur: string = needText(p.cursor, 'session.list.cursor', 1, Limits.MAX_CURSOR_BYTES);
      if (!isSafeRefString(cur)) { throw new AppError('schema_invalid', 'session.list.cursor'); }
    }
    if (p.archived !== undefined) {
      if (typeof p.archived !== 'string'
        || ['all', 'active', 'archived', 'none'].indexOf(p.archived) < 0) {
        throw new AppError('schema_invalid', 'session.list.archived');
      }
    }
    if (p.query !== undefined) {
      needText(p.query, 'session.list.query', 0, Limits.MAX_QUERY_BYTES);
      if (p.query.indexOf('\u0000') >= 0) { throw new AppError('schema_invalid', 'session.list.query'); }
    }
    if (p.workspaceScope !== undefined) {
      if (typeof p.workspaceScope !== 'string'
        || ['all', 'phone', 'pc'].indexOf(p.workspaceScope) < 0) {
        throw new AppError('schema_invalid', 'session.list.workspaceScope');
      }
    }
    if (p.eventCursor !== undefined && typeof p.eventCursor !== 'boolean') {
      throw new AppError('schema_invalid', 'session.list.eventCursor');
    }
    if (p.lastMessageAt !== undefined && p.lastMessageAt !== true) {
      throw new AppError('schema_invalid', 'session.list.lastMessageAt');
    }
  } else if (method === 'session.archive') {
    assertExactKeys(obj, ['sessionId'], ['archived'], 'session.archive.params');
    const pa: SessionArchiveParams = obj as SessionArchiveParams;
    if (typeof pa.sessionId !== 'string' || !isSessionIdString(pa.sessionId)) {
      throw new AppError('schema_invalid', 'session.archive.sessionId');
    }
    if (pa.archived !== undefined && typeof pa.archived !== 'boolean') {
      throw new AppError('schema_invalid', 'session.archive.archived');
    }
  } else if (method === 'session.create') {
    assertExactKeys(obj, ['requestId'], [], 'session.create.params');
    const p2: SessionCreateParams = obj as SessionCreateParams;
    if (!isSafeId(p2.requestId)) { throw new AppError('schema_invalid', 'session.create.requestId'); }
  } else if (method === 'session.history') {
    assertExactKeys(obj, ['sessionId'], ['beforeSeq', 'limit', 'includeSource'], 'session.history.params');
    const p3: SessionHistoryParams = obj as SessionHistoryParams;
    if (typeof p3.sessionId !== 'string' || !isSessionIdString(p3.sessionId)) {
      throw new AppError('schema_invalid', 'session.history.sessionId');
    }
    if (p3.beforeSeq !== undefined && (!Number.isSafeInteger(p3.beforeSeq) || p3.beforeSeq < 0)) {
      throw new AppError('schema_invalid', 'session.history.beforeSeq');
    }
    if (p3.limit !== undefined && (!Number.isSafeInteger(p3.limit) || p3.limit < 1 || p3.limit > 50)) {
      throw new AppError('schema_invalid', 'session.history.limit');
    }
    if (p3.includeSource !== undefined) {
      // 0.4.4：仅 boolean true / 字符串 "1" 合法（与网关线缆层归一化规则一致；其余值 fail-closed）。
      const includeOk: boolean = (typeof p3.includeSource === 'boolean' && p3.includeSource === true)
        || p3.includeSource === '1';
      if (!includeOk) { throw new AppError('schema_invalid', 'session.history.includeSource'); }
    }
  } else if (method === 'session.prompt') {
    assertExactKeys(obj, ['sessionId', 'requestId', 'mode', 'content'], [], 'session.prompt.params');
    const p4: SessionPromptParams = obj as SessionPromptParams;
    if (typeof p4.sessionId !== 'string' || !isSessionIdString(p4.sessionId)
      || !isSafeId(p4.requestId) || p4.mode !== 'queue') {
      throw new AppError('schema_invalid', 'session.prompt.params');
    }
    validatePromptContent(p4.content as Object);
  } else if (method === 'session.await') {
    assertExactKeys(obj, ['sessionId'], ['afterSeq', 'timeoutMs'], 'session.await.params');
    const p5: SessionAwaitParams = obj as SessionAwaitParams;
    if (typeof p5.sessionId !== 'string' || !isSessionIdString(p5.sessionId)) {
      throw new AppError('schema_invalid', 'session.await.sessionId');
    }
    if (p5.afterSeq !== undefined && (!Number.isSafeInteger(p5.afterSeq) || p5.afterSeq < 0)) {
      throw new AppError('schema_invalid', 'session.await.afterSeq');
    }
    if (p5.timeoutMs !== undefined && (!Number.isSafeInteger(p5.timeoutMs) || p5.timeoutMs < 1 || p5.timeoutMs > 60000)) {
      throw new AppError('schema_invalid', 'session.await.timeoutMs');
    }
  } else if (method === 'session.pin' || method === 'session.unpin') {
    // 2026-12-24 置顶联动：{sessionId} 精确键集；sessionId 合法（非空、≤128 字节、安全字符）。
    assertExactKeys(obj, ['sessionId'], [], method + '.params');
    const pp: SessionPinParams = obj as SessionPinParams;
    if (typeof pp.sessionId !== 'string' || !isSessionIdString(pp.sessionId)) {
      throw new AppError('schema_invalid', method + '.sessionId');
    }
  } else if (method === 'session.pinSet') {
    // 2026-12-24 置顶联动：无键 {}。
    assertExactKeys(obj, [], [], 'session.pinSet.params');
  } else if (method === 'voice.transcribe') {
    assertExactKeys(obj, ['mediaType', 'data'], ['durationMs'], 'voice.transcribe.params');
    const p6: VoiceTranscribeParams = obj as VoiceTranscribeParams;
    if (p6.mediaType !== 'audio/wav') { throw new AppError('schema_invalid', 'voice.mediaType'); }
    if (typeof p6.data !== 'string') { throw new AppError('schema_invalid', 'voice.data'); }
    const wav: Uint8Array = base64Decode(p6.data, false);
    validateWav(wav);
    if (p6.durationMs !== undefined && (!Number.isSafeInteger(p6.durationMs) || p6.durationMs < 1 || p6.durationMs > Limits.MAX_AUDIO_MS)) {
      throw new AppError('schema_invalid', 'voice.durationMs');
    }
  } else if (method === 'attachments.get') {
    assertExactKeys(obj, ['sessionId', 'attachmentRef'], ['maxBytes'], 'attachments.get.params');
    const p7: AttachmentsGetParams = obj as AttachmentsGetParams;
    if (typeof p7.sessionId !== 'string' || !isSessionIdString(p7.sessionId)) {
      throw new AppError('schema_invalid', 'attachments.get.sessionId');
    }
    if (typeof p7.attachmentRef !== 'string' || !isSafeRefString(p7.attachmentRef)
      || p7.attachmentRef.indexOf('/') >= 0 || p7.attachmentRef.indexOf('..') >= 0) {
      throw new AppError('schema_invalid', 'attachments.get.attachmentRef');
    }
    if (p7.maxBytes !== undefined && (!Number.isSafeInteger(p7.maxBytes) || p7.maxBytes < 1 || p7.maxBytes > Limits.MAX_IMAGE_BYTES)) {
      throw new AppError('schema_invalid', 'attachments.get.maxBytes');
    }
  } else if (method === 'session.attachments.list') {
    assertExactKeys(obj, ['sessionId'], [], 'session.attachments.list.params');
    const p8: SessionAttachmentsListParams = obj as SessionAttachmentsListParams;
    if (typeof p8.sessionId !== 'string' || !isSessionIdString(p8.sessionId)) {
      throw new AppError('schema_invalid', 'session.attachments.list.sessionId');
    }
  } else {
    throw new AppError('schema_invalid', 'inner.method');
  }
  return value;
}

/** 校验 prompt content：至少一段非空白文本或一张图片；图片 magic/大小/数量。 */
export function validatePromptContent(content: Object): PromptContent[] {
  const arr: Object[] = needArray(content, 'session.prompt.content', Limits.MAX_CONTENT_ITEMS);
  if (arr.length < 1) { throw new AppError('schema_invalid', 'session.prompt.content'); }
  const out: PromptContent[] = [];
  let hasText: boolean = false;
  let images: number = 0;
  let totalImageBytes: number = 0;
  let textBytes: number = 0;
  for (let i = 0; i < arr.length; i++) {
    const rawItem: Object = needObject(arr[i], 'session.prompt.content[' + i + ']');
    const item: PromptContent = rawItem as PromptContent;
    if (item.type === 'text') {
      assertExactKeys(rawItem, ['type', 'text'], [], 'prompt.text');
      const tc: TextContent = rawItem as TextContent;
      if (typeof tc.text !== 'string') { throw new AppError('schema_invalid', 'prompt.text'); }
      textBytes += utf8ByteLength(tc.text);
      if (tc.text.trim().length > 0) { hasText = true; }
      out.push({ type: 'text', text: tc.text });
    } else if (item.type === 'image') {
      assertExactKeys(rawItem, ['type', 'mediaType', 'data'], ['name'], 'prompt.image');
      const ic: ImageContent = rawItem as ImageContent;
      const mediaType: string = needEnum(ic.mediaType, 'prompt.image.mediaType', IMAGE_MEDIA_TYPES);
      if (typeof ic.data !== 'string') { throw new AppError('schema_invalid', 'prompt.image.data'); }
      const raw: Uint8Array = base64Decode(ic.data, false);
      if (raw.length > Limits.MAX_IMAGE_BYTES) { throw new AppError('too_large', 'The payload is too large.'); }
      validateImageMagic(mediaType, raw, 'prompt.image.data');
      images++;
      totalImageBytes += raw.length;
      const img: ImageContent = { type: 'image', mediaType: mediaType, data: ic.data };
      if (ic.name !== undefined) {
        if (typeof ic.name !== 'string' || utf8ByteLength(ic.name) > 128) {
          throw new AppError('schema_invalid', 'prompt.image.name');
        }
        img.name = ic.name;
      }
      out.push(img);
    } else {
      throw new AppError('schema_invalid', 'prompt.content.type');
    }
  }
  if (!hasText && images === 0) { throw new AppError('invalid_argument', 'The request is invalid.'); }
  if (images > Limits.MAX_IMAGES || totalImageBytes > Limits.MAX_TOTAL_IMAGE_BYTES || textBytes > Limits.MAX_TEXT_BYTES) {
    throw new AppError('too_large', 'The payload is too large.');
  }
  return out;
}

// ---------------------------------------------------------------------------
// 结果投影 / 结果形状校验（对齐 protocol v1 P2b）
// ---------------------------------------------------------------------------

export function validateProjectedImage(value: Object): ProjectedImage {
  const obj: ProjectedImage = needObject(value, 'item.image') as ProjectedImage;
  assertExactKeys(obj, ['attachmentRef', 'mediaType'], ['width', 'height', 'size'], 'item.image');
  if (typeof obj.attachmentRef !== 'string' || !isSafeRefString(obj.attachmentRef)) {
    throw new AppError('schema_invalid', 'item.image.attachmentRef');
  }
  const mediaType: string = needEnum(obj.mediaType, 'item.image.mediaType', IMAGE_MEDIA_TYPES);
  const out: ProjectedImage = { attachmentRef: obj.attachmentRef, mediaType: mediaType };
  if (obj.width !== undefined) { out.width = needInt(obj.width, 'item.image.width', 0, 100000); }
  if (obj.height !== undefined) { out.height = needInt(obj.height, 'item.image.height', 0, 100000); }
  if (obj.size !== undefined) { out.size = needInt(obj.size, 'item.image.size', 0, Limits.MAX_IMAGE_BYTES); }
  return out;
}

export function validateProjectedItem(value: Object): ProjectedItem {
  const obj: Object = needObject(value, 'item');
  const type: string = needEnum((obj as ProjectedMessage).type, 'item.type', ['message', 'turn_end']);
  if (type === 'message') {
    assertExactKeys(obj, ['type', 'seq', 'role', 'time', 'text'],
      ['requestId', 'source', 'truncated', 'interrupted', 'attachments', 'images'], 'item');
    const raw: ProjectedMessage = obj as ProjectedMessage;
    const seq: number = needInt(raw.seq, 'item.seq', 0, Limits.MAX_FRAME_SEQ);
    const role: string = needEnum(raw.role, 'item.role', ['user', 'assistant']);
    const time: number = needInt(raw.time, 'item.time', 0, Limits.MAX_FRAME_SEQ);
    const text: string = needText(raw.text, 'item.text', 0, Limits.MAX_PROJECTED_TEXT_BYTES);
    const msg: ProjectedMessage = { type: 'message', seq: seq, role: role, time: time, text: text };
    if (raw.requestId !== undefined) {
      if (typeof raw.requestId !== 'string' || !isSafeId(raw.requestId)) {
        throw new AppError('schema_invalid', 'item.requestId');
      }
      msg.requestId = raw.requestId;
    }
    if (raw.source !== undefined) {
      // 0.4.4 fail-closed：source 仅允许出现在 role=user 项（assistant 带即拒）；枚举 phone|pc。
      // turn_end 项严格键集不含 source（携带即 schema_invalid）；不带参请求网关绝不下发本键。
      if (role !== 'user') { throw new AppError('schema_invalid', 'item.source'); }
      msg.source = needEnum(raw.source, 'item.source', MESSAGE_SOURCES);
    }
    if (raw.truncated !== undefined) { msg.truncated = needBool(raw.truncated, 'item.truncated'); }
    if (raw.interrupted !== undefined) { msg.interrupted = needBool(raw.interrupted, 'item.interrupted'); }
    if (raw.attachments !== undefined) {
      msg.attachments = needInt(raw.attachments, 'item.attachments', 0, Limits.MAX_IMAGES);
    }
    if (raw.images !== undefined) {
      if (role !== 'assistant') { throw new AppError('schema_invalid', 'item.images'); }
      const arr: Object[] = needArray(raw.images, 'item.images', Limits.MAX_IMAGES);
      const imgs: ProjectedImage[] = [];
      for (let i = 0; i < arr.length; i++) { imgs.push(validateProjectedImage(arr[i])); }
      msg.images = imgs;
    }
    return msg;
  }
  assertExactKeys(obj, ['type', 'seq', 'turn', 'reason'], [], 'item');
  const rawTurn: ProjectedTurnEnd = obj as ProjectedTurnEnd;
  const seq2: number = needInt(rawTurn.seq, 'item.seq', 0, Limits.MAX_FRAME_SEQ);
  const turn: number = needInt(rawTurn.turn, 'item.turn', 0, Limits.MAX_FRAME_SEQ);
  const reason: string = needEnum(rawTurn.reason, 'item.reason', TURN_END_REASONS);
  const turnEnd: ProjectedTurnEnd = { type: 'turn_end', seq: seq2, turn: turn, reason: reason };
  return turnEnd;
}

function validateProjectedItems(value: Object, path: string): ProjectedItem[] {
  const arr: Object[] = needArray(value, path, Limits.MAX_PROJECTED_ITEMS);
  const out: ProjectedItem[] = [];
  for (let i = 0; i < arr.length; i++) { out.push(validateProjectedItem(arr[i])); }
  return out;
}

export function validateSessionSummary(value: Object): SessionSummary {
  const obj: SessionSummary = needObject(value, 'session') as SessionSummary;
  assertExactKeys(obj, ['sessionId', 'updatedAt', 'running', 'agentAvailable'],
    ['title', 'archived', 'workspaceId', 'workspaceTitle', 'workspacePath', 'lastMessageAt'], 'session');
  if (typeof obj.sessionId !== 'string' || !isSessionIdString(obj.sessionId)) {
    throw new AppError('schema_invalid', 'session.sessionId');
  }
  const updatedAt: number = needInt(obj.updatedAt, 'session.updatedAt', 0, Limits.MAX_FRAME_SEQ);
  const running: boolean = needBool(obj.running, 'session.running');
  const agentAvailable: boolean = needBool(obj.agentAvailable, 'session.agentAvailable');
  const out: SessionSummary = {
    sessionId: obj.sessionId, updatedAt: updatedAt, running: running, agentAvailable: agentAvailable
  };
  if (obj.title !== undefined) { out.title = needText(obj.title, 'session.title', 0, Limits.MAX_TITLE_BYTES); }
  if (obj.archived !== undefined) { out.archived = needBool(obj.archived, 'session.archived'); }
  if (obj.workspaceId !== undefined) {
    const wid: string = needText(obj.workspaceId, 'session.workspaceId', 1, Limits.MAX_WORKSPACE_ID_BYTES);
    // 与 protocol schema 对齐：workspaceId 为安全字符（SAFE_REF_RE）。
    if (!/^[A-Za-z0-9_.:-]+$/.test(wid)) { throw new AppError('schema_invalid', 'session.workspaceId'); }
    out.workspaceId = wid;
  }
  if (obj.workspaceTitle !== undefined) {
    out.workspaceTitle = needText(obj.workspaceTitle, 'session.workspaceTitle', 0, Limits.MAX_WORKSPACE_TITLE_BYTES);
  }
  if (obj.workspacePath !== undefined) {
    const wpath: string = needText(obj.workspacePath, 'session.workspacePath', 1, Limits.MAX_WORKSPACE_PATH_BYTES);
    if (wpath.indexOf('\u0000') >= 0) { throw new AppError('schema_invalid', 'session.workspacePath'); }
    out.workspacePath = wpath;
  }
  if (obj.lastMessageAt !== undefined) {
    out.lastMessageAt = needInt(obj.lastMessageAt, 'session.lastMessageAt', 0, Limits.MAX_FRAME_SEQ);
  }
  return out;
}

export function validateSessionArchiveResult(value: Object): SessionArchiveResult {
  const obj: SessionArchiveResult = needObject(value, 'result') as SessionArchiveResult;
  assertExactKeys(obj, ['sessionId', 'archived'], [], 'result');
  if (typeof obj.sessionId !== 'string' || !isSessionIdString(obj.sessionId)) {
    throw new AppError('schema_invalid', 'result.sessionId');
  }
  return { sessionId: obj.sessionId, archived: needBool(obj.archived, 'result.archived') };
}

/**
 * 2026-12-24 置顶联动：严格解析 {pinnedSessionIds: string[]}。
 * 数组 ≤1000；每项为合法 sessionId；唯一（重复即 schema_invalid，不静默去重）；保持 Host 顺序。
 */
export function validateSessionPinResult(value: Object): SessionPinResult {
  const obj: SessionPinResult = needObject(value, 'result') as SessionPinResult;
  assertExactKeys(obj, ['pinnedSessionIds'], [], 'result');
  const arr: Object[] = needArray(obj.pinnedSessionIds, 'result.pinnedSessionIds', MAX_PINNED_SESSION_IDS);
  const ids: string[] = [];
  const seen = new Set<string>();
  for (let i = 0; i < arr.length; i++) {
    const raw: Object = arr[i];
    if (typeof raw !== 'string' || !isSessionIdString(raw as string)) {
      throw new AppError('schema_invalid', 'result.pinnedSessionIds');
    }
    const id: string = raw as string;
    if (seen.has(id)) { throw new AppError('schema_invalid', 'result.pinnedSessionIds'); }
    seen.add(id);
    ids.push(id);
  }
  return { pinnedSessionIds: ids };
}

export function validateSessionListResult(value: Object): SessionListResult {
  const obj: SessionListResult = needObject(value, 'result') as SessionListResult;
  assertExactKeys(obj, ['items', 'nextCursor'], ['archiveSupported', 'pinSupported',
    'eventEpoch', 'streamRevision', 'sessionEvents'], 'result');
  const arr: Object[] = needArray(obj.items, 'result.items', Limits.MAX_LIST_ITEMS);
  const items: SessionSummary[] = [];
  for (let i = 0; i < arr.length; i++) { items.push(validateSessionSummary(arr[i])); }
  let nextCursor: string | null = null;
  if (obj.nextCursor !== null) {
    if (typeof obj.nextCursor !== 'string') { throw new AppError('schema_invalid', 'result.nextCursor'); }
    const cur: string = needText(obj.nextCursor, 'result.nextCursor', 1, Limits.MAX_CURSOR_BYTES);
    if (!isSafeRefString(cur)) { throw new AppError('schema_invalid', 'result.nextCursor'); }
    nextCursor = cur;
  }
  const out: SessionListResult = { items: items, nextCursor: nextCursor };
  if (obj.archiveSupported !== undefined) {
    out.archiveSupported = needBool(obj.archiveSupported, 'result.archiveSupported');
  }
  if (obj.pinSupported !== undefined) {
    out.pinSupported = needBool(obj.pinSupported, 'result.pinSupported');
  }
  // P2 opt-in 事件游标字段：原样透传，由能力解析器按严格 U5 口径判定（非法即 Unsupported，不让整次
  // 列表请求因能力字段损坏而失败）。旧网关不带这三个字段时 out 形状与旧版逐字一致。
  if (obj.eventEpoch !== undefined) {
    out.eventEpoch = obj.eventEpoch as string;
  }
  if (obj.streamRevision !== undefined) {
    out.streamRevision = obj.streamRevision as number;
  }
  if (obj.sessionEvents !== undefined) {
    out.sessionEvents = obj.sessionEvents as SessionListEventsCapability;
  }
  return out;
}

export function validateSessionCreateResult(value: Object): SessionCreateResult {
  const obj: SessionCreateResult = needObject(value, 'result') as SessionCreateResult;
  assertExactKeys(obj, ['sessionId'], ['agentPreset'], 'result');
  if (typeof obj.sessionId !== 'string' || !isSessionIdString(obj.sessionId)) {
    throw new AppError('schema_invalid', 'result.sessionId');
  }
  const out: SessionCreateResult = { sessionId: obj.sessionId };
  if (obj.agentPreset !== undefined) {
    out.agentPreset = needText(obj.agentPreset, 'result.agentPreset', 1, 64);
  }
  return out;
}

export function validateSessionHistoryResult(value: Object): SessionHistoryResult {
  const obj: SessionHistoryResult = needObject(value, 'result') as SessionHistoryResult;
  assertExactKeys(obj, ['items', 'hasMore'], ['nextCursor'], 'result');
  const items: ProjectedItem[] = validateProjectedItems(obj.items as Object, 'result.items');
  const hasMore: boolean = needBool(obj.hasMore, 'result.hasMore');
  const out: SessionHistoryResult = { items: items, hasMore: hasMore };
  if (obj.nextCursor !== undefined) {
    if (obj.nextCursor === null) {
      out.nextCursor = null;
    } else {
      out.nextCursor = needInt(obj.nextCursor, 'result.nextCursor', 0, Limits.MAX_FRAME_SEQ);
    }
  }
  return out;
}

export function validateSessionPromptResult(value: Object): SessionPromptResult {
  const obj: SessionPromptResult = needObject(value, 'result') as SessionPromptResult;
  assertExactKeys(obj, ['accepted', 'requestId', 'sessionId'], [], 'result');
  if (obj.accepted !== true) { throw new AppError('schema_invalid', 'result.accepted'); }
  if (!isSafeId(obj.requestId)) { throw new AppError('schema_invalid', 'result.requestId'); }
  if (typeof obj.sessionId !== 'string' || !isSessionIdString(obj.sessionId)) {
    throw new AppError('schema_invalid', 'result.sessionId');
  }
  return { accepted: true, requestId: obj.requestId, sessionId: obj.sessionId };
}

/**
 * session.await 结果：status 三态 + 不透明 state 字符串（只校验形状，不解析其内部结构）。
 * truncated 表示 Host wait 因 maxMessages 省略了更早助手消息。
 */
export function validateSessionAwaitResult(value: Object): SessionAwaitResult {
  const obj: SessionAwaitResult = needObject(value, 'result') as SessionAwaitResult;
  assertExactKeys(obj, ['status', 'state', 'items'], ['truncated'], 'result');
  const status: string = needEnum(obj.status, 'result.status', AWAIT_STATUSES);
  if (typeof obj.state !== 'string' || !isOpaqueStateString(obj.state)) {
    throw new AppError('schema_invalid', 'result.state');
  }
  const items: ProjectedItem[] = validateProjectedItems(obj.items as Object, 'result.items');
  const out: SessionAwaitResult = { status: status, state: obj.state, items: items };
  if (obj.truncated !== undefined) { out.truncated = needBool(obj.truncated, 'result.truncated'); }
  return out;
}

export function validateVoiceTranscribeResult(value: Object): VoiceTranscribeResult {
  const obj: VoiceTranscribeResult = needObject(value, 'result') as VoiceTranscribeResult;
  assertExactKeys(obj, ['text'], ['language'], 'result');
  const text: string = needText(obj.text, 'result.text', 0, Limits.MAX_TEXT_BYTES);
  const out: VoiceTranscribeResult = { text: text };
  if (obj.language !== undefined) {
    if (typeof obj.language !== 'string' || !/^[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8}){0,4}$/.test(obj.language)) {
      throw new AppError('schema_invalid', 'result.language');
    }
    out.language = obj.language;
  }
  return out;
}

export function validateAttachmentsGetResult(value: Object): AttachmentsGetResult {
  const obj: AttachmentsGetResult = needObject(value, 'result') as AttachmentsGetResult;
  assertExactKeys(obj, ['attachmentRef', 'mediaType', 'data', 'size'], [], 'result');
  if (typeof obj.attachmentRef !== 'string' || !isSafeRefString(obj.attachmentRef)) {
    throw new AppError('schema_invalid', 'result.attachmentRef');
  }
  const mediaType: string = needEnum(obj.mediaType, 'result.mediaType', IMAGE_MEDIA_TYPES);
  if (typeof obj.data !== 'string') { throw new AppError('schema_invalid', 'result.data'); }
  const decoded: Uint8Array = base64Decode(obj.data, false);
  if (decoded.length < 1 || decoded.length > Limits.MAX_IMAGE_BYTES) {
    throw new AppError('schema_invalid', 'result.data');
  }
  const size: number = needInt(obj.size, 'result.size', 1, Limits.MAX_IMAGE_BYTES);
  if (size !== decoded.length) { throw new AppError('schema_invalid', 'result.size'); }
  validateImageMagic(mediaType, decoded, 'result.data');
  return { attachmentRef: obj.attachmentRef, mediaType: mediaType, data: obj.data, size: size };
}

/**
 * 严格解析 session.attachments.list 结果（纯逻辑，host 可测）。
 * 形状：{ images: [{ seq, attachmentRef, mediaType, width?, height?, size? }] }。
 * 约束：images 数组 ≤256；每项仅允许上述键；seq 非负整数；attachmentRef 非空安全串；
 * mediaType ∈ IMAGE_MEDIA_TYPES；width/height 0..100000；size 0..4MiB。非法即抛 AppError('schema_invalid')。
 * 不重排输入（顺序由网关按 seq 升序保证；合并逻辑不依赖顺序）。
 */
export function parseAttachmentList(value: Object): SessionAttachmentsListResult {
  const obj: Object = needObject(value, 'result');
  assertExactKeys(obj, ['images'], [], 'result');
  const result: SessionAttachmentsListResult = obj as SessionAttachmentsListResult;
  const arr: Object[] = needArray(result.images, 'result.images', MAX_SESSION_ATTACHMENT_LIST_IMAGES);
  const images: SessionImageRef[] = [];
  for (let i = 0; i < arr.length; i++) {
    const path: string = 'result.images[' + i + ']';
    const rawObj: Object = needObject(arr[i], path);
    assertExactKeys(rawObj, ['seq', 'attachmentRef', 'mediaType'], ['width', 'height', 'size'], path);
    const raw: SessionImageRef = rawObj as SessionImageRef;
    const seq: number = needInt(raw.seq, path + '.seq', 0, Limits.MAX_FRAME_SEQ);
    if (typeof raw.attachmentRef !== 'string' || !isSafeRefString(raw.attachmentRef)
      || raw.attachmentRef.indexOf('/') >= 0 || raw.attachmentRef.indexOf('..') >= 0) {
      throw new AppError('schema_invalid', path + '.attachmentRef');
    }
    const mediaType: string = needEnum(raw.mediaType, path + '.mediaType', IMAGE_MEDIA_TYPES);
    const img: SessionImageRef = {
      seq: seq,
      attachmentRef: raw.attachmentRef,
      mediaType: mediaType
    };
    if (raw.width !== undefined) { img.width = needInt(raw.width, path + '.width', 0, 100000); }
    if (raw.height !== undefined) { img.height = needInt(raw.height, path + '.height', 0, 100000); }
    if (raw.size !== undefined) { img.size = needInt(raw.size, path + '.size', 0, Limits.MAX_IMAGE_BYTES); }
    images.push(img);
  }
  return { images: images };
}

/** 按方法名校验 result（SessionService.unwrap 调用；未知方法报错）。 */
export function validateResult(method: string, result: Object): Object {
  if (method === 'session.list') { return validateSessionListResult(result) as Object; }
  if (method === 'session.archive') { return validateSessionArchiveResult(result) as Object; }
  if (method === 'session.pin' || method === 'session.unpin' || method === 'session.pinSet') {
    return validateSessionPinResult(result) as Object;
  }
  if (method === 'session.create') { return validateSessionCreateResult(result) as Object; }
  if (method === 'session.history') { return validateSessionHistoryResult(result) as Object; }
  if (method === 'session.prompt') { return validateSessionPromptResult(result) as Object; }
  if (method === 'session.await') { return validateSessionAwaitResult(result) as Object; }
  if (method === 'voice.transcribe') { return validateVoiceTranscribeResult(result) as Object; }
  if (method === 'attachments.get') { return validateAttachmentsGetResult(result) as Object; }
  if (method === 'session.attachments.list') { return parseAttachmentList(result) as Object; }
  throw new AppError('schema_invalid', 'result.method');
}

/**
 * 验收辅助：断言 await.state 不被解析为业务语义（只用于测试/文档）。
 * state 是 1..128B 不透明安全串（如网关实现编码 "c:<cursor>.a:0.r:0.p:0"），客户端只透传。
 */
export function awaitStateIsOpaque(state: string): boolean {
  return isOpaqueStateString(state);
}

// ---------------------------------------------------------------------------
// 控制面帧（protocol §3.9）/ 中继错误帧（relay README §2.2）
// ---------------------------------------------------------------------------

export function validateControlFrame(value: Object): ControlFrame {
  const rec: ControlFrame = needObject(value, 'ctrl') as ControlFrame;
  assertExactKeys(rec, ['v', 't', 'step', 'deviceId'], [], 'ctrl');
  if (rec.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
  if (rec.t !== 'ctrl') { throw new AppError('schema_invalid', 'ctrl.t'); }
  const step: string = needEnum(rec.step, 'ctrl.step', CONTROL_STEPS);
  if (typeof rec.deviceId !== 'string' || !isSafeId(rec.deviceId)) {
    throw new AppError('schema_invalid', 'ctrl.deviceId');
  }
  return { v: 1, t: 'ctrl', step: step, deviceId: rec.deviceId };
}

export function makeControlFrame(step: string, deviceId: string): ControlFrame {
  const frame: ControlFrame = { v: 1, t: 'ctrl', step: step, deviceId: deviceId };
  validateControlFrame(frame as Object);
  return frame;
}

export function validateRelayErrorFrame(value: Object): RelayErrorFrame {
  const rec: RelayErrorFrame = needObject(value, 'relay_error') as RelayErrorFrame;
  assertExactKeys(rec, ['v', 't', 'code', 'message', 'retryable'], ['ref', 'retryAfterMs'], 'relay_error');
  if (rec.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
  if (rec.t !== 'error') { throw new AppError('schema_invalid', 'relay_error.t'); }
  if (typeof rec.code !== 'string' || rec.code.length === 0 || rec.code.length > 64) {
    throw new AppError('schema_invalid', 'relay_error.code');
  }
  if (typeof rec.message !== 'string' || rec.message.length > Limits.MAX_ERROR_MESSAGE_BYTES) {
    throw new AppError('schema_invalid', 'relay_error.message');
  }
  const retryable: boolean = needBool(rec.retryable, 'relay_error.retryable');
  const out: RelayErrorFrame = { v: 1, t: 'error', code: rec.code, message: rec.message, retryable: retryable };
  if (rec.ref !== undefined) {
    if (typeof rec.ref !== 'string' || rec.ref.length > 128) { throw new AppError('schema_invalid', 'relay_error.ref'); }
    out.ref = rec.ref;
  }
  if (rec.retryAfterMs !== undefined) {
    out.retryAfterMs = needInt(rec.retryAfterMs, 'relay_error.retryAfterMs', 1, Limits.MAX_RETRY_AFTER_MS);
  }
  return out;
}

/** RIFF/WAVE 块大小与采样参数均为小端（与 packages/protocol/src/schema.ts 的 readUInt32LE 对齐）。 */
function readU32LE(bytes: Uint8Array, off: number): number {
  return (((bytes[off + 3] << 24) >>> 0) + (bytes[off + 2] << 16) + (bytes[off + 1] << 8) + bytes[off]);
}

/** 校验 16kHz/单声道/PCM16 WAV（协议 §3.2；与 protocol 包 validateWavPcm16Mono16k 同规则）。 */
export function validateWav(bytes: Uint8Array): void {
  if (bytes.length < 44 || utf8Decode(bytes.subarray(0, 4)) !== 'RIFF'
    || utf8Decode(bytes.subarray(8, 12)) !== 'WAVE') {
    throw new AppError('invalid_argument', 'The request is invalid.');
  }
  let off: number = 12;
  let fmtSeen: boolean = false;
  let dataSeen: boolean = false;
  let dataBytes: number = 0;
  while (off + 8 <= bytes.length) {
    const id: string = utf8Decode(bytes.subarray(off, off + 4));
    const size: number = readU32LE(bytes, off + 4);
    const body: number = off + 8;
    if (body + size > bytes.length) { throw new AppError('invalid_argument', 'The request is invalid.'); }
    if (id === 'fmt ') {
      if (size < 16) { throw new AppError('invalid_argument', 'The request is invalid.'); }
      const audioFormat: number = bytes[body] | (bytes[body + 1] << 8);
      const channels: number = bytes[body + 2] | (bytes[body + 3] << 8);
      const sampleRate: number = (bytes[body + 4] | (bytes[body + 5] << 8)
        | (bytes[body + 6] << 16) | (bytes[body + 7] << 24)) >>> 0;
      const blockAlign: number = bytes[body + 12] | (bytes[body + 13] << 8);
      const bits: number = bytes[body + 14] | (bytes[body + 15] << 8);
      fmtSeen = audioFormat === 1 && channels === Limits.AUDIO_CHANNELS
        && sampleRate === Limits.AUDIO_SAMPLE_RATE && bits === Limits.AUDIO_BITS_PER_SAMPLE
        && blockAlign === Limits.AUDIO_CHANNELS * 2;
    } else if (id === 'data') {
      if (size % 2 !== 0) { throw new AppError('invalid_argument', 'The request is invalid.'); }
      dataBytes += size;
      dataSeen = true;
    }
    off = body + size + (size % 2);
  }
  if (!fmtSeen || !dataSeen || dataBytes > Limits.MAX_AUDIO_DATA_BYTES) {
    throw new AppError('invalid_argument', 'The request is invalid.');
  }
}

// ---------------------------------------------------------------------------
// 密码原语注入接口
// ---------------------------------------------------------------------------

export interface X25519PrivateHandle {
  /** 'sw' = CryptoArchitectureKit 内存私钥；'huks' = HUKS 不可导出静态私钥。 */
  readonly kind: string;
}

export interface X25519KeyMaterial {
  privateKey: X25519PrivateHandle;
  publicKey: Uint8Array;
}

export interface CryptoPrimitives {
  generateX25519(): Promise<X25519KeyMaterial>;
  x25519(privateKey: X25519PrivateHandle, peerPublicKey: Uint8Array): Promise<Uint8Array>;
  hkdfSha256(ikm: Uint8Array, salt: Uint8Array, info: Uint8Array, length: number): Promise<Uint8Array>;
  hmacSha256(key: Uint8Array, data: Uint8Array): Promise<Uint8Array>;
  sha256(data: Uint8Array): Promise<Uint8Array>;
  aesGcmSeal(key: Uint8Array, nonce: Uint8Array, aad: Uint8Array, plaintext: Uint8Array): Promise<Uint8Array>;
  aesGcmOpen(key: Uint8Array, nonce: Uint8Array, aad: Uint8Array, ciphertext: Uint8Array): Promise<Uint8Array>;
  randomBytes(length: number): Uint8Array;
}

// ---------------------------------------------------------------------------
// 密钥派生
// ---------------------------------------------------------------------------

export interface ConnectionKeyMaterial {
  role: string;
  mix: Uint8Array;
  master: Uint8Array;
  requestKey: Uint8Array;
  responseKey: Uint8Array;
  hostProofKey: Uint8Array;
  deviceProofKey: Uint8Array;
  kid: string;
}

export interface PairingKeySchedule {
  pairingMasterKey: Uint8Array;
  pairingMaster: Uint8Array;
  hostProofKey: Uint8Array;
  deviceProofKey: Uint8Array;
  sas: string;
  requestKey: Uint8Array;
  responseKey: Uint8Array;
  kid: string;
}

async function x25519Shared(crypto: CryptoPrimitives, priv: X25519PrivateHandle, peerPub: Uint8Array): Promise<Uint8Array> {
  if (peerPub.length !== Limits.PUBLIC_KEY_BYTES) {
    throw new AppError('key_invalid', 'x25519_peer_length');
  }
  const shared: Uint8Array = await crypto.x25519(priv, peerPub);
  if (shared.length !== Limits.KEY_BYTES) {
    throw new AppError('key_invalid', 'x25519_length');
  }
  let allZero: boolean = true;
  for (let i = 0; i < shared.length; i++) {
    if (shared[i] !== 0) { allZero = false; break; }
  }
  if (allZero) { throw new AppError('key_invalid', 'x25519_low_order'); }
  return shared;
}

async function hkdfText(crypto: CryptoPrimitives, ikm: Uint8Array, salt: string, info: string, length: number): Promise<Uint8Array> {
  return crypto.hkdfSha256(ikm, utf8Encode(salt), utf8Encode(info), length);
}

export async function deriveConnectionKeys(
  crypto: CryptoPrimitives,
  role: string,
  staticPrivateKey: X25519PrivateHandle,
  ephemeralPrivateKey: X25519PrivateHandle,
  peerStaticPublicKey: Uint8Array,
  peerEphemeralPublicKey: Uint8Array
): Promise<ConnectionKeyMaterial> {
  const ee: Uint8Array = await x25519Shared(crypto, ephemeralPrivateKey, peerEphemeralPublicKey);
  let se: Uint8Array;
  let es: Uint8Array;
  if (role === 'host') {
    se = await x25519Shared(crypto, staticPrivateKey, peerEphemeralPublicKey);
    es = await x25519Shared(crypto, ephemeralPrivateKey, peerStaticPublicKey);
  } else {
    se = await x25519Shared(crypto, ephemeralPrivateKey, peerStaticPublicKey);
    es = await x25519Shared(crypto, staticPrivateKey, peerEphemeralPublicKey);
  }
  const mix: Uint8Array = concatBytes([ee, se, es]);
  const master: Uint8Array = await hkdfText(crypto, mix, KdfInfo.SALT, KdfInfo.HANDSHAKE_MASTER, 32);
  const requestKey: Uint8Array = await hkdfText(crypto, master, KdfInfo.SALT, KdfInfo.REQUEST_KEY, 32);
  const responseKey: Uint8Array = await hkdfText(crypto, master, KdfInfo.SALT, KdfInfo.RESPONSE_KEY, 32);
  const hostProofKey: Uint8Array = await hkdfText(crypto, master, KdfInfo.SALT, KdfInfo.HOST_PROOF_KEY, 32);
  const deviceProofKey: Uint8Array = await hkdfText(crypto, master, KdfInfo.SALT, KdfInfo.DEVICE_PROOF_KEY, 32);
  const kidBytes: Uint8Array = await hkdfText(crypto, master, KdfInfo.SALT, KdfInfo.KID, KdfInfo.KID_BYTES);
  return {
    role: role,
    mix: mix,
    master: master,
    requestKey: requestKey,
    responseKey: responseKey,
    hostProofKey: hostProofKey,
    deviceProofKey: deviceProofKey,
    kid: 'k_' + base64UrlEncode(kidBytes)
  };
}

export async function derivePairingKeySchedule(
  crypto: CryptoPrimitives,
  mix: Uint8Array,
  offerSecret: Uint8Array
): Promise<PairingKeySchedule> {
  if (mix.length !== 96 || offerSecret.length !== Limits.PAIRING_SECRET_BYTES) {
    throw new AppError('key_invalid', 'pairing_mix');
  }
  const pairingMaster: Uint8Array = await hkdfText(crypto, mix, KdfInfo.PAIRING_SALT, KdfInfo.PAIRING_MASTER, 32);
  const label: Uint8Array = utf8Encode(KdfInfo.PAIRING_MASTER_KEY);
  const pairingMasterKey: Uint8Array = await crypto.hmacSha256(offerSecret, concatBytes([label, pairingMaster]));
  const hostProofKey: Uint8Array = await hkdfText(crypto, pairingMasterKey, KdfInfo.PAIRING_SALT, KdfInfo.PAIRING_PROOF_KEY_HOST, 32);
  const deviceProofKey: Uint8Array = await hkdfText(crypto, pairingMasterKey, KdfInfo.PAIRING_SALT, KdfInfo.PAIRING_PROOF_KEY_DEVICE, 32);
  const sasBytes: Uint8Array = await hkdfText(crypto, pairingMasterKey, KdfInfo.PAIRING_SALT, KdfInfo.PAIRING_SAS, 4);
  const sasNum: number = (((sasBytes[0] << 24) >>> 0) + (sasBytes[1] << 16) + (sasBytes[2] << 8) + sasBytes[3]) % Limits.SAS_MODULUS;
  let sas: string = sasNum.toString();
  while (sas.length < Limits.SAS_DIGITS) { sas = '0' + sas; }
  const requestKey: Uint8Array = await hkdfText(crypto, pairingMasterKey, KdfInfo.PAIRING_SALT, KdfInfo.PAIRING_REQUEST_KEY, 32);
  const responseKey: Uint8Array = await hkdfText(crypto, pairingMasterKey, KdfInfo.PAIRING_SALT, KdfInfo.PAIRING_RESPONSE_KEY, 32);
  const kidBytes: Uint8Array = await hkdfText(crypto, pairingMasterKey, KdfInfo.PAIRING_SALT, KdfInfo.PAIRING_KID, KdfInfo.KID_BYTES);
  return {
    pairingMasterKey: pairingMasterKey,
    pairingMaster: pairingMaster,
    hostProofKey: hostProofKey,
    deviceProofKey: deviceProofKey,
    sas: sas,
    requestKey: requestKey,
    responseKey: responseKey,
    kid: 'p_' + base64UrlEncode(kidBytes)
  };
}

export function encodeTranscript(domain: string, fields: string[]): Uint8Array {
  const parts: Uint8Array[] = [utf8Encode(domain)];
  for (let i = 0; i < fields.length; i++) { parts.push(utf8Encode(fields[i])); }
  const chunks: Uint8Array[] = [];
  for (let j = 0; j < parts.length; j++) {
    const len: Uint8Array = new Uint8Array(4);
    const n: number = parts[j].length;
    len[0] = (n >>> 24) & 255;
    len[1] = (n >>> 16) & 255;
    len[2] = (n >>> 8) & 255;
    len[3] = n & 255;
    chunks.push(len);
    chunks.push(parts[j]);
  }
  return concatBytes(chunks);
}

export async function computeProof(crypto: CryptoPrimitives, proofKey: Uint8Array, transcript: Uint8Array): Promise<string> {
  return base64UrlEncode(await crypto.hmacSha256(proofKey, transcript));
}

export async function verifyProof(crypto: CryptoPrimitives, proofKey: Uint8Array, transcript: Uint8Array, proofB64: string): Promise<boolean> {
  let provided: Uint8Array;
  try {
    provided = base64Decode(proofB64, true);
  } catch (e) {
    return false;
  }
  if (provided.length !== Limits.PROOF_BYTES) { return false; }
  const expected: Uint8Array = await crypto.hmacSha256(proofKey, transcript);
  return constantTimeEqual(provided, expected);
}

export async function sha256Fingerprint(crypto: CryptoPrimitives, publicKey: Uint8Array): Promise<string> {
  if (publicKey.length !== Limits.PUBLIC_KEY_BYTES) { throw new AppError('key_invalid', 'publicKey'); }
  const digest: Uint8Array = await crypto.sha256(publicKey);
  return base64UrlEncode(digest.subarray(0, Limits.FINGERPRINT_BYTES));
}

export async function hashRelayToken(crypto: CryptoPrimitives, token: string): Promise<string> {
  const raw: Uint8Array = base64Decode(token, true);
  // token 必须是 canonical 32B 无填充 base64url（43 字符）；非规范尾比特重编码不一致即拒绝。
  if (raw.length !== Limits.RELAY_TOKEN_BYTES || base64UrlEncode(raw) !== token) {
    throw new AppError('relay_token_invalid', 'relayToken');
  }
  const domain: Uint8Array = utf8Encode(KdfInfo.RELAY_TOKEN_HASH);
  const digest: Uint8Array = await crypto.sha256(concatBytes([domain, raw]));
  return base64UrlEncode(digest);
}

// ---------------------------------------------------------------------------
// Nonce / Replay / SessionChannel
// ---------------------------------------------------------------------------

export class NonceSequence {
  private readonly prefix: Uint8Array;
  private counter: number;
  private frames: number;

  constructor(crypto: CryptoPrimitives, prefix?: Uint8Array, startCounter: number = 0, framesEmitted: number = 0) {
    if (prefix !== undefined) {
      if (prefix.length !== Limits.NONCE_PREFIX_BYTES) { throw new AppError('nonce_invalid', 'noncePrefix'); }
      this.prefix = prefix;
    } else {
      this.prefix = crypto.randomBytes(Limits.NONCE_PREFIX_BYTES);
    }
    if (!Number.isSafeInteger(startCounter) || startCounter < 0) {
      throw new AppError('nonce_invalid', 'startCounter');
    }
    if (!Number.isSafeInteger(framesEmitted) || framesEmitted < 0 || framesEmitted > Limits.MAX_FRAMES_PER_KEY) {
      throw new AppError('nonce_invalid', 'framesEmitted');
    }
    this.counter = startCounter;
    this.frames = framesEmitted;
  }

  next(): Uint8Array {
    if (this.frames >= Limits.MAX_FRAMES_PER_KEY) {
      throw new AppError('rekey_required', 'nonce max_frames');
    }
    const nonce: Uint8Array = new Uint8Array(Limits.NONCE_BYTES);
    nonce.set(this.prefix, 0);
    // 64 位大端计数器：高 4 字节用除法拆分，低 4 字节位运算
    const hi: number = Math.floor(this.counter / 4294967296);
    const lo: number = this.counter % 4294967296;
    nonce[4] = (hi >>> 24) & 255;
    nonce[5] = (hi >>> 16) & 255;
    nonce[6] = (hi >>> 8) & 255;
    nonce[7] = hi & 255;
    nonce[8] = (lo >>> 24) & 255;
    nonce[9] = (lo >>> 16) & 255;
    nonce[10] = (lo >>> 8) & 255;
    nonce[11] = lo & 255;
    this.counter += 1;
    this.frames += 1;
    return nonce;
  }

  get framesEmitted(): number { return this.frames; }
  get nextCounter(): number { return this.counter; }
  get prefixBytes(): Uint8Array { return this.prefix; }
}

export class ReplayGuard {
  private lastSeq: number;

  constructor(startAfter: number = 0) {
    if (!Number.isSafeInteger(startAfter) || startAfter < 0) { throw new AppError('schema_invalid', 'lastSeq'); }
    this.lastSeq = startAfter;
  }

  check(seq: number): void {
    if (!Number.isSafeInteger(seq) || seq < 1 || seq > Limits.MAX_FRAME_SEQ || seq <= this.lastSeq) {
      throw new AppError('seq_replayed', 'seq strictly_increasing');
    }
  }

  commit(seq: number): void {
    this.check(seq);
    this.lastSeq = seq;
  }

  get lastAccepted(): number { return this.lastSeq; }
  reset(): void { this.lastSeq = 0; }
}

export interface SealedFrame {
  envelope: OuterEnvelope;
  wire: string;
}

export interface SessionChannelOptions {
  sendKey: Uint8Array;
  recvKey: Uint8Array;
  sendKid: string;
  recvKid: string;
  sendNoncePrefix?: Uint8Array;
  createdAt?: number;
  now?: () => number;
}

export class SessionChannel {
  private readonly crypto: CryptoPrimitives;
  private readonly sendKey: Uint8Array;
  private readonly recvKey: Uint8Array;
  private readonly sendKid: string;
  private readonly recvKid: string;
  private readonly nonceSeq: NonceSequence;
  private readonly recvGuard: ReplayGuard = new ReplayGuard();
  private readonly createdAt: number;
  private readonly now: () => number;
  private sendSeq: number = Limits.SEQ_START;
  private sentFrames: number = 0;
  /** 发送加密队列：保证并发 encryptInner 的 seq 分配与 wire 顺序严格串行。 */
  private sendQueue: Promise<void> = Promise.resolve();

  constructor(crypto: CryptoPrimitives, options: SessionChannelOptions) {
    if (options.sendKey.length !== Limits.KEY_BYTES || options.recvKey.length !== Limits.KEY_BYTES) {
      throw new AppError('key_invalid', 'aes256_length');
    }
    if (!isKid(options.sendKid) || !isKid(options.recvKid)) { throw new AppError('schema_invalid', 'kid'); }
    this.crypto = crypto;
    this.sendKey = options.sendKey;
    this.recvKey = options.recvKey;
    this.sendKid = options.sendKid;
    this.recvKid = options.recvKid;
    this.nonceSeq = new NonceSequence(crypto, options.sendNoncePrefix);
    this.now = options.now !== undefined ? options.now : () => Date.now();
    this.createdAt = options.createdAt !== undefined ? options.createdAt : this.now();
    if (!Number.isFinite(this.createdAt)) { throw new AppError('schema_invalid', 'createdAt'); }
  }

  get sentFrameCount(): number { return this.sentFrames; }
  get lastAcceptedSeq(): number { return this.recvGuard.lastAccepted; }

  private assertFresh(): void {
    if (this.nonceSeq.framesEmitted >= Limits.MAX_FRAMES_PER_KEY || this.sentFrames >= Limits.MAX_FRAMES_PER_KEY) {
      throw new AppError('rekey_required', 'session max_frames');
    }
    if (this.now() - this.createdAt >= Limits.REKEY_MAX_AGE_MS) {
      throw new AppError('rekey_required', 'session max_age');
    }
  }

  /**
   * 串行化发送帧：aesGcmSeal 为异步（鸿蒙 cryptoFramework），并发调用若同时读到同一个 sendSeq，
   * 会发出 seq 相同的两帧，网关 ReplayGuard 只接受第一帧，另一帧被丢弃且不会回错误（窗8 首次
   * session.list 与 history 并发时超时的根因）。这里用 Promise 队列保证“分配 seq → 加密封装”
   * 严格按调用顺序串行完成，seq 单调递增且发送顺序一致。
   */
  async encryptInner(inner: InnerMessage, to: string): Promise<SealedFrame> {
    const previous: Promise<void> = this.sendQueue;
    let release: () => void = () => {};
    this.sendQueue = new Promise<void>((resolve: () => void) => { release = resolve; });
    await previous;
    try {
      return await this.encryptInnerSerial(inner, to);
    } finally {
      release();
    }
  }

  private async encryptInnerSerial(inner: InnerMessage, to: string): Promise<SealedFrame> {
    this.assertFresh();
    if (!isRecipientHandle(to)) { throw new AppError('schema_invalid', 'to'); }
    const json: string = serializeInnerMessage(inner);
    const plaintext: Uint8Array = utf8Encode(json);
    if (this.sendSeq > Limits.MAX_FRAME_SEQ) { throw new AppError('rekey_required', 'seq exhausted'); }
    const seq: number = this.sendSeq;
    const nonce: Uint8Array = this.nonceSeq.next();
    const n: string = base64UrlEncode(nonce);
    const aad: Uint8Array = utf8Encode(buildAadString(to, seq, this.sendKid, n));
    const ct: Uint8Array = await this.crypto.aesGcmSeal(this.sendKey, nonce, aad, plaintext);
    const envelope: OuterEnvelope = {
      v: 1, t: 'e2e', to: to, seq: seq, kid: this.sendKid, n: n, ct: base64UrlEncode(ct)
    };
    validateOuterEnvelope(envelope);
    const wire: string = serializeEnvelope(envelope);
    this.sendSeq = seq + 1;
    this.sentFrames += 1;
    return { envelope: envelope, wire: wire };
  }

  async decryptEnvelope(env: OuterEnvelope, expectedTo?: string): Promise<InnerMessage> {
    validateOuterEnvelope(env);
    if (env.kid !== this.recvKid) { throw new AppError('kid_mismatch', 'kid expected_kid'); }
    if (expectedTo !== undefined && env.to !== expectedTo) {
      throw new AppError('recipient_mismatch', 'to expected_to');
    }
    this.recvGuard.check(env.seq);
    const nonce: Uint8Array = base64Decode(env.n, true);
    const ct: Uint8Array = base64Decode(env.ct, true);
    if (ct.length > Limits.MAX_PLAINTEXT_JSON_BYTES + Limits.GCM_TAG_BYTES) {
      throw new AppError('too_large', 'The payload is too large.');
    }
    const aad: Uint8Array = utf8Encode(buildAadString(env.to, env.seq, env.kid, env.n));
    const plaintext: Uint8Array = await this.crypto.aesGcmOpen(this.recvKey, nonce, aad, ct);
    if (plaintext.length > Limits.MAX_PLAINTEXT_JSON_BYTES) {
      throw new AppError('too_large', 'The payload is too large.');
    }
    let parsed: InnerMessage;
    try {
      parsed = JSON.parse(utf8Decode(plaintext)) as InnerMessage;
    } catch (e) {
      throw new AppError('schema_invalid', 'inner_json');
    }
    const inner: InnerMessage = validateInnerMessage(parsed);
    this.recvGuard.commit(env.seq);
    return inner;
  }
}

export function createDeviceChannel(crypto: CryptoPrimitives, material: ConnectionKeyMaterial, prefix?: Uint8Array, createdAt?: number): SessionChannel {
  if (material.role !== 'device') { throw new AppError('key_invalid', 'channel_role'); }
  const opts: SessionChannelOptions = {
    sendKey: material.requestKey,
    recvKey: material.responseKey,
    sendKid: material.kid,
    recvKid: material.kid
  };
  if (prefix !== undefined) { opts.sendNoncePrefix = prefix; }
  if (createdAt !== undefined) { opts.createdAt = createdAt; }
  return new SessionChannel(crypto, opts);
}

/** 配对 finish 载荷严格校验：`{deviceId,relayToken,hostFingerprint,deviceName}`（protocol §3.5）。 */
export function validatePairingPayload(value: Object): PairingPayload {
  const rec: PairingPayload = needObject(value, 'payload') as PairingPayload;
  assertExactKeys(rec, ['deviceId', 'relayToken', 'hostFingerprint', 'deviceName'], [], 'payload');
  if (typeof rec.deviceId !== 'string' || !isSafeId(rec.deviceId)) {
    throw new AppError('pairing_payload_invalid', 'deviceId');
  }
  if (typeof rec.relayToken !== 'string' || !isValidBase64UrlId(rec.relayToken, Limits.RELAY_TOKEN_BYTES)) {
    throw new AppError('pairing_payload_invalid', 'relayToken');
  }
  if (typeof rec.hostFingerprint !== 'string'
    || !isValidBase64UrlId(rec.hostFingerprint, Limits.FINGERPRINT_BYTES)) {
    throw new AppError('pairing_payload_invalid', 'hostFingerprint');
  }
  if (typeof rec.deviceName !== 'string' || rec.deviceName.length < 1
    || utf8ByteLength(rec.deviceName) > Limits.MAX_DEVICE_NAME_BYTES) {
    throw new AppError('pairing_payload_invalid', 'deviceName');
  }
  return {
    deviceId: rec.deviceId,
    relayToken: rec.relayToken,
    hostFingerprint: rec.hostFingerprint,
    deviceName: rec.deviceName
  };
}

// ---------------------------------------------------------------------------
// QR / 配对设备状态机
// ---------------------------------------------------------------------------

/**
 * 中继基础地址归一化：
 *  - QR 的 relay 可能是完整配对地址（.../v1/ws/pair，protocol 向量即此形态）
 *  - 也可能是基础地址（wss://host 或带路径前缀，如 e2e 夹具用的 wss://relay.../dsh-mobile/v1/ws）
 * 两种都剥离到 base 后追加固定路径，避免把基础地址直接当业务端点。
 */
export function relayBaseUrl(relay: string): string {
  let base: string = relay;
  while (base.endsWith('/')) { base = base.substring(0, base.length - 1); }
  const pairSuffix: string = '/v1/ws/pair';
  const deviceSuffix: string = '/v1/ws/device';
  if (base.endsWith(pairSuffix)) { base = base.substring(0, base.length - pairSuffix.length); }
  else if (base.endsWith(deviceSuffix)) { base = base.substring(0, base.length - deviceSuffix.length); }
  return base;
}

/** 由二维码里的 relay 地址推出配对通道 URL（/v1/ws/pair）。 */
export function pairEndpointFromRelay(relay: string): string {
  return relayBaseUrl(relay) + '/v1/ws/pair';
}

/** 由二维码里的 relay 地址推出设备业务通道 URL（/v1/ws/device）。 */
export function deviceEndpointFromPairing(relay: string): string {
  return relayBaseUrl(relay) + '/v1/ws/device';
}

export function parseQrJson(text: string): QrPayload {
  if (utf8ByteLength(text) > Limits.MAX_TEXT_BYTES) { throw new AppError('schema_invalid', 'qr_too_large'); }
  let qr: QrPayload;
  try {
    qr = JSON.parse(text) as QrPayload;
  } catch (e) {
    throw new AppError('pairing_bad_qr', 'qr_json');
  }
  if (qr.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
  // wss:// 始终允许；ws://127.0.0.1[:port] 仅在调试构建（BuildProfile.DEBUG === true，EntryAbility 显式开启）
  // 且用于隔离验收栈 + hdc rport 时允许，release 构建保持仅 wss://。
  if (typeof qr.relay !== 'string' || !isRelayUrlAllowed(qr.relay)) {
    throw new AppError('pairing_bad_qr', 'qr_relay');
  }
  if (!isSafeId(qr.pid) || !isValidBase64UrlId(qr.offer, Limits.PAIRING_SECRET_BYTES)
    || !isValidBase64UrlId(qr.hostPub, Limits.PUBLIC_KEY_BYTES)
    || !isValidBase64UrlId(qr.hostFp, Limits.FINGERPRINT_BYTES)
    || !Number.isSafeInteger(qr.exp) || qr.exp < 1) {
    throw new AppError('pairing_bad_qr', 'qr_fields');
  }
  if (qr.requireLocalSasConfirm !== undefined && typeof qr.requireLocalSasConfirm !== 'boolean') {
    throw new AppError('pairing_bad_qr', 'qr_fields');
  }
  return qr;
}

export interface DeviceIdentity {
  name: string;
  privateKey: X25519PrivateHandle;
  publicKey: Uint8Array;
  deviceStaticPub: string;
}

export interface PairHostHelloCheck {
  sas: string;
}

export interface PairingFinishResult {
  channel: SessionChannel;
  payload: PairingPayload;
  record: PairedDeviceRecord;
  pairingMasterKey: Uint8Array;
}

/** host_hello 处理链超时护栏（方案A，rootcause-sas-20261221）：10s，防底层 cryptoFramework/HUKS IPC 偶发挂起导致黑等至 110s 配对超时。 */
export const HOST_HELLO_TIMEOUT_MS: number = 10000;

export class PairingDevice {
  private readonly qr: QrPayload;
  private readonly identity: DeviceIdentity;
  private readonly crypto: CryptoPrimitives;
  private readonly now: () => number;
  private state: string = 'created';
  private hostHelloEpoch: number = 0;
  private ephemeral?: X25519KeyMaterial;
  private deviceHello?: PairDeviceHello;
  private hostHello?: PairHostHello;
  private transcript?: Uint8Array;
  private keys?: PairingKeySchedule;
  private sasValue: string = '';
  /** 0.4.2：手机权威快速配对标志（设置开启 → device_hello/device_confirm 携带 fastPairing:true）。 */
  private fastPairing: boolean = false;
  /** 最近一次 device_confirm 帧（同 proof 幂等重发用；DSMP1-03 顺序无关会合）。 */
  private lastConfirm?: PairDeviceConfirm;

  constructor(qr: QrPayload, identity: DeviceIdentity, crypto: CryptoPrimitives, now?: () => number,
    fastPairing?: boolean) {
    this.qr = qr;
    this.identity = identity;
    this.crypto = crypto;
    this.now = now !== undefined ? now : () => Date.now();
    this.fastPairing = fastPairing === true;
  }

  getState(): string { return this.state; }
  getSas(): string { return this.sasValue; }

  async buildDeviceHello(): Promise<PairDeviceHello> {
    if (this.state !== 'created') { throw new AppError('pairing_state', 'expected_created'); }
    if (this.qr.exp <= Math.floor(this.now() / 1000)) { throw new AppError('pairing_expired', 'qr.exp'); }
    this.ephemeral = await this.crypto.generateX25519();
    const clientNonce: string = base64UrlEncode(this.crypto.randomBytes(Limits.CONNECTION_NONCE_BYTES));
    const msg: PairDeviceHello = {
      v: 1, t: 'pair', step: 'device_hello', suite: ALG_SUITE, pairingId: this.qr.pid,
      deviceStaticPub: this.identity.deviceStaticPub,
      deviceEphPub: base64UrlEncode(this.ephemeral.publicKey),
      deviceName: this.identity.name, clientNonce: clientNonce
    };
    if (this.fastPairing) { msg.fastPairing = true; }
    this.deviceHello = msg;
    this.state = 'hello_sent';
    return msg;
  }

  /**
   * 方案A 超时护栏：host_hello 处理链（sha256Fingerprint → deriveConnectionKeys →
   * hkdfText → verifyProof）整体限时（默认 10s）。超时置 state='failed' 并抛可重试的
   * host_hello_timeout（UI 转可操作失败，不黑等 110s）；正常路径零行为变化。
   * 迟到完成的内层处理由 epoch 守卫废弃（不再写回状态/SAS）。
   */
  async receiveHostHello(msg: PairHostHello, timeoutMs: number = HOST_HELLO_TIMEOUT_MS): Promise<string> {
    const epoch: number = ++this.hostHelloEpoch;
    const inner: Promise<string> = this.receiveHostHelloInner(msg).then((sas: string): string => {
      if (this.hostHelloEpoch !== epoch) { throw new AppError('pairing_state', 'host_hello_superseded'); }
      this.hostHelloEpoch++;          // rootcause-confirm-notsent-20261221：成功即 bump，+10s timer 的 epoch 判据失配，不再把 state 静默置 'failed'
      return sas;
    });
    inner.catch(() => { /* 超时后迟到的失败已被取代；此处仅防 unhandled rejection */ });
    const timer: Promise<null> = new Promise<null>((resolveTimer: (value: null) => void) => {
      setTimeout(() => {
        if (this.hostHelloEpoch === epoch) {
          this.hostHelloEpoch++;
          this.state = 'failed';
        }
        resolveTimer(null);
      }, timeoutMs);
    });
    const raced: string | null = await Promise.race([inner, timer]);
    if (raced === null) {
      throw new AppError('host_hello_timeout', 'receiveHostHello timed out', true);
    }
    return raced;
  }

  private async receiveHostHelloInner(msg: PairHostHello): Promise<string> {
    if (this.state !== 'hello_sent' || this.ephemeral === undefined || this.deviceHello === undefined) {
      throw new AppError('pairing_state', 'expected_hello_sent');
    }
    if (msg.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
    if (msg.t !== 'pair' || msg.step !== 'host_hello' || msg.suite !== ALG_SUITE) {
      throw new AppError(msg.suite !== ALG_SUITE ? 'suite_unsupported' : 'pairing_state', 'host_hello');
    }
    if (msg.pairingId !== this.qr.pid) { this.state = 'failed'; throw new AppError('pairing_bad_proof', 'pairingId'); }
    if (msg.hostStaticPub !== this.qr.hostPub || msg.hostFp !== this.qr.hostFp) {
      this.state = 'failed';
      throw new AppError('host_fingerprint_mismatch', 'hostFp pinned');
    }
    if (msg.exp !== this.qr.exp) { this.state = 'failed'; throw new AppError('pairing_bad_proof', 'exp'); }
    if (this.qr.exp <= Math.floor(this.now() / 1000)) { this.state = 'failed'; throw new AppError('pairing_expired', 'exp'); }
    const hostStaticRaw: Uint8Array = base64Decode(msg.hostStaticPub, true);
    if (await sha256Fingerprint(this.crypto, hostStaticRaw) !== this.qr.hostFp) {
      this.state = 'failed';
      throw new AppError('host_fingerprint_mismatch', 'hostStaticPub');
    }
    const hostEphRaw: Uint8Array = base64Decode(msg.hostEphPub, true);
    const material: ConnectionKeyMaterial = await deriveConnectionKeys(
      this.crypto, 'device', this.identity.privateKey, this.ephemeral.privateKey, hostStaticRaw, hostEphRaw);
    const offerSecret: Uint8Array = base64Decode(this.qr.offer, true);
    const keys: PairingKeySchedule = await derivePairingKeySchedule(this.crypto, material.mix, offerSecret);
    const transcript: Uint8Array = encodeTranscript(KdfInfo.PAIRING_TRANSCRIPT, [
      ALG_SUITE, this.qr.pid, msg.hostStaticPub, msg.hostEphPub, msg.hostFp, this.identity.deviceStaticPub,
      this.deviceHello.deviceEphPub, this.identity.name, this.deviceHello.clientNonce, msg.serverNonce, String(this.qr.exp)
    ]);
    if (!(await verifyProof(this.crypto, keys.hostProofKey, transcript, msg.hostProof))) {
      this.state = 'failed';
      throw new AppError('pairing_bad_proof', 'hostProof');
    }
    this.hostHello = msg;
    this.keys = keys;
    this.transcript = transcript;
    this.sasValue = keys.sas;
    this.state = 'awaiting_sas';
    return keys.sas;
  }

  async confirmSas(confirmOrder?: string): Promise<PairDeviceConfirm> {
    if (this.state !== 'awaiting_sas' || this.keys === undefined || this.transcript === undefined) {
      throw new AppError('pairing_state', 'expected_awaiting_sas');
    }
    const deviceProof: string = await computeProof(this.crypto, this.keys.deviceProofKey, this.transcript);
    const msg: PairDeviceConfirm = {
      v: 1, t: 'pair', step: 'device_confirm', suite: ALG_SUITE, pairingId: this.qr.pid, deviceProof: deviceProof
    };
    if (confirmOrder !== undefined && confirmOrder === 'any') {
      msg.confirmOrder = 'any';
    }
    if (this.fastPairing) { msg.fastPairing = true; }
    this.state = 'sas_confirmed';
    this.lastConfirm = msg;
    return msg;
  }

  /**
   * 已发送过的 device_confirm 帧（同一 deviceProof）：手机先确认、PC 后确认时重发该帧
   * 触发网关 confirmSas+finish（网关侧幂等，不消耗 attempts；DSMP1-03）。未确认过 SAS 返回 undefined。
   */
  cachedDeviceConfirm(): PairDeviceConfirm | undefined {
    return this.lastConfirm;
  }

  async receiveFinish(env: OuterEnvelope): Promise<PairingFinishResult> {
    if (this.state !== 'sas_confirmed' || this.keys === undefined || this.hostHello === undefined) {
      throw new AppError('pairing_state', 'expected_sas_confirmed');
    }
    const channel: SessionChannel = new SessionChannel(this.crypto, {
      sendKey: this.keys.requestKey, recvKey: this.keys.responseKey,
      sendKid: this.keys.kid, recvKid: this.keys.kid
    });
    let inner: InnerMessage;
    try {
      inner = await channel.decryptEnvelope(env, 'pair:' + this.qr.pid);
    } catch (e) {
      this.state = 'failed';
      if (errorCodeOf(e as Error, '').length > 0) { throw e as Error; }
      throw new AppError('pairing_state', 'finish decrypt failed');
    }
    if (inner.kind !== 'res' || !(inner as InnerResponseSuccess).ok) {
      this.state = 'failed';
      throw new AppError('pairing_payload_invalid', 'finish response');
    }
    let payload: PairingPayload;
    try {
      payload = validatePairingPayload((inner as InnerResponseSuccess).result as Object);
    } catch (e) {
      this.state = 'failed';
      throw e as Error;
    }
    if (payload.hostFingerprint !== this.qr.hostFp || payload.hostFingerprint !== this.hostHello.hostFp
      || payload.deviceName !== this.identity.name) {
      this.state = 'failed';
      throw new AppError('pairing_payload_invalid', 'payload');
    }
    const record: PairedDeviceRecord = {
      deviceId: payload.deviceId,
      deviceName: payload.deviceName,
      hostFingerprint: payload.hostFingerprint,
      hostStaticPub: this.qr.hostPub,
      relayUrl: this.qr.relay,
      relayToken: payload.relayToken,
      relayTokenHash: await hashRelayToken(this.crypto, payload.relayToken),
      pairedAt: this.now()
    };
    this.state = 'completed';
    return { channel: channel, payload: payload, record: record, pairingMasterKey: this.keys.pairingMasterKey };
  }
}

// ---------------------------------------------------------------------------
// 重连握手（设备侧）
// ---------------------------------------------------------------------------

export interface ReconnectDeviceResult {
  channel: SessionChannel;
  material: ConnectionKeyMaterial;
  hostFingerprint: string;
}

export class ReconnectDevice {
  private readonly identity: DeviceIdentity;
  private readonly record: PairedDeviceRecord;
  private readonly crypto: CryptoPrimitives;
  private readonly now: () => number;
  private state: string = 'idle';
  private ephemeral?: X25519KeyMaterial;
  private connId: string = '';
  private transcript?: Uint8Array;
  private material?: ConnectionKeyMaterial;

  constructor(identity: DeviceIdentity, record: PairedDeviceRecord, crypto: CryptoPrimitives, now?: () => number) {
    if (!isSafeId(record.deviceId) || !isValidBase64UrlId(record.hostFingerprint, Limits.FINGERPRINT_BYTES)
      || !isValidBase64UrlId(record.hostStaticPub, Limits.PUBLIC_KEY_BYTES)) {
      throw new AppError('schema_invalid', 'record');
    }
    if (record.deviceName !== identity.name) { throw new AppError('device_name_changed', 'identity'); }
    this.identity = identity;
    this.record = record;
    this.crypto = crypto;
    this.now = now !== undefined ? now : () => Date.now();
  }

  getState(): string { return this.state; }

  async onHostHello(msg: HsHostHello): Promise<HsDeviceHello> {
    if (this.state !== 'idle') { throw new AppError('handshake_state', 'expected_idle'); }
    if (msg.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
    if (msg.t !== 'hs' || msg.step !== 'host_hello' || msg.suite !== ALG_SUITE) {
      throw new AppError(msg.suite !== ALG_SUITE ? 'suite_unsupported' : 'handshake_state', 'host_hello');
    }
    if (!isSafeId(msg.connId) || msg.hostStaticPub !== this.record.hostStaticPub || msg.hostFp !== this.record.hostFingerprint) {
      this.state = 'failed';
      throw new AppError('host_fingerprint_mismatch', 'host_hello pinned');
    }
    const hostStaticRaw: Uint8Array = base64Decode(msg.hostStaticPub, true);
    if (await sha256Fingerprint(this.crypto, hostStaticRaw) !== this.record.hostFingerprint) {
      this.state = 'failed';
      throw new AppError('host_fingerprint_mismatch', 'hostStaticPub');
    }
    this.ephemeral = await this.crypto.generateX25519();
    const hostEphRaw: Uint8Array = base64Decode(msg.hostEphPub, true);
    const material: ConnectionKeyMaterial = await deriveConnectionKeys(
      this.crypto, 'device', this.identity.privateKey, this.ephemeral.privateKey, hostStaticRaw, hostEphRaw);
    const transcript: Uint8Array = encodeTranscript(KdfInfo.RECONNECT_TRANSCRIPT, [
      ALG_SUITE, msg.connId, msg.hostStaticPub, msg.hostEphPub, this.record.deviceId,
      this.identity.deviceStaticPub, base64UrlEncode(this.ephemeral.publicKey), this.identity.name
    ]);
    const proof: string = await computeProof(this.crypto, material.deviceProofKey, transcript);
    const out: HsDeviceHello = {
      v: 1, t: 'hs', step: 'device_hello', suite: ALG_SUITE, connId: msg.connId,
      deviceId: this.record.deviceId, deviceStaticPub: this.identity.deviceStaticPub,
      deviceEphPub: base64UrlEncode(this.ephemeral.publicKey), deviceName: this.identity.name, deviceProof: proof
    };
    this.connId = msg.connId;
    this.transcript = transcript;
    this.material = material;
    this.state = 'sent_device_hello';
    return out;
  }

  async onHostFinish(msg: HsHostFinish): Promise<ReconnectDeviceResult> {
    if (this.state !== 'sent_device_hello' || this.material === undefined || this.transcript === undefined) {
      throw new AppError('handshake_state', 'expected_sent_device_hello');
    }
    if (msg.v !== 1) { throw new AppError('version_unsupported', 'Unsupported protocol version.'); }
    if (msg.t !== 'hs' || msg.step !== 'finish' || msg.suite !== ALG_SUITE) {
      this.state = 'failed';
      throw new AppError(msg.suite !== ALG_SUITE ? 'suite_unsupported' : 'handshake_state', 'finish');
    }
    if (msg.connId !== this.connId) { this.state = 'failed'; throw new AppError('device_proof_invalid', 'connId'); }
    if (msg.kid !== this.material.kid) { this.state = 'failed'; throw new AppError('kid_mismatch', 'kid'); }
    if (!(await verifyProof(this.crypto, this.material.hostProofKey, this.transcript, msg.hostProof))) {
      this.state = 'failed';
      throw new AppError('host_proof_invalid', 'hostProof');
    }
    const channel: SessionChannel = createDeviceChannel(this.crypto, this.material, undefined, this.now());
    this.state = 'authenticated';
    return { channel: channel, material: this.material, hostFingerprint: this.record.hostFingerprint };
  }
}

// ---------------------------------------------------------------------------
// 构造器辅助（严格 JSON 字段顺序）
// ---------------------------------------------------------------------------

export function makeRequest(id: string, method: string, params: Object, ts: number): InnerRequest {
  const req: InnerRequest = { v: 1, id: id, kind: 'req', method: method, params: params, ts: ts };
  validateInnerMessage(req);
  return req;
}

export function makeSuccess(id: string, result: Object, ts: number): InnerResponseSuccess {
  const res: InnerResponseSuccess = { v: 1, id: id, kind: 'res', ok: true, result: result, ts: ts };
  validateInnerMessage(res);
  return res;
}

export function makeFailure(id: string, error: WireError, ts: number): InnerResponseFailure {
  const res: InnerResponseFailure = { v: 1, id: id, kind: 'res', ok: false, error: error, ts: ts };
  validateInnerMessage(res);
  return res;
}
