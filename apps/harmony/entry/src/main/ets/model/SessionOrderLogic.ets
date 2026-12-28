/**
 * SessionOrderLogic：会话列表「拖拽排序 + 左滑置顶」纯逻辑模型（无 UI/存储依赖，可 host 单测）。
 *
 * 依据（唯一权威设计）：
 *   DshMobile/docs/会话列表拖拽排序与左滑置顶-需求与设计记录-20261224.md §2.5 / §3
 * 持久化格式（Preferences 字符串键 sessionPinOrderV1，v1；与 Android DataStore 键 session_pin_order_v1 同构）：
 *   { "v":1, "pinned":[{sessionId,pinnedAt}], "pinnedOrder":[id...], "normalOrders":{groupKey:[id...]} }
 * 语义要点：
 *  - 最后置顶最高：pin 时 pinned 头插（pinnedAt=nowMs）、pinnedOrder 头插；
 *  - 已置顶再置顶为 no-op（不更新时间、不改顺序）；
 *  - 取消置顶：移出 pinned/pinnedOrder；普通顺序记录中已有位置则保持，否则该组头插；
 *  - 归档/改名不动记录（按 sessionId 关联）；删除由 removeSessionFromOrder 即时清理；
 *  - 解析容错：坏 JSON / 版本不符 / 字段类型不符 → 逐字段安全回退为空；
 *  - 归一化上限：id 长度 ≤256、pinned ≤1000（与协议/Host pinSet 上限对齐）、各顺序列表 ≤2000、序列化 ≤64KB（超限丢弃尾部）。
 */

export const SESSION_ORDER_VERSION: number = 1;
/** Harmony Preferences 键（v1）。 */
export const SESSION_ORDER_PREF_KEY: string = 'sessionPinOrderV1';
export const SESSION_ORDER_MAX_PINNED: number = 1000;
export const SESSION_ORDER_MAX_LIST: number = 2000;
export const SESSION_ORDER_MAX_ID_LEN: number = 256;
export const SESSION_ORDER_MAX_GROUP_KEY_LEN: number = 512;
export const SESSION_ORDER_MAX_JSON_BYTES: number = 65536;
export const SESSION_ORDER_GROUP_UNGROUPED: string = 'ungrouped';

export interface SessionPin {
  sessionId: string;
  pinnedAt: number;
}

export interface SessionOrderState {
  v: number;
  pinned: SessionPin[];
  pinnedOrder: string[];
  normalOrders: Map<string, string[]>;
}

interface ParsedOrder {
  v?: number;
  pinned?: Object;
  pinnedOrder?: Object;
  normalOrders?: Object;
}

export function emptyOrderState(): SessionOrderState {
  return { v: SESSION_ORDER_VERSION, pinned: [], pinnedOrder: [], normalOrders: new Map<string, string[]>() };
}

// ---------------------------------------------------------------------------
// 归一化辅助（内部）
// ---------------------------------------------------------------------------

function validId(raw: string): string {
  if (typeof raw !== 'string') { return ''; }
  const id: string = raw.trim();
  if (id.length === 0 || id.length > SESSION_ORDER_MAX_ID_LEN) { return ''; }
  return id;
}

function validGroupKey(raw: string): string {
  if (typeof raw !== 'string') { return ''; }
  const key: string = raw.trim();
  if (key.length === 0 || key.length > SESSION_ORDER_MAX_GROUP_KEY_LEN) { return ''; }
  return key;
}

function normalizeIdList(raw: string[], max: number): string[] {
  const out: string[] = [];
  if (!Array.isArray(raw)) { return out; }
  const seen = new Set<string>();
  for (let i = 0; i < raw.length && out.length < max; i++) {
    const id: string = validId(raw[i]);
    if (id.length === 0 || seen.has(id)) { continue; }
    seen.add(id);
    out.push(id);
  }
  return out;
}

function normalizePinned(raw: SessionPin[], max: number): SessionPin[] {
  const out: SessionPin[] = [];
  if (!Array.isArray(raw)) { return out; }
  const seen = new Set<string>();
  for (let i = 0; i < raw.length && out.length < max; i++) {
    const p: SessionPin = raw[i];
    if (p === null || p === undefined || typeof p !== 'object') { continue; }
    const id: string = validId(p.sessionId);
    if (id.length === 0 || seen.has(id)) { continue; }
    seen.add(id);
    const atRaw: number = p.pinnedAt;
    // 对齐 Android：pinnedAt 缺失/非数字（非法）的 pinned 项直接丢弃。
    if (typeof atRaw !== 'number' || !Number.isFinite(atRaw)) { continue; }
    out.push({ sessionId: id, pinnedAt: Math.floor(atRaw) });
  }
  return out;
}

