/**
 * SettingsSections：需求「设置页分类规整」方案 B（项目组 2026-12-21 17:16 终裁）的纯逻辑分组定义。
 *
 * 方案：`docs/方案-保活与设置分类-20261221.md` §3（卡片分组 + 吸顶组头）。
 * 硬约束（§3.3）：
 *  - 持久化键零改动：本文件只声明分组结构，SettingsPage build() 重排不改任何持久化键；
 *  - toggle id 与 a11y 锚点随卡迁移：fastPairingAutoConfirmToggle 等锚点在本文件冻结登记；
 *  - 组头不承载交互（纯 Text 静态文案），判据需区分静态文案与动态结果。
 *
 * 本文件不依赖 ArkUI/Kit，主机测试（run-host-tests.mjs）可直接复算；freeze 断言防键名漂移。
 */
import {
  FAST_PAIRING_AUTO_CONFIRM_KEY,
  FAST_PAIRING_AUTO_CONFIRM_TITLE
} from './FastPairingLogic';
import { uiTexts } from './UiTexts';

// ---- 五组组头（zh-Hans 兼容常量；运行时页面取 uiTexts(lang).section*） ----
export const SETTINGS_SECTION_GENERAL: string = uiTexts('zh-Hans').sectionGeneral;
export const SETTINGS_SECTION_VOICE: string = uiTexts('zh-Hans').sectionVoice;
export const SETTINGS_SECTION_UPDATE: string = uiTexts('zh-Hans').sectionUpdate;
export const SETTINGS_SECTION_CONNECTION: string = uiTexts('zh-Hans').sectionConnection;
export const SETTINGS_SECTION_ABOUT: string = uiTexts('zh-Hans').sectionAbout;

/** 组头 a11y 锚点 id（真机 dump 判据：静态组头，不承载交互）。 */
export const SETTINGS_SECTION_HEADER_ID_GENERAL: string = 'settingsSectionHeaderGeneral';
export const SETTINGS_SECTION_HEADER_ID_VOICE: string = 'settingsSectionHeaderVoice';
export const SETTINGS_SECTION_HEADER_ID_UPDATE: string = 'settingsSectionHeaderUpdate';
export const SETTINGS_SECTION_HEADER_ID_CONNECTION: string = 'settingsSectionHeaderConnection';
export const SETTINGS_SECTION_HEADER_ID_ABOUT: string = 'settingsSectionHeaderAbout';

/** 卡片容器锚点 id（随卡迁移；卡内容与交互逐字不动）。 */
export const SETTINGS_CARD_ID_SESSION_DISPLAY: string = 'settingsCardSessionDisplay';
export const SETTINGS_CARD_ID_SESSION_SCOPE: string = 'settingsCardSessionScope';
export const SETTINGS_CARD_ID_HIDDEN_SESSIONS: string = 'settingsCardHiddenSessions';
/** 0.2.4 需求（appearance-impl）新增：外观模式卡（挂通用组；锚点 settingsCardAppearance）。 */
export const SETTINGS_CARD_ID_APPEARANCE: string = 'settingsCardAppearance';
/** 0.3.0 vc16：锁定竖屏开关卡（通用组；锚点 settingsCardPortraitLock）。 */
export const SETTINGS_CARD_ID_PORTRAIT_LOCK: string = 'settingsCardPortraitLock';
export const SETTINGS_CARD_ID_VOICE_ENGINE: string = 'settingsCardVoiceEngine';
export const SETTINGS_CARD_ID_ONLINE_SWITCHES: string = 'settingsCardOnlineSwitches';
export const SETTINGS_CARD_ID_READ_ALOUD: string = 'settingsCardReadAloud';
export const SETTINGS_CARD_ID_OTA: string = 'settingsCardOta';
/** 0.3.0 迭代（项目组 需求）：更新卡操作区锚点 —— 三按钮同一行（检查更新 / 前往官网下载 / 稍后）。 */
export const SETTINGS_OTA_ACTIONS_ROW_ID: string = 'settingsOtaActionsRow';
export const SETTINGS_OTA_CHECK_BUTTON_ID: string = 'settingsOtaCheckButton';
export const SETTINGS_OTA_GO_OFFICIAL_BUTTON_ID: string = 'settingsOtaGoOfficialButton';
export const SETTINGS_OTA_LATER_BUTTON_ID: string = 'settingsOtaLaterButton';
export const SETTINGS_CARD_ID_SERVER_DEVICE: string = 'settingsCardServerDevice';
/** 需求 新增：连接保活卡（挂连接组；见 docs/方案-保活与设置分类-20261221.md §2.4）。 */
export const SETTINGS_CARD_ID_KEEPALIVE: string = 'settingsCardKeepalive';
/**
 * 0.3.0 迭代（项目组 需求）：保活卡五档按钮同一行（关 / 12小时 / 24小时 / 7天 / 永久）。
 * 行锚点 + 每档按钮锚点（顺序与 KEEPALIVE_MODES 一致：off/hours/days/weeks/always）。
 */
