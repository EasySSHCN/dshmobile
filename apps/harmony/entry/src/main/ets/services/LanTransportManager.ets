/**
 * LanTransportManager：0.2.5 直连一期手机侧传输编排（纯逻辑，可注入探测/连接，主机测试可复算）。
 *
 * 职责（方案 docs/设计评审-直连一期-20261222.md §2.5/§4）：
 *  - 接收 relay 信令 `t:"lan"` 帧（PC 候选广播，relay 白名单 +1 后透传）；
 *  - 候选校验 + 候选类型感知门控（0.3.0 M1：host 同网段过滤一期口径零回归；srflx 跨网直通；
 *    非法候选落 RELAY，现状路径零影响）；
 *  - 直连通道尝试（wss + hostFp pin，LanDirectClient 同构 RelayClient）；
 *  - 三级状态机 DIRECT-LAN/DIRECT-REMOTE/RELAY（0.3.0 M1 三态全落：host 命中→LAN、
 *    srflx 命中→REMOTE）；3 次探测失败（2s/次）→ 静默回退 RELAY；
 *    RELAY 态连续 2 次探测成功（迟滞防抖）→ 迁回目标直连态；
 *  - 0.3.0 M1：候选按 priority 降序串行探测队列（单飞守卫；同 gen 多候选逐个尝试，
 *    命中即胜出清队）；
 *  - 候选消费口径（R9-03 纠偏）：只消费 bridge 经 lan_offer 下发的候选（SessionService
 *    handleLanFrame → onLanFrame）；手机不做主动 STUN 探测。enqueueExternal 仅保留为测试/复用入口，
 *    产品调用链不再调用。
 *  - 终态红线：直连关闭码 1008/4000/4001 或错误码 unauthenticated/forbidden/conflict
 *    停止一切自动重连/迁移（与 RelayLogic 终态表同表，不伪装在线红线延续）；
 *  - 直连就绪后回调 onDirectReady（上层不发新 hs、只重放未 ack 队列）。
 *
 * 探测/连接/关闭均经注入接口（LanTransportHooks），SessionService 注入真实实现，
 * 主机单测注入桩——本文件不 import 任何 Kit。
 */
import {
  LAN_CANDIDATE_TYPE_HOST,
  LAN_KEEPALIVE_RECHECK_MS,
  LAN_PROBE_TIMEOUT_MS,
  LAN_TRANSPORT_DIRECT_LAN,
  LAN_TRANSPORT_RELAY,
  LanCandidate,
  isDirectTransport,
  nextTransportStateOnProbeFail,
  nextTransportStateOnProbeOk,
  parseLanOfferFrame,
  pickMatchingLocalAddr,
  shouldAttemptCandidate,
  shouldFallbackToRelayOnClose,
  sortByCandidatePriority,
  validateLanCandidate
} from '../model/LanTransportLogic';

/** 直连客户端最小接口（真实实现 = services/LanDirectClient；测试注入桩实现同形状）。 */
export interface LanDirectTransport {
  isConnected(): boolean;
  isAuthenticated(): boolean;
  sendRaw(text: string): boolean;
  close(): void;
}

/** 编排回调（SessionService 按此接线）。 */
export interface LanTransportHooks {
  /** 发起直连：返回通道句柄（异步建连由实现内部驱动；失败/关闭经 onClose 报回）。 */
  connectDirect: (candidate: LanCandidate) => Promise<LanDirectTransport>;
  /** 探测候选可达性（TCP+TLS 握手一次，≤2s；主机测试注入桩）。 */
  probe: (candidate: LanCandidate, timeoutMs: number) => Promise<boolean>;
  /** 状态机迁移通知（UI 展示"局域网直连/中继连接"标签 + 诊断）。 */
  onTransportChange: (state: string, detail: string) => void;
  /** 直连就绪（已 device.welcome）：上层不发新 hs、只重放未 ack 队列。 */
  onDirectReady: (transport: LanDirectTransport) => void;
  /** 直连非终态关闭：上层可决定是否立即回退（本管理器自己驱动 3 次失败阈值）。 */
  onDirectLost: (code: number, lastErrorCode: string) => void;
  /** 直连终态：上层停止一切自动重连（0.2.3 红线）。 */
  onDirectTerminal: (code: number, lastErrorCode: string) => void;
  /** 应用帧透传（直连通道上收到的 hs/e2e 帧，路由到 SessionService.handleFrame）。 */
  onDirectFrame: (text: string) => void;
}