function cloneNormalMap(src: Map<string, string[]>): Map<string, string[]> {
  const out = new Map<string, string[]>();
  src.forEach((list: string[], key: string) => {
    out.set(key, list.slice());
  });
  return out;
}

function normalizeNormalMap(src: Map<string, string[]>): Map<string, string[]> {
  const out = new Map<string, string[]>();
  if (src === null || src === undefined) { return out; }
  src.forEach((list: string[], rawKey: string) => {
    const key: string = validGroupKey(rawKey);
    if (key.length === 0 || out.has(key)) { return; }
    const ids: string[] = normalizeIdList(list, SESSION_ORDER_MAX_LIST);
    if (ids.length > 0) { out.set(key, ids); }
  });
  return out;
}

function hasId(list: string[], id: string): boolean {
  for (let i = 0; i < list.length; i++) {
    if (list[i] === id) { return true; }
  }
  return false;
}

function sameIds(a: string[], b: string[]): boolean {
  if (a.length !== b.length) { return false; }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) { return false; }
  }
  return true;
}

function samePinList(a: SessionPin[], b: SessionPin[]): boolean {
  if (a.length !== b.length) { return false; }
  for (let i = 0; i < a.length; i++) {
    if (a[i].sessionId !== b[i].sessionId || a[i].pinnedAt !== b[i].pinnedAt) { return false; }
  }
  return true;
}

/** 规范化整个状态（去重/去空/上限/一致性）；不修改入参。 */
export function normalizeOrderState(state: SessionOrderState): SessionOrderState {
  if (state === null || state === undefined) { return emptyOrderState(); }
  const pinned: SessionPin[] = normalizePinned(state.pinned, SESSION_ORDER_MAX_PINNED);
  const pinSet = new Set<string>();
  for (let i = 0; i < pinned.length; i++) { pinSet.add(pinned[i].sessionId); }
  const rawOrder: string[] = normalizeIdList(state.pinnedOrder, SESSION_ORDER_MAX_PINNED);
  const pinnedOrder: string[] = [];
  for (let j = 0; j < rawOrder.length; j++) {
    if (pinSet.has(rawOrder[j])) { pinnedOrder.push(rawOrder[j]); }
  }
  const normalOrders: Map<string, string[]> = normalizeNormalMap(state.normalOrders);
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: pinnedOrder, normalOrders: normalOrders };
}

// ---------------------------------------------------------------------------
// 置顶 / 取消置顶 / 删除 / 清理
// ---------------------------------------------------------------------------

export function isPinned(state: SessionOrderState, sessionId: string): boolean {
  const id: string = validId(sessionId);
  if (id.length === 0 || state === null || state === undefined) { return false; }
  for (let i = 0; i < state.pinned.length; i++) {
    if (state.pinned[i].sessionId === id) { return true; }
  }
  return false;
}

/** 置顶：未置顶 → pinned 头插（pinnedAt=nowMs）+ pinnedOrder 头插；已置顶 → 原样返回（no-op）。 */
export function pinSession(state: SessionOrderState, sessionId: string, nowMs: number): SessionOrderState {
  const id: string = validId(sessionId);
  if (id.length === 0 || state === null || state === undefined) { return state; }
  if (isPinned(state, id)) { return state; }
  let at: number = 0;
  if (typeof nowMs === 'number' && Number.isFinite(nowMs) && nowMs >= 0) { at = Math.floor(nowMs); }
  // 达上限 1000 时新置顶仍头插并丢弃最旧尾项（而非 no-op）。
  const pinned: SessionPin[] = [{ sessionId: id, pinnedAt: at }];
  for (let i = 0; i < state.pinned.length && pinned.length < SESSION_ORDER_MAX_PINNED; i++) {
    pinned.push({ sessionId: state.pinned[i].sessionId, pinnedAt: state.pinned[i].pinnedAt });
  }
  const retained = new Set<string>();
  for (let r = 0; r < pinned.length; r++) { retained.add(pinned[r].sessionId); }
  const orderRaw: string[] = [id];
  for (let j = 0; j < state.pinnedOrder.length; j++) {
    if (state.pinnedOrder[j] !== id) { orderRaw.push(state.pinnedOrder[j]); }
  }
  const pinnedOrder: string[] = [];
  const emitted = new Set<string>();
  for (let k = 0; k < orderRaw.length && pinnedOrder.length < SESSION_ORDER_MAX_PINNED; k++) {
    const oid: string = validId(orderRaw[k]);
    if (oid.length > 0 && retained.has(oid) && !emitted.has(oid)) {
      emitted.add(oid);
      pinnedOrder.push(oid);
    }
  }
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: pinnedOrder, normalOrders: cloneNormalMap(state.normalOrders) };
}

