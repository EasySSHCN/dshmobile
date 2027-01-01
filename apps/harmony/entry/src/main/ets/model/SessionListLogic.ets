/**
 * SessionListLogic：session.list 限流退避 / 旧列表保留 / 空态 / 请求序号保护的纯逻辑
 * （主机测试可直接复算，不依赖 ArkUI/Kit）。
 *
 * 依据（只读，2026-12-19 核对）：
 *  - 协议 README §res：error 可选 retryAfterMs（1..24h），rate_limited 用它提示最小等待时间；
 *  - 网关 dsh-plugins/dsh-mobile-gateway/src/dispatcher.ts：DeviceRateLimiter 拒绝时抛
 *    GatewayError('rate_limited', ..., { retryable: true, retryAfterMs: decision.retryAfterMs })，
 *    默认 60 req/min、burst 10（≈每 1s 补 1 个令牌），所以正常 retryAfterMs 约 1s；
 *  - relay 层限流（error 帧）不带 retryAfterMs：此时用固定退避 1s→2s→4s。
 */
import { SessionView } from './Session';
// 2026-12-24 会话拖拽排序 + 左滑置顶：普通组拖拽完整基准（对齐 Android normalOrderFullForDrag）。
import { SessionOrderState, effectiveGroupIds } from './SessionOrderLogic';
// 0.2.4 hotfix ⑨（UI 英文中文化）：workspace 目录名→显示名映射（分组标题不再直出默认工作区目录名）。
import { displayWorkspaceName } from './WorkspaceNames';
// 0.3.0 四语言全界面：统一文案入口（函数末可选 lang 参数，缺省 zh-Hans 保持既有调用/单测行为）。
import { activeUiTexts, uiFormat, uiTexts } from './UiTexts';
import { connStatusText, sessionListE2eWarningText } from './KeepaliveLogic';
// r6 顶部下拉更新：phase 常量与详情页底部上拉刷新同源（MessageListLogic），同族口径零复制。
import { PULL_IDLE, PULL_PULLING, PULL_READY, PULL_REFRESHING, PULL_FAILED } from './MessageListLogic';

export const SESSION_LIST_BACKOFF_MS: number[] = [1000, 2000, 4000];
export const SESSION_LIST_MAX_RETRIES: number = 3;
export const SESSION_LIST_RETRY_MAX_DELAY_MS: number = 8000;
/** 窗8：session.list 客户端超时（20s，已大于 gateway 观测 6.9s）后自动重试 1 次，保留旧列表。 */
export const SESSION_LIST_TIMEOUT_RETRY_MAX: number = 1;
export const SESSION_LIST_TIMEOUT_RETRY_DELAY_MS: number = 600;

export function isSessionListRateLimited(code: string): boolean {
  return code === 'rate_limited';
}

/**
 * 2026-12-25 需求方UI：会话列表状态行只保留连接状态/传输标签，绝不拼接“上次在线”。
 * 调用 connStatusText 时 lastOnlineAtMs 固定为 0，保证基文案不含上次在线；
 * 会话列表/顶栏完全不展示 lastOnline（设置页保活卡自行展示）。
 */
export function sessionListConnLineText(connStatus: string, connection: string, lang: string): string {
  const base: string = connStatusText(connStatus, connection, 0, 0, lang);
  // 0.3.3 P0：E2E 就绪从列表正常态移除；仅 authenticated 但绿色未成立时追加明确警告（连接中/重连中不重复）。
  const warn: string = sessionListE2eWarningText(connStatus, connection, lang);
  return warn.length > 0 ? base + ' · ' + warn : base;
}

/** retriesDone = 已经做过的重试次数；最多重试 SESSION_LIST_MAX_RETRIES 次（总尝试 1+3 次）。 */
export function shouldRetrySessionListRateLimit(retriesDone: number): boolean {
  return retriesDone >= 0 && retriesDone < SESSION_LIST_MAX_RETRIES;
}

/**
 * 下一次重试延迟：服务端给出合法 retryAfterMs 时以它为准（上限 8s，避免极端值把 UI 挂起）；
 * 否则用固定序列 1s→2s→4s（attempt 越界钳到最后一档）。
 */
export function sessionListRetryDelayMs(retriesDone: number, retryAfterMs: number): number {
  let idx: number = retriesDone < 0 ? 0 : retriesDone;
  if (idx >= SESSION_LIST_BACKOFF_MS.length) { idx = SESSION_LIST_BACKOFF_MS.length - 1; }
  const fallback: number = SESSION_LIST_BACKOFF_MS[idx];
  if (typeof retryAfterMs === 'number' && Number.isFinite(retryAfterMs) && retryAfterMs > 0) {
    const rounded: number = Math.round(retryAfterMs);
    if (rounded < 1) { return 1; }
    return rounded > SESSION_LIST_RETRY_MAX_DELAY_MS ? SESSION_LIST_RETRY_MAX_DELAY_MS : rounded;
  }
  return fallback;
}

/** 窗8：客户端超时（timeout）判定与一次性自动重试（与 rate_limited 退避互不影响）。 */
export function isSessionListTimeout(code: string): boolean {
  return code === 'timeout';
}

export function shouldRetrySessionListTimeout(timeoutRetriesDone: number): boolean {
  return timeoutRetriesDone >= 0 && timeoutRetriesDone < SESSION_LIST_TIMEOUT_RETRY_MAX;
}

/** 超时自动重试期间的非粘滞提示（成功后清空）。 */
export function sessionListTimeoutRetryingText(): string {
  return activeUiTexts().listTimeoutRetrying;
}

/** 超时自动重试耗尽后的可操作提示（保留旧列表）。 */
export function sessionListTimeoutText(): string {
  return activeUiTexts().listTimeoutRetryHint;
}

/** 非粘滞的重试提示（成功后清空）。 */
export function sessionListRetryingText(): string {
  return activeUiTexts().listRateLimitedRetrying;
}

/** 自动重试耗尽后的可操作提示（保留旧列表，不显示“暂无会话”）。 */
export function sessionListRateLimitedText(): string {
  return activeUiTexts().listRateLimitedRetryHint;
}

/** 成功后的 sessionsError（清除重试/错误提示）。 */
export function sessionListErrorAfterSuccess(): string {
  return '';
}

/**
 * 0.4.4：列表「最后活动」显示时间 = 该会话最新消息时间（网关
 * lastMessageAt opt-in 下发，口径与详情页最新消息 event.time 一致）；
 * 缺失/非正数回退 updatedAt（旧网关/空白会话/扫描未命中）。
 */
export function sessionListDisplayTime(s: SessionView): number {
  return s.lastMessageAt !== undefined && s.lastMessageAt > 0 ? s.lastMessageAt : s.updatedAt;
}

/** 空态“暂无会话”仅在：无列表、未加载、且没有错误/重试提示时显示（失败时不显示假空态）。 */
export function shouldShowSessionEmptyState(hasSessions: boolean, loading: boolean, errorText: string): boolean {
  return !hasSessions && !loading && errorText.length === 0;
}

/** 首次加载失败且本地无旧列表时，显示“加载失败，请刷新重试”提示。 */
export function shouldShowSessionLoadFailedHint(hasSessions: boolean, loading: boolean, errorText: string): boolean {
  return !hasSessions && !loading && errorText.length > 0;
}

/** 请求序号保护：旧响应的序号与当前序号不一致即丢弃（避免覆盖新列表）。 */
export function isStaleSessionListResponse(requestSeq: number, currentSeq: number): boolean {
  return requestSeq !== currentSeq;
}

/** 成功后列表合并：reset=true 替换；reset=false 追加到旧列表之后。 */
export function sessionsOnListSuccess(existing: SessionView[], incoming: SessionView[], reset: boolean): SessionView[] {
  const out: SessionView[] = [];
  if (!reset) {
    for (let i = 0; i < existing.length; i++) { out.push(existing[i]); }
  }
  for (let j = 0; j < incoming.length; j++) { out.push(incoming[j]); }
  return out;
}

/** 失败（含限流重试耗尽）时保留旧列表：返回旧列表副本，绝不置空。 */
export function sessionsAfterListFailure(existing: SessionView[]): SessionView[] {
  const out: SessionView[] = [];
  for (let i = 0; i < existing.length; i++) { out.push(existing[i]); }
  return out;
}

// ---------------------------------------------------------------------------
// 下一版 D/E/F：归档显示模式、标题搜索 query、空态、旧网关降级与不可读兜底
// ---------------------------------------------------------------------------

/** 搜索输入防抖（毫秒）。输入停顿后只发一次 session.list。 */
export const SESSION_SEARCH_DEBOUNCE_MS: number = 250;
/**
 * 顶行「设置」「刷新」动作按钮统一宽度（vp，0.3.0 vc11 需求方2026-12-23）：
 * 以现有「设置」按钮宽度规格（13fp 单行 + 紧凑 padding）为准；刷新同宽，释放宽度归搜索框（layoutWeight）。
 */
export const SESSION_TOP_ACTION_WIDTH_VP: number = 64;
/** 搜索框内右侧清除「×」图标可点区域（vp，≥48 触控目标）。 */
export const SESSION_SEARCH_CLEAR_TARGET_VP: number = 48;
/** 与 protocol LIMITS.MAX_QUERY_BYTES / gateway 校验一致。 */
export const SESSION_QUERY_MAX_BYTES: number = 128;

