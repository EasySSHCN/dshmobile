/**
 * LanDirectClient：0.2.5 直连一期手机侧直连传输（前期裁定 WebSocket / 前期裁定 wss 自签 + 证书 pin）。
 *
 * 安全闭环（2026-12-25 LAN-PIN 修复）：
 *  - 系统 @ohos.net.webSocket 不提供对端证书/自定义 pin 校验入口，无法强制 lanCertFp pin；
 *    故直连改用 @ohos.net.socket 的 TLSSocket 自管 TLS 握手与 RFC 6455 WebSocket 握手/帧；
 *  - TLS 握手完成后、发送任何 HTTP/WebSocket 字节（尤其 device.hello 里的 token）之前，
 *    取对端 leaf 证书 DER，计算 SHA-256 并与来自 lan_offer 的 lanCertFp 严格比对；
 *    缺失/非法/取证书失败/不匹配一律 fail-closed（关闭连接，不上抛为可用通道 → 回 relay）；
 *  - skipRemoteValidation=true 的 SDK 语义是跳过系统 TLS 服务端证书验证（含链/名称；bridge 为自签证书，
 *    系统 CA 必然拒绝）；本实现不把系统验证当作信任依据——唯一信任锚是应用层在发送任何 HTTP/WebSocket
 *    字节前完成的精确 leaf DER SHA-256 pin 比对，不用系统默认信任兜底、不降级 ws://；
 *  - 不打印证书/指纹/token；诊断只记事件与结果码。
 *
 * 与 RelayClient 同构（帧解析零改动）：首帧 `{v:1,t:"device.hello",deviceId,token}`，
 * 成功回 device.welcome；应用帧只接受 e2e/ctrl/hs。无自动重连：失败/关闭上抛给
 * LanTransportManager（3 次探测失败回退 RELAY；终态同 RelayLogic 终态表）。
 */
import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { AppError, errorCodeOf } from '../common/Errors';
import { isLanDirectUrl } from '../common/RelayUrlPolicy';
import { RelayErrorFrame, base64Encode, utf8Decode, utf8Encode, validateRelayErrorFrame } from '../model/Protocol';
import {
  isSessionInvalidationCode,
  isValidLanCertFp,
  lanCertFingerprintFromDer,
  verifyHostFingerprint
} from '../model/LanTransportLogic';
import {
  LanUrlParts,
  WS_MAX_FRAME_BYTES,
  WsCloseInfo,
  WsDecodedFrame,
  buildWebSocketUpgradeRequest,
  certificateDerFromRaw,
  closeFramePayload,
  concatUint8,
  decodeWebSocketFrame,
  encodeWebSocketFrame,
  evaluateWebSocketUpgradeResponse,
  findHttpHeaderEnd,
  parseCloseFramePayload,
  parseLanDirectUrlParts,
  resolveLanBindAddress,
  websocketAcceptFor
} from '../model/LanWebSocketLogic';
import { RelayFrameView } from './RelayLogic';
import {
  RelayDeviceHelloFrame,
  buildDeviceHelloFrame,
  isDeviceWelcomeFor,
  isTerminalRelayCloseCode,
  isTerminalRelayErrorCode
} from './RelayLogic';
import { LanDirectTransport } from './LanTransportManager';

/** 直连通道回调（与 RelayCallbacks 同构；onFrame 仅 hs/e2e/ctrl 业务帧）。 */
export interface LanDirectCallbacks {
  onFrame: (text: string) => void;
  onState: (state: string, detail: string) => void;
  onAuthenticated?: () => void;
  onClose?: (code: number, reason: string, manual: boolean) => void;
  onDiag?: (event: string, result: string, bytes: number) => void;
  /** I-01：已认证直连通道收到显式会话失效三码（gateway_restarted/session_absent/rekey_required）。 */
  onTransportError?: (code: string, message: string, retryable: boolean, retryAfterMs: number) => void;
}

