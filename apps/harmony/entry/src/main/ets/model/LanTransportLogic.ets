/**
 * LanTransportLogic：0.2.5 直连一期（同局域网直连）手机侧纯逻辑（可主机复算，不依赖任何 Kit）。
 *
 * 方案：`docs/设计评审-直连一期-20261222.md`（项目组 5 决策全批）：
 *  - WebSocket（wss://，手机侧复用 RelayClient 同构代码路径）；
 *  - wss 自签证书 + 配对 hostFp pin（本文件提供 verifyHostFingerprint 比对逻辑；
 *    安全严格不降级——token 永不出 TLS，不得回落 ws://）；
 *  - relay 信令白名单 +1：新帧类型 `t:"lan"`（PC→手机单向广播候选；手机不广播自身候选）；
 *  - 传输切换不发新 hs（E2E 会话密钥延续），只重放从未成功交给传输的密封帧（策略 A）。
 *
 * 红线延续（0.2.3 保活口径）：
 *  - 终态关闭码/错误码在直连通道上同样停止一切自动重连（同表映射，单测锁定与 RelayLogic 一致）；
 *  - 不伪装在线：直连态绿点仍只锚 hs finish/e2e 实证时间戳（KeepaliveLogic.connectionStatusState
 *    不因传输切换改变判据）；
 *  - 直连失败不产生 UI 报错，静默回退 RELAY（仅诊断日志口径）。
 */
// 0.3.0 四语言全界面：统一文案入口（transportStatusLabel 末可选 lang 参数，缺省 zh-Hans）。
import { uiTexts } from './UiTexts';
// LAN 证书 pin：证书 DER 的 SHA-256 用纯 JS 实现（与主机测试逐字节复算同源）。
import { nobleSha256 } from '../crypto/NobleHashes';

/** relay 信令通道上新帧类型（relay 白名单 +1；手机只收不发——手机不广播自身候选）。 */
export const LAN_FRAME_TYPE: string = 'lan';
/** lan 帧内 step（一期 PC 单向广播）。 */
export const LAN_STEP_OFFER: string = 'lan_offer';

/** 0.3.0 M1：候选类型常量（relay 式候选校验仍属 M3 收口；常量仅供优先级降级语义识别类型）。 */
export const LAN_CANDIDATE_TYPE_HOST: string = 'host';
export const LAN_CANDIDATE_TYPE_SRFLX: string = 'srflx';
export const LAN_CANDIDATE_TYPE_RELAY: string = 'relay';
/** 优先级缺省兜底（RFC8445 语义：host > srflx > relay；bridge 未带 priority 时手机侧补齐排序）。 */
export const LAN_PRIORITY_DEFAULT_HOST: number = 1000;
export const LAN_PRIORITY_DEFAULT_SRFLX: number = 500;
/** 0.3.0 G2：relay 类型恒最低（u32 下界 0；排序时 relay 同值仍钉尾）。 */
export const LAN_PRIORITY_DEFAULT_RELAY: number = 0;

/** 三级状态机（一期落第一级；0.3.0 M1 拔桩：DIRECT-REMOTE 由 srflx 候选激活）。
 *  LAN_TRANSPORT_DIRECT_REMOTE_STUB 为一期旧常量名，保留为 DIRECT-REMOTE 的兼容别名（不改既有引用）。 */
export const LAN_TRANSPORT_DIRECT_LAN: string = 'direct-lan';
export const LAN_TRANSPORT_DIRECT_REMOTE: string = 'direct-remote';
export const LAN_TRANSPORT_DIRECT_REMOTE_STUB: string = LAN_TRANSPORT_DIRECT_REMOTE;
export const LAN_TRANSPORT_RELAY: string = 'relay';

/** 候选 TTL（bridge 每 gen 一次；手机侧只做上限校验防异常值）。 */
export const LAN_OFFER_TTL_MAX_MS: number = 60000;
export const LAN_OFFER_TTL_DEFAULT_MS: number = 30000;
/** 直连可达性探测：一次 TCP+TLS 握手，≤2s 超时。 */
export const LAN_PROBE_TIMEOUT_MS: number = 2000;
/** 直连失败自动回退阈值：连续 3 次探测失败（2s/次）→ RELAY。 */
export const LAN_PROBE_FAIL_LIMIT: number = 3;
/** RELAY→DIRECT-LAN 迁移迟滞：连续 2 次探测成功才迁移（防抖）。 */
export const LAN_PROBE_RECOVERY_OK_LIMIT: number = 2;
/** DIRECT-LAN 态周期校验候选可达性间隔。 */
export const LAN_KEEPALIVE_RECHECK_MS: number = 60000;

/** 直连通道应用帧白名单（relay device 通道语义的子集；`lan` 信令帧不出现在直连通道）。 */
export const LAN_DIRECT_ALLOWED_FRAME_TYPES: string[] = ['e2e', 'ctrl', 'hs'];

export interface LanCandidate {
  addr: string;
  port: number;
  family: string;
  type: string;
  gen: number;
  ttlMs: number;
  tokenHint: string;
  /** 0.3.0 M1（一期预留字段填值）：RFC8445 式优先级；缺省按类型兜底（host=1000 > srflx=500）。 */
  priority?: number;
  /** srflx 基址（一期预留 relatedAddr；host 候选恒空）。 */
  relatedAddr?: string;
  /** 打洞连通性检查短时凭据（一期占位空串；M2 HMAC 探测才填实，M1 只透传校验）。 */
  iceUfrag?: string;
  icePwd?: string;
  /**
   * LAN TLS 证书 pin（P1）：bridge LAN 监听自签证书 DER 的 SHA-256 小写 hex 64。
   * 来自 relay 信令 lan_offer；缺省/空表示旧 bridge 未发布 → 直连层 fail-closed 回 relay。
   */
  lanCertFp?: string;
  /** 内部字段（不上线缆）：manager 从多本地地址中选出的同网段本地地址，用于 TLSSocket.bind（-CHB）。 */
  localBindAddr?: string;
}

export interface LanOfferView {
  t?: string;
  step?: string;
  payload?: LanCandidate;
}

/** 0.3.0 M1 wire 视图：一期预留 ICE 字段 JSON 键与设计稿 §2.1 一致（ice_ufrag/ice_pwd 下划线形）。 */
interface LanCandidateWire extends LanCandidate {
  ice_ufrag?: string;
  ice_pwd?: string;
}

/** lan_offer 证书 pin 字段名（P1：与 Android/bridge 约定的线缆字段）。 */
export const LAN_CERT_FP_FIELD: string = 'lanCertFp';