export const SETTINGS_KEEPALIVE_ACTIONS_ROW_ID: string = 'settingsKeepaliveActionsRow';
export const SETTINGS_KEEPALIVE_MODE_BUTTON_IDS: string[] = [
  'settingsKeepaliveModeOff',
  'settingsKeepaliveModeHours',
  'settingsKeepaliveModeDays',
  'settingsKeepaliveModeWeeks',
  'settingsKeepaliveModeAlways'
];
/** 档位值 → 按钮锚点 id（与 KEEPALIVE_MODES 顺序一一对应；未知值回退 off 锚点）。 */
export function keepaliveModeButtonId(mode: string): string {
  if (mode === 'hours') { return 'settingsKeepaliveModeHours'; }
  if (mode === 'days') { return 'settingsKeepaliveModeDays'; }
  if (mode === 'weeks') { return 'settingsKeepaliveModeWeeks'; }
  if (mode === 'always') { return 'settingsKeepaliveModeAlways'; }
  return 'settingsKeepaliveModeOff';
}
export const SETTINGS_CARD_ID_VERSION_DIAG: string = 'settingsCardVersionDiag';
/** 0.3.0 stats/feedback: opt-in anonymous usage statistics card (About group; anchor settingsCardUsageStats). */
export const SETTINGS_CARD_ID_USAGE_STATS: string = 'settingsCardUsageStats';
/** 0.3.0 stats/feedback: feedback entry card (About group; anchor settingsCardFeedback). */
export const SETTINGS_CARD_ID_FEEDBACK: string = 'settingsCardFeedback';
/** 0.3.0 四语言全界面（设计项）：语言卡（挂通用组；锚点 settingsCardLanguage）。 */
export const SETTINGS_CARD_ID_LANGUAGE: string = 'settingsCardLanguage';
/** 语言卡五档选项锚点 id（顺序：system / zh-Hans / zh-TW / en / ko，与 UI_LANGUAGE_OPTIONS 一致）。 */
export const SETTINGS_LANGUAGE_OPTION_IDS: string[] = [
  'settingsLanguageSystem',
  'settingsLanguageZhHans',
  'settingsLanguageZhTW',
  'settingsLanguageEn',
  'settingsLanguageKo'
];

export interface SettingsSectionDef {
  /** 组头 id（a11y 锚点）。 */
  headerId: string;
  /** 组头标题（静态文案）。 */
  title: string;
  /** 本组包含的卡片锚点 id，按页面渲染顺序。 */
  cardIds: string[];
}

/** 五组定义（顺序即 build() 渲染顺序；需求 keepalive 卡后续挂连接组）。 */
export const SETTINGS_SECTIONS: SettingsSectionDef[] = [
  {
    headerId: SETTINGS_SECTION_HEADER_ID_GENERAL,
    title: SETTINGS_SECTION_GENERAL,
    cardIds: [
      SETTINGS_CARD_ID_SESSION_DISPLAY,
      SETTINGS_CARD_ID_SESSION_SCOPE,
      SETTINGS_CARD_ID_HIDDEN_SESSIONS,
      SETTINGS_CARD_ID_APPEARANCE,
      SETTINGS_CARD_ID_PORTRAIT_LOCK,
      SETTINGS_CARD_ID_LANGUAGE
    ]
  },
  {
    headerId: SETTINGS_SECTION_HEADER_ID_VOICE,
    title: SETTINGS_SECTION_VOICE,
    cardIds: [
      SETTINGS_CARD_ID_VOICE_ENGINE,
      SETTINGS_CARD_ID_ONLINE_SWITCHES,
      SETTINGS_CARD_ID_READ_ALOUD
    ]
  },
  {
    headerId: SETTINGS_SECTION_HEADER_ID_UPDATE,
    title: SETTINGS_SECTION_UPDATE,
    cardIds: [SETTINGS_CARD_ID_OTA]
  },
  {
    headerId: SETTINGS_SECTION_HEADER_ID_CONNECTION,
    title: SETTINGS_SECTION_CONNECTION,
    cardIds: [SETTINGS_CARD_ID_SERVER_DEVICE, SETTINGS_CARD_ID_KEEPALIVE]
  },
  {
    headerId: SETTINGS_SECTION_HEADER_ID_ABOUT,
    title: SETTINGS_SECTION_ABOUT,
    cardIds: [SETTINGS_CARD_ID_VERSION_DIAG, SETTINGS_CARD_ID_USAGE_STATS, SETTINGS_CARD_ID_FEEDBACK]
  }
];

