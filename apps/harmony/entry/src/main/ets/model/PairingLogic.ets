/**
 * PairingLogic：配对确认窗口与 relay 空闲关闭的纯逻辑（主机测试可直接复算，不依赖 ArkUI/Kit）。
 *
 * 对齐依据（只读，2026-12-19 核对）：
 *  - DshMobile/packages/relay/src/relay.ts：连接（含 pair 通道）无应用帧超过 idleTimeoutMs（默认 120000ms）
 *    即以 ws.close(1001, 'idle timeout') 关闭；配对通道唯一合法应用帧是 pair/e2e，SAS 等待期间无应用帧。
 *  - 测试轮 offer 脚本（DshMobile/probe/run/阶段-isolated-voice-stack/scripts/common.mjs）pairingTtlSec=300，
 *    QR 的 exp 为 Unix 秒；gateway 侧 offer 过期时间晚于 relay 的 120s idle。
 *
 * 结论：app 侧在“pair 连接建立时间”起算一个安全确认截止 = min(连接建立 + 110s, QR exp)，
 * 110s 比 relay 120s idle 提前 10s；到截止仍未确认则主动关闭连接并提示重新生成二维码，
 * relay 1001 idle close 在配对阶段同样映射为超时提示，而不是笼统“配对失败：请重试”。
 */
// 0.3.0 四语言全界面：统一文案入口（函数末可选 lang 参数，缺省 zh-Hans）。
import { uiFormat, uiTexts } from './UiTexts';

export const PAIR_CONFIRM_SAFE_WINDOW_MS: number = 110000;
export const PAIR_IDLE_CLOSE_CODE: number = 1001;
export const PAIR_TIMEOUT_MESSAGE: string = uiTexts('zh-Hans').pairTimeoutMessage;

/**
 * 配对确认截止（毫秒时间戳）：取“连接建立 + 安全窗口”与“QR exp（秒→毫秒）”中更早者。
 * 72.7s 的 SAS 等待（测试轮 通过路径）远早于 110s 截止，不会被误杀；若 QR 剩余更短则以 QR exp 为准。
 */
export function pairConfirmDeadlineMs(connectedAtMs: number, qrExpSec: number,
  safeWindowMs: number = PAIR_CONFIRM_SAFE_WINDOW_MS): number {
  const windowMs: number = safeWindowMs > 0 ? safeWindowMs : PAIR_CONFIRM_SAFE_WINDOW_MS;
  const windowDeadline: number = connectedAtMs + windowMs;
  if (typeof qrExpSec === 'number' && Number.isFinite(qrExpSec) && qrExpSec > 0) {
    const qrDeadline: number = qrExpSec * 1000;
    return qrDeadline < windowDeadline ? qrDeadline : windowDeadline;
  }
  return windowDeadline;
}

/** 剩余秒数（向上取整，最小 0）：用于 SAS/等待页倒计时。 */
export function pairConfirmRemainingSec(deadlineMs: number, nowMs: number): number {
  const diff: number = deadlineMs - nowMs;
  if (!(diff > 0)) { return 0; }
  return Math.ceil(diff / 1000);
}

/** 是否已到/超过确认截止。 */
export function isPairConfirmExpired(deadlineMs: number, nowMs: number): boolean {
  return nowMs >= deadlineMs;
}

/** 配对阶段 relay 关闭是否属于 idle 超时（按 close code 1001 或 reason/message 匹配）。 */
export function isPairIdleClose(code: number, reason: string): boolean {
  if (code === PAIR_IDLE_CLOSE_CODE) { return true; }
  if (typeof reason === 'string' && reason.toLowerCase().indexOf('idle timeout') >= 0) { return true; }
  return false;
}

/** SAS/等待页的倒计时提示文案（剩余 0 秒时仍显示 0）。 */
export function pairCountdownText(remainingSec: number, lang: string = 'zh-Hans'): string {
  const sec: number = remainingSec > 0 ? remainingSec : 0;
  return uiFormat(uiTexts(lang).pairCountdown, 'n', String(sec));
}

/** 配对失败区文案：超时/过期提示直接展示，其它错误保留“配对失败：”前缀。 */
export function pairFailureDisplay(error: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (error === undefined || error === null || error.length === 0) { return t.pairFailRetry; }
  if (error.indexOf(t.pairTimeoutMessage) === 0 || error.indexOf(t.errPairingExpired) === 0
    || error.indexOf(t.pairUnsupportedVersionPrefix) === 0) { return error; }
  return t.pairFailPrefix + error;
}

/**
 * 项目组 2026-12-22 补充安排（项目组 需求，并入 迭代）：配对成功后页面自动跳回会话列表。
 * 触发锚点 = pairingState 首次进入 'done'（凭据下发/配对成功卡出现；绿点 E2E
 * 就绪紧随其后在列表页点亮）。延迟 PAIR_SUCCESS_AUTO_RETURN_DELAY_MS 让用户
 * 看到「配对成功」反馈。prev === 'done' 防重复触发；重进配对页（初始即 done）
 * 不会触发（prev 首值即 done）。
 */
export const PAIR_SUCCESS_AUTO_RETURN_DELAY_MS: number = 1000;

export function shouldAutoReturnToSessionList(prevPairingState: string, pairingState: string): boolean {
  return pairingState === 'done' && prevPairingState !== 'done';
}
