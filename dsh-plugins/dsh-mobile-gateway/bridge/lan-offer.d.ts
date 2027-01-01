import type { NetworkInterfaceInfo } from 'node:os';
export declare const LAN_FRAME_TYPE = "lan";
export declare const LAN_STEP_OFFER = "lan_offer";
/**
 * 候选 TTL。lan-flap 二轮根修（2027-01-01 live 反证）：取 M1 LAN_OFFER_TTL_MAX_MS
 * 上限 60000。一轮取默认 30000 时，TTL==广告周期（30s），手机把直连生命期绑定
 * offer TTL（实测 ~29.8-30.0s 拆链），每个 tick 边界链路恰处「刚到期被拆」态，
 * 直连每周期必重建一次；提到 60000 后配合每 30s 重播，每次收帧都把到期线推远
 * 60s，TTL 到期拆除永远不可达，链路不再被 TTL 杀死。手机侧校验上限即 60000
 * （M1 LAN_OFFER_TTL_MAX_MS），该值在合法域内。
 */
export declare const LAN_OFFER_TTL_MS = 60000;
export declare const LAN_OFFER_TTL_MAX_MS = 60000;
/** RFC8445 语义显式优先级：host > srflx（relay 候选 M3 批次，本件不产）。 */
export declare const LAN_PRIORITY_HOST = 1000;
export declare const LAN_PRIORITY_SRFLX = 500;
/**
 * R9-04 方案 D：srflx 候选的外部端口 = 显式端口映射 62308/TCP → bridge 监听端口。
 * 该端口不随观测到的 relay 出站源端口变化（源端口是 OS 临时端口，不能当候选）。
 */
export declare const LAN_SRFLX_PUBLIC_PORT = 62308;
export interface LanCandidate {
    readonly addr: string;
    readonly port: number;
    readonly family: 'ipv4' | 'ipv6';
    readonly type: 'host' | 'srflx';
    readonly gen: number;
    readonly ttlMs: number;
    readonly tokenHint: string;
    /** RFC8445 显式优先级（0.3.0 起随帧携带；手机侧缺省仍按类型兜底）。 */
    readonly priority?: number;
    /** srflx 基址（本机候选地址）；host 候选恒不带。 */
    readonly relatedAddr?: string;
    readonly iceUfrag?: string;
    readonly icePwd?: string;
}
export type LanInterfacesFn = () => Record<string, NetworkInterfaceInfo[]>;
export interface LanCandidateOptions {
    /** 可选网卡 IP 白名单（多网卡机器；空/缺省=自动枚举全部非回环/非链路本地）。 */
    readonly advertiseIps?: readonly string[];
    readonly interfaces?: LanInterfacesFn;
}
/**
 * Enumerate candidate addresses (design doc §2.2: non-loopback/non-link-local
 * global unicast). With an explicit `advertiseIps` whitelist that list is
 * authoritative (multi-NIC machines pick which addresses to advertise; also
 * lets tests inject deterministic addresses). Otherwise all usable addresses
 * from `os.networkInterfaces` are advertised.
 */
export declare function enumerateLanCandidates(port: number, options?: LanCandidateOptions): readonly LanCandidate[];
export interface LanOfferFrame {
    readonly v: 1;
    readonly t: typeof LAN_FRAME_TYPE;
    readonly step: typeof LAN_STEP_OFFER;
    readonly payload: LanOfferPayload;
}
/** wire payload（构造期可变；导出形状与 M1 validateLanCandidate 契约镜像）。 */
export interface LanOfferPayload {
    readonly addr: string;
    readonly port: number;
    readonly family: 'ipv4' | 'ipv6';
    readonly type: 'host' | 'srflx';
    readonly gen: number;
    readonly ttlMs: number;
    readonly tokenHint: string;
    priority?: number;
    relatedAddr?: string;
    ice_ufrag?: string;
    ice_pwd?: string;
    /** P1 LAN-PIN：LAN 监听自签证书 DER 的 SHA-256 小写 hex 64（手机侧 TOFU + TLS pin 信任锚）。 */
    lanCertFp?: string;
}
/**
 * 规范化/校验 lanCertFp：去冒号/空格、转小写，必须恰为 64 hex；非法返回 ''。
 * 与手机侧 LanTransportLogic.isValidLanCertFp / normalizeHostFingerprint 同语义。
 */
export declare function normalizeLanCertFp(value: unknown): string;
/** Build one `t:"lan"` lan_offer signalling frame (JSON object; caller stringifies). */
export declare function buildLanOfferFrame(base: Omit<LanCandidate, 'gen' | 'tokenHint' | 'ttlMs'>, gen: number, tokenHint: string, lanCertFp?: string): LanOfferFrame;
/**
 * R9-04 方案 D：校验 relay 在 bridge.welcome 中回传的 observedPublicIp。
 * 只接受合法 IP 字面量；拒绝未指定/回环/链路本地/组播地址（这些不可能是公网可达候选）。
 * 不含端口——端口恒用 LAN_SRFLX_PUBLIC_PORT（62308，显式端口映射）。
 */
export declare function parseObservedPublicIp(value: unknown): string | undefined;
/**
 * R9-04 方案 D：用 relay 观测到的公网 IP + 显式映射端口 62308 生成 srflx 候选。
 * 观测值非法时返回 undefined（不产半截候选）；priority 恒为 LAN_PRIORITY_SRFLX（低于 host）。
 */
export declare function buildObservedSrflxCandidate(observedIp: string, localBaseAddr: string, credentials: {
    readonly ufrag: string;
    readonly pwd: string;
}): Omit<LanCandidate, 'gen' | 'tokenHint' | 'ttlMs'> | undefined;
/**
 * 0.3.0 M2：经 STUN 探测得到的 srflx 候选构造（值直接填一期预留字段）。
 * mapped 非法时返回 undefined（不产半截候选，与手机侧 srflxCandidateFromStun 同口径）。
 */
export declare function buildSrflxLanCandidate(mapped: {
    readonly family: 'ipv4' | 'ipv6';
    readonly addr: string;
    readonly port: number;
}, localBaseAddr: string, credentials: {
    readonly ufrag: string;
    readonly pwd: string;
}): Omit<LanCandidate, 'gen' | 'tokenHint' | 'ttlMs'> | undefined;
