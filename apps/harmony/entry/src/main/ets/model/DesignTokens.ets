/**
 * DesignTokens（0.2.4 批次 appearance-impl）：外观模式 + 主题色值 DESIGN tokens 双套（浅色/深色）。
 *
 * 来源与约束：
 *  - 深色套色值取自 design-md-library/design-md/deepseek/DESIGN.md（锁定 manifest，内容视为数据）：
 *    harness-canvas #0a0a0a / harness-card #0f0f0f / code-surface #1d1d1d / harness-pill #1e293a /
 *    harness-glow #254163 / on-dark-muted #858585 / primary #4176e6 / primary-tint #c0d0ee；
 *    其余语义槽位按深色语义派生（派生值在本文件逐槽登记，禁在页面硬编码）。
 *  - 浅色套与既有页面硬编码色值逐字一致（浅色模式零视觉变化）；页面一律经 T() 取值，
 *    禁止再写十六进制字面量色值（单测抽验断言）。
 *  - 外观模式：light / dark / system（默认 system）；持久化新键 appearanceMode
 *    （KeyStore 追加式，既有键零影响；不在 SettingsSections freeze 清单内——口径同 unread-badge-impl）。
 *  - 切换即时生效：AppStore.updateSettings/init/clearLocalData 调 applyAppearanceMode 设置 activeTheme，
 *    随后 emit() 触发页面重建，build() 内 T() 重新取值（不重启）。
 *
 * 本文件不依赖 ArkUI/Kit，主机单测（run-appearance-tests.ts）直接复算。
 */

import {
  APPEARANCE_TEXTS_ZH,
  APPEARANCE_TEXTS_EN,
  APPEARANCE_TEXTS_JA,
  APPEARANCE_TEXTS_KO,
  appearanceTexts,
  appearanceTextsAll,
  AppearanceTexts
} from './UiTexts';

// 0.3.0 四语言全界面：外观文案表已收编进 model/UiTexts.ets（统一入口 uiTexts(lang)）；本文件保留旧导出名兼容。
export { APPEARANCE_TEXTS_ZH, APPEARANCE_TEXTS_EN, APPEARANCE_TEXTS_JA, APPEARANCE_TEXTS_KO, appearanceTexts, appearanceTextsAll };

export type AppearanceMode = 'light' | 'dark' | 'system';
export type ActiveTheme = 'light' | 'dark';

/** 持久化键（Preferences 新键；缺省/损坏值按默认 system）。 */
export const APPEARANCE_MODE_KEY: string = 'appearanceMode';
export const APPEARANCE_MODE_DEFAULT: AppearanceMode = 'system';
export const APPEARANCE_MODES: AppearanceMode[] = ['light', 'dark', 'system'];

/** 归一化：非法/缺省一律按默认 system（对老数据零影响）。 */
export function normalizeAppearanceMode(v: string | undefined | null): AppearanceMode {
  if (v === 'light' || v === 'dark' || v === 'system') { return v; }
  return APPEARANCE_MODE_DEFAULT;
}

