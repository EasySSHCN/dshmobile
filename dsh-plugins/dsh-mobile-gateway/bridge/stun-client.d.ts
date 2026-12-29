import { type StunAddress } from './stun-message.js';
export interface StunProbeOptions {
    readonly timeoutMs?: number;
    /** 事务 ID 随机源（可注入；默认 crypto.randomBytes）。 */
    readonly random?: (count: number) => Uint8Array;
}
export type StunProbeResult = {
    readonly ok: true;
    readonly mapped: StunAddress;
} | {
    readonly ok: false;
    readonly reason: string;
};
/**
 * 一次 Binding 交换：发送请求 → 等待同事务 ID 响应（其它来源的报文一律忽略）。
 * 成功返回 NAT 出口映射地址（STUN 服务器视角的对端地址/端口）。
 */
export declare function probeStunMappedAddress(host: string, port: number, options?: StunProbeOptions): Promise<StunProbeResult>;
/** STUN 探测响应解析（XOR 主 + MAPPED 兜底；导出供 holepunch-probe 常驻面复用）。 */
export declare function parseProbeResponse(bytes: Buffer, txnId: Uint8Array): StunProbeResult | undefined;
