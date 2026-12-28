/**
 * LanWebSocketLogic：LAN 直连自管 TLS 通道（socket.TLSSocket）之上的 RFC 6455 客户端纯逻辑
 * （Kit-free，主机测试可复算）。
 *
 * 背景：系统 `@ohos.net.webSocket` 不暴露对端证书 / 自定义 pin 校验回调，无法满足
 * “TLS 证书必须按 lanCertFp pin 且不匹配即 fail-closed”的安全要求。因此 LAN 直连改用
 * `socket.TLSSocket` 完成 TLS 握手 → 取对端证书 DER → 校验 SHA-256 pin → 再发 HTTP Upgrade，
 * 本模块提供该流程中所有可纯函数化的部分（URL 解析、握手 accept 校验、帧编解码、证书 DER 归一）。
 *
 * 安全边界（与 LanDirectClient 一起构成）：
 *  - `skipRemoteValidation=true` 按 SDK 语义跳过系统 TLS 服务端证书验证（含链/名称）；本实现不依赖
 *    系统验证结果，唯一信任锚是应用层在发送任何 HTTP/WebSocket 字节（含 device.hello token）之前
 *    完成的证书 DER SHA-256 与 lanCertFp 严格比对；
 *  - 不做独立 ASN.1/X.509 结构、有效期或链解析；“服务端证书为 leaf”依赖 getRemoteCertificate() API 合同；
 *  - 不匹配 / 无法取得证书 / 非 DER/PEM 可解析 → 立即关闭，不发送任何应用数据（fail-closed）。
 */
import { base64Decode, base64Encode, utf8Decode, utf8Encode } from './Protocol';

export interface LanUrlParts {
  host: string;
  port: number;
  path: string;
}

/**
 * 2026-12-25 二级根因修复：TLSSocket.connect 前必须 bind 本地地址（SDK 文档：TLS session 在 bind 成功后
 * 建立；仅从 TCPSocket 升级的 TLSSocket 可省略 bind）。host 候选绑定 manager 选出的同网段本地地址；
 * 无匹配（srflx/旧路径）时绑定通配地址（IPv4 0.0.0.0 / IPv6 ::），让系统按路由选源，且满足 bind 前置。
 */
export function resolveLanBindAddress(localBindAddr: string, remoteHost: string): string {
  if (typeof localBindAddr === 'string' && localBindAddr.length > 0) { return localBindAddr; }
  return typeof remoteHost === 'string' && remoteHost.indexOf(':') >= 0 ? '::' : '0.0.0.0';
}

function parsePortText(text: string): number {
  if (text.length === 0 || text.length > 5) { return 0; }
  if (text.charAt(0) === '0') { return 0; }
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch < '0' || ch > '9') { return 0; }
  }
  const n: number = Number(text);
  if (!Number.isInteger(n) || n < 1 || n > 65535) { return 0; }
  return n;
}

/** 解析 isLanDirectUrl 已放行的 wss URL：IPv4/IPv6 字面量 + 必填端口 + 路径（缺省 '/'）。 */
export function parseLanDirectUrlParts(url: string): LanUrlParts | undefined {
  if (typeof url !== 'string' || !url.startsWith('wss://')) { return undefined; }
  const rest: string = url.substring(6);
  let host: string = '';
  let portText: string = '';
  let path: string = '/';
  if (rest.startsWith('[')) {
    const close: number = rest.indexOf(']');
    if (close <= 1) { return undefined; }
    host = rest.substring(1, close);
    const after: string = rest.substring(close + 1);
    if (!after.startsWith(':')) { return undefined; }
    const body: string = after.substring(1);
    const slash: number = body.indexOf('/');
    if (slash >= 0) {
      portText = body.substring(0, slash);
      path = body.substring(slash);
    } else {
      portText = body;
    }
  } else {
    const colon: number = rest.indexOf(':');
    if (colon <= 0) { return undefined; }
    host = rest.substring(0, colon);
    if (host.indexOf('[') >= 0 || host.indexOf(']') >= 0) { return undefined; }
    const body: string = rest.substring(colon + 1);
    const slash: number = body.indexOf('/');
    if (slash >= 0) {
      portText = body.substring(0, slash);
      path = body.substring(slash);
    } else {
      portText = body;
    }
  }
  const port: number = parsePortText(portText);
  if (port === 0 || host.length === 0) { return undefined; }
  if (path.length === 0) { path = '/'; }
  if (!path.startsWith('/')) { return undefined; }
  return { host: host, port: port, path: path };
}

