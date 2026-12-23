/**
 * SessionService：E2E 会话的请求/响应复用层（方案 §5.3 / §5.5 / §6.4）。
 * - 只发内层 req；响应按 id 匹配；requestId 由调用方生成并在重试中保持不变
 * - 消息状态机只由 accepted / session.await 的 status 驱动；await.state 视为不透明字符串，不解析
 * - 连接断开/重连由 RelayClient + E2EClient 负责；本类处理 ctrl device_connected 发起、
 *   hs host_hello/finish、e2e 外层信封
 * - 与真实 relay/gateway 帧流对齐（2026-12-18 核对）：
 *   设备认证成功（device.welcome）后必须主动发 `{v:1,t:"ctrl",step:"device_connected",deviceId}`
 *   （中继校验 deviceId 绑定并转交桥接→网关），网关回 hs host_hello → 设备回 hs device_hello
 *   （带 deviceId） → 网关回 hs finish → E2E 就绪。主机帧经桥接 bridge.route 包装后由中继
 *   解包，手机只收发原始 hs/e2e 帧，无 `to` 的 hs 帧也不需要手机加 `to`。
 */
import { AppError, errorCodeOf, userMessageFor } from '../common/Errors';
import { Limits } from '../common/Limits';
import {
  AttachmentsGetParams,
  CryptoPrimitives,
  DeviceIdentity,
  HsDeviceHello,
  HsHostFinish,
  HsHostHello,
  InnerMessage,
  InnerRequest,
  InnerResponse,
  InnerResponseFailure,
  InnerResponseSuccess,
  OuterEnvelope,
  PairedDeviceRecord,
  SealedFrame,
  ProjectedItem,
  ProjectedMessage,
  PromptContent,
  SessionAwaitParams,
  SessionAwaitResult,
  SessionArchiveParams,
  SessionArchiveResult,
  SessionCreateParams,
  SessionCreateResult,
  SessionHistoryParams,
  SessionHistoryResult,
  SessionListParams,
  SessionListQuery,
  SessionListResult,
  SessionPromptParams,
  SessionPromptResult,
  VoiceTranscribeParams,
  VoiceTranscribeResult,
  AttachmentsGetResult,
  ControlFrame,
  base64UrlEncode,
  makeRequest,
  makeControlFrame,
  parseEnvelopeText,
  validateResult,
  deviceEndpointFromPairing
} from '../model/Protocol';
import { E2EClient } from './E2EClient';
import { RelayClient } from './RelayClient';
import {
  LanDirectClient,
  LanDirectCallbacks
} from './LanDirectClient';
import {
  LanDirectTransport,
  LanTransportManager,
  LanTransportHooks
} from './LanTransportManager';
import { LanCandidate, LAN_CANDIDATE_TYPE_SRFLX, LAN_TRANSPORT_DIRECT_LAN,
  TRANSPORT_SWITCH_SENDS_NEW_HS, parseLanOfferFrame, isReplayablePendingWire } from '../model/LanTransportLogic';
import { ChatMessage, MessageState, newLocalMessage } from '../model/Message';
import { isHoldMarkerText, timeoutShouldFinalize } from '../model/Session';
import { ctrlHandshakeOutcome, CTRL_HANDSHAKE_RETRY_DELAY_MS } from '../model/KeepaliveLogic';
import { diagRecord } from './DiagLog';

export interface SessionCallbacks {
  onConnection: (state: string, detail: string) => void;
  onItems: (sessionId: string, items: ProjectedItem[]) => void;
  onMessageState: (localId: string, state: string, requestId: string) => void;
  onError: (code: string, message: string) => void;
}

interface ProbeFrame {
  v?: number;
  t?: string;
  step?: string;
  deviceId?: string;
}

interface ProbePayload {
  addr?: string;
  port?: number;
}

class PendingCall {
  resolve: (value: InnerMessage) => void;
  reject: (reason: Error) => void;
  timer: number;
  method: string;
  /** 已 seal 的线缆字节（设计项：传输切换只重放未 ack 队列，同 id 幂等去重）。 */
  wire: string;

  constructor(method: string, resolve: (value: InnerMessage) => void, reject: (reason: Error) => void, timer: number, wire: string) {
    this.method = method;
    this.resolve = resolve;
    this.reject = reject;
    this.timer = timer;
    this.wire = wire;
  }
}

export class SessionService {
  private readonly crypto: CryptoPrimitives;
  private readonly e2e: E2EClient;
  private readonly relay: RelayClient;
  private callbacks?: SessionCallbacks;
  private pending: Map<string, PendingCall> = new Map();
  private ready: boolean = false;
  private handshakeInFlight: boolean = false;
  /** 需求：ctrl device_connected 连续未达 host_hello 计数（方案 §2.3-5，N=3 封顶）。 */
  private ctrlFailures: number = 0;
  /** 最近一次 hs finish/e2e 响应实证时间戳（四态绿点判据；<=0 = 无实证）。 */
  private lastEvidenceAtMs: number = 0;
  private record?: PairedDeviceRecord;
  private token: string = '';
  /** 0.2.5 直连一期：LAN 候选管理器（relay 信令 `t:"lan"` 帧驱动；设计项 白名单 +1 接缝）。 */
  private lan?: LanTransportManager;
  /** 本机 IP 提供器（同网段校验用；缺省恒 ''=不同网段→全走 RELAY，零行为回归）。 */
  private lanLocalAddrProvider: () => string = () => '';
  /** 0.2.5 激活接线：直连功能总开关（默认 false；AppStore.init 接线后跟随设置）。 */
  private lanDirectEnabled: boolean = false;
  /** 直连通道当前是否就绪（device.welcome 已过；sendRawActive 据此选通道）。 */
  private lanDirectReady: boolean = false;