export interface LanOfferParseResult {
  ok: boolean;
  reason: string;
  candidate?: LanCandidate;
}

function isFinitePort(port: number): boolean {
  return Number.isInteger(port) && port >= 1 && port <= 65535;
}

function isSafeShortText(text: string, maxLen: number): boolean {
  if (typeof text !== 'string' || text.length === 0 || text.length > maxLen) { return false; }
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code <= 0x20 || code === 0x7f) { return false; }
  }
  return true;
}

/** 候选单字段校验：合法返回 ''，否则返回原因码（主机单测矩阵用）。 */
export function validateLanCandidate(c: LanCandidate): string {
  if (c === undefined || c === null || typeof c !== 'object') { return 'schema_invalid'; }
  const addr: string = typeof c.addr === 'string' ? c.addr : '';
  if (!isSafeShortText(addr, 64)) { return 'addr_invalid'; }
  if (!isFinitePort(c.port)) { return 'port_invalid'; }
  if (isLoopbackAddress(addr)) { return 'addr_loopback'; }
  if (isLinkLocalAddress(addr)) { return 'addr_linklocal'; }
  const family: string = typeof c.family === 'string' ? c.family : 'ipv4';
  if (family !== 'ipv4' && family !== 'ipv6') { return 'family_invalid'; }
  const type: string = typeof c.type === 'string' ? c.type : 'host';
  // 0.3.0 M1：srflx 候选拥护（跨网打洞）；relay 式候选属 M3，仍拒（type_invalid）。
  if (type !== 'host' && type !== LAN_CANDIDATE_TYPE_SRFLX) { return 'type_invalid'; }
  if (!Number.isInteger(c.gen) || c.gen < 0) { return 'gen_invalid'; }
  if (typeof c.ttlMs === 'number' && (c.ttlMs <= 0 || c.ttlMs > LAN_OFFER_TTL_MAX_MS)) { return 'ttl_invalid'; }
  if (!isSafeShortText(typeof c.tokenHint === 'string' ? c.tokenHint : '', 128)) { return 'tokenHint_invalid'; }
  // 0.3.0 M1 预留字段校验（缺省合法——旧 PC 一期帧不带这些字段，零回归）：
  if (c.priority !== undefined && (!Number.isInteger(c.priority) || c.priority < 0 || c.priority > 4294967295)) {
    return 'priority_invalid';
  }
  if (c.relatedAddr !== undefined && c.relatedAddr.length > 64) { return 'relatedAddr_invalid'; }
  // 空串=字段缺席（一期旧帧缺省形态），不判非法；非空才做形状校验。
  if (c.iceUfrag !== undefined && c.iceUfrag.length > 0 && !isSafeShortText(c.iceUfrag, 128)) { return 'ice_invalid'; }
  if (c.icePwd !== undefined && c.icePwd.length > 0 && !isSafeShortText(c.icePwd, 128)) { return 'ice_invalid'; }
  // LAN 证书 pin：缺省（旧 bridge）合法但直连层 fail-closed；一旦携带必须是 64 hex 指纹。
  if (c.lanCertFp !== undefined && c.lanCertFp.length > 0 && !isValidLanCertFp(c.lanCertFp)) {
    return 'lanCertFp_invalid';
  }
  return '';
}

function isLoopbackAddress(addr: string): boolean {
  if (addr.startsWith('127.')) { return true; }
  if (addr === '::1') { return true; }
  if (addr.startsWith('0:0:0:0:0:0:0:1')) { return true; }
  return false;
}

function isLinkLocalAddress(addr: string): boolean {
  if (addr.startsWith('169.254.')) { return true; }
  const lower: string = addr.toLowerCase();
  if (lower.startsWith('fe80')) { return true; }
  return false;
}

/**
 * 解析 relay 下发的 `t:"lan"` 信令帧（lan_offer 候选广播）。
 * 任何形状异常都拒绝并返回原因码：候选是"信令层不可信"数据（方案 §4），
 * 指到错误 IP 也只会让后续认证失败 → 回退 relay，信令层不承担信任。
 */
export function parseLanOfferFrame(text: string): LanOfferParseResult {
  let view: LanOfferView;
  try {
    view = JSON.parse(text) as LanOfferView;
  } catch (e) {
    return { ok: false, reason: 'frame_json' };
  }
  if (view === undefined || view === null || typeof view !== 'object') { return { ok: false, reason: 'frame_json' }; }
  if (view.t !== LAN_FRAME_TYPE) { return { ok: false, reason: 'frame_type' }; }
  if (view.step !== LAN_STEP_OFFER) { return { ok: false, reason: 'step_invalid' }; }
  const raw = view.payload as LanCandidate | undefined;
  const candidate: LanCandidate = {
    addr: typeof raw === 'object' && raw !== null ? (typeof raw.addr === 'string' ? raw.addr : '') : '',
    port: raw !== undefined && raw !== null && typeof raw === 'object' && typeof raw.port === 'number' ? raw.port : 0,
    family: raw !== undefined && raw !== null && typeof raw === 'object' && typeof raw.family === 'string' ? raw.family : 'ipv4',
    type: raw !== undefined && raw !== null && typeof raw === 'object' && typeof raw.type === 'string' ? raw.type : 'host',
    gen: raw !== undefined && raw !== null && typeof raw === 'object' && typeof raw.gen === 'number' ? raw.gen : -1,
    ttlMs: raw !== undefined && raw !== null && typeof raw === 'object' && typeof raw.ttlMs === 'number'
      ? raw.ttlMs : LAN_OFFER_TTL_DEFAULT_MS,
    tokenHint: raw !== undefined && raw !== null && typeof raw === 'object' && typeof raw.tokenHint === 'string' ? raw.tokenHint : ''
  };
  // 0.3.0 M1：一期预留 ICE 字段解析（缺省兜底——旧 PC 一期帧不带，零回归）。
  // ICE 凭据 wire 键优先设计稿 §2.1 下划线形（ice_ufrag/ice_pwd），camelCase 形为容错兼容。
  const wire = raw as LanCandidateWire;
  candidate.priority = wire !== undefined && wire !== null && typeof wire.priority === 'number'
    ? wire.priority : undefined;
  candidate.relatedAddr = wire !== undefined && wire !== null && typeof wire.relatedAddr === 'string'
    ? wire.relatedAddr : '';
  const wireUfrag: string = typeof wire !== 'undefined' && wire !== null && typeof wire.ice_ufrag === 'string'
    ? wire.ice_ufrag : (wire !== undefined && wire !== null && typeof wire.iceUfrag === 'string' ? wire.iceUfrag : '');
  const wirePwd: string = typeof wire !== 'undefined' && wire !== null && typeof wire.ice_pwd === 'string'
    ? wire.ice_pwd : (wire !== undefined && wire !== null && typeof wire.icePwd === 'string' ? wire.icePwd : '');
  candidate.iceUfrag = wireUfrag;
  candidate.icePwd = wirePwd;
  // P1：lan_offer 可选携带 lanCertFp（64 hex）；缺失保持 ''（后续 pin 门 fail-closed → relay）。
  const wireCertFp: string = wire !== undefined && wire !== null && typeof wire.lanCertFp === 'string'
    ? wire.lanCertFp : '';
  candidate.lanCertFp = wireCertFp.length > 0 ? normalizeHostFingerprint(wireCertFp) : '';
  const reason: string = validateLanCandidate(candidate);
  if (reason.length > 0) { return { ok: false, reason: reason }; }
  return { ok: true, reason: '', candidate: candidate };
}