/**
 * 取消置顶：移出 pinned/pinnedOrder；回到 groupKey 对应的普通区。
 * 若 normalOrders[groupKey] 已含该 id → 保持原位；否则头插（组内顶部）。
 */
export function unpinSession(state: SessionOrderState, sessionId: string, groupKey: string): SessionOrderState {
  const id: string = validId(sessionId);
  if (id.length === 0 || state === null || state === undefined || !isPinned(state, id)) { return state; }
  const pinned: SessionPin[] = [];
  for (let i = 0; i < state.pinned.length; i++) {
    if (state.pinned[i].sessionId !== id) {
      pinned.push({ sessionId: state.pinned[i].sessionId, pinnedAt: state.pinned[i].pinnedAt });
    }
  }
  const pinnedOrder: string[] = [];
  for (let j = 0; j < state.pinnedOrder.length; j++) {
    if (state.pinnedOrder[j] !== id) { pinnedOrder.push(state.pinnedOrder[j]); }
  }
  const normalOrders: Map<string, string[]> = cloneNormalMap(state.normalOrders);
  const key: string = validGroupKey(groupKey);
  if (key.length > 0) {
    const existing: string[] | undefined = normalOrders.get(key);
    const cur: string[] = existing !== undefined ? existing : [];
    if (!hasId(cur, id)) {
      const nextRaw: string[] = [id];
      for (let k = 0; k < cur.length; k++) { nextRaw.push(cur[k]); }
      const next: string[] = normalizeIdList(nextRaw, SESSION_ORDER_MAX_LIST);
      normalOrders.set(key, next);
    }
  }
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: pinnedOrder, normalOrders: normalOrders };
}

/** 删除（本机隐藏）即时清理：从 pinned、pinnedOrder 与所有 normalOrders 中清除该 id。 */
export function removeSessionFromOrder(state: SessionOrderState, sessionId: string): SessionOrderState {
  const id: string = validId(sessionId);
  if (id.length === 0 || state === null || state === undefined) { return state; }
  let touched: boolean = isPinned(state, id) || hasId(state.pinnedOrder, id);
  if (!touched) {
    state.normalOrders.forEach((list: string[]) => {
      if (hasId(list, id)) { touched = true; }
    });
  }
  if (!touched) { return state; }
  const pinned: SessionPin[] = [];
  for (let i = 0; i < state.pinned.length; i++) {
    if (state.pinned[i].sessionId !== id) {
      pinned.push({ sessionId: state.pinned[i].sessionId, pinnedAt: state.pinned[i].pinnedAt });
    }
  }
  const pinnedOrder: string[] = [];
  for (let j = 0; j < state.pinnedOrder.length; j++) {
    if (state.pinnedOrder[j] !== id) { pinnedOrder.push(state.pinnedOrder[j]); }
  }
  const normalOrders = new Map<string, string[]>();
  state.normalOrders.forEach((list: string[], key: string) => {
    const filtered: string[] = [];
    for (let k = 0; k < list.length; k++) {
      if (list[k] !== id) { filtered.push(list[k]); }
    }
    if (filtered.length > 0) { normalOrders.set(key, filtered); }
  });
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: pinnedOrder, normalOrders: normalOrders };
}