export class LanTransportManager {
  private readonly hooks: LanTransportHooks;
  private transport: string = LAN_TRANSPORT_RELAY;
  private candidate?: LanCandidate;
  private direct?: LanDirectTransport;
  private consecutiveFailures: number = 0;
  private consecutiveOk: number = 0;
  private gen: number = -1;
  private lastErrorCode: string = '';
  private switching: boolean = false;
  /** 探测/建连进行中的候选（去重输入：探测中同候选再入队不重复探测）。 */
  private attempting?: LanCandidate;
  /** 0.3.0 M1：按 priority 降序的串行探测队列（每 gen 候选逐个尝试；单飞由 switching 守卫）。 */
  private probeQueue: LanCandidate[] = [];
  /** 0.3.0 M4：终态红线锁——直连终态（1008/4000/4001 等）后停止一切新候选尝试，close() 复位。 */
  private terminalLocked: boolean = false;

  constructor(hooks: LanTransportHooks) {
    this.hooks = hooks;
  }

  getTransport(): string { return this.transport; }

  /** 候选 gen 是否旧于已见最大 gen（旧 gen 不得触发 TOFU / 直连尝试）。 */
  isStaleGen(gen: number): boolean {
    return this.gen >= 0 && gen < this.gen;
  }

  getTransportDetail(): string {
    return this.transport + (this.candidate !== undefined
      ? ' candidate=' + this.candidate.addr + ':' + this.candidate.port + ' gen=' + this.candidate.gen : '');
  }

  /** relay 下发 lan 帧（SessionService.handleFrame 路由到这里）。非法帧静默丢弃（信令层不可信）。 */
  onLanFrame(text: string, localAddr: string | string[]): void {
    if (this.terminalLocked) { return; }
    const parsed = parseLanOfferFrame(text);
    if (!parsed.ok || parsed.candidate === undefined) { return; }
    const c: LanCandidate = parsed.candidate;
    // 旧 gen 候选防回放：只接受更新（≥）的候选代次。
    if (this.gen >= 0 && c.gen < this.gen) { return; }
    this.gen = c.gen;
    this.candidate = c;
    // 0.3.0 M1：候选类型感知门控（host 同网段过滤一期口径零回归；srflx 跨网直通）。
    if (!shouldAttemptCandidate(localAddr, c)) {
      // 不同网段/非法候选：落 RELAY（现状路径，不产生 UI 报错）
      if (isDirectTransport(this.transport)) { this.dropDirect('candidate_out_of_subnet'); }
      return;
    }
    // 2026-12-25：host 候选绑定到匹配的本地地址（TLSSocket.bind 用）；srflx 保持空（通配 bind）。
    if (c.type === LAN_CANDIDATE_TYPE_HOST) {
      c.localBindAddr = pickMatchingLocalAddr(localAddr, c);
    }
    // RELAY 态：入优先级队列并串行尝试直连（先探测再建连；成功两次才迁移，迟滞在状态机内）。
    // 入队无条件（切换进行中收到的候选也排队），排空由 switching 单飞守卫串行驱动。
    if (!isDirectTransport(this.transport)) {
      this.enqueueCandidate(c);
      if (!this.switching) { this.drainProbeQueue(); }
    }
  }