  // ── 0.3.0 跨网直连开关：只门控 bridge 下发的 srflx 候选消费（手机不做主动 STUN 探测） ──
  /** 连接组"跨网直连"开关（默认开；未配对不激活；AppStore.init 接线）。关闭时 srflx 候选只丢弃。 */
  private srflxEnabled: boolean = false;

  constructor(crypto: CryptoPrimitives, e2e: E2EClient, relay: RelayClient) {
    this.crypto = crypto;
    this.e2e = e2e;
    this.relay = relay;
  }

  setCallbacks(callbacks: SessionCallbacks): void {
    this.callbacks = callbacks;
  }

  /** 状态回调带 requestId：合并历史后原乐观消息对象可能被替换，AppStore 仍能按 requestId 找到消息/待确认元数据。 */
  private emitState(msg: ChatMessage, state: string): void {
    if (this.callbacks !== undefined) {
      this.callbacks.onMessageState(msg.localId, state, msg.requestId);
    }
  }

  isReady(): boolean { return this.ready; }

  /** 直连一期：注入本机 IP 提供器（EntryAbility/AppStore 启动时接线；缺省恒 RELAY 零回归）。 */
  setLanLocalAddrProvider(provider: () => string): void {
    this.lanLocalAddrProvider = provider;
  }

  /**
   * 0.2.5 激活接线：直连功能总开关（连接组"局域网直连"toggle；默认开但未配对不激活——
   * 未配对时 connect() 不会被调用，lan 管理器不存在）。关闭时立即回退 RELAY 并丢弃直连通道。
   */
  setLanDirectEnabled(enabled: boolean): void {
    this.lanDirectEnabled = enabled === true;
    if (!this.lanDirectEnabled && this.lan !== undefined) {
      this.lanDirectReady = false;
      this.lan.close();
      diagRecord('lan_transport', 'disabled_by_setting', 0, 0);
    }
  }

  isLanDirectEnabled(): boolean { return this.lanDirectEnabled; }

  /** 0.3.0 跨网直连开关：门控 bridge 下发的 srflx 候选消费（默认开；未配对不激活）。 */
  setSrflxEnabled(enabled: boolean): void {
    this.srflxEnabled = enabled === true;
  }

  isSrflxEnabled(): boolean { return this.srflxEnabled; }

  /** 直连一期：当前传输状态（direct-lan / relay；UI 状态标签并入 KeepaliveLogic 口径）。 */
  getLanTransport(): string {
    return this.lan !== undefined ? this.lan.getTransport() : 'relay';
  }

  isLanDirectReady(): boolean { return this.lanDirectReady; }

  /** 四态绿点判据（KeepaliveLogic.connectionStatusState 的实证输入）：最近 hs finish/e2e 响应时间戳。 */
  getLastEvidenceAtMs(): number { return this.lastEvidenceAtMs; }

  /**
   * 建立设备 WSS 连接。token 来自 Asset Store；本方法/日志不输出 token。
   * 每次（重）认证成功都重新发起 ctrl device_connected 重连握手（新临时密钥）。
   */
  async connect(record: PairedDeviceRecord, token: string): Promise<void> {
    this.record = record;
    this.token = token;
    this.ready = false;
    this.handshakeInFlight = false;
    this.ctrlFailures = 0;
    this.lastEvidenceAtMs = 0;
    this.setupLanTransport();
    await this.relay.connect(deviceEndpointFromPairing(record.relayUrl), token, record.deviceId, {
      onFrame: (text: string) => {
        this.handleFrame(text).catch((e: Error) => {
          this.reportError(e);
        });
      },
      onState: (state: string, detail: string) => {
        // 0.2.5 直连一期：DIRECT-LAN 态下 relay 仅承载信令——relay 非终态抖动不等于会话断
        // （E2E 在直连通道上延续，设计项 不清通道/实证时间戳）。relay 终态（offline）仍全局生效。
        const directActive: boolean = this.lanDirectReady && state !== 'offline';
        if (state === 'disconnected' || state === 'offline' || state === 'error' || state === 'reconnecting') {
          if (!directActive) {
            this.ready = false;
            this.handshakeInFlight = false;
            this.ctrlFailures = 0;
            // 断开即清实证时间戳（"上次在线"由 AppStore 在断开前捕获，息屏期如实显示）。
            this.lastEvidenceAtMs = 0;
            this.e2e.clearChannel();
          }
          if (!directActive && (state === 'disconnected' || state === 'offline' || state === 'error')) {
            this.rejectAll(new AppError('peer_offline', 'The peer is offline.') as Error);
          }
        }
        if (state === 'open') {
          this.ready = false;
          this.handshakeInFlight = false;
          this.e2e.clearChannel();
        }
        if (state === 'authenticated') {
          // 中继层认证完成（device.welcome）但 E2E 握手尚未完成：对外仍显示“握手中”，
          // 只有 hs finish 校验通过后才回调 onConnection('authenticated','e2e ready')。
          this.callbacks?.onConnection('open', 'relay authenticated');
          return;
        }
        this.callbacks?.onConnection(state, detail);
      },
      onAuthenticated: () => {
        this.startHandshake();
      },
      onRelayError: (code: string, message: string, retryable: boolean, retryAfterMs: number) => {
        this.handleRelayError(code, message, retryable, retryAfterMs);
      },
      onDiag: (event: string, result: string, bytes: number) => {
        diagRecord('relay_' + event, result, bytes, 0);
      }
    });
  }

