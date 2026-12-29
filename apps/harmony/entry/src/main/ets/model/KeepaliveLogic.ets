import { T } from './DesignTokens';
import { uiFormat, uiTexts } from './UiTexts';

/**
 * KeepaliveLogic：需求②「连接保活 / 自动重连」的纯逻辑（可主机复算，不依赖 ArkUI/Kit）。
 *
 * 方案：`docs/方案-保活与设置分类-20261221.md` §2.2~§2.6（项目组 已批）。
 * 红线（§2.3-3 / §2.6，单测锁定）：
 *  - 终态 1008/4000/4001 与错误码 unauthenticated/forbidden/conflict **永不自动重连**——
 *    保活档位再高也不得把"设备已吊销/被顶替"伪装成网络抖动；
 *  - 绿点必须锚定 hs finish/e2e 实证时间戳：无实证时间戳 = 永不绿（PC 离线不得伪装在线）；
 *  - rekey_required 是会话老化（同一 hs 通道重握手），不算断线、不显示断线；
 *  - 重连走持久 relayToken → ctrl device_connected → ReconnectHost 新临时密钥 hs 三步，
 *    不需要重新配对（仅吊销/token 轮换/HUKS 删除需重配对）。
 *
 * 探测节奏约束（relay config.ts DEFAULT_LIMITS：deviceBurst=10、60 req/min）：
 *  - 档位探测间隔 60s（hours 档）起，1 次/分钟 ≪ 60rpm 且对 burst=10 有 ≥10× 余量；
 *  - 探测 = 一次连接尝试（认证后不发多余应用帧），不发 JSON ping（会被 relay
 *    invalid_argument 拒绝并消耗限流令牌，见 RelayLogic 注释）。
 */

/** 持久化键（StoredSettings 新增键；既有 21 键 freeze 不受影响，见 SettingsSections）。 */
export const KEEPALIVE_KEY: string = 'keepaliveMode';

/** 保活档位：off（默认，仅前台事件驱动）/ hours（12h）/ days / weeks / always（永久）。 */
export const KEEPALIVE_MODE_OFF: string = 'off';
export const KEEPALIVE_MODE_HOURS: string = 'hours';
export const KEEPALIVE_MODE_DAYS: string = 'days';
export const KEEPALIVE_MODE_WEEKS: string = 'weeks';
export const KEEPALIVE_MODE_ALWAYS: string = 'always';

/** 全部合法档位（顺序即 UI 选择顺序）。 */
export const KEEPALIVE_MODES: string[] = [
  KEEPALIVE_MODE_OFF,
  KEEPALIVE_MODE_HOURS,
  KEEPALIVE_MODE_DAYS,
  KEEPALIVE_MODE_WEEKS,
  KEEPALIVE_MODE_ALWAYS
];

/** 档位 UI 标签（与 Android 文案逐字一致）。 */
// 0.3.0 四语言全界面：统一文案入口（函数末可选 lang 参数，缺省 zh-Hans 保持既有调用/单测行为）。
export const KEEPALIVE_LABEL_OFF: string = uiTexts('zh-Hans').keepaliveLabelOff;
export const KEEPALIVE_LABEL_HOURS: string = uiTexts('zh-Hans').keepaliveLabelHours;
export const KEEPALIVE_LABEL_DAYS: string = uiTexts('zh-Hans').keepaliveLabelDays;
export const KEEPALIVE_LABEL_WEEKS: string = uiTexts('zh-Hans').keepaliveLabelWeeks;
export const KEEPALIVE_LABEL_ALWAYS: string = uiTexts('zh-Hans').keepaliveLabelAlways;

export function keepaliveModeLabel(mode: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (mode === KEEPALIVE_MODE_HOURS) { return t.keepaliveLabelHours; }
  if (mode === KEEPALIVE_MODE_DAYS) { return t.keepaliveLabelDays; }
  if (mode === KEEPALIVE_MODE_WEEKS) { return t.keepaliveLabelWeeks; }
  if (mode === KEEPALIVE_MODE_ALWAYS) { return t.keepaliveLabelAlways; }
  return t.keepaliveLabelOff;
}

/**
 * 偏好值归一化：合法档位原样返回；旧版按 4h 档持久化的别名（'4h'/'4hours'）兼容映射到
 * hours 档（r18 起该档上限为 12h，语义同为“按小时计”）；其余（含损坏值/缺省）一律按默认 off。
 */
