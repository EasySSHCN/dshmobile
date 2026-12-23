/**
 * StunClientLogic：0.3.0 阶段 手机侧 STUN 客户端（RFC 5389 最小实现，纯逻辑、Kit-free、主机可复算）。
 *
 * 决策依据：`docs/设计评审-跨网打洞-0.3.0-20261222.md` 设计项（自研 STUN 客户端 + gz relay 同机自建 STUN；
 * 公共 STUN 默认关）。任务书口径：
 *  - ①Binding Request/Response + XOR-MAPPED-ADDRESS（MAPPED-ADDRESS 兜底解析）；
 *  - ②STUN 服务器地址可注入（本文件只出编解码与编排，UDP socket 真实传输由上层注入；
 *    服务端部署属 阶段 bridge 侧范围，本文件不含）；
 *  - ③与 srflx 候选采集贯通：解析结果直接映射为 LanCandidate（type:"srflx"，LanTransportLogic 既有
 *    校验/队列/状态机复用，零新增路径）。
 * 0.3.0 阶段 HMAC 接线（与 bridge holepunch.ts 契约对齐，只补缺口不改语义）：
 *  - 探测 Request 可携带 USERNAME（ufrag:ufrag）+ MESSAGE-INTEGRITY（HMAC-SHA1(pwd)，RFC 5389
 *    §15.4：摘要覆盖"长度字段已含 M-I 的报文前缀"）；不带凭据时维持一期零属性裸请求（零回归）；
 *  - iceUfrag/icePwd 随凭据填实进 srflx 候选（经 LanTransportLogic 既有校验透传）；
 *  - 响应 MESSAGE-INTEGRITY 校验：bridge STUN 服务端响应不带 M-I（契约）→ 缺席=放行，
 *    在场但校验失败=拒收（防伪造响应）；
 *  - HMAC-SHA1 为 RFC 3174/2104 纯逻辑实现（本文件保持零 import、零 Kit，主机可复算）。
 * 红线：不产 relay 式候选（阶段）；本文件不 import 任何 Kit（真机 UDP socket 由调用方注入 transport）。
 * R9-03 纠偏（2026-12-23 项目组 裁定）：候选生成只在 PC bridge 侧，手机不做主动 STUN 探测；
 * 本文件不接入产品调用链（保留为 阶段 纯逻辑资产与主机测试对象）。
 */

/** STUN 协议常量（RFC 5389）。 */
export const STUN_MAGIC_COOKIE: number = 0x2112a7ed;
export const STUN_MESSAGE_TYPE_BINDING_REQUEST: number = 0x0001;
export const STUN_MESSAGE_TYPE_BINDING_RESPONSE: number = 0x0101;
export const STUN_MESSAGE_TYPE_BINDING_ERROR: number = 0x0111;
export const STUN_ATTR_XOR_MAPPED_ADDRESS: number = 0x0020;
export const STUN_ATTR_MAPPED_ADDRESS: number = 0x0001;
export const STUN_ATTR_ERROR_CODE: number = 0x0009;
/** 0.3.0 阶段 打洞探测接线：USERNAME（0x0006）+ MESSAGE-INTEGRITY（0x0008，HMAC-SHA1）。 */
export const STUN_ATTR_USERNAME: number = 0x0006;
export const STUN_ATTR_MESSAGE_INTEGRITY: number = 0x0008;
export const STUN_HEADER_BYTES: number = 20;
export const STUN_TRANSACTION_ID_BYTES: number = 12;
/** MESSAGE-INTEGRITY 摘要长度（HMAC-SHA1 输出 20B）。 */
export const MESSAGE_INTEGRITY_BYTES: number = 20;

/** 服务器地址注入形态（可注入：host/port 由调用方配置，默认 gz relay 同机自建端口占位）。 */
export interface StunServerEndpoint {
  host: string;
  port: number;
}

/** STUN 服务器默认占位（gz relay 同机自建；实际地址走配置注入，本常量仅兜底标识用）。 */
export const STUN_SERVER_DEFAULT_ENDPOINT: StunServerEndpoint = { host: 'gz.trae.show', port: 3478 };

