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
  SessionPinResult,
  PIN_PROBE_QUERY,
  SessionAttachmentsListParams,
  SessionAttachmentsListResult,
  SessionImageRef,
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
  serializeEnvelope,
  validateResult,
  deviceEndpointFromPairing
} from '../model/Protocol';
import { E2EClient } from './E2EClient';
import { DecodedInner } from '../model/P2SessionChannel';
import { E2eeOuterFrame, SessionEventsTransport, SessionInnerMessage } from '../model/ClientSessionStream';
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
import { LanCandidate, LanCertPinStore, LAN_CANDIDATE_TYPE_HOST, LAN_CANDIDATE_TYPE_SRFLX,
  TRANSPORT_SWITCH_SENDS_NEW_HS, canStartRelayHandshake,
  isDirectTransport, isLanOfferEligibleForPin, isLanOfferExpired, isValidLanCertFp, parseLanOfferFrame,
  canApplySessionInvalidation, isReplayablePendingWire, isSessionInvalidationCode, pickMatchingLocalAddr,
  resolveLanCertPin, shouldIgnoreRelayErrorWhileDirect,
  shouldPreserveE2EOnRelayReauth } from '../model/LanTransportLogic';
import { LanRecheckTimerPort } from '../model/LanRecheckScheduler';
import { LanDirectLifecycle, LanDirectLifecycleCallbacks } from '../model/LanDirectLifecycle';
import { ChatMessage, MessageState, newLocalMessage } from '../model/Message';
import { isHoldMarkerText, timeoutShouldFinalize } from '../model/Session';
import { shouldFallbackHistorySource } from '../model/MessageListLogic';
import { ctrlHandshakeOutcome, CTRL_HANDSHAKE_RETRY_DELAY_MS } from '../model/KeepaliveLogic';
import { diagRecord } from './DiagLog';

export interface SessionCallbacks {
  onConnection: (state: string, detail: string) => void;
  onItems: (sessionId: string, items: ProjectedItem[]) => void;
  onMessageState: (localId: string, state: string, requestId: string) => void;
  onError: (code: string, message: string) => void;
  /** P2 session.* inner decrypted on a P2 dual-codec connection (never enters the legacy pending table). */
  onSessionInner?: (inner: SessionInnerMessage) => void;
}

/** P2 事件传输端口：显式类实现（ArkTS 不允许用对象字面量实现接口，故用显式类）。 */
class ServiceSessionEventsTransport implements SessionEventsTransport {
  private readonly seal: (inner: SessionInnerMessage) => Promise<E2eeOuterFrame | null>;
  private readonly send: (frame: E2eeOuterFrame) => boolean;
  private readonly ready: () => boolean;

  constructor(seal: (inner: SessionInnerMessage) => Promise<E2eeOuterFrame | null>,
    send: (frame: E2eeOuterFrame) => boolean,
    ready: () => boolean) {
    this.seal = seal;
    this.send = send;
    this.ready = ready;
  }

  sealSessionInner(inner: SessionInnerMessage): Promise<E2eeOuterFrame | null> {
    return this.seal(inner);
  }

  sendOuterFrame(frame: E2eeOuterFrame): boolean {
    return this.send(frame);
  }

  isReady(): boolean {
    return this.ready();
  }
}

/** 生产 timer 端口：全局 setInterval/clearInterval（ArkTS 不允许无类型对象字面量，故用显式类）。 */
class SystemLanRecheckTimerPort implements LanRecheckTimerPort {
  schedule(handler: () => void, intervalMs: number): number {
    return setInterval(handler, intervalMs);
  }

  cancel(id: number): void {
    clearInterval(id);
  }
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

/** 2026-12-24 置顶联动 RPC 参数（显式接口标注，避免 ArkTS 无类型对象字面量）。 */
interface SessionPinParams {
  sessionId: string;
}

/** session.pinSet 请求无键；接口保留可选字段仅用于类型标注（实际序列化为 {}，不发送任何键）。 */
interface SessionPinSetParams {
  sessionId?: string;
}

/** 2026-12-24 置顶能力探测：session.list 发送 sentinel query（旧网关接受并返回普通列表）。 */
interface SessionPinProbeParams {
  query: string;
}

class PendingCall {
  resolve: (value: InnerMessage) => void;
  reject: (reason: Error) => void;
  timer: number;
  method: string;
  /** 已 seal 的线缆字节（传输切换按策略 A 只重放从未成功交给传输的密封帧）。 */
  wire: string;
  /** 策略 A：该帧是否曾成功交给某个传输（relay/直连）；true 的未 ack 帧不自动重放。 */
  sentToTransport: boolean;