/** 归档列表提示文案（D-归档项只读；不出现“会话忙碌或请求冲突”）。 */
export const ARCHIVED_SESSION_READONLY_TEXT: string = uiTexts('zh-Hans').archivedReadonly;
/** 历史读取遇 conflict（旧网关仍返回子代理会话等）时的兜底提示。 */
export const SESSION_UNREADABLE_TEXT: string = uiTexts('zh-Hans').sessionUnreadable;

/** 由“显示未归档/显示已归档”两个开关推导网关 archived 模式（与网关/协议命名一致）。 */
export function archiveModeFor(showActive: boolean, showArchived: boolean): string {
  if (showActive && showArchived) { return 'all'; }
  if (showActive) { return 'active'; }
  if (showArchived) { return 'archived'; }
  return 'none';
}

/** 两个开关全关时 APP 不请求 session.list，显示专用空态（避免误报“暂无会话”）。 */
export function shouldRequestSessionList(mode: string): boolean {
  return mode !== 'none';
}

// ---------------------------------------------------------------------------
// 0.2.4 hotfix r3（P0 会话运行态同步断链）：会话列表自动刷新（拉取式状态同步补齐）
// 根因：手机端 running/updatedAt 唯一数据源是 session.list（纯拉取），而拉取触发只有
// 连接 ready 边沿 + 手动刷新按钮 —— 列表页存活期间零轮询 ⇒ PC 已运行/已空闲，
// 手机端状态与“最后活动”时间戳全部停在打开那一刻（需求方 双端截图 21 分钟不更新实证）。
// 修复口径（与“状态到了 UI 不更新”家族一致）：数据层定时拉取 + 存活页 emit 实时重渲；
// 页面不可见即停（不空转、不耗电）。
// ---------------------------------------------------------------------------

/** 列表页存活的自动刷新间隔（毫秒）。 */
export const SESSION_LIST_AUTO_REFRESH_MS: number = 10000;

/**
 * 自动刷新 tick 判定（纯函数，供 AppStore tick 与主机单测复算）：
 * 仅当列表页存活 + 连接就绪 + 无在途列表请求 + 该归档模式允许请求时才拉取。
 */
export function shouldAutoRefreshSessionListTick(alive: boolean, ready: boolean, loading: boolean, mode: string): boolean {
  return alive && ready && !loading && shouldRequestSessionList(mode);
}

// ---------------------------------------------------------------------------
// 顶部下拉更新手势（项目组 2026-12-22 补充派单，需求方需求，r6 批次；lan-guard-fix 实现）：
// 与详情页底部上拉刷新（MessageListLogic.BottomPullRefreshMachine，需求④）同族口径，
// 方向相反（列表页顶部向下拉）；阈值/上限与详情页常量同值（56/96 vp）。
// 冲突排除：armed 必须列表处于顶部（scroller offsetY<=0）——非顶部时手势纯为普通
// 滚动不累计；“加载更多”按钮位于列表底部（方向向下、onReachEnd 族），与本手势零重叠。
// ---------------------------------------------------------------------------
export const SESSION_LIST_PULL_TRIGGER_VP: number = 56;
export const SESSION_LIST_PULL_MAX_VP: number = 96;
export const SESSION_LIST_PULL_UPDATE_TEXT: string = uiTexts('zh-Hans').pullUpdate;
export const SESSION_LIST_PULL_RELEASE_TEXT: string = uiTexts('zh-Hans').pullRelease;
export const SESSION_LIST_PULL_REFRESHING_TEXT: string = uiTexts('zh-Hans').pullRefreshing;
export const SESSION_LIST_PULL_FAILED_TEXT: string = uiTexts('zh-Hans').pullFailed;
/** 下拉更新提示文案（idle 返回空串=不显示）。 */
export function sessionListPullHintText(phase: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (phase === PULL_PULLING) { return t.pullUpdate; }
  if (phase === PULL_READY) { return t.pullRelease; }
  if (phase === PULL_REFRESHING) { return t.pullRefreshing; }
  if (phase === PULL_FAILED) { return t.pullFailed; }
  return '';
}

/**
 * 顶部下拉刷新手势状态机（BottomPullRefreshMachine 的反向同构，纯逻辑主机可复算）：
 * - 按下时必须列表处于顶部（atTop）才 armed；非顶部不产生刷新手势（冲突排除）；
 * - 向下拉动累计距离，超过 SESSION_LIST_PULL_TRIGGER_VP 进入 ready（“松开更新”）；
 *   增量判定：delta<=0（向上回推）即撤销归零（顶部+向上=普通滚动）；
 * - 松手 ready → refreshing 返回 'refresh'（页面发起 refreshSessions）；未过阈值 → 'none'；
 * - refreshing 防重入；finish(success) → idle 或 failed（failed 由下次按下重置，
 *   与详情页 BottomPullRefreshMachine 同族口径一致）。
 */
export class TopPullRefreshMachine {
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

  onTouchDown(y: number, atTop: boolean): void {
    if (this.phaseValue === PULL_REFRESHING) { return; }
    this.armed = atTop;
    this.startY = y;
    this.lastY = y;
    this.distanceValue = 0;
    this.phaseValue = PULL_IDLE;
  }

  onTouchMove(y: number): void {
    if (!this.armed || this.phaseValue === PULL_REFRESHING) { return; }
    // 增量判定（方向与详情页相反）：delta>0 为向下加深（累计）；delta<=0 为向上回推＝撤销归零。
    const delta: number = y - this.lastY;
    this.lastY = y;
    if (delta <= 0) {
      this.distanceValue = 0;
      this.phaseValue = PULL_IDLE;
      return;
    }
    const grown: number = this.distanceValue + delta;
    this.distanceValue = grown > SESSION_LIST_PULL_MAX_VP ? SESSION_LIST_PULL_MAX_VP : grown;
    this.phaseValue = this.distanceValue >= SESSION_LIST_PULL_TRIGGER_VP ? PULL_READY : PULL_PULLING;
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

  /** 刷新结束（页面在 loading 结束时调用）：success → idle；失败 → failed（提示保留到下次按下）。 */
  finish(success: boolean): void {
    if (this.phaseValue !== PULL_REFRESHING) { return; }
    this.phaseValue = success ? PULL_IDLE : PULL_FAILED;
    this.distanceValue = 0;
    this.armed = false;
  }

  onTouchCancel(): void {
    if (this.phaseValue === PULL_REFRESHING) { return; }
    this.armed = false;
    this.distanceValue = 0;
    this.phaseValue = PULL_IDLE;
  }
}

// ---------------------------------------------------------------------------
// 0.2.5 applyitems-fix（P0 列表页消息条目拉取断链）：session.list 只刷新会话元数据，
// 消息条目此前只有"手机端发起的 await/onItems（SessionService.awaitReply→onItems）/详情页刷新"路径
// 才会进 applyItems ⇒ PC 侧驱动的会话（手机从未发过消息）在列表页永远拉不到新消息
// （r2D 判定：items_applied=0 / sound_trigger=0 / 未读恒 0 / running 停摆同现象面）。
// 修复口径：session.list 成功后按 updatedAt 差量挑选会话，逐个 session.history（只读最新 50 条）
// 重拉并走既有 applyItems→afterItemsApplied 链（未读/提示音/已读推进零新事件类型，直连代码零触碰）。
// ---------------------------------------------------------------------------
export interface ItemSyncSeen { sessionId: string; updatedAt: number; }
export interface ItemSyncSelection { sids: string[]; nextSeen: ItemSyncSeen[]; }

/** 每轮 tick 最多入队的历史重拉会话数（超出丢弃最旧；history 重拉幂等，下一轮差量会再挑）。 */
export const ITEM_SYNC_QUEUE_MAX: number = 6;

/**
 * 按 updatedAt 差量挑选需要重拉消息条目的会话（纯函数，主机可复算）：
 *  - 不在 seen（首次看到）或 updatedAt 比上次快照大 ⇒ 需要重拉；
 *  - 已归档会话只读、不会到达新消息，跳过；
 *  - skipSessionId（当前打开的详情会话）由详情页自身刷新链（refreshLatestMessages）覆盖，避免双拉；
 *  - nextSeen 用本次列表快照整体替换（内存有界：只保留列表页会话数）。
 */
export function selectSessionsForItemSync(seen: ItemSyncSeen[], incoming: SessionView[],
  cap: number, skipSessionId: string): ItemSyncSelection {
  const seenMap = new Map<string, number>();
  for (let i = 0; i < seen.length; i++) { seenMap.set(seen[i].sessionId, seen[i].updatedAt); }
  const sids: string[] = [];
  for (let i = 0; i < incoming.length; i++) {
    const s: SessionView = incoming[i];
    if (s.archived) { continue; }
    if (s.sessionId === skipSessionId) { continue; }
    const prev = seenMap.get(s.sessionId);
    if (prev === undefined || s.updatedAt > prev) { sids.push(s.sessionId); }
  }
  if (cap >= 0 && sids.length > cap) { sids.length = cap; }
  const nextSeen: ItemSyncSeen[] = [];
  for (let i = 0; i < incoming.length; i++) {
    nextSeen.push({ sessionId: incoming[i].sessionId, updatedAt: incoming[i].updatedAt });
  }
  return { sids: sids, nextSeen: nextSeen };
}

/** 两个开关全关时的专用空态。 */
export function sessionFiltersHiddenText(lang: string = 'zh-Hans'): string {
  return uiTexts(lang).filtersHidden;
}

export function shouldShowSessionFiltersHiddenState(mode: string, loading: boolean): boolean {
  return mode === 'none' && !loading;
}

/**
 * 按 UTF-8 字节截断且不拆代理对（emoji 等 4 字节码点），跳过孤立代理项，避免编码非法。
 * 供 query / 隐藏会话标题等复用；调用方决定是否先 trim。
 */
export function clampUtf8Bytes(raw: string, maxBytes: number): string {
  let out: string = '';
  let bytes: number = 0;
  let i: number = 0;
  while (i < raw.length) {
    const code: number = raw.charCodeAt(i);
    let step: number = 1;
    let b: number = 1;
    if (code >= 0xD800 && code <= 0xDBFF) {
      if (i + 1 < raw.length) {
        const next: number = raw.charCodeAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) { step = 2; b = 4; } else { i += 1; continue; }
      } else {
        i += 1;
        continue;
      }
    } else if (code >= 0xDC00 && code <= 0xDFFF) {
      i += 1;
      continue;
    } else if (code >= 0x800) { b = 3; } else if (code >= 0x80) { b = 2; }
    if (bytes + b > maxBytes) { break; }
    out += raw.substring(i, i + step);
    bytes += b;
    i += step;
  }
  return out;
}