export interface StunMappedAddress {
  family: string;
  addr: string;
  port: number;
}

export interface StunBindingResult {
  ok: boolean;
  reason: string;
  mapped?: StunMappedAddress;
  /** 收到的消息类型（0x0101 成功 / 0x0111 错误；失败时供诊断）。 */
  messageType?: number;
  /** 错误响应的 code（如 400/401/420；仅 error 响应有值）。 */
  errorCode?: number;
}

export interface StunTransport {
  /** 发送一次 Binding Request 并等待响应字节（超时/网络错由实现 reject；主机注入桩）。 */
  exchange: (requestBytes: number[], server: StunServerEndpoint, timeoutMs: number) => Promise<number[]>;
}

// ---------------------------------------------------------------------------
// Request 编码
// ---------------------------------------------------------------------------

/** 可注入随机源的 96-bit 事务 ID（主机用确定性桩复算；真机由调用方注入安全随机）。 */
export function newTransactionId(rand: () => number): number[] {
  const out: number[] = [];
  for (let i = 0; i < STUN_TRANSACTION_ID_BYTES; i++) {
    const r: number = rand();
    // rand 约定返回 [0,1) 浮点或整数均可：浮点取小数部分放大；整数取 256 模。
    let b: number;
    if (typeof r === 'number' && r >= 0 && r < 1) { b = Math.floor(r * 256); }
    else { b = Math.abs(Math.floor(r)) % 256; }
    out.push(b & 0xff);
  }
  return out;
}

/** Binding Request 编码：20 字节（type 0x0001 + length 0 + magic cookie + txnId）。 */
export function buildStunBindingRequest(txnId: number[]): number[] {
  const bytes: number[] = [];
  bytes.push((STUN_MESSAGE_TYPE_BINDING_REQUEST >> 8) & 0xff, STUN_MESSAGE_TYPE_BINDING_REQUEST & 0xff);
  bytes.push(0x00, 0x00);
  bytes.push((STUN_MAGIC_COOKIE >>> 24) & 0xff, (STUN_MAGIC_COOKIE >> 16) & 0xff,
    (STUN_MAGIC_COOKIE >> 8) & 0xff, STUN_MAGIC_COOKIE & 0xff);
  const id: number[] = txnId !== undefined && txnId !== null ? txnId : [];
  for (let i = 0; i < STUN_TRANSACTION_ID_BYTES; i++) {
    bytes.push(typeof id[i] === 'number' ? (id[i] & 0xff) : 0);
  }
  return bytes;
}

// ---------------------------------------------------------------------------
// Response 解码
// ---------------------------------------------------------------------------

function u16(bytes: number[], off: number): number {
  return ((bytes[off] & 0xff) << 8) | (bytes[off + 1] & 0xff);
}

function u32(bytes: number[], off: number): number {
  return ((u16(bytes, off) << 16) | u16(bytes, off + 2)) >>> 0;
}

function isTxnIdMatch(bytes: number[], txnId: number[]): boolean {
  for (let i = 0; i < STUN_TRANSACTION_ID_BYTES; i++) {
    if ((bytes[8 + i] & 0xff) !== (txnId[i] & 0xff)) { return false; }
  }
  return true;
}