export function normalizeKeepaliveMode(value: string): string {
  if (KEEPALIVE_MODES.indexOf(value) >= 0) { return value; }
  if (value === '4h' || value === '4hours') { return KEEPALIVE_MODE_HOURS; }
  return KEEPALIVE_MODE_OFF;
}

/** 12h（hours 档自动重连持续上限；r18 需求方：4h→12h，旧 '4h'/'4hours' 持久化别名由 normalize 兼容映射）。 */
export const KEEPALIVE_HOURS_LIMIT_MS: number = 12 * 60 * 60 * 1000;
/** 24h（days 档）。 */
export const KEEPALIVE_DAYS_LIMIT_MS: number = 24 * 60 * 60 * 1000;
/** 7 天（weeks 档）。 */
export const KEEPALIVE_WEEKS_LIMIT_MS: number = 7 * 24 * 60 * 60 * 1000;
/** 永久档：不设上限（用 Number.MAX_SAFE_INTEGER 表示 ∞）。 */
export const KEEPALIVE_ALWAYS_LIMIT_MS: number = Number.MAX_SAFE_INTEGER;

/** hours 档周期探测间隔 60s（对 relay 限流 60rpm/burst=10 安全余量 >10×）。 */
export const KEEPALIVE_PROBE_HOURS_MS: number = 60 * 1000;
/** days/weeks/always 档周期探测间隔 5min。 */
export const KEEPALIVE_PROBE_LONG_MS: number = 5 * 60 * 1000;

/**
 * 档位 → 自动重连持续上限（ms）。off=0（仅前台事件驱动，现状零回归）；
 * always=∞。上限语义 =「自首次断开起」的持续时间，≠ 保证在线。
 */
export function keepaliveDurationLimitMs(mode: string): number {
  if (mode === KEEPALIVE_MODE_HOURS) { return KEEPALIVE_HOURS_LIMIT_MS; }
  if (mode === KEEPALIVE_MODE_DAYS) { return KEEPALIVE_DAYS_LIMIT_MS; }
  if (mode === KEEPALIVE_MODE_WEEKS) { return KEEPALIVE_WEEKS_LIMIT_MS; }
  if (mode === KEEPALIVE_MODE_ALWAYS) { return KEEPALIVE_ALWAYS_LIMIT_MS; }
  return 0;
}

/** 档位 → 周期探测间隔（ms）。off=0（不探测）。 */
export function keepaliveProbeIntervalMs(mode: string): number {
  if (mode === KEEPALIVE_MODE_HOURS) { return KEEPALIVE_PROBE_HOURS_MS; }
  if (mode === KEEPALIVE_MODE_DAYS || mode === KEEPALIVE_MODE_WEEKS
    || mode === KEEPALIVE_MODE_ALWAYS) {
    return KEEPALIVE_PROBE_LONG_MS;
  }
  return 0;
}

/** 探测节奏红线：任何非 off 档的探测间隔不得低于 60s（限流余量 ≥10×，单测锁定）。 */
export function keepaliveProbeIntervalSafe(mode: string): boolean {
  const interval: number = keepaliveProbeIntervalMs(mode);
  return mode === KEEPALIVE_MODE_OFF ? interval === 0 : interval >= KEEPALIVE_PROBE_HOURS_MS;
}

/**
 * 周期探测接管点：指数退避（1s→30s）完成前 5 次尝试后（累计 ≈31s），
 * 非 off 档的重连节奏改由档位探测间隔驱动（hours=60s / days,weeks,always=5min）。
 * off 档保持既有指数退避（零回归）。
 */
export const KEEPALIVE_PROBE_TAKEOVER_ATTEMPT: number = 5;

/** 保活档位下的第 N 次重连延迟：前 5 次沿用指数退避；其后 ≥ 档位探测间隔（慢节奏探测）。 */
export function keepaliveReconnectDelayMs(mode: string, attempt: number, backoffDelayMs: number): number {
  const probe: number = keepaliveProbeIntervalMs(mode);
  if (probe <= 0) { return backoffDelayMs; }
  if (attempt < KEEPALIVE_PROBE_TAKEOVER_ATTEMPT) { return backoffDelayMs; }
  return backoffDelayMs > probe ? backoffDelayMs : probe;
}