/** 完整列表加载成功后的清理：仅保留 knownIds 中存在的记录（去空组键）。 */
export function pruneOrderState(state: SessionOrderState, knownIds: string[]): SessionOrderState {
  if (state === null || state === undefined) { return emptyOrderState(); }
  const known = new Set<string>();
  if (Array.isArray(knownIds)) {
    for (let i = 0; i < knownIds.length; i++) {
      const id: string = validId(knownIds[i]);
      if (id.length > 0) { known.add(id); }
    }
  }
  const pinned: SessionPin[] = [];
  for (let j = 0; j < state.pinned.length; j++) {
    if (known.has(state.pinned[j].sessionId)) {
      pinned.push({ sessionId: state.pinned[j].sessionId, pinnedAt: state.pinned[j].pinnedAt });
    }
  }
  const pinnedOrder: string[] = [];
  for (let k = 0; k < state.pinnedOrder.length; k++) {
    if (known.has(state.pinnedOrder[k])) { pinnedOrder.push(state.pinnedOrder[k]); }
  }
  const normalOrders = new Map<string, string[]>();
  state.normalOrders.forEach((list: string[], key: string) => {
    const filtered: string[] = [];
    for (let m = 0; m < list.length; m++) {
      if (known.has(list[m])) { filtered.push(list[m]); }
    }
    if (filtered.length > 0) { normalOrders.set(key, filtered); }
  });
  let changed: boolean = !samePinList(pinned, state.pinned) || !sameIds(pinnedOrder, state.pinnedOrder);
  if (!changed) {
    const beforeKeys: string[] = Array.from(state.normalOrders.keys());
    const afterKeys: string[] = Array.from(normalOrders.keys());
    if (beforeKeys.length !== afterKeys.length) {
      changed = true;
    } else {
      for (let n = 0; n < beforeKeys.length; n++) {
        const before: string[] | undefined = state.normalOrders.get(beforeKeys[n]);
        const after: string[] | undefined = normalOrders.get(beforeKeys[n]);
        if (before === undefined || after === undefined || !sameIds(before, after)) { changed = true; break; }
      }
    }
  }
  if (!changed) { return state; }
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: pinnedOrder, normalOrders: normalOrders };
}

// ---------------------------------------------------------------------------
// 重排（完整顺序 / 可见子集合并）
// ---------------------------------------------------------------------------

function isUniqueIdList(ids: string[]): boolean {
  if (!Array.isArray(ids)) { return false; }
  const seen = new Set<string>();
  for (let i = 0; i < ids.length; i++) {
    const id: string = validId(ids[i]);
    if (id.length === 0 || seen.has(id)) { return false; }
    seen.add(id);
  }
  return true;
}

/**
 * 置顶区重排：orderedIds 必须是当前 pinned 集合的完整合法排列（未知 id/重复/缺项/超长 → 原样返回）。
 */
export function reorderPinned(state: SessionOrderState, orderedIds: string[]): SessionOrderState {
  if (state === null || state === undefined || !Array.isArray(orderedIds)) { return state; }
  if (orderedIds.length !== state.pinned.length) { return state; }
  if (!isUniqueIdList(orderedIds)) { return state; }
  const pinSet = new Set<string>();
  for (let i = 0; i < state.pinned.length; i++) { pinSet.add(state.pinned[i].sessionId); }
  const pinnedOrder: string[] = [];
  for (let j = 0; j < orderedIds.length; j++) {
    const id: string = validId(orderedIds[j]);
    if (!pinSet.has(id)) { return state; }
    pinnedOrder.push(id);
  }
  const pinned: SessionPin[] = [];
  for (let k = 0; k < state.pinned.length; k++) {
    pinned.push({ sessionId: state.pinned[k].sessionId, pinnedAt: state.pinned[k].pinnedAt });
  }
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: pinnedOrder, normalOrders: cloneNormalMap(state.normalOrders) };
}

/**
 * 普通组重排（对齐 Android）：orderedIds 必须是 normalOrders[groupKey] 既有记录的完整合法排列
 * （无既有记录 / 缺项 / 未知 id / 重复 / 非法 → 原样返回，绝不截断既有记录）。
 * 首次为某组建序或合并新会话由调用方（AppStore.reorderNormal）先用完整基准 seed 记录。
 */