  /**
   * 外部产出的候选入队（通用入口；R9-03 纠偏后手机产品调用链不再使用——候选只来自
   * bridge lan_offer 的 onLanFrame 路径）。非法候选静默丢弃；RELAY 态且非切换中立即排空。
   */
  enqueueExternal(c: LanCandidate): void {
    if (this.terminalLocked) { return; }
    if (validateLanCandidate(c).length > 0) { return; }
    if (isDirectTransport(this.transport)) { return; }
    this.enqueueCandidate(c);
    if (!this.switching) { this.drainProbeQueue(); }
  }

  /** 入队（同 gen 内按 priority 降序；同 addr:port:type 去重——含探测中候选 this.attempting，多帧重播同候选不重复探测）。 */
  private enqueueCandidate(c: LanCandidate): void {
    if (this.attempting !== undefined && this.attempting.addr === c.addr && this.attempting.port === c.port
      && this.attempting.type === c.type) { return; }
    for (let i = 0; i < this.probeQueue.length; i++) {
      const q: LanCandidate = this.probeQueue[i];
      if (q.addr === c.addr && q.port === c.port && q.type === c.type) { return; }
    }
    this.probeQueue.push(c);
    this.probeQueue = sortByCandidatePriority(this.probeQueue);
  }

  /** 排空探测队列头（串行单飞：switching 守卫保证同一时刻只有一个候选在探测/建连）。 */
  private drainProbeQueue(): void {
    if (this.switching) { return; }
    const next: LanCandidate | undefined = this.probeQueue.shift();
    if (next === undefined) { return; }
    this.attemptDirect(next);
  }

  /** DIRECT-LAN/DIRECT-REMOTE 态周期校验（60s 或 gen 变更）：失败 3 次 → RELAY。 */
  async recheckDirect(localAddr: string | string[], nowMs: number): Promise<void> {
    void nowMs;
    if (!isDirectTransport(this.transport) || this.candidate === undefined) { return; }
    if (!shouldAttemptCandidate(localAddr, this.candidate)) { this.dropDirect('candidate_out_of_subnet'); return; }
    // 0.4.5 直连复查就地判活：链接存活且已认证时不再新建探测连接——探测本身是一条完整的
    // TLS+WS+auth 新连接（桥侧计一次 lan_ws 升级，直连稳定时被误计为「周期性重建」）。
    // 仅链接降级/断开时才走既有探测路径（3 败 → RELAY 回退语义不变）。
    if (this.direct !== undefined && this.direct.isConnected() && this.direct.isAuthenticated()) {
      this.recordProbe(true);
      return;
    }
    if (this.candidate.type === LAN_CANDIDATE_TYPE_HOST) {
      this.candidate.localBindAddr = pickMatchingLocalAddr(localAddr, this.candidate);
    }
    let ok: boolean = false;
    try {
      ok = await this.hooks.probe(this.candidate, LAN_PROBE_TIMEOUT_MS);
    } catch (e) {
      ok = false;
    }
    this.recordProbe(ok);
  }

  /** 直连通道应用帧路由（LanDirectClient 收到 device.welcome 后的业务帧）。 */
  onDirectClientFrame(text: string): void {
    this.hooks.onDirectFrame(text);
  }

  /** 直连关闭回调（LanDirectClient）。 */
  onDirectClientClose(code: number, lastErrorCode: string, manual: boolean): void {
    if (manual) { return; }
    if (!shouldFallbackToRelayOnClose(code, lastErrorCode)) {
      // 终态红线：停止一切自动重连/迁移（直连层不得把终态当网络抖动）。
      this.transport = LAN_TRANSPORT_RELAY;
      this.direct = undefined;
      this.terminalLocked = true;
      this.probeQueue = [];
      this.hooks.onTransportChange(this.transport, 'direct terminal ' + code);
      this.hooks.onDirectTerminal(code, lastErrorCode);
      return;
    }
    // 非终态直连通道关闭/协议错是确定性丢失，不是“探测失败一次”——立即退出 direct 态回 RELAY，
    // 允许新 gen lan_offer 重新入队尝试直连（或继续失败保持 relay）；避免 manager 卡在 direct 态、
    // 而 SessionService 已停 60s recheck 且候选被忽略导致无法恢复/回退。
    this.hooks.onDirectLost(code, lastErrorCode);
    this.dropDirect('direct lost ' + code);
  }

