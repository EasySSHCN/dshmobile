/**
 * FastPairingLogic：0.2.2「快速配对（自动确认 SAS）」的纯逻辑与共享文案。
 *
 * 安全边界（与 Android 统一约定，必须逐字一致）：
 *  - 默认关闭；设置项只在本次由扫码/粘贴显式发起的配对中生效，且开关值在提交时快照固定。
 *  - 仅跳过人工点「一致，确认配对」：不改加密/PAKE/SAS 计算，不绕过服务器校验，不改变确认帧发送顺序。
 *  - SAS 出现后至少展示 1200ms，再触发一次自动确认；用户手动确认/取消、失败/超时/过期均立即取消定时器。
 *  - 已配对连接、重连、非显式配对入口一律不自动确认。
 *
 * 本文件不依赖 ArkUI/Kit，主机测试可直接复算；真实定时器在 AppStore 注入。
 */

import { uiTexts } from './UiTexts';

/** 设置项持久化键（Boolean，默认 false）。 */
export const FAST_PAIRING_AUTO_CONFIRM_KEY: string = 'fastPairingAutoConfirm';
/** 设置项标题（zh-Hans 兼容常量；运行时取 activeUiTexts().fastPairingTitle）。 */
export const FAST_PAIRING_AUTO_CONFIRM_TITLE: string = uiTexts('zh-Hans').fastPairingTitle;
/** 设置项说明（zh-Hans 兼容常量；运行时取 activeUiTexts().fastPairingDesc）。 */
export const FAST_PAIRING_AUTO_CONFIRM_DESCRIPTION: string = uiTexts('zh-Hans').fastPairingDesc;
/** SAS 出现后至少短暂展示的毫秒数（透明参考窗口），随后自动发送原确认动作。 */
export const FAST_PAIRING_SAS_VISIBLE_MS: number = 1200;

/** 偏好值归一化：仅显式 true 才开启；缺省、损坏或非布尔值一律按默认 false。 */
export function normalizeFastPairingAutoConfirm(value: boolean): boolean {
  return value === true;
}

/**
 * A1 本机确认门：邀请带 requireLocalSasConfirm=true 时禁止快速配对自动确认，
 * 必须由用户在手机手动核对 SAS 并确认（电脑端还需在一次性卡片确认）。门关闭时保持原快速配对。
 */
export function fastPairingAutoConfirmAllowed(settingOn: boolean, requireLocalSasConfirm: boolean): boolean {
  return normalizeFastPairingAutoConfirm(settingOn) && requireLocalSasConfirm !== true;
}

/** 定时器抽象：AppStore 注入 setTimeout/clearTimeout；主机测试注入假 timer（不真实 sleep）。 */
export interface FastPairingScheduler {
  schedule(callback: () => void, delayMs: number): number;
  cancel(handle: number): void;
}

/**
 * 快速配对自动确认状态机（每次显式配对一个实例状态；AppStore 持有单例并在提交时 begin）。
 *
 * 状态：
 *  - begin(explicit, settingOn)：提交时快照显式标志与开关值，取消旧定时器并激活本次会话；
 *  - onSasShown(cb)：仅显式 + 开关开启 + 尚未确认/取消时，在 1200ms 后回调一次；
 *  - onManualConfirm()/onCancelOrFailure()：取消未触发定时器并封闭本次会话，之后不再自动确认；
 *  - reset()：配对结束/清理时彻底复位。
 *
 * 防重复：token 在 schedule/cancel/begin 时递增；旧回调即使被错误触发也会被 token 校验丢弃。
 */
export class FastPairingAutoConfirm {
  private readonly scheduler: FastPairingScheduler;
  private readonly now: () => number;
  private explicit: boolean = false;
  private settingOn: boolean = false;
  private sasShownAtMs: number = -1;
  private timerHandle: number = -1;
  private autoConfirmed: boolean = false;
  private closed: boolean = false;
  private token: number = 0;

  constructor(scheduler: FastPairingScheduler, now: () => number) {
    this.scheduler = scheduler;
    this.now = now;
  }

  /**
   * 显式配对提交时调用：快照本次开关值并清理上一次会话的定时器。
   * requireLocalSasConfirm=true（A1 本机确认门启用）时强制本次不自动确认。
   */
  begin(explicit: boolean, settingOn: boolean, requireLocalSasConfirm: boolean = false): void {
    this.cancelPending();
    this.explicit = explicit;
    this.settingOn = fastPairingAutoConfirmAllowed(settingOn, requireLocalSasConfirm);
    this.sasShownAtMs = -1;
    this.autoConfirmed = false;
    this.closed = false;
  }

  /**
   * SAS 已显示：符合条件时调度 1200ms 后回调一次并返回 true；否则不调度并返回 false。
   * 重复调用不会产生第二个定时器。
   */
  onSasShown(onAutoConfirm: () => void): boolean {
    if (!this.explicit || !this.settingOn || this.closed || this.autoConfirmed
      || this.sasShownAtMs >= 0 || this.timerHandle >= 0) {
      return false;
    }
    this.sasShownAtMs = this.now();
    const scheduledToken: number = ++this.token;
    this.timerHandle = this.scheduler.schedule(() => {
      if (scheduledToken !== this.token) { return; }
      this.timerHandle = -1;
      if (!this.shouldAutoConfirm()) { return; }
      this.token++;
      this.autoConfirmed = true;
      this.sasShownAtMs = -1;
      onAutoConfirm();
    }, FAST_PAIRING_SAS_VISIBLE_MS);
    return true;
  }

  /** 用户主动确认：取消未触发定时器，之后不再自动确认（避免重复 confirm）。 */
  onManualConfirm(): void {
    this.cancelPending();
    this.closed = true;
    this.sasShownAtMs = -1;
  }

  /** 用户取消、失败、超时、过期、断线或页面退出：取消定时器并封闭本次会话。 */
  onCancelOrFailure(): void {
    this.cancelPending();
    this.closed = true;
    this.sasShownAtMs = -1;
  }

  /** 配对成功/彻底清理：取消定时器并复位全部会话状态。 */
  reset(): void {
    this.cancelPending();
    this.explicit = false;
    this.settingOn = false;
    this.sasShownAtMs = -1;
    this.autoConfirmed = false;
    this.closed = false;
  }

  isExplicit(): boolean { return this.explicit; }
  isSettingOnSnapshot(): boolean { return this.settingOn; }
  isArmed(): boolean { return this.timerHandle >= 0; }
  hasAutoConfirmed(): boolean { return this.autoConfirmed; }
  isClosed(): boolean { return this.closed; }

  private cancelPending(): void {
    this.token++;
    if (this.timerHandle >= 0) {
      this.scheduler.cancel(this.timerHandle);
      this.timerHandle = -1;
    }
  }

  private shouldAutoConfirm(): boolean {
    if (!this.explicit || !this.settingOn || this.closed || this.autoConfirmed || this.sasShownAtMs < 0) {
      return false;
    }
    return this.now() - this.sasShownAtMs >= FAST_PAIRING_SAS_VISIBLE_MS;
  }
}