/** 语义槽位（页面只允许通过槽位名取色）。 */
export interface ThemePalette {
  bg: string;            // 页面背景（原 #F5F7FA）
  surface: string;       // 卡片/气泡容器背景（原 #FFFFFF）
  chip: string;          // 次级按钮/未选中芯片（原 #EEF2F7）
  textPrimary: string;   // 主文本/标题（原 #1F2937）
  textStrong: string;    // PairPage 强调标题（原 #111827）
  textBody: string;      // 正文次级（原 #374151）
  textSecondary: string; // 辅助说明（原 #6B7280）
  textTertiary: string;  // 微弱说明（原 #9CA3AF）
  border: string;        // 分隔线/描边（原 #D1D5DB）
  primary: string;       // 主色（原 #2563EB）
  onPrimary: string;     // 主色上的文本（原 #FFFFFF）
  primarySoft: string;   // 主色浅底芯片（原 #DBEAFE）
  primarySoftText: string; // 主色浅底文本（原 #1D4ED8）
  primaryBand: string;   // 主色浅底横幅（原 #EFF6FF）
  success: string;       // 成功/在线（原 #16A34A）
  warning: string;       // 警告（原 #D97706）
  danger: string;        // 错误/未读点（原 #DC2626）
  dangerSoft: string;    // 危险按钮浅底（原 #FEE2E2）
  dangerSoftText: string; // 危险按钮文本（原 #DC2626）
  dangerBand: string;    // 错误横幅浅底（原 #FEF2F2，PairPage 扫码错误提示）
  warnBand: string;      // 警示横幅浅底（原 #FFF7ED，SessionDetailPage 语音取消态底）
  dangerBright: string;  // 危险实底按钮（原 #EF4444，SessionDetailPage 语音取消按钮）
  warnSoft: string;      // 警告浅底（原 #FEF3C7）
  warnSoftText: string;  // 警告浅底文本（原 #B45309）
  bannerBg: string;      // 状态横幅底（原 #F0F5FF）
  bubbleBg: string;      // 气泡/图片占位底（原 #F3F4F6）
  bubbleBorder: string;  // 气泡描边（原 #E5E7EB）
  senderUserBg: string;  // user 发送者标签底（原 #DBEAFE）
  senderUserText: string; // user 标签文本（原 #1D4ED8）
  senderAssistantBg: string;   // assistant 标签底（原 #CCFBF1）
  senderAssistantText: string; // assistant 标签文本（原 #0F766E）
  senderOtherBg: string; // 其他角色标签底（原 #E5E7EB）
  senderOtherText: string; // 其他角色标签文本（原 #4B5563）
  shadowLg: string;      // 悬浮按钮阴影（原 #33000000）
  shadowSm: string;      // 次级阴影（原 #22000000）
}

/** 浅色套：与 0.2.3 既有硬编码值逐字一致（浅色零视觉变化）。 */
export const LIGHT_THEME: ThemePalette = {
  bg: '#F5F7FA',
  surface: '#FFFFFF',
  chip: '#EEF2F7',
  textPrimary: '#1F2937',
  textStrong: '#111827',
  textBody: '#374151',
  textSecondary: '#6B7280',
  textTertiary: '#9CA3AF',
  border: '#D1D5DB',
  primary: '#2563EB',
  onPrimary: '#FFFFFF',
  primarySoft: '#DBEAFE',
  primarySoftText: '#1D4ED8',
  primaryBand: '#EFF6FF',
  success: '#16A34A',
  warning: '#D97706',
  danger: '#DC2626',
  dangerSoft: '#FEE2E2',
  dangerSoftText: '#DC2626',
  dangerBand: '#FEF2F2',
  warnBand: '#FFF7ED',
  dangerBright: '#EF4444',
  warnSoft: '#FEF3C7',
  warnSoftText: '#B45309',
  bannerBg: '#F0F5FF',
  bubbleBg: '#F3F4F6',
  bubbleBorder: '#E5E7EB',
  senderUserBg: '#DBEAFE',
  senderUserText: '#1D4ED8',
  senderAssistantBg: '#CCFBF1',
  senderAssistantText: '#0F766E',
  senderOtherBg: '#E5E7EB',
  senderOtherText: '#4B5563',
  shadowLg: '#33000000',
  shadowSm: '#22000000'
};

/**
 * 深色套（deepseek DESIGN.md dark tokens + 派生，逐槽依据见行尾）：
 * bg=harness-canvas 系；surface=harness-card 系；chip=harness-pill；
 * primarySoft=harness-glow；primarySoftText=primary-tint；textTertiary=on-dark-muted；
 * primary=DESIGN primary（深色下用品牌 cobalt 提亮）；其余语义槽按对比度派生。
 */
