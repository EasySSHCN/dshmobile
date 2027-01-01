/**
 * 会话详情消息列表纯逻辑（0.2.2）：
 * - 文件前半（sortNewestFirst/MessageListTracker 等）为 p65“最新在顶部”实现，已弃用但保留（历史测试兼容）。
 * - 文件后半为 2026-12-20 新需求“聊天式最新在底部”：sortOldestFirst、ChatMessageListTracker、
 *   ChatAutoRefreshMachine、BottomPullRefreshMachine、olderEdgeText/shouldPreloadOlder。
 * - 消息渲染内容键（messageRenderKey）：包含身份/序号/状态/文本与图片摘要，避免 ForEach 复用旧节点。
 */
import { ChatImageRef, ChatMessage, MessageState } from './Message';
import { TtsStatus } from './TtsState';
// 0.3.0 四语言全界面：统一文案入口（函数末可选 lang 参数，缺省 zh-Hans 保持既有调用/单测行为）。
import { uiFormat, uiTexts } from './UiTexts';

export const NEW_MESSAGES_TEXT: string = uiTexts('zh-Hans').newMessages;
export const EMPTY_MESSAGES_TEXT: string = uiTexts('zh-Hans').noMessages;
export const MESSAGE_SENDER_SELF_TEXT: string = uiTexts('zh-Hans').senderSelf;
export const MESSAGE_SENDER_DSH_TEXT: string = uiTexts('zh-Hans').senderDsh;
export const MESSAGE_SENDER_SYSTEM_TEXT: string = uiTexts('zh-Hans').senderSystem;

interface MessageOrderRow {
  msg: ChatMessage;
  index: number;
  hasTime: number;
  time: number;
  unconfirmed: number;
  seq: number;
}

function pad2(n: number): string {
  return n < 10 ? '0' + n : '' + n;
}

/** 有效发送时间：有限正数毫秒时间戳；其余视为缺失。 */
export function hasValidMessageTime(time: number): boolean {
  return Number.isFinite(time) && time > 0;
}

function localDateTime(time: number, now: number): string {
  const d: Date = new Date(time);
  const hasNow: boolean = Number.isFinite(now) && now > 0;
  const nowDate: Date = hasNow ? new Date(now) : d;
  const datePart: string = hasNow && d.getFullYear() === nowDate.getFullYear()
    ? pad2(d.getMonth() + 1) + '-' + pad2(d.getDate())
    : d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate());
  return datePart + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
}

/**
 * 发送时间展示：24h 内相对时间（刚刚/N分钟前/N小时前），更早显示本地日期时间。
 * 缺失/非法时间返回空串；时间戳晚于 now（时钟偏差）按“刚刚”处理。
 */
export function formatMessageTime(time: number, now: number, lang: string = 'zh-Hans'): string {
  if (!hasValidMessageTime(time)) { return ''; }
  const t = uiTexts(lang);
  if (Number.isFinite(now) && now > 0) {
    if (time >= now) { return t.timeJustNow; }
    const delta: number = now - time;
    if (delta < 60000) { return t.timeJustNow; }
    if (delta < 3600000) { return uiFormat(t.timeMinutesAgo, 'n', String(Math.floor(delta / 60000))); }
    if (delta < 86400000) { return uiFormat(t.timeHoursAgo, 'n', String(Math.floor(delta / 3600000))); }
  }
  return localDateTime(time, now);
}

/** 发送者标识文案：自己“我” / 助手“DSH” / 其它或未知“系统”。 */
export function messageSenderLabel(role: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (role === 'user') { return t.senderSelf; }
  if (role === 'assistant') { return t.senderDsh; }
  return t.senderSystem;
}

// ---------------------------------------------------------------------------
// 0.4.4 消息来源标记：图标状态映射 + session.history 旧网关降级判定
// ---------------------------------------------------------------------------

/** 来源小图标（对齐 PC Web UI dsh-source-indicator client.js iconFor：📱=手机发送，💻=电脑发送）。 */
export const MESSAGE_SOURCE_ICON_PHONE: string = '📱';
export const MESSAGE_SOURCE_ICON_PC: string = '💻';

/**
 * 图标判据（写入测试 run-source-indicator-tests，与实现同源）：
 * - 用户消息且 source=phone → 手机图标；source=pc → 电脑图标；
 * - source 缺失（旧网关降级/合成注入/系统消息）或非 user 角色 → 空串（无图标，静默降级为硬规则）。
 */
export function messageSourceIcon(role: string, source?: string): string {
  if (role !== 'user') { return ''; }
  if (source === 'phone') { return MESSAGE_SOURCE_ICON_PHONE; }
  if (source === 'pc') { return MESSAGE_SOURCE_ICON_PC; }
  return '';
}

/**
 * session.history includeSource 旧网关降级判定（对齐 SessionListLogic.shouldFallbackToLegacySessionList
 * 的 workspaceScope 先例）：仅当本次请求确实带了 includeSource、且尚未降级时，invalid_argument
 * （旧网关白名单拒收未知参数）才允许单次降级——重试一次旧参数请求并记会话级标志，之后不再发送该参。
 */