  disconnect(): void {
    this.ready = false;
    this.handshakeInFlight = false;
    this.e2e.clearChannel();
    if (this.lan !== undefined) {
      this.lan.close();
    }
    this.lanDirectReady = false;
    this.relay.close();
    this.rejectAll(new AppError('peer_offline', 'The peer is offline.') as Error);
  }

  // -------------------------------------------------------------------------
  // 0.2.5 直连一期（同局域网直连）：信令接收 / 直连通道 / 状态机 / 设计项 密钥延续
  // 方案：docs/设计评审-直连一期-20261222.md（项目组 5 决策全批）。
  // -------------------------------------------------------------------------

  private setupLanTransport(): void {
    if (this.lan !== undefined) { this.lan.close(); }
    this.lanDirectReady = false;
    const hooks: LanTransportHooks = {
      connectDirect: (candidate: LanCandidate): Promise<LanDirectTransport> => {
        return this.openDirectChannel(candidate);
      },
      probe: (candidate: LanCandidate, timeoutMs: number): Promise<boolean> => {
        return this.probeDirectCandidate(candidate, timeoutMs);
      },
      onTransportChange: (state: string, detail: string) => {
        diagRecord('lan_transport', state + ' ' + detail, 0, 0);
        // 不伪装在线红线延续：传输标签并入展示（UI 层 transportStatusLabel），四态判据不动。
        this.callbacks?.onConnection(this.lanDirectReady ? 'authenticated' : 'open', 'lan ' + state);
      },
      onDirectReady: (transport: LanDirectTransport) => {
        // 设计项：E2E 会话密钥延续——不发新 hs（gateway 未重启时密钥跨传输延续），
        // 只重放未 ack 的待发队列（同 id 幂等）。
        this.lanDirectReady = true;
        this.directTransport = transport;
        this.callbacks?.onConnection('authenticated', 'e2e ready (direct-lan)');
        this.replayPendingOnTransportSwitch();
      },
      onDirectLost: (code: number, lastErrorCode: string) => {
        diagRecord('lan_transport', 'lost code_' + code + ' ' + lastErrorCode, 0, 0);
      },
      onDirectTerminal: (code: number, lastErrorCode: string) => {
        // 终态红线（0.2.3 口径同表）：直连层不得把终态当网络抖动——停一切自动重连。
        this.lanDirectReady = false;
        this.ready = false;
        this.e2e.clearChannel();
        this.rejectAll(new AppError('peer_offline', 'The peer is offline.') as Error);
        this.callbacks?.onConnection('host_offline', 'lan terminal ' + code + ' ' + lastErrorCode);
      },
      onDirectFrame: (text: string) => {
        this.handleFrame(text).catch((e: Error) => {
          this.reportError(e);
        });
      }
    };
    this.lan = new LanTransportManager(hooks);
  }

  /** 候选 → wss URL（bridge lan-listener；isLanDirectUrl 校验 wss://<IP>[:port]）。 */
  private lanDirectUrlOf(candidate: LanCandidate): string {
    return 'wss://' + candidate.addr + ':' + candidate.port;
  }

  /** 一次 TCP+TLS+WS 升级握手探测（≤timeoutMs；成功即关——DIRECT-LAN 态 60s 复查 / RELAY 态迟滞）。 */
  private async probeDirectCandidate(candidate: LanCandidate, timeoutMs: number): Promise<boolean> {
    const url: string = this.lanDirectUrlOf(candidate);
    const probe: LanDirectClient = new LanDirectClient();
    return new Promise<boolean>((resolve: (ok: boolean) => void) => {
      let done: boolean = false;
      const finish = (ok: boolean): void => {
        if (done) { return; }
        done = true;
        try { probe.close(); } catch (e) { /* ignore */ }
        resolve(ok);
      };
      const timer: number = setTimeout(() => finish(false), timeoutMs);
      const cb: LanDirectCallbacks = {
        onFrame: (_text: string) => { /* 探测只验握手，不消费业务帧 */ },
        onState: (state: string, _detail: string) => {
          if (state === 'authenticated' || state === 'open') {
            clearTimeout(timer);
            finish(true);
          } else if (state === 'error' || state === 'offline' || state === 'disconnected') {
            clearTimeout(timer);
            finish(false);
          }
        },
        onClose: (_code: number, _reason: string, _manual: boolean) => {
          clearTimeout(timer);
          finish(false);
        }
      };
      probe.connectDirect(url, this.token, this.record !== undefined ? this.record.deviceId : '', cb)
        .then(() => { /* open 已在 onState finish(true) */ })
        .catch((e: Error) => {
          clearTimeout(timer);
          finish(false);
        });
    });
  }

