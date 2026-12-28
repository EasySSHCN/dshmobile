/**
 * LanDirectLifecycle（R-01 / R-04）：SessionService 直连生命周期状态与 60s recheck 调度的 Kit-free 组合层。
 *
 * 把「直连就绪 / 丢失 / 终态 / 非直连态回落 / 60s 调度启停 / UI 连接回调」从 SessionService 下沉到
 * 可注入、可主机测试的纯逻辑类，避免 SessionService 与 LanTransportManager 组合路径（R-01）只靠源码锚点。
 *
 * 语义：
 *  - onDirectReady：directReady=true、记录句柄、启动 60s recheck、回调 connection authenticated、通知 onReady（重放）；
 *  - onDirectLost（非终态关闭/协议错）：停 recheck、directReady=false、清句柄、回调 connection open、通知 onLost；
 *  - onTransportChange：非直连态（relay）清 directReady/句柄并停 recheck；直连态保持；
 *  - onDirectTerminal：停 recheck、清 directReady/句柄，由上层（SessionService）停 relay 重连并置 host_offline；
 *  - clear：关闭开关/disconnect/setup 时清状态并停调度。
 */
import { LanDirectTransport } from '../services/LanTransportManager';
import { LAN_KEEPALIVE_RECHECK_MS, isDirectTransport } from './LanTransportLogic';
import { LanRecheckScheduler, LanRecheckTimerPort } from './LanRecheckScheduler';

export interface LanDirectLifecycleCallbacks {
  /** 传输状态诊断（脱敏）。 */
  onTransportDiag: (state: string, detail: string) => void;
  /** 对外连接状态（AppStore onConnection）。 */
  onConnection: (state: string, detail: string) => void;
  /** 直连就绪后上层动作（前期裁定 重放未交给传输的密封帧）。 */
  onReady: (transport: LanDirectTransport) => void;
  /** 直连非终态丢失诊断。 */
  onLostDiag: (code: number, lastErrorCode: string) => void;
  /** 直连终态：上层停 relay 重连、清 E2E、回调 host_offline。 */
  onTerminal: (code: number, lastErrorCode: string) => void;
}

export class LanDirectLifecycle {
  private readonly callbacks: LanDirectLifecycleCallbacks;
  private readonly scheduler: LanRecheckScheduler;
  private directReady: boolean = false;
  private directTransport?: LanDirectTransport;

  constructor(port: LanRecheckTimerPort, recheckTask: () => Promise<void>, callbacks: LanDirectLifecycleCallbacks) {
    this.callbacks = callbacks;
    this.scheduler = new LanRecheckScheduler(port, recheckTask, LAN_KEEPALIVE_RECHECK_MS);
  }

  isReady(): boolean { return this.directReady; }

  getTransport(): LanDirectTransport | undefined { return this.directTransport; }

  isRecheckActive(): boolean { return this.scheduler.isActive(); }

  /** manager onTransportChange 回调。 */
  onTransportChange(state: string, detail: string): void {
    this.callbacks.onTransportDiag(state, detail);
    if (!isDirectTransport(state)) {
      this.directReady = false;
      this.directTransport = undefined;
      this.scheduler.stop();
    }
    this.callbacks.onConnection(this.directReady ? 'authenticated' : 'open', 'lan ' + state);
  }

  /** manager onDirectReady 回调（device.welcome 已过）。 */
  onDirectReady(transport: LanDirectTransport): void {
    this.directReady = true;
    this.directTransport = transport;
    this.scheduler.start();
    this.callbacks.onConnection('authenticated', 'e2e ready (direct-lan)');
    this.callbacks.onReady(transport);
  }

  /** manager onDirectLost 回调（非终态关闭/协议错）：立即清状态并停调度，管理器已由自身回退 relay。 */
  onDirectLost(code: number, lastErrorCode: string): void {
    this.scheduler.stop();
    this.directReady = false;
    this.directTransport = undefined;
    this.callbacks.onLostDiag(code, lastErrorCode);
    this.callbacks.onConnection('open', 'lan direct lost');
  }

  /** manager onDirectTerminal 回调（1008/4000/4001/forbidden 等）：清状态并交给上层执行终态红线。 */
  onDirectTerminal(code: number, lastErrorCode: string): void {
    this.scheduler.stop();
    this.directReady = false;
    this.directTransport = undefined;
    this.callbacks.onTerminal(code, lastErrorCode);
  }

  /** 关闭开关 / disconnect / setup 重置。 */
  clear(): void {
    this.scheduler.stop();
    this.directReady = false;
    this.directTransport = undefined;
  }
}
