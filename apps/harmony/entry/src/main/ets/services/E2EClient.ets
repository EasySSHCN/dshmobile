/**
 * E2EClient：X25519 + HKDF-SHA256 + AES-256-GCM 的连接层（方案 §4.2 / §6.2）。
 * - 握手：QR 配对设备侧 + 重连设备侧（静态身份 + 每连接临时 X25519）
 * - 会话信道：nonce（4B 随机前缀 + 8B 计数器）、seq 严格递增、AAD 绑定、重放拦截
 * - 密码原语注入 CryptoPrimitives（鸿蒙 = HarmonyCrypto；主机向量测试 = Node 适配器）
 * - 会话密钥只在内存；断开即丢弃 channel
 */
import {
  ALG_SUITE,
  ConnectionKeyMaterial,
  CryptoPrimitives,
  DeviceIdentity,
  InnerMessage,
  OuterEnvelope,
  PairDeviceConfirm,
  PairDeviceHello,
  PairHostHello,
  PairedDeviceRecord,
  PairingDevice,
  PairingFinishResult,
  ProjectedItem,
  QrPayload,
  ReconnectDevice,
  ReconnectDeviceResult,
  SealedFrame,
  SessionChannel,
  HsDeviceHello,
  HsHostHello,
  HsHostFinish,
  base64Decode,
  base64UrlEncode,
  parseQrJson,
  sha256Fingerprint,
  utf8ByteLength
} from '../model/Protocol';
import { AppError, errorCodeOf } from '../common/Errors';
import { Limits } from '../common/Limits';
import { diagRecord } from './DiagLog';

export interface E2EState {
  paired: boolean;
  connected: boolean;
  hostFingerprint: string;
  relayUrl: string;
  deviceId: string;
  deviceName: string;
}

export class E2EClient {
  private readonly crypto: CryptoPrimitives;
  private identity?: DeviceIdentity;
  private record?: PairedDeviceRecord;
  private pairing?: PairingDevice;
  private reconnect?: ReconnectDevice;
  private channel?: SessionChannel;
  private qr?: QrPayload;

  constructor(crypto: CryptoPrimitives) {
    this.crypto = crypto;
  }

  getChannel(): SessionChannel | undefined { return this.channel; }
  getIdentity(): DeviceIdentity | undefined { return this.identity; }
  getRecord(): PairedDeviceRecord | undefined { return this.record; }
  getQr(): QrPayload | undefined { return this.qr; }

  setIdentity(identity: DeviceIdentity): void {
    this.identity = identity;
  }

  setRecord(record: PairedDeviceRecord | undefined): void {
    this.record = record;
  }

  hasChannel(): boolean { return this.channel !== undefined; }

  /** 断线/退出时销毁会话密钥（内存引用置空）。 */
  clearChannel(): void {
    this.channel = undefined;
    this.reconnect = undefined;
  }

  // -------------------------------------------------------------------------
  // 配对（QR 内容：用户粘贴/手输的二维码 JSON；本轮不做相机扫码，见 README 缺口）
  // -------------------------------------------------------------------------

  async startPairing(qrText: string, identity: DeviceIdentity, nowMs: number): Promise<PairDeviceHello> {
    const qr: QrPayload = parseQrJson(qrText);
    return this.startPairingWithQr(qr, identity, nowMs);
  }

  /**
   * v1 握手入口（QR 对象形态）：v2 PAKE 成功后由 PakeClient 构造 synthetic v1 QR
   * （offer=b64url(pairingSecret)）走同一 device_hello/host_hello/SAS/finish 流程。
   * 不改变 v1 语义：仍校验 exp/hostFp，仍由 PairingDevice 校验 hostPub/hostFp 绑定与证明。
   */
  async startPairingWithQr(qr: QrPayload, identity: DeviceIdentity, nowMs: number): Promise<PairDeviceHello> {
    if (qr.exp <= Math.floor(nowMs / 1000)) {
      throw new AppError('pairing_expired', 'qr.exp');
    }
    const hostPub: Uint8Array = base64Decode(qr.hostPub, true);
    const fp: string = await sha256Fingerprint(this.crypto, hostPub);
    if (fp !== qr.hostFp) {
      throw new AppError('pairing_bad_qr', 'hostFp');
    }
    this.qr = qr;
    this.identity = identity;
    this.pairing = new PairingDevice(qr, identity, this.crypto, () => nowMs);
    return this.pairing.buildDeviceHello();
  }