export function reorderNormal(state: SessionOrderState, groupKey: string, orderedIds: string[]): SessionOrderState {
  const key: string = validGroupKey(groupKey);
  if (key.length === 0 || state === null || state === undefined || !Array.isArray(orderedIds)) { return state; }
  const current: string[] | undefined = state.normalOrders.get(key);
  if (current === undefined || current.length === 0) { return state; }
  const currentSet = new Set<string>();
  for (let c = 0; c < current.length; c++) {
    const cid: string = validId(current[c]);
    if (cid.length > 0) { currentSet.add(cid); }
  }
  if (currentSet.size !== current.length) { return state; }
  if (orderedIds.length !== current.length || !isUniqueIdList(orderedIds)) { return state; }
  const next: string[] = [];
  const seenNext = new Set<string>();
  for (let i = 0; i < orderedIds.length; i++) {
    const id: string = validId(orderedIds[i]);
    if (id.length === 0 || !currentSet.has(id) || seenNext.has(id)) { return state; }
    seenNext.add(id);
    next.push(id);
  }
  if (next.length !== currentSet.size || next.length > SESSION_ORDER_MAX_LIST) { return state; }
  const normalOrders: Map<string, string[]> = cloneNormalMap(state.normalOrders);
  normalOrders.set(key, next);
  const pinned: SessionPin[] = [];
  for (let j = 0; j < state.pinned.length; j++) {
    pinned.push({ sessionId: state.pinned[j].sessionId, pinnedAt: state.pinned[j].pinnedAt });
  }
  return { v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: state.pinnedOrder.slice(), normalOrders: normalOrders };
}

function isPermutation(visibleIds: string[], newVisibleOrder: string[]): boolean {
  if (!Array.isArray(visibleIds) || !Array.isArray(newVisibleOrder)) { return false; }
  if (visibleIds.length !== newVisibleOrder.length) { return false; }
  const seen = new Set<string>();
  for (let i = 0; i < visibleIds.length; i++) {
    const id: string = visibleIds[i];
    if (typeof id !== 'string' || id.length === 0 || seen.has(id)) { return false; }
    seen.add(id);
  }
  const seenNew = new Set<string>();
  for (let j = 0; j < newVisibleOrder.length; j++) {
    const id2: string = newVisibleOrder[j];
    if (typeof id2 !== 'string' || id2.length === 0 || seenNew.has(id2) || !seen.has(id2)) { return false; }
    seenNew.add(id2);
  }
  return true;
}

/**
 * §3.3 可见子集重排：把 newVisibleOrder（visibleIds 的排列）合入 currentFullOrder。
 * - 非法输入（非排列/坏数组）→ 返回原序副本；
 * - visibleIds 在 currentFullOrder 中占的位置（升序）依次替换为 newVisibleOrder 中存在于完整序的项；
 * - currentFullOrder 中不存在的 newVisibleOrder 项按新顺序追加到尾部；不在 visibleIds 中的条目位置不动。
 */
export function applyLocalReorder(currentFullOrder: string[], visibleIds: string[], newVisibleOrder: string[]): string[] {
  const base: string[] = Array.isArray(currentFullOrder) ? currentFullOrder.slice() : [];
  if (!isPermutation(visibleIds, newVisibleOrder)) { return base; }
  const visibleSet = new Set<string>();
  for (let i = 0; i < visibleIds.length; i++) { visibleSet.add(visibleIds[i]); }
  const fullSet = new Set<string>();
  for (let j = 0; j < base.length; j++) { fullSet.add(base[j]); }
  const positions: number[] = [];
  for (let k = 0; k < base.length; k++) {
    if (visibleSet.has(base[k])) { positions.push(k); }
  }
  const present: string[] = [];
  const missing: string[] = [];
  for (let m = 0; m < newVisibleOrder.length; m++) {
    if (fullSet.has(newVisibleOrder[m])) { present.push(newVisibleOrder[m]); } else { missing.push(newVisibleOrder[m]); }
  }
  const out: string[] = base.slice();
  for (let p = 0; p < positions.length && p < present.length; p++) {
    out[positions[p]] = present[p];
  }
  for (let q = 0; q < missing.length; q++) { out.push(missing[q]); }
  return out;
}

// ---------------------------------------------------------------------------
// 渲染辅助
// ---------------------------------------------------------------------------

