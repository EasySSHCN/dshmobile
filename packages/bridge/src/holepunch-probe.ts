/**
 * holepunch-probe.ts：bridge 侧打洞探测面（0.3.0 阶段-bridge 集成补缺）。
 *
 * 断点根因（阶段 遗留，阶段 HMAC 接线报告 §5.3 观察项 3）：
 *  - 阶段 的 srflx 广告用 probeStunMappedAddress 的**临时** UDP socket 探测，收到响应即
 *    close() → NAT 映射面随即销毁；广告出去的 srflx (addr,port) 之后无人监听，
 *    手机侧探测包（USERNAME+MESSAGE-INTEGRITY）恒超时 → srflx 候选实际不可达。
 *  - IceCredentialAuthority.verify 纯逻辑就位但无 UDP 收包入口（无"拆 USERNAME/M-I
 *    → verify"的接线）。
 *
 * 本件补齐：**一个常驻 UDP socket 同时承担两端**——
 *  ① 探测端：周期性（随 lan_offer 广告 tick）从同一 socket 发 STUN Binding 探测，
 *     取/续 NAT 映射（keepalive 语义），返回 mapped 地址供 srflx 候选填充；
 *  ② 校验端：同一 socket 收手机打洞探测包 → parseStunAuthBindingRequest 拆
 *     USERNAME(ufrag:ufrag)/MESSAGE-INTEGRITY → IceCredentialAuthority 三步校验
 *     （gen→cred→HMAC）→ 通过则回 Binding 成功响应（XOR-MAPPED=对端源地址，手机侧
 *     由此学习其对 bridge 方向的映射），失败静默丢弃（零反射放大，仅诊断日志，
 *     日志不记对端地址——与 stun-server 同纪律）。
 */
import dgram from 'node:dgram';
import { randomBytes } from 'node:crypto';
import type { IceCredentialAuthority } from './holepunch.js';
import { parseProbeResponse } from './stun-client.js';
import {
  buildStunBindingRequest,
  buildStunBindingResponse,
  parseStunAuthBindingRequest,
  type StunAddress,
} from './stun-message.js';
import type { StunProbeResult } from './stun-client.js';

export interface HolepunchProbeServerOptions {
  readonly stunHost: string;
  readonly stunPort: number;
  readonly timeoutMs: number;
  /** 凭据权威（与 Bridge 广告路径同一个实例：广告的凭据即校验的凭据）。 */
  readonly authority: IceCredentialAuthority;
  readonly log?: (entry: { readonly event: string; readonly result: string }) => void;
  /** 事务 ID 随机源（可注入；默认 crypto.randomBytes）。 */
  readonly random?: (count: number) => Uint8Array;
}

/**
 * 打洞探测面句柄（Bridge 依赖注入形状；测试桩按同形状注入）。
 * start/stop 幂等；probe() 序列化（单 socket 单 outstanding 事务）。
 */
export interface HolepunchProbeHandle {
  start(): Promise<void>;
  stop(): Promise<void>;
  probe(): Promise<StunProbeResult>;
}

export class HolepunchProbeServer implements HolepunchProbeHandle {
  private socket?: dgram.Socket;
  private portValue = 0;
  private pending?: { readonly txnId: Uint8Array; readonly resolve: (result: StunProbeResult) => void };
  private timer?: NodeJS.Timeout;
  private chain: Promise<unknown> = Promise.resolve();

  constructor(private readonly options: HolepunchProbeServerOptions) {}

  /** 常驻 socket 本地端口（0 = 未启动；测试/诊断用，非候选端口）。 */
  get port(): number {
    return this.portValue;
  }

  get running(): boolean {
    return this.socket !== undefined;
  }

  async start(): Promise<void> {
    if (this.socket !== undefined) return;
    const socket = dgram.createSocket({ type: 'udp4', recvBufferSize: 1 << 20 });
    socket.on('message', (msg, rinfo) => this.handleDatagram(msg, rinfo));
    socket.on('error', (err) => {
      this.options.log?.({ event: 'holepunch_probe', result: `socket_error:${(err as NodeJS.ErrnoException).code ?? 'unknown'}` });
    });
    await new Promise<void>((resolve, reject) => {
      const onError = (err: Error): void => reject(err);
      socket.once('error', onError);
      socket.bind(0, '0.0.0.0', () => {
        socket.off('error', onError);
        resolve();
      });
    });
    this.portValue = socket.address().port;
    this.socket = socket;
    this.options.log?.({ event: 'holepunch_probe', result: 'listener_started' });
  }