  /** 直连通道建连（device.hello 同帧；认证由 device.welcome 驱动，与 relay 语义一致）。 */
  private openDirectChannel(candidate: LanCandidate): Promise<LanDirectTransport> {
    const url: string = this.lanDirectUrlOf(candidate);
    const client: LanDirectClient = new LanDirectClient();
    return new Promise<LanDirectTransport>((resolve: (t: LanDirectTransport) => void, reject: (e: Error) => void) => {
      let settled: boolean = false;
      const timer: number = setTimeout(() => {
        if (settled) { return; }
        settled = true;
        try { client.close(); } catch (e) { /* ignore */ }
        reject(new AppError('timeout', 'direct handshake timeout') as Error);
      }, 12000);
      const cb: LanDirectCallbacks = {
        onFrame: (text: string) => {
          if (this.lan !== undefined) { this.lan.onDirectClientFrame(text); }
        },
        onState: (state: string, detail: string) => {
          diagRecord('lan_direct', state + (detail.length > 0 ? ' ' + detail : ''), 0, 0);
        },
        onAuthenticated: () => {
          if (settled) { return; }
          settled = true;
          clearTimeout(timer);
          resolve(client);
        },
        onClose: (code: number, _reason: string, manual: boolean) => {
          if (!settled) {
            settled = true;
            clearTimeout(timer);
            reject(new AppError('peer_offline', 'direct closed code ' + code) as Error);
          }
          if (this.lan !== undefined) { this.lan.onDirectClientClose(code, '', manual); }
        },
        onDiag: (event: string, result: string, bytes: number) => {
          diagRecord('lan_direct_' + event, result, bytes, 0);
        }
      };
      client.connectDirect(url, this.token, this.record !== undefined ? this.record.deviceId : '', cb)
        .catch((e: Error) => {
          if (settled) { return; }
          settled = true;
          clearTimeout(timer);
          reject(e);
        });
    });
  }

  /** 传输路由：DIRECT-LAN 就绪时业务帧走直连；否则走 relay（现状全路径，零回归）。 */
  private sendRawActive(text: string): boolean {
    if (this.lanDirectReady && this.lan !== undefined) {
      const t: string = this.lan.getTransport();
      if (t === LAN_TRANSPORT_DIRECT_LAN) {
        // 经管理器取直连句柄：SessionService 不持直连客户端引用，回调时已存 onDirectReady。
        const ok: boolean = this.sendRawViaDirect(text);
        if (ok) { return true; }
        // 直连发送失败：回退 relay 发送（信令层与业务层均可用）。
      }
    }
    return this.relay.sendRaw(text);
  }

  private directTransport?: LanDirectTransport;

  private sendRawViaDirect(text: string): boolean {
    if (this.directTransport === undefined) { return false; }
    return this.directTransport.sendRaw(text);
  }

  /** 设计项：传输切换只重放未 ack 队列（同 id 幂等；不发新 hs——TRANSPORT_SWITCH_SENDS_NEW_HS=false 红线）。 */
  private replayPendingOnTransportSwitch(): void {
    if (!TRANSPORT_SWITCH_SENDS_NEW_HS) {
      this.pending.forEach((call: PendingCall) => {
        // 迭代 replay 门控：seal 完成前 wire 为空串，不得把空帧发到直连通道；
        // 该 pending 由 request() 的 seal().then 在 seal 完成后经 sendRawActive 发送。
        if (!isReplayablePendingWire(call.wire)) {
          diagRecord('lan_replay', 'skipped_unsealed', 0, 0);
          return;
        }
        const ok: boolean = this.sendRawActive(call.wire);
        diagRecord('lan_replay', ok ? call.method : call.method + '_send_failed', 0, 0);
      });
    }
  }

  private reportError(e: Error): void {
    const code: string = errorCodeOf(e, 'internal');
    diagRecord('frame', code, 0, 0);
    // 需求：rekey_required 是会话老化（nonce/max_frames/max_age 耗尽）——同一 hs 通道静默重握手，
    // 不算断线、不显示断线文案（方案 §2.3 密钥重协商小节，单测锁定）。
    if (code === 'rekey_required') {
      this.ready = false;
      this.handshakeInFlight = false;
      this.e2e.clearChannel();
      this.startHandshake();
      return;
    }
    // 需求：网关重启（e2e 信封得 gateway_restarted/session_absent）= 电脑端离线实证（host_offline），
    // 透传给 UI 显示红点；传输层退避重连后走持久 relayToken 重握手恢复（不需重新配对）。
    if (code === 'gateway_restarted' || code === 'session_absent') {
      this.callbacks?.onConnection('host_offline', code);
    }
    this.callbacks?.onError(code, userMessageFor(code));
  }