/** XOR-MAPPED-ADDRESS 值体解码（v4：8B 值体；v6：20B 值体，地址与 cookie+txnId 异或）。 */
function decodeXorMapped(value: number[], txnId: number[]): StunMappedAddress | undefined {
  if (value.length < 8) { return undefined; }
  const family: number = value[1];
  const port: number = (u16(value, 2) ^ (STUN_MAGIC_COOKIE >>> 16)) & 0xffff;
  if (family === 0x01) {
    if (value.length < 8) { return undefined; }
    const a: number[] = [];
    for (let i = 0; i < 4; i++) {
      a.push((value[4 + i] ^ ((STUN_MAGIC_COOKIE >>> (24 - i * 8)) & 0xff)) & 0xff);
    }
    return { family: 'ipv4', addr: a.join('.'), port: port };
  }
  if (family === 0x02) {
    if (value.length < 20) { return undefined; }
    const groups: string[] = [];
    for (let g = 0; g < 8; g++) {
      let v: number = 0;
      for (let i = 0; i < 2; i++) {
        const raw: number = value[4 + g * 2 + i];
        // v6 地址 XOR(cookie(4B) || txnId(12B))（RFC 5389 §15.2）：地址字节序号 abs=g*2+i，
        // 前 4 字节键=magic cookie 对应字节，其后键=事务 ID 对应字节。
        const abs: number = g * 2 + i;
        let key: number;
        if (abs < 4) {
          key = (STUN_MAGIC_COOKIE >>> (24 - abs * 8)) & 0xff;
        } else {
          key = txnId[abs - 4] & 0xff;
        }
        v |= ((raw ^ key) & 0xff) << (8 * (1 - i));
      }
      groups.push(hexGroup(v));
    }
    return { family: 'ipv6', addr: groups.join(':'), port: port };
  }
  return undefined;
}

function hexGroup(v: number): string {
  const s: string = (v & 0xffff).toString(16);
  let out: string = s;
  while (out.length < 4) { out = '0' + out; }
  return out;
}

/** MAPPED-ADDRESS 值体解码（非 XOR 兜底；v4/v6）。 */
function decodeMapped(value: number[]): StunMappedAddress | undefined {
  if (value.length < 8) { return undefined; }
  const family: number = value[1];
  const port: number = u16(value, 2);
  if (family === 0x01 && value.length >= 8) {
    const a: number[] = [value[4], value[5], value[6], value[7]];
    return { family: 'ipv4', addr: a.join('.'), port: port };
  }
  if (family === 0x02 && value.length >= 20) {
    const groups: string[] = [];
    for (let g = 0; g < 8; g++) {
      groups.push(hexGroup((value[4 + g * 2] << 8) | value[5 + g * 2]));
    }
    return { family: 'ipv6', addr: groups.join(':'), port: port };
  }
  return undefined;
}

/**
 * Binding Response 解码（最小实现）：
 *  - 校验头（长度/magic cookie/事务 ID 匹配——事务 ID 不匹配=伪造/陈旧响应，拒收）；
 *  - 遍历 TLV：优先 XOR-MAPPED-ADDRESS，缺省回退 MAPPED-ADDRESS；未知属性跳过；
 *  - 错误响应（0x0111）→ ok=false + errorCode（ERROR-CODE 属性解码）。
 */