  private async attemptDirect(c: LanCandidate): Promise<void> {
    if (this.switching) { return; }
    this.switching = true;
    this.attempting = c;
    let ok: boolean = false;
    try {
      ok = await this.hooks.probe(c, LAN_PROBE_TIMEOUT_MS);
    } catch (e) {
      ok = false;
    }
    if (!ok) {
      this.switching = false;
      this.attempting = undefined;
      this.recordProbe(false);
      // 0.3.0 M1：本候选失败 → 队列下一个候选继续串行尝试（优先级降序）。
      this.drainProbeQueue();
      return;
    }
    try {
      const t: LanDirectTransport = await this.hooks.connectDirect(c);
      this.direct = t;
      this.switching = false;
      this.attempting = undefined;
      // 直连就绪：清空剩余队列（本 gen 命中即胜出；断联后新 gen 重新入队）。
      this.probeQueue = [];
      this.consecutiveFailures = 0;
      this.consecutiveOk = 2;
      const next: string = nextTransportStateOnProbeOk(this.transport, this.consecutiveOk, c.type);
      if (next !== this.transport) {
        this.transport = next;
        this.hooks.onTransportChange(this.transport, 'direct ready gen ' + c.gen + ' type ' + c.type);
      }
      this.hooks.onDirectReady(t);
    } catch (e) {
      this.switching = false;
      this.attempting = undefined;
      this.recordProbe(false);
      this.drainProbeQueue();
    }
  }

  private dropDirect(detail: string): void {
    if (this.direct !== undefined) {
      const old: LanDirectTransport = this.direct;
      this.direct = undefined;
      try { old.close(); } catch (e) { /* ignore */ }
    }
    if (this.transport !== LAN_TRANSPORT_RELAY) {
      this.transport = LAN_TRANSPORT_RELAY;
      this.consecutiveOk = 0;
      this.consecutiveFailures = 0;
      this.hooks.onTransportChange(this.transport, detail);
    }
  }

  private recordProbe(ok: boolean): void {
    if (ok) {
      this.consecutiveFailures = 0;
      this.consecutiveOk++;
      const next: string = nextTransportStateOnProbeOk(this.transport, this.consecutiveOk);
      if (next !== this.transport) {
        this.transport = next;
        this.hooks.onTransportChange(this.transport, 'probe recovered');
        if (this.candidate !== undefined) {
          // 迟滞达标：由既有直连通道/新候选建连承担（此处只迁状态，不重复建连）
        }
      }
      return;
    }
    this.consecutiveOk = 0;
    this.consecutiveFailures++;
    const next: string = nextTransportStateOnProbeFail(this.transport, this.consecutiveFailures);
    if (next !== this.transport) {
      const wasDirect: boolean = isDirectTransport(this.transport);
      this.transport = next;
      this.hooks.onTransportChange(this.transport, 'probe failed x' + this.consecutiveFailures);
      if (wasDirect) {
        this.hooks.onTransportChange(this.transport, 'fallback relay');
      }
    }
  }

  /** 周期探测间隔（并入 KeepaliveLogic 口径：DIRECT-LAN 60s 复查；RELAY 态由 lan_offer/gen 驱动）。 */
  static recheckIntervalMs(): number {
    return LAN_KEEPALIVE_RECHECK_MS;
  }

  close(): void {
    this.dropDirect('manual');
    this.candidate = undefined;
    this.gen = -1;
    this.consecutiveFailures = 0;
    this.consecutiveOk = 0;
    this.switching = false;
    this.terminalLocked = false;
    this.attempting = undefined;
    this.probeQueue = [];
  }
}