/**
 * 把 query 限制在协议上限内：按 UTF-8 字节截断且不拆代理对（emoji 等 4 字节码点），
 * 跳过孤立代理项，避免编码非法；调用方先 trim。
 */
export function clampSessionQuery(raw: string): string {
  return clampUtf8Bytes(raw, SESSION_QUERY_MAX_BYTES);
}

/** 发送给网关的 query：trim 后按 128 UTF-8 字节截断；空串表示无标题过滤。 */
export function sessionListQueryText(raw: string): string {
  return clampSessionQuery(raw.trim());
}

// ---------------------------------------------------------------------------
// 0.3.0 vc11（需求方 2026-12-23 18:16）：会话列表搜索「回车提交」
// 输入法键盘回车/搜索键 → onSubmit → 立即应用 query 并重查（跳过 250ms 防抖，不等 10s 自动刷新）。
// 归一/截断/多关键词 AND 语义与防抖路径同一口径（仍走 sessionListQueryText）。
// ---------------------------------------------------------------------------

export interface SessionSearchSubmitResult {
  /** trim + 128 UTF-8 字节截断后的最终 query。 */
  query: string;
  /** 相对已应用 query 是否发生变化（false 时仍立即重查=等价手动刷新）。 */
  changed: boolean;
}

/** 回车/搜索键提交：立即解析出最终 query 与是否变化（纯逻辑，主机单测）。 */
export function resolveSessionSearchSubmit(currentQuery: string, raw: string): SessionSearchSubmitResult {
  const query: string = sessionListQueryText(raw);
  return { query: query, changed: query !== currentQuery };
}

// ---------------------------------------------------------------------------
// 0.3.0 r20 / vc10（需求方 2026-12-23）：会话标题多关键词 AND 搜索
// 范围仅标题；空白（半角/全角空格、制表、换行）分隔多关键词，标题需同时包含全部关键词；
// 归一与网关同口径：NFKC（全半角归一）+ 小写；不做分词/模糊匹配；单关键词与原有子串行为一致。
// ---------------------------------------------------------------------------

/** 全半角兜底折叠（仅当运行时不提供 String.normalize 时使用：全角 ASCII→半角、全角空格→空格）。 */
function foldSearchFullWidth(text: string): string {
  let out: string = '';
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code === 0x3000) { out += ' '; }
    else if (code >= 0xFF01 && code <= 0xFF5E) { out += String.fromCharCode(code - 0xFEE0); }
    else { out += text.charAt(i); }
  }
  return out;
}

/** 搜索归一：NFKC + 小写（与网关 normalizeForSearch 同口径）。 */
export function normalizeSessionSearchText(text: string): string {
  let normalized: string = text;
  try {
    if (typeof text.normalize === 'function') { normalized = text.normalize('NFKC'); }
    else { normalized = foldSearchFullWidth(text); }
  } catch (e) {
    normalized = foldSearchFullWidth(text);
  }
  return normalized.toLowerCase();
}

/** 多关键词拆分：归一后按空白分隔，忽略空片段；空串/纯空白返回空数组（=不过滤）。 */
export function sessionQueryTerms(query: string): string[] {
  const normalized: string = normalizeSessionSearchText(query).trim();
  const terms: string[] = [];
  if (normalized.length === 0) { return terms; }
  const parts: string[] = normalized.split(/\s+/);
  for (let i = 0; i < parts.length; i++) {
    if (parts[i].length > 0) { terms.push(parts[i]); }
  }
  return terms;
}

function sessionTitleMatchesTerms(title: string, terms: string[]): boolean {
  if (terms.length === 0) { return true; }
  const normalizedTitle: string = normalizeSessionSearchText(title);
  for (let i = 0; i < terms.length; i++) {
    if (normalizedTitle.indexOf(terms[i]) < 0) { return false; }
  }
  return true;
}

/** 单个会话标题是否匹配多关键词（AND；空 query 恒真）。 */
export function sessionTitleMatchesQuery(title: string, query: string): boolean {
  return sessionTitleMatchesTerms(title, sessionQueryTerms(query));
}

/** 按标题多关键词 AND 过滤会话（保持原顺序；空 query 返回副本=不过滤）。 */
export function filterSessionsByQuery(sessions: SessionView[], query: string): SessionView[] {
  const terms: string[] = sessionQueryTerms(query);
  const out: SessionView[] = [];
  if (terms.length === 0) {
    for (let i = 0; i < sessions.length; i++) { out.push(sessions[i]); }
    return out;
  }
  for (let i = 0; i < sessions.length; i++) {
    if (sessionTitleMatchesTerms(sessions[i].title, terms)) { out.push(sessions[i]); }
  }
  return out;
}

/** 有已应用 query 且无结果/无错误/无加载时显示“没有匹配…的会话”（不是“暂无会话”）。 */
export function shouldShowNoMatchState(
  hasSessions: boolean,
  loading: boolean,
  errorText: string,
  query: string,
  archiveMode: string
): boolean {
  return archiveMode !== 'none' && !hasSessions && !loading && errorText.length === 0 && query.length > 0;
}

export function sessionNoMatchText(query: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  return t.noMatchPrefix + query + t.noMatchSuffix;
}

/**
 * 电脑端不提供归档能力（archiveSupported=false）时的提示；仅在已知能力且不支持时显示，不伪造归档态。
 */
export function sessionArchiveUnavailableText(known: boolean, supported: boolean, mode: string,
  lang: string = 'zh-Hans'): string {
  if (!known || supported) { return ''; }
  if (mode === 'archived') { return uiTexts(lang).archiveUnavailableArchived; }
  return uiTexts(lang).archiveUnavailableActive;
}

// --- 旧网关降级（新 APP 对旧网关：旧网关拒绝 archived/query 未知参数） ---------

/** 仅当发出扩展参数后收到 invalid_argument 且尚未降级时，才重试一次旧参数请求。 */
export function shouldFallbackToLegacySessionList(code: string, sentExtended: boolean, legacyMode: boolean): boolean {
  return code === 'invalid_argument' && sentExtended && !legacyMode;
}

export function sessionLegacySearchUnsupportedText(lang: string = 'zh-Hans'): string {
  return uiTexts(lang).legacySearchUnsupported;
}

/** 旧网关响应没有 archived 字段：只保留可确定的项（未归档/全部），不猜测归档态。 */
export function legacyFallbackSessions(items: SessionView[], mode: string, query: string): SessionView[] {
  const out: SessionView[] = [];
  if (mode === 'none' || mode === 'archived' || query.length > 0) { return out; }
  for (let i = 0; i < items.length; i++) {
    if (!items[i].archived) { out.push(items[i]); }
  }
  return out;
}

// --- 不可读会话兜底（旧网关仍可能返回子代理会话） ----------------------------

export function isUnreadableHistoryError(code: string): boolean {
  return code === 'conflict';
}

export function sessionsHidingUnreadable(list: SessionView[], unreadableIds: string[]): SessionView[] {
  const out: SessionView[] = [];
  for (let i = 0; i < list.length; i++) {
    if (unreadableIds.indexOf(list[i].sessionId) < 0) { out.push(list[i]); }
  }
  return out;
}

export function findSessionArchived(list: SessionView[], sessionId: string): boolean {
  for (let i = 0; i < list.length; i++) {
    if (list[i].sessionId === sessionId) { return list[i].archived; }
  }
  return false;
}

/** 列表项状态文案：去掉误导性的“离线”（agentAvailable=false 只是当前无绑定 Agent，不代表不可读）。 */
export function sessionStatusLabel(running: boolean, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  return running ? t.sessionStatusRunning : t.sessionStatusIdle;
}

// ---------------------------------------------------------------------------
// 0.2.1：左滑（本机隐藏 / PC 归档）、workspace 分组、会话范围、空态
// ---------------------------------------------------------------------------