export function parseStunBindingResponse(bytes: number[], txnId: number[]): StunBindingResult {
  if (bytes === undefined || bytes === null || bytes.length < STUN_HEADER_BYTES) {
    return { ok: false, reason: 'short_message' };
  }
  const type: number = u16(bytes, 0);
  const length: number = u16(bytes, 2);
  const cookie: number = u32(bytes, 4);
  if (type !== STUN_MESSAGE_TYPE_BINDING_RESPONSE && type !== STUN_MESSAGE_TYPE_BINDING_ERROR) {
    return { ok: false, reason: 'type_invalid', messageType: type };
  }
  if (cookie !== STUN_MAGIC_COOKIE) { return { ok: false, reason: 'cookie_mismatch', messageType: type }; }
  if (!isTxnIdMatch(bytes, txnId !== undefined && txnId !== null ? txnId : [])) {
    return { ok: false, reason: 'txn_mismatch', messageType: type };
  }
  if (STUN_HEADER_BYTES + length > bytes.length) {
    return { ok: false, reason: 'attr_length_overflow', messageType: type };
  }
  if (type === STUN_MESSAGE_TYPE_BINDING_ERROR) {
    let code: number = -1;
    let off: number = STUN_HEADER_BYTES;
    const end: number = STUN_HEADER_BYTES + length;
    while (off + 4 <= end) {
      const attrType: number = u16(bytes, off);
      const attrLen: number = u16(bytes, off + 2);
      if (attrType === STUN_ATTR_ERROR_CODE && attrLen >= 4) {
        code = (bytes[off + 6] & 0x07) * 100 + (bytes[off + 7] & 0xff);
        break;
      }
      off += 4 + attrLen + ((4 - (attrLen % 4)) % 4);
    }
    return { ok: false, reason: code >= 0 ? 'stun_error' : 'error_no_code', messageType: type, errorCode: code };
  }
  let mapped: StunMappedAddress | undefined = undefined;
  let fallback: StunMappedAddress | undefined = undefined;
  let off: number = STUN_HEADER_BYTES;
  const end: number = STUN_HEADER_BYTES + length;
  while (off + 4 <= end) {
    const attrType: number = u16(bytes, off);
    const attrLen: number = u16(bytes, off + 2);
    if (attrLen < 0 || off + 4 + attrLen > end) {
      return { ok: false, reason: 'attr_length_overflow', messageType: type };
    }
    const value: number[] = bytes.slice(off + 4, off + 4 + attrLen);
    if (attrType === STUN_ATTR_XOR_MAPPED_ADDRESS && mapped === undefined) {
      mapped = decodeXorMapped(value, bytes.slice(8, 20));
    } else if (attrType === STUN_ATTR_MAPPED_ADDRESS && fallback === undefined) {
      fallback = decodeMapped(value);
    }
    off += 4 + attrLen + ((4 - (attrLen % 4)) % 4);
  }
  const result: StunMappedAddress | undefined = mapped !== undefined ? mapped : fallback;
  if (result === undefined) { return { ok: false, reason: 'no_mapped_address', messageType: type }; }
  return { ok: true, reason: '', mapped: result, messageType: type };
}

// ---------------------------------------------------------------------------
// ③ 贯通：STUN 结果 → srflx 候选（LanTransportLogic 既有链复用）
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// ②b 0.3.0 阶段 打洞探测 HMAC 接线（与 bridge holepunch.ts 契约对齐）
// ---------------------------------------------------------------------------

/** SHA-1（RFC 3174 纯逻辑；输入/输出 number[]，主机可复算）。 */
function sha1Bytes(msg: number[]): number[] {
  const bitLen: number = msg.length * 8;
  const hi: number = Math.floor(bitLen / 4294967296);
  const lo: number = bitLen >>> 0;
  const padded: number[] = msg.slice();
  padded.push(0x80);
  while (padded.length % 64 !== 56) { padded.push(0); }
  padded.push((hi >>> 24) & 0xff, (hi >>> 16) & 0xff, (hi >>> 8) & 0xff, hi & 0xff,
    (lo >>> 24) & 0xff, (lo >>> 16) & 0xff, (lo >>> 8) & 0xff, lo & 0xff);
  let h0: number = 0x67452301;
  let h1: number = -0x10325477;  // 0xEFCDAB89
  let h2: number = -0x67452302;  // 0x98BADCFE
  let h3: number = 0x10325476;
  let h4: number = -0x3C2D1E10;  // 0xC3D2E1F0
  const w: number[] = [];
  const rol1 = (x: number): number => (((x << 1) | (x >>> 31)) | 0);
  const rol5 = (x: number): number => (((x << 5) | (x >>> 27)) | 0);   // RFC 3174 轮内 a 旋转 5 位
  const rol30 = (x: number): number => (((x << 30) | (x >>> 2)) | 0);  // RFC 3174 轮内 b 旋转 30 位
  for (let base = 0; base < padded.length; base += 64) {
    for (let t = 0; t < 16; t++) {
      w[t] = ((padded[base + t * 4] << 24) | (padded[base + t * 4 + 1] << 16)
        | (padded[base + t * 4 + 2] << 8) | padded[base + t * 4 + 3]) | 0;
    }
    for (let t = 16; t < 80; t++) {
      w[t] = rol1(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16]);
    }
    let a: number = h0;
    let b: number = h1;
    let c: number = h2;
    let d: number = h3;
    let e: number = h4;
    for (let t = 0; t < 80; t++) {
      let f: number;
      let k: number;
      if (t < 20) { f = (b & c) | (~b & d); k = 0x5A827999; }
      else if (t < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1; }
      else if (t < 60) { f = (b & c) | (b & d) | (c & d); k = -0x70E44324; }  // 0x8F1BBCDC
      else { f = b ^ c ^ d; k = -0x359D3E2A; }  // 0xCA62C1D6
      const tmp: number = ((rol5(a) + f + e + k + w[t]) | 0);
      e = d;
      d = c;
      c = rol30(b);
      b = a;
      a = tmp;
    }
    h0 = (h0 + a) | 0;
    h1 = (h1 + b) | 0;
    h2 = (h2 + c) | 0;
    h3 = (h3 + d) | 0;
    h4 = (h4 + e) | 0;
  }
  const out: number[] = [];
  const words: number[] = [h0, h1, h2, h3, h4];
  for (let i = 0; i < 5; i++) {
    out.push((words[i] >>> 24) & 0xff, (words[i] >>> 16) & 0xff, (words[i] >>> 8) & 0xff, words[i] & 0xff);
  }
  return out;
}

