/**
 * DraftStoreLogic：会话输入框草稿记忆纯逻辑（无 UI/存储依赖，可 host 单测）。
 * 依据：docs/消息选择复制与回复引用-需求与设计记录-20261224.md §7.2。
 * 存储格式（Harmony Preferences 字符串键 sessionDraftsV1，v1；与 Android DataStore 键 session_drafts_v1 同构）：
 *   {"v":1,"drafts":[{"sessionId":"...","text":"...","updatedAt":1766...}]}
 * 归一化/上限：
 *  - sessionId 非空且 ≤256；空文本视为删除该条；
 *  - 单条草稿 ≤ 256 KiB UTF-8：超限保留前缀并按 UTF-8 码点边界截断，clamped=true；
 *  - ≤500 个会话；序列化总体 ≤2 MiB；超限按 updatedAt 最旧优先淘汰其它会话（尽量保留刚保存会话）；
 *  - 坏 JSON/字段类型不对逐字段回退，不崩溃。
 */

export const DRAFT_STORE_VERSION: number = 1;
/** Harmony Preferences 字符串键（v1）。 */
export const DRAFT_STORE_PREF_KEY: string = 'sessionDraftsV1';
export const DRAFT_MAX_TEXT_BYTES: number = 256 * 1024;
export const DRAFT_MAX_COUNT: number = 500;
export const DRAFT_MAX_JSON_BYTES: number = 2 * 1024 * 1024;
export const DRAFT_MAX_SESSION_ID_LEN: number = 256;

export interface SessionDraft {
  sessionId: string;
  text: string;
  updatedAt: number;
}

export interface DraftClampResult {
  text: string;
  clamped: boolean;
}

export interface DraftUpsertResult {
  drafts: SessionDraft[];
  clamped: boolean;
}

interface ParsedDraftRoot {
  v?: number;
  drafts?: Object;
}

/** 纯 TS UTF-8 字节计数（与协议 Buffer.byteLength 同口径；代理对 4 字节）。 */
export function draftUtf8ByteLength(text: string): number {
  if (text === null || text === undefined) { return 0; }
  let bytes: number = 0;
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 0x80) {
      bytes += 1;
    } else if (code < 0x800) {
      bytes += 2;
    } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
      const next: number = text.charCodeAt(i + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) {
        bytes += 4;
        i++;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

/**
 * 截取不超过 maxBytes 的 UTF-8 完整码点前缀（不切代理对/多字节字符）。
 * 超出时 clamped=true；未超出返回原文且 clamped=false。
 */
export function clampUtf8Prefix(text: string, maxBytes: number): DraftClampResult {
  if (text === null || text === undefined || text.length === 0) { return { text: '', clamped: false }; }
  const limit: number = maxBytes > 0 ? maxBytes : 0;
  let bytes: number = 0;
  let i: number = 0;
  while (i < text.length) {
    const code: number = text.charCodeAt(i);
    let size: number = 3;
    let step: number = 1;
    if (code < 0x80) {
      size = 1;
    } else if (code < 0x800) {
      size = 2;
    } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
      const next: number = text.charCodeAt(i + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) {
        size = 4;
        step = 2;
      }
    }
    if (bytes + size > limit) { break; }
    bytes += size;
    i += step;
  }
  return { text: text.substring(0, i), clamped: i < text.length };
}

function validSessionId(raw: string): string {
  if (typeof raw !== 'string') { return ''; }
  if (raw.length === 0 || raw.length > DRAFT_MAX_SESSION_ID_LEN) { return ''; }
  return raw;
}

function validUpdatedAt(raw: number): number {
  if (typeof raw !== 'number' || !Number.isFinite(raw) || raw < 0) { return 0; }
  return Math.floor(raw);
}

function draftEntryJson(d: SessionDraft): string {
  const entry: SessionDraft = { sessionId: d.sessionId, text: d.text, updatedAt: d.updatedAt };
  return JSON.stringify(entry);
}

function draftEntryBytes(d: SessionDraft): number {
  return draftUtf8ByteLength(draftEntryJson(d));
}

const DRAFT_JSON_WRAPPER_BYTES: number = draftUtf8ByteLength('{"v":' + String(DRAFT_STORE_VERSION) + ',"drafts":[]}');

