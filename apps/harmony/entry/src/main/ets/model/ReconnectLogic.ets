/**
 * ReconnectLogic：配对成功后的首连延迟、设备认证瞬时失败退避重试与终态判定（纯逻辑，可主机复算）。
 *
 * 依据（只读，2026-12-19 核对测试轮证据）：
 *  - 测试轮 bridge 日志：配对 finish 于 04:58:27.068Z 转交给 app，bridge 的 device register
 *    直到 04:58:27.640Z 才发生（command_ack .668Z）；relay 的 device.hello 认证查 store.getDevice(deviceId)，
 *    记录不存在时 rejectAndClose('unauthenticated', {closeCode:1008})。
 *  - 因此配对 finish 后立即 connect 会偶发 1008/unauthenticated；RelayClient 将 1008 视为终态并停止自动重连，
 *    UI 立刻显示“设备认证失败，请重新配对”，只能手动重连。
 *  - 设备被吊销/替换时 relay 以 4001 关闭（store 记录不存在或 token 变化），属于终态，不自动重试。
 *
 * 修复：配对成功后先短暂等待（默认 800ms，覆盖测试轮观测到的 ~0.57s 注册延迟）再首连；
 * 若首连仍以 1008/unauthenticated（且非 4001）失败，则按 500ms→1500ms 自动重试，最多 2 次；
 * 期间 UI 保持“正在连接…”且不显示认证失败红字；重试耗尽或被吊销(4001)才明确报错。
 */
import { uiTexts } from './UiTexts';

export const POST_PAIR_CONNECT_DELAY_MS: number = 800;
export const DEVICE_AUTH_RETRY_BACKOFF_MS: number[] = [500, 1500];
export const DEVICE_AUTH_MAX_RETRIES: number = 2;

export const DEVICE_AUTH_FAILED_TEXT: string = uiTexts('zh-Hans').errAuthFailed;
export const DEVICE_CONNECTING_TEXT: string = uiTexts('zh-Hans').connConnecting;

/** 可退避重试的设备认证错误码（仅 relay error 帧的 unauthenticated）。 */
export function isRetryableDeviceAuthCode(code: string): boolean {
  return code === 'unauthenticated';
}

/**
 * relay 终端关闭是否属于“设备尚未注册/认证暂未生效”的瞬时 1008。
 * RelayClient 的 offline detail 形如 `terminal 1008 unauthenticated`；
 * 1008 伴随其它错误码（如 invalid_argument）不算认证瞬时失败。4001 为吊销，单独判定。
 */
export function isTransientDeviceAuthOffline(state: string, detail: string): boolean {
  if (state !== 'offline' || typeof detail !== 'string') { return false; }
  if (detail.indexOf('terminal 1008') < 0) { return false; }
  return detail.indexOf('unauthenticated') >= 0;
}

/** relay 终端关闭 4001：设备已被吊销/顶替（unauthenticated），绝不自动重试。 */
export function isRevokedDeviceOffline(state: string, detail: string): boolean {
  if (state !== 'offline' || typeof detail !== 'string') { return false; }
  return detail.indexOf('terminal 4001') >= 0;
}

/** retriesDone = 已做过的认证重试次数；最多重试 DEVICE_AUTH_MAX_RETRIES 次。 */
export function shouldRetryDeviceAuth(retriesDone: number): boolean {
  return retriesDone >= 0 && retriesDone < DEVICE_AUTH_MAX_RETRIES;
}

/** 下一次认证重试延迟：500ms → 1500ms（越界钳到最后一档）。 */
export function deviceAuthRetryDelayMs(retriesDone: number): number {
  let idx: number = retriesDone < 0 ? 0 : retriesDone;
  if (idx >= DEVICE_AUTH_RETRY_BACKOFF_MS.length) { idx = DEVICE_AUTH_RETRY_BACKOFF_MS.length - 1; }
  return DEVICE_AUTH_RETRY_BACKOFF_MS[idx];
}

/** 连接处于进行中/已就绪时，禁止并发重复发起 connect。 */
export function isLiveDeviceConnectionState(state: string): boolean {
  return state === 'connecting' || state === 'open' || state === 'authenticated';
}
