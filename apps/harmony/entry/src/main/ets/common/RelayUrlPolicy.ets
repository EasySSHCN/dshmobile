/**
 * 中继地址传输策略（纯逻辑，主机测试可直接复算）。
 *
 * 发布构建（BuildProfile.DEBUG === false）：
 *   - 只接受 wss://（与 0.2.1 及协议校验一致：长度 <= MAX_RELAY_URL_BYTES，不含 '@' / '|'）。
 *
 * 调试构建（BuildProfile.DEBUG === true）额外允许：
 *   - ws://127.0.0.1[:port][/path] —— 仅用于隔离验收栈 + `hdc rport tcp:PORT tcp:PORT`
 *     （设备本机回环端口经 hdc 转发到 PC 上的本地隔离 relay，见 docs/0.2.2-Harmony隔离栈验收准备-20261220.md）。
 *   - 只接受字面主机 127.0.0.1；localhost、127.0.0.2、局域网/公网地址、带 userinfo/@、query、fragment、
 *     空白/反斜杠一律拒绝；端口必须为 1..65535 的十进制数字（不接受前导 0）。
 *
 * 开关默认关闭（模块加载即关闭）；只有 EntryAbility.onCreate 在调试构建里以
 * `BuildProfile.DEBUG === true` 显式调用 setDebugLoopbackWsEnabled(true)。release 构建中
 * BuildProfile.DEBUG 恒为 false，不会打开该开关。本文件不 import 系统 Kit，可在主机侧 tsc 复算。
 */
import { Limits } from './Limits';

let debugLoopbackWsEnabled: boolean = false;

/** 仅供入口在调试构建中调用；参数必须严格等于 true 才开启。 */
export function setDebugLoopbackWsEnabled(enabled: boolean): void {
  debugLoopbackWsEnabled = enabled === true;
}

/** 当前是否允许调试回环 ws（主机测试可断言默认 false / release 构建不调用）。 */
export function isDebugLoopbackWsEnabled(): boolean {
  return debugLoopbackWsEnabled;
}

/** wss:// 规则（与既有校验逐字一致）。 */
export function isWssRelayUrl(relay: string): boolean {
  return typeof relay === 'string' && relay.startsWith('wss://') && relay.length <= Limits.MAX_RELAY_URL_BYTES
    && relay.indexOf('@') < 0 && relay.indexOf('|') < 0;
}

/**
 * 调试回环 ws 规则：ws://127.0.0.1[:port][/path]。
 * 不检查 debug 开关本身（由 isRelayUrlAllowed 组合），便于单测分别验证形状与开关。
 */
export function isLoopbackWsRelayUrl(relay: string): boolean {
  if (typeof relay !== 'string') { return false; }
  if (relay.length === 0 || relay.length > Limits.MAX_RELAY_URL_BYTES) { return false; }
  if (relay.indexOf('@') >= 0 || relay.indexOf('|') >= 0 || relay.indexOf('?') >= 0 || relay.indexOf('#') >= 0) {
    return false;
  }
  for (let i = 0; i < relay.length; i++) {
    const code: number = relay.charCodeAt(i);
    if (code <= 0x20 || code === 0x5c || code === 0x7f) { return false; }
  }
  const prefix: string = 'ws://127.0.0.1';
  if (!relay.startsWith(prefix)) { return false; }
  let rest: string = relay.substring(prefix.length);
  if (rest.length === 0 || rest.charAt(0) === '/') { return true; }
  if (rest.charAt(0) !== ':') { return false; }
  rest = rest.substring(1);
  let i: number = 0;
  while (i < rest.length) {
    const ch: string = rest.charAt(i);
    if (ch < '0' || ch > '9') { break; }
    i++;
  }
  if (i === 0 || i > 5) { return false; }
  const portText: string = rest.substring(0, i);
  if (portText.charAt(0) === '0') { return false; }
  const port: number = Number(portText);
  if (!Number.isInteger(port) || port < 1 || port > 65535) { return false; }
  rest = rest.substring(i);
  return rest.length === 0 || rest.charAt(0) === '/';
}

/** 最终判定：wss:// 始终允许；ws:// 仅当调试构建开关已开启且地址严格为回环 127.0.0.1。 */
export function isRelayUrlAllowed(relay: string): boolean {
  if (isWssRelayUrl(relay)) { return true; }
  return debugLoopbackWsEnabled === true && isLoopbackWsRelayUrl(relay);
}