export const PHONE_WORKSPACE_TITLE: string = uiTexts('zh-Hans').phoneWorkspace;
export const UNGROUPED_TITLE: string = uiTexts('zh-Hans').groupUngrouped;
/** 电脑端分组默认只显示最近活跃 3 条；手机端组默认展开。 */
export const PC_GROUP_PREVIEW_LIMIT: number = 3;
/** 本机隐藏集合上限（防止 Preferences 无限增长；最近隐藏的优先保留）。 */
export const HIDDEN_SESSIONS_MAX: number = 500;
export const HIDDEN_TITLE_MAX_BYTES: number = 256;
export const WORKSPACE_SCOPE_ALL: string = 'all';
export const WORKSPACE_SCOPE_PHONE: string = 'phone';
export const WORKSPACE_SCOPE_PC: string = 'pc';

/** 文案（与后续 Android 设计保持一致；host tests 断言）。 */
export const SESSION_HIDE_TOAST_TEXT: string = uiTexts('zh-Hans').hideToast;
export const SESSION_RESTORE_TOAST_TEXT: string = uiTexts('zh-Hans').restoreToast;
export const SESSION_RESTORE_ALL_TOAST_TEXT: string = uiTexts('zh-Hans').stRestoreAllDone;
export const SESSION_ARCHIVE_CONFIRM_TITLE: string = uiTexts('zh-Hans').archiveConfirmTitle;
export const SESSION_ARCHIVE_CONFIRM_TEXT: string = uiTexts('zh-Hans').archiveConfirmText;
export const SESSION_ARCHIVE_SUCCESS_TEXT: string = uiTexts('zh-Hans').archiveSuccess;
export const SESSION_ALREADY_ARCHIVED_TEXT: string = uiTexts('zh-Hans').alreadyArchived;
export const SESSION_ARCHIVE_BUSY_TEXT: string = uiTexts('zh-Hans').archiveBusy;
export const SESSION_ARCHIVE_LEGACY_TEXT: string = uiTexts('zh-Hans').archiveLegacy;
export const SESSION_ARCHIVE_FAILED_TEXT: string = uiTexts('zh-Hans').archiveFailed;
export const SESSION_ALL_HIDDEN_TEXT: string = uiTexts('zh-Hans').allHidden;
export const SESSION_SCOPE_EMPTY_TEXT: string = uiTexts('zh-Hans').scopeEmpty;
export const SESSION_LEGACY_SCOPE_TEXT: string = uiTexts('zh-Hans').legacyScopeUnsupported;

/** 本机隐藏会话元数据（仅 sessionId/标题/隐藏时间；不含正文）。 */
export interface HiddenSessionMeta {
  sessionId: string;
  title: string;
  hiddenAt: number;
}

/** 左滑动作决策：隐藏始终可用；归档仅对未归档且可见项可用。 */
export interface SwipeActionDecision {
  hide: boolean;
  archive: boolean;
}

/** 归档动作结果（UI 用它弹 toast；失败时 Store 不改本地列表）。 */
export interface ArchiveActionResult {
  ok: boolean;
  message: string;
}

/** workspace 归属解析结果（同标题不同 workspaceId 仍为不同组）。 */
export interface WorkspaceIdentity {
  key: string;
  workspaceId: string;
  title: string;
  isPhone: boolean;
}

/** 列表分组（items=组内全部可见项；visibleItems=折叠后的展示项）。 */
export interface SessionGroup {
  key: string;
  workspaceId: string;
  title: string;
  isPhone: boolean;
  items: SessionView[];
  visibleItems: SessionView[];
  totalCount: number;
  foldable: boolean;
  expanded: boolean;
}

/** 列表可见过滤选项（置顶/普通分区与分组共用同一类型体系，避免 ArkTS 结构子类型）。 */
export interface SessionSectionOptions {
  /** 本机隐藏的 sessionId 列表。 */
  hiddenIds: string[];
  /** all / phone / pc。 */
  scope: string;
  /** 已应用标题搜索 query（非空时命中组自动展开、隐藏折叠按钮）。 */
  query: string;
  /** 0.3.0 四语言全界面：分组标题显示语言（可选；缺省 zh-Hans 保持既有调用/单测行为）。 */
  lang?: string;
}

export interface SessionGroupOptions extends SessionSectionOptions {
  /** 用户手动展开的组 key。 */
  expandedKeys: string[];
}

interface GroupAccumulator {
  key: string;
  workspaceId: string;
  title: string;
  isPhone: boolean;
  items: SessionView[];
}

// --- 会话范围 -----------------------------------------------------------------

export function normalizeWorkspaceScope(scope: string): string {
  if (scope === WORKSPACE_SCOPE_PHONE || scope === WORKSPACE_SCOPE_PC || scope === WORKSPACE_SCOPE_ALL) {
    return scope;
  }
  return WORKSPACE_SCOPE_ALL;
}

export function workspaceScopeLabel(scope: string, lang: string = 'zh-Hans'): string {
  const s: string = normalizeWorkspaceScope(scope);
  const t = uiTexts(lang);
  if (s === WORKSPACE_SCOPE_PHONE) { return t.scopePhone; }
  if (s === WORKSPACE_SCOPE_PC) { return t.scopePc; }
  return t.scopeAll;
}

export function normalizeWorkspacePath(path: string): string {
  return path.trim().replace(/\\/g, '/').toLowerCase();
}

/** 手机端 workspace 判定：标题“手机端”或路径以 phone-sessions 结尾（兼容 / 与 \\）。 */
export function isPhoneWorkspace(title: string, path: string): boolean {
  if (title.trim() === PHONE_WORKSPACE_TITLE) { return true; }
  const norm: string = normalizeWorkspacePath(path);
  if (norm.length === 0) { return false; }
  return norm === 'dshmobile/phone-sessions' || norm.endsWith('/dshmobile/phone-sessions');
}

export function sessionsHaveWorkspaceMetadata(sessions: SessionView[]): boolean {
  for (let i = 0; i < sessions.length; i++) {
    const s: SessionView = sessions[i];
    if (s.workspaceId !== undefined && s.workspaceId.trim().length > 0) { return true; }
    if (s.workspaceTitle !== undefined && s.workspaceTitle.trim().length > 0) { return true; }
    if (s.workspacePath !== undefined && s.workspacePath.trim().length > 0) { return true; }
  }
  return false;
}

/** 解析单个会话的 workspace 分组标识：无归属归入“未分组”；同标题不同 workspaceId 不合并。 */
export function workspaceIdentityFor(s: SessionView, lang: string = 'zh-Hans'): WorkspaceIdentity {
  const wid: string = s.workspaceId !== undefined ? s.workspaceId.trim() : '';
  const wtitle: string = s.workspaceTitle !== undefined ? s.workspaceTitle.trim() : '';
  const wpath: string = s.workspacePath !== undefined ? s.workspacePath.trim() : '';
  const phone: boolean = isPhoneWorkspace(wtitle, wpath);
  const t = uiTexts(lang);
  // 0.2.4 hotfix ⑨：分组标题显示名走映射（默认工作区目录名→"默认工作区"；未知目录名保留原名）。
  // 分组 key/身份仍用原始 wtitle/wid（同标题不同 workspaceId 不合并的口径不变）。
  let title: string = t.groupUngrouped;
  if (wtitle.length > 0) { title = displayWorkspaceName(wtitle, lang); }
  else if (phone) { title = t.phoneWorkspace; }
  else if (wid.length > 0) { title = displayWorkspaceName(wid, lang); }
  let key: string = 'ungrouped';
  if (wid.length > 0) { key = 'id:' + wid; } else if (wtitle.length > 0) { key = 'title:' + wtitle; } else if (wpath.length > 0) { key = 'path:' + wpath; }
  return { key: key, workspaceId: wid, title: title, isPhone: phone };
}

/**
 * APP 侧范围兜底过滤：无任何 workspace 元数据（旧网关/registry 不可用）时安全显示全部（未分组），
 * 不按本地猜测隐藏；新网关已由服务端在分页前过滤，这里再次过滤避免越界分组。
 */
export function filterSessionsByScope(sessions: SessionView[], scope: string): SessionView[] {
  const out: SessionView[] = [];
  const s: string = normalizeWorkspaceScope(scope);
  const hasMeta: boolean = sessionsHaveWorkspaceMetadata(sessions);
  for (let i = 0; i < sessions.length; i++) {
    const item: SessionView = sessions[i];
    if (s === WORKSPACE_SCOPE_ALL || !hasMeta) { out.push(item); continue; }
    const phone: boolean = workspaceIdentityFor(item).isPhone;
    if (s === WORKSPACE_SCOPE_PHONE ? phone : !phone) { out.push(item); }
  }
  return out;
}

// --- 分组 / 折叠 / 展开 --------------------------------------------------------

function makeSessionGroup(acc: GroupAccumulator, expandedKeys: string[], hasQuery: boolean): SessionGroup {
  const total: number = acc.items.length;
  const foldable: boolean = !acc.isPhone && total > PC_GROUP_PREVIEW_LIMIT;
  const expanded: boolean = acc.isPhone || hasQuery || total <= PC_GROUP_PREVIEW_LIMIT
    || expandedKeys.indexOf(acc.key) >= 0;
  const limit: number = expanded ? total : PC_GROUP_PREVIEW_LIMIT;
  const visible: SessionView[] = [];
  for (let i = 0; i < limit && i < total; i++) { visible.push(acc.items[i]); }
  return {
    key: acc.key,
    workspaceId: acc.workspaceId,
    title: acc.title,
    isPhone: acc.isPhone,
    items: acc.items,
    visibleItems: visible,
    totalCount: total,
    foldable: foldable,
    expanded: expanded
  };
}

