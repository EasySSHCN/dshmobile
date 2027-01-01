/**
 * 会话与附件模型，以及“只持久化元数据”的恢复辅助（方案 §6.4）。
 * 持久化内容仅：待确认请求元数据（sessionId/requestId/createdAt）+ 每会话 seq 游标；
 * 不包含正文/图片/音频/token。重启后经 session.history 重取消息。
 */
import { ProjectedItem, ProjectedMessage, SessionSummary } from './Protocol';
import { ChatMessage, fromProjectedMessage, MessageState } from './Message';
import { preserveProjectedLocalImages } from './ImageMergeLogic';

export interface SessionView {
  sessionId: string;
  title: string;
  updatedAt: number;
  /**
   * 0.4.4：列表行最新消息时间（网关 lastMessageAt opt-in 下发；
   * 缺失/非正数 = 回退 updatedAt 显示，与详情页最新消息时间口径一致）。
   */
  lastMessageAt?: number;
  running: boolean;
  agentAvailable: boolean;
  /** 服务端下发的归档态；旧服务端/无归档能力时恒为 false（不猜测）。 */
  archived: boolean;
  /** 0.2.1 workspace 归属（网关下发；旧网关缺省，APP 归入“未分组”）。 */
  workspaceId?: string;
  workspaceTitle?: string;
  workspacePath?: string;
}

export function toSessionView(s: SessionSummary): SessionView {
  const title: string = s.title !== undefined && s.title.length > 0 ? s.title : s.sessionId.substring(0, 8);
  const view: SessionView = {
    sessionId: s.sessionId,
    title: title,
    updatedAt: s.updatedAt,
    running: s.running,
    agentAvailable: s.agentAvailable,
    archived: s.archived === true
  };
  // 0.4.4：仅在网关下发合法正值时携带（缺失/非正数 → 显示回退 updatedAt）。
  if (s.lastMessageAt !== undefined && s.lastMessageAt > 0) { view.lastMessageAt = s.lastMessageAt; }
  if (s.workspaceId !== undefined) { view.workspaceId = s.workspaceId; }
  if (s.workspaceTitle !== undefined) { view.workspaceTitle = s.workspaceTitle; }
  if (s.workspacePath !== undefined) { view.workspacePath = s.workspacePath; }
  return view;
}

export interface PendingRequestMeta {
  requestId: string;
  sessionId: string;
  createdAt: number;
}

export interface SeqCursor {
  sessionId: string;
  lastSeq: number;
}

export interface PendingState {
  v: number;
  requests: PendingRequestMeta[];
  cursors: SeqCursor[];
}

/** 新增/替换待确认请求元数据（按 requestId 去重）。 */
export function upsertPendingMeta(list: PendingRequestMeta[], meta: PendingRequestMeta): PendingRequestMeta[] {
  const out: PendingRequestMeta[] = [];
  let replaced: boolean = false;
  for (let i = 0; i < list.length; i++) {
    const p: PendingRequestMeta = list[i];
    if (p.requestId === meta.requestId) {
      out.push({ requestId: meta.requestId, sessionId: meta.sessionId, createdAt: meta.createdAt });
      replaced = true;
    } else {
      out.push({ requestId: p.requestId, sessionId: p.sessionId, createdAt: p.createdAt });
    }
  }
  if (!replaced) { out.push({ requestId: meta.requestId, sessionId: meta.sessionId, createdAt: meta.createdAt }); }
  return out;
}

export function removePendingMeta(list: PendingRequestMeta[], requestId: string): PendingRequestMeta[] {
  const out: PendingRequestMeta[] = [];
  for (let i = 0; i < list.length; i++) {
    if (list[i].requestId !== requestId) { out.push(list[i]); }
  }
  return out;
}

/** 仅元数据持久化（不含正文），重启后通过 session.history 恢复消息（方案 §6.4）。 */
export function serializePendingMeta(list: PendingRequestMeta[]): string {
  const out: PendingRequestMeta[] = [];
  for (let i = 0; i < list.length; i++) {
    const p: PendingRequestMeta = list[i];
    out.push({ requestId: p.requestId, sessionId: p.sessionId, createdAt: p.createdAt });
  }
  return JSON.stringify(out);
}