/** HMAC-SHA1（RFC 2104；key/message 为字节向量，输出 20B）。 */
export function probeHmacSha1Bytes(key: number[], msg: number[]): number[] {
  const B: number = 64;
  let k: number[] = key.slice();
  if (k.length > B) { k = sha1Bytes(k); }
  while (k.length < B) { k.push(0); }
  const ipad: number[] = [];
  const opad: number[] = [];
  for (let i = 0; i < B; i++) {
    ipad.push(k[i] ^ 0x36);
    opad.push(k[i] ^ 0x5c);
  }
  return sha1Bytes(opad.concat(sha1Bytes(ipad.concat(msg))));
}

/** 字符串 → UTF-8 字节（凭据均为 SAFE 字符集 ASCII 形态）。 */
function utf8Bytes(text: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 0x80) { out.push(code); }
    else if (code < 0x800) { out.push(0xc0 | (code >> 6), 0x80 | (code & 0x3f)); }
    else { out.push(0xe0 | (code >> 12), 0x80 | ((code >> 6) & 0x3f), 0x80 | (code & 0x3f)); }
  }
  return out;
}

/** 探测凭据（bridge 经 lan_offer 下发的 ice_ufrag/ice_pwd）。 */
export interface StunProbeCredentials {
  ufrag: string;
  pwd: string;
}

/** 打洞探测 USERNAME 规范形（bridge 契约：ufrag:ufrag）。 */
export function probeUsername(ufrag: string): string {
  return ufrag + ':' + ufrag;
}

/**
 * 带 USERNAME + MESSAGE-INTEGRITY 的 Binding Request 编码（RFC 5389 §15.4 口径）：
 * 头长度字段含 M-I 属性（24B）；摘要 = HMAC-SHA1(pwd, 报文前缀[头+USERNAME 属性])，
 * 与 bridge IceCredentialAuthority.verify 的 body/hmac 拆分口径逐字节一致。
 */
export function buildStunBindingRequestAuth(txnId: number[], ufrag: string, pwd: string): number[] {
  const usernameBytes: number[] = utf8Bytes(probeUsername(ufrag));
  const usernameAttr: number[] = [(STUN_ATTR_USERNAME >> 8) & 0xff, STUN_ATTR_USERNAME & 0xff,
    (usernameBytes.length >> 8) & 0xff, usernameBytes.length & 0xff].concat(usernameBytes);
  while (usernameAttr.length % 4 !== 0) { usernameAttr.push(0); }
  const totalLen: number = usernameAttr.length + 4 + MESSAGE_INTEGRITY_BYTES;
  const prefix: number[] = [];
  prefix.push((STUN_MESSAGE_TYPE_BINDING_REQUEST >> 8) & 0xff, STUN_MESSAGE_TYPE_BINDING_REQUEST & 0xff);
  prefix.push((totalLen >> 8) & 0xff, totalLen & 0xff);
  prefix.push((STUN_MAGIC_COOKIE >>> 24) & 0xff, (STUN_MAGIC_COOKIE >> 16) & 0xff,
    (STUN_MAGIC_COOKIE >> 8) & 0xff, STUN_MAGIC_COOKIE & 0xff);
  for (let i = 0; i < STUN_TRANSACTION_ID_BYTES; i++) {
    prefix.push(typeof txnId[i] === 'number' ? (txnId[i] & 0xff) : 0);
  }
  for (let i = 0; i < usernameAttr.length; i++) { prefix.push(usernameAttr[i]); }
  const mi: number[] = probeHmacSha1Bytes(utf8Bytes(pwd), prefix);
  return prefix.concat([(STUN_ATTR_MESSAGE_INTEGRITY >> 8) & 0xff, STUN_ATTR_MESSAGE_INTEGRITY & 0xff,
    (MESSAGE_INTEGRITY_BYTES >> 8) & 0xff, MESSAGE_INTEGRITY_BYTES & 0xff], mi);
}