/**
 * 列表可见项过滤（与 buildSessionGroups 完全同源）：标题多关键词 AND → 本机隐藏 → 范围兜底。
 * 返回保持输入顺序的新数组；分区/拖拽辅助复用它，保证过滤口径只有一份。
 */
export function filteredSessionsForList(sessions: SessionView[], options: SessionSectionOptions): SessionView[] {
  // r20 多关键词 AND：标题过滤与分组同源（APP 侧兜底；新网关已在分页前按同口径过滤）。
  const matched: SessionView[] = filterSessionsByQuery(sessions, options.query);
  const notHidden: SessionView[] = filterHiddenSessions(matched, options.hiddenIds);
  const hasMeta: boolean = sessionsHaveWorkspaceMetadata(matched);
  const scope: string = normalizeWorkspaceScope(options.scope);
  const scoped: SessionView[] = [];
  for (let i = 0; i < notHidden.length; i++) {
    const item: SessionView = notHidden[i];
    if (scope === WORKSPACE_SCOPE_ALL || !hasMeta) { scoped.push(item); continue; }
    const phone: boolean = workspaceIdentityFor(item).isPhone;
    if (scope === WORKSPACE_SCOPE_PHONE ? phone : !phone) { scoped.push(item); }
  }
  return scoped;
}

/**
 * 分组顺序：手机端组置顶（按标题/路径识别），其它分组按列表首次出现顺序（网关按最近活跃排序）。
 * 空组不产生；手机端组始终展开；电脑端组默认只展示前 3 条；搜索态全部展开（命中组自动展开）。
 */
export function buildSessionGroups(sessions: SessionView[], options: SessionGroupOptions): SessionGroup[] {
  const lang: string = options.lang !== undefined ? options.lang : 'zh-Hans';
  const scoped: SessionView[] = filteredSessionsForList(sessions, options);
  const accs: GroupAccumulator[] = [];
  for (let i = 0; i < scoped.length; i++) {
    const item: SessionView = scoped[i];
    const ident: WorkspaceIdentity = workspaceIdentityFor(item, lang);
    let found: number = -1;
    for (let j = 0; j < accs.length; j++) {
      if (accs[j].key === ident.key) { found = j; break; }
    }
    if (found < 0) {
      accs.push({ key: ident.key, workspaceId: ident.workspaceId, title: ident.title, isPhone: ident.isPhone, items: [item] });
    } else {
      accs[found].items.push(item);
    }
  }
  const hasQuery: boolean = options.query.trim().length > 0;
  const groups: SessionGroup[] = [];
  for (let i = 0; i < accs.length; i++) {
    if (accs[i].isPhone) { groups.push(makeSessionGroup(accs[i], options.expandedKeys, hasQuery)); }
  }
  for (let i = 0; i < accs.length; i++) {
    if (!accs[i].isPhone) { groups.push(makeSessionGroup(accs[i], options.expandedKeys, hasQuery)); }
  }
  return groups;
}

// --- ForEach 内容键（ArkUI 对相同 key 复用旧子组件、不重跑 item builder） ------

/**
 * 单条会话卡片的内容键：覆盖卡片/已归档角标/左滑归档按钮所依赖的全部字段
 * （sessionId、标题、时间、显示时间（0.4.4：lastMessageAt/updatedAt）、
 * 运行态、可用态、归档态、workspace 归属）。
 */
export function sessionContentKey(s: SessionView, unreadSignature?: string, unreadEpoch?: number): string {
  const parts: string[] = [];
  parts.push(s.sessionId, s.title, String(s.updatedAt), s.running ? '1' : '0',
    s.agentAvailable ? '1' : '0', s.archived ? '1' : '0');
  parts.push(String(sessionListDisplayTime(s)));
  parts.push(s.workspaceId !== undefined ? s.workspaceId : '');
  parts.push(s.workspaceTitle !== undefined ? s.workspaceTitle : '');
  parts.push(s.workspacePath !== undefined ? s.workspacePath : '');
  // 2026-12-25 需求方：单卡 key 也纳入未读签名 + 列表视图 epoch（返回详情时强制重算红点/加粗，
  // 不依赖下一次 session.list）；旧调用不传时保持原 key 形状。
  if (unreadSignature !== undefined || unreadEpoch !== undefined) {
    parts.push('u=' + (unreadSignature !== undefined ? unreadSignature : ''));
    parts.push('e=' + String(unreadEpoch !== undefined ? unreadEpoch : 0));
  }
  return JSON.stringify(parts);
}

export interface SessionGroupRenderKeyOptions {
  /** 已应用标题搜索 query。 */
  query: string;
  /** 本机隐藏的 sessionId 列表。 */
  hiddenIds: string[];
  /** all / active / archived / none（影响“已归档”角标是否显示等）。 */
  archiveMode: string;
  /** 是否有归档请求在途（影响左滑“归档”按钮禁用态）。 */
  archiveBusy: boolean;
  /**
   * 0.2.4 unread-badge-impl：未读状态渲染版本号（AppStore.unreadSignature）。
   * 可选字段（旧调用方不传时键不变）；未读变化时组键变化 → 子卡片重建、徽章立即刷新。
   */
  unreadSignature?: string;
  /** 2026-12-25 需求方：列表视图未读刷新 epoch（onPageShow/bridge 递增），确保返回立即重建卡片。 */
  unreadEpoch?: number;
}

/**
 * 外层分组 ForEach 的内容键。除组头字段（title/isPhone/totalCount/foldable/expanded）外，
 * 还必须纳入组内每条会话的内容键（含折叠时不可见的项）以及 query/隐藏集合/归档显示模式/归档在途态；
 * 这样同一分组条数不变时，归档/取消归档、标题/时间/运行态变化或开关切换也会换 key 并重建子组件。
 * 数据内容相同则键稳定（多次构建结果一致），避免无意义抖动。
 */
export function sessionGroupRenderKey(g: SessionGroup, options: SessionGroupRenderKeyOptions): string {
  const parts: string[] = [];
  parts.push(g.key, g.workspaceId, g.title, g.isPhone ? '1' : '0',
    String(g.totalCount), g.foldable ? '1' : '0', g.expanded ? '1' : '0');
  parts.push('q=' + options.query, 'm=' + options.archiveMode,
    'busy=' + (options.archiveBusy ? '1' : '0'));
  const hidden: string[] = [];
  for (let i = 0; i < options.hiddenIds.length; i++) { hidden.push(options.hiddenIds[i]); }
  parts.push('h=' + JSON.stringify(hidden));
  const items: string[] = [];
  for (let j = 0; j < g.items.length; j++) { items.push(sessionContentKey(g.items[j])); }
  parts.push('i=' + JSON.stringify(items));
  const visible: string[] = [];
  for (let k = 0; k < g.visibleItems.length; k++) { visible.push(g.visibleItems[k].sessionId); }
  parts.push('v=' + JSON.stringify(visible));
  // 0.2.4 unread-badge-impl：未读版本号进组键（旧调用方不传=空串，键保持稳定）。
  parts.push('u=' + (options.unreadSignature !== undefined ? options.unreadSignature : ''));
  // 2026-12-25 需求方：列表返回即时刷新 epoch（旧调用方不传时不改变既有键）。
  if (options.unreadEpoch !== undefined) { parts.push('e=' + String(options.unreadEpoch)); }
  return JSON.stringify(parts);
}

/** 折叠按钮文案：电脑端组超过 3 条才有按钮；搜索态隐藏按钮（全部自动展开）。 */
export function groupToggleLabel(group: SessionGroup, query: string, lang: string = 'zh-Hans'): string {
  if (!group.foldable || query.trim().length > 0) { return ''; }
  const t = uiTexts(lang);
  return group.expanded ? t.groupCollapse : uiFormat(t.groupExpandAll, 'n', String(group.totalCount));
}

export function toggleExpandedGroupKey(keys: string[], key: string): string[] {
  const out: string[] = [];
  let removed: boolean = false;
  for (let i = 0; i < keys.length; i++) {
    if (keys[i] === key) { removed = true; } else { out.push(keys[i]); }
  }
  if (!removed) { out.push(key); }
  return out;
}

// --- 本机隐藏集合（持久化仅元数据） -------------------------------------------

export function hiddenSessionDisplayTitle(meta: HiddenSessionMeta): string {
  const t: string = meta.title.trim();
  if (t.length > 0) { return t; }
  return meta.sessionId.length > 8 ? meta.sessionId.substring(0, 8) : meta.sessionId;
}

export function serializeHiddenSessions(list: HiddenSessionMeta[]): string {
  const out: HiddenSessionMeta[] = [];
  for (let i = 0; i < list.length; i++) {
    out.push({ sessionId: list[i].sessionId, title: list[i].title, hiddenAt: list[i].hiddenAt });
  }
  return JSON.stringify(out);
}

