/**
 * 竖屏锁设置纯逻辑（0.3.0 vc17）：
 *  - 默认开启（锁竖屏），与旧版固定竖屏体验一致；
 *  - 关闭后请求 AUTO_ROTATION（跟随传感器自动旋转，四方向），
 *    不使用 UNSPECIFIED（SDK：由系统决定，不主动跟随传感器，实测关锁后横放不旋转）。
 * 本文件不依赖 ArkUI/Kit，主机测试可直接复算。
 */

/** Preferences 新键（追加式，不在既有冻结键清单内）。 */
export const PORTRAIT_LOCK_KEY: string = 'portraitLockEnabled';
/** 默认开启：缺省/损坏值按锁竖屏处理（仅显式 false 关闭）。 */
export const PORTRAIT_LOCK_DEFAULT: boolean = true;
/** 方向请求常量（运行时映射到 window.Orientation.PORTRAIT / AUTO_ROTATION）。 */
export const ORIENTATION_REQUEST_PORTRAIT: string = 'PORTRAIT';
export const ORIENTATION_REQUEST_AUTO_ROTATION: string = 'AUTO_ROTATION';

export function normalizePortraitLockEnabled(value: boolean): boolean {
  return value !== false;
}

/** 开关值 → 方向请求常量；开启=PORTRAIT（锁竖屏），关闭=AUTO_ROTATION（跟随传感器可旋转）。 */
export function orientationRequestFor(lockEnabled: boolean): string {
  return normalizePortraitLockEnabled(lockEnabled)
    ? ORIENTATION_REQUEST_PORTRAIT
    : ORIENTATION_REQUEST_AUTO_ROTATION;
}
