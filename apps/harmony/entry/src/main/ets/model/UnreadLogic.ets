/**
 * UnreadLogic：0.2.4 需求①「会话列表未读标记」+ 需求②「新消息提示音」的纯逻辑
 * （项目组 2026-12-21 22:56 补充派单，unread-badge-impl；可主机复算，不依赖 ArkUI/Kit）。
 *
 * 设计口径（最小侵入，全部为新增键/新增文件，不动既有冻结持久化键）：
 *  - 已读位点：KeyStore Preferences 新键 `readPositions`，存 JSON 数组
 *    [{sessionId, lastReadSeq}]（形状与 AppStore.SeqCursor 对齐，便于合流）；
 *  - 判定：unreadDelta(latestSeq, lastReadSeq) —— latestSeq<=0（该会话本机从未取过历史，
 *    不知道最新 seq）时如实返回 0（不猜未读）；lastReadSeq >= latestSeq 时 0；
 *  - 打开会话即清：AppStore 在 applyItems（历史入库统一入口）发现 sessionId===currentSessionId
 *    时把已读位点推进到最新 seq —— 覆盖 openSession/await/refresh 三条路径；
 *  - 声音：`newMessageSoundEnabled`（StoredSettings 新键，默认开）；
 *    shouldPlayNewMessageSound(enabled, hasNewAssistant)：
 *    「开关开 + 确有新 assistant 消息」即播（需求方 手测 hotfix 设计改定：当前会话也给提示音，
 *    短滴声与 TTS 朗读并存不冲突）；判定不读 ttsReadMode（互不影响）。
 */

import { uiTexts } from './UiTexts';

/** 与 AppStore.SeqCursor 同形状（sessionId 唯一；lastReadSeq>=0）。 */
export interface ReadCursor {
  sessionId: string;
  lastReadSeq: number;
}

/** 本机已读位点集合上限（与 HIDDEN_SESSIONS_MAX 同量级，防 Preferences 无限增长）。 */
export const READ_POSITIONS_MAX: number = 500;

/** 需求② 新增持久化键（StoredSettings；不在 0.2.2 冻结清单内，属新增键）。 */
export const NEW_MESSAGE_SOUND_KEY: string = 'newMessageSoundEnabled';
/** 默认开启：IM 类产品短提示音默认开是惯例；用户可在设置“语音组”一键关闭（报告已报备 需求方）。 */
export const NEW_MESSAGE_SOUND_DEFAULT: boolean = true;
/** 设置页 toggle 锚点 id（真机 dump 判据）。 */
export const NEW_MESSAGE_SOUND_TOGGLE_ID: string = 'newMessageSoundToggle';
/** 设置页文案（静态文案；与动态结果串不重叠）。 */
export const NEW_MESSAGE_SOUND_TITLE: string = uiTexts('zh-Hans').soundTitle;
export const NEW_MESSAGE_SOUND_DESC: string = uiTexts('zh-Hans').soundDesc;

/** 损坏值/缺省归一：仅显式 boolean 生效，否则回默认值。 */
export function normalizeNewMessageSoundEnabled(v: boolean): boolean {
  return typeof v === 'boolean' ? v : NEW_MESSAGE_SOUND_DEFAULT;
}

/** 未读增量（seq 差量口径；latestSeq<=0 或已读到最新返回 0，不猜）。 */
export function unreadDelta(latestSeq: number, lastReadSeq: number): number {
  if (typeof latestSeq !== 'number' || !Number.isFinite(latestSeq) || latestSeq <= 0) { return 0; }
  const read: number = typeof lastReadSeq === 'number' && Number.isFinite(lastReadSeq) && lastReadSeq > 0
    ? Math.floor(lastReadSeq) : 0;
  if (read >= latestSeq) { return 0; }
  return Math.floor(latestSeq) - read;
}

/** 是否有未读（unreadDelta>0）。 */
export function hasUnread(latestSeq: number, lastReadSeq: number): boolean {
  return unreadDelta(latestSeq, lastReadSeq) > 0;
}

/**
 * 0.2.5 vc7 r4 P0（列表页误朗读，需求方 实测 2026-12-22）自动朗读双门控：
 * 设计口径=自动朗读只在"会话详情页可见 且 该详情页会话就是本批消息所属会话"时触发。
 *  ① 页面门：visibleSessionId 非空 —— SessionDetailPage aboutToAppear 登记、
 *     aboutToDisappear 解除（AppStore.noteSessionDetailShown/Hidden）；列表页/其他页恒为空。
 *  ② 会话门：sessionId === visibleSessionId —— 只读"当前正在看的这个会话"的新回复。
 *  allowAutoRead（数据面：await/livePush/refresh 新到达）与 readMode==='auto'（用户开关）
 *  仍为前置条件；手动点读路径（MessageBubble 直调 speakText）不经过本判定，不受影响。
 */
