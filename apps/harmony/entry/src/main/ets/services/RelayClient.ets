/**
 * RelayClient：只负责 TLS/WSS 传输、首帧认证、心跳与重连退避（方案 §6.2）。
 * 业务加解密全部在 E2EClient/SessionService，本类不解析内层业务明文。
 *
 * 与真实中继对齐（DshMobile/packages/relay/src/relay.ts，2026-12-18 核对）：
 *  - /v1/ws/device 首帧 `{v:1,t:"device.hello",deviceId,token}`；成功回 `device.welcome`，
 *    收到 welcome 才算 authenticated；失败中继发 `t:"error"` 帧后以 1008 关闭。
 *  - /v1/ws/pair 首帧可发 `{v:1,t:"pair.hello",pairingId}`（中继消费、不转交桥接），随后
 *    PairingDevice 的 `pair` 帧（t:"pair", pairingId=...）由其转发到桥接/网关。
 *  - 中继心跳 = WebSocket 协议层 ping/pong（25s ping，2 次无 pong terminate），不是 JSON 帧；
 *    设备认证后只接受 `e2e` / `ctrl` / `hs` 三种应用帧，配对通道只接受 `pair` / `e2e`，
 *    发 `{"v":1,"t":"ping"}` 会被 `invalid_argument` 拒绝并消耗限流令牌，故本类不发应用层 ping。
 *    ArkTS `WebSocketRequestOptions.pingInterval/pongTimeout`（API 21+）仅设备通道启用；
 *    配对通道置 0 关闭（SAS 等待期间保持零应用帧，不触发任何非 pair/e2e 帧），
 *    中继 25s 协议层 ping 仍由系统栈自动 pong；120s 空闲关闭由服务端/客户端看门狗驱动。
 *  - 空闲：中继认证后 120s 无任何应用帧以 1001 关闭（ping/pong 不续期），客户端按关闭→退避重连；
 *    另设客户端兜底：>135s 无任何入站帧即主动断开重连（detect 僵死链路）。
 *  - 退避：min(30s, 1s*2^attempt) ±20% 抖动，认证成功（device.welcome）归零；终态关闭码
 *    1008/4000/4001 或错误码 unauthenticated/forbidden/conflict 停止自动重连（避免与顶替连接互踢）。
 *  - token 只在 WSS/TLS 内发送，不进日志/诊断；诊断只记录事件、结果码、字节数。
 */
import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppError, errorCodeOf } from '../common/Errors';
import { isRelayUrlAllowed } from '../common/RelayUrlPolicy';
import { RelayErrorFrame, utf8ByteLength, utf8Decode, validateRelayErrorFrame } from '../model/Protocol';
import {
  RELAY_HEARTBEAT_INTERVAL_SEC,
  RELAY_PONG_TIMEOUT_SEC,
  RelayDeviceHelloFrame,
  RelayFrameView,
  RelayPairHelloFrame,
  SerialSendQueue,
  buildDeviceHelloFrame,
  buildPairHelloFrame,
  isClientLinkStale,
  isDeviceWelcomeFor,
  isTerminalRelayCloseCode,
  isTerminalRelayErrorCode,
  nextBackoffDelay,
  shouldEnableClientHeartbeat,
  shouldEnableLinkWatchdog,
  shouldScheduleRelayReconnect
} from './RelayLogic';
import { classifyOfflineDetail } from '../model/KeepaliveLogic';
import {
  KEEPALIVE_MODE_OFF,
  keepaliveReconnectDelayMs,
  normalizeKeepaliveMode,
  shouldAutoReconnectAfterClose
} from '../model/KeepaliveLogic';

export interface RelayCallbacks {
  onFrame: (text: string) => void;
  onState: (state: string, detail: string) => void;
  /** 设备：收到 device.welcome 后触发（SessionService 据此发起 ctrl device_connected 重连握手）。 */
  onAuthenticated?: () => void;
  onRelayError?: (code: string, message: string, retryable: boolean, retryAfterMs: number) => void;
  /** 非手动关闭时的关闭码与原因（配对阶段用于识别 1001 idle timeout）。 */
  onClose?: (code: number, reason: string) => void;
  /** 脱敏诊断：event/result/bytes，禁止传 token/正文。 */
  onDiag?: (event: string, result: string, bytes: number) => void;
}

