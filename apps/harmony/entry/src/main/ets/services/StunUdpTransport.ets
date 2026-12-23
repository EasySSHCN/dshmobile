/**
 * StunUdpTransport：0.3.0 阶段 srflx 接线手机侧真实 STUN UDP 传输（@ohos.net.socket）。
 *
 * 职责（与 model/StunClientLogic.StunTransport 注入接口对接，显式 implements——ArkTS 无结构化类型）：
 *  - 一次 Binding Request 字节 → UDP 发往 server(host/port) → 等响应字节（≤timeoutMs）；
 *  - 单次短命 socket（bind 随机端口即收；超时/异常 reject——调用方 probeSrflxCandidate
 *    转 transport_error，静默回退 RELAY，不产生 UI 报错）；
 *  - 不持久监听（打洞映射 keepalive 由 bridge 常驻探测面承担——设计项 分工，本文件只做客户端探测）。
 * 真机测试 NOT_RUN 口径：本文件由 HAP 编译（类型/syscap 检查）覆盖，主机单测注入桩不编译本文件。
 * R9-03 纠偏（2026-12-23 项目组 裁定）：手机不做主动 STUN 探测，本文件不被任何产品模块导入
 * （保留为独立测试资产，不接入产品调用链）。
 */
import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { StunServerEndpoint, StunTransport } from '../model/StunClientLogic';

export class StunUdpTransport implements StunTransport {
  /**
   * 一次 UDP 交换：requestBytes → server → response bytes（或 reject）。
   * socket 短命：每次交换独立 bind 0（系统分配端口），收包或超时后即关。
   */
  exchange(requestBytes: number[], server: StunServerEndpoint, timeoutMs: number): Promise<number[]> {
    return new Promise<number[]>((resolve: (bytes: number[]) => void, reject: (e: Error) => void) => {
      let settled: boolean = false;
      const udp: socket.UDPSocket = socket.constructUDPSocketInstance();
      const finishOk = (bytes: number[]): void => {
        if (settled) { return; }
        settled = true;
        clearTimeout(timer);
        try { udp.close(); } catch (e) { /* ignore */ }
        resolve(bytes);
      };
      const finishErr = (reason: string): void => {
        if (settled) { return; }
        settled = true;
        clearTimeout(timer);
        try { udp.close(); } catch (e) { /* ignore */ }
        reject(new Error('stun_udp_' + reason));
      };
      const timer: number = setTimeout(() => finishErr('timeout'), Math.max(1, timeoutMs));
      udp.on('message', (value: socket.SocketMessageInfo) => {
        try {
          const arr: Uint8Array = new Uint8Array(value.message);
          const bytes: number[] = [];
          for (let i = 0; i < arr.length; i++) { bytes.push(arr[i]); }
          finishOk(bytes);
        } catch (e) {
          finishErr('recv_decode');
        }
      });
      udp.on('error', (_err: BusinessError) => {
        finishErr('socket_error');
      });
      const bindAddr: socket.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
      udp.bind(bindAddr).then(() => {
        const bytes: Uint8Array = new Uint8Array(requestBytes.length);
        for (let i = 0; i < requestBytes.length; i++) { bytes[i] = requestBytes[i] & 0xff; }
        const sendOpts: socket.UDPSendOptions = {
          data: bytes.buffer as ArrayBuffer,
          address: { address: server.host, port: server.port, family: 1 }
        };
        udp.send(sendOpts).then(() => {
          // 已发出；等待 message/timeout。
        }).catch((_e: BusinessError) => {
          finishErr('send_failed');
        });
      }).catch((_e: BusinessError) => {
        finishErr('bind_failed');
      });
    });
  }
}

/** StunTransport 注入适配（SessionService.setStunTransport 消费形态：implements StunTransport）。 */
export function createStunTransport(): StunTransport {
  return new StunUdpTransport();
}