  private handleRelayError(code: string, message: string, retryable: boolean, retryAfterMs: number): void {
    // 中继错误帧没有内层 id；对“帧未送达/被拒绝”的错误立即失败在途请求，避免干等超时。
    if (code === 'peer_offline' || code === 'unauthenticated' || code === 'forbidden'
      || code === 'rate_limited' || code === 'too_large' || code === 'invalid_argument'
      || code === 'not_found' || code === 'internal') {
      this.rejectAll(new AppError(code, message, retryable, retryAfterMs) as Error);
    }
    if (!this.ready && this.handshakeInFlight && (code === 'peer_offline' || code === 'not_found')) {
      // 桥接/PC 暂离线时 ctrl device_connected 不会被送达：计数封顶 + 固定退避重试。
      // 连续 CTRL_HANDSHAKE_MAX_FAILURES(3) 次未达 host_hello ⇒ 判电脑端离线（host_offline），
      // 停止握手重试，交给传输层退避（方案 §2.3-5）；第 3 次之前不误报。
      this.handshakeInFlight = false;
      this.ctrlFailures++;
      const outcome: string = ctrlHandshakeOutcome(this.ctrlFailures);
      if (outcome === 'host_offline') {
        this.ctrlFailures = 0;
        diagRecord('handshake', 'ctrl_no_host_hello_cap', this.ctrlFailures, 0);
        this.callbacks?.onConnection('host_offline', 'ctrl_no_host_hello');
        return;
      }
      setTimeout(() => {
        if (!this.ready && !this.handshakeInFlight && this.relay.isAuthenticated()) { this.startHandshake(); }
      }, CTRL_HANDSHAKE_RETRY_DELAY_MS);
    }
    this.callbacks?.onError(code, userMessageFor(code));
  }

  /**
   * 中继 device.welcome 之后：发控制面帧 ctrl device_connected（无 to，deviceId 必须等于已认证设备）。
   * 中继把它转交桥接→网关，网关启动主机侧 ReconnectHost 并回 hs host_hello。
   */
  private startHandshake(): void {
    if (this.record === undefined) { return; }
    if (this.handshakeInFlight) { return; }
    this.handshakeInFlight = true;
    this.ready = false;
    this.e2e.clearChannel();
    try {
      const ctrl: ControlFrame = makeControlFrame('device_connected', this.record.deviceId);
      const wire: string = JSON.stringify(ctrl);
      const ok: boolean = this.sendRawActive(wire);
      diagRecord('handshake', ok ? 'ctrl_sent' : 'ctrl_send_failed', wire.length, 0);
      if (!ok) {
        this.handshakeInFlight = false;
        this.reportError(new AppError('peer_offline', 'ctrl send failed') as Error);
      }
    } catch (e) {
      this.handshakeInFlight = false;
      this.reportError(e as Error);
    }
  }

  /** 处理中继下发的文本帧：握手帧（t=hs）或 E2E 外层信封（t=e2e）。 */
  async handleFrame(text: string): Promise<void> {
    let probe: ProbeFrame;
    try {
      probe = JSON.parse(text) as ProbeFrame;
    } catch (e) {
      throw new AppError('schema_invalid', 'frame_json');
    }
    const kind: string = probe.t !== undefined ? probe.t : '';
    if (kind === 'hs') {
      const step: string = probe.step !== undefined ? probe.step : '';
      if (step === 'host_hello') {
        const hello: HsHostHello = JSON.parse(text) as HsHostHello;
        const reply: HsDeviceHello = await this.e2e.onReconnectHostHello(hello);
        // hs device_hello 自带 deviceId（中继据此绑定已认证设备）；无 to，原样发送。
        const ok: boolean = this.sendRawActive(JSON.stringify(reply));
        diagRecord('handshake', ok ? 'device_hello_sent' : 'device_hello_send_failed', 0, 0);
        if (!ok) { throw new AppError('peer_offline', 'hs device_hello send failed'); }
      } else if (step === 'finish') {
        const finish: HsHostFinish = JSON.parse(text) as HsHostFinish;
        await this.e2e.onReconnectFinish(finish);
        this.ready = true;
        this.handshakeInFlight = false;
        // 四态绿点实证时间戳：hs finish 校验通过（方案 §2.3 状态表；无实证=不绿）。
        this.lastEvidenceAtMs = Date.now();
        diagRecord('handshake', 'e2e_ready', 0, 0);
        this.callbacks?.onConnection('authenticated', 'e2e ready');
      } else {
        throw new AppError('handshake_state', 'unexpected hs step');
      }
      return;
    }
    if (kind === 'e2e') {
      const env: OuterEnvelope = parseEnvelopeText(text);
      if (this.record === undefined) { throw new AppError('handshake_state', 'not_paired'); }
      const inner: InnerMessage = await this.e2e.open(env, 'd:' + this.record.deviceId);
      if (inner.kind === 'res') {
        // e2e 响应 = 在线实证：刷新绿点判据时间戳（keepalive 四态锚定 hs finish/e2e 响应）。
        this.lastEvidenceAtMs = Date.now();
        this.resolvePending(inner as InnerResponse);
      }
      return;
    }
    // 其它中继控制帧（device.welcome / error 已由 RelayClient 处理）；lan 信令帧路由直连管理器
    if (kind === 'lan') { this.handleLanFrame(text); }
  }

