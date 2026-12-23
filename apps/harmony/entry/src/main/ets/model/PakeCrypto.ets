/**
 * PakeCrypto：SPAKE2+（RFC 9383，P-256/SHA-256/HKDF-SHA-256/HMAC-SHA-256）客户端密码编排。
 *
 * 逐字节对齐 Node 参考（DshMobile/packages/protocol/src/pairing.ts 与 @cipherman/pake-js@0.1.1）：
 *  - MHF 输入编码：domain‖u32be(len)‖code‖u32be(len)‖idP‖u32be(len)‖idV（协议应用层编码，不是原语）。
 *  - scrypt N=16384,r=8,p=1,dkLen=80；w0/w1 = 40B 大端 mod n → 32B 大端。
 *  - SPAKE2+ transcript：lv64(context)‖lv64(idProver)‖lv64(idVerifier)‖lv64(M)‖lv64(N)‖lv64(shareP)‖
 *    lv64(shareV)‖lv64(Z)‖lv64(V)‖lv64(w0)（u64 小端长度前缀；与 pake-js 相同，不是 protocol 的 u32be transcript）。
 *  - K_main=SHA256(TT)；K_confirmP/V=HKDF(K_main,"","ConfirmationKeys",64) 分段；
 *    K_shared=HKDF(K_main,"","SharedKey",32)；confirmP=HMAC(K_confirmP,shareV)；confirmV=HMAC(K_confirmV,shareP)。
 *  - pairingSecret=HKDF-SHA256(K_shared, salt=SHA256(context), info="dsh-mobile/v2|pairing-secret", 16)。
 *  - 曲线/哈希全部来自移植的 noble 库（见 crypto/P256.ets、crypto/NobleHashes.ets）；本文件只做编排。
 */
import { Limits } from '../common/Limits';
import { P256Point, p256BaseMul, p256PakeMPoint, p256PakeNPoint, p256PointAdd, p256PointIsIdentity,
  p256PointMul, p256PointToBytes, p256PointFromBytes, p256ReduceModN, p256ScalarFromBytes,
  p256ScalarToBytes, p256PointSub } from '../crypto/P256';
import { ctBytesEqual, nobleHkdfSha256, nobleHmacSha256, nobleScrypt, nobleSha256 } from '../crypto/NobleHashes';
import { concatBytes, encodeTranscript, utf8Encode } from './Protocol';
import {
  PAKE_V2_CONTEXT_DOMAIN,
  PAKE_V2_ID_PROVER_PREFIX,
  PAKE_V2_ID_VERIFIER_PREFIX,
  PAKE_V2_MHF_CANONICAL,
  PAKE_V2_MHF_DKLEN,
  PAKE_V2_MHF_N,
  PAKE_V2_MHF_P,
  PAKE_V2_MHF_R,
  PAKE_V2_PAIRING_SECRET_INFO,
  PAKE_V2_PW_DOMAIN,
  PAKE_V2_SUITE
} from './PairingScanLogic';

/** v2 邀请的解析后视图（严格 schema 见 PakeClient.parsePakeInviteV2）。 */
export interface PakeInviteV2 {
  v: number;
  mode: string;
  relay: string;
  pid: string;
  hostPub: string;
  hostFp: string;
  exp: number;
  suite: string;
  salt: string;
  idP: string;
  idV: string;
  /** 内嵌 code 归一化后的 8 位数字；无内嵌时为空串（embedCode=false 需手动输入）。 */
  embeddedCode: string;
}

export interface PakeScalarMaterial {
  w0: Uint8Array;
  w1: Uint8Array;
  mhfOutput: Uint8Array;
  L: Uint8Array;
}

export interface PakeStartResult {
  x: Uint8Array;
  shareP: Uint8Array;
}

export interface PakeFinishResult {
  Z: Uint8Array;
  V: Uint8Array;
}

export interface PakeKeySchedule {
  K_main: Uint8Array;
  K_confirmP: Uint8Array;
  K_confirmV: Uint8Array;
  K_shared: Uint8Array;
  confirmP: Uint8Array;
  confirmV: Uint8Array;
}

function u32be(n: number): Uint8Array {
  return new Uint8Array([(n >>> 24) & 255, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]);
}

function u64le(n: number): Uint8Array {
  const out: Uint8Array = new Uint8Array(8);
  let x: number = n;
  for (let i = 0; i < 8; i++) {
    out[i] = x & 255;
    x = Math.floor(x / 256);
  }
  return out;
}