export function parsePendingMeta(raw: string): PendingRequestMeta[] {
  const result: PendingRequestMeta[] = [];
  try {
    const parsed: PendingRequestMeta[] = JSON.parse(raw) as PendingRequestMeta[];
    if (!Array.isArray(parsed)) { return result; }
    for (let i = 0; i < parsed.length; i++) {
      const p: PendingRequestMeta = parsed[i];
      if (p !== null && p !== undefined && typeof p.requestId === 'string' && typeof p.sessionId === 'string'
        && typeof p.createdAt === 'number' && p.requestId.length > 0 && p.sessionId.length > 0) {
        result.push({ requestId: p.requestId, sessionId: p.sessionId, createdAt: p.createdAt });
      }
    }
  } catch (e) {
    return result;
  }
  return result;
}

export function serializeSeqCursors(list: SeqCursor[]): string {
  const out: SeqCursor[] = [];
  for (let i = 0; i < list.length; i++) {
    out.push({ sessionId: list[i].sessionId, lastSeq: list[i].lastSeq });
  }
  return JSON.stringify(out);
}

export function parseSeqCursors(raw: string): SeqCursor[] {
  const result: SeqCursor[] = [];
  try {
    const parsed: SeqCursor[] = JSON.parse(raw) as SeqCursor[];
    if (!Array.isArray(parsed)) { return result; }
    for (let i = 0; i < parsed.length; i++) {
      const c: SeqCursor = parsed[i];
      if (c !== null && c !== undefined && typeof c.sessionId === 'string' && c.sessionId.length > 0
        && typeof c.lastSeq === 'number' && Number.isSafeInteger(c.lastSeq) && c.lastSeq >= 0) {
        result.push({ sessionId: c.sessionId, lastSeq: c.lastSeq });
      }
    }
  } catch (e) {
    return result;
  }
  return result;
}

/** 合并持久化的待确认元数据 + seq 游标（只存元数据，不存正文）。 */
export function serializePendingState(requests: PendingRequestMeta[], cursors: SeqCursor[]): string {
  const state: PendingState = {
    v: 1,
    requests: parsePendingMeta(serializePendingMeta(requests)),
    cursors: parseSeqCursors(serializeSeqCursors(cursors))
  };
  return JSON.stringify(state);
}

export function parsePendingState(raw: string): PendingState {
  const empty: PendingState = { v: 1, requests: [], cursors: [] };
  if (raw.length === 0) { return empty; }
  try {
    const parsed: PendingState = JSON.parse(raw) as PendingState;
    if (parsed === null || parsed === undefined || typeof parsed !== 'object') { return empty; }
    return {
      v: 1,
      requests: parsePendingMeta(JSON.stringify(parsed.requests !== undefined ? parsed.requests : [])),
      cursors: parseSeqCursors(JSON.stringify(parsed.cursors !== undefined ? parsed.cursors : []))
    };
  } catch (e) {
    return empty;
  }
}

export function setSeqCursor(cursors: SeqCursor[], sessionId: string, lastSeq: number): SeqCursor[] {
  const out: SeqCursor[] = [];
  let found: boolean = false;
  for (let i = 0; i < cursors.length; i++) {
    if (cursors[i].sessionId === sessionId) {
      out.push({ sessionId: sessionId, lastSeq: lastSeq });
      found = true;
    } else {
      out.push(cursors[i]);
    }
  }
  if (!found) { out.push({ sessionId: sessionId, lastSeq: lastSeq }); }
  return out;
}

