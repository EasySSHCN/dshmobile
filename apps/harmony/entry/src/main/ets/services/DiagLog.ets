/**
 * DiagLog：脱敏诊断开关管线（设置页“脱敏诊断日志”开关 → setEnabled）。
 * 关闭时不输出任何诊断；开启时仅输出 common/Diagnostics 生成的白名单字段行：
 * `{ts,event,result,bytes,durationMs}`，不记录 token/正文/图片/音频/密钥。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { buildDiagLine } from '../common/Diagnostics';

const DOMAIN: number = 0x0000;
const TAG: string = 'DshMobileDiag';

class DiagState {
  static enabled: boolean = false;
}

export function setDiagnosticsEnabled(enabled: boolean): void {
  DiagState.enabled = enabled;
}

export function isDiagnosticsEnabled(): boolean {
  return DiagState.enabled;
}

/** 记录一条脱敏诊断事件（未开启时直接丢弃）。 */
export function diagRecord(event: string, result: string, bytes: number = 0, durationMs: number = 0): void {
  if (!DiagState.enabled) { return; }
  try {
    hilog.info(DOMAIN, TAG, '%{public}s', buildDiagLine(event, result, bytes, durationMs, Date.now()));
  } catch (e) {
    // 诊断失败不影响业务
  }
}

const LIFE_TAG: string = 'DshMobileLife';

/**
 * r2D 运行时取证锚点（lan-activation-wiring，项目组 门禁升级令）：
 * 常开轻量生命周期日志——不走 diagnosticLogging 门（r2C 窗口实证：diag 关 ⇒ hilog 零运行时行，
 * "接线在包内跑没跑"无法判定）。只打事件名与白名单短语/计数（无 token/正文/地址/密钥），
 * 频率受控（tick 只在实际拉取时记，非每次空转）。
 */
export function lifecycleLog(event: string, detail: string = ''): void {
  try {
    hilog.info(DOMAIN, LIFE_TAG, '%{public}s %{public}s', event, detail);
  } catch (e) {
    // 日志失败不影响业务
  }
}
