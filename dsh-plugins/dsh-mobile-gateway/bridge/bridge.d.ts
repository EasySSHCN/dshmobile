import { type BridgeConfig, type ResolvedBridgeConfig } from './config.js';
import { type BridgeLogSink } from './logger.js';
import { IceCredentialAuthority } from './holepunch.js';
import { type HolepunchProbeHandle } from './holepunch-probe.js';
import { RegistryPersistence } from './registry-store.js';
import { type BridgeErrorFrame, type SystemProbe } from './types.js';
export interface BridgeDeps {
    readonly log?: BridgeLogSink;
    readonly probe?: SystemProbe;
    readonly now?: () => number;
    readonly random?: () => number;
    /** 打洞探测面注入点（测试桩；缺省 = 常驻 UDP HolepunchProbeServer，探测+M-I 校验同 socket）。 */
    readonly holepunchProbe?: HolepunchProbeHandle;
    /** 凭据权威注入点（测试桩；缺省新建，与探测面共享同一实例）。 */
    readonly iceAuthority?: IceCredentialAuthority;
    /** 注册表持久化注入点（测试桩；缺省 = config.registryStatePath 原子快照文件）。 */
    readonly registryPersistence?: RegistryPersistence;
}
export declare function shortHash(value: string): string;
/** Relay URL from config plus the fixed bridge WSS route. */
export declare function bridgeWsUrl(relayUrl: string): string;
export declare function computeBackoffDelay(attempt: number, baseMs: number, maxMs: number, jitterRatio: number, rng?: () => number): number;
/**
 * Local Windows bridge skeleton:
 *  - discovers and four-way validates the gateway instance file;
 *  - keeps an outbound WSS connection to the relay;
 *  - forwards outer ciphertext frames byte-for-byte to the loopback gateway;
 *  - retries pairing offers and device register/revoke commands until acked.
 */
export declare class Bridge {
    readonly config: ResolvedBridgeConfig;
    private readonly log;
    private readonly probe;
    private readonly now;
    private readonly random;
    private readonly holepunchProbe;
    private readonly pendingControls;
    private readonly completedCommands;
    private readonly wakeResolvers;
    private running;
    private stopping;
    private loopPromise;
    private activeSession;
    private attempts;
    private lastGatewayIdentity;
    private lanListener?;
    private lanAdvertiseTimer?;
    private lanGeneration;
    private readonly iceAuthority;
    private readonly registryPersistence;
    /** 已按当前 gateway 实例回载过快照（同实例不重复水合；实例变更重置）。 */
    private registryHydratedFor;
    constructor(config?: BridgeConfig, deps?: BridgeDeps);
    get online(): boolean;
    /** LAN direct listener port (0 = not listening). */
    get lanPort(): number;
    /** Serving certificate SHA-256 fingerprint (hostFp pin input for the phone). */
    get lanCertificateFingerprint(): string | undefined;
    get connectionAttempts(): number;
    start(): Promise<void>;
    stop(): Promise<void>;
    /**
     * Start the LAN direct-connection listener (design doc §5). The 设计项 device
     * registry copy is fed from gateway device.register/revoke commands; the
     * gateway client provider rides the current authenticated relay session so
     * loopback forwarding is only possible while a gateway session exists.
     */
    private startLanListener;
    /**
     * Broadcast one `t:"lan"` lan_offer frame per candidate IP over the relay
     * signalling channel (设计项: relay whitelist +1; relay does not parse the
     * payload). gen increments per tick; phone accepts only the newest gen.
     */
    private advertiseLanCandidates;
    /**
     * 直连方案 方案 D：用 relay 在 bridge.welcome 回传的 observedPublicIp 构造 srflx
     * 候选（公网 IP + 62308，priority 低于 host）并广播进 lan_offer。
     * 守卫：只在当前已认证会话/generation 上广告；缺观测值或未开端口映射开关时不广告。
     */
    private advertiseObservedSrflxCandidate;
    private advertiseSrflxCandidate;
    private wakeAll;
    private wait;
    private runLoop;
    /**
     * The gateway's BridgeCommandQueue numbers commands per process and resets
     * `seq` to 1 on restart. Remember which gateway instance owns the current seq
     * space and drop all per-seq dedupe/pending state when that instance changes,
     * before any session is created for the new gateway. A relay reconnect to the
     * same gateway keeps both maps so completed commands are not replayed and
     * unacknowledged pending commands keep retrying.
     */
    private applyGatewayIdentity;
    /** 加固：device.register/revoke 水合后原子落盘快照（失败仅日志，不影响信令主链）。 */
    private persistRegistrySnapshot;
    private waitForDiscovery;
    private createSession;
    private runSession;
    private establishSession;
    private startSessionTimers;
    private endSession;
    private heartbeat;
    private extractFrameMeta;
    private onRelayMessage;
    private handleRelayError;
    private handleRelayAck;
    private addPending;
    private markCompleted;
    private sendControl;
    private processPendingControls;
    private ackAndComplete;
    private pollCommands;
    private checkDiscovery;
    private waitForQueue;
    private sendRawRelayFrame;
    /**
     * Send a gateway-produced frame to the relay. Outer frames with an explicit
     * `to`/pairingId are forwarded as-is; route-less reconnect frames (`hs`/`ctrl`)
     * are wrapped in a relay `bridge.route` envelope using the target of the
     * request that produced them, and the relay forwards `frame` unchanged.
     */
    private sendGatewayFrame;
    private queueWorker;
}
export type { BridgeErrorFrame };