/** 合并历史：按 seq 覆盖；已被会话历史确认的乐观消息（requestId 命中）移除以避免重复显示。 */
export function mergeHistory(messages: ChatMessage[], incoming: ProjectedItem[]): ChatMessage[] {
  const bySeq: Map<number, ChatMessage> = new Map();
  const confirmedReqIds: string[] = [];
  // 缺陷②修复：收集页内全部 assistant seq，供 fromProjectedMessage 按“其后有无 assistant”推导 user replied。
  const assistantSeqs: number[] = [];
  // 2026-12-24 图片显示修复：投影覆盖前快照旧消息（按 seq）与乐观消息（按 requestId），
  // 用于保留本地已有图片 data（user 投影无 images 时避免刚发/已拉取的图片闪没）。
  const prevBySeq: Map<number, ChatMessage> = new Map();
  const optimisticByReq: Map<string, ChatMessage> = new Map();
  for (let i = 0; i < messages.length; i++) {
    const m: ChatMessage = messages[i];
    if (!m.optimistic && m.seq > 0) {
      bySeq.set(m.seq, m);
      prevBySeq.set(m.seq, m);
      if (m.role === 'user' && m.requestId.length > 0) { confirmedReqIds.push(m.requestId); }
      if (m.role === 'assistant') { assistantSeqs.push(m.seq); }
    } else if (m.optimistic && m.requestId.length > 0) {
      optimisticByReq.set(m.requestId, m);
    }
  }
  const incomingMessages: ProjectedMessage[] = [];
  for (let j = 0; j < incoming.length; j++) {
    const item: ProjectedItem = incoming[j];
    if (item.type === 'message') {
      const pm: ProjectedMessage = item as ProjectedMessage;
      incomingMessages.push(pm);
      if (pm.role === 'assistant') { assistantSeqs.push(pm.seq); }
    }
  }
  for (let j = 0; j < incomingMessages.length; j++) {
    const pm: ProjectedMessage = incomingMessages[j];
    let assistantAfter: boolean = false;
    if (pm.role === 'user') {
      for (let a = 0; a < assistantSeqs.length; a++) {
        if (assistantSeqs[a] > pm.seq) { assistantAfter = true; break; }
      }
    }
    const created: ChatMessage = fromProjectedMessage(pm, assistantAfter);
    // 先按同 seq 旧消息、再按同 requestId 乐观消息保留本地图片 data（attachmentRef 对齐/整组保留）。
    preserveProjectedLocalImages(created, prevBySeq.get(pm.seq));
    if (pm.role === 'user' && pm.requestId !== undefined && pm.requestId.length > 0) {
      preserveProjectedLocalImages(created, optimisticByReq.get(pm.requestId));
    }
    bySeq.set(pm.seq, created);
    if (pm.role === 'user' && pm.requestId !== undefined && pm.requestId.length > 0) {
      confirmedReqIds.push(pm.requestId);
    }
  }
  const list: ChatMessage[] = [];
  bySeq.forEach((value: ChatMessage) => { list.push(value); });
  list.sort((a: ChatMessage, b: ChatMessage) => a.seq - b.seq);
  for (let k = 0; k < messages.length; k++) {
    const m: ChatMessage = messages[k];
    if (!m.optimistic) { continue; }
    if (m.requestId.length > 0 && confirmedReqIds.indexOf(m.requestId) >= 0) { continue; }
    // 乐观消息已失败且不再重试时也保留给用户看（状态徽标与重试按钮）
    list.push(m);
  }
  return list;
}

/** 待确认请求是否已被历史消息确认（user 投影 requestId 命中）。 */
export function historyConfirmsRequest(items: ProjectedItem[], requestId: string): boolean {
  for (let i = 0; i < items.length; i++) {
    const item: ProjectedItem = items[i];
    if (item.type !== 'message') { continue; }
    const pm: ProjectedMessage = item as ProjectedMessage;
    if (pm.role === 'user' && pm.requestId !== undefined && pm.requestId === requestId) { return true; }
  }
  return false;
}

/** 历史里该请求之后是否已有助手回复（用于恢复状态；不解析正文语义）。 */
export function historyHasAssistantAfter(items: ProjectedItem[], requestSeq: number): boolean {
  for (let i = 0; i < items.length; i++) {
    const item: ProjectedItem = items[i];
    if (item.type !== 'message') { continue; }
    const pm: ProjectedMessage = item as ProjectedMessage;
    if (pm.role === 'assistant' && pm.seq > requestSeq) { return true; }
  }
  return false;
}