// ---------------------------------------------------------------------------
// 同网段校验（方案 §2.2：本机 IP 与候选同 /24（IPv4）或 /64（IPv6））
// ---------------------------------------------------------------------------

function parseIpv4(addr: string): number[] {
  const parts: string[] = addr.split('.');
  if (parts.length !== 4) { return []; }
  const out: number[] = [];
  for (let i = 0; i < 4; i++) {
    const p: string = parts[i];
    if (p.length === 0 || p.length > 3) { return []; }
    for (let j = 0; j < p.length; j++) {
      const ch: string = p.charAt(j);
      if (ch < '0' || ch > '9') { return []; }
    }
    const v: number = Number(p);
    if (!Number.isInteger(v) || v > 255) { return []; }
    if (p.length > 1 && p.charAt(0) === '0') { return []; }
    out.push(v);
  }
  return out;
}

function padIpv6Group(g: string): string {
  let padded: string = g;
  while (padded.length < 4) { padded = '0' + padded; }
  return padded;
}

function expandIpv6(addr: string): string[] {
  const lower: string = addr.toLowerCase();
  const dbl: number = lower.indexOf('::');
  const head: string[] = [];
  const tail: string[] = [];
  let headText: string = lower;
  let tailText: string = '';
  if (dbl >= 0) {
    headText = lower.substring(0, dbl);
    tailText = lower.substring(dbl + 2);
  }
  const parseGroup = (s: string, out: string[]): boolean => {
    if (s.length === 0) { return true; }
    const groups: string[] = s.split(':');
    for (let i = 0; i < groups.length; i++) {
      const g: string = groups[i];
      if (g.length === 0 || g.length > 4) { return false; }
      for (let j = 0; j < g.length; j++) {
        const ch: string = g.charAt(j);
        if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) { return false; }
      }
      out.push(padIpv6Group(g));
    }
    return true;
  };
  if (!parseGroup(headText, head) || !parseGroup(tailText, tail)) { return []; }
  const missing: number = dbl >= 0 ? 8 - head.length - tail.length : 0;
  if (dbl >= 0 && missing < 0) { return []; }
  const out: string[] = head.slice(0);
  for (let i = 0; i < missing; i++) { out.push('0000'); }
  for (let i = 0; i < tail.length; i++) { out.push(tail[i]); }
  if (out.length !== 8) { return []; }
  return out;
}

/**
 * 同网段判定：IPv4 默认 /24（前 3 字节相等），IPv6 默认 /64（前 8 组相等）。
 * 无法解析（畸形地址）一律判不同网段（保守：落 RELAY）。
 */
export function isSameSubnet(localAddr: string, candidateAddr: string, prefixLen?: number): boolean {
  const v4a: number[] = parseIpv4(localAddr);
  const v4b: number[] = parseIpv4(candidateAddr);
  if (v4a.length === 4 && v4b.length === 4) {
    const prefix: number = prefixLen !== undefined ? prefixLen : 24;
    if (prefix < 0 || prefix > 32) { return false; }
    const bytes: number = Math.floor(prefix / 8);
    for (let i = 0; i < bytes; i++) {
      if (v4a[i] !== v4b[i]) { return false; }
    }
    return true;
  }
  const v6a: string[] = expandIpv6(localAddr);
  const v6b: string[] = expandIpv6(candidateAddr);
  if (v6a.length === 8 && v6b.length === 8) {
    const prefix: number = prefixLen !== undefined ? prefixLen : 64;
    if (prefix < 0 || prefix > 128) { return false; }
    const groups: number = Math.floor(prefix / 16);
    for (let i = 0; i < groups; i++) {
      if (v6a[i] !== v6b[i]) { return false; }
    }
    return true;
  }
  return false;
}

/** 信令层 + 网段层组合判定：候选合法且与本机同网段才允许发起直连；否则落 RELAY（现状路径）。
 *  仅约束 host 候选（DIRECT-LAN）；srflx 跨网候选走 shouldAttemptDirectRemote（不走本判定）。 */
export function shouldAttemptDirect(localAddr: string | string[], candidate: LanCandidate, prefixLen?: number): boolean {
  const reason: string = validateLanCandidate(candidate);
  if (reason.length > 0) { return false; }
  if (candidate.type !== LAN_CANDIDATE_TYPE_HOST) { return false; }
  return anySameSubnet(localAddr, candidate.addr, prefixLen);
}

// ---------------------------------------------------------------------------
// 0.3.0 M1 跨网语义（直连二期 M1，已批）：srflx 候选不走同网段过滤
// ---------------------------------------------------------------------------

/**
 * 跨网直连核心语义：srflx 候选不走同网段过滤。
 * srflx 候选来自 PC 侧 STUN 探测（公网出口地址），与本机（手机蜂窝/WiFi 出口）
 * 几乎必然不同网段——同网段过滤会把跨网直连全部扼杀。
 * 跨网判定 = 候选合法 + type === 'srflx'（局域网内收到 srflx 候选同样进入，不再二次过滤）。
 */
export function shouldAttemptDirectRemote(candidate: LanCandidate): boolean {
  const reason: string = validateLanCandidate(candidate);
  if (reason.length > 0) { return false; }
  return candidate.type === LAN_CANDIDATE_TYPE_SRFLX;
}

/** host 候选分型判定（合法 + type==='host'；同网段过滤由 shouldAttemptDirect 承担）。 */
export function isHostCandidate(candidate: LanCandidate): boolean {
  const reason: string = validateLanCandidate(candidate);
  if (reason.length > 0) { return false; }
  return candidate.type === LAN_CANDIDATE_TYPE_HOST;
}