/**
 * 断因分类（方案 §2.2 判定矩阵 → 可判定枚举）。
 * 输入 = RelayClient 关闭回调现场：state（'offline'/'disconnected'/'error' 等）、
 * detail（如 'terminal 1008 unauthenticated' / 'code 1001' / 'ws error'）、
 * lastRelayErrorCode（最后一个 relay error 帧错误码，空串=无）。
 * 返回：
 *  - 'revoked'：4001 设备吊销/顶替（终态，需重新配对）；
 *  - 'terminal'：其余终态（1008 认证失败 / 4000 顶替互踢 / 终态错误码）；
 *  - 'reconnecting'：普通断开（1001 idle / WS error / 网络断），走退避重连；
 *  - 'unknown'：无法判定（保守，按重连处理但不改写终态语义）。
 */
export function classifyOfflineDetail(state: string, detail: string, lastRelayErrorCode: string): string {
  const d: string = typeof detail === 'string' ? detail : '';
  const err: string = typeof lastRelayErrorCode === 'string' ? lastRelayErrorCode : '';
  if (d.indexOf('terminal 4001') >= 0) { return 'revoked'; }
  if (d.indexOf('terminal ') >= 0) { return 'terminal'; }
  if (err === 'unauthenticated' || err === 'forbidden' || err === 'conflict') { return 'terminal'; }
  if (state === 'offline') { return 'terminal'; }
  return 'reconnecting';
}

/**
 * 自动重连决策（红线单测锁定）：
 *  - 终态（terminal/revoked）→ 永不自动重连，保活档位不覆盖；
 *  - 非终态：off 档保持现状（前台事件驱动的既有退避重连，零回归）；
 *  - 非 off 档：「自首次断开起」累计时间 ≤ 档位上限才允许自动重连；
 *    超档返回 false（上层置 offline_idle，前台回到 App 时重置计时重连）。
 * firstDisconnectAtMs<=0 视为首次断开（从当前时刻起算，允许本次）。
 */
export function shouldAutoReconnectAfterClose(
  mode: string, offlineClass: string, firstDisconnectAtMs: number, nowMs: number): boolean {
  if (offlineClass === 'terminal' || offlineClass === 'revoked') { return false; }
  const limit: number = keepaliveDurationLimitMs(mode);
  if (limit === 0) { return true; }
  if (firstDisconnectAtMs <= 0) { return true; }
  return nowMs - firstDisconnectAtMs <= limit;
}

/** ctrl device_connected 握手重试：连续 N 次未收到 host_hello 判电脑端离线（方案 §2.3-5，N=3）。 */
export const CTRL_HANDSHAKE_MAX_FAILURES: number = 3;
/** ctrl 握手重试间隔（沿用既有 5s 节奏）。 */
export const CTRL_HANDSHAKE_RETRY_DELAY_MS: number = 5000;

/** 已失败次数 → 'retry'（继续退避重试）| 'host_offline'（连续 3 次未达，判电脑端离线并停止握手重试）。 */
export function ctrlHandshakeOutcome(failures: number): string {
  return failures >= CTRL_HANDSHAKE_MAX_FAILURES ? 'host_offline' : 'retry';
}

// ---------------------------------------------------------------------------
// 四态状态点（诚实呈现，方案 §2.3 状态表；绿点判据不可伪造）
// ---------------------------------------------------------------------------

/** 绿点 e2e 实证新鲜度上限：最近一次 hs finish/e2e 响应在此窗口内才算"当前在线"。 */
export const E2E_EVIDENCE_MAX_AGE_MS: number = 10 * 60 * 1000;

/** 状态点枚举：green（已连接）/ yellow（重连中）/ red（电脑端离线）/ gray（未连接/保活关/终态）。 */
export const CONN_STATUS_GREEN: string = 'green';
export const CONN_STATUS_YELLOW: string = 'yellow';
export const CONN_STATUS_RED: string = 'red';
export const CONN_STATUS_GRAY: string = 'gray';

/**
 * 四态判定（纯函数；单测含"无实证时间戳=不绿"负例）。
 *  - green：connection=authenticated（hs finish 已通过）**且** lastEvidenceAtMs>0
 *    **且** now-last ≤ E2E_EVIDENCE_MAX_AGE。缺任一即不绿（不得伪装在线）；
 *  - red：connection=host_offline（gateway_restarted / ctrl 连续未达的实证判定）；
 *  - yellow：connecting/open/reconnecting（握手中或退避重连中）；
 *  - gray：disconnected/offline（offline_idle、manual、终态）等。
 * lastEvidenceAtMs<=0 表示无任何 hs finish/e2e 实证时间戳 → 永不绿。
 */
