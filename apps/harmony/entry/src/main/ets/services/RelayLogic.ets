/**
 * RelayLogic：中继传输层的纯逻辑（可主机复算，不依赖 @kit.NetworkKit）。
 *
 * 对齐依据（只读）：
 *  - DshMobile/packages/relay/README.md §2.2/§2.4/§2.5 与 src/relay.ts
 *  - DshMobile/packages/relay/src/types.ts（safeId `/^[A-Za-z0-9_-]{4,128}$/`，safeTokenString `/^[A-Za-z0-9._~-]{1,256}$/`）
 *  - DshMobile/packages/relay/src/crypto.ts（relay token 哈希 = base64url(SHA-256("dsh-mobile/v1|relay-token|" || raw32B))）
 *
 * 结论：
 *  - 设备通道首帧 `{v:1,t:"device.hello",deviceId,token}`；成功回 `{v:1,t:"device.welcome",deviceId}`。
 *  - 配对通道首帧可用 `{v:1,t:"pair.hello",pairingId}`（仅 pairingId，被中继消费，不转交桥接）。
 *  - 中继心跳是 **WebSocket 协议层 ping/pong**（服务端 25s ping，连续 2 次无 pong terminate），
 *    不是 JSON 帧；设备认证后只允许 `e2e` / `ctrl` / `hs` 三种应用帧，发 `{"v":1,"t":"ping"}`
 *    会被中继以 `invalid_argument` 拒绝并计入连接/设备限流桶 —— 因此 APP 不发应用层 ping。
 */
import { AppError } from '../common/Errors';
import { Limits } from '../common/Limits';
import { base64Decode, base64UrlEncode } from '../model/Protocol';

export const RELAY_WS_PATH_DEVICE: string = '/v1/ws/device';
export const RELAY_WS_PATH_PAIR: string = '/v1/ws/pair';

/** 中继服务端 ws ping 间隔 25s（relay limits.heartbeatIntervalMs）；设备侧以 WS ping/pong 对齐。 */
export const RELAY_HEARTBEAT_INTERVAL_SEC: number = 25;
/** 客户端主动 WS ping 后等待 pong 的超时（API 21+ WebSocketRequestOptions.pongTimeout，必须 ≤ pingInterval）。 */
export const RELAY_PONG_TIMEOUT_SEC: number = 10;
/** 中继认证后无应用帧 120s 以 1001 关闭（ping/pong 不续期空闲计时）。 */
export const RELAY_IDLE_TIMEOUT_MS: number = 120000;
/** 客户端兜底：超过该时长无任何入站帧即认为链路僵死，主动关闭并按退避重连（> 中继空闲关闭）。 */
export const CLIENT_STALE_GUARD_MS: number = RELAY_IDLE_TIMEOUT_MS + 15000;
/** 中继 10s 内必须收到认证首帧，否则 1008 关闭。 */
export const RELAY_AUTH_TIMEOUT_MS: number = 10000;

/** 设备认证后允许发送的应用帧类型（relay handleDeviceFrame 只接受这三类）。 */
export const RELAY_ALLOWED_DEVICE_FRAME_TYPES: string[] = ['e2e', 'ctrl', 'hs'];

export function isAllowedRelayDeviceFrameType(t: string): boolean {
  return RELAY_ALLOWED_DEVICE_FRAME_TYPES.indexOf(t) >= 0;
}

/**
 * 配对通道（/v1/ws/pair）允许的应用帧类型（relay handlePairFrame 只接受这两类）。
 * 配对阶段客户端只发 pair（pair 协议帧）与 e2e（配对完成信封），绝不发 ctrl/hs/ping。
 */
export const RELAY_ALLOWED_PAIR_FRAME_TYPES: string[] = ['pair', 'e2e'];

export function isAllowedRelayPairFrameType(t: string): boolean {
  return RELAY_ALLOWED_PAIR_FRAME_TYPES.indexOf(t) >= 0;
}