/** 候选目标直连态：host → DIRECT-LAN；srflx → DIRECT-REMOTE；非法/其它类型 → RELAY（M3 relay 式候选未收）。 */
export function directStateForCandidate(candidate: LanCandidate): string {
  if (shouldAttemptDirectRemote(candidate)) { return LAN_TRANSPORT_DIRECT_REMOTE; }
  if (isHostCandidate(candidate)) { return LAN_TRANSPORT_DIRECT_LAN; }
  return LAN_TRANSPORT_RELAY;
}

// ---------------------------------------------------------------------------
// 0.3.0 M1（跨网打洞一期预留激活）：候选类型感知门控 + 优先级队列
// ---------------------------------------------------------------------------

/** 候选优先级缺省兜底：bridge 未带 priority 时按类型补齐（host > srflx > relay）。 */
export function defaultCandidatePriority(type: string): number {
  if (type === LAN_CANDIDATE_TYPE_RELAY) { return LAN_PRIORITY_DEFAULT_RELAY; }
  return type === LAN_CANDIDATE_TYPE_SRFLX ? LAN_PRIORITY_DEFAULT_SRFLX : LAN_PRIORITY_DEFAULT_HOST;
}

/**
 * 候选类型感知的组合判定（0.3.0 M1 主入口；shouldAttemptDirect 保留为 host 一期兼容路径）：
 *  - host 候选：沿用同网段过滤（一期口径零回归）；
 *  - srflx 候选：**不走同网段过滤**（跨网语义——srflx 是 NAT 出口映射地址，
 *    与手机本机地址必然不同段；回环/链路本地已在 validateLanCandidate 拒绝，
 *    伪造候选指向错误 IP 也只会让认证失败 → 回退 relay，信令层不承担信任）。
 */
export function shouldAttemptCandidate(localAddr: string | string[], candidate: LanCandidate, prefixLen?: number): boolean {
  const reason: string = validateLanCandidate(candidate);
  if (reason.length > 0) { return false; }
  if (candidate.type === LAN_CANDIDATE_TYPE_HOST) {
    return anySameSubnet(localAddr, candidate.addr, prefixLen);
  }
  return true;
}

/** host 候选匹配的本地地址（用于 TLSSocket.bind 到正确源接口）；srflx/无匹配返回 ''。 */
export function pickMatchingLocalAddr(localAddr: string | string[], candidate: LanCandidate): string {
  if (candidate === undefined || candidate === null || candidate.type !== LAN_CANDIDATE_TYPE_HOST) { return ''; }
  const locals: string[] = normalizeLocalAddrs(localAddr);
  for (let i = 0; i < locals.length; i++) {
    if (isSameSubnet(locals[i], candidate.addr)) { return locals[i]; }
  }
  return '';
}

/** 统一本机地址入参：单地址（旧测试/兼容）或地址列表（多网卡）。 */
export function normalizeLocalAddrs(localAddr: string | string[]): string[] {
  const out: string[] = [];
  if (typeof localAddr === 'string') {
    if (localAddr.length > 0) { out.push(localAddr); }
    return out;
  }
  if (localAddr === undefined || localAddr === null) { return out; }
  for (let i = 0; i < localAddr.length; i++) {
    const a: string = localAddr[i];
    if (typeof a === 'string' && a.length > 0 && out.indexOf(a) < 0) { out.push(a); }
  }
  return out;
}

/** host 候选 any-subnet-match：任一真实 LAN 本地地址与候选同网段即通过；空列表/全不匹配保守 false。 */
function anySameSubnet(localAddr: string | string[], candidateAddr: string, prefixLen?: number): boolean {
  const locals: string[] = normalizeLocalAddrs(localAddr);
  for (let i = 0; i < locals.length; i++) {
    if (isSameSubnet(locals[i], candidateAddr, prefixLen)) { return true; }
  }
  return false;
}

/**
 * 候选有效优先级（0.3.0 G2/统一唯一实现）：
 *  - relay 类型恒最低（LAN_PRIORITY_DEFAULT_RELAY=0，显式 priority 亦不抬升，兜底钉尾）；
 *  - 显式 priority 须为非负整数（u32 语义；负数/非整数/非数字视为缺省），>0xFFFFFFFF 钳制为 0xFFFFFFFF；
 *  - 缺省按类型兜底（host=1000 > srflx=500 > relay=0，RFC8445 语义）。
 */
export function candidateEffectivePriority(candidate: LanCandidate): number {
  if (candidate !== undefined && candidate !== null && candidate.type === LAN_CANDIDATE_TYPE_RELAY) {
    return LAN_PRIORITY_DEFAULT_RELAY;
  }
  if (candidate !== undefined && candidate !== null && typeof candidate.priority === 'number'
    && Number.isInteger(candidate.priority) && candidate.priority >= 0) {
    return candidate.priority > 4294967295 ? 4294967295 : candidate.priority;
  }
  return defaultCandidatePriority(candidate !== undefined && candidate !== null && typeof candidate.type === 'string'
    ? candidate.type : '');
}

/** 排序优先关系：优先级高者在前；同值仅 relay 候选钉尾（其余保持稳定序）。 */
function candidatePrecedesForProbe(a: LanCandidate, b: LanCandidate): boolean {
  const pa: number = candidateEffectivePriority(a);
  const pb: number = candidateEffectivePriority(b);
  if (pa !== pb) { return pa > pb; }
  const aRelay: boolean = a.type === LAN_CANDIDATE_TYPE_RELAY;
  const bRelay: boolean = b.type === LAN_CANDIDATE_TYPE_RELAY;
  if (aRelay !== bRelay) { return !aRelay; }
  return false;
}

/**
 * 按候选有效优先级降序排序探测队列（唯一排序实现：Manager probeQueue 与候选列表共用；
 * 不 mutate 入参；同优先级保持原序=稳定排序，relay 同值仍钉尾；
 * ArkTS/ES2020 环境下手工稳定实现，不依赖 Array.sort 稳定性）。
 */
export function sortByCandidatePriority(candidates: LanCandidate[]): LanCandidate[] {
  const out: LanCandidate[] = [];
  if (candidates === undefined || candidates === null) { return out; }
  for (let i = 0; i < candidates.length; i++) {
    if (candidates[i] !== undefined && candidates[i] !== null) { out.push(candidates[i]); }
  }
  // 插入排序（队列上限小——每 gen 候选数个位数；稳定且零依赖）。
  for (let i = 1; i < out.length; i++) {
    const cur: LanCandidate = out[i];
    let j: number = i - 1;
    while (j >= 0 && candidatePrecedesForProbe(cur, out[j])) {
      out[j + 1] = out[j];
      j--;
    }
    out[j + 1] = cur;
  }
  return out;
}

