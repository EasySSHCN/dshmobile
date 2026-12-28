/**
 * LanRecheckScheduler：LAN 直连 60s 周期复查调度（M-04；Kit-free，可注入 timer port 供主机测试）。
 *
 * 生命周期（SessionService 接线）：
 *  - onDirectReady → start()（DIRECT-LAN/DIRECT-REMOTE 建立后每 LAN_KEEPALIVE_RECHECK_MS 触发一次）；
 *  - onDirectLost / onDirectTerminal / 非直连态（onTransportChange）/ 关闭开关 / disconnect / setup 重置 → stop()。
 *  - 同一时刻单飞（inFlight），上一轮未完成时本轮跳过；任务异常在内部吞掉（由 recheckDirect 记录探测失败）。
 */
export interface LanRecheckTimerPort {
  schedule(handler: () => void, intervalMs: number): number;
  cancel(id: number): void;
}

export class LanRecheckScheduler {
  private readonly port: LanRecheckTimerPort;
  private readonly task: () => Promise<void>;
  private readonly intervalMs: number;
  private timerId: number = -1;
  private inFlight: boolean = false;

  constructor(port: LanRecheckTimerPort, task: () => Promise<void>, intervalMs: number = 60000) {
    this.port = port;
    this.task = task;
    this.intervalMs = intervalMs;
  }

  start(): void {
    if (this.timerId >= 0) { return; }
    this.timerId = this.port.schedule(() => { this.tick(); }, this.intervalMs);
  }

  stop(): void {
    if (this.timerId >= 0) {
      this.port.cancel(this.timerId);
      this.timerId = -1;
    }
  }

  isActive(): boolean { return this.timerId >= 0; }

  intervalMsValue(): number { return this.intervalMs; }

  /** 供真实 timer 或 fake timer 手动触发一轮（单飞守卫）。 */
  tick(): void {
    if (this.inFlight) { return; }
    this.inFlight = true;
    try {
      this.task().then(() => {
        this.inFlight = false;
      }).catch(() => {
        this.inFlight = false;
      });
    } catch (e) {
      this.inFlight = false;
    }
  }
}