export function connectionStatusState(
  connection: string, lastEvidenceAtMs: number, nowMs: number): string {
  if (connection === 'host_offline') { return CONN_STATUS_RED; }
  if (connection === 'authenticated') {
    if (lastEvidenceAtMs > 0 && nowMs - lastEvidenceAtMs <= E2E_EVIDENCE_MAX_AGE_MS) {
      return CONN_STATUS_GREEN;
    }
    // e2e 实证过期/缺失：退回黄（正在确认），不得显示绿。
    return CONN_STATUS_YELLOW;
  }
  if (connection === 'connecting' || connection === 'open' || connection === 'reconnecting') {
    return CONN_STATUS_YELLOW;
  }
  return CONN_STATUS_GRAY;
}

/** 状态点 UI 颜色（SessionListPage/SettingsPage 共用；与 Android 对齐）。 */
export function connStatusColor(status: string): string {
  if (status === CONN_STATUS_GREEN) { return T('success'); }
  if (status === CONN_STATUS_YELLOW) { return T('warning'); }
  if (status === CONN_STATUS_RED) { return T('danger'); }
  return T('textTertiary');
}

/** 状态点文本（含"上次在线"如实呈现；息屏期 PC 离线不得伪装在线）。 */
export function connStatusText(status: string, connection: string, lastOnlineAtMs: number, nowMs: number,
  lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (status === CONN_STATUS_GREEN) { return t.connGreen; }
  if (status === CONN_STATUS_RED) { return t.connRed; }
  if (status === CONN_STATUS_YELLOW) {
    if (connection === 'reconnecting') { return t.connReconnecting; }
    if (connection === 'open') { return t.connHandshaking; }
    return t.connConnecting;
  }
  if (lastOnlineAtMs > 0) {
    return uiFormat(t.connDisconnectedWithLast, 'time', formatLastOnline(lastOnlineAtMs, nowMs));
  }
  return t.connDisconnected;
}

/**
 * 0.3.3 P0：E2E 就绪状态（设置→连接保活卡）。按既有 connStatus 判定（不新造状态）：
 * 绿色（已连接 + 有未过期 E2E 实证）→「端到端加密已就绪」；其余（非绿/异常/未连接）→「端到端加密未就绪」。
 */
export function e2eStatusText(connStatus: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  return connStatus === CONN_STATUS_GREEN ? t.connE2eReady : t.connE2eNotReady;
}

/**
 * 0.3.3 P0：会话列表 E2E 异常警告（仅 connection=authenticated 但绿色未成立时追加）；
 * 连接中/握手/重连中（yellow 且非 authenticated）沿用原状态文案不重复警告；正常（绿色）不显示。
 */
export function sessionListE2eWarningText(connStatus: string, connection: string, lang: string = 'zh-Hans'): string {
  if (connection === 'authenticated' && connStatus !== CONN_STATUS_GREEN) {
    return uiTexts(lang).connE2eNotReady;
  }
  return '';
}

/** "上次在线 HH:MM"（本机时区 24h 制）。 */
export function formatLastOnline(atMs: number, nowMs: number): string {
  void nowMs;
  if (atMs <= 0) { return ''; }
  const d: Date = new Date(atMs);
  const hh: string = ('' + d.getHours()).padStart(2, '0');
  const mm: string = ('' + d.getMinutes()).padStart(2, '0');
  return hh + ':' + mm;
}

/**
 * 2026-12-25 需求方：设置页“连接保活”卡专用“上次在线 HH:MM”。
 * 已配对且 lastOnlineAtMs>0 时始终生成（连接正常/中继/直连均显示；不依赖 connection !== 'authenticated'）；
 * 未配对/无实证返回空串（设置页不渲染占位）；与旧 lastOnlineText（离线语义，列表已不使用）隔离。
 */
export function settingsLastOnlineLine(paired: boolean, lastOnlineAtMs: number,
  lang: string = 'zh-Hans', nowMs: number = Date.now()): string {
  if (paired !== true || !(lastOnlineAtMs > 0)) { return ''; }
  // lastOnlinePrefix 仅含“上次在线 ”（无 {time} 占位）；直接拼接 HH:MM，避免 uiFormat 失去时间。
  return uiTexts(lang).lastOnlinePrefix + formatLastOnline(lastOnlineAtMs, nowMs);
}