// ---------------------------------------------------------------------------
// 直连通道终态映射：与 relay 终态表同表（红线延续，单测锁定相等）
// ---------------------------------------------------------------------------

export function isTerminalDirectCloseCode(code: number): boolean {
  return code === 1008 || code === 4000 || code === 4001;
}

export function isTerminalDirectErrorCode(code: string): boolean {
  return code === 'unauthenticated' || code === 'forbidden' || code === 'conflict';
}

// ---------------------------------------------------------------------------
// 三级状态机（0.3.0 M1：DIRECT-LAN / DIRECT-REMOTE / RELAY 三态全落）
// ---------------------------------------------------------------------------

/** 状态机合法状态集合（DIRECT-REMOTE 由 srflx 候选激活，不再是占位）。 */
export function isKnownLanTransportState(state: string): boolean {
  return state === LAN_TRANSPORT_DIRECT_LAN || state === LAN_TRANSPORT_RELAY
    || state === LAN_TRANSPORT_DIRECT_REMOTE;
}

/**
 * 探测失败后的状态迁移：连续 LAN_PROBE_FAIL_LIMIT(3) 次失败 → RELAY（静默，无 UI 报错）；
 * 未达阈值保持原状态。
 */
export function nextTransportStateOnProbeFail(state: string, consecutiveFailures: number): string {
  if (consecutiveFailures >= LAN_PROBE_FAIL_LIMIT) { return LAN_TRANSPORT_RELAY; }
  return state;
}

/**
 * 探测成功后的状态迁移（迟滞）：RELAY 态连续 LAN_PROBE_RECOVERY_OK_LIMIT(2) 次成功才迁移。
 * 0.3.0 M1 拔桩：目标态由候选类型决定——host → DIRECT-LAN（一期口径，candidateType 缺省即 host，
 * 既有两参调用零回归）；srflx → DIRECT-REMOTE（跨网直连）。已在目标态保持。
 * 终态/回退路径不经过本函数。
 */
export function nextTransportStateOnProbeOk(state: string, consecutiveOk: number, candidateType?: string): string {
  const type: string = candidateType !== undefined && candidateType !== null && candidateType.length > 0
    ? candidateType : LAN_CANDIDATE_TYPE_HOST;
  const target: string = type === LAN_CANDIDATE_TYPE_SRFLX
    ? LAN_TRANSPORT_DIRECT_REMOTE : LAN_TRANSPORT_DIRECT_LAN;
  if (state === target) { return state; }
  if (state === LAN_TRANSPORT_DIRECT_LAN || state === LAN_TRANSPORT_DIRECT_REMOTE) {
    // 已在另一种直连态：保持（跨态迁移由新 gen 候选/断联重走，不在此直切）。
    return state;
  }
  if (consecutiveOk >= LAN_PROBE_RECOVERY_OK_LIMIT) { return target; }
  return state;
}

export function isDirectTransport(state: string): boolean {
  return state === LAN_TRANSPORT_DIRECT_LAN || state === LAN_TRANSPORT_DIRECT_REMOTE;
}

/** 0.2.3 红线：终态（直连通道同表）停止一切自动重连/迁移——直连层不得把终态当网络抖动。 */
export function shouldFallbackToRelayOnClose(code: number, lastErrorCode: string): boolean {
  if (isTerminalDirectCloseCode(code) || isTerminalDirectErrorCode(lastErrorCode)) { return false; }
  return true;
}

// ---------------------------------------------------------------------------
// E2E 密钥延续：传输切换不发新 hs，只重放未 ack 队列
// ---------------------------------------------------------------------------

/** 红线常量：传输切换永不发新 hs（gateway 未重启时会话密钥延续；gateway 重启走既有 gateway_restarted→重握手）。 */
export const TRANSPORT_SWITCH_SENDS_NEW_HS: boolean = false;

export interface ReplayQueueItem {
  id: string;
  acked: boolean;
  /**
   * 策略 A（项目组决策 2）：true = 该密封帧曾经成功交给某个传输（relay/直连）。
   * 已交给传输但未 ack 的帧不自动重放（避免 gateway seq 严格递增下 seq_replayed / 重复副作用）；
   * 缺省/false = 从未成功交给传输（可重放）。已 ack 永远不重放。
   */
  sentToTransport?: boolean;
}

/**
 * 传输切换时需要重放的待发队列条目 id（保持原序）——策略 A：
 *  - 已 ack 不重发；
 *  - 已成功交给传输（sentToTransport=true）不自动重放（保留既有超时/调用方幂等重试）；
 *  - 仅重放从未成功交给传输的密封帧。
 */
export function framesToReplayOnTransportSwitch(queue: ReplayQueueItem[]): string[] {
  const out: string[] = [];
  if (queue === undefined || queue === null) { return out; }
  for (let i = 0; i < queue.length; i++) {
    const item: ReplayQueueItem | undefined = queue[i];
    if (item !== undefined && item !== null && !item.acked && item.sentToTransport !== true
      && typeof item.id === 'string' && item.id.length > 0) {
      out.push(item.id);
    }
  }
  return out;
}

/**
 * replay 门控（r10）：PendingCall.wire 在 e2e.seal 完成前为空串，此时重放会把空帧发到
 * 直连通道，bridge 解析失败→invalid_argument/1008 关闭。只有已 seal 的非空 wire 才允许重放；
 * 未 seal 的 pending 留给 seal().then 完成后的 sendRawActive 发送（届时直连已就绪）。
 */
export function isReplayablePendingWire(wire: string): boolean {
  return typeof wire === 'string' && wire.length > 0;
}

// ---------------------------------------------------------------------------
// 直连资格 / TTL / relay 重认证守卫（Kit-free，主机测试可复算）
// ---------------------------------------------------------------------------

/**
 * lan_offer TTL：必须 now < receivedAt + ttlMs 才可用。
 * 口径校正：TTL 从“本机接收时刻”起算，仅限制接收后的处理/入队时长，**不能识别重放本身**
 * （帧内无签发时间/单调序号绑定）；防旧候选依赖 gen 单调（manager gen 槽位），不宣称 TTL 防重放。
 */
