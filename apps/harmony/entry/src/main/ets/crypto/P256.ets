/**
 * P256: @noble/curves 1.9.7 的 P-256 群运算 ArkTS 移植（MIT；见同目录 THIRD_PARTY_NOTICES.md）。
 *
 * 来源对应：
 *  - 曲线参数 p/n/a/b/Gx/Gy 来自 @noble/curves src/nist.ts `p256_CURVE`（未改动）。
 *  - Projective 点加/倍点采用 @noble/curves src/abstract/weierstrass.ts 的
 *    Renes–Costello–Batina 完备公式（算法 1/3，eprint 2015/1060），逐行保持相同运算顺序。
 *  - 点解码校验（0x04‖X‖Y、坐标范围、在曲线上、非恒等点）对应原库 fromBytes/assertValid。
 *  - 标量乘 k·P 使用固定 256 位双倍-累加：每步同时算 2R 与 2R+P，按标量位做常量时间选择
 *    （不做秘密相关分支；等价于 noble 的常量时间标量乘语义，未引入新原语）。
 *
 * 只实现 SPAKE2+ 需要的运算：未压缩点编解码、标量乘、点加/点取反/点相减、恒等点判定、标量编解码。
 */
const P: bigint = BigInt('0xffffffff00000001000000000000000000000000ffffffffffffffffffffffff');
const ORDER: bigint = BigInt('0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551');
const A: bigint = BigInt('0xffffffff00000001000000000000000000000000fffffffffffffffffffffffc');
const B: bigint = BigInt('0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b');
const GX: bigint = BigInt('0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296');
const GY: bigint = BigInt('0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5');
const ZERO: bigint = BigInt(0);
const ONE: bigint = BigInt(1);
const TWO: bigint = BigInt(2);
const THREE: bigint = BigInt(3);
const B3: bigint = B * THREE % P;

/** SPAKE2+ P-256 固定常量 M/N（未压缩 65B；与 @cipherman/pake-js p256.M_BYTES/N_BYTES 一致）。 */
export const PAKE_M_HEX: string =
  '04886e2f97ace46e55ba9dd7242579f2993b64e16ef3dcab95afd497333d8fa12f5ff355163e43ce224e0b0e65ff02ac8e5c7be09419c785e0ca547d55a12e2d20';
export const PAKE_N_HEX: string =
  '04d8bbd6c639c62937b04d997f38c3770719c629d7014d49a24b4f98baa1292b4907d60aa6bfade45008a636337f5168c64d9bd36034808cd564490b1e656edbe7';

/** P-256 射影点（X:Y:Z；恒等点 Z=0）。字段只读语义，由本模块函数返回新对象。 */
export interface P256Point {
  X: bigint;
  Y: bigint;
  Z: bigint;
}

function modP(a: bigint): bigint {
  const r: bigint = a % P;
  return r >= ZERO ? r : r + P;
}

function fpAdd(a: bigint, b: bigint): bigint {
  const s: bigint = a + b;
  return s >= P ? s - P : s;
}

function fpSub(a: bigint, b: bigint): bigint {
  const d: bigint = a - b;
  return d < ZERO ? d + P : d;
}

function fpMul(a: bigint, b: bigint): bigint {
  return (a * b) % P;
}

function fpNeg(a: bigint): bigint {
  return a === ZERO ? ZERO : P - a;
}

function fpSqr(a: bigint): bigint {
  return (a * a) % P;
}

/** 模逆（Fermat：a^(p-2) mod p；与 noble modular invert 的数学语义一致）。 */
function fpInv(a: bigint): bigint {
  if (a === ZERO) { throw new Error('p256: zero inverse'); }
  let result: bigint = ONE;
  let base: bigint = a;
  let exp: bigint = P - TWO;
  while (exp > ZERO) {
    if ((exp & ONE) === ONE) { result = (result * base) % P; }
    base = (base * base) % P;
    exp = exp >> ONE;
  }
  return result;
}

function pointIdentity(): P256Point {
  return { X: ZERO, Y: ONE, Z: ZERO };
}

/** 恒等点（无穷远点）判定：Z == 0。 */
export function p256PointIsIdentity(p: P256Point): boolean {
  return p.Z === ZERO;
}

/** 射影点 → 仿射坐标分量；恒等点抛错。 */
function toAffine(p: P256Point): P256Point {
  if (p.Z === ZERO) { throw new Error('p256: identity point'); }
  const zi: bigint = fpInv(p.Z);
  return { X: fpMul(p.X, zi), Y: fpMul(p.Y, zi), Z: ONE };
}