/**
 * 客户端是否启用 ArkTS WebSocketRequestOptions.pingInterval/pongTimeout 心跳。
 * 仅设备通道启用；配对通道禁用（0=关闭，SDK d.ts：0 关闭心跳检测）：
 *  - 配对通道唯一有效应用帧是 pair/e2e，SAS 等待期间不产生任何应用帧；
 *  - 中继服务端每 25s 以 WebSocket 协议层 ping 探活（协议 pong 由系统栈自动回复），不依赖客户端 ping；
 *  - 避免客户端主动心跳在配对通道产生非 pair/e2e 帧被 relay 以 invalid_argument 拒绝。
 */
export function shouldEnableClientHeartbeat(role: string): boolean {
  return role === 'device';
}

/** 配对通道是否启用客户端 135s 僵死看门狗：仅设备通道；配对连接由 offer TTL 与服务端心跳管理。 */
export function shouldEnableLinkWatchdog(role: string): boolean {
  return role === 'device';
}

/**
 * 配对阶段哪些 relay error 属可忽略的瞬态错误（不置 pairingState=failed）：
 *  - invalid_argument：非 pair/e2e 帧被拒（如客户端心跳/系统栈杂帧），与配对握手状态无关；
 *  - rate_limited：限流（burst 10/60s），SDK 会在收到合法帧后自动恢复；
 *  - peer_offline / internal：桥接或中继瞬时不可用，offer TTL 内可继续等待 host_hello/finish。
 * 其余（not_found/unauthenticated/forbidden/conflict/too_large/version_unsupported）为致命：配对已失败。
 */
export function isTransientPairRelayError(code: string): boolean {
  return code === 'invalid_argument' || code === 'rate_limited' || code === 'peer_offline' || code === 'internal';
}

/**
 * 中继关闭码中属于“重连也无法恢复”的终态：
 *  - 1008 认证失败（unauthenticated 等，需重新配对）
 *  - 4000 同设备新连接顶替（conflict，应停止旧连接重试）
 *  - 4001 设备已被删除/吊销（unauthenticated）
 */
export function isTerminalRelayCloseCode(code: number): boolean {
  return code === 1008 || code === 4000 || code === 4001;
}

/** 中继错误帧里属于“需停止自动重连”的错误码。 */
export function isTerminalRelayErrorCode(code: string): boolean {
  return code === 'unauthenticated' || code === 'forbidden' || code === 'conflict';
}

/**
 * M-06：relay 是否允许排下一次自动重连。
 * 直连终态（1008/4000/4001/forbidden 等）通过 RelayClient.enterTerminal 置 terminalLocked 后，
 * 即便 relay 自身随后断开/出错也不得再排重连（终态红线：停止一切自动重连/迁移）。
 * 显式的新 connect() 周期会复位 terminalLocked（用户/上层主动重连）。
 */
export function shouldScheduleRelayReconnect(terminalLocked: boolean, manualClose: boolean,
  role: string, hasUrl: boolean): boolean {
  if (terminalLocked === true) { return false; }
  if (manualClose === true) { return false; }
  if (role !== 'device') { return false; }
  return hasUrl === true;
}

/**
 * 重连退避：min(30s, 1s * 2^attempt) ±20% 抖动（对齐 bridge computeBackoffDelay）。
 * attempt 仅在认证成功（device.welcome / pair.hello 发送后）时归零。
 */
export function nextBackoffDelay(attempt: number, random: () => number): number {
  const safeAttempt: number = attempt > 20 ? 20 : (attempt < 0 ? 0 : attempt);
  const raw: number = Math.min(Limits.WS_RECONNECT_MAX_MS,
    Limits.RETRY_BASE_MS * Math.pow(2, safeAttempt));
  const jitter: number = raw * 0.2 * (random() * 2 - 1);
  return Math.max(0, Math.round(Math.min(Limits.WS_RECONNECT_MAX_MS, raw + jitter)));
}