function lvU64(bytes: Uint8Array): Uint8Array {
  return concatBytes([u64le(bytes.length), bytes]);
}

function scalarOf(bytes: Uint8Array): bigint {
  if (bytes.length !== 32) { throw new Error('pake: scalar must be 32 bytes'); }
  const v: bigint = p256ScalarFromBytes(bytes);
  if (v === BigInt(0)) { throw new Error('pake: zero scalar'); }
  p256ScalarToBytes(v);
  return v;
}

/** MHF 输入：dsh-mobile/v2|pake-pw| || u32be(len(code)) || code || u32be(len(idP)) || idP || u32be(len(idV)) || idV。 */
export function buildPakeMhfInput(code: string, idP: string, idV: string): Uint8Array {
  if (!/^[0-9]{8}$/.test(code)) { throw new Error('pake: bad code'); }
  const codeBytes: Uint8Array = utf8Encode(code);
  const idPBytes: Uint8Array = utf8Encode(idP);
  const idVBytes: Uint8Array = utf8Encode(idV);
  return concatBytes([
    utf8Encode(PAKE_V2_PW_DOMAIN), u32be(codeBytes.length), codeBytes,
    u32be(idPBytes.length), idPBytes,
    u32be(idVBytes.length), idVBytes
  ]);
}

/** scrypt(P, salt, N=16384, r=8, p=1, dkLen=80)。 */
export function derivePakeMhf(code: string, salt: Uint8Array, idP: string, idV: string): Uint8Array {
  if (salt.length !== 16) { throw new Error('pake: salt length'); }
  const input: Uint8Array = buildPakeMhfInput(code, idP, idV);
  return nobleScrypt(input, salt, PAKE_V2_MHF_N, PAKE_V2_MHF_R, PAKE_V2_MHF_P,
    PAKE_V2_MHF_DKLEN, Limits.PAKE_SCRYPT_MAXMEM);
}

/** 80B MHF 输出 → w0/w1/L（pake-js deriveScalars + registerVerifier）。 */
export function derivePakeScalars(mhfOutput: Uint8Array): PakeScalarMaterial {
  if (mhfOutput.length < 80 || mhfOutput.length % 2 !== 0) {
    throw new Error('pake: mhf output length');
  }
  const half: number = mhfOutput.length / 2;
  const w0: Uint8Array = p256ReduceModN(mhfOutput.subarray(0, half));
  const w1: Uint8Array = p256ReduceModN(mhfOutput.subarray(half));
  const w0s: bigint = scalarOf(w0);
  const w1s: bigint = scalarOf(w1);
  const L: Uint8Array = p256PointToBytes(p256BaseMul(w1s));
  return { w0: w0, w1: w1, mhfOutput: mhfOutput, L: L };
}

/** 构造 context（protocol encodeTranscript，u32be 长度前缀；与 Node buildPakeContext 一致）。 */
export function buildPakeContext(invite: PakeInviteV2): Uint8Array {
  return encodeTranscript(PAKE_V2_CONTEXT_DOMAIN, [
    invite.suite, invite.relay, invite.pid, invite.hostPub, invite.hostFp, String(invite.exp),
    invite.salt, invite.idP, invite.idV, PAKE_V2_MHF_CANONICAL
  ]);
}

/** 期望的 idP/idV 前缀绑定。 */
export function expectedPakeIdP(pid: string): string {
  return PAKE_V2_ID_PROVER_PREFIX + pid;
}

export function expectedPakeIdV(pid: string): string {
  return PAKE_V2_ID_VERIFIER_PREFIX + pid;
}

/** 确定性/随机 x 的 clientStart：shareP = x·G + w0·M。 */
export function pakeStartWithScalar(w0: Uint8Array, x: Uint8Array): PakeStartResult {
  const w0s: bigint = scalarOf(w0);
  const xs: bigint = scalarOf(x);
  const shareP: P256Point = p256PointAdd(p256BaseMul(xs), p256PointMul(p256PakeMPoint(), w0s));
  return { x: x, shareP: p256PointToBytes(shareP) };
}