/** 对应 noble abstract/weierstrass.ts Point.double（Renes–Costello–Batina 算法 3）。 */
export function p256PointDouble(p: P256Point): P256Point {
  const X1: bigint = p.X;
  const Y1: bigint = p.Y;
  const Z1: bigint = p.Z;
  let X3: bigint = ZERO;
  let Y3: bigint = ZERO;
  let Z3: bigint = ZERO;
  let t0: bigint = fpMul(X1, X1);
  let t1: bigint = fpMul(Y1, Y1);
  let t2: bigint = fpMul(Z1, Z1);
  let t3: bigint = fpMul(X1, Y1);
  t3 = fpAdd(t3, t3);
  Z3 = fpMul(X1, Z1);
  Z3 = fpAdd(Z3, Z3);
  X3 = fpMul(A, Z3);
  Y3 = fpMul(B3, t2);
  Y3 = fpAdd(X3, Y3);
  X3 = fpSub(t1, Y3);
  Y3 = fpAdd(t1, Y3);
  Y3 = fpMul(X3, Y3);
  X3 = fpMul(t3, X3);
  Z3 = fpMul(B3, Z3);
  t2 = fpMul(A, t2);
  t3 = fpSub(t0, t2);
  t3 = fpMul(A, t3);
  t3 = fpAdd(t3, Z3);
  Z3 = fpAdd(t0, t0);
  t0 = fpAdd(Z3, t0);
  t0 = fpAdd(t0, t2);
  t0 = fpMul(t0, t3);
  Y3 = fpAdd(Y3, t0);
  t2 = fpMul(Y1, Z1);
  t2 = fpAdd(t2, t2);
  t0 = fpMul(t2, t3);
  X3 = fpSub(X3, t0);
  Z3 = fpMul(t2, t1);
  Z3 = fpAdd(Z3, Z3);
  Z3 = fpAdd(Z3, Z3);
  return { X: X3, Y: Y3, Z: Z3 };
}

/** 对应 noble abstract/weierstrass.ts Point.add（Renes–Costello–Batina 算法 1，完备公式）。 */
export function p256PointAdd(p1: P256Point, p2: P256Point): P256Point {
  const X1: bigint = p1.X;
  const Y1: bigint = p1.Y;
  const Z1: bigint = p1.Z;
  const X2: bigint = p2.X;
  const Y2: bigint = p2.Y;
  const Z2: bigint = p2.Z;
  let X3: bigint = ZERO;
  let Y3: bigint = ZERO;
  let Z3: bigint = ZERO;
  let t0: bigint = fpMul(X1, X2);
  let t1: bigint = fpMul(Y1, Y2);
  let t2: bigint = fpMul(Z1, Z2);
  let t3: bigint = fpAdd(X1, Y1);
  let t4: bigint = fpAdd(X2, Y2);
  t3 = fpMul(t3, t4);
  t4 = fpAdd(t0, t1);
  t3 = fpSub(t3, t4);
  t4 = fpAdd(X1, Z1);
  let t5: bigint = fpAdd(X2, Z2);
  t4 = fpMul(t4, t5);
  t5 = fpAdd(t0, t2);
  t4 = fpSub(t4, t5);
  t5 = fpAdd(Y1, Z1);
  X3 = fpAdd(Y2, Z2);
  t5 = fpMul(t5, X3);
  X3 = fpAdd(t1, t2);
  t5 = fpSub(t5, X3);
  Z3 = fpMul(A, t4);
  X3 = fpMul(B3, t2);
  Z3 = fpAdd(X3, Z3);
  X3 = fpSub(t1, Z3);
  Z3 = fpAdd(t1, Z3);
  Y3 = fpMul(X3, Z3);
  t1 = fpAdd(t0, t0);
  t1 = fpAdd(t1, t0);
  t2 = fpMul(A, t2);
  t4 = fpMul(B3, t4);
  t1 = fpAdd(t1, t2);
  t2 = fpSub(t0, t2);
  t2 = fpMul(A, t2);
  t4 = fpAdd(t4, t2);
  t0 = fpMul(t1, t4);
  Y3 = fpAdd(Y3, t0);
  t0 = fpMul(t5, t4);
  X3 = fpMul(t3, X3);
  X3 = fpSub(X3, t0);
  t0 = fpMul(t3, t1);
  Z3 = fpMul(t5, Z3);
  Z3 = fpAdd(Z3, t0);
  return { X: X3, Y: Y3, Z: Z3 };
}

/** 点取反（X, -Y, Z）。 */
export function p256PointNeg(p: P256Point): P256Point {
  return { X: p.X, Y: fpNeg(p.Y), Z: p.Z };
}

/** 点相减 p1 - p2。 */
export function p256PointSub(p1: P256Point, p2: P256Point): P256Point {
  return p256PointAdd(p1, p256PointNeg(p2));
}

function selectCoord(a: bigint, b: bigint, bit: bigint): bigint {
  return a + (b - a) * bit;
}

function selectPoint(a: P256Point, b: P256Point, bit: bigint): P256Point {
  return {
    X: selectCoord(a.X, b.X, bit),
    Y: selectCoord(a.Y, b.Y, bit),
    Z: selectCoord(a.Z, b.Z, bit)
  };
}

function scalarToBits(k: bigint): Uint8Array {
  return p256ScalarToBytes(k);
}

