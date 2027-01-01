/**
 * lan-offer.ts：`t:"lan"` 候选广播帧（前期裁定：relay 白名单 +1，relay 只透不解析）。
 *
 * 帧契约与 M1 手机侧 `LanTransportLogic.parseLanOfferFrame` / `validateLanCandidate`
 * 逐字段对齐（bridge 单测锁定同形状）：
 *   {"v":1,"t":"lan","step":"lan_offer",
 *    "payload":{addr,port,family,type,gen,ttlMs,tokenHint}}
 * 候选只走 relay 信令通道（`lan` 帧不出现在直连通道，M1 白名单一致）。
 * 0.3.0 M2：预留字段填值 —— type 扩 "srflx"、priority/relatedAddr 显式携带、
 * ICE 凭据 wire 键走设计稿 §2.1 下划线形（ice_ufrag/ice_pwd；camelCase 为手机侧容错）。
 */
import os from 'node:os';
import type { NetworkInterfaceInfo } from 'node:os';
import { isIP } from 'node:net';

export const LAN_FRAME_TYPE = 'lan';
export const LAN_STEP_OFFER = 'lan_offer';
/**
 * 候选 TTL。lan-flap 二轮根修（2027-01-01 live 反证）：取 M1 LAN_OFFER_TTL_MAX_MS
 * 上限 60000。一轮取默认 30000 时，TTL==广告周期（30s），手机把直连生命期绑定
 * offer TTL（实测 ~29.8-30.0s 拆链），每个 tick 边界链路恰处「刚到期被拆」态，
 * 直连每周期必重建一次；提到 60000 后配合每 30s 重播，每次收帧都把到期线推远
 * 60s，TTL 到期拆除永远不可达，链路不再被 TTL 杀死。手机侧校验上限即 60000
 * （M1 LAN_OFFER_TTL_MAX_MS），该值在合法域内。
 */
export const LAN_OFFER_TTL_MS = 60_000;
export const LAN_OFFER_TTL_MAX_MS = 60_000;
/** RFC8445 语义显式优先级：host > srflx（relay 候选 M3 批次，本件不产）。 */
export const LAN_PRIORITY_HOST = 1000;
export const LAN_PRIORITY_SRFLX = 500;
/**
 * R9-04 方案 D：srflx 候选的外部端口 = 显式端口映射 62308/TCP → bridge 监听端口。
 * 该端口不随观测到的 relay 出站源端口变化（源端口是 OS 临时端口，不能当候选）。
 */
export const LAN_SRFLX_PUBLIC_PORT = 62308;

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

function isIpv4(value: string): boolean {
  const parts = value.split('.');
  if (parts.length !== 4) return false;
  return parts.every((part) => /^\d{1,3}$/.test(part) && Number.parseInt(part, 10) <= 255 && !/^0\d/.test(part));
}

function isUsableCandidate(addr: string, ip: string): boolean {
  if (ip === '127.0.0.1' || ip === '::1' || ip === 'localhost') return false;
  if (ip.startsWith('169.254.')) return false; // link-local IPv4
  const lower = ip.toLowerCase();
  if (lower.startsWith('fe80')) return false; // link-local IPv6
  if (lower.startsWith('f')) return false; // fc00::/7 (ULA) 与 fec0:: 与组播——保守过滤，一期 LAN 候选以 IPv4 为主
  return isIpv4(ip) || ip.includes(':');
}

/**
 * Enumerate candidate addresses (design doc §2.2: non-loopback/non-link-local
 * global unicast). With an explicit `advertiseIps` whitelist that list is
 * authoritative (multi-NIC machines pick which addresses to advertise; also
 * lets tests inject deterministic addresses). Otherwise all usable addresses
 * from `os.networkInterfaces` are advertised.
 */
export function enumerateLanCandidates(port: number, options: LanCandidateOptions = {}): readonly LanCandidate[] {
  if (!Number.isInteger(port) || port < 1 || port > 65535) return [];
  const whitelist = options.advertiseIps ?? [];
  if (whitelist.length > 0) {
    const out: LanCandidate[] = [];
    const seen = new Set<string>();
    for (const addr of whitelist) {
      if (seen.has(addr)) continue;
      seen.add(addr);
      out.push({
        addr,
        port,
        family: addr.includes(':') ? 'ipv6' : 'ipv4',
        type: 'host',
        gen: 0, // caller stamps the generation
        ttlMs: LAN_OFFER_TTL_MS,
        tokenHint: '', // caller stamps the hint
      });
    }
    return out;
  }
  const interfaces = options.interfaces ?? os.networkInterfaces;
  const out: LanCandidate[] = [];
  const seen = new Set<string>();
  for (const list of Object.values(interfaces())) {
    if (!Array.isArray(list)) continue;
    for (const info of list) {
      if (info.internal) continue;
      if (!isUsableCandidate(info.address, info.address)) continue;
      if (seen.has(info.address)) continue;
      seen.add(info.address);
      out.push({
        addr: info.address,
        port,
        family: info.family === 'IPv6' ? 'ipv6' : 'ipv4',
        type: 'host',
        gen: 0, // caller stamps the generation
        ttlMs: LAN_OFFER_TTL_MS,
        tokenHint: '', // caller stamps the hint
      });
    }
  }
  return out;
}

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
export function normalizeLanCertFp(value: unknown): string {
  if (typeof value !== 'string') return '';
  const normalized = value.replace(/[:\s]/g, '').toLowerCase();
  return /^[0-9a-f]{64}$/.test(normalized) ? normalized : '';
}