/** 状态是否允许按同一 requestId 重试（replied 不重发；input_required 交回 PC，不自动重试）。 */
export function canRetryState(state: string): boolean {
  return state === MessageState.TIMEOUT || state === MessageState.FAILED;
}

/**
 * P0-超时误标（0.2.4）：[HOLD:<ms>] 测试桩标记识别（mock-llm HOLD 注入）。
 * 含该标记的消息保留"短超时即终态 TIMEOUT"语义（测试桩不变）；普通消息不适用。
 */
export function isHoldMarkerText(text: string): boolean {
  return /\[HOLD:\d+\]/.test(text);
}

/** 普通消息回复等待总预算（P0：不设 120s 硬超时；超过该预算才判真超时）。 */
export const CHAT_REPLY_MAX_WAIT_MS: number = 600000;

/**
 * status=timeout 时是否判真超时终态：HOLD 桩消息立即终态（桩语义保留）；
 * 普通消息仅在超过总预算后终态（之前保持"进行中"，继续等待迟到回复）。
 */
export function timeoutShouldFinalize(text: string, waitedMs: number): boolean {
  if (isHoldMarkerText(text)) { return true; }
  return waitedMs >= CHAT_REPLY_MAX_WAIT_MS;
}

/**
 * 迟到响应对账（requestId 口径）：merged 中 seq>userSeq 的最近 assistant 是否为该 user 的回复。
 * 守卫：userSeq 与 assistantSeq 之间不得插入另一条非乐观 user 消息（防把下一轮回复误标给上一轮）。
 * 同时查 merged（已落库）与 items（本批新到）；assistant seq 相同取先满足者。
 */
export function assistantRepliesUser(merged: ChatMessage[], items: ProjectedItem[], userSeq: number): boolean {
  let best: number = 0;
  for (let q = 0; q < merged.length; q++) {
    const m: ChatMessage = merged[q];
    if (m.role !== 'assistant' || m.optimistic || m.seq <= userSeq) { continue; }
    if (best === 0 || m.seq < best) { best = m.seq; }
  }
  for (let i = 0; i < items.length; i++) {
    const it: ProjectedItem = items[i];
    if (it.type !== 'message') { continue; }
    const pm: ProjectedMessage = it as ProjectedMessage;
    if (pm.role !== 'assistant' || pm.seq <= userSeq) { continue; }
    if (best === 0 || pm.seq < best) { best = pm.seq; }
  }
  if (best === 0) { return false; }
  for (let k = 0; k < merged.length; k++) {
    const u: ChatMessage = merged[k];
    if (u.role !== 'user' || u.seq <= userSeq || u.seq >= best) { continue; }
    return false;
  }
  return true;
}

/**
 * 缺陷②修复 + P0-超时误标（0.2.4）：对页内全部非乐观 user 消息按“其后有无 assistant”推进 replied。
 * 升级集合：SUBMITTED/PROCESSING/TIMEOUT（TIMEOUT=迟到但送达——超时判定后到达的回复落库渲染并清 pending 横幅）；
 * FAILED（真失败：对端拒绝/断链）与 INPUT_REQUIRED/CANCELLED 保留原语义（FAILED 保留重试入口）。
 * 返回是否有变更。不依赖 pendingMetas 命中（PC/栈侧注入等非本机发起的 user 消息也能推进）。
 */
export function applyRepliedDerivation(merged: ChatMessage[]): boolean {
  let changed: boolean = false;
  for (let k = 0; k < merged.length; k++) {
    const m: ChatMessage = merged[k];
    if (m.role !== 'user' || m.optimistic || m.seq <= 0) { continue; }
    const upgradable: boolean = m.state === MessageState.SUBMITTED
      || m.state === MessageState.PROCESSING
      || m.state === MessageState.TIMEOUT;
    if (!upgradable) { continue; }
    if (!assistantRepliesUser(merged, [], m.seq)) { continue; }
    m.state = MessageState.REPLIED;
    changed = true;
  }
  return changed;
}