  constructor(method: string, resolve: (value: InnerMessage) => void, reject: (reason: Error) => void, timer: number, wire: string) {
    this.method = method;
    this.resolve = resolve;
    this.reject = reject;
    this.timer = timer;
    this.wire = wire;
    this.sentToTransport = false;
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
  /** 当前在途握手是否由三码失效触发；仅在“失效握手在途”期间吸收重复/并发三码。 */
  private handshakeFromInvalidation: boolean = false;
  /**
   * M-02r 对称标记（0.4.3）：直连就绪期间 relay 发生过断开/错误/重连（非终态抖动）时置位；
   * relay 重认证到达且 E2E ready 时消费——强制复位 E2E 并经当前传输重握手（relay_reauth_rekey），
   * 消除「直连活跃时 relay 抖动被忽略 → 旧 kid 会话残留跨切换存活」路径。纯抖动无断开标记仍跳过。
   */
  private relayInterruptedWhileDirect: boolean = false;
  /** 需求②：ctrl device_connected 连续未达 host_hello 计数（方案 §2.3-5，N=3 封顶）。 */
  private ctrlFailures: number = 0;
  /** 最近一次 hs finish/e2e 响应实证时间戳（四态绿点判据；<=0 = 无实证）。 */
  private lastEvidenceAtMs: number = 0;
  private record?: PairedDeviceRecord;
  private token: string = '';
  /** 0.2.5 直连一期：LAN 候选管理器（relay 信令 `t:"lan"` 帧驱动；白名单 +1 接缝）。 */
  private lan?: LanTransportManager;
  /** 本机 IP 提供器（同网段校验用；缺省恒 ''=不同网段→全走 RELAY，零行为回归）。 */
  private lanLocalAddrProvider: () => string[] = () => [];
  /** 安全可读诊断（仅内网地址/原因码；无 token/密钥/设备标识/正文）：collect 与最近 lan_offer 决策。 */
  private lanDiagCollect: string = '';
  private lanDiagOffer: string = '';
  /** 最近一次直连探测/建连摘要（addr/阶段/结果/耗时/错误码；不含 token/证书）。 */
  private lanDiagAttempt: string = '';
  private lanDiagClient: string = '';
  private lanDiagListener?: () => void;
  private lanDiagGen: number = -1;
  private lanDiagHostMatched: number = 0;
  private lanDiagHostTotal: number = 0;
  private lanDiagMatchAddr: string = '';

  /** AppStore 注册诊断变更监听（摘要变化即 emit，使设置页/UI dump 读到真实最新 attempt/client 阶段）。 */
  setLanDiagListener(listener: () => void): void {
    this.lanDiagListener = listener;
  }

  private diagTouch(): void {
    if (this.lanDiagListener !== undefined) { this.lanDiagListener(); }
  }

  /** AppStore.collectLanLocalAddr 写入采集摘要（picked/interface/异常码）。 */
  setLanCollectDiag(summary: string): void {
    this.lanDiagCollect = summary;
    this.diagTouch();
  }

  private setLanDiagAttempt(text: string): void {
    this.lanDiagAttempt = text;
    this.diagTouch();
  }

  private setLanDiagClient(text: string): void {
    this.lanDiagClient = text;
    this.diagTouch();
  }

  /** 设置页诊断区/窗口 UI dump 读取的摘要（ASCII；不含敏感数据）。 */
  getLanDiagSummary(): string {
    return 'build=lan4 bind=1 collect=' + (this.lanDiagCollect.length > 0 ? this.lanDiagCollect : 'pending')
      + ' offer=' + (this.lanDiagOffer.length > 0 ? this.lanDiagOffer : 'none')
      + ' attempt=' + (this.lanDiagAttempt.length > 0 ? this.lanDiagAttempt : 'none')
      + ' client=' + (this.lanDiagClient.length > 0 ? this.lanDiagClient : 'none');
  }
  /** 0.2.5 激活接线：直连功能总开关（默认 false；AppStore.init 接线后跟随设置）。 */
  private lanDirectEnabled: boolean = false;
  /** 直连生命周期（directReady/直连句柄/60s recheck 调度；Kit-free 可注入）。 */
  private lanLifecycle?: LanDirectLifecycle;
  /** LAN TLS 证书 pin（TOFU）持久化端口；AppStore 注入（缺省 fail-closed：不直连）。 */
  private lanCertPinStore?: LanCertPinStore;

  // ── 0.3.0 跨网直连开关：只门控 bridge 下发的 srflx 候选消费（手机不做主动 STUN 探测） ──
  /** 连接组"跨网直连"开关（默认开；未配对不激活；AppStore.init 接线）。关闭时 srflx 候选只丢弃。 */
  private srflxEnabled: boolean = false;

  /**
   * 0.4.4 消息来源标记：session.history includeSource 旧网关降级标志。
   * 首次 invalid_argument（旧网关白名单拒收该参数）即置位——本 APP 运行期不再发送该参
   * （单次降级，沿用 workspaceScope legacySessionList 先例）；置位后响应无 source，
   * UI 由 source 缺省驱动不显示来源图标。
   */
  private historyIncludeSourceDisabled: boolean = false;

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

  /**
   * P2 event transport for the active connection: non-null ONLY while the connection was created as a
   * P2 dual-codec connection (new reconnect key + local switch on) and the session is ready. Pairing /
   * legacy connections return null -> the coordinator stays fail-closed (no probe, no P2 frame).
   */
  eventTransportOrNull(): SessionEventsTransport | null {
    if (!this.ready || !this.e2e.isP2Active()) {
      return null;
    }
    const service: SessionService = this;
    const transport: SessionEventsTransport = new ServiceSessionEventsTransport(
      (inner: SessionInnerMessage): Promise<E2eeOuterFrame | null> => {
        return service.sealSessionInner(inner);
      },
      (frame: E2eeOuterFrame): boolean => {
        return service.sendOuterFrame(frame);
      },
      (): boolean => {
        return service.ready && service.e2e.isP2Active();
      }
    );
    return transport;
  }

  /** P2 inner seal through the active P2 channel (async crypto); null when no P2 channel is active. */
  private async sealSessionInner(inner: SessionInnerMessage): Promise<E2eeOuterFrame | null> {
    if (!this.e2e.isP2Active() || this.record === undefined) {
      return null;
    }
    const sealed: SealedFrame = await this.e2e.sealP2(inner, 'd:' + this.record.deviceId);
    return sealed.envelope;
  }

  /** Send one already-sealed outer envelope over the active transport (LAN direct first, then relay). */
  sendOuterFrame(frame: E2eeOuterFrame): boolean {
    if (!this.ready || !this.e2e.isP2Active() || this.record === undefined) {
      return false;
    }
    const wire: string = serializeEnvelope(frame as OuterEnvelope);
    return this.sendRawActive(wire);
  }

  /** 直连一期：注入本机 IP 提供器（EntryAbility/AppStore 启动时接线；缺省恒 RELAY 零回归）。 */
  setLanLocalAddrProvider(provider: () => string[]): void {
    this.lanLocalAddrProvider = provider;
  }

  /** LAN-PIN：注入 lan_offer 证书 pin 的 TOFU 持久化端口（AppStore 启动时接线；缺省不直连）。 */
  setLanCertPinStore(store: LanCertPinStore): void {
    this.lanCertPinStore = store;
  }

  /**
   * 0.2.5 激活接线：直连功能总开关（连接组"局域网直连"toggle；默认开但未配对不激活——
   * 未配对时 connect() 不会被调用，lan 管理器不存在）。关闭时立即回退 RELAY 并丢弃直连通道。
   */
  setLanDirectEnabled(enabled: boolean): void {
    this.lanDirectEnabled = enabled === true;
    if (!this.lanDirectEnabled && this.lan !== undefined) {
      if (this.lanLifecycle !== undefined) { this.lanLifecycle.clear(); }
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

  /** 0.4.4：includeSource 是否已降级（旧网关）；诊断/测试读取。 */
  isHistorySourceDowngraded(): boolean { return this.historyIncludeSourceDisabled; }

  /**
   * 直连一期：当前传输状态（direct-lan / direct-remote / relay；UI 状态标签并入 KeepaliveLogic 口径）。
   * 直连通道已关闭（lanDirectReady=false）时即便管理器仍在 3 次失败计数窗口内，
   * 对外也按 relay 展示，不虚报直连。
   */
  getLanTransport(): string {
    if (this.lan === undefined) { return 'relay'; }
    const t: string = this.lan.getTransport();
    if (isDirectTransport(t) && !this.isLanDirectReady()) { return 'relay'; }
    return t;
  }

  isLanDirectReady(): boolean {
    return this.lanLifecycle !== undefined && this.lanLifecycle.isReady();
  }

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
    this.handshakeFromInvalidation = false;
    this.relayInterruptedWhileDirect = false;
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
        // 0.2.5 直连一期：直连就绪时 relay 仅承载信令——relay 非终态抖动/重认证不等于会话断
        // （E2E 在直连通道上延续，不清通道/实证时间戳）。relay 终态（offline）仍全局生效。
        const directActive: boolean = shouldPreserveE2EOnRelayReauth(this.isLanDirectReady(), state);
        if (state === 'disconnected' || state === 'offline' || state === 'error' || state === 'reconnecting') {
          if (!directActive) {
            this.ready = false;
            this.handshakeInFlight = false;
            this.handshakeFromInvalidation = false;
            this.ctrlFailures = 0;
            // 断开即清实证时间戳（"上次在线"由 AppStore 在断开前捕获，息屏期如实显示）。
            this.lastEvidenceAtMs = 0;
            this.e2e.clearChannel();
            this.relayInterruptedWhileDirect = false;
          }
          if (!directActive && (state === 'disconnected' || state === 'offline' || state === 'error')) {
            this.rejectAll(new AppError('peer_offline', 'The peer is offline.') as Error);
          }
          // M-02r 对称标记：直连就绪期间 relay 断开/错误/重连（非终态）→ 记断开标记，
          // 待 relay 重认证到达且 E2E ready 时强制复位（见 authenticated 分支 / onAuthenticated）。
          if (directActive) {
            this.relayInterruptedWhileDirect = true;
            diagRecord('lan_transport', 'relay_jitter_marked_while_direct', 0, 0);
          }
        }
        if (state === 'open') {
          // 直连就绪时 relay 重连打开不得清 E2E 通道/握手态（普通 relay 抖动，不发新 hs）。
          if (directActive) {
            diagRecord('lan_transport', 'relay_open_ignored_direct_active', 0, 0);
            return;
          }
          this.ready = false;
          this.handshakeInFlight = false;
          this.handshakeFromInvalidation = false;
          this.relayInterruptedWhileDirect = false;
          this.e2e.clearChannel();
        }
        if (state === 'authenticated') {
          // 直连就绪时 relay 重认证不清 E2E、不发起新 hs（密钥延续）；
          // 例外（0.4.3 M-02r 对称）：E2E ready 且直连期间 relay 发生过断开标记 → 强制复位重握手。
          if (directActive) {
            if (this.maybeResetOnRelayReauth()) { return; }
            diagRecord('lan_transport', 'relay_reauth_ignored_direct_active', 0, 0);
            return;
          }
          // 中继层认证完成（device.welcome）但 E2E 握手尚未完成：对外仍显示“握手中”，
          // 只有 hs finish 校验通过后才回调 onConnection('authenticated','e2e ready')。
          this.callbacks?.onConnection('open', 'relay authenticated');
          return;
        }
        this.callbacks?.onConnection(state, detail);
      },
      onAuthenticated: () => {
        if (this.isLanDirectReady()) {
          // M-02r 对称（0.4.3）：ready 且直连期间 relay 断开过 → 强制复位重握手；否则仅记诊断。
          if (!this.maybeResetOnRelayReauth()) {
            diagRecord('lan_transport', 'relay_reauth_ignored_direct_active', 0, 0);
          }
          return;
        }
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
    this.handshakeFromInvalidation = false;
    this.relayInterruptedWhileDirect = false;
    this.e2e.clearChannel();
    if (this.lanLifecycle !== undefined) { this.lanLifecycle.clear(); }
    if (this.lan !== undefined) {
      this.lan.close();
    }
    this.relay.close();
    this.rejectAll(new AppError('peer_offline', 'The peer is offline.') as Error);
  }

  // -------------------------------------------------------------------------
  // 0.2.5 直连一期（同局域网直连）：信令接收 / 直连通道 / 状态机 / 密钥延续
  // 方案：docs/设计评审-直连一期-20261222.md（项目组 5 决策全批）。
  // -------------------------------------------------------------------------

  private setupLanTransport(): void {
    if (this.lanLifecycle !== undefined) { this.lanLifecycle.clear(); }
    if (this.lan !== undefined) { this.lan.close(); }
    // 直连生命周期 + 60s recheck 调度下沉到 Kit-free LanDirectLifecycle（主机测试可组合 manager 验证）。
    const lifecycleCallbacks: LanDirectLifecycleCallbacks = {
      onTransportDiag: (state: string, detail: string) => {
        diagRecord('lan_transport', state + ' ' + detail, 0, 0);
      },
      onConnection: (state: string, detail: string) => {
        this.callbacks?.onConnection(state, detail);
      },
      onReady: (_transport: LanDirectTransport) => {
        // E2E 会话密钥延续——不发新 hs；只重放从未成功交给传输的密封帧（策略 A）。
        this.replayPendingOnTransportSwitch();
      },
      onLostDiag: (code: number, lastErrorCode: string) => {
        diagRecord('lan_transport', 'lost code_' + code + ' ' + lastErrorCode, 0, 0);
      },
      onTerminal: (code: number, lastErrorCode: string) => {
        // 终态红线（0.2.3 口径同表）：停一切自动重连（含 relay），清 E2E/在途并回调 host_offline。
        this.ready = false;
        this.e2e.clearChannel();
        this.rejectAll(new AppError('peer_offline', 'The peer is offline.') as Error);
        this.relay.enterTerminal('lan terminal ' + code + ' ' + lastErrorCode);
        this.callbacks?.onConnection('host_offline', 'lan terminal ' + code + ' ' + lastErrorCode);
      }
    };
    this.lanLifecycle = new LanDirectLifecycle(new SystemLanRecheckTimerPort(), (): Promise<void> => {
      if (this.lan === undefined) { return Promise.resolve(); }
      return this.lan.recheckDirect(this.lanLocalAddrProvider(), Date.now());
    }, lifecycleCallbacks);
    const hooks: LanTransportHooks = {
      connectDirect: (candidate: LanCandidate): Promise<LanDirectTransport> => {
        return this.openDirectChannel(candidate);
      },
      probe: (candidate: LanCandidate, timeoutMs: number): Promise<boolean> => {
        return this.probeDirectCandidate(candidate, timeoutMs);
      },
      onTransportChange: (state: string, detail: string) => {
        // 直连失效握手在途时传输离开直连（含回退 relay），旧握手的传输上下文已失效；
        // 清握手标记，允许 relay 已认证时后续三码再次复位（不自动重发、不改普通握手）。
        if (!isDirectTransport(state) && this.handshakeInFlight && this.handshakeFromInvalidation) {
          this.handshakeInFlight = false;
          this.handshakeFromInvalidation = false;
        }
        if (this.lanLifecycle !== undefined) { this.lanLifecycle.onTransportChange(state, detail); }
      },
      onDirectReady: (transport: LanDirectTransport) => {
        if (this.lanLifecycle !== undefined) { this.lanLifecycle.onDirectReady(transport); }
      },
      onDirectLost: (code: number, lastErrorCode: string) => {
        // 直连在失效握手在途时丢失 → 清握手标记（下次三码可重新复位；不自动重发）。
        this.handshakeInFlight = false;
        this.handshakeFromInvalidation = false;
        if (this.lanLifecycle !== undefined) { this.lanLifecycle.onDirectLost(code, lastErrorCode); }
      },
      onDirectTerminal: (code: number, lastErrorCode: string) => {
        // 直连终态同样中断在途失效握手；清标记，终态红线由 lifecycle.onTerminal 执行。
        this.handshakeInFlight = false;
        this.handshakeFromInvalidation = false;
        if (this.lanLifecycle !== undefined) { this.lanLifecycle.onDirectTerminal(code, lastErrorCode); }
      },
      onDirectFrame: (text: string) => {
        this.handleFrame(text).catch((e: Error) => {
          this.reportError(e);
        });
      }
    };
    this.lan = new LanTransportManager(hooks);
  }

  /** 候选 → wss URL（bridge lan-listener；isLanDirectUrl 校验 wss://<IP>[:port]；IPv6 需方括号）。 */
  private lanDirectUrlOf(candidate: LanCandidate): string {
    const host: string = candidate.addr.indexOf(':') >= 0 ? '[' + candidate.addr + ']' : candidate.addr;
    return 'wss://' + host + ':' + candidate.port;
  }

  /** 候选证书 pin（来自 lan_offer）；缺失/非法一律空串（下层 fail-closed）。 */
  private lanCertFpOf(candidate: LanCandidate): string {
    return candidate.lanCertFp !== undefined ? candidate.lanCertFp : '';
  }

  /** 一次 TCP+TLS+WS 升级握手探测（≤timeoutMs；成功即关——DIRECT-LAN 态 60s 复查 / RELAY 态迟滞）。 */
  private async probeDirectCandidate(candidate: LanCandidate, timeoutMs: number): Promise<boolean> {
    const url: string = this.lanDirectUrlOf(candidate);
    const pin: string = this.lanCertFpOf(candidate);
    if (!isValidLanCertFp(pin)) {
      diagRecord('lan_pin', 'probe_pin_missing', 0, 0);
      return false;
    }
    const probe: LanDirectClient = new LanDirectClient();
    const startedAt: number = Date.now();
    const bindTxt: string = candidate.localBindAddr !== undefined && candidate.localBindAddr.length > 0
      ? candidate.localBindAddr : 'wild';
    this.setLanDiagAttempt('probe_sent ' + candidate.addr + ':' + candidate.port + ' bind=' + bindTxt);
    return new Promise<boolean>((resolve: (ok: boolean) => void) => {
      let done: boolean = false;
      const finish = (ok: boolean, why: string): void => {
        if (done) { return; }
        done = true;
        this.setLanDiagAttempt((ok ? 'probe_ok ' : 'probe_fail ') + candidate.addr + ':' + candidate.port
          + ' bind=' + bindTxt + ' why=' + why + ' ms=' + (Date.now() - startedAt));
        try { probe.close(); } catch (e) { /* ignore */ }
        resolve(ok);
      };
      const timer: number = setTimeout(() => finish(false, 'timeout'), timeoutMs);
      const cb: LanDirectCallbacks = {
        onFrame: (_text: string) => { /* 探测只验握手，不消费业务帧 */ },
        onState: (state: string, detail: string) => {
          if (state === 'authenticated' || state === 'open') {
            clearTimeout(timer);
            finish(true, state);
          } else if (state === 'error' || state === 'offline' || state === 'disconnected') {
            clearTimeout(timer);
            finish(false, state + ':' + detail);
          }
        },
        onClose: (code: number, _reason: string, _manual: boolean) => {
          clearTimeout(timer);
          finish(false, 'close_' + code);
        },
        onDiag: (event: string, result: string, _bytes: number) => {
          this.setLanDiagClient('probe_evt ' + event + ':' + result + ' ' + candidate.addr);
        }
      };
      probe.connectDirect(url, this.token, this.record !== undefined ? this.record.deviceId : '', cb, pin,
        candidate.localBindAddr !== undefined ? candidate.localBindAddr : '')
        .then(() => { /* open 已在 onState finish(true) */ })
        .catch((e: Error) => {
          clearTimeout(timer);
          finish(false, 'reject_' + errorCodeOf(e, 'error'));
        });
    });
  }

  /** 直连通道建连（device.hello 同帧；认证由 device.welcome 驱动，与 relay 语义一致）。 */
  private openDirectChannel(candidate: LanCandidate): Promise<LanDirectTransport> {
    const url: string = this.lanDirectUrlOf(candidate);
    const pin: string = this.lanCertFpOf(candidate);
    if (!isValidLanCertFp(pin)) {
      diagRecord('lan_pin', 'connect_pin_missing', 0, 0);
      return Promise.reject(new AppError('cert_pin_invalid', 'lan cert pin required') as Error);
    }
    const client: LanDirectClient = new LanDirectClient();
    return new Promise<LanDirectTransport>((resolve: (t: LanDirectTransport) => void, reject: (e: Error) => void) => {
      let settled: boolean = false;
      const connStartedAt: number = Date.now();
      const connBindTxt: string = candidate.localBindAddr !== undefined && candidate.localBindAddr.length > 0
        ? candidate.localBindAddr : 'wild';
      const timer: number = setTimeout(() => {
        if (settled) { return; }
        settled = true;
        this.setLanDiagAttempt('connect_fail ' + candidate.addr + ':' + candidate.port + ' bind=' + connBindTxt
          + ' why=timeout ms=' + (Date.now() - connStartedAt));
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
          this.setLanDiagAttempt('connect_ok ' + candidate.addr + ':' + candidate.port + ' bind=' + connBindTxt
            + ' ms=' + (Date.now() - connStartedAt));
          resolve(client);
        },
        onClose: (code: number, _reason: string, manual: boolean) => {
          if (!settled) {
            settled = true;
            clearTimeout(timer);
            this.setLanDiagAttempt('connect_fail ' + candidate.addr + ':' + candidate.port + ' bind=' + connBindTxt
              + ' why=close_' + code + ' ms=' + (Date.now() - connStartedAt));
            reject(new AppError('peer_offline', 'direct closed code ' + code) as Error);
          }
          if (this.lan !== undefined) { this.lan.onDirectClientClose(code, '', manual); }
        },
        onDiag: (event: string, result: string, bytes: number) => {
          diagRecord('lan_direct_' + event, result, bytes, 0);
          this.setLanDiagClient('conn_evt ' + event + ':' + result + ' ' + candidate.addr);
        },
        onTransportError: (code: string, message: string, retryable: boolean, retryAfterMs: number) => {
          // 仅在已认证直连连接（client 内已门控 authenticated）收到的三显式码 → 复位+经当前传输重握手。
          if (isSessionInvalidationCode(code)) {
            diagRecord('lan_direct', 'session_error_' + code, 0, 0);
            this.reportError(new AppError(code, message, retryable, retryAfterMs) as Error);
          }
        }
      };
      client.connectDirect(url, this.token, this.record !== undefined ? this.record.deviceId : '', cb, pin,
        candidate.localBindAddr !== undefined ? candidate.localBindAddr : '')
        .catch((e: Error) => {
          if (settled) { return; }
          settled = true;
          clearTimeout(timer);
          this.setLanDiagAttempt('connect_fail ' + candidate.addr + ':' + candidate.port + ' bind=' + connBindTxt
            + ' why=reject_' + errorCodeOf(e, 'error') + ' ms=' + (Date.now() - connStartedAt));
          reject(e);
        });
    });
  }

  /** 传输路由：直连（DIRECT-LAN/DIRECT-REMOTE）就绪时业务帧走直连；否则走 relay（零回归）。 */
  private sendRawActive(text: string): boolean {
    if (this.isLanDirectReady() && this.lan !== undefined) {
      const t: string = this.lan.getTransport();
      if (isDirectTransport(t)) {
        // 经管理器取直连句柄：SessionService 不持直连客户端引用，回调时已存 onDirectReady。
        const ok: boolean = this.sendRawViaDirect(text);
        if (ok) { return true; }
        // 直连发送失败：回退 relay 发送（信令层与业务层均可用）。
      }
    }
    return this.relay.sendRaw(text);
  }

  private sendRawViaDirect(text: string): boolean {
    if (this.lanLifecycle === undefined) { return false; }
    const transport: LanDirectTransport | undefined = this.lanLifecycle.getTransport();
    if (transport === undefined) { return false; }
    return transport.sendRaw(text);
  }

  /**
   * 策略 A（项目组决策 2）：传输切换只重放「从未成功交给传输」的密封帧（保持原序）。
   *  - 未 seal（wire 空）跳过，由 seal().then 完成发送；
   *  - 已成功交给任一传输（sentToTransport=true）的未 ack 帧不自动重放（避免 gateway seq_replayed/重复副作用），
   *    保留既有超时/调用方幂等重试；
   *  - 仅发送未成功过的密封帧；发送成功即记 sentToTransport=true；
   *  - 不发新 hs（TRANSPORT_SWITCH_SENDS_NEW_HS=false 红线）。
   */
  private replayPendingOnTransportSwitch(): void {
    if (!TRANSPORT_SWITCH_SENDS_NEW_HS) {
      let skippedInflight: number = 0;
      this.pending.forEach((call: PendingCall) => {
        // r10 replay 门控：seal 完成前 wire 为空串，不得把空帧发到直连通道；
        // 该 pending 由 request() 的 seal().then 在 seal 完成后经 sendRawActive 发送。
        if (!isReplayablePendingWire(call.wire)) {
          diagRecord('lan_replay', 'skipped_unsealed', 0, 0);
          return;
        }
        if (call.sentToTransport) {
          // 策略 A：已成功交给传输的帧不重放（可能已送达，仅响应丢失）。
          skippedInflight++;
          return;
        }
        const ok: boolean = this.sendRawActive(call.wire);
        if (ok) { call.sentToTransport = true; }
        diagRecord('lan_replay', ok ? call.method : call.method + '_send_failed', 0, 0);
      });
      if (skippedInflight > 0) {
        diagRecord('lan_replay', 'skipped_inflight', skippedInflight, 0);
      }
    }
  }

  /**
   * 三显式会话失效码的统一复位（与 Android B 对齐）。
   * 只在已认证 relay 或直连就绪时由外层 error / 内层 e2e 错误进入；清 E2E 与会话状态后强制重握手。
   * 普通 relay 抖动/重连不调用本方法（不 reset、不重握手、不 reject 在途）。
   */
  private resetSessionForInvalidation(code: string): void {
    this.ready = false;
    this.handshakeInFlight = false;
    this.handshakeFromInvalidation = false;
    this.e2e.clearChannel();
    diagRecord('handshake', 'session_invalidated_' + code, 0, 0);
  }

  /**
   * M-02r 对称复位（0.4.3）：relay 重认证到达且 E2E ready 且直连期间有断开标记 →
   * 清 E2E + 强制重握手（relay_reauth_rekey），消除旧 kid 会话跨 relay 切换残留；
   * 无断开标记（纯重认证）返回 false，保持既有 relay_reauth_ignored 行为。
   * 返回 true 表示已执行复位与重握手（调用方不得再发 startHandshake）。
   */
  private maybeResetOnRelayReauth(): boolean {
    if (this.ready !== true || this.relayInterruptedWhileDirect !== true) { return false; }
    this.relayInterruptedWhileDirect = false;
    diagRecord('lan_transport', 'relay_reauth_rekey', 0, 0);
    this.resetSessionForInvalidation('relay_reauth_rekey');
    this.handshakeFromInvalidation = true;
    this.startHandshake(true, true);
    if (!this.handshakeInFlight) { this.handshakeFromInvalidation = false; }
    return true;
  }

  private reportError(e: Error): void {
    const code: string = errorCodeOf(e, 'internal');
    diagRecord('frame', code, 0, 0);
    // 同一会话上下文的“失效握手”在途期间，重复/并发三码只吸收（不重复 clearChannel/ctrl/UI）；
    // 握手完成/失败后会清 handshakeFromInvalidation，后续真实的新失效码仍可再次复位。
    if (isSessionInvalidationCode(code) && this.handshakeInFlight && this.handshakeFromInvalidation) {
      diagRecord('handshake', 'session_invalidation_duplicate_ignored', 0, 0);
      return;
    }
    // 需求②：rekey_required 是会话老化（nonce/max_frames/max_age 耗尽）——同一 hs 通道静默重握手，
    // 不算断线、不显示断线文案（方案 §2.3 密钥重协商小节，单测锁定）。
    if (code === 'rekey_required') {
      this.resetSessionForInvalidation(code);
      this.handshakeFromInvalidation = true;
      // 例外路径：rekey_required 即使直连就绪也允许经当前活动传输发起重握手（已清 channel，不再二次清）。
      this.startHandshake(true, true);
      if (!this.handshakeInFlight) { this.handshakeFromInvalidation = false; }
      return;
    }
    // 需求②：网关重启（e2e 信封得 gateway_restarted/session_absent）= 电脑端离线实证（host_offline），
    // 透传给 UI 显示红点；传输层退避重连后走持久 relayToken 重握手恢复（不需重新配对）。
    // 0.4.3 重放帧断连循环修复：seq_replayed（重放守卫拒绝）/kid_mismatch（密钥代际不匹配）
    // 加入同一失效白名单分支——清 channel + 强制重握手（双方序号视角归零），与既有三码同路径。
    if (code === 'gateway_restarted' || code === 'session_absent'
      || code === 'seq_replayed' || code === 'kid_mismatch') {
      this.callbacks?.onConnection('host_offline', code);
      this.resetSessionForInvalidation(code);
      this.handshakeFromInvalidation = true;
      // 例外路径：gateway 会话不存在，直连就绪时也必须重发 ctrl→hs（force=true；已清 channel）。
      this.startHandshake(true, true);
      if (!this.handshakeInFlight) { this.handshakeFromInvalidation = false; }
    }
    this.callbacks?.onError(code, userMessageFor(code));
  }

  private handleRelayError(code: string, message: string, retryable: boolean, retryAfterMs: number): void {
    // （显式白名单）：直连就绪时 relay 仅承载信令——仅六类非认证 relay 错误
    // （peer_offline/rate_limited/too_large/invalid_argument/not_found/internal）不 rejectAll 直连在途业务；
    // unauthenticated/forbidden/conflict/未知 code 仍按原逻辑处理（不吞）；
    // gateway_restarted/session_absent/rekey_required 由 reportError 的强制重握手例外处理（不在此忽略）。
    if (shouldIgnoreRelayErrorWhileDirect(this.isLanDirectReady(), code)) {
      diagRecord('lan_transport', 'relay_error_ignored_direct_active', 0, 0);
      return;
    }
    // 外层 relay error 三显式码（仅已认证 relay/直连就绪）→ 复用 reportError 的复位+强制重握手；
    // 未认证/配对前不触发、不改既有 onError/认证路径；普通抖动/未知 code 不走此分支。
    if (canApplySessionInvalidation(code, this.relay.isAuthenticated(), this.isLanDirectReady())) {
      diagRecord('lan_transport', 'session_error_' + code, 0, 0);
      this.reportError(new AppError(code, message, retryable, retryAfterMs) as Error);
      return;
    }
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
      this.handshakeFromInvalidation = false;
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
  private startHandshake(force: boolean = false, skipE2EClear: boolean = false): void {
    if (this.record === undefined) { return; }
    // 直连就绪时普通 relay 重认证不得发起新 hs；仅 force（gateway_restarted/session_absent/rekey_required）例外。
    if (!canStartRelayHandshake(this.isLanDirectReady(), force)) {
      diagRecord('lan_transport', 'handshake_skipped_direct_active', 0, 0);
      return;
    }
    if (this.handshakeInFlight) { return; }
    this.handshakeInFlight = true;
    this.ready = false;
    // resetSessionForInvalidation 已清过 channel；失效重握手传 skipE2EClear=true，保证一次失效只清一次。
    if (!skipE2EClear) { this.e2e.clearChannel(); }
    try {
      const ctrl: ControlFrame = makeControlFrame('device_connected', this.record.deviceId);
      const wire: string = JSON.stringify(ctrl);
      const ok: boolean = this.sendRawActive(wire);
      diagRecord('handshake', ok ? 'ctrl_sent' : 'ctrl_send_failed', wire.length, 0);
      if (!ok) {
        this.handshakeInFlight = false;
        this.handshakeFromInvalidation = false;
        this.reportError(new AppError('peer_offline', 'ctrl send failed') as Error);
      }
    } catch (e) {
      this.handshakeInFlight = false;
      this.handshakeFromInvalidation = false;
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
        this.handshakeFromInvalidation = false;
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
      const decoded: DecodedInner = await this.e2e.openRaw(env, 'd:' + this.record.deviceId);
      // Any successfully decrypted e2e frame (legacy response or P2 session.* event) = online evidence.
      this.lastEvidenceAtMs = Date.now();
      if (decoded.family === 'legacy') {
        const inner: InnerMessage | undefined = decoded.legacy;
        if (inner !== undefined && inner.kind === 'res') {
          this.resolvePending(inner as InnerResponse);
        }
        return;
      }
      // P2 inner never enters the legacy pending request table.
      if (decoded.family === 'p2' && decoded.p2 !== undefined && this.callbacks !== undefined
        && this.callbacks.onSessionInner !== undefined) {
        this.callbacks.onSessionInner(decoded.p2);
      }
      return;
    }
    // 其它中继控制帧（device.welcome / error 已由 RelayClient 处理）；lan 信令帧路由直连管理器
    if (kind === 'lan') { await this.handleLanFrame(text); }
  }

  /**
   * 0.2.5 直连一期：relay 信令通道 `t:"lan"` 帧（PC 候选广播）路由到 LanTransportManager。
   * 非法帧在管理器内静默丢弃（信令层不可信；认证层兜底，方案 §4）。
   * 0.3.0 设计稿口径（R9-03 纠偏）：候选生成只在 PC bridge 侧，手机不做主动 STUN 探测；
   *  - "跨网直连"开关关闭 → srflx 候选整帧丢弃（host 候选不受影响）；
   *  - 开关开启 → bridge 下发的 srflx 候选原样交管理器，按 priority 队列出站直连 →
   *    DIRECT-REMOTE 态（失败 3 次 2s 回退 RELAY，M1 状态机既有口径）。
   */
  private async handleLanFrame(text: string): Promise<void> {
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
    // TOFU/入队前先做完整资格门（gen 防旧 + TTL 限制本机处理时长 + 类型/开关/网段）。
    // 旧 gen 或已超出本机 TTL 窗口的候选不得学习 pin、不得探测；TTL 不识别重放本身（防旧依赖 gen 单调），
    // 不宣称 TTL 防重放（口径）。
    const localAddrs: string[] = this.lanLocalAddrProvider();
    const diagBase: string = 't=' + c.type + ' g=' + c.gen + ' locals=' + localAddrs.length
      + ' first=' + (localAddrs.length > 0 ? localAddrs[0] : 'none');
    if (c.gen !== this.lanDiagGen) {
      this.lanDiagGen = c.gen;
      this.lanDiagHostMatched = 0;
      this.lanDiagHostTotal = 0;
      this.lanDiagMatchAddr = '';
    }
    if (c.type === LAN_CANDIDATE_TYPE_HOST) { this.lanDiagHostTotal++; }
    if (this.lan.isStaleGen(c.gen)) {
      this.lanDiagOffer = diagBase + ' reject=stale_gen';
      diagRecord('lan_offer', 'stale_gen_ignored', 0, 0);
      return;
    }
    const receivedAtMs: number = Date.now();
    if (isLanOfferExpired(c.ttlMs, receivedAtMs, Date.now())) {
      this.lanDiagOffer = diagBase + ' reject=expired';
      diagRecord('lan_offer', 'expired_ignored', 0, 0);
      return;
    }
    if (!isLanOfferEligibleForPin(localAddrs, c, this.srflxEnabled, receivedAtMs, Date.now())) {
      // 资格不符（本候选与所有真实 LAN 本地地址不同网段/门控）：不学习 pin；交管理器按既有语义丢弃/触发回退。
      // 诊断按 gen 聚合：记录 hostMatch=已匹配/总 host 候选，避免最后一个异构候选（.21/IPv6）覆盖此前 .25 的匹配事实。
      if (c.type === LAN_CANDIDATE_TYPE_HOST && this.lanDiagHostMatched > 0) {
        this.lanDiagOffer = diagBase + ' hostMatch=' + this.lanDiagHostMatched + '/' + this.lanDiagHostTotal
          + ' eligible=1 matchAddr=' + this.lanDiagMatchAddr + ' lastReject=no_subnet_or_gate';
      } else {
        this.lanDiagOffer = diagBase + ' hostMatch=' + this.lanDiagHostMatched + '/' + this.lanDiagHostTotal
          + ' reject=no_subnet_or_gate';
      }
      diagRecord('lan_offer', 'not_eligible_no_tofu', 0, 0);
      this.lan.onLanFrame(text, localAddrs);
      return;
    }
    const bindHint: string = c.type === LAN_CANDIDATE_TYPE_HOST ? pickMatchingLocalAddr(localAddrs, c) : '';
    if (c.type === LAN_CANDIDATE_TYPE_HOST) {
      this.lanDiagHostMatched++;
      this.lanDiagMatchAddr = c.addr;
    }
    // P1 LAN-PIN：lan_offer 必须携带合法 lanCertFp；无 pin/变更/存储失败一律 fail-closed（不转交管理器 → 留 relay）。
    const pinOk: boolean = await this.admitLanCertPin(this.lanCertFpOf(c));
    this.lanDiagOffer = diagBase + ' eligible=1 hostMatch=' + this.lanDiagHostMatched + '/' + this.lanDiagHostTotal
      + (c.type === LAN_CANDIDATE_TYPE_HOST ? ' matchAddr=' + c.addr : '')
      + ' bind=' + (bindHint.length > 0 ? bindHint : 'wild') + ' pin=' + (pinOk ? 'ok' : 'reject');
    if (!pinOk) { return; }
    // 等待持久化期间可能已过期：再次核验 TTL 后才允许入队（fail-closed）。
    if (isLanOfferExpired(c.ttlMs, receivedAtMs, Date.now())) {
      this.lanDiagOffer = diagBase + ' reject=expired_before_enqueue';
      diagRecord('lan_offer', 'expired_before_enqueue', 0, 0);
      return;
    }
    this.lan.onLanFrame(text, localAddrs);
  }

  /**
   * P1 TOFU pin 门：首次看到合法 lanCertFp 时持久化学习；之后必须一致，不静默重学。
   * 任何失败都只记脱敏诊断（不打印指纹/证书），返回 false 即不尝试直连（回 relay）。
   */
  private async admitLanCertPin(offeredPin: string): Promise<boolean> {
    if (this.lanCertPinStore === undefined) {
      diagRecord('lan_pin', 'pin_store_missing', 0, 0);
      return false;
    }
    const stored: string = this.lanCertPinStore.load();
    const res = resolveLanCertPin(stored, offeredPin);
    if (!res.ok) {
      diagRecord('lan_pin', res.reason, 0, 0);
      return false;
    }
    if (res.learned) {
      let saved: boolean = false;
      try {
        saved = await this.lanCertPinStore.save(res.pin);
      } catch (e) {
        saved = false;
      }
      if (!saved) {
        diagRecord('lan_pin', 'pin_store_failed', 0, 0);
        return false;
      }
      diagRecord('lan_pin', 'tofu_learned', 0, 0);
    }
    return true;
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
    // Active channel includes the P2 dual-codec connection: legacy RPC rides its byte-equivalent legacy branch.
    if (!this.ready || !this.e2e.hasChannel() || this.e2e.getChannel() === undefined) {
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
          // 策略 A：发送成功即标记“已交给传输”，后续传输切换不再自动重放该帧。
          if (ok && call !== undefined) { call.sentToTransport = true; }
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
      // 0.2.1 会话范围：网关按 p41 契约「仅当请求显式带 workspaceScope 才下发 workspace* 字段」，
      // 因此 all 也必须显式发送才能拿到分组信息；旧网关对未知参数返回 invalid_argument，由 AppStore 走
      // p27 旧网关降级（去掉扩展参数重试一次，按不支持分组处理）。
      if (filters.workspaceScope !== undefined) {
        params.workspaceScope = filters.workspaceScope;
      }
      // P2 opt-in（仅开关 on 且能力 Unknown 探测/Supported 对账时由调用方置 true）；缺省不发送，旧形状不变。
      if (filters.eventCursor === true) {
        params.eventCursor = true;
      }
      // 0.4.4：列表行追加 lastMessageAt（最新消息时间）；缺省不发送（旧行形状），
      // 旧网关 invalid_argument 由 AppStore 单次降级（其余参数保留）。
      if (filters.lastMessageAt === true) {
        params.lastMessageAt = true;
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

  /**
   * 2026-12-24 置顶联动：session.pin / session.unpin / session.pinSet。
   * 成功返回 Host 权威完整集 pinnedSessionIds（最近钉住在前）；失败抛 AppError（code/message 原样保留，
   * 由调用方按「pinSet 探测阶段才判能力缺失、pin/unpin 只作业务错误」分类）。
   */
  async pinSession(sessionId: string): Promise<string[]> {
    const params: SessionPinParams = { sessionId: sessionId };
    const inner: InnerMessage = await this.request('session.pin', params, 20000);
    const res: SessionPinResult = this.unwrap<SessionPinResult>('session.pin', inner);
    return res.pinnedSessionIds;
  }

  async unpinSession(sessionId: string): Promise<string[]> {
    const params: SessionPinParams = { sessionId: sessionId };
    const inner: InnerMessage = await this.request('session.unpin', params, 20000);
    const res: SessionPinResult = this.unwrap<SessionPinResult>('session.unpin', inner);
    return res.pinnedSessionIds;
  }

  async getPinSet(): Promise<string[]> {
    const empty: SessionPinSetParams = {};
    const inner: InnerMessage = await this.request('session.pinSet', empty, 20000);
    const res: SessionPinResult = this.unwrap<SessionPinResult>('session.pinSet', inner);
    return res.pinnedSessionIds;
  }

  /**
   * 2026-12-24 置顶能力探测：session.list { query: PIN_PROBE_QUERY }。
   * 旧网关接受任意 query 并正常返回列表结果（无 pinSupported 字段 → false，不超时）；
   * 新网关返回 pinSupported boolean；缺失/false → false。本方法不调用 session.pinSet。
   */
  async probePinSupport(): Promise<boolean> {
    const params: SessionPinProbeParams = { query: PIN_PROBE_QUERY };
    const inner: InnerMessage = await this.request('session.list', params, 20000);
    const res: SessionListResult = this.unwrap<SessionListResult>('session.list', inner);
    return res.pinSupported === true;
  }

  async createSession(requestId: string): Promise<SessionCreateResult> {
    const params: SessionCreateParams = { requestId: requestId };
    const inner: InnerMessage = await this.request('session.create', params, 20000);
    return this.unwrap<SessionCreateResult>('session.create', inner);
  }

  /**
   * 0.4.4 消息来源标记：默认 opt-in 发送 includeSource:true（新网关为
   * role=user 投影项附 source:'phone'|'pc'）。旧网关对未知参数回 invalid_argument →
   * shouldFallbackHistorySource 单次降级：置会话级标志不再发送该参并按旧参数重试一次；
   * 非降级错误原样上抛。标志对本类全部 history 调用点生效（详情页刷新/分页/恢复/itemSync）。
   */
  async history(sessionId: string, beforeSeq?: number, limit?: number): Promise<SessionHistoryResult> {
    if (!this.historyIncludeSourceDisabled) {
      const withSource: SessionHistoryParams = { sessionId: sessionId, includeSource: true };
      if (beforeSeq !== undefined) { withSource.beforeSeq = beforeSeq; }
      if (limit !== undefined) { withSource.limit = limit; }
      try {
        const inner: InnerMessage = await this.request('session.history', withSource, 20000);
        return this.unwrap<SessionHistoryResult>('session.history', inner);
      } catch (e) {
        if (shouldFallbackHistorySource(errorCodeOf(e, 'internal'), true, this.historyIncludeSourceDisabled)) {
          this.historyIncludeSourceDisabled = true;
          diagRecord('history_source', 'downgrade_legacy_gateway', 0, 0);
          // 落入下方旧参数请求：本调用内重试一次（此后所有调用直接走旧形状，不再带参）。
        } else {
          // ArkTS（arkts-limited-throw）：catch 形参不得直接重抛，须 as Error 收窄。
          throw e as Error;
        }
      }
    }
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

  /**
   * 列出会话内全部图片引用（user+assistant，最多 256，排序由网关保证，无字节）。
   * 可选 RPC：旧网关返回 method not found/unknown 时抛出 AppError，由调用方静默降级（不写 errorText）。
   * 超时沿用 history 的 20s 口径；结果经 Protocol.parseAttachmentList 严格校验。
   */
  async listSessionImages(sessionId: string): Promise<SessionImageRef[]> {
    const params: SessionAttachmentsListParams = { sessionId: sessionId };
    const inner: InnerMessage = await this.request('session.attachments.list', params, 20000);
    const result: SessionAttachmentsListResult = this.unwrap<SessionAttachmentsListResult>('session.attachments.list', inner);
    return result.images;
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
