export declare const ICE_UFRAG_MIN_LENGTH = 16;
export declare const ICE_PWD_MIN_LENGTH = 16;
/** RFC 5389 MESSAGE-INTEGRITY = HMAC-SHA1（20B）。 */
export declare const MESSAGE_INTEGRITY_BYTES = 20;
export interface IceCredentials {
    readonly ufrag: string;
    readonly pwd: string;
}
/** 随机凭据对（可注入随机源；生产 random 默认 Math.random 之上由 Bridge 注入）。 */
export declare function newIceCredentials(random?: () => number): IceCredentials;
/** MESSAGE-INTEGRITY 计算（HMAC-SHA1(icePwd, bytes)，20B 原始输出）。 */
export declare function computeProbeHmac(icePwd: string, bytes: Uint8Array): Buffer;
export interface IceVerifyInput {
    readonly gen: number;
    readonly ufrag: string;
    readonly pwd: string;
    /** 探测报文字节（HMAC 计算对象）。 */
    readonly body: Uint8Array;
    /** 报文声称携带的 MESSAGE-INTEGRITY（20B）。 */
    readonly hmac: Uint8Array;
}
export type IceVerifyResult = {
    readonly ok: true;
} | {
    readonly ok: false;
    readonly reason: 'gen_stale' | 'cred_mismatch' | 'hmac_mismatch';
};
/**
 * 单槽凭据权威：只保留当前 gen 的凭据。新 gen 签发即作废旧 gen（防回放红线）；
 * 校验三步：gen 匹配 → ufrag/pwd 匹配 → HMAC 匹配。
 */
export declare class IceCredentialAuthority {
    private currentGen;
    private current?;
    private readonly random;
    constructor(random?: () => number);
    /** 签发（或轮换）某代凭据；同 gen 幂等返回同一对。 */
    issue(gen: number): IceCredentials;
    get generation(): number;
    /** 当前代凭据（未签发返回 undefined；不外泄给非当前代查询）。 */
    credentialsFor(gen: number): IceCredentials | undefined;
    /** 连通性检查三步校验（阶段 打洞探测入口；此处为 bridge 侧纯逻辑契约）。 */
    verify(input: IceVerifyInput): IceVerifyResult;
}