export function ttsAutoReadAllowed(
  sessionId: string,
  currentSessionId: string,
  visibleSessionId: string,
  readMode: string,
  allowAutoRead: boolean
): boolean {
  if (!allowAutoRead) { return false; }
  if (readMode !== 'auto') { return false; }
  if (typeof visibleSessionId !== 'string' || visibleSessionId.length === 0) { return false; }
  if (typeof currentSessionId !== 'string' || currentSessionId.length === 0) { return false; }
  if (typeof sessionId !== 'string' || sessionId.length === 0) { return false; }
  // ①会话门（项目组 裁决口径）：本批消息所属会话必须是 AppStore 当前会话；
  // ②页面门：SessionDetailPage 可见且登记的就是本会话（列表页/其他页恒空）。
  return sessionId === currentSessionId && sessionId === visibleSessionId;
}

/**
 * 播放判定（需求方 手测验收 hotfix 2026-12-22 设计改定）：开关 + 确有新 assistant 消息即播；
 * 当前会话与非当前会话均生效（短滴声与 TTS 长文朗读先后触发不冲突；TTS 判定不读本函数、
 * 本函数不读 ttsReadMode——互不影响可并存）。是否"确有新到达"由 AppStore 事件口径判定
 * （livePush 或 seq>基线），本函数只管开关与有无新回复。
 */
export function shouldPlayNewMessageSound(
  enabled: boolean,
  hasNewAssistant: boolean
): boolean {
  return normalizeNewMessageSoundEnabled(enabled) && hasNewAssistant === true;
}

/** 序列化：只保留 sessionId/lastReadSeq 两个字段（不含任何正文）。 */
export function serializeReadPositions(list: ReadCursor[]): string {
  const out: ReadCursor[] = [];
  for (let i = 0; i < list.length && out.length < READ_POSITIONS_MAX; i++) {
    out.push({ sessionId: list[i].sessionId, lastReadSeq: list[i].lastReadSeq });
  }
  return JSON.stringify(out);
}

/**
 * 容错解析：非数组/坏 JSON→空；忽略非法项；按 sessionId 去重；最多 READ_POSITIONS_MAX 条。
 * （与 parseHiddenSessions 同款容错口径。）
 */
export function parseReadPositions(raw: string): ReadCursor[] {
  const result: ReadCursor[] = [];
  if (typeof raw !== 'string' || raw.length === 0) { return result; }
  try {
    const parsed: ReadCursor[] = JSON.parse(raw) as ReadCursor[];
    if (!Array.isArray(parsed)) { return result; }
    for (let i = 0; i < parsed.length && result.length < READ_POSITIONS_MAX; i++) {
      const p: ReadCursor = parsed[i];
      if (p === null || p === undefined || typeof p.sessionId !== 'string') { continue; }
      const sid: string = p.sessionId.trim();
      if (sid.length === 0 || sid.length > 128) { continue; }
      const seq: number = typeof p.lastReadSeq === 'number' && Number.isFinite(p.lastReadSeq) && p.lastReadSeq > 0
        ? Math.floor(p.lastReadSeq) : 0;
      let dup: boolean = false;
      for (let j = 0; j < result.length; j++) {
        if (result[j].sessionId === sid) { dup = true; break; }
      }
      if (dup) { continue; }
      result.push({ sessionId: sid, lastReadSeq: seq });
    }
  } catch (e) {
    return [];
  }
  return result;
}

/**
 * 推进某会话已读位点：已有项原位更新（取更大 seq，防止旧响应回退位点）；
 * 新项插到头部；超上限丢弃尾部最旧项。输入数组不变，返回新数组。
 */
export function markReadAt(list: ReadCursor[], sessionId: string, seq: number): ReadCursor[] {
  const sid: string = sessionId.trim();
  if (sid.length === 0 || seq <= 0) { return copyReadPositions(list); }
  const out: ReadCursor[] = [];
  let replaced: boolean = false;
  for (let i = 0; i < list.length; i++) {
    if (list[i].sessionId === sid) {
      const next: number = seq > list[i].lastReadSeq ? Math.floor(seq) : list[i].lastReadSeq;
      out.push({ sessionId: sid, lastReadSeq: next });
      replaced = true;
    } else {
      out.push({ sessionId: list[i].sessionId, lastReadSeq: list[i].lastReadSeq });
    }
  }
  if (!replaced) {
    out.unshift({ sessionId: sid, lastReadSeq: Math.floor(seq) });
  }
  return out.length > READ_POSITIONS_MAX ? out.slice(0, READ_POSITIONS_MAX) : out;
}

