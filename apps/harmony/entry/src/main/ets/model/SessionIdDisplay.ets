/**
 * SessionIdDisplay：0.2.5/vc7 r5（项目组 安排 2026-12-22，**终版口径（死命令，覆盖此前所有版本）**，项目组 需求）
 * 会话详情页头部 session ID 显示 = **`session-` + UUID 第一段**：
 * `session-429aa35e-80e4-409f-bd58-9d3b253eaad6` → 显示 **`session-429aa35e`**。
 * 实现：保留 `session-` 前缀，剥前缀后按 '-' 分段取前 SESSION_ID_KEEP_SEGMENTS 段拼回前缀；
 * 未带前缀的超长 id 同口径截前一段（幂等防御）；段数 ≤ KEEP 的 id 原样返回（前缀保留）；
 * 空串/非字符串回空串（页面既有「未选择会话」分支不受影响）。不追加省略号。
 */

/** 显示保留的 UUID 段数（终版口径：第一段）。 */
export const SESSION_ID_KEEP_SEGMENTS: number = 1;
/** 会话 id 固定前缀（AppStore/gateway 侧 session-<uuid> 口径，终版口径要求保留）。 */
export const SESSION_ID_PREFIX: string = 'session-';

/**
 * 会话 ID 显示形态：`session-` + UUID 第一段（如 `session-429aa35e`）。
 * 空串/非字符串 → ''；段数 ≤ SESSION_ID_KEEP_SEGMENTS 原样（前缀保留）。
 */
export function sessionDisplayId(raw: string): string {
  if (typeof raw !== 'string' || raw.length === 0) { return ''; }
  const hasPrefix: boolean = raw.startsWith(SESSION_ID_PREFIX);
  const body: string = hasPrefix ? raw.substring(SESSION_ID_PREFIX.length) : raw;
  const parts: string[] = body.split('-');
  if (parts.length <= SESSION_ID_KEEP_SEGMENTS) { return raw; }
  const kept: string = parts.slice(0, SESSION_ID_KEEP_SEGMENTS).join('-');
  return hasPrefix ? SESSION_ID_PREFIX + kept : kept;
}
