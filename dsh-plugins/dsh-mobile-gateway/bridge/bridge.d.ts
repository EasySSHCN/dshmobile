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
    /**
     * lan-flap 根修（2027-01-01）：当前已广播 lan_offer 材料签名（排序后的候选集 +
     * 证书指纹）。gen 只在签名变化或无已认证直连时轮换；签名稳定期间重复广播同代
     * offer 对手机幂等（同 gen 非更新、不触发直连重建），把「每 30s 一次重建」收敛
     * 为「仅广播材料变化/直连丢失时重建」。
     */
    private lanAdvertiseSignature;
    private readonly iceAuthority;
    private readonly registryPersistence;
    /** 已按当前 gateway 实例回载过快照（同实例不重复水合；实例变更重置）。 */
    private registryHydratedFor;
    /** I-01：本 gateway 变更周期是否已向已认证 LAN 连接发过 gateway_restarted（401 与 identity change 并发时幂等）。 */
    private gatewayRestartNotified;
    /** I-01 M-1：gateway_restarted 通知周期号；连接按 epoch 去重，新认证连接在下一周期/当前周期补发。 */
    private gatewayRestartEpoch;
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
     * Start the LAN direct-connection listener (design doc §5). The design-approved device
     * registry copy is fed from gateway device.register/revoke commands; the
     * gateway client provider rides the current authenticated relay session so
     * loopback forwarding is only possible while a gateway session exists.
     */
    private startLanListener;
    /**
     * Broadcast one `t:"lan"` lan_offer frame per candidate IP over the relay
     * signalling channel (design-approved: relay whitelist +1; relay does not parse the
     * payload). Phone accepts only the newest gen.
     *
     * lan-flap 根修（2027-01-01）：gen 不再随 tick 无条件递增。旧实现每 30s ++gen，
     * 手机按「只认最新 gen」逐 tick 重建直连：任何一次 offer 未送达/手机侧刷新即出现
     * ≤60s 无直连空窗（设备侧表现为「电脑端离线」），且 ICE 凭据随 gen 30s 轮换、
     * 打洞映射面频繁作废。现仅当 ①广播材料变化（候选集/端口/证书指纹）或 ②当前无
     * 已认证直连（连接丢失后的重拨触发）时轮换 gen；稳定期间重复广播同代 offer
     * （同 gen/同 tokenHint/同凭据）对手机幂等。
     */
    private advertiseLanCandidates;
    /**
     * R9-04 方案 D：用 relay 在 bridge.welcome 回传的 observedPublicIp 构造 srflx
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
    /**
     * I-01：同一次 gateway 变更周期只向已认证 LAN 连接通知一次 gateway_restarted。
     * 401/403 与 discovery identity change 并发到达时共享该布尔闸门；新会话
     * online 后清零，供下一次真实重建再通知。通知之后新认证的 LAN 连接不补发
     * （其首次设备域帧由 gateway 的 session_absent/rekey_required 显式码覆盖）。
     */
    private notifyGatewayRestarted;
    /** I-01：gateway HTTP unauthorized → 通知已认证 LAN 连接、显式处理在途/排队帧并发起会话重建。 */
    private handleGatewayUnauthorized;
    /**
     * I-01/F-2：401/403 时在途帧与队列中的设备域帧不静默丢失：逐设备一次性显式
     * 发送 gateway_restarted（仅 d: 且非 pairing），随后清空队列。旧 E2E 密文不
     * 跨 gateway 重启重放（重握手后由设备重新发起）；pair/无路由帧不获三码。
     */
    private failQueuedFramesOnGatewayRestart;
    /**
     * I-01：发送 bridge.route(d:) 内层固定三码 error，并等待写回调后再终结会话。
     * 日志使用固定 routeId:'session_error'，不输出 deviceId/routeId 明文。
     */
    private sendRelayDeviceSessionError;
    /** I-01：把该排队帧对应的 gateway 三码错误通过 relay（bridge.route → 内层 t:"error"）发回设备。 */
    private sendQueuedSessionError;
    /** A 根修：device.register/revoke 水合后原子落盘快照（失败仅日志，不影响信令主链）。 */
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