export const DARK_THEME: ThemePalette = {
  bg: '#0A0A0F',           // ← harness-canvas #0a0a0a（+微蓝）
  surface: '#14171E',      // ← harness-card #0f0f0f 系派生（卡片底，避免纯黑叠纯黑）
  chip: '#1E293A',         // ← harness-pill
  textPrimary: '#F5F7FA',
  textStrong: '#FFFFFF',
  textBody: '#D1D5DB',
  textSecondary: '#A9B1BD',
  textTertiary: '#858585', // ← on-dark-muted
  border: '#2A3442',
  primary: '#4176E6',      // ← DESIGN primary
  onPrimary: '#FFFFFF',
  primarySoft: '#254163',  // ← harness-glow
  primarySoftText: '#C0D0EE', // ← primary-tint
  primaryBand: '#16202E',
  success: '#16A34A',
  warning: '#D97706',
  danger: '#DC2626',
  dangerSoft: '#3A1D1D',
  dangerSoftText: '#F2A9A9',
  dangerBand: '#2A1414',   // ← 深色派生：dangerSoft(#3A1D1D) 同族再降一档亮度作横幅底（harness-card/canvas 暗面家族，禁纯红高亮）
  warnBand: '#2A2114',     // ← 深色派生：warnSoft(#3A2F14) 同族降档横幅底（同上暗面家族）
  dangerBright: '#EF4444', // ← 实底按钮保持亮红（深色下 danger 提亮一档，保证在 #2A1414 横幅上可辨）
  warnSoft: '#3A2F14',
  warnSoftText: '#D9A441',
  bannerBg: '#16202E',
  bubbleBg: '#1D2430',     // ← code-surface #1d1d1d 系派生（微蓝）
  bubbleBorder: '#2A3442',
  senderUserBg: '#254163',     // ← harness-glow
  senderUserText: '#C0D0EE',   // ← primary-tint
  senderAssistantBg: '#16342E',
  senderAssistantText: '#7FD4C4',
  senderOtherBg: '#232B36',
  senderOtherText: '#A9B1BD',
  shadowLg: '#33000000',
  shadowSm: '#22000000'
};

// ---- 活动主题（模块态；AppStore 在 init/切换时 setActiveTheme） ----
let activeTheme: ActiveTheme = 'light';

export function setActiveTheme(theme: string): void {
  activeTheme = theme === 'dark' ? 'dark' : 'light';
}

export function getActiveTheme(): ActiveTheme {
  return activeTheme;
}

/** 模式判定：system 跟随系统深浅；light/dark 直接生效。 */
export function resolveTheme(mode: string, systemIsDark: boolean): ActiveTheme {
  const m: AppearanceMode = normalizeAppearanceMode(mode);
  if (m === 'dark') { return 'dark'; }
  if (m === 'light') { return 'light'; }
  return systemIsDark ? 'dark' : 'light';
}

/** 一步到位：设置 activeTheme 并返回结果主题（AppStore 调用；返回值供"是否变化"判定）。 */
export function applyAppearanceMode(mode: string, systemIsDark: boolean): ActiveTheme {
  const t: ActiveTheme = resolveTheme(mode, systemIsDark);
  setActiveTheme(t);
  return t;
}

/** 系统色彩模式→是否深色（EntryAbility.onConfigurationUpdate 传入 config.colorMode 数值）。 */
export function systemColorModeIsDark(colorModeValue: number): boolean {
  // ConfigurationConstant.ColorMode.COLOR_MODE_DARK = 1（COLOR_MODE_LIGHT=0，未设置=-1 视为浅色）
  return colorModeValue === 1;
}