export class RelayClient {
  private ws?: webSocket.WebSocket;
  private url: string = '';
  private token: string = '';
  private deviceId: string = '';
  private pairingId: string = '';
  private role: string = 'device';
  private callbacks?: RelayCallbacks;
  private watchdogTimer: number = -1;
  private reconnectTimer: number = -1;
  private reconnectAttempt: number = 0;
  private manualClose: boolean = false;
  private state: string = 'disconnected';
  private authenticated: boolean = false;
  private generation: number = 0;
  private lastInboundAt: number = 0;
  private lastRelayErrorCode: string = '';
  /** 配对通道发送队列：保证 pake_confirm 先于后续 device_hello 完成发送（窗10 帧序竞态）。 */
  private readonly pairSendQueue: SerialSendQueue = new SerialSendQueue();
  /** 需求② 保活档位（off=现状事件驱动退避；hours/days/weeks/always=档位约束 + 周期探测节奏）。 */
  private keepaliveMode: string = KEEPALIVE_MODE_OFF;
  /** 当前这段离线的首次断开时刻（档位上限起算点；新 connect 归零，超档置 offline_idle）。 */
  private firstDisconnectAtMs: number = 0;
  /** M-06：直连终态锁；true 时 relay 不再排自动重连（显式 connect() 复位）。 */
  private terminalLocked: boolean = false;

  getState(): string { return this.state; }

  /**
   * 注入保活档位（AppStore 依设置页同步；连接中途变更即时生效）。
   * 档位只影响"非终态断开"的自动重连节奏与持续上限；终态红线（1008/4000/4001）不覆盖。
   */
  setKeepaliveMode(mode: string): void {
    this.keepaliveMode = normalizeKeepaliveMode(mode);
  }

  getKeepaliveMode(): string { return this.keepaliveMode; }

  isConnected(): boolean {
    return this.state === 'open' || this.state === 'authenticated';
  }

  isAuthenticated(): boolean { return this.authenticated; }

  /** 设备通道：连接 /v1/ws/device，发出 device.hello；成功以 onAuthenticated（device.welcome）为准。 */
  async connect(url: string, token: string, deviceId: string, callbacks: RelayCallbacks): Promise<void> {
    this.role = 'device';
    this.url = url;
    this.token = token;
    this.deviceId = deviceId;
    this.pairingId = '';
    this.callbacks = callbacks;
    this.manualClose = false;
    this.terminalLocked = false;
    this.reconnectAttempt = 0;
    this.authenticated = false;
    this.lastRelayErrorCode = '';
    // 新 connect 周期 = 新的档位上限起算点（前台回到 App 重置计时，方案 §2.3-2）。
    this.firstDisconnectAtMs = 0;
    this.clearReconnectTimer();
    await this.openSocket();
  }

  /**
   * 配对通道（/v1/ws/pair）：首帧发 `{"v":1,"t":"pair.hello","pairingId"}`（中继消费），
   * 随后由调用方发送 PairingDevice 的 pair device_hello。配对通道不自动重连（失败由用户重试）。
   */
  async connectPairing(url: string, pairingId: string, callbacks: RelayCallbacks): Promise<void> {
    this.role = 'pair';
    this.url = url;
    this.token = '';
    this.deviceId = '';
    this.pairingId = pairingId;
    this.callbacks = callbacks;
    this.manualClose = false;
    this.terminalLocked = false;
    this.reconnectAttempt = 0;
    this.authenticated = false;
    this.lastRelayErrorCode = '';
    this.firstDisconnectAtMs = 0;
    this.clearReconnectTimer();
    await this.openSocket();
  }