function copyReadPositions(list: ReadCursor[]): ReadCursor[] {
  const out: ReadCursor[] = [];
  for (let i = 0; i < list.length; i++) {
    out.push({ sessionId: list[i].sessionId, lastReadSeq: list[i].lastReadSeq });
  }
  return out;
}

/** 查询某会话已读位点（无记录=0）。 */
export function readSeqFor(list: ReadCursor[], sessionId: string): number {
  for (let i = 0; i < list.length; i++) {
    if (list[i].sessionId === sessionId) { return list[i].lastReadSeq; }
  }
  return 0;
}

/**
 * SessionReadFlow (2026-12-25 Harmony unread-red-dot race fix; 需求方final rule):
 * Kit-free state for detail visibility/current session + historyLoaded record, shared by AppStore.
 * - User already in detail: clear known unread immediately using cursorFor, regardless of whether
 *   history has finished/failed (no historyLoaded gate in noteDetailShown/markReadSeqOnItems);
 * - list page (detailVisible empty)/background session never silently marks read;
 * - noteDetailHidden only clears visibility; historyLoaded/request sequence remain as records/guards;
 * - stale history responses still cannot set historyLoaded/current or mark another session.
 */
export class SessionReadFlow {
  private currentSessionIdValue: string = '';
  private detailVisible: string = '';
  private historyLoaded: string = '';
  private historyRequestSeqValue: number = 0;

  beginHistoryLoad(sessionId: string, requestSeq: number): void {
    this.currentSessionIdValue = sessionId;
    this.historyRequestSeqValue = requestSeq;
    this.historyLoaded = '';
  }

  historyLoadSucceeded(sessionId: string, requestSeq: number, latestRequestSeq: number,
    currentSessionId: string): void {
    if (sessionId.length === 0 || sessionId !== currentSessionId) { return; }
    if (requestSeq !== this.historyRequestSeqValue || requestSeq !== latestRequestSeq) { return; }
    this.currentSessionIdValue = currentSessionId;
    this.historyLoaded = sessionId;
  }

  historyLoadFailed(sessionId: string, requestSeq: number, latestRequestSeq: number,
    currentSessionId: string): void {
    if (sessionId.length > 0 && sessionId === currentSessionId
      && requestSeq === this.historyRequestSeqValue && requestSeq === latestRequestSeq) {
      this.historyLoaded = '';
    }
  }

  /** Pagination/refresh/item-sync/restore successful history for the current session. */
  markHistoryLoaded(sessionId: string, currentSessionId: string): void {
    if (sessionId.length === 0 || sessionId !== currentSessionId) { return; }
    this.currentSessionIdValue = currentSessionId;
    this.historyLoaded = sessionId;
  }

  /** Registers detail visibility first; returns known mark seq when current+session matches and cursor>0.
   *  需求方新口径：不要求 historyLoaded（history 慢/失败/未回时也必须及时清已知未读）。 */
  noteDetailShown(sessionId: string, currentSessionId: string, latestSeq: number): number {
    this.detailVisible = sessionId;
    this.currentSessionIdValue = currentSessionId;
    if (sessionId.length === 0 || sessionId !== currentSessionId) { return 0; }
    if (typeof latestSeq !== 'number' || !Number.isFinite(latestSeq) || latestSeq <= 0) { return 0; }
    return Math.floor(latestSeq);
  }

  noteDetailHidden(sessionId: string): void {
    if (this.detailVisible === sessionId) { this.detailVisible = ''; }
  }

  /** New/replayed items while detail visible + current => mark known seq; else 0.
   *  需求方新口径：不要求 historyLoaded（详情可见+当前会话+已知 cursor 即推进）；列表/后台仍不推进。 */
  markReadSeqOnItems(sessionId: string, latestSeq: number): number {
    if (sessionId.length === 0 || sessionId !== this.detailVisible
      || sessionId !== this.currentSessionIdValue) { return 0; }
    if (typeof latestSeq !== 'number' || !Number.isFinite(latestSeq) || latestSeq <= 0) { return 0; }
    return Math.floor(latestSeq);
  }

  /**
   * Clear all flow state for unpair/rotateKeys/clearLocalData/new pairing (H-1).
   * Does not touch persistent readCursors: cleanup methods keep their existing cursor semantics.
   */
  reset(): void {
    this.currentSessionIdValue = '';
    this.detailVisible = '';
    this.historyLoaded = '';
    this.historyRequestSeqValue = 0;
  }

  detailVisibleSessionId(): string { return this.detailVisible; }
  historyLoadedSessionId(): string { return this.historyLoaded; }
  currentSessionId(): string { return this.currentSessionIdValue; }
  requestSeq(): number { return this.historyRequestSeqValue; }
}
