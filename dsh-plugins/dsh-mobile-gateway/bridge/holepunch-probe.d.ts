import type { IceCredentialAuthority } from './holepunch.js';
import { type StunAddress } from './stun-message.js';
import type { StunProbeResult } from './stun-client.js';
export interface HolepunchProbeServerOptions {
    readonly stunHost: string;
    readonly stunPort: number;
    readonly timeoutMs: number;
    /** 凭据权威（与 Bridge 广告路径同一个实例：广告的凭据即校验的凭据）。 */
    readonly authority: IceCredentialAuthority;
    readonly log?: (entry: {
        readonly event: string;
        readonly result: string;
    }) => void;
    /** 事务 ID 随机源（可注入；默认 crypto.randomBytes）。 */
    readonly random?: (count: number) => Uint8Array;
}
/**
 * 打洞探测面句柄（Bridge 依赖注入形状；测试桩按同形状注入）。
 * start/stop 幂等；probe() 序列化（单 socket 单 outstanding 事务）。
 */
export interface HolepunchProbeHandle {
    start(): Promise<void>;
    stop(): Promise<void>;
    probe(): Promise<StunProbeResult>;
}
export declare class HolepunchProbeServer implements HolepunchProbeHandle {
    private readonly options;
    private socket?;
    private portValue;
    private pending?;
    private timer?;
    private chain;
    constructor(options: HolepunchProbeServerOptions);
    /** 常驻 socket 本地端口（0 = 未启动；测试/诊断用，非候选端口）。 */
    get port(): number;
    get running(): boolean;
    start(): Promise<void>;
    stop(): Promise<void>;
    /**
     * 一次 STUN Binding 探测（复用常驻 socket）。并发调用按序串行
     * （单 socket 单事务；广告 tick 间天然串行，防御性兜底）。
     */
    probe(): Promise<StunProbeResult>;
    private probeOnce;
    private settlePending;
    private handleDatagram;
}
export type { StunAddress };
