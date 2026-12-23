/**
 * stun-client.ts：bridge 侧 STUN 探测客户端（UDP Binding，一次交换取 mapped 地址）。
 *
 * 与手机侧 StunClientLogic 契约对齐：请求 = buildStunBindingRequest（同款 20B），
 * 响应解析复用 stun-message 的 XOR-MAPPED-ADDRESS 优先 + MAPPED 兜底语义
 * （此处用独立轻量解析，事务 ID/cookie/type/长度四重校验同款）。
 */
import dgram from 'node:dgram';
import { randomBytes } from 'node:crypto';
import {
  buildStunBindingRequest,
  STUN_HEADER_BYTES,
  STUN_MAGIC_COOKIE,
  STUN_MESSAGE_TYPE_BINDING_ERROR,
  STUN_MESSAGE_TYPE_BINDING_RESPONSE,
  type StunAddress,
} from './stun-message.js';

export interface StunProbeOptions {
  readonly timeoutMs?: number;
  /** 事务 ID 随机源（可注入；默认 crypto.randomBytes）。 */
  readonly random?: (count: number) => Uint8Array;
}

export type StunProbeResult =
  | { readonly ok: true; readonly mapped: StunAddress }
  | { readonly ok: false; readonly reason: string };

/**
 * 一次 Binding 交换：发送请求 → 等待同事务 ID 响应（其它来源的报文一律忽略）。
 * 成功返回 NAT 出口映射地址（STUN 服务器视角的对端地址/端口）。
 */
export function probeStunMappedAddress(host: string, port: number, options: StunProbeOptions = {}): Promise<StunProbeResult> {
  const timeoutMs = options.timeoutMs ?? 3000;
  const txnId = options.random ? options.random(12) : new Uint8Array(randomBytes(12));
  const request = buildStunBindingRequest(txnId);
  return new Promise<StunProbeResult>((resolve) => {
    const socket = dgram.createSocket({ type: 'udp4' });
    let settled = false;
    const finish = (result: StunProbeResult): void => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { socket.close(); } catch { /* already closed */ }
      resolve(result);
    };
    const timer = setTimeout(() => finish({ ok: false, reason: 'timeout' }), timeoutMs);
    socket.on('message', (msg) => {
      const parsed = parseProbeResponse(msg, txnId);
      if (parsed !== undefined) finish(parsed);
    });
    socket.on('error', (err) => finish({ ok: false, reason: `socket_error:${(err as NodeJS.ErrnoException).code ?? 'unknown'}` }));
    socket.send(request, port, host, (err) => {
      if (err !== undefined && err !== null) finish({ ok: false, reason: `send_error:${(err as NodeJS.ErrnoException).code ?? 'unknown'}` });
    });
  });
}

/** STUN 探测响应解析（XOR 主 + MAPPED 兜底；导出供 holepunch-probe 常驻面复用）。 */
export function parseProbeResponse(bytes: Buffer, txnId: Uint8Array): StunProbeResult | undefined {
  if (bytes.length < STUN_HEADER_BYTES) return undefined;
  const type = bytes.readUInt16BE(0);
  if (type !== STUN_MESSAGE_TYPE_BINDING_RESPONSE && type !== STUN_MESSAGE_TYPE_BINDING_ERROR) return undefined;
  if (bytes.readUInt32BE(4) !== STUN_MAGIC_COOKIE) return undefined;
  for (let i = 0; i < 12; i += 1) {
    if ((bytes[8 + i] ?? 0) !== (txnId[i] ?? 0)) return undefined;
  }
  const length = bytes.readUInt16BE(2);
  if (STUN_HEADER_BYTES + length > bytes.length) return undefined;
  if (type === STUN_MESSAGE_TYPE_BINDING_ERROR) {
    let code = -1;
    let off = STUN_HEADER_BYTES;
    const end = STUN_HEADER_BYTES + length;
    while (off + 4 <= end) {
      const attrType = bytes.readUInt16BE(off);
      const attrLen = bytes.readUInt16BE(off + 2);
      if (attrType === 0x0009 && attrLen >= 4 && off + 4 + attrLen <= end) {
        code = (bytes[off + 6]! & 0x07) * 100 + (bytes[off + 7]! & 0xff);
        break;
      }
      off += 4 + attrLen + ((4 - (attrLen % 4)) % 4);
    }
    return { ok: false, reason: code >= 0 ? `stun_error:${code}` : 'error_no_code' };
  }
  let mapped: StunAddress | undefined;
  let fallback: StunAddress | undefined;
  let off = STUN_HEADER_BYTES;
  const end = STUN_HEADER_BYTES + length;
  while (off + 4 <= end) {
    const attrType = bytes.readUInt16BE(off);
    const attrLen = bytes.readUInt16BE(off + 2);
    if (off + 4 + attrLen > end) return { ok: false, reason: 'attr_length_overflow' };
    const value = bytes.subarray(off + 4, off + 4 + attrLen);
    const decoded = attrType === 0x0020
      ? decodeXorAddress(value, txnId)
      : attrType === 0x0001
        ? decodePlainAddress(value)
        : undefined;
    if (decoded !== undefined) {
      if (attrType === 0x0020 && mapped === undefined) mapped = decoded;
      if (attrType === 0x0001 && fallback === undefined) fallback = decoded;
    }
    off += 4 + attrLen + ((4 - (attrLen % 4)) % 4);
  }
  const result = mapped ?? fallback;
  return result !== undefined ? { ok: true, mapped: result } : { ok: false, reason: 'no_mapped_address' };
}

function decodePlainAddress(value: Buffer): StunAddress | undefined {
  if (value.length < 8) return undefined;
  const family = value[1];
  const port = value.readUInt16BE(2);
  if (family === 0x01) return { family: 'ipv4', addr: `${value[4]}.${value[5]}.${value[6]}.${value[7]}`, port };
  if (family === 0x02 && value.length >= 20) {
    const groups: string[] = [];
    for (let g = 0; g < 8; g += 1) {
      groups.push(value.subarray(4 + g * 2, 6 + g * 2).toString('hex'));
    }
    return { family: 'ipv6', addr: groups.join(':'), port };
  }
  return undefined;
}

function decodeXorAddress(value: Buffer, txnId: Uint8Array): StunAddress | undefined {
  if (value.length < 8) return undefined;
  const family = value[1];
  const port = (value.readUInt16BE(2) ^ (STUN_MAGIC_COOKIE >>> 16)) & 0xffff;
  if (family === 0x01) {
    const addr = Array.from({ length: 4 }, (_, i) =>
      (value[4 + i]! ^ ((STUN_MAGIC_COOKIE >>> (24 - i * 8)) & 0xff)) & 0xff).join('.');
    return { family: 'ipv4', addr, port };
  }
  if (family === 0x02 && value.length >= 20) {
    const raw = Array.from({ length: 16 }, (_, i) => {
      const key = i < 4
        ? (STUN_MAGIC_COOKIE >>> (24 - i * 8)) & 0xff
        : (txnId[i - 4] ?? 0) & 0xff;
      return (value[4 + i]! ^ key) & 0xff;
    });
    const groups: string[] = [];
    for (let g = 0; g < 8; g += 1) {
      groups.push(((raw[g * 2]! << 8) | raw[g * 2 + 1]!).toString(16).padStart(4, '0'));
    }
    return { family: 'ipv6', addr: groups.join(':'), port };
  }
  return undefined;
}