export function isLanOfferExpired(ttlMs: number, receivedAtMs: number, nowMs: number): boolean {
  if (!Number.isFinite(ttlMs) || !Number.isFinite(receivedAtMs) || !Number.isFinite(nowMs)) { return true; }
  if (ttlMs <= 0) { return true; }
  return !(nowMs < receivedAtMs + ttlMs);
}

/**
 * lan_offer 进入 TOFU/直连前的完整资格门（类型/开关/TTL/网段）。
 * gen 防旧由 LanTransportManager 的 gen 槽位另行判定；任一不满足都不得学习 pin。
 */
export function isLanOfferEligibleForPin(localAddr: string | string[], candidate: LanCandidate,
  srflxEnabled: boolean, receivedAtMs: number, nowMs: number): boolean {
  if (candidate === undefined || candidate === null) { return false; }
  if (candidate.type === LAN_CANDIDATE_TYPE_SRFLX && !srflxEnabled) { return false; }
  if (isLanOfferExpired(candidate.ttlMs, receivedAtMs, nowMs)) { return false; }
  return shouldAttemptCandidate(localAddr, candidate);
}

/**
 * relay 重认证时是否允许发起新的 ctrl→hs 握手。
 * 直连就绪时只允许例外路径（force=true：gateway 重启/会话不存在/rekey_required）发起；
 * 普通 relay 抖动重连不得清 E2E 通道或并发新 hs（密钥延续）。
 */
export function canStartRelayHandshake(directReady: boolean, force: boolean): boolean {
  return !directReady || force === true;
}

/** 直连就绪时 relay 的重连/重认证事件不得清 E2E 通道/证据（终态 offline 仍全局生效）。 */
export function shouldPreserveE2EOnRelayReauth(directReady: boolean, state: string): boolean {
  return directReady === true && state !== 'offline';
}

/**
 * 直连就绪时，relay 错误帧是否应被忽略（不 rejectAll 在途业务、不弹 relay 错误）。
 * 采用**显式白名单**（Minor 复核整改）：仅以下六类非认证 relay 错误在直连活跃时忽略：
 *   peer_offline / rate_limited / too_large / invalid_argument / not_found / internal
 *  - 直连未就绪：一律不忽略（保持既有 relay-only 语义）；
 *  - unauthenticated/forbidden（认证失败）不忽略（仍 rejectAll）；
 *  - conflict / 未知 code 不忽略（不吞，避免未知认证类错误被静默忽略）；
 *  - gateway_restarted/session_absent/rekey_required 不在白名单（由 reportError 的强制重握手例外处理）。
 */
export function shouldIgnoreRelayErrorWhileDirect(directReady: boolean, code: string): boolean {
  if (directReady !== true) { return false; }
  return code === 'peer_offline' || code === 'rate_limited' || code === 'too_large'
    || code === 'invalid_argument' || code === 'not_found' || code === 'internal';
}

/**
 * bridge/gateway 显式会话失效码白名单（0.4.3：三码之外加入 seq_replayed/kid_mismatch）：
 * seq_replayed（重放守卫拒绝）、kid_mismatch（密钥代际不匹配）与既有三码同语义——
 * 清 E2E channel/会话状态 + 强制重握手（双方序号视角归零），消除重放帧断连自持循环。
 * 普通抖动/认证失败/未知 code 均 false。
 * 外层 `t:"error"` 在 relay 或 LAN 直连通道收到后，必须重置 E2E 并经当前活动传输重握手。
 */
export function isSessionInvalidationCode(code: string): boolean {
  return code === 'gateway_restarted' || code === 'session_absent' || code === 'rekey_required'
    || code === 'seq_replayed' || code === 'kid_mismatch';
}

/**
 * 是否允许对三码执行会话重置（仅已认证 relay 或直连就绪；未认证/配对前不得触发）。
 * 与认证语义隔离：未认证连接仍走既有 unauthenticated/1008，绝不因三码获得状态或绕过认证。
 */
export function canApplySessionInvalidation(code: string, relayAuthenticated: boolean,
  directReady: boolean): boolean {
  return isSessionInvalidationCode(code) && (relayAuthenticated === true || directReady === true);
}

// ---------------------------------------------------------------------------
// hostFp pin：配对记录里 PC 证书指纹 pin 比对（安全严格不降级）
// ---------------------------------------------------------------------------

/** hostFp 规范形：小写 hex、去冒号/空格。 */
export function normalizeHostFingerprint(fp: string): string {
  if (typeof fp !== 'string') { return ''; }
  let out: string = '';
  for (let i = 0; i < fp.length; i++) {
    const ch: string = fp.charAt(i);
    if (ch === ':' || ch === ' ') { continue; }
    const lower: string = ch >= 'A' && ch <= 'Z' ? String.fromCharCode(ch.charCodeAt(0) + 32) : ch;
    out += lower;
  }
  return out;
}

/**
 * 证书指纹 pin 比对：规范形逐字符累积异或（常数时间近似）后判等。
 * 任一侧为空/长度不一致/非 64 hex（SHA-256 指纹）一律 false（安全严格不降级）。
 */
export function verifyHostFingerprint(pinnedFp: string, observedFp: string): boolean {
  const pin: string = normalizeHostFingerprint(pinnedFp);
  const obs: string = normalizeHostFingerprint(observedFp);
  if (pin.length === 0 || obs.length === 0 || pin.length !== obs.length) { return false; }
  if (pin.length !== 64) { return false; }
  let acc: number = 0;
  for (let i = 0; i < pin.length; i++) {
    const a: number = pin.charCodeAt(i);
    const b: number = obs.charCodeAt(i);
    const hexOk = (ch: number): boolean => (ch >= 48 && ch <= 57) || (ch >= 97 && ch <= 102);
    if (!hexOk(a) || !hexOk(b)) { return false; }
    acc |= a ^ b;
  }
  return acc === 0;
}

// ---------------------------------------------------------------------------
// LAN TLS 证书 pin（P1）：leaf DER SHA-256 ↔ lanCertFp，TOFU 仅首次学习
// ---------------------------------------------------------------------------

/** 合法 pin：规范形恰为 64 位小写 hex（允许输入带冒号/空格/大写，比对前归一）。 */
export function isValidLanCertFp(fp: string): boolean {
  const norm: string = normalizeHostFingerprint(fp);
  if (norm.length !== 64) { return false; }
  for (let i = 0; i < norm.length; i++) {
    const ch: number = norm.charCodeAt(i);
    if (!((ch >= 48 && ch <= 57) || (ch >= 97 && ch <= 102))) { return false; }
  }
  return true;
}