export function shouldFallbackHistorySource(code: string, sentIncludeSource: boolean, disabled: boolean): boolean {
  return code === 'invalid_argument' && sentIncludeSource && !disabled;
}

/** 空态文案：加载中/有错误/有消息均不显示空态。 */
export function messageListEmptyText(loading: boolean, errorText: string, count: number,
  lang: string = 'zh-Hans'): string {
  if (loading || errorText.length > 0 || count > 0) { return ''; }
  return uiTexts(lang).noMessages;
}

/**
 * newest-first 排序（不修改入参；相同输入多次调用结果一致）。
 * 规则：
 * 1) 有效时间降序；缺时间（<=0/NaN/Infinity）排在所有有效时间之后；
 * 2) 同一时间（或同属缺时间组）：未确认/本地乐观消息（seq<=0 或 optimistic）优先；
 * 3) seq 降序（同时间戳时序号大=后发送）；
 * 4) 原始数组下标降序（本地创建序；同毫秒乐观消息后创建者在前）。
 * 因此刷新/重载同一批历史（seq 升序）得到完全相同的展示顺序。
 */
export function sortNewestFirst(messages: ChatMessage[]): ChatMessage[] {
  const rows: MessageOrderRow[] = [];
  for (let i = 0; i < messages.length; i++) {
    const m: ChatMessage = messages[i];
    const valid: boolean = hasValidMessageTime(m.time);
    rows.push({
      msg: m,
      index: i,
      hasTime: valid ? 1 : 0,
      time: valid ? m.time : 0,
      unconfirmed: (m.optimistic || m.seq <= 0) ? 1 : 0,
      seq: m.seq > 0 ? m.seq : 0
    });
  }
  rows.sort((a: MessageOrderRow, b: MessageOrderRow): number => {
    if (a.hasTime !== b.hasTime) { return b.hasTime - a.hasTime; }
    if (a.hasTime === 1 && a.time !== b.time) { return b.time - a.time; }
    if (a.unconfirmed !== b.unconfirmed) { return b.unconfirmed - a.unconfirmed; }
    if (a.seq !== b.seq) { return b.seq - a.seq; }
    return b.index - a.index;
  });
  const out: ChatMessage[] = [];
  for (let j = 0; j < rows.length; j++) { out.push(rows[j].msg); }
  return out;
}

/** 顶层消息身份（用于检测新消息；服务端消息用 seq，乐观消息用 requestId/localId）。 */
export function messageTopToken(msg: ChatMessage): string {
  if (!msg.optimistic && msg.seq > 0) { return 'seq:' + msg.seq; }
  if (msg.requestId.length > 0) { return 'req:' + msg.requestId; }
  return 'local:' + msg.localId;
}

function hashString32(value: string): string {
  let hash: number = 2166136261;
  for (let i = 0; i < value.length; i++) {
    hash ^= value.charCodeAt(i);
    hash = Math.imul(hash, 16777619) >>> 0;
  }
  return hash.toString(16);
}

function imageRenderKey(img: ChatImageRef): string {
  const data: string = img.data !== undefined ? img.data : '';
  const sample: string = data.length > 64
    ? data.substring(0, 32) + '|' + data.substring(data.length - 32)
    : data;
  const width: string = img.width !== undefined ? '' + img.width : '-';
  const height: string = img.height !== undefined ? '' + img.height : '-';
  const size: string = img.size !== undefined ? '' + img.size : '-';
  return img.attachmentRef + ',' + img.mediaType + ',' + width + ',' + height + ',' + size
    + ',' + data.length + ',' + hashString32(sample);
}

/**
 * 消息级 TTS 渲染摘要（0.2.2 TTS 停止刷新修复）：
 * - 仅助手且文本非空的“可朗读气泡”包含 TTS 相关状态；用户消息/空文本气泡不因 TTS 变化换键；
 * - 只有当前 speakingMessageId 对应的气泡会从 idle → speaking/paused（解决全局状态让所有气泡都显示“朗读中”）；
 * - 错误文案变化影响所有可朗读气泡；只对 TTS 相关项触发重绘，避免整列消息抖动。
 */
export function messageTtsStateKey(msg: ChatMessage, tts: TtsStatus, readMode: string): string {
  if (msg.role === 'user' || msg.text.trim().length === 0) { return ''; }
  if (readMode === 'off') { return 'off'; }
  // speakingMessageId 为空时保持旧语义（全局说话态）：所有可朗读气泡同步显示；正常路径均传消息 id。
  const active: boolean = tts.speaking
    && (tts.speakingMessageId.length === 0 || tts.speakingMessageId === msg.localId);
  const phase: string = active ? (tts.paused ? 'paused' : 'speaking') : 'idle';
  return readMode + '|' + phase + '|' + tts.error.length + ':' + hashString32(tts.error);
}

/**
 * ForEach 内容键：同一消息身份 + 内容/状态摘要。图片/状态/截断变化或重排后旧节点不复用；
 * TTS 可见状态经 messageTtsStateKey 作为可选第二参数传入（旧调用不传时保持原键）。
 * 不包含列表 index；图片 data 采用长度+首尾摘要，避免每次渲染哈希大段 base64。
 */