function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out: Uint8Array = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

/** 查找 HTTP 头结束标记 \r\n\r\n 的起始下标；未找到返回 -1。 */
export function findHttpHeaderEnd(bytes: Uint8Array): number {
  for (let i = 0; i + 3 < bytes.length; i++) {
    if (bytes[i] === 0x0d && bytes[i + 1] === 0x0a && bytes[i + 2] === 0x0d && bytes[i + 3] === 0x0a) {
      return i;
    }
  }
  return -1;
}

// ---------------------------------------------------------------------------
// SHA-1（仅用于 WebSocket 握手 Sec-WebSocket-Accept 校验，非安全原语）
// ---------------------------------------------------------------------------

function rotl32(x: number, n: number): number {
  return ((x << n) | (x >>> (32 - n))) >>> 0;
}

function sha1(data: Uint8Array): Uint8Array {
  let h0: number = 0x67452301;
  let h1: number = 0xefcdab89;
  let h2: number = 0x98badcfe;
  let h3: number = 0x10325476;
  let h4: number = 0xc3d2e1f0;
  const len: number = data.length;
  const padLen: number = ((len + 9 + 63) >> 6) << 6;
  const msg: Uint8Array = new Uint8Array(padLen);
  msg.set(data, 0);
  msg[len] = 0x80;
  const view: DataView = new DataView(msg.buffer);
  const bitLenHi: number = Math.floor(len / 536870912);
  const bitLenLo: number = (len * 8) >>> 0;
  view.setUint32(padLen - 8, bitLenHi, false);
  view.setUint32(padLen - 4, bitLenLo, false);
  const w: Uint32Array = new Uint32Array(80);
  for (let off = 0; off < padLen; off += 64) {
    for (let i = 0; i < 16; i++) { w[i] = view.getUint32(off + i * 4, false); }
    for (let i = 16; i < 80; i++) {
      w[i] = rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    }
    let a: number = h0;
    let b: number = h1;
    let c: number = h2;
    let d: number = h3;
    let e: number = h4;
    for (let i = 0; i < 80; i++) {
      let f: number = 0;
      let k: number = 0;
      if (i < 20) {
        f = (b & c) | ((~b) & d);
        k = 0x5a827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ed9eba1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8f1bbcdc;
      } else {
        f = b ^ c ^ d;
        k = 0xca62c1d6;
      }
      const temp: number = (rotl32(a, 5) + f + e + k + w[i]) >>> 0;
      e = d;
      d = c;
      c = rotl32(b, 30);
      b = a;
      a = temp;
    }
    h0 = (h0 + a) >>> 0;
    h1 = (h1 + b) >>> 0;
    h2 = (h2 + c) >>> 0;
    h3 = (h3 + d) >>> 0;
    h4 = (h4 + e) >>> 0;
  }
  const out: Uint8Array = new Uint8Array(20);
  const ov: DataView = new DataView(out.buffer);
  ov.setUint32(0, h0, false);
  ov.setUint32(4, h1, false);
  ov.setUint32(8, h2, false);
  ov.setUint32(12, h3, false);
  ov.setUint32(16, h4, false);
  return out;
}

const WS_GUID: string = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

/** RFC 6455：Sec-WebSocket-Accept = base64(SHA-1(key + GUID))。 */
export function websocketAcceptFor(key: string): string {
  return base64Encode(sha1(utf8Encode(key + WS_GUID)));
}

export interface WsUpgradeCheck {
  ok: boolean;
  reason: string;
}

/** 校验 HTTP 101 升级响应：状态码 101 + Sec-WebSocket-Accept 与 key 推算值严格相等。 */
export function evaluateWebSocketUpgradeResponse(head: string, expectedAccept: string): WsUpgradeCheck {
  if (typeof head !== 'string' || head.length === 0) { return { ok: false, reason: 'response_empty' }; }
  const lines: string[] = head.split('\r\n');
  const statusParts: string[] = lines[0].split(' ');
  if (statusParts.length < 2 || statusParts[1] !== '101') {
    return { ok: false, reason: 'status_not_101' };
  }
  let accept: string = '';
  let upgrade: string = '';
  for (let i = 1; i < lines.length; i++) {
    const line: string = lines[i];
    const colon: number = line.indexOf(':');
    if (colon <= 0) { continue; }
    const name: string = line.substring(0, colon).trim().toLowerCase();
    const value: string = line.substring(colon + 1).trim();
    if (name === 'sec-websocket-accept') { accept = value; }
    if (name === 'upgrade') { upgrade = value.toLowerCase(); }
  }
  if (accept.length === 0) { return { ok: false, reason: 'accept_missing' }; }
  if (upgrade.length > 0 && upgrade !== 'websocket') { return { ok: false, reason: 'upgrade_invalid' }; }
  if (typeof expectedAccept !== 'string' || expectedAccept.length === 0 || accept !== expectedAccept) {
    return { ok: false, reason: 'accept_mismatch' };
  }
  return { ok: true, reason: 'ok' };
}

