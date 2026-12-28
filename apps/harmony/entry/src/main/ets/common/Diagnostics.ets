/**
 * 脱敏诊断的纯逻辑（方案 §6.1/§7 日志口径，APP 侧只记录事件/结果/字节数/时长）。
 *
 * 约束：诊断行只含白名单字段 `{ts,event,result,bytes,durationMs}`；
 * 不接收也不输出 token、配对秘密、消息正文、图片/音频数据、密钥、sessionId/requestId。
 * event/result 只接受短安全词（≤32 字符 [A-Za-z0-9_.:-]），其余替换为 'invalid'，
 * 防止调用方误把任意文本（例如错误响应体/43 字符 relay token）当 result 传入。
 */

export interface DiagEvent {
  ts: number;
  event: string;
  result: string;
  bytes: number;
  durationMs: number;
}

export const DIAG_SAFE_TOKEN_MAX: number = 32;

export function safeDiagToken(value: string): string {
  if (typeof value !== 'string' || value.length < 1 || value.length > DIAG_SAFE_TOKEN_MAX) { return 'invalid'; }
  if (!/^[A-Za-z0-9_.:-]+$/.test(value)) { return 'invalid'; }
  return value;
}

/** 构造一行脱敏诊断 JSON（字段顺序固定，便于日志解析）。 */
export function buildDiagLine(event: string, result: string, bytes: number, durationMs: number,
  nowMs: number = 0): string {
  const ev: DiagEvent = {
    ts: nowMs > 0 ? nowMs : Date.now(),
    event: safeDiagToken(event),
    result: safeDiagToken(result),
    bytes: typeof bytes === 'number' && bytes > 0 ? Math.floor(bytes) : 0,
    durationMs: typeof durationMs === 'number' && durationMs > 0 ? Math.floor(durationMs) : 0
  };
  return JSON.stringify(ev);
}