/**
 * 序列化 v1：{"v":1,"drafts":[{sessionId,text,updatedAt}]}。
 * 入参应已归一化（upsertDraft/parseDrafts/evictForCaps 的产物）；不改入参。
 */
export function serializeDrafts(drafts: SessionDraft[]): string {
  let body: string = '';
  if (Array.isArray(drafts)) {
    for (let i = 0; i < drafts.length; i++) {
      const d: SessionDraft = drafts[i];
      if (d === null || d === undefined) { continue; }
      const id: string = validSessionId(d.sessionId);
      if (id.length === 0 || typeof d.text !== 'string' || d.text.length === 0) { continue; }
      const entry: SessionDraft = { sessionId: id, text: d.text, updatedAt: validUpdatedAt(d.updatedAt) };
      if (body.length > 0) { body += ','; }
      body += draftEntryJson(entry);
    }
  }
  return '{"v":' + String(DRAFT_STORE_VERSION) + ',"drafts":[' + body + ']}';
}

/**
 * 解析 v1（容错）：空串/坏 JSON/版本不符/null/数组 → []；
 * 逐条逐字段校验：sessionId 非法/非字符串跳过；text 非字符串或空串跳过；updatedAt 非数字回落 0；
 * 单条超 256 KiB 前缀截断；同 id 取 updatedAt 较大者；最后按上限淘汰。
 */
export function parseDrafts(raw: string): SessionDraft[] {
  if (typeof raw !== 'string' || raw.length === 0) { return []; }
  let parsed: ParsedDraftRoot;
  try {
    parsed = JSON.parse(raw) as ParsedDraftRoot;
  } catch (e) {
    return [];
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' || Array.isArray(parsed as Object)) {
    return [];
  }
  if (typeof parsed.v !== 'number' || parsed.v !== DRAFT_STORE_VERSION) { return []; }
  if (!Array.isArray(parsed.drafts)) { return []; }
  const items: Object[] = parsed.drafts as Object[];
  const out: SessionDraft[] = [];
  const idIndex: Map<string, number> = new Map<string, number>();
  for (let i = 0; i < items.length; i++) {
    const rawItem: Object = items[i];
    if (rawItem === null || rawItem === undefined || typeof rawItem !== 'object' || Array.isArray(rawItem)) { continue; }
    const rec: Record<string, Object> = rawItem as Record<string, Object>;
    const idVal: Object = rec['sessionId'];
    if (typeof idVal !== 'string') { continue; }
    const id: string = validSessionId(idVal as string);
    if (id.length === 0) { continue; }
    const textVal: Object = rec['text'];
    if (typeof textVal !== 'string') { continue; }
    const rawText: string = textVal as string;
    if (rawText.length === 0) { continue; }
    const clamped: DraftClampResult = clampUtf8Prefix(rawText, DRAFT_MAX_TEXT_BYTES);
    const atVal: Object = rec['updatedAt'];
    const at: number = typeof atVal === 'number' ? validUpdatedAt(atVal as number) : 0;
    const entry: SessionDraft = { sessionId: id, text: clamped.text, updatedAt: at };
    const existingIndex: number | undefined = idIndex.get(id);
    if (existingIndex !== undefined) {
      if (entry.updatedAt >= out[existingIndex].updatedAt) { out[existingIndex] = entry; }
    } else {
      idIndex.set(id, out.length);
      out.push(entry);
    }
  }
  return evictForCaps(out, '');
}

/** 读取某会话草稿（不存在返回 ''）。 */
export function draftFor(drafts: SessionDraft[], sessionId: string): string {
  const id: string = validSessionId(sessionId);
  if (id.length === 0 || !Array.isArray(drafts)) { return ''; }
  for (let i = 0; i < drafts.length; i++) {
    if (drafts[i].sessionId === id && typeof drafts[i].text === 'string') { return drafts[i].text; }
  }
  return '';
}

/** 删除某会话草稿（不修改入参）。 */
export function removeDraft(drafts: SessionDraft[], sessionId: string): SessionDraft[] {
  const id: string = validSessionId(sessionId);
  const out: SessionDraft[] = [];
  if (!Array.isArray(drafts)) { return out; }
  for (let i = 0; i < drafts.length; i++) {
    if (id.length > 0 && drafts[i].sessionId === id) { continue; }
    out.push(drafts[i]);
  }
  return out;
}