/** 自管 TLS + WebSocket 连接超时（TLS 握手 + pin 校验 + WS 升级）；业务握手超时由上层控制。 */
const LAN_DIRECT_CONNECT_TIMEOUT_MS: number = 12000;
const LAN_HTTP_HEADER_MAX_BYTES: number = 16384;

export class LanDirectClient implements LanDirectTransport {
  private tls?: socket.TLSSocket;
  private url: string = '';
  private token: string = '';
  private deviceId: string = '';
  private pinnedCertFp: string = '';
  /** manager 选出的同网段本地地址（host 候选）；空则用通配地址 bind（srflx/旧路径）。 */
  private bindLocalAddr: string = '';
  private callbacks?: LanDirectCallbacks;
  private manualClose: boolean = false;
  private state: string = 'disconnected';
  private authenticated: boolean = false;
  private generation: number = 0;
  /** WebSocket 升级完成（TLS pin 已过）后才为 true；sendRaw 在此之前一律拒绝。 */
  private wsOpen: boolean = false;
  private rx: Uint8Array = new Uint8Array(0);
  private expectedAccept: string = '';
  private connectSettled: boolean = true;
  private connectResolve?: () => void;
  private connectReject?: (e: Error) => void;
  private connectTimer: number = -1;
  private closedNotified: boolean = false;
  private fragOpcode: number = -1;
  private fragData: Uint8Array = new Uint8Array(0);
  private closeFrameCode: number = 0;
  private closeFrameReason: string = '';

  getState(): string { return this.state; }
  isConnected(): boolean { return this.state === 'open' || this.state === 'authenticated'; }
  isAuthenticated(): boolean { return this.authenticated; }

  /**
   * 连接 bridge lan-listener（wss://<IP>:<port>）。token/deviceId 与 relay 通道同源。
   * pinnedCertFp = lan_offer 携带并已通过 TOFU/一致性门控的 leaf 证书 SHA-256 hex；
   * 缺失/非法在此处直接拒绝（不发起 TLS 连接、不发送 token）。
   */
  async connectDirect(url: string, token: string, deviceId: string, callbacks: LanDirectCallbacks,
    pinnedCertFp?: string, bindLocalAddr?: string): Promise<void> {
    this.url = url;
    this.token = token;
    this.deviceId = deviceId;
    this.callbacks = callbacks;
    this.pinnedCertFp = pinnedCertFp !== undefined && pinnedCertFp !== null ? pinnedCertFp : '';
    this.bindLocalAddr = bindLocalAddr !== undefined && bindLocalAddr !== null ? bindLocalAddr : '';
    this.manualClose = false;
    this.authenticated = false;
    this.wsOpen = false;
    await this.openSocket();
  }

  private randomBytes(n: number): Uint8Array {
    return cryptoFramework.createRandom().generateRandomSync(n).data;
  }

  /** 错误摘要（仅错误码+短消息，供持久诊断/脱敏日志；不含证书/token/正文）。 */
  private errorBrief(e: Error): string {
    const be: BusinessError = e as BusinessError;
    const code: string = be !== undefined && be !== null && typeof be.code === 'number'
      ? String(be.code) : errorCodeOf(e, 'error');
    const msg: string = e !== undefined && e !== null && typeof e.message === 'string' ? e.message : '';
    const shortMsg: string = msg.length > 64 ? msg.substring(0, 64) : msg;
    return code + (shortMsg.length > 0 ? ':' + shortMsg : '');
  }