/** 客户端链路僵死判定（超过 CLIENT_STALE_GUARD_MS 未收到任何入站帧）。 */
export function isClientLinkStale(lastInboundAt: number, nowMs: number): boolean {
  return lastInboundAt > 0 && nowMs - lastInboundAt > CLIENT_STALE_GUARD_MS;
}

/** 32 字节无填充 base64url 的规范字符数：ceil(32 * 4 / 3) = 43。 */
export const RELAY_TOKEN_CHARS: number = 43;

/**
 * 解码并校验 canonical relayToken：256bit（32B）无填充 base64url，43 字符，
 * 合法字符集 [A-Za-z0-9_-]，解码后 32B 且重编码与原串逐字一致（拒绝非规范尾比特）。
 * 不合法抛 AppError('relay_token_invalid')。线缆/内存中 token 始终是这 43 字符字符串；
 * 只有哈希/校验时才解码为 32 字节（中继规则：base64url(SHA-256(prefix || raw32B))）。
 */
export function decodeCanonicalRelayToken(token: string): Uint8Array {
  if (typeof token !== 'string' || token.length !== RELAY_TOKEN_CHARS) {
    throw new AppError('relay_token_invalid', 'relayToken');
  }
  if (!/^[A-Za-z0-9_-]{43}$/.test(token)) {
    throw new AppError('relay_token_invalid', 'relayToken');
  }
  let raw: Uint8Array;
  try {
    raw = base64Decode(token, true);
  } catch (e) {
    throw new AppError('relay_token_invalid', 'relayToken');
  }
  if (raw.length !== Limits.RELAY_TOKEN_BYTES || base64UrlEncode(raw) !== token) {
    throw new AppError('relay_token_invalid', 'relayToken');
  }
  return raw;
}

export function isCanonicalRelayToken(token: string): boolean {
  try {
    decodeCanonicalRelayToken(token);
    return true;
  } catch (e) {
    return false;
  }
}

/**
 * 持久化形状（Asset Store SECRET）：保存 canonical token 原串的 43 个 ASCII 字节，
 * 不是解码后的 32 字节；读出时还原为同一 43 字符字符串，供 device.hello 原样发送。
 */
export function encodeRelayTokenStorage(token: string): Uint8Array {
  decodeCanonicalRelayToken(token);
  const out: Uint8Array = new Uint8Array(RELAY_TOKEN_CHARS);
  for (let i = 0; i < RELAY_TOKEN_CHARS; i++) {
    out[i] = token.charCodeAt(i) & 0xff;
  }
  return out;
}

/** 从存储字节还原 canonical token；长度/字符/规范编码任一不符返回 ''（不抛错、不删除已存身份）。 */
export function decodeRelayTokenStorage(bytes: Uint8Array): string {
  if (bytes === undefined || bytes === null || bytes.length !== RELAY_TOKEN_CHARS) { return ''; }
  let token: string = '';
  for (let i = 0; i < bytes.length; i++) {
    if (bytes[i] < 0x21 || bytes[i] > 0x7e) { return ''; }
    token += String.fromCharCode(bytes[i]);
  }
  return isCanonicalRelayToken(token) ? token : '';
}

export interface RelayDeviceHelloFrame {
  v: number;
  t: string;
  deviceId: string;
  token: string;
}

/** 设备通道首帧：`{"v":1,"t":"device.hello","deviceId":"...","token":"..."}`（token 只在 TLS 内发送，不落日志）。 */
export function buildDeviceHelloFrame(deviceId: string, token: string): RelayDeviceHelloFrame {
  if (!/^[A-Za-z0-9_-]{22}$/.test(deviceId)) { throw new AppError('schema_invalid', 'device.hello.deviceId'); }
  if (!isCanonicalRelayToken(token)) { throw new AppError('relay_token_invalid', 'device.hello.token'); }
  return { v: 1, t: 'device.hello', deviceId: deviceId, token: token };
}

export interface RelayPairHelloFrame {
  v: number;
  t: string;
  pairingId: string;
}

