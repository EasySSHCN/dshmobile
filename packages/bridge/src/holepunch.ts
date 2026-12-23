/**
 * holepunch.ts：打洞会话凭据（设计稿 §2.3/§6 四层防护的候选层）。
 *
 * - iceUfrag/icePwd：每代 gen 随机生成（≥16 安全字符，随 gen 轮换，TTL 后作废），
 *   填入 srflx 候选经 relay 信令下发给手机；
 * - MESSAGE-INTEGRITY：HMAC-SHA1(icePwd, 打洞探测报文)——防第三方借 bridge 的
 *   开放端口做反射放大、防伪造候选探测；
 * - gen/ttl 防回放：只认当前代凭据，旧 gen 凭据即时作废（authority 单槽）。
 * 打洞连通性检查本体属 阶段 批次；本件只出凭据签发/校验纯逻辑（bridge 侧编解码契约）。
 */
import { createHmac } from 'node:crypto';

export const ICE_UFRAG_MIN_LENGTH = 16;
export const ICE_PWD_MIN_LENGTH = 16;
/** RFC 5389 MESSAGE-INTEGRITY = HMAC-SHA1（20B）。 */
export const MESSAGE_INTEGRITY_BYTES = 20;

export interface IceCredentials {
  readonly ufrag: string;
  readonly pwd: string;
}

const SAFE_ALPHABET = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

function randomSafeText(length: number, random: () => number): string {
  let out = '';
  for (let i = 0; i < length; i += 1) {
    out += SAFE_ALPHABET[Math.floor(random() * SAFE_ALPHABET.length) % SAFE_ALPHABET.length];
  }
  return out;
}

/** 随机凭据对（可注入随机源；生产 random 默认 Math.random 之上由 Bridge 注入）。 */
export function newIceCredentials(random: () => number = Math.random): IceCredentials {
  return { ufrag: randomSafeText(20, random), pwd: randomSafeText(24, random) };
}

/** MESSAGE-INTEGRITY 计算（HMAC-SHA1(icePwd, bytes)，20B 原始输出）。 */
export function computeProbeHmac(icePwd: string, bytes: Uint8Array): Buffer {
  return createHmac('sha1', icePwd).update(Buffer.from(bytes)).digest();
}

export interface IceVerifyInput {
  readonly gen: number;
  readonly ufrag: string;
  readonly pwd: string;
  /** 探测报文字节（HMAC 计算对象）。 */
  readonly body: Uint8Array;
  /** 报文声称携带的 MESSAGE-INTEGRITY（20B）。 */
  readonly hmac: Uint8Array;
}

export type IceVerifyResult =
  | { readonly ok: true }
  | { readonly ok: false; readonly reason: 'gen_stale' | 'cred_mismatch' | 'hmac_mismatch' };

/**
 * 单槽凭据权威：只保留当前 gen 的凭据。新 gen 签发即作废旧 gen（防回放红线）；
 * 校验三步：gen 匹配 → ufrag/pwd 匹配 → HMAC 匹配。
 */
export class IceCredentialAuthority {
  private currentGen = -1;
  private current?: IceCredentials;
  private readonly random: () => number;

  constructor(random: () => number = Math.random) {
    this.random = random;
  }

  /** 签发（或轮换）某代凭据；同 gen 幂等返回同一对。 */
  issue(gen: number): IceCredentials {
    if (this.currentGen === gen && this.current !== undefined) return this.current;
    const credentials = newIceCredentials(this.random);
    this.currentGen = gen;
    this.current = credentials;
    return credentials;
  }

  get generation(): number {
    return this.currentGen;
  }

  /** 当前代凭据（未签发返回 undefined；不外泄给非当前代查询）。 */
  credentialsFor(gen: number): IceCredentials | undefined {
    return this.currentGen === gen ? this.current : undefined;
  }

  /** 连通性检查三步校验（阶段 打洞探测入口；此处为 bridge 侧纯逻辑契约）。 */
  verify(input: IceVerifyInput): IceVerifyResult {
    if (input.gen !== this.currentGen || this.current === undefined) return { ok: false, reason: 'gen_stale' };
    if (input.ufrag !== this.current.ufrag || input.pwd !== this.current.pwd) {
      return { ok: false, reason: 'cred_mismatch' };
    }
    const expected = computeProbeHmac(this.current.pwd, input.body);
    if (expected.length !== input.hmac.length) return { ok: false, reason: 'hmac_mismatch' };
    for (let i = 0; i < expected.length; i += 1) {
      if (expected[i] !== input.hmac[i]) return { ok: false, reason: 'hmac_mismatch' };
    }
    return { ok: true };
  }
}
