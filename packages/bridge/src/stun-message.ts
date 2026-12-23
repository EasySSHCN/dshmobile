/**
 * stun-message.ts：RFC 5389 最小编解码（bridge 侧，与手机侧 StunClientLogic 契约对齐）。
 *
 * 契约对齐锚点（apps/harmony/.../model/StunClientLogic.ets）：
 *  - magic cookie 0x2112A7ED、Binding Request 0x0001 / Response 0x0101 / Error 0x0111；
 *  - XOR-MAPPED-ADDRESS 0x0020（v4 8B 值体 / v6 20B 值体，XOR(cookie||txnId)）；
 *  - MAPPED-ADDRESS 0x0001（非 XOR 兜底）；
 *  - 头 20B + TLV 4 字节对齐。
 * 服务端与客户端共用本文件，保证同一套字节编解码（本机对跑互操作测试锁定）。
 */

export const STUN_MAGIC_COOKIE = 0x2112a7ed;
export const STUN_MESSAGE_TYPE_BINDING_REQUEST = 0x0001;
export const STUN_MESSAGE_TYPE_BINDING_RESPONSE = 0x0101;
export const STUN_MESSAGE_TYPE_BINDING_ERROR = 0x0111;
export const STUN_ATTR_MAPPED_ADDRESS = 0x0001;
export const STUN_ATTR_XOR_MAPPED_ADDRESS = 0x0020;
export const STUN_ATTR_ERROR_CODE = 0x0009;
/** 0.3.0 阶段 打洞探测接线：USERNAME（0x0006）+ MESSAGE-INTEGRITY（0x0008，HMAC-SHA1 20B）。 */
export const STUN_ATTR_USERNAME = 0x0006;
export const STUN_ATTR_MESSAGE_INTEGRITY = 0x0008;
/** MESSAGE-INTEGRITY 值体长度（RFC 5389 §15.4 HMAC-SHA1 = 20B；与 holepunch.MESSAGE_INTEGRITY_BYTES 同值）。 */
export const STUN_MESSAGE_INTEGRITY_BYTES = 20;
export const STUN_HEADER_BYTES = 20;
export const STUN_TRANSACTION_ID_BYTES = 12;

export interface StunAddress {
  readonly family: 'ipv4' | 'ipv6';
  readonly addr: string;
  readonly port: number;
}

function u16(bytes: Uint8Array, off: number): number {
  return ((bytes[off]! & 0xff) << 8) | (bytes[off + 1]! & 0xff);
}

function u32(bytes: Uint8Array, off: number): number {
  return ((u16(bytes, off) << 16) | u16(bytes, off + 2)) >>> 0;
}

/** Binding Request 编码：20B 头（type 0x0001、length 0、magic cookie、96-bit 事务 ID）。 */
export function buildStunBindingRequest(txnId: Uint8Array | readonly number[]): Buffer {
  const head = Buffer.alloc(STUN_HEADER_BYTES);
  head.writeUInt16BE(STUN_MESSAGE_TYPE_BINDING_REQUEST, 0);
  head.writeUInt16BE(0, 2); // no attributes
  head.writeUInt32BE(STUN_MAGIC_COOKIE, 4);
  for (let i = 0; i < STUN_TRANSACTION_ID_BYTES; i += 1) {
    head[8 + i] = (txnId[i] ?? 0) & 0xff;
  }
  return head;
}

/** 96-bit 事务 ID（可注入随机源；bridge 生产用 crypto.randomBytes）。 */
export function newTransactionId(random: (count: number) => Uint8Array = (n) => new Uint8Array(n)): Uint8Array {
  const out = random(STUN_TRANSACTION_ID_BYTES);
  if (out.length !== STUN_TRANSACTION_ID_BYTES) throw new Error('stun: transaction id must be 12 bytes');
  return out;
}

function parseIpv4(value: string): Uint8Array | undefined {
  const parts = value.split('.');
  if (parts.length !== 4) return undefined;
  const out = new Uint8Array(4);
  for (let i = 0; i < 4; i += 1) {
    const part = parts[i]!;
    if (!/^\d{1,3}$/.test(part)) return undefined;
    const n = Number.parseInt(part, 10);
    if (n > 255 || (part.length > 1 && part[0] === '0')) return undefined;
    out[i] = n;
  }
  return out;
}