function bytesToLowerHex(bytes: Uint8Array): string {
  let out: string = '';
  for (let i = 0; i < bytes.length; i++) {
    const hi: number = (bytes[i] >> 4) & 0x0f;
    const lo: number = bytes[i] & 0x0f;
    out += '0123456789abcdef'.charAt(hi) + '0123456789abcdef'.charAt(lo);
  }
  return out;
}

/** 证书 DER 字节 → SHA-256 小写 hex（64）；与 bridge lanCertificateFingerprint 同口径。 */
export function lanCertFingerprintFromDer(der: Uint8Array): string {
  if (der === undefined || der === null || der.length === 0) { return ''; }
  return bytesToLowerHex(nobleSha256(der));
}

/** 严格校验：pin 合法 + 对端证书 DER SHA-256 与 pin 相等；任何异常/空值一律 false。 */
export function verifyLanCertFingerprint(pinnedFp: string, certDer: Uint8Array): boolean {
  if (!isValidLanCertFp(pinnedFp)) { return false; }
  const actual: string = lanCertFingerprintFromDer(certDer);
  if (actual.length !== 64) { return false; }
  return verifyHostFingerprint(pinnedFp, actual);
}

export interface LanPinResolution {
  ok: boolean;
  reason: string;
  /** 规范形 pin（学习/匹配时有效）。 */
  pin: string;
  /** true = 首次学习（调用方负责持久化；失败必须 fail-closed）。 */
  learned: boolean;
}

/**
 * P1 的 TOFU 判定（纯逻辑）：
 *  - 未携带/非法 lanCertFp → fail-closed（旧 bridge 不直连，回 relay）；
 *  - 本机尚无 pin（空）→ 首次学习（TOFU），由调用方持久化成功后放行；
 *  - 已存 pin 非法（损坏）→ fail-closed（不静默重学）；
 *  - 已存 pin 与 offer 不一致（证书变更/篡改）→ fail-closed（不静默重学）；
 *  - 一致 → 放行。
 */
export function resolveLanCertPin(storedPin: string, offeredPin: string): LanPinResolution {
  if (!isValidLanCertFp(offeredPin)) {
    return { ok: false, reason: 'lan_cert_fp_missing', pin: '', learned: false };
  }
  const offered: string = normalizeHostFingerprint(offeredPin);
  const storedRaw: string = typeof storedPin === 'string' ? storedPin : '';
  if (storedRaw.length === 0) {
    return { ok: true, reason: 'tofu_learn', pin: offered, learned: true };
  }
  if (!isValidLanCertFp(storedRaw)) {
    return { ok: false, reason: 'stored_pin_invalid', pin: '', learned: false };
  }
  if (verifyHostFingerprint(storedRaw, offered)) {
    return { ok: true, reason: 'pin_match', pin: offered, learned: false };
  }
  return { ok: false, reason: 'lan_cert_fp_changed', pin: '', learned: false };
}

/** TOFU pin 持久化端口（SessionService 注入；主机测试用内存实现）。 */
export interface LanCertPinStore {
  load: () => string;
  /** 持久化并回读确认；失败返回 false（调用方 fail-closed）。 */
  save: (fp: string) => Promise<boolean>;
}

// ---------------------------------------------------------------------------
// Keepalive 并入口径：状态标签（并入展示，不改四态判据本身）
// ---------------------------------------------------------------------------

/** 传输维度状态标签（SessionListPage/SettingsPage 展示层用；四态判据仍锚实证时间戳）。
 *  0.3.0 M1：direct-remote 由"准备直连…"占位改为"跨网直连"真态标签。 */
export function transportStatusLabel(transport: string, lang: string = 'zh-Hans'): string {
  const t = uiTexts(lang);
  if (transport === LAN_TRANSPORT_DIRECT_LAN) { return t.transportDirectLan; }
  if (transport === LAN_TRANSPORT_DIRECT_REMOTE) { return t.transportDirectRemote; }
  return t.transportRelay;
}

/**
 * 2026-12-25 需求方UI（与 Android 同口径）：已配对且连接处于 open/authenticated/reconnecting 时显示传输标签；
 * 未配对/离线（disconnected/connecting/error 等）不显示。
 */
export function shouldShowTransportTag(paired: boolean, connection: string): boolean {
  return paired === true && (connection === 'authenticated' || connection === 'open' || connection === 'reconnecting');
}

/**
 * 传输标签种类：仅 green + 直连已建立才显示直连（direct-lan/direct-remote）；
 * 其余（relay、直连未建立/刚断、open/reconnecting）如实显示 relay（中继连接）。
 */
export function transportTagKind(connStatus: string, lanDirectEstablished: boolean, lanTransport: string): string {
  if (connStatus === 'green' && lanDirectEstablished === true) {
    if (lanTransport === LAN_TRANSPORT_DIRECT_LAN) { return LAN_TRANSPORT_DIRECT_LAN; }
    if (lanTransport === LAN_TRANSPORT_DIRECT_REMOTE) { return LAN_TRANSPORT_DIRECT_REMOTE; }
  }
  return LAN_TRANSPORT_RELAY;
}

/** 列表/设置保活卡共用传输标签文案；未配对/离线返回空串（调用方不渲染占位）。 */
export function transportTagLabel(paired: boolean, connection: string, connStatus: string,
  lanDirectEstablished: boolean, lanTransport: string, lang: string = 'zh-Hans'): string {
  if (!shouldShowTransportTag(paired, connection)) { return ''; }
  return transportStatusLabel(transportTagKind(connStatus, lanDirectEstablished, lanTransport), lang);
}

/** F2 徽标口径修复（2026-12-22 裁决）：直连徽标点亮条件从"传输选择状态"改为
 *  isDirectTcpEstablished（直连 wss/TCP 已建立且 device.welcome 已过，即
 *  SessionService.isLanDirectReady()）——TCP ESTABLISHED 才点亮；
 *  仅"LAN transport selected"（管理器迁移到 direct 态但通道未建立）不点亮。 */
export function lanDirectBadgeVisible(connStatus: string, lanDirectEstablished: boolean): boolean {
  return connStatus === 'green' && lanDirectEstablished === true;
}

// ---------------------------------------------------------------------------
// 0.2.5 激活接线（lan-activation-wiring）：设置开关归一 + 本机地址挑选（Kit-free 纯逻辑）
// ---------------------------------------------------------------------------

/** "局域网直连"设置开关归一：仅显式 false 关闭；缺省/undefined/非布尔一律默认开（开启但未配对不激活）。 */
export function normalizeLanDirectEnabled(v: boolean | undefined | null): boolean {
  return v === false ? false : true;
}