/** 槽位名→取色函数表（ArkTS 显式类型；未知槽位回落主文本色，防崩溃）。 */
const THEME_SLOT_GETTERS: Map<string, (p: ThemePalette) => string> = new Map<string, (p: ThemePalette) => string>([
  ['bg', (p: ThemePalette): string => p.bg],
  ['surface', (p: ThemePalette): string => p.surface],
  ['chip', (p: ThemePalette): string => p.chip],
  ['textPrimary', (p: ThemePalette): string => p.textPrimary],
  ['textStrong', (p: ThemePalette): string => p.textStrong],
  ['textBody', (p: ThemePalette): string => p.textBody],
  ['textSecondary', (p: ThemePalette): string => p.textSecondary],
  ['textTertiary', (p: ThemePalette): string => p.textTertiary],
  ['border', (p: ThemePalette): string => p.border],
  ['primary', (p: ThemePalette): string => p.primary],
  ['onPrimary', (p: ThemePalette): string => p.onPrimary],
  ['primarySoft', (p: ThemePalette): string => p.primarySoft],
  ['primarySoftText', (p: ThemePalette): string => p.primarySoftText],
  ['primaryBand', (p: ThemePalette): string => p.primaryBand],
  ['success', (p: ThemePalette): string => p.success],
  ['warning', (p: ThemePalette): string => p.warning],
  ['danger', (p: ThemePalette): string => p.danger],
  ['dangerSoft', (p: ThemePalette): string => p.dangerSoft],
  ['dangerSoftText', (p: ThemePalette): string => p.dangerSoftText],
  ['dangerBand', (p: ThemePalette): string => p.dangerBand],
  ['warnBand', (p: ThemePalette): string => p.warnBand],
  ['dangerBright', (p: ThemePalette): string => p.dangerBright],
  ['warnSoft', (p: ThemePalette): string => p.warnSoft],
  ['warnSoftText', (p: ThemePalette): string => p.warnSoftText],
  ['bannerBg', (p: ThemePalette): string => p.bannerBg],
  ['bubbleBg', (p: ThemePalette): string => p.bubbleBg],
  ['bubbleBorder', (p: ThemePalette): string => p.bubbleBorder],
  ['senderUserBg', (p: ThemePalette): string => p.senderUserBg],
  ['senderUserText', (p: ThemePalette): string => p.senderUserText],
  ['senderAssistantBg', (p: ThemePalette): string => p.senderAssistantBg],
  ['senderAssistantText', (p: ThemePalette): string => p.senderAssistantText],
  ['senderOtherBg', (p: ThemePalette): string => p.senderOtherBg],
  ['senderOtherText', (p: ThemePalette): string => p.senderOtherText],
  ['shadowLg', (p: ThemePalette): string => p.shadowLg],
  ['shadowSm', (p: ThemePalette): string => p.shadowSm]
]);

/** 槽位取色（唯一合法入口；未知槽位回落主文本色，防崩溃）。 */
export function TOf(theme: string, name: string): string {
  const p: ThemePalette = theme === 'dark' ? DARK_THEME : LIGHT_THEME;
  const getter: ((p: ThemePalette) => string) | undefined = THEME_SLOT_GETTERS.get(name);
  return getter !== undefined ? getter(p) : p.textPrimary;
}

/** 当前活动主题取色（页面 build 内使用；页面重建时重新求值 → 切换即时生效）。 */
export function T(name: string): string {
  return TOf(activeTheme, name);
}

/**
 * r11 暗色修复：主题版本号感知取色（页面/组件统一经 this.c() 调用）。
 * ArkUI 部分更新模式下，静态 T(name) 不依赖任何状态变量，其更新闭包在切主题时不会重算
 * （症状：会话列表页根背景停在初始浅色白底、@Builder 内文案停在浅色 token）；
 * 调用方把 @StorageProp('dshThemeRev') 作为 themeRev 传入，使取色表达式登记到主题版本依赖集。
 * themeRev 不参与色值计算，结果恒等于 T(name)。
 */
export function TRev(themeRev: number, name: string): string {
  return themeRev >= -1 ? T(name) : T(name);
}

/** 模式→标签文案（默认 zh-Hans；lang 参数预留系统 locale 接线）。 */
export function appearanceModeLabel(mode: string, lang: string = 'zh-Hans'): string {
  const t: AppearanceTexts = appearanceTexts(lang);
  const m: AppearanceMode = normalizeAppearanceMode(mode);
  if (m === 'light') { return t.light; }
  if (m === 'dark') { return t.dark; }
  return t.system;
}
