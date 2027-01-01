import { GatewayHttpClient } from './gateway.js';
import type { RegistryEntry } from './registry-store.js';
import type { LanCertMaterial } from './lan-cert.js';
import type { GatewayCommand } from './types.js';
import { type BridgeLogSink } from './logger.js';
export declare const LAN_DIRECT_ALLOWED_FRAME_TYPES: readonly string[];
export declare const LAN_HANDSHAKE_TIMEOUT_MS = 10000;
export declare const LAN_IDLE_TIMEOUT_MS = 120000;
export declare const LAN_HEARTBEAT_INTERVAL_MS = 25000;
export declare const LAN_HEARTBEAT_MISS_LIMIT = 2;
/**
 * Relay token hash — byte-for-byte aligned with relay/src/crypto.ts
 * hashRelayToken (base64url(SHA-256("dsh-mobile/v1|relay-token|" || raw))).
 * design-approved minimal copy (no SQLite, no relay imports).
 */
export declare function hashRelayToken(token: string): {
    readonly ok: true;
    readonly hash: string;
} | {
    readonly ok: false;
};
export declare function safeEqualStrings(a: string, b: string): boolean;
/** design-approved: bridge-local copy of the relay device registry (deviceId -> tokenHash). */
export declare class LanDeviceRegistry {
    private readonly devices;
    register(deviceId: string, tokenHash: string): void;
    revoke(deviceId: string): void;
    get(deviceId: string): string | undefined;
    get size(): number;
    clear(): void;
    /** A 根修：条目导出（落盘持久化输入；注册表副本本身就是 gateway 命令的镜像）。 */
    entries(): RegistryEntry[];
}
export interface LanListenerOptions {
    readonly cert: LanCertMaterial;
    readonly bindHost?: string;
    readonly bindPort?: number;
    readonly maxFrameBytes?: number;
    readonly handshakeTimeoutMs?: number;
    readonly idleTimeoutMs?: number;
    readonly heartbeatIntervalMs?: number;
    readonly heartbeatMissLimit?: number;
    readonly log?: BridgeLogSink;
    readonly now?: () => number;
    /** I-01 显式三码开关（默认 false；关闭时保持旧行为）。 */
    readonly sessionErrorCodesEnable?: boolean;
}
export interface LanListenerDeps {
    /** Current authenticated relay-session gateway client (loopback). */
    readonly gatewayProvider: () => GatewayHttpClient | undefined;
    /** Called when a device connection reaches the authenticated state. */
    readonly onDeviceAuthenticated?: (deviceId: string, connectionId: string) => void;
    /** I-01: gateway HTTP unauthorized while forwarding an authenticated connection. */
    readonly onGatewayUnauthorized?: () => void;
    /** I-01 M-1：桥侧 gateway_restarted 通知周期号（新认证连接据此补发一次，不被全局闸门吞掉）。 */
    readonly currentGatewayRestartEpoch?: () => number;
}
/**
 * LAN direct-connection listener. Owns one HTTPS+WebSocketServer; after
 * design-approved local authentication each connection is treated as "a device connection
 * from the relay" and forwarded byte-for-byte to the loopback gateway.
 */
export declare class LanListener {
    private readonly cert;
    private readonly bindHost;
    private readonly bindPort;
    private readonly maxFrameBytes;
    private readonly handshakeTimeoutMs;
    private readonly idleTimeoutMs;
    private readonly heartbeatIntervalMs;
    private readonly heartbeatMissLimit;
    private readonly log;
    private readonly now;
    private readonly deps;
    private readonly sessionErrorCodesEnable;
    private readonly registry;
    private readonly connections;
    private httpsServer?;
    private wss?;
    private heartbeatTimer?;
    private idleTimer?;
    private stopping;
    private boundPort;
    private tcpAcceptCount;
    private tlsHandshakeOkCount;
    private tlsHandshakeFailCount;
    constructor(options: LanListenerOptions, deps: LanListenerDeps);
    get port(): number;
    /** Number of devices in the design-approved registry copy (advertise guard input). */
    get deviceRegistrySize(): number;
    /** SHA-256 hex of the serving certificate DER (phone-side hostFp pin input). */
    get certificateFingerprint(): string;
    get authenticatedDeviceCount(): number;
    start(): Promise<void>;
    stop(): Promise<void>;
    /** Drop the whole design-approved registry copy (gateway instance changed). */
    clearRegistry(): void;
    /** A 根修（2026-12-23 裁定）：注册表快照导出（落盘持久化输入）。 */
    registryEntries(): readonly RegistryEntry[];
    /** A 根修：注册表快照回载（bridge 启动发现同 gateway 实例时水合；条目已在落盘侧校验形状）。 */
    loadRegistryEntries(entries: readonly RegistryEntry[]): number;
    /** Sync the design-approved registry copy from gateway-issued device commands. */
    applyCommand(command: GatewayCommand): 'registered' | 'revoked' | 'ignored';
    private onConnection;
    private heartbeatAll;
    private enforceIdle;
    private closeConnection;
    private rejectAndClose;
    private onMessage;
    /** design-approved: relay device-branch hello validation, local against the hash copy. */
    private authenticate;
    /**
     * M2 收口：hs/ctrl 逐连接串行队列（参照 relay BoundedFrameQueue 先例的
     * FIFO 语义；hs 三步顺序依赖不可并发，ctrl 与 hs 同链串行防止 hs 乱序竞态）；
     * e2e 为数据面，保持并发（不进串行链）。
     */
    private onApplicationFrame;
    private forwardApplicationFrame;
    /** I-01：仅向已认证（且 deviceId 合法）的 LAN 连接发固定 gateway_restarted；同连接同周期去重。 */
    notifyGatewayRestarted(epoch?: number): number;
    /** I-01：固定三码 error 帧，直接发到已认证 LAN 连接；不含任何会话/实例/标识信息。 */
    private sendSessionError;
    private sendError;
}
