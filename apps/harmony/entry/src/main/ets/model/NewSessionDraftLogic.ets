/**
 * NewSessionDraftLogic：新建会话「未提交输入」本地持久化草稿（0.3.2 P0；独立 Preferences 键 newSessionDraftV1）。
 *  - 不绑定任何既有 server sessionId；按 scope（设备/账号维度 deviceId，缺省 'local'）隔离，不跨账号串内容；
 *  - 空/仅空白不产生草稿；序列化 v1：{"v":1,"scope":...,"text":...,"updatedAt":...}；
 *  - 首次发送成功创建后由 AppStore 清空本键；创建/发送失败保留输入（可重试，不重复 create）。
 * 无 UI/存储/网络依赖，可 host 单测。
 */
export const NEW_SESSION_DRAFT_KEY: string = 'newSessionDraftV1';
export const NEW_SESSION_DRAFT_VERSION: number = 1;
export const NEW_SESSION_DRAFT_MAX_BYTES: number = 256 * 1024;

export interface NewSessionDraft {
  scope: string;
  text: string;
  updatedAt: number;
}

/**
 * 0.3.3 P1 合并 Minor4：scope 对齐 Android = deviceId|hostFingerprint（避免仅 deviceId 在同一设备重配不同 host/账号时
 * 串草稿）；两者均空时回落 'local'。空组分保留分隔符（'dev|' / '|host'）以保证区分度。
 */
export function newDraftScopeOf(deviceId: string, hostFingerprint: string = ''): string {
  const d: string = typeof deviceId === 'string' ? deviceId : '';
  const h: string = typeof hostFingerprint === 'string' ? hostFingerprint : '';
  if (d.length === 0 && h.length === 0) { return 'local'; }
  return d + '|' + h;
}

/** 旧版（冻结 P0 b75d3c20 及之前）scope 仅 deviceId（缺省 local）；仅用于兼容迁移读取。 */
export function newDraftLegacyScopeOf(deviceId: string): string {
  return typeof deviceId === 'string' && deviceId.length > 0 ? deviceId : 'local';
}

/**
 * 兼容迁移：把已持久化的草稿归一到当前 scope（deviceId|hostFingerprint）：
 *  - 已是当前 scope → 原样返回（不丢草稿）；
 *  - 旧版 scope（仅 deviceId 且等于 legacyScope）→ 提升为新 scope（保留文本/updatedAt；不丢失现有草稿）；
 *  - 其它 scope（不同设备/账号/host，含已是 'deviceId|hostFingerprint' 但 host 不匹配）→ null（绝不跨账号/跨 host 串内容）。
 */
export function migrateNewSessionDraft(draft: NewSessionDraft | null, scope: string,
  legacyScope: string = ''): NewSessionDraft | null {
  if (draft === null || draft === undefined) { return null; }
  if (draft.text.trim().length === 0 || scope.length === 0) { return null; }
  if (draft.scope === scope) { return draft; }
  if (legacyScope.length > 0 && draft.scope === legacyScope && draft.scope.indexOf('|') < 0
    && scope.indexOf(legacyScope + '|') === 0) {
    return { scope: scope, text: draft.text, updatedAt: draft.updatedAt };
  }
  return null;
}

/** UTF-8 字节长度（用于上限截断；不依赖运行时 TextEncoder）。 */
export function newDraftUtf8Bytes(text: string): number {
  let bytes: number = 0;
  for (let i = 0; i < text.length; i++) {
    const c: number = text.charCodeAt(i);
    if (c < 0x80) { bytes += 1; }
    else if (c < 0x800) { bytes += 2; }
    else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < text.length) { bytes += 4; i++; }
    else { bytes += 3; }
  }
  return bytes;
}

/** 保持前缀且 UTF-8 ≤ 256KiB；不抛异常（超长不丢整段）。 */
export function clampNewDraftText(text: string): string {
  if (newDraftUtf8Bytes(text) <= NEW_SESSION_DRAFT_MAX_BYTES) { return text; }
  let bytes: number = 0;
  let end: number = 0;
  for (let i = 0; i < text.length; i++) {
    const c: number = text.charCodeAt(i);
    let add: number = c < 0x80 ? 1 : (c < 0x800 ? 2 : 3);
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < text.length) { add = 4; }
    if (bytes + add > NEW_SESSION_DRAFT_MAX_BYTES) { break; }
    bytes += add;
    end = i + 1;
    if (add === 4) { i++; end = i + 1; }
  }
  return text.slice(0, end);
}

/** 归一化待持久化草稿：空/仅空白/无 scope → null（不产生空草稿）。 */
export function normalizeNewSessionDraft(text: string, scope: string, nowMs: number): NewSessionDraft | null {
  if (typeof text !== 'string' || text.trim().length === 0) { return null; }
  if (typeof scope !== 'string' || scope.length === 0) { return null; }
  const clamped: string = clampNewDraftText(text);
  if (clamped.trim().length === 0) { return null; }
  return { scope: scope, text: clamped, updatedAt: nowMs };
}

export function serializeNewSessionDraft(d: NewSessionDraft): string {
  return JSON.stringify({ v: NEW_SESSION_DRAFT_VERSION, scope: d.scope, text: d.text, updatedAt: d.updatedAt });
}

/** 解析 v1：坏 JSON/版本不符/字段类型不符/空文本/空 scope → null（容错清空，不抛）。 */
export function parseNewSessionDraft(raw: string): NewSessionDraft | null {
  if (typeof raw !== 'string' || raw.length === 0) { return null; }
  try {
    const obj = JSON.parse(raw) as Record<string, Object>;
    if (obj === null || obj === undefined) { return null; }
    const v: Object | undefined = obj['v'];
    const scope: Object | undefined = obj['scope'];
    const text: Object | undefined = obj['text'];
    const updatedAt: Object | undefined = obj['updatedAt'];
    if (v !== NEW_SESSION_DRAFT_VERSION) { return null; }
    if (typeof scope !== 'string' || (scope as string).length === 0) { return null; }
    if (typeof text !== 'string' || (text as string).trim().length === 0) { return null; }
    if (typeof updatedAt !== 'number' || !Number.isFinite(updatedAt as number)) { return null; }
    return { scope: scope as string, text: clampNewDraftText(text as string), updatedAt: updatedAt as number };
  } catch (e) {
    return null;
  }
}

/** 仅当 scope 匹配（同设备/账号）才恢复文本；跨账号/空文本返回空串。 */
export function restoreNewSessionDraftText(draft: NewSessionDraft | null, scope: string): string {
  if (draft === null || draft === undefined) { return ''; }
  if (draft.scope !== scope) { return ''; }
  if (draft.text.trim().length === 0) { return ''; }
  return draft.text;
}
