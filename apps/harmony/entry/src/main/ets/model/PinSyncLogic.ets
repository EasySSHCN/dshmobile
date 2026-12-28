/**
 * PinSyncLogic：会话置顶与 PC 端 Host 双向联动的纯逻辑（无 UI/存储/网络依赖，可 host 单测）。
 *
 * 设计依据：DshMobile/docs/置顶联动-PC与手机双向同步-设计记录-20261224.md
 *  - Host 权威集合 pinnedSessionIds（最近钉住在前）映射到本地 SessionOrderState 的 pinned/pinnedOrder 镜像；
 *  - 本机同步元数据（Preferences 键 sessionPinSyncV1）：{v:1, hostCapable, migrated,
 *    failedLocalPinIds, pendingUnpin}；normalOrders 始终纯本地、不参与同步；
 *  - 模式只由 session.pinSet 探测结果决定；pin/unpin 的 invalid_argument 只作业务错误；
 *  - 迁移禁止 overwrite-losing：失败的本地置顶保留在 failedLocalPinIds，本地缓存 = 失败项 ∪ Host；
 *    仅当本轮结束后 failedLocalPinIds 为空才置 migrated=true。
 */

import { SessionOrderState, SessionPin, SESSION_ORDER_VERSION, SESSION_ORDER_MAX_PINNED } from './SessionOrderLogic';
import { effectivePinnedIds } from './SessionOrderLogic';

export const PIN_SYNC_VERSION: number = 1;
/** Harmony Preferences 键。 */
export const PIN_SYNC_PREF_KEY: string = 'sessionPinSyncV1';
/** Host 权威集合上限（与协议 pinnedSessionIds 上限一致）。 */
export const PIN_SYNC_MAX_IDS: number = 1000;
export const PIN_SYNC_MSG_UNKNOWN_METHOD: string = 'unknown method';
export const PIN_SYNC_MSG_PIN_UNSUPPORTED: string = 'pin_unsupported';
export const PIN_SYNC_MSG_ARCHIVED: string = 'archived';

export interface PinSyncMeta {
  v: number;
  hostCapable: boolean;
  migrated: boolean;
  failedLocalPinIds: string[];
  pendingUnpin: string[];
}

export interface PinSyncRpc {
  pin: (sessionId: string) => Promise<string[]>;
  unpin: (sessionId: string) => Promise<string[]>;
  pinSet: () => Promise<string[]>;
}

/** 非 Host 模式能力探测：session.list 发送 sentinel query（旧网关正常返回列表且无 pinSupported → false）。 */
export interface PinProbeRpc {
  probePinSupport: () => Promise<boolean>;
  pinSet: () => Promise<string[]>;
}

export interface PinProbeOutcome {
  /** host（能力可用且已取到 Host 集）/ local（能力不可用）/ transient（网络等，不切换）。 */
  status: string;
  hostIds: string[];
}

export const PIN_PROBE_STATUS_HOST: string = 'host';
export const PIN_PROBE_STATUS_LOCAL: string = 'local';
export const PIN_PROBE_STATUS_TRANSIENT: string = 'transient';

export interface PinMigrationResult {
  meta: PinSyncMeta;
  order: SessionOrderState;
  hostIds: string[];
  skippedIds: string[];
  attempted: number;
}

export interface PendingUnpinResult {
  hostIds: string[];
  pendingUnpin: string[];
}

export interface PinApplyResult {
  order: SessionOrderState;
  meta: PinSyncMeta;
  hostIds: string[];
}

/** 页面动作结果：ok=true 时页面显示既有成功 toast；失败时 message 为已本地化的错误文案。 */
export interface PinActionResult {
  ok: boolean;
  message: string;
}

interface PinErrorInfo {
  code: string;
  message: string;
}

interface PinSyncMetaRaw {
  v?: number;
  hostCapable?: boolean;
  migrated?: boolean;
  failedLocalPinIds?: Object;
  pendingUnpin?: Object;
}

interface PinErrorShape {
  name?: string;
  code?: string;
  message?: string;
}

export function emptyPinSyncMeta(): PinSyncMeta {
  return { v: PIN_SYNC_VERSION, hostCapable: false, migrated: false, failedLocalPinIds: [], pendingUnpin: [] };
}