/** Preferences 键名（KeyStore loadSettings/saveSettings 用；不在既有冻结清单内）。 */
export const LAN_DIRECT_ENABLED_KEY: string = 'lanDirectEnabled';

/**
 * 0.3.0 M4 srflx 接线：连接组"跨网直连"开关 Preferences 键（默认开——
 * 归一复用 normalizeLanDirectEnabled 语义：仅显式 false 关闭；未配对不激活）。
 */
export const SRFLX_ENABLED_KEY: string = 'srflxEnabled';

/**
 * 本机地址挑选（EntryAbility/AppStore 用 Kit 采集全部地址后调用；本函数 Kit-free 可主机复算）：
 *  - 排除回环（127./::1）、链路本地（169.254./fe80）、空串与畸形；
 *  - IPv4 优先于 IPv6（直连候选一期 bridge 广播以 IPv4 为主）；IPv4 取最后一个（多网卡时
 *    常为最新激活的 LAN 口），IPv6 取第一个非临时地址；
 *  - 全部不可用返回 ''（=不同网段→全走 RELAY，零行为回归口径）。
 */
export function pickLanLocalAddr(addresses: string[]): string {
  let bestV4: string = '';
  let bestV6: string = '';
  if (addresses === undefined || addresses === null) { return ''; }
  for (let i = 0; i < addresses.length; i++) {
    const a: string = addresses[i];
    if (typeof a !== 'string' || a.length === 0) { continue; }
    const v4: number[] = parseIpv4(a);
    if (v4.length === 4) {
      if (v4[0] === 127) { continue; }
      if (v4[0] === 169 && v4[1] === 254) { continue; }
      bestV4 = a;
      continue;
    }
    const v6: string[] = expandIpv6(a);
    if (v6.length === 8) {
      // ::1 回环
      let loopback: boolean = true;
      for (let g = 0; g < 7; g++) { if (v6[g] !== '0000') { loopback = false; break; } }
      if (loopback && v6[7] === '0001') { continue; }
      // fe80::/10 链路本地
      if (v6[0].indexOf('fe8') === 0 || v6[0].indexOf('fe9') === 0
        || v6[0].indexOf('fea') === 0 || v6[0].indexOf('feb') === 0) { continue; }
      if (bestV6.length === 0) { bestV6 = a; }
    }
  }
  if (bestV4.length > 0) { return bestV4; }
  return bestV6;
}

// ---------------------------------------------------------------------------
// 多网卡 LAN 地址挑选（2026-12-25 根因修复）：按接口名过滤虚拟接口 + 优先 wlan/eth + 返回多地址
// ---------------------------------------------------------------------------

export interface LanInterfaceAddr {
  iface: string;
  addr: string;
}

/**
 * 虚拟/非 LAN 接口（不作为本机 LAN 地址）：ancowlan*（星闪/Wi-Fi 辅助）、p2p*、rmnet*（蜂窝）、
 * vpn*、tun*、docker*、br-*、lo*。判断大小写不敏感，空接口名视为未知（不优先、不当虚拟）。
 */
export function isVirtualLanInterface(iface: string): boolean {
  const n: string = typeof iface === 'string' ? iface.toLowerCase() : '';
  if (n.length === 0) { return false; }
  if (n === 'lo' || n.startsWith('lo:')) { return true; }
  const prefixes: string[] = ['ancowlan', 'p2p', 'rmnet', 'vpn', 'tun', 'docker', 'br-'];
  for (let i = 0; i < prefixes.length; i++) {
    if (n.startsWith(prefixes[i])) { return true; }
  }
  return false;
}

/** 真实 LAN 接口优先：wlan* 或 eth*。 */
export function isPreferredLanInterface(iface: string): boolean {
  const n: string = typeof iface === 'string' ? iface.toLowerCase() : '';
  return n.startsWith('wlan') || n.startsWith('eth');
}

function isUsableLocalLanAddr(addr: string): boolean {
  if (typeof addr !== 'string' || addr.length === 0) { return false; }
  const v4: number[] = parseIpv4(addr);
  if (v4.length === 4) {
    if (v4[0] === 127) { return false; }
    if (v4[0] === 169 && v4[1] === 254) { return false; }
    return true;
  }
  const v6: string[] = expandIpv6(addr);
  if (v6.length !== 8) { return false; } // 含 IPv4-mapped/畸形 → 保守忽略
  let loopback: boolean = true;
  for (let g = 0; g < 7; g++) { if (v6[g] !== '0000') { loopback = false; break; } }
  if (loopback && v6[7] === '0001') { return false; }
  if (v6[0].indexOf('fe8') === 0 || v6[0].indexOf('fe9') === 0
    || v6[0].indexOf('fea') === 0 || v6[0].indexOf('feb') === 0) { return false; }
  return true;
}

/**
 * 多网卡 LAN 地址列表挑选（-CHB）：
 *  - 排除虚拟/非 LAN 接口（ancowlan*、p2p*、rmnet*、vpn*、tun*、docker*、br-*、lo*）；
 *  - 若存在 wlan* 或 eth* 的有效地址 → 只返回这些优先接口地址（消除 ancowlan/p2p 干扰）；
 *  - 否则回退所有非虚拟接口的有效地址（IPv4/IPv6；无真实 LAN → 空列表 → host 全拒/保守 relay）；
 *  - 仍过滤回环/链路本地/畸形/IPv4-mapped/空；去重并保持输入顺序。
 * any-subnet-match 由 shouldAttemptCandidate(本地地址列表, host 候选) 完成，不再只取一个 IPv4。
 */
export function pickLanLocalAddrs(ifaces: LanInterfaceAddr[]): string[] {
  const preferred: string[] = [];
  const fallback: string[] = [];
  if (ifaces === undefined || ifaces === null) { return preferred; }
  for (let i = 0; i < ifaces.length; i++) {
    const entry: LanInterfaceAddr = ifaces[i];
    if (entry === undefined || entry === null) { continue; }
    const iface: string = typeof entry.iface === 'string' ? entry.iface : '';
    const addr: string = typeof entry.addr === 'string' ? entry.addr : '';
    if (isVirtualLanInterface(iface)) { continue; }
    if (!isUsableLocalLanAddr(addr)) { continue; }
    if (isPreferredLanInterface(iface)) {
      if (preferred.indexOf(addr) < 0) { preferred.push(addr); }
    } else if (fallback.indexOf(addr) < 0) {
      fallback.push(addr);
    }
  }
  if (preferred.length > 0) { return preferred; }
  return fallback;
}