  private openSocket(): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void) => {
      // 前期裁定：只接受 wss://<IP 字面量>（自签证书 + pin 体系），禁 ws:// 明文。
      if (!isLanDirectUrl(this.url)) {
        reject(new AppError('invalid_argument', 'lan direct url must be wss://<ip literal>[:port]') as Error);
        return;
      }
      // PIN 门：无合法 pin 不建立连接（旧 bridge 未发布 lanCertFp → fail-closed 回 relay）。
      if (!isValidLanCertFp(this.pinnedCertFp)) {
        this.diag('tls_pin', 'pin_missing', 0);
        this.setState('error', 'cert pin missing');
        reject(new AppError('cert_pin_invalid', 'lan cert pin required') as Error);
        return;
      }
      const parts: LanUrlParts | undefined = parseLanDirectUrlParts(this.url);
      if (parts === undefined) {
        reject(new AppError('invalid_argument', 'lan direct url malformed') as Error);
        return;
      }
      this.releaseSocket();
      const gen: number = ++this.generation;
      this.connectSettled = false;
      this.connectResolve = resolve;
      this.connectReject = reject;
      this.wsOpen = false;
      this.rx = new Uint8Array(0);
      this.expectedAccept = '';
      this.closedNotified = false;
      this.fragOpcode = -1;
      this.fragData = new Uint8Array(0);
      this.closeFrameCode = 0;
      this.closeFrameReason = '';
      this.connectTimer = setTimeout(() => {
        if (gen !== this.generation) { return; }
        this.diag('ws_connect', 'timeout', 0);
        this.failConnectAndAbort(new AppError('timeout', 'lan tls/ws connect timeout') as Error, 'connect timeout');
      }, LAN_DIRECT_CONNECT_TIMEOUT_MS);

      const tls: socket.TLSSocket = socket.constructTLSSocketInstance();
      this.tls = tls;

      this.startTls(tls, parts, gen).catch((e: Error) => {
        if (gen !== this.generation) { return; }
        const brief: string = this.errorBrief(e);
        this.diag('ws_connect', 'failed_' + brief, 0);
        this.failConnectAndAbort(e, 'tls connect failed ' + brief);
      });
    });
  }

  /**
   * TLS 握手 → 取 leaf 证书 → pin 严格比对 → 仅在校验通过后发送 HTTP Upgrade。
   * 任何一步失败都在发送任何应用字节前终止（fail-closed）。
   */
  private async startTls(tls: socket.TLSSocket, parts: LanUrlParts, gen: number): Promise<void> {
    const address: socket.NetAddress = {
      address: parts.host,
      port: parts.port,
      family: parts.host.indexOf(':') >= 0 ? 2 : 1
    };
    // 2026-12-25 二级修复：SDK 文档明确 TLSSocket.connect 在 bind 成功后建立 TLS 会话（仅 TCPSocket 升级可省略）。
    // host 候选绑定 manager 选出的同网段本地地址（如 wlan .218）；无本地匹配用通配地址（srflx）让系统按路由选源。
    // 不降级 pin/同网段校验；bind 失败 fail-closed（不发任何应用字节）。
    const bindAddr: string = resolveLanBindAddress(this.bindLocalAddr, parts.host);
    try {
      await tls.bind({ address: bindAddr, port: 0, family: bindAddr.indexOf(':') >= 0 ? 2 : 1 });
    } catch (e) {
      this.diag('tls_bind', 'failed', 0);
      throw new AppError('peer_offline', 'lan local bind failed ' + this.errorBrief(e as Error)) as Error;
    }
    if (gen !== this.generation || this.tls !== tls) { return; }
    const options: socket.TLSConnectOptions = {
      address: address,
      // 自签证书：跳过系统 TLS 服务端证书验证（链/名称），改由下方精确 leaf DER SHA-256 pin 作为唯一信任锚。
      // 注意：系统 hostname 校验同样被跳过；信任不依赖 CN/SAN，而依赖证书 DER 指纹严格相等（pin 失败不发任何应用字节）。
      skipRemoteValidation: true,
      secureOptions: {
        protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13]
      }
    };
    await tls.connect(options);
    if (gen !== this.generation || this.tls !== tls) { return; }
    // 2026-12-25 修复：message/close/error 监听改在 connect 成功之后注册（部分 API12 实现在 bind/connect 后
    // 才初始化事件通道；此前提前注册导致 101 响应永不回调 → probe 2s 超时、bridge 见 ws_upgraded 但无 hello）。
    tls.on('message', (info: socket.SocketMessageInfo) => {
      if (gen !== this.generation || this.tls !== tls) { return; }
      this.onTlsData(new Uint8Array(info.message));
    });
    tls.on('close', () => {
      if (gen !== this.generation || this.tls !== tls) { return; }
      this.onTransportClosed(this.closeFrameCode !== 0 ? this.closeFrameCode : 1006, this.closeFrameReason);
    });
    tls.on('error', (err: BusinessError) => {
      if (gen !== this.generation || this.tls !== tls) { return; }
      this.diag('tls_error', 'error', 0);
      this.onTransportClosed(1006, 'tls error');
    });

    let cert: socket.X509CertRawData;
    try {
      cert = await tls.getRemoteCertificate();
    } catch (e) {
      this.diag('tls_pin', 'cert_unavailable', 0);
      throw new AppError('cert_pin_unavailable', 'lan server certificate unavailable') as Error;
    }
    if (gen !== this.generation || this.tls !== tls) { return; }
    const der: Uint8Array = certificateDerFromRaw(cert.data, cert.encodingFormat);
    const actualFp: string = lanCertFingerprintFromDer(der);
    // 严格比对：pin 缺失/证书空/指纹不等一律拒绝；不匹配时不发送 HTTP Upgrade（token 永不出 TLS → 更不会发给错误端）。
    if (!verifyHostFingerprint(this.pinnedCertFp, actualFp)) {
      this.diag('tls_pin', 'mismatch', 0);
      throw new AppError('cert_pin_mismatch', 'lan certificate pin mismatch') as Error;
    }
    this.diag('tls_pin', 'pin_ok', 0);

    // pin 已过 → 进行 WebSocket 升级（HTTP/1.1 101）。
    let keyBytes: Uint8Array;
    try {
      keyBytes = this.randomBytes(16);
    } catch (e) {
      throw new AppError('internal', 'ws key random failed') as Error;
    }
    const wsKey: string = base64Encode(keyBytes);
    this.expectedAccept = websocketAcceptFor(wsKey);
    const request: string = buildWebSocketUpgradeRequest(parts.host, parts.port, parts.path, wsKey);
    await tls.send(request);
  }

  /** TLS 上收到加密层解密后的字节：先完成 HTTP 101 升级响应解析，之后按 RFC6455 帧分发。 */
  private onTlsData(data: Uint8Array): void {
    if (!this.wsOpen) {
      this.rx = concatUint8(this.rx, data);
      const end: number = findHttpHeaderEnd(this.rx);
      if (end < 0) {
        if (this.rx.length > LAN_HTTP_HEADER_MAX_BYTES) {
          this.diag('ws_upgrade', 'header_too_large', 0);
          this.failConnectAndAbort(new AppError('peer_offline', 'ws upgrade header too large') as Error,
            'ws upgrade header too large');
        }
        return;
      }
      let head: string = '';
      try {
        head = utf8Decode(this.rx.slice(0, end));
        this.diag('ws_101', 'header_parsed', 0);
      } catch (e) {
        this.failConnectAndAbort(new AppError('peer_offline', 'ws upgrade response decode failed') as Error,
          'ws upgrade decode failed');
        return;
      }
      const rest: Uint8Array = this.rx.slice(end + 4);
      const check = evaluateWebSocketUpgradeResponse(head, this.expectedAccept);
      if (!check.ok) {
        this.diag('ws_upgrade', check.reason, 0);
        this.failConnectAndAbort(new AppError('peer_offline', 'ws upgrade rejected: ' + check.reason) as Error,
          'ws upgrade rejected');
        return;
      }
      this.wsOpen = true;
      this.rx = rest;
      this.onWebSocketOpen();
    } else {
      this.rx = concatUint8(this.rx, data);
    }
    if (!this.wsOpen) { return; }
    if (this.rx.length > WS_MAX_FRAME_BYTES + 64) {
      this.diag('ws_frame', 'buffer_too_large', 0);
      this.protocolError('ws buffer too large');
      return;
    }
    this.drainFrames();
  }

  private onWebSocketOpen(): void {
    this.diag('ws_open', 'ok', 0);
    this.setState('open', '');
    let helloOk: boolean = false;
    try {
      const hello: RelayDeviceHelloFrame = buildDeviceHelloFrame(this.deviceId, this.token);
      helloOk = this.sendRaw(JSON.stringify(hello));
    } catch (e) {
      helloOk = false;
    }
    this.diag('auth_send', helloOk ? 'device_hello' : 'device_hello_failed', 0);
    this.diag('ws_hello', helloOk ? 'sent' : 'failed', 0);
    if (!helloOk) { this.setState('error', 'hello send failed'); }
    this.succeedConnect();
  }

  private drainFrames(): void {
    while (this.wsOpen) {
      const outcome = decodeWebSocketFrame(this.rx, 0);
      if (!outcome.valid) {
        this.diag('ws_frame', outcome.reason, 0);
        this.protocolError(outcome.reason);
        return;
      }
      if (!outcome.complete || outcome.frame === undefined) { return; }
      const frame: WsDecodedFrame = outcome.frame;
      this.rx = this.rx.slice(frame.consumed);
      this.handleWsFrame(frame);
    }
  }

  private handleWsFrame(frame: WsDecodedFrame): void {
    if (frame.opcode === 0x0) {
      if (this.fragOpcode < 0) { this.protocolError('unexpected_continuation'); return; }
      this.fragData = concatUint8(this.fragData, frame.payload);
      if (this.fragData.length > WS_MAX_FRAME_BYTES) { this.protocolError('message_too_large'); return; }
      if (frame.fin) {
        const opcode: number = this.fragOpcode;
        const payload: Uint8Array = this.fragData;
        this.fragOpcode = -1;
        this.fragData = new Uint8Array(0);
        this.deliverMessage(opcode, payload);
      }
      return;
    }
    if (frame.opcode === 0x1 || frame.opcode === 0x2) {
      if (this.fragOpcode >= 0) { this.protocolError('fragment_interleaved'); return; }
      if (frame.fin) {
        this.deliverMessage(frame.opcode, frame.payload);
      } else {
        this.fragOpcode = frame.opcode;
        this.fragData = frame.payload.slice(0);
      }
      return;
    }
    if (frame.opcode === 0x9) {
      this.sendFrame(0xA, frame.payload);
      return;
    }
    if (frame.opcode === 0xA) { return; }
    if (frame.opcode === 0x8) {
      const info: WsCloseInfo = parseCloseFramePayload(frame.payload);
      this.closeFrameCode = info.code;
      this.closeFrameReason = info.reason;
      this.diag('ws_close', 'peer_code_' + info.code, 0);
      this.sendFrame(0x8, closeFramePayload(info.code === 1005 ? 1000 : info.code));
      this.onTransportClosed(info.code, info.reason);
      return;
    }
    this.protocolError('opcode_unsupported');
  }

  private deliverMessage(opcode: number, payload: Uint8Array): void {
    let text: string = '';
    try {
      text = utf8Decode(payload);
    } catch (e) {
      this.diag('ws_message', 'decode_failed', 0);
      return;
    }
    if (opcode === 0x1 || opcode === 0x2) { this.handleIncoming(text); }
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
      if (t === 'device.welcome') {
        if (!isDeviceWelcomeFor(probe, this.deviceId)) {
          this.diag('auth_recv', 'welcome_mismatch', 0);
          this.setState('error', 'device.welcome deviceId mismatch');
          return;
        }
        this.authenticated = true;
        this.diag('auth_recv', 'device_welcome', 0);
        this.setState('authenticated', 'device.welcome');
        if (this.callbacks !== undefined && this.callbacks.onAuthenticated !== undefined) {
          this.callbacks.onAuthenticated();
        }
        return;
      }
      if (t === 'error') {
        try {
          const f: RelayErrorFrame = validateRelayErrorFrame(probe as Object);
          this.diag('relay_error', f.code, 0);
          // 终态错误码在直连通道上同样停止一切重连；M-03：已连接阶段必须以一次性 onClose 通知 manager
          // （否则 manager 不知道终态，终态锁/停 relay 重连不生效）。
          if (isTerminalRelayErrorCode(f.code)) {
            this.setState('offline', 'terminal ' + f.code);
            this.notifyTerminalError(f.code);
          } else if (isSessionInvalidationCode(f.code) && this.authenticated === true) {
            // I-01：三显式码仅对已认证直连连接转交会话重置/重握手（不关连接、不改 pin/同网段/认证；
            // 未认证连接不触发、不泄露状态，仍受既有认证拒绝/1008 约束）。
            this.diag('session_error', f.code, 0);
            if (this.callbacks !== undefined && this.callbacks.onTransportError !== undefined) {
              this.callbacks.onTransportError(f.code, f.message, f.retryable,
                f.retryAfterMs !== undefined ? f.retryAfterMs : 0);
            }
          }
        } catch (e) {
          this.diag('relay_error', 'invalid_frame', 0);
        }
        return;
      }
    }
    if (this.callbacks !== undefined) { this.callbacks.onFrame(text); }
  }

  /** 发送客户端帧（必须带 mask）；仅 WebSocket 升级完成（pin 已过）后允许。 */
  private sendFrame(opcode: number, payload: Uint8Array): boolean {
    const tls: socket.TLSSocket | undefined = this.tls;
    if (tls === undefined || !this.wsOpen) { return false; }
    try {
      const maskKey: Uint8Array = this.randomBytes(4);
      const frame: Uint8Array = encodeWebSocketFrame(opcode, payload, maskKey, true);
      const buffer: ArrayBuffer = frame.buffer as ArrayBuffer;
      tls.send(buffer, (err: BusinessError) => {
        if (err) { this.diag('send', 'failed', 0); }
      });
      return true;
    } catch (e) {
      return false;
    }
  }

  sendRaw(text: string): boolean {
    if (this.tls === undefined || !this.wsOpen) { return false; }
    try {
      return this.sendFrame(0x1, utf8Encode(text));
    } catch (e) {
      return false;
    }
  }

  /**
   * 协议/升级错误：fail-closed 关闭。
   *  - 连接阶段（未 open）：拒绝 connect promise，不回调 onClose（上层按连接失败/探测失败处理）；
   *  - 已连接阶段（M-03）：以一次性 onClose(1002) 通知 manager（计失败/回退/终态锁），不再静默失效。
   */
  private protocolError(reason: string): void {
    if (this.connectSettled) {
      this.closeFrameCode = 1002;
      this.closeFrameReason = reason;
      this.onTransportClosed(1002, reason);
      return;
    }
    this.failConnectAndAbort(new AppError('peer_offline', 'ws protocol: ' + reason) as Error, 'ws protocol error');
  }

  /**
   * 已连接阶段收到终态 error 帧（unauthenticated/forbidden/conflict）：保留 offline 状态，
   * 一次性通知 manager（code=1008 + errorCode），并关闭 TLS 通道（M-03）。
   */
  private notifyTerminalError(errorCode: string): void {
    if (this.closedNotified) { return; }
    this.closedNotified = true;
    if (this.connectTimer !== -1) {
      clearTimeout(this.connectTimer);
      this.connectTimer = -1;
    }
    this.wsOpen = false;
    this.authenticated = false;
    this.diag('ws_close', 'terminal_' + errorCode, 0);
    if (this.callbacks !== undefined && this.callbacks.onClose !== undefined) {
      this.callbacks.onClose(1008, errorCode, false);
    }
    const old: socket.TLSSocket | undefined = this.tls;
    this.tls = undefined;
    if (old !== undefined) {
      try { old.close().catch((err: BusinessError) => { /* ignore */ }); } catch (e) { /* ignore */ }
    }
  }

  /** 取消当前连接并拒绝在途 connect/UPGRADE；不触发 onClose（供连接阶段失败使用）。 */
  private failConnectAndAbort(e: Error, detail: string): void {
    if (this.connectTimer !== -1) {
      clearTimeout(this.connectTimer);
      this.connectTimer = -1;
    }
    this.failConnect(e);
    this.closedNotified = true;
    this.wsOpen = false;
    this.authenticated = false;
    this.setState('error', detail);
    const old: socket.TLSSocket | undefined = this.tls;
    this.tls = undefined;
    this.generation++;
    if (old !== undefined) {
      try { old.close().catch((err: BusinessError) => { /* ignore */ }); } catch (e2) { /* ignore */ }
    }
  }

  private onTransportClosed(code: number, reason: string): void {
    if (this.connectTimer !== -1) {
      clearTimeout(this.connectTimer);
      this.connectTimer = -1;
    }
    this.wsOpen = false;
    this.authenticated = false;
    this.failConnect(new AppError('peer_offline', 'lan tls closed') as Error);
    if (!this.closedNotified && !this.manualClose) {
      this.closedNotified = true;
      this.diag('ws_close', 'code_' + code, 0);
      if (this.callbacks !== undefined && this.callbacks.onClose !== undefined) {
        this.callbacks.onClose(code, reason, false);
      }
    }
    this.setState('disconnected', 'code ' + code);
    const old: socket.TLSSocket | undefined = this.tls;
    this.tls = undefined;
    if (old !== undefined) {
      try { old.close().catch((err: BusinessError) => { /* ignore */ }); } catch (e) { /* ignore */ }
    }
  }

  private failConnect(e: Error): void {
    if (this.connectTimer !== -1) {
      clearTimeout(this.connectTimer);
      this.connectTimer = -1;
    }
    if (this.connectSettled) { return; }
    this.connectSettled = true;
    const reject: ((e: Error) => void) | undefined = this.connectReject;
    this.connectResolve = undefined;
    this.connectReject = undefined;
    if (reject !== undefined) { reject(e); }
  }

  private succeedConnect(): void {
    if (this.connectTimer !== -1) {
      clearTimeout(this.connectTimer);
      this.connectTimer = -1;
    }
    if (this.connectSettled) { return; }
    this.connectSettled = true;
    const resolve: (() => void) | undefined = this.connectResolve;
    this.connectResolve = undefined;
    this.connectReject = undefined;
    if (resolve !== undefined) { resolve(); }
  }

  private releaseSocket(): void {
    const old: socket.TLSSocket | undefined = this.tls;
    this.tls = undefined;
    this.wsOpen = false;
    if (old !== undefined) {
      try { old.close().catch((err: BusinessError) => { /* ignore */ }); } catch (e) { /* ignore */ }
    }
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
    this.wsOpen = false;
    this.generation++;
    if (this.connectTimer !== -1) {
      clearTimeout(this.connectTimer);
      this.connectTimer = -1;
    }
    this.failConnect(new AppError('peer_offline', 'lan direct closed') as Error);
    this.closedNotified = true;
    const old: socket.TLSSocket | undefined = this.tls;
    this.tls = undefined;
    if (old !== undefined) {
      try { old.close().catch((err: BusinessError) => { /* ignore */ }); } catch (e) { /* ignore */ }
    }
    this.setState('disconnected', 'manual');
  }
}

// 直连通道终态关闭码映射（与 relay 终态表同表——红线延续；单测锁定相等）：
// isTerminalRelayCloseCode(1008/4000/4001) ≡ LanTransportLogic.isTerminalDirectCloseCode。
export function isTerminalLanDirectClose(code: number): boolean {
  return isTerminalRelayCloseCode(code);
}
