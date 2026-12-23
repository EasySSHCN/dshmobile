/**
 * LanDirectClient：0.2.5 直连一期手机侧直连传输（设计项 WebSocket / 设计项 wss 自签 + hostFp pin）。
 *
 * 与 RelayClient 同构（帧解析零改动）：连接 bridge lan-listener，首帧 `{v:1,t:"device.hello",
 * deviceId,token}`（与 relay 完全同帧，RelayLogic.buildDeviceHelloFrame 复用），成功回
 * device.welcome；应用帧只接受 e2e/ctrl/hs（relay device 通道语义的子集，方案 §5.3）。
 * 差异：
 *  - URL 走 isLanDirectUrl 校验（wss://<IP 字面量>，设计项 安全严格不降级，token 永不出 TLS）；
 *  - 无自动重连：失败/关闭全部上抛给 LanTransportManager（3 次探测失败回退 RELAY；
 *    终态 1008/4000/4001 停一切重连——红线延续，终态码映射同 RelayLogic 终态表）；
 *  - hostFp pin：证书指纹比对逻辑在 model/LanTransportLogic.verifyHostFingerprint；
 *    ArkTS webSocket 当前无法在握手层注入自定义证书校验回调，指纹 pin 的强制执行点为
 *    TODO(LAN-PIN)：随 bridge 阶段（wss 自签证书下发指纹）+ 鸿蒙 API 层方案二并落地；
 *    在此之前直连增益仅在"系统 TLS 可验证"或"bridge 证书链可校验"时生效，不降级到明文 ws://。
 */
import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppError } from '../common/Errors';
import { isLanDirectUrl } from '../common/RelayUrlPolicy';
import { RelayErrorFrame, utf8Decode, validateRelayErrorFrame } from '../model/Protocol';
import { RelayFrameView } from './RelayLogic';
import {
  RELAY_HEARTBEAT_INTERVAL_SEC,
  RELAY_PONG_TIMEOUT_SEC,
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
}

export class LanDirectClient implements LanDirectTransport {
  private ws?: webSocket.WebSocket;
  private url: string = '';
  private token: string = '';
  private deviceId: string = '';
  private callbacks?: LanDirectCallbacks;
  private manualClose: boolean = false;
  private state: string = 'disconnected';
  private authenticated: boolean = false;
  private generation: number = 0;

  getState(): string { return this.state; }
  isConnected(): boolean { return this.state === 'open' || this.state === 'authenticated'; }
  isAuthenticated(): boolean { return this.authenticated; }

  /**
   * 连接 bridge lan-listener（wss://<IP>:<port>）。token/deviceId 与 relay 通道同源
   * （PairedDeviceRecord/Asset Store；传输无关，方案 §2.6）。不自动重连。
   */
  async connectDirect(url: string, token: string, deviceId: string, callbacks: LanDirectCallbacks): Promise<void> {
    this.url = url;
    this.token = token;
    this.deviceId = deviceId;
    this.callbacks = callbacks;
    this.manualClose = false;
    this.authenticated = false;
    await this.openSocket();
  }

  private openSocket(): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void) => {
      // 设计项：只接受 wss://<IP 字面量>（自签证书 + hostFp pin 体系），禁 ws:// 明文。
      if (!isLanDirectUrl(this.url)) {
        reject(new AppError('invalid_argument', 'lan direct url must be wss://<ip literal>[:port]') as Error);
        return;
      }
      if (this.ws !== undefined) {
        const old: webSocket.WebSocket = this.ws;
        this.ws = undefined;
        try { old.close(); } catch (e) { /* ignore */ }
      }
      const gen: number = ++this.generation;
      const ws: webSocket.WebSocket = webSocket.createWebSocket();
      this.ws = ws;
      let settled: boolean = false;
      let opened: boolean = false;

      ws.on('open', (err: BusinessError, data: Object) => {
        if (gen !== this.generation || this.ws !== ws) { return; }
        if (err) {
          if (!settled) { settled = true; reject(new AppError('peer_offline', 'ws open failed') as Error); }
          this.setState('error', 'ws open failed');
          return;
        }
        opened = true;
        this.setState('open', '');
        let helloOk: boolean = false;
        try {
          const hello: RelayDeviceHelloFrame = buildDeviceHelloFrame(this.deviceId, this.token);
          helloOk = this.sendRaw(JSON.stringify(hello));
        } catch (e) {
          helloOk = false;
        }
        this.diag('auth_send', helloOk ? 'device_hello' : 'device_hello_failed', 0);
        if (!helloOk) { this.setState('error', 'hello send failed'); }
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
        this.handleIncoming(text);
      });

      ws.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
        if (gen !== this.generation) { return; }
        this.ws = undefined;
        this.authenticated = false;
        const code: number = value !== undefined && value !== null && typeof value.code === 'number' ? value.code : 0;
        this.diag('ws_close', 'code_' + code, 0);
        if (!opened && !settled) {
          settled = true;
          reject(new AppError('peer_offline', 'ws closed before open') as Error);
        }
        this.setState('disconnected', 'code ' + code);
        if (this.callbacks !== undefined && this.callbacks.onClose !== undefined) {
          this.callbacks.onClose(code, '', this.manualClose);
        }
      });

      ws.on('error', (err: BusinessError) => {
        if (gen !== this.generation || this.ws !== ws) { return; }
        this.diag('ws_error', 'error', 0);
        this.setState('error', 'ws error');
        if (!settled) { settled = true; reject(new AppError('peer_offline', 'ws error') as Error); }
      });

      // 与 relay 设备通道一致：WS 协议层心跳（25s ping / 10s pong 超时）。
      const options: webSocket.WebSocketRequestOptions = { pingInterval: RELAY_HEARTBEAT_INTERVAL_SEC, pongTimeout: RELAY_PONG_TIMEOUT_SEC };
      ws.connect(this.url, options, (err: BusinessError, data: boolean) => {
        if (gen !== this.generation) { return; }
        if (err) {
          this.diag('ws_connect', 'failed', 0);
          if (!settled) { settled = true; reject(new AppError('peer_offline', 'ws connect failed') as Error); }
        }
      });
    });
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
          // 终态错误码在直连通道上同样停止一切重连（回调方按同表处理）。
          if (isTerminalRelayErrorCode(f.code)) { this.setState('offline', 'terminal ' + f.code); }
        } catch (e) {
          this.diag('relay_error', 'invalid_frame', 0);
        }
        return;
      }
    }
    if (this.callbacks !== undefined) { this.callbacks.onFrame(text); }
  }

  sendRaw(text: string): boolean {
    if (this.ws === undefined) { return false; }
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
    const old: webSocket.WebSocket | undefined = this.ws;
    this.ws = undefined;
    this.generation++;
    if (old !== undefined) {
      try { old.close(); } catch (e) { /* ignore */ }
    }
    this.setState('disconnected', 'manual');
  }
}

// 直连通道终态关闭码映射（与 relay 终态表同表——红线延续；单测锁定相等）：
// isTerminalRelayCloseCode(1008/4000/4001) ≡ LanTransportLogic.isTerminalDirectCloseCode。
export function isTerminalLanDirectClose(code: number): boolean {
  return isTerminalRelayCloseCode(code);
}