/**
 * 0.2.5 直连一期（前期裁定/前期裁定/前期裁定 接缝点五处白名单口径的第 +1 项，独立函数不改 wss 规则）：
 * LAN 直连 endpoint 校验——只接受 `wss://<IP 字面量>[:port]`（bridge lan-listener，
 * 自签证书 + 配对 hostFp pin，见 model/LanTransportLogic.verifyHostFingerprint）。
 * 严格口径：
 *  - 必须 wss://（前期裁定 安全严格不降级：token 永不出 TLS，禁止 ws:// 明文直连）；
 *  - 主机必须是 IPv4/IPv6 字面量（禁域名/localhost/userinfo/query/fragment/反斜杠/空白）；
 *  - 禁 127.*、169.254.*（候选层已滤，此处再兜底）；端口 1..65535 十进制无前导 0；
 *  - 路径只允许空或以 / 开头的合法片段（bridge lan-listener 无 relay /v1/ws/* 路径语义）。
 */
export function isLanDirectUrl(url: string): boolean {
  if (typeof url !== 'string') { return false; }
  if (url.length === 0 || url.length > Limits.MAX_RELAY_URL_BYTES) { return false; }
  if (url.indexOf('@') >= 0 || url.indexOf('|') >= 0 || url.indexOf('?') >= 0 || url.indexOf('#') >= 0) {
    return false;
  }
  for (let i = 0; i < url.length; i++) {
    const code: number = url.charCodeAt(i);
    if (code <= 0x20 || code === 0x5c || code === 0x7f) { return false; }
  }
  if (!url.startsWith('wss://')) { return false; }
  let rest: string = url.substring('wss://'.length);
  if (rest.length === 0) { return false; }
  // 切出 host[:port] 与 path
  const slash: number = rest.indexOf('/');
  let path: string = '';
  if (slash >= 0) {
    path = rest.substring(slash);
    rest = rest.substring(0, slash);
  }
  if (rest.length === 0) { return false; }
  let host: string = '';
  // IPv6 [..]:port 形式
  if (rest.charAt(0) === '[') {
    const close: number = rest.indexOf(']');
    if (close < 0) { return false; }
    host = rest.substring(0, close + 1);
    const portText: string = rest.substring(close + 1);
    if (portText.length === 0 || portText.charAt(0) !== ':') { return false; }
    if (!isDecimalPort(portText.substring(1))) { return false; }
  } else {
    // IPv4:host 必须带显式端口（bridge lan-listener 动态端口，无 443 默认语义）
    const colon: number = rest.lastIndexOf(':');
    if (colon < 0) { return false; }
    host = rest.substring(0, colon);
    if (!isDecimalPort(rest.substring(colon + 1))) { return false; }
  }
  if (!isIpLiteral(host)) { return false; }
  if (isLoopbackAddress(host) || isLinkLocalAddress(host)) { return false; }
  return path.length === 0 || path.charAt(0) === '/';
}

function isDecimalPort(text: string): boolean {
  if (text.length === 0 || text.length > 5) { return false; }
  for (let i = 0; i < text.length; i++) {
    const ch: string = text.charAt(i);
    if (ch < '0' || ch > '9') { return false; }
  }
  if (text.charAt(0) === '0') { return false; }
  const port: number = Number(text);
  return Number.isInteger(port) && port >= 1 && port <= 65535;
}

function isLoopbackAddress(addr: string): boolean {
  if (addr.startsWith('127.')) { return true; }
  if (addr === '::1' || addr === '[::1]') { return true; }
  return false;
}

function isLinkLocalAddress(addr: string): boolean {
  if (addr.startsWith('169.254.')) { return true; }
  return addr.toLowerCase().startsWith('[fe80');
}

/** IP 字面量（IPv4 点分或 [IPv6] 方括号形式；域名/localhost 一律 false）。 */
function isIpLiteral(host: string): boolean {
  if (host.startsWith('[')) {
    if (!host.endsWith(']') || host.length < 4) { return false; }
    return expandIpv6Shape(host.substring(1, host.length - 1));
  }
  const parts: string[] = host.split('.');
  if (parts.length !== 4) { return false; }
  for (let i = 0; i < 4; i++) {
    const p: string = parts[i];
    if (p.length === 0 || p.length > 3) { return false; }
    for (let j = 0; j < p.length; j++) {
      const ch: string = p.charAt(j);
      if (ch < '0' || ch > '9') { return false; }
    }
    if (Number(p) > 255) { return false; }
    if (p.length > 1 && p.charAt(0) === '0') { return false; }
  }
  return true;
}

function expandIpv6Shape(addr: string): boolean {
  const lower: string = addr.toLowerCase();
  const groups: string[] = lower.split(':');
  let sawEmpty: boolean = false;
  let real: number = 0;
  for (let i = 0; i < groups.length; i++) {
    const g: string = groups[i];
    if (g.length === 0) {
      if (sawEmpty || i === groups.length - 1 || i === 0) { return false; }
      sawEmpty = true;
      continue;
    }
    if (g.length > 4) { return false; }
    for (let j = 0; j < g.length; j++) {
      const ch: string = g.charAt(j);
      if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) { return false; }
    }
    real++;
  }
  if (sawEmpty) { return real >= 1 && real <= 7; }
  return real === 8;
}