function parseIpv6(value: string): Uint8Array | undefined {
  // 展开形式 8 组（:: 压缩形式支持一次展开）；node 侧 IPv6 字符串来自 socket 地址，形态可控。
  const groups = value.split(':');
  const dbl = groups.indexOf('');
  let head: string[];
  let tail: string[];
  if (dbl >= 0) {
    const fill = 8 - (groups.length - 2);
    if (fill < 0) return undefined;
    head = groups.slice(0, dbl);
    tail = groups.slice(dbl + 1);
    while (head.length + tail.length < 8) head.push('0');
  } else {
    if (groups.length !== 8) return undefined;
    head = groups;
    tail = [];
  }
  const all = [...head, ...tail];
  if (all.length !== 8) return undefined;
  const out = new Uint8Array(16);
  for (let g = 0; g < 8; g += 1) {
    const text = all[g]!;
    if (!/^[0-9a-fA-F]{1,4}$/.test(text)) return undefined;
    const v = Number.parseInt(text, 16);
    out[g * 2] = (v >> 8) & 0xff;
    out[g * 2 + 1] = v & 0xff;
  }
  return out;
}

/** 地址字符串 → bytes（失败返回 undefined，调用方拒发）。 */
export function stunAddressToBytes(family: 'ipv4' | 'ipv6', addr: string): Uint8Array | undefined {
  return family === 'ipv4' ? parseIpv4(addr) : parseIpv6(addr);
}

/** XOR-MAPPED-ADDRESS 属性值体编码（RFC 5389 §15.2；与手机侧 decodeXorMapped 逆运算）。 */
export function encodeXorMappedValue(family: 'ipv4' | 'ipv6', addr: string, port: number, txnId: Uint8Array): Buffer | undefined {
  const addrBytes = stunAddressToBytes(family, addr);
  if (addrBytes === undefined) return undefined;
  if (!Number.isInteger(port) || port < 1 || port > 65535) return undefined;
  const value = Buffer.alloc(4 + addrBytes.length);
  value[0] = 0x00;
  value[1] = family === 'ipv4' ? 0x01 : 0x02;
  value.writeUInt16BE(port ^ (STUN_MAGIC_COOKIE >>> 16), 2);
  for (let i = 0; i < addrBytes.length; i += 1) {
    const key = i < 4
      ? (STUN_MAGIC_COOKIE >>> (24 - i * 8)) & 0xff
      : (txnId[i - 4] ?? 0) & 0xff;
    value[4 + i] = addrBytes[i]! ^ key;
  }
  return value;
}

function appendAttribute(message: Buffer[], type: number, value: Buffer): void {
  const head = Buffer.alloc(4);
  head.writeUInt16BE(type, 0);
  head.writeUInt16BE(value.length, 2);
  message.push(head, value);
  const pad = (4 - (value.length % 4)) % 4;
  if (pad > 0) message.push(Buffer.alloc(pad));
}

/**
 * Binding 成功响应编码：XOR-MAPPED-ADDRESS 为主 + MAPPED-ADDRESS 兜底（手机侧
 * decodeXorMapped 优先、decodeMapped 回退，两者都带以对齐契约并利于诊断）。
 * 任一地址编码失败 → undefined（不产半截响应）。
 */
export function buildStunBindingResponse(
  txnId: Uint8Array,
  family: 'ipv4' | 'ipv6',
  addr: string,
  port: number,
): Buffer | undefined {
  const xorValue = encodeXorMappedValue(family, addr, port, txnId);
  if (xorValue === undefined) return undefined;
  const addrBytes = stunAddressToBytes(family, addr);
  if (addrBytes === undefined) return undefined;
  const mappedValue = Buffer.alloc(4 + addrBytes.length);
  mappedValue[0] = 0x00;
  mappedValue[1] = family === 'ipv4' ? 0x01 : 0x02;
  mappedValue.writeUInt16BE(port, 2);
  Buffer.from(addrBytes).copy(mappedValue, 4);
  const message: Buffer[] = [];
  const head = Buffer.alloc(STUN_HEADER_BYTES);
  head.writeUInt16BE(STUN_MESSAGE_TYPE_BINDING_RESPONSE, 0);
  head.writeUInt32BE(STUN_MAGIC_COOKIE, 4);
  Buffer.from(txnId).copy(head, 8);
  const attrs: Buffer[] = [];
  appendAttribute(attrs, STUN_ATTR_XOR_MAPPED_ADDRESS, xorValue);
  appendAttribute(attrs, STUN_ATTR_MAPPED_ADDRESS, mappedValue);
  const body = Buffer.concat(attrs);
  head.writeUInt16BE(body.length, 2);
  message.push(head, body);
  return Buffer.concat(message);
}

/** Binding 错误响应编码（code 取百位数字；如 400）。 */
export function buildStunBindingErrorResponse(txnId: Uint8Array, code: number, reason: string): Buffer {
  const reasonBytes = Buffer.from(reason, 'utf8');
  const value = Buffer.alloc(4 + reasonBytes.length);
  value.writeUInt16BE(0, 0);
  value[2] = Math.floor(code / 100) & 0x07;
  value[3] = code % 100;
  reasonBytes.copy(value, 4);
  const attrs: Buffer[] = [];
  appendAttribute(attrs, STUN_ATTR_ERROR_CODE, value);
  const body = Buffer.concat(attrs);
  const head = Buffer.alloc(STUN_HEADER_BYTES);
  head.writeUInt16BE(STUN_MESSAGE_TYPE_BINDING_ERROR, 0);
  head.writeUInt16BE(body.length, 2);
  head.writeUInt32BE(STUN_MAGIC_COOKIE, 4);
  Buffer.from(txnId).copy(head, 8);
  return Buffer.concat([head, body]);
}

