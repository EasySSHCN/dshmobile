/**
 * CachedOfflineLogic：已配对但断连/重连中时的会话列表显示决策（0.3.2 P0；纯逻辑可 host 单测）。
 *  - 有本地已加载 sessions 缓存：不整页替换 → 显示缓存列表 + 顶部连接状态 + “离线/连接中，显示上次列表”横幅 + “重新连接”；
 *  - 无缓存（首次/无历史）：保留原全屏连接中/离线 + “重新连接”；
 *  - 普通断连用“重新连接”；“重新配对”仅在未配对/失效（!paired）时出现；
 *  - 未认证时新建/发送等需连接操作禁用；列表可读/可滚动（由页面保留列表与状态行）。
 */
export function shouldShowFullScreenConnection(paired: boolean, connection: string, demoMode: boolean,
  cachedSessionCount: number): boolean {
  return paired === true && connection !== 'authenticated' && demoMode !== true && !(cachedSessionCount > 0);
}

export function shouldShowCachedSessionBanner(paired: boolean, connection: string, demoMode: boolean,
  cachedSessionCount: number): boolean {
  return paired === true && connection !== 'authenticated' && demoMode !== true && cachedSessionCount > 0;
}

/** 未认证时禁止需连接操作（新建/发送）；列表只读可滚动不受此限。 */
export function canUseConnectedActions(connection: string, demoMode: boolean): boolean {
  return connection === 'authenticated' && demoMode !== true;
}

/** 重连进行中（点击“重新连接”后的连接中/握手/重连）：展示精确文案“正在连接电脑端”（四语言对应）。 */
export function isConnectingInProgress(connection: string): boolean {
  return connection === 'connecting' || connection === 'open' || connection === 'reconnecting';
}

/** “重新配对”仅在未配对/失效时出现；普通断连只用“重新连接”。 */
export function shouldShowRepairPairing(paired: boolean): boolean {
  return paired !== true;
}

/** 缓存列表在断连时仍可读（已配对且缓存非空）；不因 connection 非 authenticated 清空。 */
export function cachedSessionsReadable(paired: boolean, cachedSessionCount: number): boolean {
  return paired === true && cachedSessionCount > 0;
}
