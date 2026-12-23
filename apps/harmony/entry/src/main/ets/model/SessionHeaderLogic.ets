/**
 * SessionHeaderLogic：会话详情页头部逻辑（2026-12-24 项目组 紧急需求）。
 * 头部布局：标题「会话详情」+ 小号 session ID 同一行；下方一行显示当前会话主题（title）。
 * 数据来源：AppStore 快照的 sessions 列表（SessionView.title）。
 * 兜底：
 *  - 未选择会话（sessionId 为空）→ noSession（如「未选择会话」）；
 *  - 已选会话但 title 为空 / 仅空白 / 列表尚未加载到该会话 → fallback（如「会话」）；
 *  - title 内换行/连续空白归一为单空格（单行展示，防错位）。
 * 纯逻辑，无 ArkUI 依赖，供 host 单测复算。
 */
import { SessionView } from './Session';

/** 主题单行归一：换行/制表/连续空白 → 单空格，并去首尾空白。 */
export function normalizeSessionHeaderTitle(raw: string): string {
  if (typeof raw !== 'string' || raw.length === 0) { return ''; }
  return raw.replace(/\s+/g, ' ').trim();
}

/**
 * 当前会话主题：在 sessions 中按 sessionId 命中并取归一化 title；
 * 未命中 / title 为空 → fallback（加载中/标题缺失兜底）。
 */
export function sessionTitleFor(sessions: SessionView[], sessionId: string, fallback: string): string {
  if (typeof sessionId !== 'string' || sessionId.length === 0) { return fallback; }
  if (Array.isArray(sessions)) {
    for (let i: number = 0; i < sessions.length; i++) {
      const view: SessionView = sessions[i];
      if (view !== undefined && view !== null && view.sessionId === sessionId) {
        const title: string = normalizeSessionHeaderTitle(view.title);
        return title.length > 0 ? title : fallback;
      }
    }
  }
  return fallback;
}

/**
 * 头部下方一行文案：未选择会话 → noSession；否则会话主题（空/加载中 → fallback）。
 */
export function sessionHeaderTitle(sessions: SessionView[], sessionId: string, fallback: string,
  noSession: string): string {
  if (typeof sessionId !== 'string' || sessionId.length === 0) { return noSession; }
  return sessionTitleFor(sessions, sessionId, fallback);
}