function cloneMeta(meta: PinSyncMeta): PinSyncMeta {
  return {
    v: PIN_SYNC_VERSION,
    hostCapable: meta.hostCapable === true,
    migrated: meta.migrated === true,
    failedLocalPinIds: meta.failedLocalPinIds.slice(),
    pendingUnpin: meta.pendingUnpin.slice()
  };
}

function pinIdOf(raw: string): string {
  if (typeof raw !== 'string') { return ''; }
  const id: string = raw.trim();
  if (id.length === 0 || id.length > 256) { return ''; }
  return id;
}

/** 去重保序 + 合法 id 过滤（去空白/空串/超长/非字符串），上限 max。 */
export function normalizePinIdList(raw: string[], max: number = PIN_SYNC_MAX_IDS): string[] {
  const out: string[] = [];
  if (!Array.isArray(raw)) { return out; }
  const seen = new Set<string>();
  for (let i = 0; i < raw.length && out.length < max; i++) {
    const id: string = pinIdOf(raw[i]);
    if (id.length === 0 || seen.has(id)) { continue; }
    seen.add(id);
    out.push(id);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 元数据解析 / 序列化（容错 + 不变量）
// ---------------------------------------------------------------------------

export function parsePinSyncMeta(raw: string): PinSyncMeta {
  if (typeof raw !== 'string' || raw.length === 0) { return emptyPinSyncMeta(); }
  let parsed: PinSyncMetaRaw;
  try {
    parsed = JSON.parse(raw) as PinSyncMetaRaw;
  } catch (e) {
    return emptyPinSyncMeta();
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' || Array.isArray(parsed as Object)) {
    return emptyPinSyncMeta();
  }
  if (parsed.v !== PIN_SYNC_VERSION) { return emptyPinSyncMeta(); }
  const failed: string[] = Array.isArray(parsed.failedLocalPinIds)
    ? normalizePinIdList(parsed.failedLocalPinIds as string[], PIN_SYNC_MAX_IDS) : [];
  const pending: string[] = Array.isArray(parsed.pendingUnpin)
    ? normalizePinIdList(parsed.pendingUnpin as string[], PIN_SYNC_MAX_IDS) : [];
  // 不变量：只有失败队列为空时才允许 migrated=true。
  const migrated: boolean = parsed.migrated === true && failed.length === 0;
  return {
    v: PIN_SYNC_VERSION,
    hostCapable: parsed.hostCapable === true,
    migrated: migrated,
    failedLocalPinIds: failed,
    pendingUnpin: pending
  };
}

export function serializePinSyncMeta(meta: PinSyncMeta): string {
  const failed: string[] = normalizePinIdList(meta.failedLocalPinIds, PIN_SYNC_MAX_IDS);
  const pending: string[] = normalizePinIdList(meta.pendingUnpin, PIN_SYNC_MAX_IDS);
  const migrated: boolean = meta.migrated === true && failed.length === 0;
  return '{"v":' + String(PIN_SYNC_VERSION)
    + ',"hostCapable":' + (meta.hostCapable === true ? 'true' : 'false')
    + ',"migrated":' + (migrated ? 'true' : 'false')
    + ',"failedLocalPinIds":' + JSON.stringify(failed)
    + ',"pendingUnpin":' + JSON.stringify(pending) + '}';
}

// ---------------------------------------------------------------------------
// 错误分类
// ---------------------------------------------------------------------------

export function pinErrorInfoOf(e: Error): PinErrorInfo {
  const shape: PinErrorShape = e as PinErrorShape;
  let code: string = 'internal';
  let message: string = '';
  if (shape !== null && shape !== undefined) {
    if (shape.name === 'AppError' && typeof shape.code === 'string') { code = shape.code; }
    if (typeof shape.message === 'string') { message = shape.message; }
  }
  return { code: code, message: message };
}

/**
 * 仅 session.pinSet 探测阶段用于判定「旧网关 / registry 无能力」：
 * 只要 code=invalid_argument（不限 message）即判能力不可用 —— 旧网关 0.2.4 的 E2E 层会把
 * 错误 message 改写为固定目录 "The request is invalid."，无法按 message 区分；
 * 非 invalid_argument（网络/超时/internal 等）不切换模式。
 */
export function isPinSetUnsupportedError(e: Error): boolean {
  const info: PinErrorInfo = pinErrorInfoOf(e);
  return info.code === 'invalid_argument';
}

/** 已归档 pin 的业务错误：invalid_argument + message 精确 archived。 */
export function isPinArchivedError(e: Error): boolean {
  const info: PinErrorInfo = pinErrorInfoOf(e);
  return info.code === 'invalid_argument' && info.message === PIN_SYNC_MSG_ARCHIVED;
}

/** 迁移/清理中可视为「该会话已不存在或已归档」而跳过的错误。 */
export function isPinMigrationSkipError(e: Error): boolean {
  const info: PinErrorInfo = pinErrorInfoOf(e);
  if (info.code === 'not_found') { return true; }
  return info.code === 'invalid_argument' && info.message === PIN_SYNC_MSG_ARCHIVED;
}

// ---------------------------------------------------------------------------
// 能力探测（非 Host 模式先 probe，旧网关下绝不发送 session.pinSet）
// ---------------------------------------------------------------------------

/**
 * 非 Host 模式探测流程：
 *  1) 先调 probePinSupport()（session.list query=PIN_PROBE_QUERY sentinel）：
 *     - 返回 false（旧网关普通列表结果无 pinSupported，或新网关无能力）→ local
 *       （能力不可用，不调 pinSet、不产生旧网关 20s 超时）；
 *     - 抛 code=invalid_argument（探测被旧网关拒绝，message 可能被归一为固定目录）→ local；
 *     - 抛其它错误（网络/超时/internal）→ transient（不切换模式、不提示、下轮再试）。
 *  2) 探测 true → 再调 pinSet()：成功 → host（Host 模式）；invalid_argument → local；其它 → transient。
 */
export async function probePinHostCapability(rpc: PinProbeRpc): Promise<PinProbeOutcome> {
  let supported: boolean = false;
  try {
    supported = await rpc.probePinSupport();
  } catch (e) {
    const info: PinErrorInfo = pinErrorInfoOf(e as Error);
    if (info.code === 'invalid_argument') {
      return { status: PIN_PROBE_STATUS_LOCAL, hostIds: [] };
    }
    return { status: PIN_PROBE_STATUS_TRANSIENT, hostIds: [] };
  }
  if (supported !== true) {
    return { status: PIN_PROBE_STATUS_LOCAL, hostIds: [] };
  }
  try {
    const ids: string[] = await rpc.pinSet();
    return { status: PIN_PROBE_STATUS_HOST, hostIds: normalizePinIdList(ids, PIN_SYNC_MAX_IDS) };
  } catch (e2) {
    const info2: PinErrorInfo = pinErrorInfoOf(e2 as Error);
    if (info2.code === 'invalid_argument') {
      return { status: PIN_PROBE_STATUS_LOCAL, hostIds: [] };
    }
    return { status: PIN_PROBE_STATUS_TRANSIENT, hostIds: [] };
  }
}

/** 已是 Host 模式：直接调 session.pinSet 对齐/迁移；invalid_argument → local，其它 → transient。 */
export async function fetchHostPinSet(pinSet: () => Promise<string[]>): Promise<PinProbeOutcome> {
  try {
    const ids: string[] = await pinSet();
    return { status: PIN_PROBE_STATUS_HOST, hostIds: normalizePinIdList(ids, PIN_SYNC_MAX_IDS) };
  } catch (e) {
    const info: PinErrorInfo = pinErrorInfoOf(e as Error);
    if (info.code === 'invalid_argument') {
      return { status: PIN_PROBE_STATUS_LOCAL, hostIds: [] };
    }
    return { status: PIN_PROBE_STATUS_TRANSIENT, hostIds: [] };
  }
}

// ---------------------------------------------------------------------------
// 顺序镜像
// ---------------------------------------------------------------------------

function cloneNormalMap(src: Map<string, string[]>): Map<string, string[]> {
  const out = new Map<string, string[]>();
  src.forEach((list: string[], key: string) => { out.set(key, list.slice()); });
  return out;
}

/**
 * 用 Host 顺序覆盖本地置顶镜像：pinnedOrder/pinned 按 orderedIds 生成（最近钉住在前），
 * 既有 pinnedAt 保留；新增项 pinnedAt 按 Host 顺序从 nowMs 递减；normalOrders 原样保留。
 * 注意：本地 SessionOrderState 上限沿用既有 SESSION_ORDER_MAX_PINNED（500）。
 */
export function buildPinnedMirrorOrder(current: SessionOrderState, orderedIds: string[], nowMs: number): SessionOrderState {
  const ids: string[] = normalizePinIdList(orderedIds, SESSION_ORDER_MAX_PINNED);
  const oldAt = new Map<string, number>();
  for (let i = 0; i < current.pinned.length; i++) {
    oldAt.set(current.pinned[i].sessionId, current.pinned[i].pinnedAt);
  }
  const base: number = typeof nowMs === 'number' && Number.isFinite(nowMs) && nowMs >= 0 ? Math.floor(nowMs) : 0;
  const pinned: SessionPin[] = [];
  const pinnedOrder: string[] = [];
  for (let j = 0; j < ids.length; j++) {
    const id: string = ids[j];
    let at: number = oldAt.get(id) !== undefined ? oldAt.get(id) as number : base - j;
    if (!Number.isFinite(at) || at < 0) { at = 0; }
    pinned.push({ sessionId: id, pinnedAt: at });
    pinnedOrder.push(id);
  }
  return {
    v: SESSION_ORDER_VERSION,
    pinned: pinned,
    pinnedOrder: pinnedOrder,
    normalOrders: cloneNormalMap(current.normalOrders)
  };
}

/**
 * 迁移部分失败时的本地缓存视图：失败项按本地顺序在前，Host 集（排除失败项）按 Host 顺序在后。
 * localOrder 为本地 pinnedOrder（最近钉住在前）∪ failedLocalPinIds 的去重保序来源。
 */
export function buildMigrationCacheOrder(current: SessionOrderState, hostIds: string[], failedLocalIds: string[],
  localOrder: string[], nowMs: number): SessionOrderState {
  const failedNorm: string[] = normalizePinIdList(failedLocalIds, SESSION_ORDER_MAX_PINNED);
  const failedSet = new Set<string>();
  for (let i = 0; i < failedNorm.length; i++) { failedSet.add(failedNorm[i]); }
  const orderedSource: string[] = normalizePinIdList(localOrder, SESSION_ORDER_MAX_PINNED);
  const merged: string[] = [];
  const mergedSet = new Set<string>();
  for (let a = 0; a < orderedSource.length; a++) {
    const id: string = orderedSource[a];
    if (failedSet.has(id) && !mergedSet.has(id)) {
      mergedSet.add(id);
      merged.push(id);
    }
  }
  for (let b = 0; b < failedNorm.length; b++) {
    if (!mergedSet.has(failedNorm[b])) {
      mergedSet.add(failedNorm[b]);
      merged.push(failedNorm[b]);
    }
  }
  const hostNorm: string[] = normalizePinIdList(hostIds, PIN_SYNC_MAX_IDS);
  for (let c = 0; c < hostNorm.length; c++) {
    const hid: string = hostNorm[c];
    if (!failedSet.has(hid) && !mergedSet.has(hid)) {
      mergedSet.add(hid);
      merged.push(hid);
    }
  }
  return buildPinnedMirrorOrder(current, merged, nowMs);
}

/**
 * Host 模式下任何 pin/unpin/pinSet 成功后的统一落盘决策：
 *  - 更新 failedLocalPinIds：已进入 Host 集的移除；显式 unpin 的 id 移除；
 *  - 仍有失败项 → 本地镜像 = 失败项 ∪ Host（禁止 overwrite-losing）；
 *  - 无失败项 → 本地镜像 = Host 完整集。
 * migrated 只由迁移流程置位，这里不擅自置 true。
 */
export function applyHostPinSetResult(order: SessionOrderState, meta: PinSyncMeta, hostIdsIn: string[],
  explicitUnpinnedId: string, nowMs: number): PinApplyResult {
  const hostIds: string[] = normalizePinIdList(hostIdsIn, PIN_SYNC_MAX_IDS);
  const hostSet = new Set<string>();
  for (let i = 0; i < hostIds.length; i++) { hostSet.add(hostIds[i]); }
  const failed: string[] = [];
  const failedSeen = new Set<string>();
  const prevFailed: string[] = normalizePinIdList(meta.failedLocalPinIds, PIN_SYNC_MAX_IDS);
  for (let j = 0; j < prevFailed.length; j++) {
    const id: string = prevFailed[j];
    if (hostSet.has(id) || id === explicitUnpinnedId || failedSeen.has(id)) { continue; }
    failedSeen.add(id);
    failed.push(id);
  }
  const nextMeta: PinSyncMeta = {
    v: PIN_SYNC_VERSION,
    hostCapable: true,
    migrated: meta.migrated === true && failed.length === 0,
    failedLocalPinIds: failed,
    pendingUnpin: meta.pendingUnpin.slice()
  };
  let nextOrder: SessionOrderState;
  if (failed.length > 0) {
    const localOrder: string[] = effectivePinnedIds(order);
    nextOrder = buildMigrationCacheOrder(order, hostIds, failed, localOrder, nowMs);
  } else {
    nextOrder = buildPinnedMirrorOrder(order, hostIds, nowMs);
  }
  return { order: nextOrder, meta: nextMeta, hostIds: hostIds };
}

/** Host 模式完整列表刷新时的 prune：pinned/pinnedOrder 原样保留，只清 normalOrders。 */
export function pruneNormalOrdersKeepingPinned(state: SessionOrderState, knownIds: string[]): SessionOrderState {
  const known = new Set<string>();
  if (Array.isArray(knownIds)) {
    for (let i = 0; i < knownIds.length; i++) {
      const id: string = pinIdOf(knownIds[i]);
      if (id.length > 0) { known.add(id); }
    }
  }
  const pinned: SessionPin[] = [];
  for (let j = 0; j < state.pinned.length; j++) {
    pinned.push({ sessionId: state.pinned[j].sessionId, pinnedAt: state.pinned[j].pinnedAt });
  }
  const normalOrders = new Map<string, string[]>();
  state.normalOrders.forEach((list: string[], key: string) => {
    const filtered: string[] = [];
    for (let k = 0; k < list.length; k++) {
      if (known.has(list[k])) { filtered.push(list[k]); }
    }
    if (filtered.length > 0) { normalOrders.set(key, filtered); }
  });
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: state.pinnedOrder.slice(), normalOrders: normalOrders };
}

/** Host 模式本机隐藏：只从 normalOrders 移除该 id，pinned/pinnedOrder 镜像保留（由 Host 集决定）。 */
export function removeFromNormalOrders(state: SessionOrderState, sessionId: string): SessionOrderState {
  const id: string = pinIdOf(sessionId);
  if (id.length === 0) { return state; }
  const normalOrders = new Map<string, string[]>();
  state.normalOrders.forEach((list: string[], key: string) => {
    const filtered: string[] = [];
    for (let k = 0; k < list.length; k++) {
      if (list[k] !== id) { filtered.push(list[k]); }
    }
    if (filtered.length > 0) { normalOrders.set(key, filtered); }
  });
  return {
    v: SESSION_ORDER_VERSION,
    pinned: state.pinned.slice(),
    pinnedOrder: state.pinnedOrder.slice(),
    normalOrders: normalOrders
  };
}

// ---------------------------------------------------------------------------
// 迁移（首次/后续重试）
// ---------------------------------------------------------------------------

/**
 * 迁移本地置顶到 Host（仅在 pinSet 成功且 migrated=false 时调用）。
 * 待迁移项 = local pinnedOrder 中 Host 未含项 ∪ failedLocalPinIds（去重保序），
 * 按本地顺序「从底到顶」逐个 pin：先钉最旧/最低，最后钉最高 → Host 最近钉住在前与本地一致。
 *  - 成功：Host 返回完整集覆盖工作集；
 *  - not_found / invalid_argument archived：跳过（不保留在缓存/失败队列）；
 *  - 其它失败：保留在 failedLocalPinIds，migrated 保持 false；
 *  - 本轮结束后 failedLocalPinIds 为空 → migrated=true，本地镜像以 Host 集覆盖。
 */
export async function runPinMigration(rpc: PinSyncRpc, currentOrder: SessionOrderState, meta: PinSyncMeta,
  hostIdsIn: string[], nowMs: number): Promise<PinMigrationResult> {
  const hostInitial: string[] = normalizePinIdList(hostIdsIn, PIN_SYNC_MAX_IDS);
  const localOrder: string[] = effectivePinnedIds(currentOrder);
  const failedPrev: string[] = normalizePinIdList(meta.failedLocalPinIds, PIN_SYNC_MAX_IDS);
  const hostSet = new Set<string>();
  for (let h = 0; h < hostInitial.length; h++) { hostSet.add(hostInitial[h]); }
  const candidates: string[] = [];
  const candSet = new Set<string>();
  for (let i = 0; i < localOrder.length; i++) {
    const id: string = localOrder[i];
    if (!hostSet.has(id) && !candSet.has(id)) { candSet.add(id); candidates.push(id); }
  }
  for (let j = 0; j < failedPrev.length; j++) {
    const id2: string = failedPrev[j];
    if (!hostSet.has(id2) && !candSet.has(id2)) { candSet.add(id2); candidates.push(id2); }
  }
  let hostWork: string[] = hostInitial.slice();
  const failedAttempt = new Set<string>();
  const skippedSet = new Set<string>();
  // 从底到顶：candidates 为最近在前 → 逆序遍历。
  for (let k = candidates.length - 1; k >= 0; k--) {
    const id3: string = candidates[k];
    try {
      const returned: string[] = await rpc.pin(id3);
      hostWork = normalizePinIdList(returned, PIN_SYNC_MAX_IDS);
    } catch (e) {
      const err: Error = e as Error;
      if (isPinMigrationSkipError(err)) {
        skippedSet.add(id3);
      } else {
        failedAttempt.add(id3);
      }
    }
  }
  const hostAfterSet = new Set<string>();
  for (let m = 0; m < hostWork.length; m++) { hostAfterSet.add(hostWork[m]); }
  // 失败项按本地顺序（最近在前）保序；已在 Host 集或已跳过的剔除。
  const orderedSource: string[] = normalizePinIdList(localOrder.concat(failedPrev).concat(candidates), PIN_SYNC_MAX_IDS);
  const failedFinal: string[] = [];
  const failedFinalSet = new Set<string>();
  for (let n = 0; n < orderedSource.length; n++) {
    const id4: string = orderedSource[n];
    if (failedAttempt.has(id4) && !hostAfterSet.has(id4) && !skippedSet.has(id4) && !failedFinalSet.has(id4)) {
      failedFinalSet.add(id4);
      failedFinal.push(id4);
    }
  }
  const pending: string[] = normalizePinIdList(meta.pendingUnpin, PIN_SYNC_MAX_IDS);
  if (failedFinal.length === 0) {
    const doneMeta: PinSyncMeta = {
      v: PIN_SYNC_VERSION, hostCapable: true, migrated: true, failedLocalPinIds: [], pendingUnpin: pending
    };
    return {
      meta: doneMeta,
      order: buildPinnedMirrorOrder(currentOrder, hostWork, nowMs),
      hostIds: hostWork,
      skippedIds: Array.from(skippedSet),
      attempted: candidates.length
    };
  }
  const partialMeta: PinSyncMeta = {
    v: PIN_SYNC_VERSION, hostCapable: true, migrated: false,
    failedLocalPinIds: failedFinal, pendingUnpin: pending
  };
  const cacheOrder: SessionOrderState = buildMigrationCacheOrder(currentOrder, hostWork, failedFinal,
    orderedSource, nowMs);
  return {
    meta: partialMeta,
    order: cacheOrder,
    hostIds: hostWork,
    skippedIds: Array.from(skippedSet),
    attempted: candidates.length
  };
}

/**
 * 刷新时重试 pendingUnpin：已不在 Host 集 / unpin 成功 / not_found → 移出队列；
 * 其它失败 → 保留队列。返回最新 Host 集（取每次 unpin 返回的完整集，失败时用上一次已知集）。
 */
export async function retryPendingUnpins(rpc: PinSyncRpc, hostIdsIn: string[],
  pendingIn: string[]): Promise<PendingUnpinResult> {
  let hostWork: string[] = normalizePinIdList(hostIdsIn, PIN_SYNC_MAX_IDS);
  const pending: string[] = normalizePinIdList(pendingIn, PIN_SYNC_MAX_IDS);
  const remaining: string[] = [];
  for (let i = 0; i < pending.length; i++) {
    const id: string = pending[i];
    if (hostWork.indexOf(id) < 0) { continue; }
    try {
      const returned: string[] = await rpc.unpin(id);
      hostWork = normalizePinIdList(returned, PIN_SYNC_MAX_IDS);
    } catch (e) {
      const info: PinErrorInfo = pinErrorInfoOf(e as Error);
      if (info.code === 'not_found') {
        // 已不存在：清理完成，队列移除（Host 集沿用上一次已知结果）。
        continue;
      }
      remaining.push(id);
    }
  }
  return { hostIds: hostWork, pendingUnpin: remaining };
}