/** 容错解析：非数组/坏 JSON→空；忽略非法项；按 sessionId 去重；最多 HIDDEN_SESSIONS_MAX 条。 */
export function parseHiddenSessions(raw: string): HiddenSessionMeta[] {
  const result: HiddenSessionMeta[] = [];
  if (raw.length === 0) { return result; }
  try {
    const parsed: HiddenSessionMeta[] = JSON.parse(raw) as HiddenSessionMeta[];
    if (!Array.isArray(parsed)) { return result; }
    for (let i = 0; i < parsed.length && result.length < HIDDEN_SESSIONS_MAX; i++) {
      const p: HiddenSessionMeta = parsed[i];
      if (p === null || p === undefined || typeof p.sessionId !== 'string') { continue; }
      const sid: string = p.sessionId.trim();
      if (sid.length === 0 || sid.length > 128) { continue; }
      let dup: boolean = false;
      for (let j = 0; j < result.length; j++) {
        if (result[j].sessionId === sid) { dup = true; break; }
      }
      if (dup) { continue; }
      const title: string = typeof p.title === 'string'
        ? clampUtf8Bytes(p.title.trim(), HIDDEN_TITLE_MAX_BYTES) : '';
      const hiddenAt: number = typeof p.hiddenAt === 'number' && Number.isFinite(p.hiddenAt) && p.hiddenAt >= 0
        ? Math.floor(p.hiddenAt) : 0;
      result.push({ sessionId: sid, title: title, hiddenAt: hiddenAt });
    }
  } catch (e) {
    return [];
  }
  return result;
}

/** 新增/更新隐藏项：置顶（最近隐藏优先），按 sessionId 去重，超上限丢弃最旧项。 */
export function addHiddenSession(list: HiddenSessionMeta[], session: SessionView, now: number): HiddenSessionMeta[] {
  const out: HiddenSessionMeta[] = [{
    sessionId: session.sessionId,
    title: clampUtf8Bytes(session.title.trim(), HIDDEN_TITLE_MAX_BYTES),
    hiddenAt: now
  }];
  for (let i = 0; i < list.length && out.length < HIDDEN_SESSIONS_MAX; i++) {
    if (list[i].sessionId === session.sessionId) { continue; }
    out.push({ sessionId: list[i].sessionId, title: list[i].title, hiddenAt: list[i].hiddenAt });
  }
  return out;
}

export function removeHiddenSession(list: HiddenSessionMeta[], sessionId: string): HiddenSessionMeta[] {
  const out: HiddenSessionMeta[] = [];
  for (let i = 0; i < list.length; i++) {
    if (list[i].sessionId !== sessionId) {
      out.push({ sessionId: list[i].sessionId, title: list[i].title, hiddenAt: list[i].hiddenAt });
    }
  }
  return out;
}

export function hiddenSessionIds(list: HiddenSessionMeta[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < list.length; i++) { out.push(list[i].sessionId); }
  return out;
}

export function filterHiddenSessions(sessions: SessionView[], hiddenIds: string[]): SessionView[] {
  const out: SessionView[] = [];
  for (let i = 0; i < sessions.length; i++) {
    if (hiddenIds.indexOf(sessions[i].sessionId) < 0) { out.push(sessions[i]); }
  }
  return out;
}

/** 当前已加载列表中被本机隐藏的条数（用于区分“全隐藏”与“无会话/范围为空”空态）。 */
export function countHiddenInList(sessions: SessionView[], hiddenIds: string[]): number {
  let n: number = 0;
  for (let i = 0; i < sessions.length; i++) {
    if (hiddenIds.indexOf(sessions[i].sessionId) >= 0) { n++; }
  }
  return n;
}

// --- 左滑动作决策 / 归档结果（成功/失败均无本地副作用） ------------------------

export function swipeActionDecision(session: SessionView): SwipeActionDecision {
  const visible: boolean = session.sessionId.length > 0;
  return { hide: visible, archive: visible && !session.archived };
}

export function canArchiveSession(session: SessionView): boolean {
  return session.sessionId.length > 0 && !session.archived;
}

export function archivePrecheck(session: SessionView | undefined, ready: boolean, busy: boolean,
  lang: string = 'zh-Hans'): ArchiveActionResult {
  const t = uiTexts(lang);
  if (session === undefined) { return { ok: false, message: t.archNotFound }; }
  if (session.archived) { return { ok: false, message: t.alreadyArchived }; }
  if (!ready) { return { ok: false, message: t.archPrecheckPeerOffline }; }
  if (busy) { return { ok: false, message: t.archiveBusy }; }
  return { ok: true, message: '' };
}

/** 归档失败/旧网关映射（只给 toast 文案，不改本地列表）。 */
export function sessionArchiveErrorText(code: string, legacy: boolean, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (legacy || code === 'invalid_argument') { return t.archiveLegacy; }
  if (code === 'not_found') { return t.archNotFound; }
  if (code === 'conflict') { return t.archConflict; }
  if (code === 'forbidden') { return t.archForbidden; }
  if (code === 'peer_offline') { return t.archPeerOffline; }
  if (code === 'timeout') { return t.archTimeout; }
  if (code === 'rate_limited') { return t.archRateLimited; }
  return t.archiveFailed;
}

export function sessionArchiveSuccessText(lang: string = 'zh-Hans'): string {
  return uiTexts(lang).archiveSuccess;
}

/**
 * 归档成功后的本地列表更新：按网关返回的最新 archived 更新该项，并立即按当前归档显示模式应用过滤
 * （active 模式下归档成功项直接移出；all 模式保留并带“已归档”标记）；输入数组不变。
 */
export function sessionsAfterArchiveResult(
  list: SessionView[],
  sessionId: string,
  archived: boolean,
  archiveMode: string
): SessionView[] {
  const out: SessionView[] = [];
  for (let i = 0; i < list.length; i++) {
    const s: SessionView = list[i];
    if (s.sessionId !== sessionId) { out.push(s); continue; }
    const updated: SessionView = {
      sessionId: s.sessionId,
      title: s.title,
      updatedAt: s.updatedAt,
      running: s.running,
      agentAvailable: s.agentAvailable,
      archived: archived
    };
    if (s.workspaceId !== undefined) { updated.workspaceId = s.workspaceId; }
    if (s.workspaceTitle !== undefined) { updated.workspaceTitle = s.workspaceTitle; }
    if (s.workspacePath !== undefined) { updated.workspacePath = s.workspacePath; }
    if (archiveMode === 'active' && archived) { continue; }
    if (archiveMode === 'archived' && !archived) { continue; }
    out.push(updated);
  }
  return out;
}

// --- 空态 / 旧网关范围提示 ----------------------------------------------------

export function sessionLegacyScopeUnsupportedText(lang: string = 'zh-Hans'): string {
  return uiTexts(lang).legacyScopeUnsupported;
}

export function shouldShowLegacyScopeHint(legacy: boolean, scope: string): boolean {
  return legacy && normalizeWorkspaceScope(scope) !== WORKSPACE_SCOPE_ALL;
}

/**
 * 友好空态统一判定（返回空串=不显示空态）：
 *  - 归档两开关全关：专用“已隐藏全部会话”
 *  - 搜索无结果：没有匹配“<query>”的会话
 *  - 本地隐藏全部：提示到设置“已隐藏的会话”恢复
 *  - 范围限定下无会话：“当前范围内暂无会话”
 *  - 其余：“暂无会话”（演示模式无数据时为“无演示数据”）
 */
export function sessionListEmptyText(
  rawCount: number,
  visibleCount: number,
  hiddenInListCount: number,
  loading: boolean,
  errorText: string,
  query: string,
  scope: string,
  archiveMode: string,
  paired: boolean,
  lang: string = 'zh-Hans'
): string {
  const t = uiTexts(lang);
  if (archiveMode === 'none') { return loading ? '' : sessionFiltersHiddenText(lang); }
  if (loading || errorText.length > 0) { return ''; }
  if (visibleCount > 0) { return ''; }
  if (query.length > 0) { return sessionNoMatchText(query, lang); }
  if (rawCount > 0 && hiddenInListCount >= rawCount) { return t.allHidden; }
  if (normalizeWorkspaceScope(scope) !== WORKSPACE_SCOPE_ALL) { return t.scopeEmpty; }
  if (rawCount > 0) { return t.noSessions; }
  return paired ? t.noSessions : t.noDemoData;
}

// ---------------------------------------------------------------------------
// 2026-12-24 会话列表拖拽排序 + 左滑置顶（设计记录 §3.10 / §5.2）
// 分区：置顶区扁平（按 effectivePinnedIds 顺序）在上；普通区保留 workspace 分组/折叠。
// 本模块不持有排序记录本身，只接收已解析的 pinnedIds / normalOrders（Store 提供）。
// ---------------------------------------------------------------------------

/** 分区结果：pinned = 置顶区扁平列表（已按置顶顺序）；normal = 未置顶可见项（原顺序，交给分组逻辑）。 */
export interface SessionPartition {
  pinned: SessionView[];
  normal: SessionView[];
}

/** 置顶 id 集（忽略空/非法项，去重）。 */
function pinnedIdSet(pinnedIds: string[]): Set<string> {
  const set = new Set<string>();
  if (!Array.isArray(pinnedIds)) { return set; }
  for (let i = 0; i < pinnedIds.length; i++) {
    const id: string = pinnedIds[i];
    if (typeof id === 'string' && id.length > 0) { set.add(id); }
  }
  return set;
}

/**
 * 分区（设计 §3.10 partition）：先按现有过滤规则得到可见会话；
 * 置顶者按 pinnedIds（effectivePinnedIds）顺序排（不在 pinnedIds 中的可见项不可能置顶，忽略）；
 * 其余为普通区（保持输入顺序，由调用方套用 buildSessionGroups 做分组/折叠）。
 */
