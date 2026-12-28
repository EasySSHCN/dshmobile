/**
 * 0.3.1 合规修复②：匿名统计标识重置纯逻辑（不依赖系统 Kit，主机可测）。
 *
 * 语义：生成新的合法匿名标识并写入；清空统计上报去抖基线（上次尝试时间/版本）；
 * 不触碰 usageStatsEnabled 开关（保持用户当前设置）。旧值缺失/非法时同样可用。
 */
import {
  ANON_ID_KEY,
  STATS_LAST_ATTEMPT_AT_KEY,
  STATS_LAST_ATTEMPT_VERSION_KEY,
  STATS_ENABLED_KEY,
  isValidAnonId,
  makeAnonId
} from './TelemetryLogic';

export interface AnonPrefsPort {
  getString(key: string): string;
  putString(key: string, value: string): void;
  erase(key: string): void;
}

/**
 * 尝试用 randomBytes(16) 生成新 anonId 并写入。
 * - 旧值缺失/非法：新 id 合法即采用；
 * - 新 id 与旧值相同或非法：不改动任何键，返回 ''（调用方重试随机生成）。
 * 成功时仅写 ANON_ID_KEY 并删除两个去抖基线键；STATS_ENABLED_KEY 永不改写。
 */
export function applyAnonIdReset(port: AnonPrefsPort, randomBytes: Uint8Array): string {
  const oldRaw: string = port.getString(ANON_ID_KEY);
  const oldId: string = isValidAnonId(oldRaw) ? oldRaw : '';
  const fresh: string = makeAnonId(randomBytes);
  if (!isValidAnonId(fresh)) { return ''; }
  if (oldId.length > 0 && fresh === oldId) { return ''; }
  port.putString(ANON_ID_KEY, fresh);
  port.erase(STATS_LAST_ATTEMPT_AT_KEY);
  port.erase(STATS_LAST_ATTEMPT_VERSION_KEY);
  return fresh;
}

/** 重置后开关保持不变的断言辅助：返回当前开关原始值（用于测试/审计）。 */
export function readUsageStatsEnabledFlag(port: AnonPrefsPort): string {
  return port.getString(STATS_ENABLED_KEY);
}