/** 采样非零标量 x：48B 大端 mod n，重试最多 64 次（与 pake-js sampleScalar 相同）。 */
export function samplePakeScalar(randomBytes: (n: number) => Uint8Array): Uint8Array {
  for (let tries = 0; tries < 64; tries++) {
    const wide: Uint8Array = randomBytes(48);
    if (wide.length !== 48) { throw new Error('pake: rng length'); }
    const s: Uint8Array = p256ReduceModN(wide);
    let zero: boolean = true;
    for (let i = 0; i < s.length; i++) { if (s[i] !== 0) { zero = false; break; } }
    if (!zero) { return s; }
  }
  throw new Error('pake: failed to sample scalar');
}

/** clientFinish：Z = x·(shareV − w0·N)，V = w1·(shareV − w0·N)；恒等点拒绝。 */
export function pakeClientFinish(w0: Uint8Array, w1: Uint8Array, x: Uint8Array,
  shareV: Uint8Array): PakeFinishResult {
  const w0s: bigint = scalarOf(w0);
  const w1s: bigint = scalarOf(w1);
  const xs: bigint = scalarOf(x);
  const y: P256Point = p256PointFromBytes(shareV);
  const yMinus: P256Point = p256PointSub(y, p256PointMul(p256PakeNPoint(), w0s));
  const z: P256Point = p256PointMul(yMinus, xs);
  const v: P256Point = p256PointMul(yMinus, w1s);
  if (p256PointIsIdentity(z) || p256PointIsIdentity(v)) {
    throw new Error('pake: degenerate point');
  }
  return { Z: p256PointToBytes(z), V: p256PointToBytes(v) };
}

/** SPAKE2+ transcript（lv64 前缀，与 pake-js core.ts transcript 一致）。 */
export function buildPakeTranscript(context: Uint8Array, idProver: Uint8Array, idVerifier: Uint8Array,
  w0: Uint8Array, shareP: Uint8Array, shareV: Uint8Array, Z: Uint8Array, V: Uint8Array): Uint8Array {
  const m: Uint8Array = new Uint8Array(65);
  const n: Uint8Array = new Uint8Array(65);
  m[0] = 0x04;
  n[0] = 0x04;
  m.set(p256PointToBytes(p256PakeMPoint()).subarray(1), 1);
  n.set(p256PointToBytes(p256PakeNPoint()).subarray(1), 1);
  return concatBytes([
    lvU64(context), lvU64(idProver), lvU64(idVerifier), lvU64(m), lvU64(n),
    lvU64(shareP), lvU64(shareV), lvU64(Z), lvU64(V), lvU64(w0)
  ]);
}

/** deriveKeys（pake-js core.ts keySchedule + computeConfirmations）。 */
export function derivePakeKeys(context: Uint8Array, idProver: Uint8Array, idVerifier: Uint8Array,
  w0: Uint8Array, shareP: Uint8Array, shareV: Uint8Array, Z: Uint8Array, V: Uint8Array): PakeKeySchedule {
  const tt: Uint8Array = buildPakeTranscript(context, idProver, idVerifier, w0, shareP, shareV, Z, V);
  const kMain: Uint8Array = nobleSha256(tt);
  const empty: Uint8Array = new Uint8Array(0);
  const confirmKeys: Uint8Array = nobleHkdfSha256(kMain, empty, utf8Encode('ConfirmationKeys'), 64);
  const kConfirmP: Uint8Array = confirmKeys.subarray(0, 32);
  const kConfirmV: Uint8Array = confirmKeys.subarray(32, 64);
  const kShared: Uint8Array = nobleHkdfSha256(kMain, empty, utf8Encode('SharedKey'), 32);
  const confirmP: Uint8Array = nobleHmacSha256(kConfirmP, shareV);
  const confirmV: Uint8Array = nobleHmacSha256(kConfirmV, shareP);
  return {
    K_main: kMain, K_confirmP: kConfirmP, K_confirmV: kConfirmV, K_shared: kShared,
    confirmP: confirmP, confirmV: confirmV
  };
}

/** pairingSecret = HKDF-SHA256(K_shared, salt=SHA-256(context), info=dsh-mobile/v2|pairing-secret, 16)。 */
export function derivePairingSecret(kShared: Uint8Array, context: Uint8Array): Uint8Array {
  const salt: Uint8Array = nobleSha256(context);
  return nobleHkdfSha256(kShared, salt, utf8Encode(PAKE_V2_PAIRING_SECRET_INFO), 16);
}

/** 常量时间比较（复用 NobleHashes 实现）。 */
export function pakeBytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  return ctBytesEqual(a, b);
}

/** 当前套件名（测试/展示方便）。 */
export function pakeSuiteName(): string {
  return PAKE_V2_SUITE;
}