  async stop(): Promise<void> {
    const socket = this.socket;
    this.socket = undefined;
    this.portValue = 0;
    this.settlePending({ ok: false, reason: 'stopped' });
    if (socket === undefined) return;
    await new Promise<void>((resolve) => socket.close(() => resolve()));
  }

  /**
   * 一次 STUN Binding 探测（复用常驻 socket）。并发调用按序串行
   * （单 socket 单事务；广告 tick 间天然串行，防御性兜底）。
   */
  probe(): Promise<StunProbeResult> {
    const run = this.chain.then(() => this.probeOnce(), () => this.probeOnce());
    this.chain = run.then(() => undefined, () => undefined);
    return run;
  }

  private probeOnce(): Promise<StunProbeResult> {
    const socket = this.socket;
    if (socket === undefined) return Promise.resolve({ ok: false, reason: 'not_started' });
    const txnId = this.options.random !== undefined
      ? this.options.random(12)
      : new Uint8Array(randomBytes(12));
    const request = buildStunBindingRequest(txnId);
    return new Promise<StunProbeResult>((resolve) => {
      let settled = false;
      const finish = (result: StunProbeResult): void => {
        if (settled) return;
        settled = true;
        if (this.timer !== undefined) {
          clearTimeout(this.timer);
          this.timer = undefined;
        }
        this.pending = undefined;
        resolve(result);
      };
      this.pending = { txnId, resolve: finish };
      this.timer = setTimeout(() => finish({ ok: false, reason: 'timeout' }), this.options.timeoutMs);
      this.timer.unref();
      socket.send(request, this.options.stunPort, this.options.stunHost, (err) => {
        if (err !== undefined && err !== null) finish({ ok: false, reason: `send_error:${(err as NodeJS.ErrnoException).code ?? 'unknown'}` });
      });
    });
  }

  private settlePending(result: StunProbeResult): void {
    const pending = this.pending;
    if (pending === undefined) return;
    if (this.timer !== undefined) {
      clearTimeout(this.timer);
      this.timer = undefined;
    }
    this.pending = undefined;
    pending.resolve(result);
  }

  private handleDatagram(msg: Buffer, rinfo: dgram.RemoteInfo): void {
    // ① 本 socket 发出的 STUN 探测的响应（type=响应/错误 + 同事务 ID）优先消费。
    const pending = this.pending;
    if (pending !== undefined) {
      const probeResult = parseProbeResponse(msg, pending.txnId);
      if (probeResult !== undefined) {
        this.settlePending(probeResult);
        return;
      }
    }
    // ② 手机 → bridge 映射面的打洞探测（Binding Request + USERNAME + MESSAGE-INTEGRITY）。
    const auth = parseStunAuthBindingRequest(msg);
    if (!auth.ok) {
      // 静默丢弃（含短包/cookie 错/缺凭据属性）：零回包 → 零反射放大。
      this.options.log?.({ event: 'holepunch_probe', result: `rejected:${auth.reason}` });
      return;
    }
    const authority = this.options.authority;
    const gen = authority.generation;
    const credentials = authority.credentialsFor(gen);
    if (credentials === undefined) {
      this.options.log?.({ event: 'holepunch_probe', result: 'rejected:no_credentials' });
      return;
    }
    const verdict = authority.verify({
      gen,
      ufrag: auth.ufrag,
      pwd: credentials.pwd,
      body: auth.prefix,
      hmac: auth.hmac,
    });
    if (!verdict.ok) {
      // gen 过期/凭据不匹配/HMAC 不符 → 静默丢弃（手机侧按超时走候选失败/回退路径）。
      this.options.log?.({ event: 'holepunch_probe', result: `rejected:${verdict.reason}` });
      return;
    }
    const family = rinfo.family === 'IPv6' ? 'ipv6' : 'ipv4';
    const response = buildStunBindingResponse(auth.txnId, family, rinfo.address, rinfo.port);
    if (response === undefined) {
      this.options.log?.({ event: 'holepunch_probe', result: 'encode_failed' });
      return;
    }
    const socket = this.socket;
    if (socket === undefined) return;
    socket.send(response, rinfo.port, rinfo.address);
    // 成功日志不记对端地址（与 stun-server 同纪律）。
    this.options.log?.({ event: 'holepunch_probe', result: 'probe_ok' });
  }
}

export type { StunAddress };
