/** F1 固定端口（2026-12-22 裁决）：LAN 直连监听默认端口——重启后不变，防火墙规则一次加好永久有效。 */
export declare const DEFAULT_LAN_LISTEN_PORT: number;
export interface BridgeQueueConfig {
    readonly maxFrames: number;
    readonly maxBytes: number;
    readonly ttlMs: number;
}
export interface BridgeConfig {
    readonly profileId?: string;
    readonly instanceFile?: string;
    readonly relayUrl?: string;
    readonly bridgeId?: string;
    readonly bridgeToken?: string;
    readonly maxFrameBytes?: number;
    readonly queue?: Partial<BridgeQueueConfig>;
    readonly heartbeatIntervalMs?: number;
    readonly heartbeatMissLimit?: number;
    readonly connectTimeoutMs?: number;
    readonly authTimeoutMs?: number;
    readonly backoffBaseMs?: number;
    readonly backoffMaxMs?: number;
    readonly backoffJitterRatio?: number;
    readonly discoveryRetryMs?: number;
    readonly discoveryWatchIntervalMs?: number;
    readonly commandPollMs?: number;
    readonly controlRetryMs?: number;
    readonly httpTimeoutMs?: number;
    readonly transportTimeoutMs?: number;
    readonly gatewayUnhealthyLimit?: number;
    readonly gatewayRetryMs?: number;
    readonly commandTtlMs?: number;
    readonly version?: string;
    readonly lanEnable?: boolean;
    /** F1 固定端口：config.json `lanPort` 字段（lanListenPort 的别名，裁决口径）；显式 0 = 系统分配。 */
    readonly lanPort?: number;
    readonly lanListenPort?: number;
    readonly lanAdvertiseIps?: readonly string[];
    readonly lanAdvertiseIntervalMs?: number;
    readonly lanIdleTimeoutMs?: number;
    readonly lanCertDir?: string;
    /** A 根修（2026-12-23 裁定）：前期裁定 注册表快照落盘路径；缺省 = lanCertDir/device-registry.json。 */
    readonly registryStatePath?: string;
    /** STUN 服务器主机（空 = 不探测、不发 srflx 候选；env DSH_MOBILE_STUN_HOST）。 */
    readonly stunHost?: string;
    readonly stunPort?: number;
    /** 打洞候选开关（stunHost 非空且本项 true 才发 srflx；env DSH_MOBILE_HOLEPUNCH_ENABLE）。 */
    readonly holepunchEnable?: boolean;
    readonly stunProbeTimeoutMs?: number;
    /**
     * R9-04 方案 D：显式端口映射开关（外部 62308/TCP → bridge 监听端口，静态映射/路由器配置）。
     * 仅当本项 true 时才用 relay 回传的 observedPublicIp 生成 srflx 候选（公网 IP + 62308）；
     * 缺省 false = 不广告 srflx、回退 RELAY。env DSH_MOBILE_PORT_MAPPING_ENABLE=1 开启。
     */
    readonly portMappingEnable?: boolean;
    /** I-01 显式三码下发开关（默认 false；env DSH_MOBILE_SESSION_ERROR_CODES_ENABLE 显式开启）。 */
    readonly sessionErrorCodesEnable?: boolean;
}
export interface ResolvedBridgeConfig {
    readonly profileId: string;
    readonly instanceFile: string;
    readonly relayUrl: string;
    readonly bridgeId: string;
    readonly bridgeToken: string;
    readonly maxFrameBytes: number;
    readonly queue: BridgeQueueConfig;
    readonly heartbeatIntervalMs: number;
    readonly heartbeatMissLimit: number;
    readonly connectTimeoutMs: number;
    readonly authTimeoutMs: number;
    readonly backoffBaseMs: number;
    readonly backoffMaxMs: number;
    readonly backoffJitterRatio: number;
    readonly discoveryRetryMs: number;
    readonly discoveryWatchIntervalMs: number;
    readonly commandPollMs: number;
    readonly controlRetryMs: number;
    readonly httpTimeoutMs: number;
    readonly transportTimeoutMs: number;
    readonly gatewayUnhealthyLimit: number;
    readonly gatewayRetryMs: number;
    readonly commandTtlMs: number;
    readonly version: string;
    readonly lanEnable: boolean;
    readonly lanListenPort: number;
    readonly lanAdvertiseIps: readonly string[];
    readonly lanAdvertiseIntervalMs: number;
    readonly lanIdleTimeoutMs: number;
    readonly lanCertDir: string;
    readonly registryStatePath: string;
    readonly stunHost: string;
    readonly stunPort: number;
    readonly holepunchEnable: boolean;
    readonly stunProbeTimeoutMs: number;
    readonly portMappingEnable: boolean;
    readonly sessionErrorCodesEnable: boolean;
}
export declare function defaultInstanceFile(profileId: string, env?: NodeJS.ProcessEnv): string;
/**
 * Persisted self-signed LAN cert dir (fingerprint must survive restarts so the
 * phone-side hostFp pin stays valid). Mirrors defaultInstanceFile's base logic
 * under a bridge-owned data dir.
 */
export declare function defaultLanCertDir(profileId: string, env?: NodeJS.ProcessEnv): string;
export declare function resolveBridgeConfig(config?: BridgeConfig, env?: NodeJS.ProcessEnv): ResolvedBridgeConfig;
/** Load JSON config (if provided) and apply environment overrides. */
export declare function loadBridgeConfig(filePath?: string, env?: NodeJS.ProcessEnv): ResolvedBridgeConfig;