export function messageRenderKey(msg: ChatMessage, ttsPart: string = ''): string {
  const imageParts: string[] = [];
  for (let i = 0; i < msg.images.length; i++) { imageParts.push(imageRenderKey(msg.images[i])); }
  const base: string = msg.localId + '|' + msg.seq + '|' + msg.role + '|' + msg.time + '|' + msg.state
    + '|' + (msg.optimistic ? '1' : '0') + '|' + (msg.truncated ? '1' : '0')
    + '|' + (msg.interrupted ? '1' : '0') + '|' + msg.attachmentCount
    // 0.4.4：source 变化（图标增减）触发气泡重绘；缺省空串与旧键形状兼容。
    + '|' + (msg.source !== undefined ? msg.source : '')
    + '|' + msg.text.length + ':' + hashString32(msg.text)
    + '|' + imageParts.join(';');
  return ttsPart.length > 0 ? base + '|tts:' + ttsPart : base;
}

export interface MessageListUpdate {
  sessionChanged: boolean;
  topChanged: boolean;
  newMessageArrived: boolean;
  shouldScrollToTop: boolean;
  showNewMessages: boolean;
  unseenCount: number;
}

/**
 * 新消息/回顶状态机（纯逻辑，可 host 测试）：
 * - 会话切换/首次初始化：回到顶部，不显示提示；
 * - 在顶部时顶部消息变化：自动回顶显示新消息，不显示提示；
 * - 在下方查看旧历史时顶部消息变化：不滚动，累计 unseen 并显示提示；
 * - 仅用户回顶/点击提示/自己发送会清零提示；
 * - 历史加载更旧（顶部不变）、TTL/图片状态更新、乐观消息被同一 requestId 确认：不算新消息；
 * - 自己发送（noteOwnSend）后下一次快照强制回顶且不显示提示。
 */
export class MessageListTracker {
  private sessionId: string = '';
  private initialized: boolean = false;
  private topToken: string = '';
  private topRequestId: string = '';
  private topUnconfirmed: boolean = false;
  private atTop: boolean = true;
  private unseenCount: number = 0;
  private pendingReveal: boolean = false;

  reset(): void {
    this.sessionId = '';
    this.initialized = false;
    this.topToken = '';
    this.topRequestId = '';
    this.topUnconfirmed = false;
    this.atTop = true;
    this.unseenCount = 0;
    this.pendingReveal = false;
  }

  currentSessionId(): string { return this.sessionId; }
  isAtTop(): boolean { return this.atTop; }
  unseen(): number { return this.unseenCount; }
  shouldShowNewMessages(): boolean { return !this.atTop && this.unseenCount > 0; }

  /** @deprecated 0.2.2 起页面改用升序聊天式 ChatMessageListTracker；仅保留供历史测试/回滚参考。 */
  noteAtTop(value: boolean): void {
    if (this.atTop === value) { return; }
    this.atTop = value;
    if (value) { this.unseenCount = 0; }
  }

  /** 自己发送新消息：下一次快照强制回顶，清空“有新消息”。 */
  noteOwnSend(): void {
    this.pendingReveal = true;
    this.atTop = true;
    this.unseenCount = 0;
  }

  /** 点击“有新消息”或主动回顶：清除提示。 */
  jumpToTop(): void {
    this.pendingReveal = false;
    this.atTop = true;
    this.unseenCount = 0;
  }

  private rememberTop(msg: ChatMessage | undefined): void {
    if (msg === undefined) {
      this.topToken = '';
      this.topRequestId = '';
      this.topUnconfirmed = false;
      return;
    }
    this.topToken = messageTopToken(msg);
    this.topRequestId = msg.requestId;
    this.topUnconfirmed = msg.optimistic || msg.seq <= 0;
  }

  onMessages(sessionId: string, newestFirst: ChatMessage[]): MessageListUpdate {
    const top: ChatMessage | undefined = newestFirst.length > 0 ? newestFirst[0] : undefined;
    if (!this.initialized || sessionId !== this.sessionId) {
      this.sessionId = sessionId;
      this.initialized = true;
      this.atTop = true;
      this.unseenCount = 0;
      this.pendingReveal = false;
      this.rememberTop(top);
      return {
        sessionChanged: true,
        topChanged: true,
        newMessageArrived: false,
        shouldScrollToTop: true,
        showNewMessages: false,
        unseenCount: 0
      };
    }

    const nextToken: string = top !== undefined ? messageTopToken(top) : '';
    const topChanged: boolean = nextToken !== this.topToken;
    const prevRequestId: string = this.topRequestId;
    const prevUnconfirmed: boolean = this.topUnconfirmed;
    const sameLogicalConfirmation: boolean = top !== undefined && prevUnconfirmed
      && !top.optimistic && top.seq > 0 && prevRequestId.length > 0 && top.requestId === prevRequestId;

    if (this.pendingReveal) {
      this.pendingReveal = false;
      this.rememberTop(top);
      this.atTop = true;
      this.unseenCount = 0;
      return {
        sessionChanged: false,
        topChanged: topChanged,
        newMessageArrived: topChanged,
        shouldScrollToTop: true,
        showNewMessages: false,
        unseenCount: 0
      };
    }

    if (!topChanged) {
      if (top === undefined) { this.unseenCount = 0; }
      return {
        sessionChanged: false,
        topChanged: false,
        newMessageArrived: false,
        shouldScrollToTop: false,
        showNewMessages: this.shouldShowNewMessages(),
        unseenCount: this.unseenCount
      };
    }

    this.rememberTop(top);
    if (top === undefined) {
      this.unseenCount = 0;
      return {
        sessionChanged: false,
        topChanged: true,
        newMessageArrived: false,
        shouldScrollToTop: false,
        showNewMessages: false,
        unseenCount: 0
      };
    }
    if (sameLogicalConfirmation) {
      return {
        sessionChanged: false,
        topChanged: true,
        newMessageArrived: false,
        shouldScrollToTop: false,
        showNewMessages: this.shouldShowNewMessages(),
        unseenCount: this.unseenCount
      };
    }
    if (this.atTop) {
      this.unseenCount = 0;
      return {
        sessionChanged: false,
        topChanged: true,
        newMessageArrived: true,
        shouldScrollToTop: true,
        showNewMessages: false,
        unseenCount: 0
      };
    }
    this.unseenCount += 1;
    return {
      sessionChanged: false,
      topChanged: true,
      newMessageArrived: true,
      shouldScrollToTop: false,
      showNewMessages: true,
      unseenCount: this.unseenCount
    };
  }
}

