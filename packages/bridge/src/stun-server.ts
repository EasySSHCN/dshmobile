/**
 * stun-server.ts：RFC 5389 最小 STUN 服务端（UDP，dgram，零外部依赖）。
 *
 * 语义（与手机侧 StunClientLogic / bridge stun-client 对跑锁定）：
 *  - 只处理 Binding Request（0x0001 + magic cookie 校验）；
 *  - 成功响应 = XOR-MAPPED-ADDRESS（主）+ MAPPED-ADDRESS（兜底），源地址取自 UDP socket
 *    对端（即 NAT 映射面）；
 *  - 非法请求（短包/类型错/cookie 错/长度溢出）→ Binding Error 0x0111 code 400（事务 ID
 *    可解析时原样回带，否则静默丢弃）；
 *  - 零状态、无日志外泄地址（诊断日志只记事件不记 peer 地址全文）。
 */
import dgram from 'node:dgram';
import {
  buildStunBindingErrorResponse,
  buildStunBindingResponse,
  parseStunBindingRequest,
} from './stun-message.js';

export interface StunServerOptions {
  /** 绑定端口（0 = 系统分配）。 */
  readonly bindPort?: number;
  /** 绑定地址（默认 0.0.0.0；IPv6 需显式 '::' 与 ipv6Only 配套）。 */
  readonly bindHost?: string;
  readonly log?: (entry: { readonly event: string; readonly result: string }) => void;
}

export class StunServer {
  private socket?: dgram.Socket;
  private portValue = 0;

  get port(): number {
    return this.portValue;
  }

  get running(): boolean {
    return this.socket !== undefined;
  }

  async start(options: StunServerOptions = {}): Promise<void> {
    if (this.socket !== undefined) return;
    const socket = dgram.createSocket({ type: 'udp4', recvBufferSize: 1 << 20 });
    socket.on('message', (msg, rinfo) => this.handleDatagram(socket, msg, rinfo, options.log));
    socket.on('error', (err) => {
      options.log?.({ event: 'stun_server', result: `error:${(err as NodeJS.ErrnoException).code ?? 'unknown'}` });
    });
    await new Promise<void>((resolve, reject) => {
      const onError = (err: Error): void => reject(err);
      socket.once('error', onError);
      socket.bind(options.bindPort ?? 0, options.bindHost ?? '0.0.0.0', () => {
        socket.off('error', onError);
        resolve();
      });
    });
    this.portValue = socket.address().port;
    this.socket = socket;
    options.log?.({ event: 'stun_server', result: 'listening' });
  }

  async stop(): Promise<void> {
    const socket = this.socket;
    this.socket = undefined;
    this.portValue = 0;
    if (socket === undefined) return;
    await new Promise<void>((resolve) => socket.close(() => resolve()));
  }

  private handleDatagram(
    socket: dgram.Socket,
    msg: Buffer,
    rinfo: dgram.RemoteInfo,
    log?: (entry: { readonly event: string; readonly result: string }) => void,
  ): void {
    const parsed = parseStunBindingRequest(msg);
    if (!parsed.ok) {
      // 短包（无法回带事务 ID）静默丢弃；可解析的非法请求回 400。
      if (parsed.reason !== 'short_message' && parsed.reason !== 'cookie_mismatch' && msg.length >= 20) {
        const reply = buildStunBindingErrorResponse(msg.subarray(8, 20), 400, 'Bad Request');
        socket.send(reply, rinfo.port, rinfo.address);
      }
      log?.({ event: 'stun_server', result: `rejected:${parsed.reason}` });
      return;
    }
    const family = rinfo.family === 'IPv6' ? 'ipv6' : 'ipv4';
    const response = buildStunBindingResponse(parsed.txnId, family, rinfo.address, rinfo.port);
    if (response === undefined) {
      log?.({ event: 'stun_server', result: 'encode_failed' });
      return;
    }
    socket.send(response, rinfo.port, rinfo.address);
    log?.({ event: 'stun_server', result: 'binding_ok' });
  }
}