export function partitionSessions(sessions: SessionView[], options: SessionSectionOptions, pinnedIds: string[]): SessionPartition {
  const visible: SessionView[] = filteredSessionsForList(sessions, options);
  const pinSet: Set<string> = pinnedIdSet(pinnedIds);
  const pinnedById = new Map<string, SessionView>();
  for (let i = 0; i < visible.length; i++) {
    const s: SessionView = visible[i];
    if (pinSet.has(s.sessionId) && !pinnedById.has(s.sessionId)) { pinnedById.set(s.sessionId, s); }
  }
  const pinned: SessionView[] = [];
  const emitted = new Set<string>();
  if (Array.isArray(pinnedIds)) {
    for (let j = 0; j < pinnedIds.length; j++) {
      const id: string = pinnedIds[j];
      if (emitted.has(id)) { continue; }
      const found: SessionView | undefined = pinnedById.get(id);
      if (found !== undefined) {
        emitted.add(id);
        pinned.push(found);
      }
    }
  }
  const normal: SessionView[] = [];
  for (let k = 0; k < visible.length; k++) {
    const s: SessionView = visible[k];
    if (!pinSet.has(s.sessionId)) { normal.push(s); }
  }
  return { pinned: pinned, normal: normal };
}

/**
 * 单组内按记录顺序重排：记录中存在于该组的 id（保序）→ 其余按传入（网关/默认）顺序。
 * 与 SessionOrderLogic.effectiveGroupIds 同语义（此处只持普通顺序记录，不依赖完整状态）。
 */
export function orderGroupMembers(groupSessions: SessionView[], recorded: string[] | undefined): SessionView[] {
  if (recorded === undefined || recorded.length === 0) { return groupSessions.slice(); }
  const byId = new Map<string, SessionView>();
  for (let i = 0; i < groupSessions.length; i++) {
    const s: SessionView = groupSessions[i];
    if (!byId.has(s.sessionId)) { byId.set(s.sessionId, s); }
  }
  const out: SessionView[] = [];
  const emitted = new Set<string>();
  for (let j = 0; j < recorded.length; j++) {
    const id: string = recorded[j];
    if (emitted.has(id)) { continue; }
    const found: SessionView | undefined = byId.get(id);
    if (found !== undefined) {
      emitted.add(id);
      out.push(found);
    }
  }
  for (let k = 0; k < groupSessions.length; k++) {
    const s: SessionView = groupSessions[k];
    if (!emitted.has(s.sessionId)) {
      emitted.add(s.sessionId);
      out.push(s);
    }
  }
  return out;
}

/**
 * 普通组拖拽的完整顺序基准（对齐 Android normalOrderFullForDrag）：
 * 既有记录（含不可见/已置顶 id，保序）+ 当前组已加载未置顶会话 id（未记录的按组内顺序追加）。
 * 拖拽仅重排可见子集时以此完整基准交给 applyLocalReorder，不可见项相对位置不动。
 */
export function normalOrderFullForDrag(order: SessionOrderState, groupKey: string, groupIds: string[]): string[] {
  const merged: string[] = [];
  const seen = new Set<string>();
  const existing: string[] | undefined = order.normalOrders.get(groupKey);
  if (existing !== undefined) {
    for (let i = 0; i < existing.length; i++) {
      const id: string = existing[i];
      if (id.length > 0 && !seen.has(id)) { seen.add(id); merged.push(id); }
    }
  }
  if (Array.isArray(groupIds)) {
    for (let j = 0; j < groupIds.length; j++) {
      const id2: string = groupIds[j];
      if (id2.length > 0 && !seen.has(id2)) { seen.add(id2); merged.push(id2); }
    }
  }
  return effectiveGroupIds(order, groupKey, merged);
}

/** 是否存在可拖拽排序的会话（对齐 Android）：置顶区 ≥2 项，或任一普通组 ≥2 项（拖拽提示显示条件）。 */
export function hasSortableSessions(pinned: SessionView[], groups: SessionGroup[]): boolean {
  if (pinned.length >= 2) { return true; }
  for (let i = 0; i < groups.length; i++) {
    if (groups[i].totalCount >= 2) { return true; }
  }
  return false;
}

/**
 * 普通区整表按组内记录重排（组首次出现顺序不变；组内成员按 normalOrders[workspaceKey] 调整）。
 * 结果交给 buildSessionGroups：分组/手机端优先/电脑端折叠规则全部复用，零漂移。
 */