// ============================================================================
// 0.2.2 聊天式消息列表（需求方/项目组 2026-12-20 新需求：旧在上 / 最新在下）
// p65 的 sortNewestFirst/MessageListTracker 已不再被页面使用，仅保留历史测试兼容。
// ============================================================================

export const BACK_TO_BOTTOM_TEXT: string = uiTexts('zh-Hans').backToBottom;
export const CHAT_NO_MORE_OLDER_TEXT: string = uiTexts('zh-Hans').olderNoMore;
export const CHAT_LOADING_OLDER_TEXT: string = uiTexts('zh-Hans').olderLoading;
export const CHAT_OLDER_HINT_TEXT: string = uiTexts('zh-Hans').olderHint;
export const CHAT_PULL_REFRESH_TEXT: string = uiTexts('zh-Hans').chatPullRefresh;
export const CHAT_RELEASE_REFRESH_TEXT: string = uiTexts('zh-Hans').chatReleaseRefresh;
export const CHAT_REFRESHING_TEXT: string = uiTexts('zh-Hans').chatRefreshing;
export const CHAT_REFRESH_FAILED_TEXT: string = uiTexts('zh-Hans').chatRefreshFailed;
export const CHAT_AUTO_REFRESH_INTERVAL_MS: number = 20000;
export const CHAT_AUTO_REFRESH_MIN_INTERVAL_MS: number = 15000;
export const CHAT_AUTO_REFRESH_MAX_INTERVAL_MS: number = 30000;
export const CHAT_AUTO_REFRESH_BACKOFF_CAP_MS: number = 120000;
export const BOTTOM_PULL_TRIGGER_VP: number = 56;
export const BOTTOM_PULL_MAX_VP: number = 96;

export const PULL_IDLE: string = 'idle';
export const PULL_PULLING: string = 'pulling';
export const PULL_READY: string = 'ready';
export const PULL_REFRESHING: string = 'refreshing';
export const PULL_FAILED: string = 'failed';

export const REFRESH_SOURCE_MANUAL: string = 'manual';
export const REFRESH_SOURCE_AUTO: string = 'auto';
export const REFRESH_BEGIN_STARTED: string = 'started';
export const REFRESH_BEGIN_JOINED: string = 'joined';
export const REFRESH_BEGIN_IGNORED: string = 'ignored';

interface ChatOrderRow {
  msg: ChatMessage;
  index: number;
  hasTime: number;
  time: number;
  confirmed: number;
  seq: number;
}

/**
 * 聊天式升序（不改入参；相同输入多次调用结果一致）：
 * 1) 缺有效时间（<=0/NaN/Infinity）的消息排最前（视为更早/未知时间），有效时间升序（旧在上、最新在下）；
 * 2) 同一时间：已确认（seq>0）先于本地乐观消息；已确认按 seq 升序；
 * 3) 同 seq 或同属本地乐观消息：按原始数组下标升序（本地创建序）；
 * 4) 缺时间组内同样按 2)/3) 排序。
 * 已确认消息只依赖 (time, seq)，刷新/倒序输入/重排结果一致（不抖）。
 */
export function sortOldestFirst(messages: ChatMessage[]): ChatMessage[] {
  const rows: ChatOrderRow[] = [];
  for (let i = 0; i < messages.length; i++) {
    const m: ChatMessage = messages[i];
    const valid: boolean = hasValidMessageTime(m.time);
    const confirmed: boolean = !m.optimistic && m.seq > 0;
    rows.push({
      msg: m,
      index: i,
      hasTime: valid ? 1 : 0,
      time: valid ? m.time : 0,
      confirmed: confirmed ? 1 : 0,
      seq: confirmed ? m.seq : 0
    });
  }
  rows.sort((a: ChatOrderRow, b: ChatOrderRow): number => {
    if (a.hasTime !== b.hasTime) { return a.hasTime - b.hasTime; }
    if (a.hasTime === 1 && a.time !== b.time) { return a.time - b.time; }
    if (a.confirmed !== b.confirmed) { return b.confirmed - a.confirmed; }
    if (a.confirmed === 1 && a.seq !== b.seq) { return a.seq - b.seq; }
    return a.index - b.index;
  });
  const out: ChatMessage[] = [];
  for (let j = 0; j < rows.length; j++) { out.push(rows[j].msg); }
  return out;
}

