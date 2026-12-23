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
export declare const STUN_MAGIC_COOKIE = 554870765;
export declare const STUN_MESSAGE_TYPE_BINDING_REQUEST = 1;
export declare const STUN_MESSAGE_TYPE_BINDING_RESPONSE = 257;
export declare const STUN_MESSAGE_TYPE_BINDING_ERROR = 273;
export declare const STUN_ATTR_MAPPED_ADDRESS = 1;
export declare const STUN_ATTR_XOR_MAPPED_ADDRESS = 32;
export declare const STUN_ATTR_ERROR_CODE = 9;
/** 0.3.0 阶段 打洞探测接线：USERNAME（0x0006）+ MESSAGE-INTEGRITY（0x0008，HMAC-SHA1 20B）。 */
export declare const STUN_ATTR_USERNAME = 6;
export declare const STUN_ATTR_MESSAGE_INTEGRITY = 8;
/** MESSAGE-INTEGRITY 值体长度（RFC 5389 §15.4 HMAC-SHA1 = 20B；与 holepunch.MESSAGE_INTEGRITY_BYTES 同值）。 */
export declare const STUN_MESSAGE_INTEGRITY_BYTES = 20;
export declare const STUN_HEADER_BYTES = 20;
export declare const STUN_TRANSACTION_ID_BYTES = 12;
export interface StunAddress {
    readonly family: 'ipv4' | 'ipv6';
    readonly addr: string;
    readonly port: number;
}
/** Binding Request 编码：20B 头（type 0x0001、length 0、magic cookie、96-bit 事务 ID）。 */
export declare function buildStunBindingRequest(txnId: Uint8Array | readonly number[]): Buffer;
/** 96-bit 事务 ID（可注入随机源；bridge 生产用 crypto.randomBytes）。 */
export declare function newTransactionId(random?: (count: number) => Uint8Array): Uint8Array;
/** 地址字符串 → bytes（失败返回 undefined，调用方拒发）。 */
export declare function stunAddressToBytes(family: 'ipv4' | 'ipv6', addr: string): Uint8Array | undefined;
/** XOR-MAPPED-ADDRESS 属性值体编码（RFC 5389 §15.2；与手机侧 decodeXorMapped 逆运算）。 */
export declare function encodeXorMappedValue(family: 'ipv4' | 'ipv6', addr: string, port: number, txnId: Uint8Array): Buffer | undefined;
/**
 * Binding 成功响应编码：XOR-MAPPED-ADDRESS 为主 + MAPPED-ADDRESS 兜底（手机侧
 * decodeXorMapped 优先、decodeMapped 回退，两者都带以对齐契约并利于诊断）。
 * 任一地址编码失败 → undefined（不产半截响应）。
 */
export declare function buildStunBindingResponse(txnId: Uint8Array, family: 'ipv4' | 'ipv6', addr: string, port: number): Buffer | undefined;
/** Binding 错误响应编码（code 取百位数字；如 400）。 */
export declare function buildStunBindingErrorResponse(txnId: Uint8Array, code: number, reason: string): Buffer;
export type StunRequestParse = {
    readonly ok: true;
    readonly txnId: Uint8Array;
} | {
    readonly ok: false;
    readonly reason: 'short_message' | 'type_invalid' | 'cookie_mismatch' | 'length_invalid';
};
/** Binding Request 解析（服务端入口；非法请求一律拒，不回显内容）。 */
export declare function parseStunBindingRequest(bytes: Uint8Array): StunRequestParse;
export type StunAuthRequestParse = {
    readonly ok: true;
    readonly txnId: Uint8Array;
    /** USERNAME 规范形 ufrag:ufrag 的左段（bridge 签发的 ufrag；阶段 手机侧 probeUsername 契约）。 */
    readonly ufrag: string;
    /** M-I 摘要覆盖的前缀字节（20B 头[长度含 M-I] + USERNAME 属性含对齐填充），= HMAC 输入。 */
    readonly prefix: Uint8Array;
    /** 报文声称携带的 MESSAGE-INTEGRITY（20B）。 */
    readonly hmac: Uint8Array;
} | {
    readonly ok: false;
    readonly reason: 'short_message' | 'type_invalid' | 'cookie_mismatch' | 'length_invalid' | 'username_missing' | 'username_invalid' | 'integrity_missing';
};
/**
 * 打洞探测 Binding Request 解析（bridge 侧 M-I 校验入口；与手机侧
 * buildStunBindingRequestAuth 逐字节同口径）：头四重校验（复用 parseStunBindingRequest）
 * → 扫属性取 USERNAME(ufrag:ufrag) 与 MESSAGE-INTEGRITY →
 * prefix = 头(0..M-I 属性头之前) + USERNAME 属性，hmac = M-I 值体 20B。
 * 缺 USERNAME / 缺 M-I / M-I 长度非 20 一律拒（不产半截校验输入）。
 */
export declare function parseStunAuthBindingRequest(bytes: Uint8Array): StunAuthRequestParse;