/** 构造 RFC 6455 客户端升级请求（Host 头按 IP 字面量：IPv6 保留方括号）。 */
export function buildWebSocketUpgradeRequest(host: string, port: number, path: string, wsKey: string): string {
  const hostHeader: string = host.indexOf(':') >= 0 ? '[' + host + ']:' + String(port) : host + ':' + String(port);
  return 'GET ' + path + ' HTTP/1.1\r\n'
    + 'Host: ' + hostHeader + '\r\n'
    + 'Upgrade: websocket\r\n'
    + 'Connection: Upgrade\r\n'
    + 'Sec-WebSocket-Key: ' + wsKey + '\r\n'
    + 'Sec-WebSocket-Version: 13\r\n'
    + '\r\n';
}

// ---------------------------------------------------------------------------
// RFC 6455 帧编解码
// ---------------------------------------------------------------------------

export interface WsDecodedFrame {
  fin: boolean;
  opcode: number;
  payload: Uint8Array;
  consumed: number;
}

export interface WsFrameDecodeOutcome {
  complete: boolean;
  valid: boolean;
  reason: string;
  frame?: WsDecodedFrame;
}

/** 客户端帧必须带 mask；maskKey 必须 4 字节。 */
export function encodeWebSocketFrame(opcode: number, payload: Uint8Array, maskKey: Uint8Array, fin: boolean): Uint8Array {
  if (maskKey.length !== 4) { throw new Error('ws mask key must be 4 bytes'); }
  const len: number = payload.length;
  let headerLen: number = 2;
  if (len >= 126 && len <= 65535) { headerLen = 4; } else if (len > 65535) { headerLen = 10; }
  const out: Uint8Array = new Uint8Array(headerLen + 4 + len);
  out[0] = (fin ? 0x80 : 0x00) | (opcode & 0x0f);
  if (len < 126) {
    out[1] = 0x80 | len;
  } else if (len <= 65535) {
    out[1] = 0x80 | 126;
    out[2] = (len >> 8) & 0xff;
    out[3] = len & 0xff;
  } else {
    out[1] = 0x80 | 127;
    const hi: number = Math.floor(len / 4294967296);
    const lo: number = len >>> 0;
    out[2] = (hi >>> 24) & 0xff;
    out[3] = (hi >>> 16) & 0xff;
    out[4] = (hi >>> 8) & 0xff;
    out[5] = hi & 0xff;
    out[6] = (lo >>> 24) & 0xff;
    out[7] = (lo >>> 16) & 0xff;
    out[8] = (lo >>> 8) & 0xff;
    out[9] = lo & 0xff;
  }
  out[headerLen] = maskKey[0];
  out[headerLen + 1] = maskKey[1];
  out[headerLen + 2] = maskKey[2];
  out[headerLen + 3] = maskKey[3];
  const dataStart: number = headerLen + 4;
  for (let i = 0; i < len; i++) {
    out[dataStart + i] = payload[i] ^ maskKey[i & 3];
  }
  return out;
}

export const WS_MAX_FRAME_BYTES: number = 4 * 1024 * 1024;

/**
 * 解码一个服务端帧（服务端必须不掩码）。数据不足返回 complete=false；协议错误 valid=false。
 * 不消费入参缓冲区，调用方按 consumed 自行切片。
 */