/** 顶部“更早”边界文案：空列表不显示；加载中/已到最早/仍可上滑加载。 */
export function olderEdgeText(hasMore: boolean, loading: boolean, count: number,
  lang: string = 'zh-Hans'): string {
  if (count <= 0) { return ''; }
  const t = uiTexts(lang);
  if (loading) { return t.olderLoading; }
  if (!hasMore) { return t.olderNoMore; }
  return t.olderHint;
}

/**
 * 上翻预加载门槛：首屏滚底完成、仍有更早、当前无历史请求、有消息、
 * 首个可见项已到顶部附近（含顶部提示项 0 或首条消息 1）、且当前不在底部。
 */
export function shouldPreloadOlder(
  hasMore: boolean,
  loading: boolean,
  count: number,
  firstVisibleIndex: number,
  atBottom: boolean,
  initialScrollDone: boolean
): boolean {
  return initialScrollDone && !atBottom && hasMore && !loading && count > 0 && firstVisibleIndex <= 1;
}

export interface ChatListUpdate {
  sessionChanged: boolean;
  initialLoad: boolean;
  newMessageArrived: boolean;
  shouldScrollToBottom: boolean;
  showNewMessages: boolean;
  unseenCount: number;
  atBottom: boolean;
}

/**
 * 聊天式滚动/新消息状态机（升序列表，最新在底部）：
 * - 切会话/首次有消息：回到底部，不显示提示；
 * - 在底部：新到达消息自动跟随（shouldScrollToBottom），不显示提示；
 * - 上翻旧消息（非底部）：新到达消息不强制拉走，累计 unseen 并显示“有新消息/回到底部”；
 * - 加载更早（seq 更小）/状态或 TTL 更新/乐观消息被同一 requestId 确认：不算新消息；
 * - 自己发送：下一次快照强制滚底；自己消息确认不算新消息；
 * - 回到底部/点击浮钮：清除提示；
 * - 新消息只统计确认消息的 seq 增量（seq 大于上次最大 seq 且非本地乐观确认）。
 */
export class ChatMessageListTracker {
  private sessionId: string = '';
  private initialized: boolean = false;
  private maxSeq: number = 0;
  private hasBaseline: boolean = false;
  private optimisticRequestIds: string[] = [];
  private atBottom: boolean = true;
  private unseenCount: number = 0;
  private pendingReveal: boolean = false;

  reset(): void {
    this.sessionId = '';
    this.initialized = false;
    this.maxSeq = 0;
    this.hasBaseline = false;
    this.optimisticRequestIds = [];
    this.atBottom = true;
    this.unseenCount = 0;
    this.pendingReveal = false;
  }

  currentSessionId(): string { return this.sessionId; }
  isAtBottom(): boolean { return this.atBottom; }
  unseen(): number { return this.unseenCount; }
  shouldShowNewMessages(): boolean { return !this.atBottom && this.unseenCount > 0; }

  /** 列表滚动位置变化：回到底部时清除未读提示。 */
  noteAtBottom(value: boolean): void {
    if (this.atBottom === value) { return; }
    this.atBottom = value;
    if (value) { this.unseenCount = 0; }
  }

  /** 自己发送新消息：下一次快照强制滚到底部，清空提示。 */
  noteOwnSend(): void {
    this.pendingReveal = true;
    this.atBottom = true;
    this.unseenCount = 0;
  }

  /** 点击“有新消息/回到底部”：清提示并视为已在底部（页面负责滚到底）。 */
  jumpToBottom(): void {
    this.pendingReveal = false;
    this.atBottom = true;
    this.unseenCount = 0;
  }

  private rememberBaseline(oldestFirst: ChatMessage[]): void {
    let maxSeq: number = 0;
    const reqIds: string[] = [];
    for (let i = 0; i < oldestFirst.length; i++) {
      const m: ChatMessage = oldestFirst[i];
      if (!m.optimistic && m.seq > 0) {
        if (m.seq > maxSeq) { maxSeq = m.seq; }
      } else if (m.requestId.length > 0) {
        if (reqIds.indexOf(m.requestId) < 0) { reqIds.push(m.requestId); }
      }
    }
    this.maxSeq = maxSeq;
    this.optimisticRequestIds = reqIds;
    this.hasBaseline = oldestFirst.length > 0;
  }