export type StunRequestParse =
  | { readonly ok: true; readonly txnId: Uint8Array }
  | { readonly ok: false; readonly reason: 'short_message' | 'type_invalid' | 'cookie_mismatch' | 'length_invalid' };

/** Binding Request 解析（服务端入口；非法请求一律拒，不回显内容）。 */
export function parseStunBindingRequest(bytes: Uint8Array): StunRequestParse {
  if (bytes.length < STUN_HEADER_BYTES) return { ok: false, reason: 'short_message' };
  const type = u16(bytes, 0);
  const length = u16(bytes, 2);
  if (type !== STUN_MESSAGE_TYPE_BINDING_REQUEST) return { ok: false, reason: 'type_invalid' };
  if (u32(bytes, 4) !== STUN_MAGIC_COOKIE) return { ok: false, reason: 'cookie_mismatch' };
  if (STUN_HEADER_BYTES + length > bytes.length) return { ok: false, reason: 'length_invalid' };
  return { ok: true, txnId: bytes.slice(8, 20) };
}

export type StunAuthRequestParse =
  | {
    readonly ok: true;
    readonly txnId: Uint8Array;
    /** USERNAME 规范形 ufrag:ufrag 的左段（bridge 签发的 ufrag；阶段 手机侧 probeUsername 契约）。 */
    readonly ufrag: string;
    /** M-I 摘要覆盖的前缀字节（20B 头[长度含 M-I] + USERNAME 属性含对齐填充），= HMAC 输入。 */
    readonly prefix: Uint8Array;
    /** 报文声称携带的 MESSAGE-INTEGRITY（20B）。 */
    readonly hmac: Uint8Array;
  }
  | {
    readonly ok: false;
    readonly reason:
    | 'short_message'
    | 'type_invalid'
    | 'cookie_mismatch'
    | 'length_invalid'
    | 'username_missing'
    | 'username_invalid'
    | 'integrity_missing';
  };

/**
 * 打洞探测 Binding Request 解析（bridge 侧 M-I 校验入口；与手机侧
 * buildStunBindingRequestAuth 逐字节同口径）：头四重校验（复用 parseStunBindingRequest）
 * → 扫属性取 USERNAME(ufrag:ufrag) 与 MESSAGE-INTEGRITY →
 * prefix = 头(0..M-I 属性头之前) + USERNAME 属性，hmac = M-I 值体 20B。
 * 缺 USERNAME / 缺 M-I / M-I 长度非 20 一律拒（不产半截校验输入）。
 */
export function parseStunAuthBindingRequest(bytes: Uint8Array): StunAuthRequestParse {
  const base = parseStunBindingRequest(bytes);
  if (!base.ok) return base;
  const length = u16(bytes, 2);
  const end = STUN_HEADER_BYTES + length;
  let ufrag: string | undefined;
  let integrityOffset = -1;
  let off = STUN_HEADER_BYTES;
  while (off + 4 <= end) {
    const attrType = u16(bytes, off);
    const attrLen = u16(bytes, off + 2);
    if (off + 4 + attrLen > end) return { ok: false, reason: 'length_invalid' };
    if (attrType === STUN_ATTR_USERNAME && ufrag === undefined) {
      const text = Buffer.from(bytes.subarray(off + 4, off + 4 + attrLen)).toString('utf8');
      const colon = text.indexOf(':');
      if (colon <= 0) return { ok: false, reason: 'username_invalid' };
      ufrag = text.slice(0, colon);
    } else if (attrType === STUN_ATTR_MESSAGE_INTEGRITY && integrityOffset < 0) {
      if (attrLen !== STUN_MESSAGE_INTEGRITY_BYTES) return { ok: false, reason: 'integrity_missing' };
      integrityOffset = off;
      // RFC 5389 §15.4：M-I 之后不得再有效率属性；遇到即停止扫描（prefix 到此为止）。
      break;
    }
    off += 4 + attrLen + ((4 - (attrLen % 4)) % 4);
  }
  if (ufrag === undefined) return { ok: false, reason: 'username_missing' };
  if (integrityOffset < 0) return { ok: false, reason: 'integrity_missing' };
  return {
    ok: true,
    txnId: bytes.slice(8, 20),
    ufrag,
    prefix: bytes.slice(0, integrityOffset),
    hmac: bytes.slice(integrityOffset + 4, integrityOffset + 4 + STUN_MESSAGE_INTEGRITY_BYTES),
  };
}