  /**
   * 0.2.5 直连一期：relay 信令通道 `t:"lan"` 帧（PC 候选广播）路由到 LanTransportManager。
   * 非法帧在管理器内静默丢弃（信令层不可信；认证层兜底，方案 §4）。
   * 0.3.0 设计稿口径（R9-03 纠偏）：候选生成只在 PC bridge 侧，手机不做主动 STUN 探测；
   *  - "跨网直连"开关关闭 → srflx 候选整帧丢弃（host 候选不受影响）；
   *  - 开关开启 → bridge 下发的 srflx 候选原样交管理器，按 priority 队列出站直连 →
   *    DIRECT-REMOTE 态（失败 3 次 2s 回退 RELAY，M1 状态机既有口径）。
   */
  private handleLanFrame(text: string): void {
    // 激活矩阵：开关关闭/未配对（lan 未建）⇒ 直连恒不激活（lan_offer 只丢弃，不产生 UI 报错）。
    if (!this.lanDirectEnabled || this.lan === undefined) { return; }
    const parsed = parseLanOfferFrame(text);
    if (!parsed.ok || parsed.candidate === undefined) {
      // 形状异常照旧交管理器静默丢弃（单点解析语义不双轨）。
      this.lan.onLanFrame(text, this.lanLocalAddrProvider());
      return;
    }
    const c: LanCandidate = parsed.candidate;
    if (c.type === LAN_CANDIDATE_TYPE_SRFLX) {
      // 跨网直连开关 gating：关闭 ⇒ srflx 候选只丢弃（不转发，避免管理器误尝试）。
      if (!this.srflxEnabled) {
        diagRecord('srflx', 'disabled_by_setting', 0, 0);
        return;
      }
    }
    this.lan.onLanFrame(text, this.lanLocalAddrProvider());
  }

  private resolvePending(res: InnerResponse): void {
    const call: PendingCall | undefined = this.pending.get(res.id);
    if (call === undefined) { return; }
    clearTimeout(call.timer);
    this.pending.delete(res.id);
    call.resolve(res);
  }

  private rejectAll(err: Error): void {
    this.pending.forEach((call: PendingCall) => {
      clearTimeout(call.timer);
      call.reject(err);
    });
    this.pending.clear();
  }

  newRequestId(): string {
    return base64UrlEncode(this.crypto.randomBytes(Limits.ID_BYTES));
  }

  private newInnerId(): string {
    return base64UrlEncode(this.crypto.randomBytes(Limits.ID_BYTES));
  }

  /** 发送一个内层 req 并等待同 id 的 res。 */
  async request(method: string, params: Object, timeoutMs: number = 30000): Promise<InnerMessage> {
    if (!this.ready || this.e2e.getChannel() === undefined) {
      throw new AppError('peer_offline', 'The peer is offline.');
    }
    const id: string = this.newInnerId();
    const req: InnerRequest = makeRequest(id, method, params, Date.now());
    const startedAt: number = Date.now();
    return new Promise<InnerMessage>((resolve: (v: InnerMessage) => void, reject: (e: Error) => void) => {
      const timer: number = setTimeout(() => {
        this.pending.delete(id);
        diagRecord('rpc', 'timeout', 0, Date.now() - startedAt);
        reject(new AppError('timeout', 'The request timed out.') as Error);
      }, timeoutMs);
      this.pending.set(id, new PendingCall(method, (value: InnerMessage) => {
        diagRecord('rpc', value.kind === 'res' && (value as InnerResponse).ok === false ? 'error' : 'ok',
          0, Date.now() - startedAt);
        resolve(value);
      }, (e: Error) => {
        diagRecord('rpc', errorCodeOf(e, 'error'), 0, Date.now() - startedAt);
        reject(e);
      }, timer, ''));
      this.e2e.seal(req, 'd:' + (this.record !== undefined ? this.record.deviceId : ''))
        .then((sealed: SealedFrame) => {
          const call: PendingCall | undefined = this.pending.get(id);
          if (call !== undefined) { call.wire = sealed.wire; }
          const ok: boolean = this.sendRawActive(sealed.wire);
          if (!ok) {
            clearTimeout(timer);
            this.pending.delete(id);
            diagRecord('rpc', 'send_failed', 0, Date.now() - startedAt);
            reject(new AppError('peer_offline', 'The peer is offline.') as Error);
          }
        })
        .catch((e: Error) => {
          clearTimeout(timer);
          this.pending.delete(id);
          diagRecord('rpc', errorCodeOf(e, 'seal_failed'), 0, Date.now() - startedAt);
          reject(e as Error);
        });
    });
  }

  private unwrap<T>(method: string, inner: InnerMessage): T {
    if (inner.kind !== 'res') { throw new AppError('internal', 'unexpected inner kind'); }
    const res: InnerResponseSuccess = inner as InnerResponseSuccess;
    if (res.ok) {
      // 结果形状严格校验（history hasMore/nextCursor、await truncated/不透明 state、attachments size/magic 等）
      return validateResult(method, res.result as Object) as T;
    }
    const failure: InnerResponseFailure = inner as InnerResponseFailure;
    throw new AppError(failure.error.code, failure.error.message, failure.error.retryable,
      failure.error.retryAfterMs !== undefined ? failure.error.retryAfterMs : 0);
  }