/** 有效置顶顺序：pinnedOrder 中仍置顶的 id（保序）→ 其余置顶 id 按 pinnedAt 降序（稳定：同值保持 pinned 数组序）。 */
export function effectivePinnedIds(state: SessionOrderState): string[] {
  const out: string[] = [];
  if (state === null || state === undefined) { return out; }
  const atById = new Map<string, number>();
  const pins: SessionPin[] = [];
  for (let i = 0; i < state.pinned.length; i++) {
    const p: SessionPin = state.pinned[i];
    const id: string = validId(p.sessionId);
    if (id.length === 0 || atById.has(id)) { continue; }
    let at: number = 0;
    if (typeof p.pinnedAt === 'number' && Number.isFinite(p.pinnedAt) && p.pinnedAt >= 0) { at = Math.floor(p.pinnedAt); }
    atById.set(id, at);
    pins.push({ sessionId: id, pinnedAt: at });
  }
  const emitted = new Set<string>();
  for (let j = 0; j < state.pinnedOrder.length; j++) {
    const id: string = validId(state.pinnedOrder[j]);
    if (id.length > 0 && atById.has(id) && !emitted.has(id)) {
      emitted.add(id);
      out.push(id);
    }
  }
  const remaining: SessionPin[] = [];
  for (let k = 0; k < pins.length; k++) {
    if (!emitted.has(pins[k].sessionId)) { remaining.push(pins[k]); }
  }
  // 稳定插入排序：pinnedAt 降序，同值保持原序。
  for (let a = 1; a < remaining.length; a++) {
    const cur: SessionPin = remaining[a];
    let b: number = a - 1;
    while (b >= 0 && remaining[b].pinnedAt < cur.pinnedAt) {
      remaining[b + 1] = remaining[b];
      b--;
    }
    remaining[b + 1] = cur;
  }
  for (let r = 0; r < remaining.length; r++) { out.push(remaining[r].sessionId); }
  return out;
}

