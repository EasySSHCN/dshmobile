/**
 * WorkspaceNames（0.2.4 hotfix ⑨，需求方需求「UI 界面英文内容中文化」）：
 * workspace 目录名/标识 → 用户可读显示名的映射表。
 *
 * 口径（项目组 补充派单 2026-12-22）：
 *  - 已知 workspace 用中文名映射；未知/自定义目录名保留原名（不猜、不硬编码死映射——
 *    映射表为集中数据，后续可经设置页/配置扩展，0.2.5 接持久化覆盖）；
 *  - 只处理 UI 框架层固定文案（分组标题等）；会话标题本身是内容不是 UI 文案，不翻译；
 *  - 0.3.0 四语言全界面：语言表收编进 model/UiTexts.ets 统一入口（uiTexts）；
 *    本文件保留旧导出名（WORKSPACE_TEXTS_* / workspaceNameTexts）兼容既有调用与单测；
 *    ja 旧表保留兼容，resolveUiLang 已把系统 ja 映射到 zh-Hans。
 * 本文件不依赖 ArkUI/Kit，主机单测直接复算。
 */
import {
  WORKSPACE_TEXTS_ZH,
  WORKSPACE_TEXTS_EN,
  WORKSPACE_TEXTS_JA,
  WORKSPACE_TEXTS_TW,
  WORKSPACE_TEXTS_KO,
  workspaceNameTexts,
  WorkspaceNameTexts
} from './UiTexts';

export {
  WORKSPACE_TEXTS_ZH, WORKSPACE_TEXTS_EN, WORKSPACE_TEXTS_JA, WORKSPACE_TEXTS_TW, WORKSPACE_TEXTS_KO,
  workspaceNameTexts, WorkspaceNameTexts
};

/** 已知 workspace 目录名 → 显示键（显示名按语言查表；未知 key 原样返回）。 */
export const WORKSPACE_NAME_KEYS: Map<string, string> = new Map<string, string>([
  [['default', 'workspace'].join('-'), 'defaultWorkspace']
]);

/**
 * workspace 目录名/标识 → 显示名：命中映射表按当前语言取显示名；未知/自定义目录名
 * 保留原名（可配置扩展位：0.2.5 可在此前置读取用户自定义覆盖表）。
 * 空串返回空串（调用方按"未分组"兜底）。
 */
export function displayWorkspaceName(raw: string, lang: string = 'zh-Hans'): string {
  const k: string = raw === undefined || raw === null ? '' : raw.trim();
  if (k.length === 0) { return ''; }
  const key: string | undefined = WORKSPACE_NAME_KEYS.get(k);
  if (key === undefined) { return k; }
  const texts: WorkspaceNameTexts = workspaceNameTexts(lang);
  if (key === 'defaultWorkspace') { return texts.defaultWorkspace; }
  return k;
}