/**
 * 比对后清除（compare-and-clear）：草稿仍等于 text 才删除该条；不匹配/不存在则保留。
 * 不修改入参。
 */
export function clearIfMatches(drafts: SessionDraft[], sessionId: string, text: string): SessionDraft[] {
  const id: string = validSessionId(sessionId);
  const out: SessionDraft[] = [];
  if (!Array.isArray(drafts)) { return out; }
  for (let i = 0; i < drafts.length; i++) {
    const d: SessionDraft = drafts[i];
    if (id.length > 0 && d.sessionId === id && d.text === text) { continue; }
    out.push(d);
  }
  return out;
}

/**
 * 按上限淘汰：≤500 个会话且序列化 JSON ≤2 MiB。
 * 超限时按 updatedAt 最旧优先淘汰其它会话（不等于 keepSessionId 的项）；
 * 若淘汰完其它会话仍超限，再淘汰 keep 本身（保守满足硬上限）。不修改入参。
 */
export function evictForCaps(drafts: SessionDraft[], keepSessionId: string = ''): SessionDraft[] {
  if (!Array.isArray(drafts) || drafts.length === 0) { return []; }
  const sizes: number[] = [];
  let totalBytes: number = DRAFT_JSON_WRAPPER_BYTES;
  for (let i = 0; i < drafts.length; i++) {
    const size: number = draftEntryBytes(drafts[i]);
    sizes.push(size);
    totalBytes += size;
    if (i > 0) { totalBytes += 1; } // 逗号
  }
  const removed: boolean[] = [];
  for (let i = 0; i < drafts.length; i++) { removed.push(false); }
  let count: number = drafts.length;
  while (count > DRAFT_MAX_COUNT || totalBytes > DRAFT_MAX_JSON_BYTES) {
    let pick: number = -1;
    for (let i = 0; i < drafts.length; i++) {
      if (removed[i] || drafts[i].sessionId === keepSessionId) { continue; }
      if (pick < 0) { pick = i; continue; }
      const a: number = drafts[i].updatedAt;
      const b: number = drafts[pick].updatedAt;
      if (a < b || (a === b && i < pick)) { pick = i; }
    }
    if (pick < 0) {
      for (let j = 0; j < drafts.length; j++) {
        if (removed[j]) { continue; }
        if (pick < 0) { pick = j; continue; }
        if (drafts[j].updatedAt < drafts[pick].updatedAt) { pick = j; }
      }
      if (pick < 0) { break; }
    }
    removed[pick] = true;
    count--;
    totalBytes -= sizes[pick] + (count > 0 ? 1 : 0);
  }
  const out: SessionDraft[] = [];
  for (let k = 0; k < drafts.length; k++) {
    if (!removed[k]) { out.push(drafts[k]); }
  }
  return out;
}

/**
 * 写入/更新一条草稿：空文本视为删除；非空则按 256 KiB 前缀截断（clamped 标记），
 * 更新 updatedAt=nowMs 并按上限淘汰（keepSessionId 尽量保留）。不修改入参。
 */
export function upsertDraft(drafts: SessionDraft[], sessionId: string, text: string, nowMs: number): DraftUpsertResult {
  const id: string = validSessionId(sessionId);
  const base: SessionDraft[] = Array.isArray(drafts) ? drafts : [];
  if (id.length === 0) { return { drafts: base.slice(), clamped: false }; }
  if (typeof text !== 'string' || text.length === 0) {
    return { drafts: removeDraft(base, id), clamped: false };
  }
  const clamped: DraftClampResult = clampUtf8Prefix(text, DRAFT_MAX_TEXT_BYTES);
  const at: number = validUpdatedAt(nowMs);
  const next: SessionDraft[] = [];
  let replaced: boolean = false;
  for (let i = 0; i < base.length; i++) {
    const d: SessionDraft = base[i];
    if (d.sessionId === id) {
      if (!replaced) {
        next.push({ sessionId: id, text: clamped.text, updatedAt: at });
        replaced = true;
      }
    } else {
      next.push(d);
    }
  }
  if (!replaced) {
    next.push({ sessionId: id, text: clamped.text, updatedAt: at });
  }
  return { drafts: evictForCaps(next, id), clamped: clamped.clamped };
}