/** Build one `t:"lan"` lan_offer signalling frame (JSON object; caller stringifies). */
export function buildLanOfferFrame(
  base: Omit<LanCandidate, 'gen' | 'tokenHint' | 'ttlMs'>,
  gen: number,
  tokenHint: string,
  lanCertFp?: string,
): LanOfferFrame {
  const payload: LanOfferPayload = {
    addr: base.addr,
    port: base.port,
    family: base.family,
    type: base.type,
    gen,
    ttlMs: LAN_OFFER_TTL_MS,
    tokenHint,
  };
  if (base.type === 'srflx') {
    payload.priority = base.priority ?? LAN_PRIORITY_SRFLX;
    payload.relatedAddr = base.relatedAddr ?? '';
    // ICE 凭据 wire 键 = 设计稿 §2.1 下划线形（M1 parseLanOfferFrame 主分支）。
    payload.ice_ufrag = base.iceUfrag ?? '';
    payload.ice_pwd = base.icePwd ?? '';
  } else if (base.priority !== undefined) {
    payload.priority = base.priority;
  }
  // P1：携带 LAN 证书指纹（host/srflx 同 gen 同一指纹）。缺省不写字段（旧调用/测试零回归）；
  // bridge 真实广播路径必传 lanCertificateFingerprint，缺失即跳过广播（手机侧 fail-closed）。
  const certFp = normalizeLanCertFp(lanCertFp);
  if (certFp.length > 0) payload.lanCertFp = certFp;
  return {
    v: 1,
    t: LAN_FRAME_TYPE,
    step: LAN_STEP_OFFER,
    payload,
  };
}

/**
 * R9-04 方案 D：校验 relay 在 bridge.welcome 中回传的 observedPublicIp。
 * 只接受合法 IP 字面量；拒绝未指定/回环/链路本地/组播地址（这些不可能是公网可达候选）。
 * 不含端口——端口恒用 LAN_SRFLX_PUBLIC_PORT（62308，显式端口映射）。
 */
export function parseObservedPublicIp(value: unknown): string | undefined {
  if (typeof value !== 'string') return undefined;
  const ip = value.trim();
  if (ip.length === 0 || ip.length > 64) return undefined;
  const version = isIP(ip);
  if (version === 0) return undefined;
  if (version === 4) {
    if (ip === '0.0.0.0' || ip.startsWith('127.') || ip.startsWith('169.254.')) return undefined;
    const first = Number.parseInt(ip.split('.')[0] ?? '', 10);
    if (first >= 224) return undefined; // multicast / reserved
  } else {
    const lower = ip.toLowerCase();
    if (lower === '::' || lower === '::1' || lower.startsWith('fe80') || lower.startsWith('ff')) return undefined;
  }
  return ip;
}

/**
 * R9-04 方案 D：用 relay 观测到的公网 IP + 显式映射端口 62308 生成 srflx 候选。
 * 观测值非法时返回 undefined（不产半截候选）；priority 恒为 LAN_PRIORITY_SRFLX（低于 host）。
 */
export function buildObservedSrflxCandidate(
  observedIp: string,
  localBaseAddr: string,
  credentials: { readonly ufrag: string; readonly pwd: string },
): Omit<LanCandidate, 'gen' | 'tokenHint' | 'ttlMs'> | undefined {
  const ip = parseObservedPublicIp(observedIp);
  if (ip === undefined) return undefined;
  return buildSrflxLanCandidate(
    { family: isIP(ip) === 6 ? 'ipv6' : 'ipv4', addr: ip, port: LAN_SRFLX_PUBLIC_PORT },
    localBaseAddr,
    credentials,
  );
}

/**
 * 0.3.0 M2：经 STUN 探测得到的 srflx 候选构造（值直接填一期预留字段）。
 * mapped 非法时返回 undefined（不产半截候选，与手机侧 srflxCandidateFromStun 同口径）。
 */
export function buildSrflxLanCandidate(
  mapped: { readonly family: 'ipv4' | 'ipv6'; readonly addr: string; readonly port: number },
  localBaseAddr: string,
  credentials: { readonly ufrag: string; readonly pwd: string },
): Omit<LanCandidate, 'gen' | 'tokenHint' | 'ttlMs'> | undefined {
  if (!Number.isInteger(mapped.port) || mapped.port < 1 || mapped.port > 65535) return undefined;
  if (typeof mapped.addr !== 'string' || mapped.addr.length === 0) return undefined;
  if (mapped.addr.startsWith('127.') || mapped.addr === '::1') return undefined;
  if (mapped.addr.startsWith('169.254.')) return undefined;
  return {
    addr: mapped.addr,
    port: mapped.port,
    family: mapped.family,
    type: 'srflx',
    priority: LAN_PRIORITY_SRFLX,
    relatedAddr: localBaseAddr,
    iceUfrag: credentials.ufrag,
    icePwd: credentials.pwd,
  };
}