/** 有效分组顺序：normalOrders[groupKey] 中存在于该组的 id（保序）→ 其余按网关/默认顺序。 */
export function effectiveGroupIds(state: SessionOrderState, groupKey: string, gatewayOrderIds: string[]): string[] {
  const out: string[] = [];
  const gatewaySet = new Set<string>();
  if (Array.isArray(gatewayOrderIds)) {
    for (let i = 0; i < gatewayOrderIds.length; i++) {
      const id: string = validId(gatewayOrderIds[i]);
      if (id.length > 0) { gatewaySet.add(id); }
    }
  }
  const emitted = new Set<string>();
  if (state !== null && state !== undefined) {
    const key: string = validGroupKey(groupKey);
    const recorded: string[] | undefined = key.length > 0 ? state.normalOrders.get(key) : undefined;
    if (recorded !== undefined) {
      for (let j = 0; j < recorded.length; j++) {
        const id: string = validId(recorded[j]);
        if (id.length > 0 && gatewaySet.has(id) && !emitted.has(id)) {
          emitted.add(id);
          out.push(id);
        }
      }
    }
  }
  if (Array.isArray(gatewayOrderIds)) {
    for (let k = 0; k < gatewayOrderIds.length; k++) {
      const id: string = validId(gatewayOrderIds[k]);
      if (id.length > 0 && !emitted.has(id)) {
        emitted.add(id);
        out.push(id);
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 序列化 / 解析（容错 + 上限）
// ---------------------------------------------------------------------------

function serializeRaw(state: SessionOrderState): string {
  let normalJson: string = '{';
  const keys: string[] = Array.from(state.normalOrders.keys());
  for (let i = 0; i < keys.length; i++) {
    const list: string[] | undefined = state.normalOrders.get(keys[i]);
    if (list === undefined || list.length === 0) { continue; }
    if (normalJson.length > 1) { normalJson += ','; }
    normalJson += JSON.stringify(keys[i]) + ':' + JSON.stringify(list);
  }
  normalJson += '}';
  return '{"v":' + String(SESSION_ORDER_VERSION) + ',"pinned":' + JSON.stringify(state.pinned)
    + ',"pinnedOrder":' + JSON.stringify(state.pinnedOrder) + ',"normalOrders":' + normalJson + '}';
}

/** UTF-8 字节数（用于 64KB 上限判定；不依赖 TextEncoder）。 */
export function sessionOrderUtf8Bytes(text: string): number {
  let bytes: number = 0;
  let i: number = 0;
  while (i < text.length) {
    const code: number = text.charCodeAt(i);
    if (code < 0x80) { bytes += 1; i += 1; }
    else if (code < 0x800) { bytes += 2; i += 1; }
    else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
      const next: number = text.charCodeAt(i + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) { bytes += 4; i += 2; } else { bytes += 3; i += 1; }
    } else { bytes += 3; i += 1; }
  }
  return bytes;
}

/** 超 64KB 时对齐 Android：从「最长列表」尾部丢一项（平局按 pinned → pinnedOrder → normal 先者优先）；无可丢 → false。 */
function dropTail(state: SessionOrderState): boolean {
  let normalKey: string = '';
  let normalSize: number = 0;
  const keys: string[] = Array.from(state.normalOrders.keys());
  for (let i = 0; i < keys.length; i++) {
    const list: string[] | undefined = state.normalOrders.get(keys[i]);
    if (list !== undefined && list.length > normalSize) {
      normalSize = list.length;
      normalKey = keys[i];
    }
  }
  let best: string = '';
  let bestSize: number = 0;
  if (state.pinned.length > bestSize) { best = 'pinned'; bestSize = state.pinned.length; }
  if (state.pinnedOrder.length > bestSize) { best = 'pinnedOrder'; bestSize = state.pinnedOrder.length; }
  if (normalSize > bestSize) { best = 'normal'; bestSize = normalSize; }
  if (bestSize === 0) { return false; }
  if (best === 'pinned') {
    state.pinned.pop();
    const pinnedIds = new Set<string>();
    for (let p = 0; p < state.pinned.length; p++) { pinnedIds.add(state.pinned[p].sessionId); }
    const keptOrder: string[] = [];
    for (let o = 0; o < state.pinnedOrder.length; o++) {
      if (pinnedIds.has(state.pinnedOrder[o])) { keptOrder.push(state.pinnedOrder[o]); }
    }
    state.pinnedOrder = keptOrder;
  } else if (best === 'pinnedOrder') {
    state.pinnedOrder.pop();
  } else {
    const list: string[] | undefined = state.normalOrders.get(normalKey);
    if (list === undefined || list.length === 0) { return false; }
    list.pop();
    if (list.length === 0) { state.normalOrders.delete(normalKey); }
  }
  return true;
}

/** 归一化 + 按序列化 64KB 上限丢弃尾部（对齐 Android 的「最长列表」策略），返回可直接持久化的状态。 */
function fitOrderState(input: SessionOrderState): SessionOrderState {
  const state: SessionOrderState = normalizeOrderState(input);
  let json: string = serializeRaw(state);
  while (sessionOrderUtf8Bytes(json) > SESSION_ORDER_MAX_JSON_BYTES) {
    if (!dropTail(state)) { break; }
    json = serializeRaw(state);
  }
  return state;
}

/** 序列化（归一化 + 上限裁剪后输出 v1 JSON；不超过 64KB UTF-8）。 */
export function serializeOrderState(state: SessionOrderState): string {
  return serializeRaw(fitOrderState(state));
}

/**
 * 容错解析：坏 JSON / 版本不符 / 字段类型不符 → 逐字段安全回退为空；
 * 归一化去重/去空/上限，并在序列化超过 64KB 时丢弃尾部。
 */
export function parseOrderState(raw: string): SessionOrderState {
  if (typeof raw !== 'string' || raw.length === 0) { return emptyOrderState(); }
  let parsed: ParsedOrder;
  try {
    parsed = JSON.parse(raw) as ParsedOrder;
  } catch (e) {
    return emptyOrderState();
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' || Array.isArray(parsed as Object)) {
    return emptyOrderState();
  }
  if (typeof parsed.v !== 'number' || parsed.v !== SESSION_ORDER_VERSION) { return emptyOrderState(); }
  const pinned: SessionPin[] = Array.isArray(parsed.pinned)
    ? normalizePinned(parsed.pinned as SessionPin[], SESSION_ORDER_MAX_PINNED) : [];
  const pinnedOrder: string[] = Array.isArray(parsed.pinnedOrder)
    ? normalizeIdList(parsed.pinnedOrder as string[], SESSION_ORDER_MAX_PINNED) : [];
  const normalOrders = new Map<string, string[]>();
  if (parsed.normalOrders !== null && parsed.normalOrders !== undefined
    && typeof parsed.normalOrders === 'object' && !Array.isArray(parsed.normalOrders as Object)) {
    const rawNormal: Record<string, Object> = parsed.normalOrders as Record<string, Object>;
    const keys: string[] = Object.keys(rawNormal);
    for (let i = 0; i < keys.length; i++) {
      const key: string = validGroupKey(keys[i]);
      if (key.length === 0 || normalOrders.has(key)) { continue; }
      const val: Object = rawNormal[keys[i]];
      if (!Array.isArray(val)) { continue; }
      const ids: string[] = normalizeIdList(val as string[], SESSION_ORDER_MAX_LIST);
      if (ids.length > 0) { normalOrders.set(key, ids); }
    }
  }
  return fitOrderState({ v: SESSION_ORDER_VERSION, pinned: pinned, pinnedOrder: pinnedOrder, normalOrders: normalOrders });
}