  onMessages(sessionId: string, oldestFirst: ChatMessage[]): ChatListUpdate {
    const sessionChanged: boolean = !this.initialized || sessionId !== this.sessionId;
    if (sessionChanged) {
      this.sessionId = sessionId;
      this.initialized = true;
      this.atBottom = true;
      this.unseenCount = 0;
      this.pendingReveal = false;
      this.rememberBaseline(oldestFirst);
      return {
        sessionChanged: true,
        initialLoad: oldestFirst.length > 0,
        newMessageArrived: false,
        shouldScrollToBottom: true,
        showNewMessages: false,
        unseenCount: 0,
        atBottom: true
      };
    }

    // 空会话/清空：重置基线，不误报、不滚动
    if (oldestFirst.length === 0) {
      this.maxSeq = 0;
      this.hasBaseline = false;
      this.optimisticRequestIds = [];
      this.unseenCount = 0;
      return {
        sessionChanged: false,
        initialLoad: false,
        newMessageArrived: false,
        shouldScrollToBottom: false,
        showNewMessages: false,
        unseenCount: 0,
        atBottom: this.atBottom
      };
    }

    // 首次拿到消息（初始空态 → 历史到达）：当作初始加载，滚底不提示
    if (!this.hasBaseline) {
      this.rememberBaseline(oldestFirst);
      this.atBottom = true;
      this.unseenCount = 0;
      this.pendingReveal = false;
      return {
        sessionChanged: false,
        initialLoad: true,
        newMessageArrived: false,
        shouldScrollToBottom: true,
        showNewMessages: false,
        unseenCount: 0,
        atBottom: true
      };
    }

    const prevMaxSeq: number = this.maxSeq;
    const prevOptimistic: string[] = this.optimisticRequestIds;
    let nextMaxSeq: number = prevMaxSeq;
    let newCount: number = 0;
    let confirmationCount: number = 0;
    const nextOptimistic: string[] = [];
    for (let i = 0; i < oldestFirst.length; i++) {
      const m: ChatMessage = oldestFirst[i];
      if (!m.optimistic && m.seq > 0) {
        if (m.seq > nextMaxSeq) { nextMaxSeq = m.seq; }
        if (m.seq > prevMaxSeq) {
          if (m.requestId.length > 0 && prevOptimistic.indexOf(m.requestId) >= 0) {
            confirmationCount += 1;
          } else {
            newCount += 1;
          }
        }
      } else if (m.requestId.length > 0 && nextOptimistic.indexOf(m.requestId) < 0) {
        nextOptimistic.push(m.requestId);
      }
    }
    this.maxSeq = nextMaxSeq;
    this.optimisticRequestIds = nextOptimistic;

    if (this.pendingReveal) {
      this.pendingReveal = false;
      this.atBottom = true;
      this.unseenCount = 0;
      return {
        sessionChanged: false,
        initialLoad: false,
        newMessageArrived: false,
        shouldScrollToBottom: true,
        showNewMessages: false,
        unseenCount: 0,
        atBottom: true
      };
    }

    if (newCount > 0 && !this.atBottom) {
      this.unseenCount += newCount;
    }
    const follow: boolean = this.atBottom && (newCount > 0 || confirmationCount > 0);
    return {
      sessionChanged: false,
      initialLoad: false,
      newMessageArrived: newCount > 0,
      shouldScrollToBottom: follow,
      showNewMessages: this.shouldShowNewMessages(),
      unseenCount: this.unseenCount,
      atBottom: this.atBottom
    };
  }
}

/** 自动刷新退避：base * 2^min(failures,3)，上限 120s。 */
export function autoRefreshBackoffMs(baseIntervalMs: number, failures: number): number {
  let factor: number = 1;
  const n: number = failures > 3 ? 3 : (failures < 0 ? 0 : failures);
  for (let i = 0; i < n; i++) { factor = factor * 2; }
  const delay: number = baseIntervalMs * factor;
  return delay > CHAT_AUTO_REFRESH_BACKOFF_CAP_MS ? CHAT_AUTO_REFRESH_BACKOFF_CAP_MS : delay;
}

export interface ChatRefreshFinish {
  source: string;
  success: boolean;
  manualJoined: boolean;
  nextDelayMs: number;
}

/**
 * 定时异步刷新状态机（页面持有 timer，本类只做纯状态）：
 * - 默认 20s（可设 15–30s，构造参数会钳制在该区间）；
 * - start/stop 对应页面可见（onPageShow/onPageHide、aboutToAppear/aboutToDisappear）；
 * - autoDue(now) 到点且不在途才可自动触发；
 * - 手动下拉与自动刷新互斥/合流：在途时手动 begin 返回 joined（复用同一请求，不并发）；
 * - finish：成功重置失败计数并按基础间隔排下一次；失败累计并指数退避（静默）；
 * - 成功/失败只影响下一次时刻，不触发发送/其它请求。
 */
export class ChatAutoRefreshMachine {
  private baseIntervalMs: number = CHAT_AUTO_REFRESH_INTERVAL_MS;
  private running: boolean = false;
  private busy: boolean = false;
  private failures: number = 0;
  private nextDueAtMs: number = 0;
  private currentSource: string = '';
  private manualJoined: boolean = false;

  constructor(baseIntervalMs: number = CHAT_AUTO_REFRESH_INTERVAL_MS) {
    if (baseIntervalMs < CHAT_AUTO_REFRESH_MIN_INTERVAL_MS) {
      this.baseIntervalMs = CHAT_AUTO_REFRESH_MIN_INTERVAL_MS;
    } else if (baseIntervalMs > CHAT_AUTO_REFRESH_MAX_INTERVAL_MS) {
      this.baseIntervalMs = CHAT_AUTO_REFRESH_MAX_INTERVAL_MS;
    } else {
      this.baseIntervalMs = baseIntervalMs;
    }
  }

