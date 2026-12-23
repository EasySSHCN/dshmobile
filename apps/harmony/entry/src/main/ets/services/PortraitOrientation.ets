/** 竖屏锁窗口应用（仅做窗口方向调用；纯逻辑在 model/OrientationLogic.ets）。 */
import { window } from '@kit.ArkUI';
import { ORIENTATION_REQUEST_PORTRAIT, orientationRequestFor } from '../model/OrientationLogic';

/** 开关值 → ArkUI 方向常量（开启 PORTRAIT 锁竖屏 / 关闭 AUTO_ROTATION 跟随传感器）。 */
export function windowOrientationFor(lockEnabled: boolean): window.Orientation {
  return orientationRequestFor(lockEnabled) === ORIENTATION_REQUEST_PORTRAIT
    ? window.Orientation.PORTRAIT
    : window.Orientation.AUTO_ROTATION;
}

/** 即时应用窗口方向；调用失败由调用方决定是否记录，不改变持久化值。 */
export function applyPortraitLockToWindow(win: window.Window, lockEnabled: boolean): Promise<void> {
  return win.setPreferredOrientation(windowOrientationFor(lockEnabled));
}