/** 配对通道首帧：`{"v":1,"t":"pair.hello","pairingId":"..."}`（中继消费，不转交桥接）。 */
export function buildPairHelloFrame(pairingId: string): RelayPairHelloFrame {
  if (!/^[A-Za-z0-9_-]{22}$/.test(pairingId)) { throw new AppError('schema_invalid', 'pair.hello.pairingId'); }
  return { v: 1, t: 'pair.hello', pairingId: pairingId };
}

/** 中继帧最小字段视图（RelayClient 解析与 RelayLogic 共用同一接口，避免 ArkTS 结构化类型不兼容）。 */
export interface RelayFrameView {
  v?: Object;
  t?: Object;
  deviceId?: Object;
}

/** `device.welcome` 校验：`{v:1,t:"device.welcome",deviceId}` 且 deviceId 与本设备一致。 */
export function isDeviceWelcomeFor(frame: RelayFrameView, deviceId: string): boolean {
  return frame.v === 1 && frame.t === 'device.welcome' && frame.deviceId === deviceId;
}

/**
 * 中继帧类型白名单（relay README §2.4 数据帧）：
 * 设备→桥接仅 `e2e`（to=d:<self>）、`ctrl` / `hs`（帧内 deviceId=self，无 to）。
 * 本函数只做类型判断；字段绑定由 Protocol.validateControlFrame / RelayClient 校验。
 */
export function relayFrameTypeOf(obj: RelayFrameView): string {
  return typeof obj.t === 'string' ? obj.t : '';
}

/** 串行发送队列回调：ok=false 表示本次 send 失败/连接已切换。 */
export type SerialSendDone = (ok: boolean) => void;
/** 串行发送队列执行器：调用底层异步 send，并在 send 完成回调中调用 done。 */
export type SerialSendInvoker = (done: SerialSendDone) => void;

/**
 * 串行发送队列（纯逻辑，可主机复算）。
 *
 * 缺陷背景（CH-B 窗10）：ArkTS `webSocket.send(data, callback)` 是异步回调 API，
 * 连续两次 send（pake_confirm 191B 与 synthetic device_hello 312B）若在前一次
 * 完成回调前并发提交，原生发送完成顺序不保证；实测 312B 先于 191B 到达中继/桥接，
 * 网关 PairingHost.handleDeviceHello 要求 state=pake_verified，早到 hello 被拒且无回帧，
 * 配对卡到 2 分钟超时。本队列保证：上一帧 send 回调完成（ok/failed）后，才调用下一帧
 * 的底层 send，从 API 层强制同连接帧顺序。队列不改变帧内容/校验语义。
 *
 * reset() 用于新连接/取消：旧连接尚未开始的排队项立即以 false 完成，不阻塞新连接；
 * 已发起但未回调的旧 send 不会阻塞 reset 后的新队列。
 */
export class SerialSendQueue {
  private tail: Promise<void> = Promise.resolve();
  private epoch: number = 0;

  /** 使当前队列失效（新连接/取消）；旧排队项在轮到执行时返回 false。 */
  reset(): void {
    this.epoch++;
    this.tail = Promise.resolve();
  }

  getEpoch(): number { return this.epoch; }

  /** 入队一次异步发送；返回 Promise 在底层 send 回调完成时以 true/false 结束。 */
  enqueue(invoke: SerialSendInvoker): Promise<boolean> {
    const myEpoch: number = this.epoch;
    const result: Promise<boolean> = new Promise<boolean>((resolve: (ok: boolean) => void) => {
      this.tail = this.tail.then(() => new Promise<void>((release: () => void) => {
        if (myEpoch !== this.epoch) {
          resolve(false);
          release();
          return;
        }
        let settled: boolean = false;
        const finish: SerialSendDone = (ok: boolean): void => {
          if (settled) { return; }
          settled = true;
          resolve(ok && myEpoch === this.epoch);
          release();
        };
        try {
          invoke(finish);
        } catch (e) {
          finish(false);
        }
      }));
    });
    return result;
  }
}