  intervalMs(): number { return this.baseIntervalMs; }
  isRunning(): boolean { return this.running; }
  isBusy(): boolean { return this.busy; }
  failureCount(): number { return this.failures; }
  nextDueAt(): number { return this.nextDueAtMs; }
  start(nowMs: number): void {
    if (this.running) { return; }
    this.running = true;
    const delay: number = this.failures > 0
      ? autoRefreshBackoffMs(this.baseIntervalMs, this.failures)
      : this.baseIntervalMs;
    this.nextDueAtMs = nowMs + delay;
  }

  stop(): void {
    this.running = false;
  }

  /** 距下一次到期的毫秒数（未运行/在途返回 -1）。 */
  msUntilDue(nowMs: number): number {
    if (!this.running || this.busy) { return -1; }
    const remain: number = this.nextDueAtMs - nowMs;
    return remain > 0 ? remain : 0;
  }

  autoDue(nowMs: number): boolean {
    return this.running && !this.busy && nowMs >= this.nextDueAtMs;
  }

  /** 条件不满足（如分页在途/连接未就绪）时把下一次到期时间后移，不计失败。 */
  deferBy(nowMs: number, delayMs: number): void {
    if (this.busy) { return; }
    const d: number = delayMs > 0 ? delayMs : 0;
    this.nextDueAtMs = nowMs + d;
  }

  /**
   * 请求开始：手动可与在途自动合流（joined）；自动仅在到点且空闲时 started；
   * 手动在途/重复下拉/自动未到点 → ignored。
   */
  begin(source: string, nowMs: number): string {
    if (this.busy) {
      if (source === REFRESH_SOURCE_MANUAL) {
        this.manualJoined = true;
        return REFRESH_BEGIN_JOINED;
      }
      return REFRESH_BEGIN_IGNORED;
    }
    if (source === REFRESH_SOURCE_AUTO && !this.autoDue(nowMs)) {
      return REFRESH_BEGIN_IGNORED;
    }
    this.busy = true;
    this.currentSource = source;
    this.manualJoined = false;
    return REFRESH_BEGIN_STARTED;
  }

  finish(success: boolean, nowMs: number): ChatRefreshFinish {
    const source: string = this.currentSource;
    const joined: boolean = this.manualJoined;
    this.busy = false;
    this.currentSource = '';
    this.manualJoined = false;
    if (success) {
      this.failures = 0;
    } else {
      this.failures += 1;
    }
    const delay: number = success
      ? this.baseIntervalMs
      : autoRefreshBackoffMs(this.baseIntervalMs, this.failures);
    this.nextDueAtMs = nowMs + delay;
    return {
      source: source,
      success: success,
      manualJoined: joined,
      nextDelayMs: delay
    };
  }
}

/** 底部下拉刷新提示文案（idle 返回空串=不显示）。 */
export function bottomPullHintText(phase: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (phase === PULL_PULLING) { return t.chatPullRefresh; }
  if (phase === PULL_READY) { return t.chatReleaseRefresh; }
  if (phase === PULL_REFRESHING) { return t.chatRefreshing; }
  if (phase === PULL_FAILED) { return t.chatRefreshFailed; }
  return '';
}

/**
 * 底部上拉刷新手势状态机（需求④，需求方 实测反馈：底部由“向下拖拽刷新”改为“向上拖拽刷新”）：
 * - 触摸按下时必须 atBottom 才 armed；非底部（上翻旧消息）不产生任何刷新手势；
 * - 向上拉动超过 BOTTOM_PULL_TRIGGER_VP 进入 ready（“松开刷新”），未过阈值松手取消；
 *   底部向上拽为越界手势，不会滚动列表，也不与“上翻加载更早消息”冲突（加载更早只在顶部触发）；
 * - 松开且 ready → refreshing（返回 refresh，页面发起刷新）；
 * - refreshing 中防重入（继续触摸/上拉无效）；finish(success) → idle 或 failed；
 * - 刷新完成后不保留任何已加载历史（页面/AppStore 只合并最新页）。
 */
export class BottomPullRefreshMachine {
  private phaseValue: string = PULL_IDLE;
  private armed: boolean = false;
  private startY: number = 0;
  private lastY: number = 0;
  private distanceValue: number = 0;

  phase(): string { return this.phaseValue; }
  pullDistance(): number { return this.distanceValue; }
  isRefreshing(): boolean { return this.phaseValue === PULL_REFRESHING; }

  reset(): void {
    this.phaseValue = PULL_IDLE;
    this.armed = false;
    this.startY = 0;
    this.lastY = 0;
    this.distanceValue = 0;
  }

  onTouchDown(y: number, atBottom: boolean): void {
    if (this.phaseValue === PULL_REFRESHING) { return; }
    this.armed = atBottom;
    this.startY = y;
    this.lastY = y;
    this.distanceValue = 0;
    this.phaseValue = PULL_IDLE;
  }