  async onPairHostHello(msg: PairHostHello): Promise<string> {
    if (this.pairing === undefined) { throw new AppError('pairing_state', 'no_pairing'); }
    // 方案A diag 埋点（TAG=DshMobileDiag）：host_hello 处理链完成/超时，定位挂起点
    const startedAt: number = Date.now();
    try {
      const sas: string = await this.pairing.receiveHostHello(msg);
      diagRecord('pair', 'host_hello_ok', 0, Date.now() - startedAt);
      return sas;
    } catch (e) {
      if (errorCodeOf(e as Error, '') === 'host_hello_timeout') {
        diagRecord('pair', 'host_hello_timeout', 0, Date.now() - startedAt);
      }
      throw e as Error;
    }
  }

  async confirmSas(): Promise<PairDeviceConfirm> {
    if (this.pairing === undefined) { throw new AppError('pairing_state', 'no_pairing'); }
    return this.pairing.confirmSas();
  }

  async finishPairing(env: OuterEnvelope): Promise<PairingFinishResult> {
    if (this.pairing === undefined) { throw new AppError('pairing_state', 'no_pairing'); }
    const result: PairingFinishResult = await this.pairing.receiveFinish(env);
    this.record = result.record;
    this.channel = result.channel;
    this.pairing = undefined;
    return result;
  }

  // -------------------------------------------------------------------------
  // 重连握手（设备侧）
  // -------------------------------------------------------------------------

  async onReconnectHostHello(hostHello: HsHostHello): Promise<HsDeviceHello> {
    if (this.identity === undefined || this.record === undefined) {
      throw new AppError('handshake_state', 'not_paired');
    }
    this.reconnect = new ReconnectDevice(this.identity, this.record, this.crypto);
    return this.reconnect.onHostHello(hostHello);
  }

  async onReconnectFinish(finish: HsHostFinish): Promise<ReconnectDeviceResult> {
    if (this.reconnect === undefined) { throw new AppError('handshake_state', 'no_reconnect'); }
    const result: ReconnectDeviceResult = await this.reconnect.onHostFinish(finish);
    this.channel = result.channel;
    this.reconnect = undefined;
    return result;
  }

  // -------------------------------------------------------------------------
  // 会话帧
  // -------------------------------------------------------------------------

  async seal(inner: InnerMessage, to: string): Promise<SealedFrame> {
    if (this.channel === undefined) { throw new AppError('handshake_state', 'no_channel'); }
    return this.channel.encryptInner(inner, to);
  }

  async open(env: OuterEnvelope, expectedTo?: string): Promise<InnerMessage> {
    if (this.channel === undefined) { throw new AppError('handshake_state', 'no_channel'); }
    return this.channel.decryptEnvelope(env, expectedTo);
  }

  /** 校验 QR 的 relay 地址与已配对记录一致（地址变更需重新配对）。 */
  validateRelay(qrRelay: string): boolean {
    const rec: PairedDeviceRecord | undefined = this.record;
    return rec === undefined ? true : rec.relayUrl === qrRelay;
  }
}

export function isImageMediaType(mediaType: string): boolean {
  return mediaType === 'image/png' || mediaType === 'image/jpeg' || mediaType === 'image/webp' || mediaType === 'image/gif';
}

export function isProjectedMessageItem(item: ProjectedItem): boolean {
  return item.type === 'message';
}

export function assertTextWithinLimit(text: string): void {
  if (utf8ByteLength(text) > Limits.MAX_TEXT_BYTES) {
    throw new AppError('too_large', 'The payload is too large.');
  }
}