/**
 * 响应 MESSAGE-INTEGRITY 校验：缺 M-I = 'absent'（bridge STUN 服务端契约不带，放行）；
 * 在场且 HMAC-SHA1(pwd, 前缀) 逐字节一致 = 'ok'；不一致 = 'mismatch'（伪造响应拒收）。
 */
export function verifyStunResponseIntegrity(bytes: number[], pwd: string): string {
  if (bytes === undefined || bytes === null || bytes.length < STUN_HEADER_BYTES) { return 'mismatch'; }
  const length: number = u16(bytes, 2);
  const end: number = STUN_HEADER_BYTES + length;
  if (end > bytes.length) { return 'mismatch'; }
  let off: number = STUN_HEADER_BYTES;
  while (off + 4 <= end) {
    const attrType: number = u16(bytes, off);
    const attrLen: number = u16(bytes, off + 2);
    if (attrType === STUN_ATTR_MESSAGE_INTEGRITY) {
      if (attrLen !== MESSAGE_INTEGRITY_BYTES || off + 4 + attrLen > bytes.length) { return 'mismatch'; }
      const expected: number[] = probeHmacSha1Bytes(utf8Bytes(pwd), bytes.slice(0, off));
      for (let i = 0; i < MESSAGE_INTEGRITY_BYTES; i++) {
        if ((bytes[off + 4 + i] & 0xff) !== expected[i]) { return 'mismatch'; }
      }
      return 'ok';
    }
    off += 4 + attrLen + ((4 - (attrLen % 4)) % 4);
  }
  return 'absent';
}

/** 探测凭据形状校验（非空才接线；与 LanTransportLogic ice 字段校验同口径防半截凭据）。 */
export function isUsableProbeCredentials(c: StunProbeCredentials | undefined): boolean {
  if (c === undefined || c === null) { return false; }
  return typeof c.ufrag === 'string' && c.ufrag.length > 0
    && typeof c.pwd === 'string' && c.pwd.length > 0;
}

/** STUN 探测/映射结果（srflxCandidateFromStun / probeSrflxCandidate 统一返回形状；ArkTS 显式接口）。 */
export interface SrflxProbeResult {
  ok: boolean;
  reason: string;
  candidate?: LanCandidateRef;
}

/**
 * 把 STUN Binding 结果映射为 srflx 候选（与 srflx 候选采集贯通）：
 *  - addr/port=XOR-MAPPED-ADDRESS（NAT 出口映射），relatedAddr=本机基址；
 *  - type 恒 "srflx"（relay 式候选不产——阶段 范围红线）；
 *  - priority 显式传入（缺省走 LanTransportLogic 类型兜底 500）；
 *  - iceUfrag/icePwd：可选凭据参数（0.3.0 阶段 接线）——传入非空即填实进候选；缺省维持空串（一期零回归）。
 * 产出候选必须通过 validateLanCandidate（非法 mapped 直接拒，不做半截候选）。
 */