// ---- 持久化键 freeze 清单（§3.3-1：键名零改动；仅声明，不新增不重命名） ----
/** SettingsPage 交互写到的 StoredSettings 键（KeyStore.loadSettings/saveSettings 逐字）。 */
export const FROZEN_SETTINGS_KEYS: string[] = [
  'relayUrl',
  'deviceName',
  'voiceMode',
  'onlineVoiceEnabled',
  'onlineTtsEnabled',
  'ttsReadMode',
  'autoReadEnabled',
  'diagnosticLogging',
  'showActiveSessions',
  'showArchivedSessions',
  'workspaceScope',
  FAST_PAIRING_AUTO_CONFIRM_KEY
];
/** OTA 设置键（OtaSettingsLogic 常量；本轮禁改）。 */
export const FROZEN_OTA_KEYS: string[] = [
  'otaAutoCheck',
  'otaWifiOnly',
  'otaBetaChannel',
  'otaInstallId',
  'otaLastCheckAt'
];
/** 其他 Preferences 键（hiddenSessions/pending/pairedMeta；本轮零改动）。 */
export const FROZEN_OTHER_PREF_KEYS: string[] = [
  'hiddenSessions',
  'pendingState',
  'pendingRequests',
  'pairedMeta'
];

// ---- a11y 锚点登记（随卡迁移；真机判据复用） ----
/** toggle/控件锚点 id（SettingsPage .id()，随卡迁移、名字不变）。 */
export const A11Y_ANCHOR_IDS: string[] = ['fastPairingAutoConfirmToggle'];
/** 控件锚点 → 静态 accessibilityText（与 FastPairingLogic 共用文案）。 */
export const A11Y_ANCHOR_STATIC_LABELS: string[] = [FAST_PAIRING_AUTO_CONFIRM_TITLE];

/**
 * 动态结果关键字（TTS 探测等运行时输出，非静态锚点文案）。
 * 判据纪律（案例库）：判据关键字要能区分"静态文案"与"动态结果"——
 * 静态锚点文案一律不得与动态结果串重叠。
 */
export const SETTINGS_DYNAMIC_RESULT_MARKS: string[] = [
  uiTexts('zh-Hans').stTtsVoicesPrefix,
  uiTexts('zh-Hans').stTtsVoicesUnavailable,
  uiTexts('zh-Hans').stTtsProbeFailed,
  uiTexts('zh-Hans').stTtsUnavailable
];

/** 汇总：全部冻结持久化键（freeze 断言口径）。 */
export function frozenPersistenceKeys(): string[] {
  return FROZEN_SETTINGS_KEYS.concat(FROZEN_OTA_KEYS).concat(FROZEN_OTHER_PREF_KEYS);
}

/** 分组结构不变量：五组、标题唯一、卡 id 全局唯一、组头 id 全局唯一。 */
export function settingsSectionsInvariantsOk(): boolean {
  if (SETTINGS_SECTIONS.length !== 5) { return false; }
  const titles: string[] = SETTINGS_SECTIONS.map((s: SettingsSectionDef): string => s.title);
  const headerIds: string[] = SETTINGS_SECTIONS.map((s: SettingsSectionDef): string => s.headerId);
  const cardIds: string[] = [];
  for (let i = 0; i < SETTINGS_SECTIONS.length; i++) {
    const cards: string[] = SETTINGS_SECTIONS[i].cardIds;
    for (let j = 0; j < cards.length; j++) { cardIds.push(cards[j]); }
  }
  return uniqueStrings(titles) && uniqueStrings(headerIds) && uniqueStrings(cardIds)
    && cardIds.length === 15
    && intersects(titles, SETTINGS_DYNAMIC_RESULT_MARKS) === false
    && intersects(A11Y_ANCHOR_STATIC_LABELS, SETTINGS_DYNAMIC_RESULT_MARKS) === false;
}

function uniqueStrings(list: string[]): boolean {
  for (let i = 0; i < list.length; i++) {
    for (let j = i + 1; j < list.length; j++) {
      if (list[i] === list[j]) { return false; }
    }
  }
  return true;
}

function intersects(a: string[], b: string[]): boolean {
  for (let i = 0; i < a.length; i++) {
    for (let j = 0; j < b.length; j++) {
      if (a[i] === b[j]) { return true; }
    }
  }
  return false;
}