  private openSocket(): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void) => {
      // wss:// 始终允许；ws://127.0.0.1[:port] 仅在调试构建（BuildProfile.DEBUG === true）开启，
      // 供隔离验收栈 + hdc rport 使用；release 构建保持仅 wss://。
      if (!isRelayUrlAllowed(this.url)) {
        reject(new AppError('invalid_argument', 'relay url must be wss:// (debug build allows ws://127.0.0.1 only)') as Error);
        return;
      }
      if (this.ws !== undefined) {
        const old: webSocket.WebSocket = this.ws;
        this.ws = undefined;
        try { old.close(); } catch (e) { /* ignore */ }
      }
      const gen: number = ++this.generation;
      // 新连接：旧连接尚未发出的配对帧全部作废，避免阻塞新连接的 send 队列。
      this.pairSendQueue.reset();
      const ws: webSocket.WebSocket = webSocket.createWebSocket();
      this.ws = ws;
      let settled: boolean = false;
      let opened: boolean = false;

      ws.on('open', (err: BusinessError, data: Object) => {
        if (gen !== this.generation || this.ws !== ws) { return; }
        if (err) {
          if (!settled) { settled = true; reject(new AppError('peer_offline', 'ws open failed') as Error); }
          this.setState('error', 'ws open failed');
          this.scheduleReconnect();
          return;
        }
        opened = true;
        this.lastInboundAt = Date.now();
        this.setState('open', '');
        // 配对通道不启用 135s 僵死看门狗（SAS 等待可长达 offer TTL；失败由 relay error/close 驱动）
        if (shouldEnableLinkWatchdog(this.role)) { this.startWatchdog(); }
        let helloOk: boolean = false;
        if (this.role === 'device') {
          helloOk = this.sendDeviceHello();
        } else {
          helloOk = this.sendPairHello();
        }
        if (!helloOk) {
          this.setState('error', 'hello send failed');
        }
        if (!settled) { settled = true; resolve(); }
      });

      ws.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
        if (gen !== this.generation || this.ws !== ws) { return; }
        if (err) { return; }
        let text: string = '';
        if (typeof value === 'string') {
          text = value;
        } else {
          try {
            text = utf8Decode(new Uint8Array(value as ArrayBuffer));
          } catch (e) {
            this.diag('ws_message', 'decode_failed', 0);
            return;
          }
        }
        this.lastInboundAt = Date.now();
        this.handleIncoming(text);
      });

      ws.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
        if (gen !== this.generation) { return; }
        this.stopWatchdog();
        this.ws = undefined;
        this.authenticated = false;
        const code: number = value !== undefined && value !== null && typeof value.code === 'number' ? value.code : 0;
        this.diag('ws_close', 'code_' + code, 0);
        if (this.manualClose) {
          this.setState('disconnected', 'manual');
          return;
        }
        // 先告知关闭码/原因，再切状态：配对阶段可把 1001 idle timeout 映射为超时提示，
        // 避免 onState('disconnected') 先把 pairingState 置为笼统的 failed。
        const closeReason: string = value !== undefined && value !== null && typeof value.reason === 'string'
          ? value.reason : '';
        if (this.callbacks !== undefined && this.callbacks.onClose !== undefined) {
          this.callbacks.onClose(code, closeReason);
        }
        this.setState('disconnected', 'code ' + code + ' class '
          + classifyOfflineDetail('disconnected', 'code ' + code, this.lastRelayErrorCode));
        if (!opened && !settled) {
          settled = true;
          reject(new AppError('peer_offline', 'ws closed before open') as Error);
        }
        if (this.role !== 'device') {
          // 配对通道不自动重连（offer 一次性/TTL 有限，自动重连只会触发 1008/not_found）。
          return;
        }
        if (isTerminalRelayCloseCode(code) || isTerminalRelayErrorCode(this.lastRelayErrorCode)) {
          this.setState('offline', 'terminal ' + code
            + (this.lastRelayErrorCode.length > 0 ? ' ' + this.lastRelayErrorCode : ''));
          return;
        }
        this.scheduleReconnect();
      });

      ws.on('error', (err: BusinessError) => {
        if (gen !== this.generation || this.ws !== ws) { return; }
        this.diag('ws_error', 'error', 0);
        this.setState('error', 'ws error');
        if (!settled) { settled = true; reject(new AppError('peer_offline', 'ws error') as Error); }
        if (!opened) { this.scheduleReconnect(); }
      });

      // 仅设备通道启用客户端 WS 心跳；配对通道置 0 关闭（中继协议层 ping/pong 仍由系统栈自动应答）
      const options: webSocket.WebSocketRequestOptions = shouldEnableClientHeartbeat(this.role)
        ? { pingInterval: RELAY_HEARTBEAT_INTERVAL_SEC, pongTimeout: RELAY_PONG_TIMEOUT_SEC }
        : { pingInterval: 0, pongTimeout: 0 };
      ws.connect(this.url, options, (err: BusinessError, data: boolean) => {
        if (gen !== this.generation) { return; }
        if (err) {
          this.diag('ws_connect', 'failed', 0);
          if (!settled) { settled = true; reject(new AppError('peer_offline', 'ws connect failed') as Error); }
          if (!opened && !this.manualClose && this.role === 'device') { this.scheduleReconnect(); }
        }
      });
    });
  }

  private sendDeviceHello(): boolean {
    try {
      const hello: RelayDeviceHelloFrame = buildDeviceHelloFrame(this.deviceId, this.token);
      const wire: string = JSON.stringify(hello);
      this.diag('auth_send', 'device_hello', utf8ByteLength(wire));
      return this.sendRaw(wire);
    } catch (e) {
      this.diag('auth_send', errorCodeOf(e, 'invalid_argument'), 0);
      return false;
    }
  }

  private sendPairHello(): boolean {
    try {
      const hello: RelayPairHelloFrame = buildPairHelloFrame(this.pairingId);
      const wire: string = JSON.stringify(hello);
      this.diag('pair_send', 'pair_hello', utf8ByteLength(wire));
      return this.sendRaw(wire);
    } catch (e) {
      this.diag('pair_send', errorCodeOf(e, 'invalid_argument'), 0);
      return false;
    }
  }

  private handleIncoming(text: string): void {
    let probe: RelayFrameView | undefined;
    try {
      probe = JSON.parse(text) as RelayFrameView;
    } catch (e) {
      probe = undefined;
    }
    if (probe !== undefined && probe !== null && typeof probe === 'object') {
      const t: string = typeof probe.t === 'string' ? probe.t : '';
      if (t === 'device.welcome' && this.role === 'device') {
        if (!isDeviceWelcomeFor(probe, this.deviceId)) {
          this.diag('auth_recv', 'welcome_mismatch', 0);
          this.setState('error', 'device.welcome deviceId mismatch');
          this.failAndReconnect();
          return;
        }
        this.authenticated = true;
        this.lastRelayErrorCode = '';
        this.reconnectAttempt = 0;
        this.firstDisconnectAtMs = 0;
        this.diag('auth_recv', 'device_welcome', 0);
        this.setState('authenticated', 'device.welcome');
        if (this.callbacks !== undefined && this.callbacks.onAuthenticated !== undefined) {
          this.callbacks.onAuthenticated();
        }
        return;
      }
      if (t === 'error') {
        this.handleRelayError(probe as Object);
        return;
      }
    }
    if (this.callbacks !== undefined) { this.callbacks.onFrame(text); }
  }

  private handleRelayError(raw: Object): void {
    try {
      const f: RelayErrorFrame = validateRelayErrorFrame(raw);
      this.lastRelayErrorCode = f.code;
      this.diag('relay_error', f.code, 0);
      if (this.callbacks !== undefined && this.callbacks.onRelayError !== undefined) {
        this.callbacks.onRelayError(f.code, f.message, f.retryable,
          f.retryAfterMs !== undefined ? f.retryAfterMs : 0);
      }
    } catch (e) {
      this.diag('relay_error', 'invalid_frame', 0);
    }
  }

  /**
   * 配对通道串行发送：仅在上一帧 send 完成回调后才提交下一帧。
   * 解决 ArkTS WebSocket.send 异步完成无序导致的 pake_confirm/device_hello 竞态。
   */
  private enqueuePairFrame(text: string): Promise<boolean> {
    const ws: webSocket.WebSocket | undefined = this.ws;
    const gen: number = this.generation;
    if (ws === undefined) { return Promise.resolve(false); }
    return this.pairSendQueue.enqueue((done: (ok: boolean) => void): void => {
      if (ws !== this.ws || gen !== this.generation) {
        done(false);
        return;
      }
      try {
        ws.send(text, (err: BusinessError, ok: boolean) => {
          if (err || ok === false) {
            this.diag('send', 'failed', 0);
            done(false);
            return;
          }
          done(true);
        });
      } catch (e) {
        this.diag('send', 'failed', 0);
        done(false);
      }
    });
  }

  /**
   * 认证后设备帧：只接受 e2e/ctrl/hs（业务/配对帧由 SessionService 进一步校验）。
   * 配对通道（role=pair）统一进入串行队列，避免连续 send 并发乱序；设备通道保持原直发路径。
   */
  sendRaw(text: string): boolean {
    if (this.ws === undefined) { return false; }
    if (this.role === 'pair') {
      this.enqueuePairFrame(text);
      return true;
    }
    try {
      this.ws.send(text, (err: BusinessError) => {
        if (err) {
          this.diag('send', 'failed', 0);
        }
      });
      return true;
    } catch (e) {
      return false;
    }
  }

  /**
   * 可等待的串行发送：配对通道返回的 Promise 在本次底层 send 完成回调后才结束。
   * 关键顺序帧（pake_start / pake_confirm / device_hello）必须用本方法逐帧 await。
   */
  async sendRawOrdered(text: string): Promise<boolean> {
    if (this.ws === undefined) { return false; }
    if (this.role !== 'pair') { return this.sendRaw(text); }
    return await this.enqueuePairFrame(text);
  }

  private startWatchdog(): void {
    this.stopWatchdog();
    this.watchdogTimer = setInterval(() => {
      if (this.ws === undefined) { return; }
      if (isClientLinkStale(this.lastInboundAt, Date.now())) {
        this.diag('link', 'stale', 0);
        this.setState('reconnecting', 'stale link');
        this.failAndReconnect();
      }
    }, 5000);
  }

  private stopWatchdog(): void {
    if (this.watchdogTimer >= 0) {
      clearInterval(this.watchdogTimer);
      this.watchdogTimer = -1;
    }
  }

  private failAndReconnect(): void {
    this.authenticated = false;
    const old: webSocket.WebSocket | undefined = this.ws;
    this.ws = undefined;
    this.stopWatchdog();
    if (old !== undefined) {
      try { old.close(); } catch (e) { /* ignore */ }
    }
    if (this.role === 'device') { this.scheduleReconnect(); }
  }

  private clearReconnectTimer(): void {
    if (this.reconnectTimer >= 0) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private scheduleReconnect(): void {
    if (!shouldScheduleRelayReconnect(this.terminalLocked, this.manualClose, this.role, this.url.length > 0)) {
      return;
    }
    if (this.reconnectTimer >= 0) { return; }
    // 需求② 档位约束（方案 §2.3-2）：仅非终态断开走到这里（终态分支已提前 return）。
    // 非 off 档：「自首次断开起」累计时间超档即停止自动重连并置 offline_idle（灰点），
    // 前台回到 App 时由 connectDevice() 重置计时重连；off 档保持现状（零回归）。
    if (this.keepaliveMode !== KEEPALIVE_MODE_OFF) {
      if (this.firstDisconnectAtMs <= 0) { this.firstDisconnectAtMs = Date.now(); }
      if (!shouldAutoReconnectAfterClose(this.keepaliveMode, 'reconnecting',
        this.firstDisconnectAtMs, Date.now())) {
        this.setState('offline', 'offline_idle');
        return;
      }
    }
    let delay: number = nextBackoffDelay(this.reconnectAttempt, () => Math.random());
    // 非 off 档：前 5 次沿用指数退避，其后由档位探测间隔接管节奏（60s/5min，限流余量 ≥10×）。
    delay = keepaliveReconnectDelayMs(this.keepaliveMode, this.reconnectAttempt, delay);
    this.reconnectAttempt++;
    this.diag('reconnect', 'scheduled', 0);
    this.setState('reconnecting', 'attempt ' + this.reconnectAttempt + ' in ' + delay + 'ms');
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (this.manualClose) { return; }
      this.openSocket().catch(() => {
        // 失败路径由 open/connect/error/close 回调继续排下一次重连
      });
    }, delay);
  }

  /**
   * M-06：受控终态入口（直连终态同表：1008/4000/4001/forbidden 等）。
   * 立即取消待触发的自动重连并锁定后续重连；不强制关闭当前 socket（若随后断开，
   * scheduleReconnect 会因 terminalLocked 直接返回）。显式 connect() 才复位。
   */
  enterTerminal(detail: string = 'terminal'): void {
    this.terminalLocked = true;
    this.authenticated = false;
    this.clearReconnectTimer();
    this.stopWatchdog();
    this.diag('reconnect', 'terminal_locked', 0);
    this.setState('offline', detail);
  }

  private setState(state: string, detail: string): void {
    this.state = state;
    if (this.callbacks !== undefined) { this.callbacks.onState(state, detail); }
  }

  private diag(event: string, result: string, bytes: number): void {
    if (this.callbacks !== undefined && this.callbacks.onDiag !== undefined) {
      this.callbacks.onDiag(event, result, bytes);
    }
  }

  close(): void {
    this.manualClose = true;
    this.authenticated = false;
    this.stopWatchdog();
    this.clearReconnectTimer();
    const old: webSocket.WebSocket | undefined = this.ws;
    this.ws = undefined;
    this.generation++;
    if (old !== undefined) {
      try { old.close(); } catch (e) { /* ignore */ }
    }
    this.setState('disconnected', 'manual');
  }
}