  onTouchMove(y: number): void {
    if (!this.armed || this.phaseValue === PULL_REFRESHING) { return; }
    // 需求④（手势反向）：增量判定——delta>0 为向上加深（累计）；delta<=0 为回拉向下＝取消归零
    // （底部+向下=普通滚动/越界回弹，不刷新不加载，回拉即撤销已累计距离）。
    const delta: number = this.lastY - y;
    this.lastY = y;
    if (delta <= 0) {
      this.distanceValue = 0;
      this.phaseValue = PULL_IDLE;
      return;
    }
    const grown: number = this.distanceValue + delta;
    this.distanceValue = grown > BOTTOM_PULL_MAX_VP ? BOTTOM_PULL_MAX_VP : grown;
    this.phaseValue = this.distanceValue >= BOTTOM_PULL_TRIGGER_VP ? PULL_READY : PULL_PULLING;
  }

  /** 松手：返回 'refresh' 或 'none'。 */
  onTouchUp(): string {
    if (this.phaseValue === PULL_REFRESHING) {
      this.armed = false;
      return 'none';
    }
    const fire: boolean = this.armed && this.phaseValue === PULL_READY;
    this.armed = false;
    if (fire) {
      this.phaseValue = PULL_REFRESHING;
      this.distanceValue = 0;
      return 'refresh';
    }
    this.phaseValue = PULL_IDLE;
    this.distanceValue = 0;
    return 'none';
  }

  onTouchCancel(): void {
    if (this.phaseValue === PULL_REFRESHING) { return; }
    this.armed = false;
    this.distanceValue = 0;
    this.phaseValue = PULL_IDLE;
  }

  finish(success: boolean): void {
    if (this.phaseValue !== PULL_REFRESHING) { return; }
    this.phaseValue = success ? PULL_IDLE : PULL_FAILED;
    this.distanceValue = 0;
    this.armed = false;
  }
}

/**
 * 需求⑤：会话详情右缘 ↑/↓ 边缘跳转浮钮显隐（纯逻辑，页面直接消费）。
 * 显隐策略（自选一档，项目组 报备口径）：默认隐藏，滚动离开对应边缘阈值才显示——
 * - ↑（跳第一条消息）：首可见项越过顶部阈值（> CHAT_EDGE_JUMP_TOP_THRESHOLD_INDEX，即已离开顶部）才显示；
 * - ↓（跳最新消息）：离开底部（!atBottom）才显示；
 * - 空列表一律不显示。理由：常显会遮挡右缘消息内容/滚动条且多数时间不可用（已在该边缘时点了无用），
 *   离开边缘即“该按钮可起作用”的最小充分条件，按钮只在需要时出现，遮挡面最小。
 */
export const CHAT_EDGE_JUMP_TOP_THRESHOLD_INDEX: number = 1;

export interface ChatEdgeJumpVisibility {
  showUp: boolean;
  showDown: boolean;
}

export function chatEdgeJumpVisibility(firstVisibleIndex: number, atBottom: boolean, messageCount: number): ChatEdgeJumpVisibility {
  if (messageCount <= 0) {
    const none: ChatEdgeJumpVisibility = { showUp: false, showDown: false };
    return none;
  }
  const v: ChatEdgeJumpVisibility = {
    showUp: firstVisibleIndex > CHAT_EDGE_JUMP_TOP_THRESHOLD_INDEX,
    showDown: !atBottom
  };
  return v;
}

/** 需求⑤：边缘跳转锚点索引（List 升序布局，含顶部“更早”边界项偏移）；↑=第一条消息，↓=最后一条消息；无消息返回 -1。 */
export function chatEdgeJumpTargetIndex(direction: string, messageCount: number, hasOlderEdge: boolean): number {
  if (messageCount <= 0) { return -1; }
  if (direction === 'up') { return hasOlderEdge ? 1 : 0; }
  if (direction === 'down') { return hasOlderEdge ? messageCount : messageCount - 1; }
  return -1;
}

/**
 * 缺陷②修复：pending 横幅只对“最后一条 user 消息之后没有 assistant 回复”的轮次输出；
 * 其后有 assistant（已回复）则不出横幅。earlier 轮次的 replied 状态不再造成粘滞横幅。
 */
export function pendingStatusBannerText(messages: ChatMessage[], lang: string = 'zh-Hans'): string {
  let lastUser: ChatMessage | undefined = undefined;
  for (let i = messages.length - 1; i >= 0; i--) {
    const m: ChatMessage = messages[i];
    if (m.role === 'user') { lastUser = m; break; }
  }
  if (lastUser === undefined) { return ''; }
  if (lastUser.seq > 0) {
    for (let j = 0; j < messages.length; j++) {
      const m: ChatMessage = messages[j];
      if (m.role === 'assistant' && m.seq > lastUser.seq) { return ''; }
    }
  }
  const t = uiTexts(lang);
  if (lastUser.state === MessageState.INPUT_REQUIRED) { return t.pendingInputRequired; }
  if (lastUser.state === MessageState.FAILED) { return t.pendingSendFailed; }
  if (lastUser.state === MessageState.TIMEOUT) { return t.pendingTimeout; }
  if (lastUser.state === MessageState.PROCESSING) { return t.pendingProcessing; }
  if (lastUser.state === MessageState.SUBMITTED) { return t.pendingSubmitted; }
  if (lastUser.state === MessageState.SENDING) { return t.pendingSending; }
  return '';
}