  /**
   * 会话列表。filters 省略或字段缺省时请求形状与旧版完全一致（兼容旧网关）；
   * archived 为 all/active/archived/none，query 为标题关键词（空串不发送）。
   */
  async listSessions(cursor?: string, filters?: SessionListQuery): Promise<SessionListResult> {
    const params: SessionListParams = {};
    if (cursor !== undefined) { params.cursor = cursor; }
    if (filters !== undefined) {
      if (filters.archived !== undefined) { params.archived = filters.archived; }
      if (filters.query !== undefined && filters.query.length > 0) { params.query = filters.query; }
      // 0.2.1 会话范围：网关按 阶段 契约「仅当请求显式带 workspaceScope 才下发 workspace* 字段」，
      // 因此 all 也必须显式发送才能拿到分组信息；旧网关对未知参数返回 invalid_argument，由 AppStore 走
      // 阶段 旧网关降级（去掉扩展参数重试一次，按不支持分组处理）。
      if (filters.workspaceScope !== undefined) {
        params.workspaceScope = filters.workspaceScope;
      }
    }
    const inner: InnerMessage = await this.request('session.list', params, 20000);
    return this.unwrap<SessionListResult>('session.list', inner);
  }

  /**
   * 0.2.1 session.archive：归档（默认）/取消归档会话（PC 同步）。
   * 结果严格校验 {sessionId, archived}；失败抛出 AppError（错误码按网关映射），调用方不得改本地状态。
   */
  async archiveSession(sessionId: string, archived: boolean = true): Promise<SessionArchiveResult> {
    const params: SessionArchiveParams = { sessionId: sessionId, archived: archived };
    const inner: InnerMessage = await this.request('session.archive', params, 20000);
    return this.unwrap<SessionArchiveResult>('session.archive', inner);
  }

  async createSession(requestId: string): Promise<SessionCreateResult> {
    const params: SessionCreateParams = { requestId: requestId };
    const inner: InnerMessage = await this.request('session.create', params, 20000);
    return this.unwrap<SessionCreateResult>('session.create', inner);
  }

  async history(sessionId: string, beforeSeq?: number, limit?: number): Promise<SessionHistoryResult> {
    const params: SessionHistoryParams = { sessionId: sessionId };
    if (beforeSeq !== undefined) { params.beforeSeq = beforeSeq; }
    if (limit !== undefined) { params.limit = limit; }
    const inner: InnerMessage = await this.request('session.history', params, 20000);
    return this.unwrap<SessionHistoryResult>('session.history', inner);
  }

  async prompt(sessionId: string, requestId: string, content: PromptContent[]): Promise<SessionPromptResult> {
    const params: SessionPromptParams = {
      sessionId: sessionId,
      requestId: requestId,
      mode: 'queue',
      content: content
    };
    const inner: InnerMessage = await this.request('session.prompt', params, 30000);
    return this.unwrap<SessionPromptResult>('session.prompt', inner);
  }

  async awaitSession(sessionId: string, afterSeq?: number, timeoutMs?: number): Promise<SessionAwaitResult> {
    const waitMs: number = timeoutMs !== undefined ? timeoutMs : 20000;
    const params: SessionAwaitParams = { sessionId: sessionId };
    if (afterSeq !== undefined) { params.afterSeq = afterSeq; }
    params.timeoutMs = waitMs;
    const inner: InnerMessage = await this.request('session.await', params, waitMs + 10000);
    return this.unwrap<SessionAwaitResult>('session.await', inner);
  }

  async transcribe(base64Wav: string, durationMs: number): Promise<VoiceTranscribeResult> {
    const params: VoiceTranscribeParams = {
      mediaType: 'audio/wav',
      data: base64Wav,
      durationMs: durationMs
    };
    const inner: InnerMessage = await this.request('voice.transcribe', params, 60000);
    return this.unwrap<VoiceTranscribeResult>('voice.transcribe', inner);
  }

  async getAttachment(sessionId: string, attachmentRef: string, maxBytes?: number): Promise<AttachmentsGetResult> {
    const params: AttachmentsGetParams = {
      sessionId: sessionId,
      attachmentRef: attachmentRef
    };
    if (maxBytes !== undefined) { params.maxBytes = maxBytes; }
    const inner: InnerMessage = await this.request('attachments.get', params, 30000);
    return this.unwrap<AttachmentsGetResult>('attachments.get', inner);
  }

  // -------------------------------------------------------------------------
  // 消息发送与状态机（draft → sending → submitted → processing → replied）
  // -------------------------------------------------------------------------

  /** 纯文字发送（保持旧签名）；afterSeq 为本次 await 的起点（来自持久化 seq 游标）。 */
  async sendText(sessionId: string, text: string, local?: ChatMessage, afterSeq?: number): Promise<ChatMessage> {
    const msg: ChatMessage = local !== undefined ? local : newLocalMessage(text, this.newRequestId(), Date.now());
    const content: PromptContent[] = [{ type: 'text', text: text }];
    return this.sendContent(sessionId, msg, content, afterSeq);
  }