export function srflxCandidateFromStun(
  mapped: StunMappedAddress,
  localAddr: string,
  gen: number,
  ttlMs: number,
  tokenHint: string,
  priority?: number,
  iceUfrag?: string,
  icePwd?: string
): SrflxProbeResult {
  if (mapped === undefined || mapped === null) { return { ok: false, reason: 'mapped_missing' }; }
  if (typeof mapped.addr !== 'string' || mapped.addr.length === 0) { return { ok: false, reason: 'addr_missing' }; }
  if (!Number.isInteger(mapped.port) || mapped.port < 1 || mapped.port > 65535) {
    return { ok: false, reason: 'port_invalid' };
  }
  const candidate: LanCandidateRef = {
    addr: mapped.addr,
    port: mapped.port,
    family: mapped.family === 'ipv6' ? 'ipv6' : 'ipv4',
    type: 'srflx',
    gen: gen,
    ttlMs: ttlMs,
    tokenHint: tokenHint,
    relatedAddr: typeof localAddr === 'string' ? localAddr : '',
    iceUfrag: '',
    icePwd: ''
  };
  if (priority !== undefined && Number.isInteger(priority)) { candidate.priority = priority; }
  // 0.3.0 阶段 HMAC 接线：凭据非空才填实（缺省维持一期空串占位，零回归）。
  if (typeof iceUfrag === 'string' && iceUfrag.length > 0) { candidate.iceUfrag = iceUfrag; }
  if (typeof icePwd === 'string' && icePwd.length > 0) { candidate.icePwd = icePwd; }
  return { ok: true, reason: '', candidate: candidate };
}

/** 最小编排：一次 Binding 交换（transport 注入）→ 解码 → srflx 候选（贯通口）。
 *  0.3.0 阶段 接线：credentials 传入时探测 Request 带 USERNAME+MESSAGE-INTEGRITY
 *  （bridge holepunch 契约），响应 M-I 在场即校验（mismatch 拒收），候选填实凭据；
 *  缺省维持一期裸请求路径（零回归）。 */
export async function probeSrflxCandidate(
  transport: StunTransport,
  server: StunServerEndpoint,
  localAddr: string,
  txnId: number[],
  gen: number,
  ttlMs: number,
  tokenHint: string,
  timeoutMs: number,
  priority?: number,
  credentials?: StunProbeCredentials
): Promise<SrflxProbeResult> {
  if (transport === undefined || transport === null || typeof transport.exchange !== 'function') {
    return { ok: false, reason: 'transport_missing' };
  }
  const withCreds: boolean = isUsableProbeCredentials(credentials);
  const req: number[] = withCreds
    ? buildStunBindingRequestAuth(txnId, credentials!.ufrag, credentials!.pwd)
    : buildStunBindingRequest(txnId);
  let resp: number[];
  try {
    resp = await transport.exchange(req, server, timeoutMs);
  } catch (e) {
    return { ok: false, reason: 'transport_error' };
  }
  const parsed: StunBindingResult = parseStunBindingResponse(resp, txnId);
  if (!parsed.ok || parsed.mapped === undefined) {
    return { ok: false, reason: parsed.reason.length > 0 ? parsed.reason : 'parse_failed' };
  }
  // 响应 M-I 校验：bridge STUN 服务端不带（absent 放行）；在场即校验，伪造响应拒收。
  if (withCreds) {
    const mi: string = verifyStunResponseIntegrity(resp, credentials!.pwd);
    if (mi === 'mismatch') { return { ok: false, reason: 'hmac_mismatch' }; }
  }
  return srflxCandidateFromStun(parsed.mapped, localAddr, gen, ttlMs, tokenHint, priority,
    withCreds ? credentials!.ufrag : undefined, withCreds ? credentials!.pwd : undefined);
}

/** 局部引用别名（不引 LanTransportLogic，保持本文件零依赖可独立复算）。 */
interface LanCandidateRef {
  addr: string;
  port: number;
  family: string;
  type: string;
  gen: number;
  ttlMs: number;
  tokenHint: string;
  priority?: number;
  relatedAddr?: string;
  iceUfrag?: string;
  icePwd?: string;
}