export function decodeWebSocketFrame(bytes: Uint8Array, offset: number): WsFrameDecodeOutcome {
  if (offset < 0 || offset > bytes.length) { return { complete: false, valid: false, reason: 'offset_invalid' }; }
  const available: number = bytes.length - offset;
  if (available < 2) { return { complete: false, valid: true, reason: 'incomplete' }; }
  const b0: number = bytes[offset];
  const b1: number = bytes[offset + 1];
  const fin: boolean = (b0 & 0x80) !== 0;
  if ((b0 & 0x70) !== 0) { return { complete: false, valid: false, reason: 'rsv_nonzero' }; }
  const opcode: number = b0 & 0x0f;
  const masked: boolean = (b1 & 0x80) !== 0;
  if (masked) { return { complete: false, valid: false, reason: 'server_frame_masked' }; }
  let headerLen: number = 2;
  let payloadLen: number = b1 & 0x7f;
  if (payloadLen === 126) {
    if (available < 4) { return { complete: false, valid: true, reason: 'incomplete' }; }
    payloadLen = (bytes[offset + 2] << 8) | bytes[offset + 3];
    headerLen = 4;
  } else if (payloadLen === 127) {
    if (available < 10) { return { complete: false, valid: true, reason: 'incomplete' }; }
    const hi: number = (bytes[offset + 2] << 24) | (bytes[offset + 3] << 16)
      | (bytes[offset + 4] << 8) | bytes[offset + 5];
    const lo: number = (bytes[offset + 6] << 24) | (bytes[offset + 7] << 16)
      | (bytes[offset + 8] << 8) | bytes[offset + 9];
    if (hi < 0 || lo < 0) { return { complete: false, valid: false, reason: 'length_invalid' }; }
    payloadLen = hi * 4294967296 + (lo >>> 0);
    headerLen = 10;
  }
  if (payloadLen < 0 || payloadLen > WS_MAX_FRAME_BYTES) {
    return { complete: false, valid: false, reason: 'frame_too_large' };
  }
  if (opcode >= 8) {
    if (!fin || payloadLen > 125) { return { complete: false, valid: false, reason: 'control_frame_invalid' }; }
  }
  if (opcode !== 0 && opcode !== 1 && opcode !== 2 && opcode !== 8 && opcode !== 9 && opcode !== 10) {
    return { complete: false, valid: false, reason: 'opcode_invalid' };
  }
  if (available < headerLen + payloadLen) { return { complete: false, valid: true, reason: 'incomplete' }; }
  const payload: Uint8Array = new Uint8Array(payloadLen);
  for (let i = 0; i < payloadLen; i++) { payload[i] = bytes[offset + headerLen + i]; }
  return {
    complete: true,
    valid: true,
    reason: 'ok',
    frame: { fin: fin, opcode: opcode, payload: payload, consumed: headerLen + payloadLen }
  };
}

/** 关闭帧 payload：2 字节大端 close code。 */
export function closeFramePayload(code: number): Uint8Array {
  const out: Uint8Array = new Uint8Array(2);
  out[0] = (code >> 8) & 0xff;
  out[1] = code & 0xff;
  return out;
}

export interface WsCloseInfo {
  code: number;
  reason: string;
}

/** 解析服务端 close 帧 payload（空 payload 视为 1005，无原因）。 */
export function parseCloseFramePayload(payload: Uint8Array): WsCloseInfo {
  if (payload.length < 2) { return { code: 1005, reason: '' }; }
  const code: number = (payload[0] << 8) | payload[1];
  let reason: string = '';
  if (payload.length > 2) {
    try { reason = utf8Decode(payload.slice(2)); } catch (e) { reason = ''; }
  }
  return { code: code, reason: reason };
}

/**
 * 对端证书原始数据归一为 DER 字节。socket.getRemoteCertificate 返回 EncodingBlob：
 * FORMAT_DER=0 直接使用；FORMAT_PEM=1 去头尾/空白后 base64 解码；其它/失败返回空数组
 * （空数组的 SHA-256 必然不等于任何合法 pin → 上层 fail-closed）。
 */
export function certificateDerFromRaw(raw: Uint8Array, encodingFormat: number): Uint8Array {
  if (encodingFormat === 0) { return raw; }
  if (encodingFormat !== 1) { return new Uint8Array(0); }
  try {
    let text: string = utf8Decode(raw);
    text = text.split('-----BEGIN CERTIFICATE-----').join('').split('-----END CERTIFICATE-----').join('');
    let compact: string = '';
    for (let i = 0; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (ch.charCodeAt(0) > 0x20) { compact += ch; }
    }
    if (compact.length === 0) { return new Uint8Array(0); }
    return base64Decode(compact, false);
  } catch (e) {
    return new Uint8Array(0);
  }
}

/** 字节拼接（客户端收包缓冲用；空输入安全返回副本）。 */
export function concatUint8(a: Uint8Array, b: Uint8Array): Uint8Array {
  return concatBytes(a, b);
}