  /**
   * 发送文字+图片（重试时由调用方用同一 requestId 重建 content）。
   * replied 不再重发；只有 draft/sending/timeout/failed 可以进入 sending。
   */
  async sendContent(sessionId: string, msg: ChatMessage, content: PromptContent[], afterSeq?: number): Promise<ChatMessage> {
    if (msg.state === MessageState.REPLIED) { return msg; }
    if (msg.state !== MessageState.DRAFT && msg.state !== MessageState.SENDING
      && msg.state !== MessageState.TIMEOUT && msg.state !== MessageState.FAILED) {
      return msg;
    }
    msg.state = MessageState.SENDING;
    this.emitState(msg, msg.state);
    try {
      const accepted: SessionPromptResult = await this.prompt(sessionId, msg.requestId, content);
      if (!accepted.accepted) {
        throw new AppError('internal', 'prompt not accepted');
      }
      msg.state = MessageState.SUBMITTED;
      this.emitState(msg, msg.state);
    } catch (e) {
      const code: string = errorCodeOf(e, 'internal');
      // 请求已发出但未收到 accepted：timeout 记为等待超时（可按同一 requestId 重试，服务端幂等去重）；
      // 其余传输/协议失败记为 failed。不把两者混成同一状态，也不改写为笼统的“网络故障”。
      msg.state = code === 'timeout' ? MessageState.TIMEOUT : MessageState.FAILED;
      this.emitState(msg, msg.state);
      this.callbacks?.onError(code, userMessageFor(code));
      return msg;
    }
    await this.awaitReply(sessionId, msg, afterSeq);
    return msg;
  }

  /**
   * 已 accepted 之后等待最终回复；只由 session.await 的 status 驱动状态机（state 不解析）。
   * P0-超时误标（0.2.4）：普通消息不再因网关单窗 await 超时（120s 窗/20s 轮询）即终态 TIMEOUT——
   * status=timeout 视为"仍在生成"，保持 PROCESSING（进行中）继续轮询，直到回复到达/超过
   * CHAT_REPLY_MAX_WAIT_MS 总预算才判 TIMEOUT；[HOLD:<ms>] 测试桩消息保留短超时即终态语义。
   */
  async awaitReply(sessionId: string, msg: ChatMessage, afterSeq?: number): Promise<void> {
    const hold: boolean = isHoldMarkerText(msg.text);
    const startedAt: number = Date.now();
    let finalized: boolean = false;
    try {
      msg.state = MessageState.PROCESSING;
      this.emitState(msg, msg.state);
      for (; ;) {
        const awaited: SessionAwaitResult = await this.awaitSession(sessionId, afterSeq, 20000);
        this.callbacks?.onItems(sessionId, awaited.items);
        let hasAssistant: boolean = false;
        for (let i = 0; i < awaited.items.length; i++) {
          const item: ProjectedItem = awaited.items[i];
          if (item.type === 'message') {
            const pm: ProjectedMessage = item as ProjectedMessage;
            if (pm.role === 'assistant') { hasAssistant = true; }
          }
        }
        if (awaited.status === 'idle') {
          msg.state = hasAssistant ? MessageState.REPLIED : MessageState.SUBMITTED;
          finalized = true;
          break;
        } else if (awaited.status === 'input-required') {
          msg.state = MessageState.INPUT_REQUIRED;
          finalized = true;
          break;
        } else if (awaited.status === 'timeout') {
          if (timeoutShouldFinalize(msg.text, Date.now() - startedAt)) {
            msg.state = MessageState.TIMEOUT;
            finalized = true;
            break;
          }
          // 普通消息：网关单窗超时 ≠ 模型停止；保持进行中，继续等待（迟到响应不丢弃）
          continue;
        }
        // 其余 status：保持 PROCESSING 继续轮询
      }
      this.emitState(msg, msg.state);
      diagRecord('await', msg.state, 0, Date.now() - startedAt);
    } catch (e) {
      const code: string = errorCodeOf(e, 'internal');
      if (code === 'timeout') {
        // 等待阶段请求级超时：HOLD 桩判 TIMEOUT；普通消息不误标，回 submitted（已提交/待确认，
        // 由重连后 history/await 恢复；迟到回复由 requestId 对账落库）。
        msg.state = hold ? MessageState.TIMEOUT : MessageState.SUBMITTED;
      } else if (code === 'input-required') {
        msg.state = MessageState.INPUT_REQUIRED;
      } else if (finalized) {
        // 保持已终态
      } else {
        // prompt 已被 accepted：等待阶段的断线/网关重启等只代表最终结果待确认，
        // 保持 submitted（已提交/待确认），由重连后的 history/await 恢复，不误报发送失败。
        msg.state = MessageState.SUBMITTED;
      }
      this.emitState(msg, msg.state);
      this.callbacks?.onError(code, userMessageFor(code));
    }
  }

  /** 按 requestId 重试文字消息（timeout/failed 才可重试；replied 不重发）。 */
  async retryText(sessionId: string, msg: ChatMessage, afterSeq?: number): Promise<ChatMessage> {
    if (msg.state === MessageState.REPLIED) { return msg; }
    return this.sendText(sessionId, msg.text, msg, afterSeq);
  }

  /** 按同一 requestId 重试任意 content（含图片）。 */
  async retryContent(sessionId: string, msg: ChatMessage, content: PromptContent[], afterSeq?: number): Promise<ChatMessage> {
    return this.sendContent(sessionId, msg, content, afterSeq);
  }

  /** 用 session.history 恢复消息（不依赖本地正文缓存）。 */
  async loadHistory(sessionId: string, beforeSeq?: number, limit: number = 50): Promise<SessionHistoryResult> {
    return this.history(sessionId, beforeSeq, limit);
  }
}
