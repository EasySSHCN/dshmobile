export interface StunServerOptions {
    /** 绑定端口（0 = 系统分配）。 */
    readonly bindPort?: number;
    /** 绑定地址（默认 0.0.0.0；IPv6 需显式 '::' 与 ipv6Only 配套）。 */
    readonly bindHost?: string;
    readonly log?: (entry: {
        readonly event: string;
        readonly result: string;
    }) => void;
}
export declare class StunServer {
    private socket?;
    private portValue;
    get port(): number;
    get running(): boolean;
    start(options?: StunServerOptions): Promise<void>;
    stop(): Promise<void>;
    private handleDatagram;
}