/**
 * 标量乘 k·P（k ∈ [1, n-1]；0 与 >=n 拒绝，与 noble multiply 的 Fn.isValidNot0 一致）。
 * 固定 256 轮：每轮 R=2R；T=R+P；按当前标量位常量时间选择 R 或 T。
 */
export function p256PointMul(p: P256Point, k: bigint): P256Point {
  if (k <= ZERO || k >= ORDER) { throw new Error('p256: invalid scalar'); }
  const bits: Uint8Array = scalarToBits(k);
  let r: P256Point = pointIdentity();
  for (let i = 0; i < 256; i++) {
    const byte: number = bits[i >> 3];
    const bitNum: number = (byte >> (7 - (i & 7))) & 1;
    const bit: bigint = bitNum === 1 ? ONE : ZERO;
    const doubled: P256Point = p256PointDouble(r);
    const added: P256Point = p256PointAdd(doubled, p);
    r = selectPoint(doubled, added, bit);
  }
  return r;
}

/** 生成元 G 的标量乘 k·G（k ∈ [1, n-1]）。 */
export function p256BaseMul(k: bigint): P256Point {
  const g: P256Point = { X: GX, Y: GY, Z: ONE };
  return p256PointMul(g, k);
}

function bytesToBigIntBE(bytes: Uint8Array): bigint {
  let x: bigint = ZERO;
  for (let i = 0; i < bytes.length; i++) {
    x = (x << BigInt(8)) | BigInt(bytes[i]);
  }
  return x;
}

function bigIntToBytesBE(x: bigint, length: number): Uint8Array {
  if (x < ZERO) { throw new Error('p256: negative integer'); }
  const out: Uint8Array = new Uint8Array(length);
  let v: bigint = x;
  for (let i = length - 1; i >= 0; i--) {
    out[i] = Number(v & BigInt(255));
    v = v >> BigInt(8);
  }
  if (v !== ZERO) { throw new Error('p256: integer too large'); }
  return out;
}

/** 32B 大端 → 标量整数（不在此处校验范围；调用方按 noble 语义校验非零与 < n）。 */
export function p256ScalarFromBytes(bytes: Uint8Array): bigint {
  if (bytes.length !== 32) { throw new Error('p256: scalar must be 32 bytes'); }
  return bytesToBigIntBE(bytes);
}

/** 标量整数 → 32B 大端（要求 0 <= k < n）。 */
export function p256ScalarToBytes(k: bigint): Uint8Array {
  if (k < ZERO || k >= ORDER) { throw new Error('p256: scalar out of range'); }
  return bigIntToBytesBE(k, 32);
}

/** 宽字节大端 → 模 n 的 32B 大端（对应 pake-js reduceMod；用于 MHF 输出 40B 分半）。 */
export function p256ReduceModN(bytes: Uint8Array): Uint8Array {
  const x: bigint = bytesToBigIntBE(bytes);
  return p256ScalarToBytes(x % ORDER);
}

/** 曲线阶 n（十进制字符串形式仅供测试/调试，不参与运算）。 */
export function p256OrderHex(): string {
  return ORDER.toString(16);
}

function hexToBytesLocal(hex: string): Uint8Array {
  const out: Uint8Array = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(hex.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

/**
 * 未压缩点解码：必须 65B、首字节 0x04、X/Y < p 且在曲线上（y² = x³ - 3x + b）。
 * 对应 noble fromBytes + assertValid（P-256 cofactor=1，无需子群检查）。拒绝对端发送的压缩点/恒等点。
 */
export function p256PointFromBytes(bytes: Uint8Array): P256Point {
  if (bytes.length !== 65 || bytes[0] !== 0x04) {
    throw new Error('p256: point must be 65-byte uncompressed (0x04)');
  }
  const x: bigint = bytesToBigIntBE(bytes.subarray(1, 33));
  const y: bigint = bytesToBigIntBE(bytes.subarray(33, 65));
  if (x >= P || y >= P) { throw new Error('p256: coordinate out of field'); }
  const left: bigint = fpSqr(y);
  const right: bigint = fpAdd(fpAdd(fpMul(fpSqr(x), x), fpMul(A, x)), B);
  if (left !== right) { throw new Error('p256: point not on curve'); }
  return { X: x, Y: y, Z: ONE };
}

/** 未压缩点编码：0x04‖X32B‖Y32B；恒等点抛错。 */
export function p256PointToBytes(p: P256Point): Uint8Array {
  const a: P256Point = toAffine(p);
  const out: Uint8Array = new Uint8Array(65);
  out[0] = 0x04;
  out.set(bigIntToBytesBE(a.X, 32), 1);
  out.set(bigIntToBytesBE(a.Y, 32), 33);
  return out;
}

/** SPAKE2+ 固定 M/N 点的未压缩字节（启动时解析一次并校验在曲线上）。 */
export function p256PakeMPoint(): P256Point {
  return p256PointFromBytes(hexToBytesLocal(PAKE_M_HEX));
}

export function p256PakeNPoint(): P256Point {
  return p256PointFromBytes(hexToBytesLocal(PAKE_N_HEX));
}