export function orderSessionsByGroupRecords(sessions: SessionView[], normalOrders: Map<string, string[]>,
  lang: string = 'zh-Hans'): SessionView[] {
  const keys: string[] = [];
  const buckets = new Map<string, SessionView[]>();
  for (let i = 0; i < sessions.length; i++) {
    const s: SessionView = sessions[i];
    const key: string = workspaceIdentityFor(s, lang).key;
    const bucket: SessionView[] | undefined = buckets.get(key);
    if (bucket === undefined) {
      keys.push(key);
      buckets.set(key, [s]);
    } else {
      bucket.push(s);
    }
  }
  const out: SessionView[] = [];
  for (let j = 0; j < keys.length; j++) {
    const bucket2: SessionView[] | undefined = buckets.get(keys[j]);
    if (bucket2 === undefined) { continue; }
    const recorded: string[] | undefined = normalOrders.get(keys[j]);
    const ordered: SessionView[] = orderGroupMembers(bucket2, recorded);
    for (let k = 0; k < ordered.length; k++) { out.push(ordered[k]); }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 0.3.3 会话列表 diff 局部刷新（共享契约 v1 对齐；纯逻辑，可 host 单测）
// 行身份=sessionId（稳定）；内容版本=updatedAt+内容签名；Harmony 渲染 key（ForEach）含内容版本+本行未读
// + 可选 Harmony-only 视图后缀（语言/仅归档行 showActive/本行 archiveBusy），绝不含全局 unreadSignature/
// unreadViewRev/连接状态/行内容聚合。组头/组尾 key 仅结构字段，不含行内容/未读/连接/全局 epoch。
// 特性开关（回滚）：false → 走 0.3.2 旧路径（sessionContentKey/sessionGroupRenderKey 保留）。
// ---------------------------------------------------------------------------

/** 0.3.3 运行时可回滚开关：Preferences 布尔键（与 Android DataStore 键同名）与默认值（默认关闭=旧整表路径）。 */
export const SESSION_LIST_DIFF_KEY: string = 'sessionListDiffEnabled';
export const SESSION_LIST_DIFF_DEFAULT: boolean = false;
/** 开关归一化：仅显式 true 开启；缺省/异常/非布尔一律回落 false（默认关闭）。 */
export function normalizeSessionListDiffEnabled(value: boolean): boolean {
  return value === true;
}
/** 置顶区作用域键（与页面 PINNED_SCOPE_KEY 同值）。 */
export const SESSION_LIST_PINNED_SCOPE: string = '__pinned__';

export interface SessionListItem {
  /** row | pinnedHeader | groupHeader | groupFooter。 */
  kind: string;
  key: string;
  session?: SessionView;
  unread?: number;
  scopeKey?: string;
  group?: SessionGroup;
}

export interface SessionListBuildInput {
  pinned: SessionView[];
  groups: SessionGroup[];
  unreadCounts: Map<string, number>;
  uiLangRev: number;
  showActiveSessions: boolean;
  archiveBusyId: string;
  query: string;
  prevItems: SessionListItem[];
  /** 仅作重算触发依赖（不进入任何 key 字符串）。 */
  rev: number;
}

/**
 * 行非身份内容签名（与共享契约 rowContentSignature JSON 形状逐字段一致；
 * 0.4.4 起末位追加显示时间字符串：lastMessageAt>0 取 lastMessageAt，
 * 否则 updatedAt —— 同 updatedAt 下助手回复推进显示时间也能触发行刷新）。
 */
export function sessionRowContentSignature(s: SessionView): string {
  return JSON.stringify([
    s.title !== undefined ? s.title : '',
    s.running ? 1 : 0,
    s.agentAvailable ? 1 : 0,
    s.archived ? 1 : 0,
    s.workspaceId !== undefined ? s.workspaceId : '',
    s.workspaceTitle !== undefined ? s.workspaceTitle : '',
    s.workspacePath !== undefined ? s.workspacePath : '',
    String(sessionListDisplayTime(s)),
  ]);
}

/** FNV-1a 32bit → 8 位 hex（仅可复现内容键；与共享契约 hash8 一致，不用于安全）。 */
export function fnv1aHash8(text: string): string {
  let h: number = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    h = h ^ text.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  let hex: string = h.toString(16);
  while (hex.length < 8) { hex = '0' + hex; }
  return hex;
}

/** 内容版本：sessionId@updatedAt#hash8(contentSignature)（与共享契约 contentVersion 一致）。 */
export function sessionRowContentVersion(s: SessionView): string {
  return s.sessionId + '@' + String(s.updatedAt) + '#' + fnv1aHash8(sessionRowContentSignature(s));
}

/** Harmony-only 行视图标记：语言/仅归档行受 showActive 影响/本行归档在途；默认视图返回空串（key 与共享契约一致）。 */
export function sessionRowViewTag(s: SessionView, uiLangRev: number, showActiveSessions: boolean,
  archiveBusyId: string): string {
  const lang: number = uiLangRev >= 0 ? Math.floor(uiLangRev) : 0;
  const activeFlag: number = s.archived ? (showActiveSessions ? 1 : 0) : 0;
  const busyFlag: number = archiveBusyId === s.sessionId ? 1 : 0;
  const isDefault: boolean = lang === 0 && busyFlag === 0 && (!s.archived || activeFlag === 1);
  if (isDefault) { return ''; }
  return fnv1aHash8(JSON.stringify([lang, activeFlag, busyFlag]));
}

/**
 * 行 ForEach 渲染 key（与共享契约 harmonyRowKey 一致）：
 * s:<sessionId>#<updatedAt>#<hash8(content)>#u=<本行未读>[#v=<视图标记>]
 */
export function sessionRowRenderKey(s: SessionView, unreadCount: number, viewTag: string): string {
  const count: number = unreadCount > 0 ? Math.floor(unreadCount) : 0;
  const base: string = 's:' + s.sessionId + '#' + String(s.updatedAt) + '#'
    + fnv1aHash8(sessionRowContentSignature(s)) + '#u=' + String(count);
  return viewTag.length > 0 ? base + '#v=' + viewTag : base;
}

/** 置顶区头 key：仅条数（非默认语言加 #l=）。 */
export function pinnedHeaderRenderKey(pinnedCount: number, uiLangRev: number): string {
  const base: string = 'hp#' + String(pinnedCount);
  return uiLangRev === 0 ? base : base + '#l=' + String(uiLangRev);
}

/** 普通组头 key：组 key + 总数 + 折叠 + 展开 + 搜索态（非默认语言加 #l=）；不含行内容/未读/连接/全局 epoch。 */
export function sessionGroupHeaderRenderKey(g: SessionGroup, query: string, uiLangRev: number): string {
  const hasQuery: boolean = query.trim().length > 0;
  const base: string = 'hg#' + g.key + '#' + String(g.totalCount) + '#' + (g.foldable ? '1' : '0') + '#'
    + (g.expanded ? '1' : '0') + '#q=' + (hasQuery ? '1' : '0');
  return uiLangRev === 0 ? base : base + '#l=' + String(uiLangRev);
}

/** 普通组尾（展开/收起）key：仅组结构字段（非默认语言加 #l=）。 */
export function sessionGroupFooterRenderKey(g: SessionGroup, query: string, uiLangRev: number): string {
  const hasQuery: boolean = query.trim().length > 0;
  const base: string = 'hf#' + g.key + '#' + (g.expanded ? '1' : '0') + '#' + String(g.totalCount) + '#q='
    + (hasQuery ? '1' : '0');
  return uiLangRev === 0 ? base : base + '#l=' + String(uiLangRev);
}

/** 两行内容是否完全一致（身份+updatedAt+内容字段；用于未变化行复用旧对象引用）。 */
export function sessionRowsSameContent(a: SessionView, b: SessionView): boolean {
  if (a.sessionId !== b.sessionId || a.updatedAt !== b.updatedAt) { return false; }
  // 0.4.4：同 updatedAt 下 lastMessageAt 推进也视为内容变化（行复用/刷新判定一致）。
  if (sessionListDisplayTime(a) !== sessionListDisplayTime(b)) { return false; }
  if (a.title !== b.title || a.running !== b.running || a.agentAvailable !== b.agentAvailable
    || a.archived !== b.archived) { return false; }
  const aw: string = a.workspaceId !== undefined ? a.workspaceId : '';
  const bw: string = b.workspaceId !== undefined ? b.workspaceId : '';
  const at: string = a.workspaceTitle !== undefined ? a.workspaceTitle : '';
  const bt: string = b.workspaceTitle !== undefined ? b.workspaceTitle : '';
  const ap: string = a.workspacePath !== undefined ? a.workspacePath : '';
  const bp: string = b.workspacePath !== undefined ? b.workspacePath : '';
  return aw === bw && at === bt && ap === bp;
}

/** 归一化：按 sessionId 去重（位置取首次出现、内容取最后一次出现），空/非字符串 id 丢弃。 */
export function normalizeSessionRows(rows: SessionView[]): SessionView[] {
  const order: string[] = [];
  const byId = new Map<string, SessionView>();
  if (!Array.isArray(rows)) { return []; }
  for (let i = 0; i < rows.length; i++) {
    const r: SessionView = rows[i];
    if (r === null || r === undefined || typeof r.sessionId !== 'string' || r.sessionId.length === 0) { continue; }
    if (!byId.has(r.sessionId)) { order.push(r.sessionId); }
    byId.set(r.sessionId, r);
  }
  const out: SessionView[] = [];
  for (let j = 0; j < order.length; j++) {
    const r2: SessionView | undefined = byId.get(order[j]);
    if (r2 !== undefined) { out.push(r2); }
  }
  return out;
}

/**
 * 列表合并（diff 局部刷新）：reset=true 替换 / false 追加，归一化（首现位置/末现内容），
 * 未变化行复用 prev 对象引用（供 ForEach 条目/依赖稳定），变化/新增行使用新引用。
 */
export function mergeSessionRows(prev: SessionView[], page: SessionView[], reset: boolean): SessionView[] {
  const base: SessionView[] = sessionsOnListSuccess(prev, page, reset);
  const normalized: SessionView[] = normalizeSessionRows(base);
  const prevById = new Map<string, SessionView>();
  for (let i = 0; i < prev.length; i++) {
    if (!prevById.has(prev[i].sessionId)) { prevById.set(prev[i].sessionId, prev[i]); }
  }
  const out: SessionView[] = [];
  for (let j = 0; j < normalized.length; j++) {
    const next: SessionView = normalized[j];
    const old: SessionView | undefined = prevById.get(next.sessionId);
    if (old !== undefined && sessionRowsSameContent(old, next)) { out.push(old); } else { out.push(next); }
  }
  return out;
}

/**
 * 运行时开关选择合并路径（对齐 Android AppController.refreshSessions）：
 * diffEnabled === true → mergeSessionRows（归一化 + 未变化行复用旧引用）；
 * 否则 → 旧 sessionsOnListSuccess（直接替换/追加，不改 0.3.2 行为；默认关闭）。
 */
export function mergeSessionRowsForSettings(prev: SessionView[], page: SessionView[], reset: boolean,
  diffEnabled: boolean): SessionView[] {
  if (diffEnabled === true) { return mergeSessionRows(prev, page, reset); }
  return sessionsOnListSuccess(prev, page, reset);
}

/**
 * 扁平 List 条目构建（共享设计 §4.2：header/footer/row 同级；key 见上；同 key 复用旧 item 对象引用，
 * key 变化生成新 item；总是返回新数组）。rev 只用于建立重算依赖，不进入任何 key。
 */
export function buildSessionListItems(input: SessionListBuildInput): SessionListItem[] {
  const items: SessionListItem[] = [];
  if (input.rev < 0) { return items; }
  const prevByKey = new Map<string, SessionListItem>();
  for (let p = 0; p < input.prevItems.length; p++) { prevByKey.set(input.prevItems[p].key, input.prevItems[p]); }
  const hasQuery: boolean = input.query.trim().length > 0;
  const pushRow = (s: SessionView, scopeKey: string): void => {
    const lookup: number | undefined = input.unreadCounts.get(s.sessionId);
    const count: number = lookup !== undefined ? lookup : 0;
    const tag: string = sessionRowViewTag(s, input.uiLangRev, input.showActiveSessions, input.archiveBusyId);
    const key: string = sessionRowRenderKey(s, count, tag);
    const old: SessionListItem | undefined = prevByKey.get(key);
    if (old !== undefined && old.kind === 'row') {
      items.push(old);
    } else {
      items.push({ kind: 'row', key: key, session: s, unread: count, scopeKey: scopeKey });
    }
  };
  if (input.pinned.length > 0) {
    const hk: string = pinnedHeaderRenderKey(input.pinned.length, input.uiLangRev);
    const oldH: SessionListItem | undefined = prevByKey.get(hk);
    items.push(oldH !== undefined && oldH.kind === 'pinnedHeader' ? oldH : { kind: 'pinnedHeader', key: hk });
    for (let i = 0; i < input.pinned.length; i++) { pushRow(input.pinned[i], SESSION_LIST_PINNED_SCOPE); }
  }
  for (let g = 0; g < input.groups.length; g++) {
    const group: SessionGroup = input.groups[g];
    const ghk: string = sessionGroupHeaderRenderKey(group, input.query, input.uiLangRev);
    const oldGh: SessionListItem | undefined = prevByKey.get(ghk);
    items.push(oldGh !== undefined && oldGh.kind === 'groupHeader' ? oldGh : { kind: 'groupHeader', key: ghk, group: group });
    for (let r = 0; r < group.visibleItems.length; r++) { pushRow(group.visibleItems[r], group.key); }
    if (group.foldable && !hasQuery) {
      const gfk: string = sessionGroupFooterRenderKey(group, input.query, input.uiLangRev);
      const oldGf: SessionListItem | undefined = prevByKey.get(gfk);
      items.push(oldGf !== undefined && oldGf.kind === 'groupFooter' ? oldGf
        : { kind: 'groupFooter', key: gfk, group: group });
    }
  }
  return items;
}

// 0.3.0 四语言全界面：旧源码判据锚点词保留（现经 displayWorkspaceName(wtitle, lang) / displayWorkspaceName(wid, lang)）：displayWorkspaceName(wtitle) / displayWorkspaceName(wid)
