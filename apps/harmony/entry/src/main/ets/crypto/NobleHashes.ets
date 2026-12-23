/**
 * NobleHashes: @noble/hashes 1.8.0 子集的 ArkTS 移植（MIT；见同目录 THIRD_PARTY_NOTICES.md）。
 *
 * 来源与对应关系（逐行对照原库 src）：
 *  - SHA-256 压缩函数/常量、HMAC、HKDF、PBKDF2、scrypt（Salsa20/8、BlockMix、ROMix）全部来自
 *    @noble/hashes 1.8.0：sha2.ts、hmac.ts、hkdf.ts、pbkdf2.ts、scrypt.ts、utils.ts。
 *  - 仅为 ArkTS 严格模式做了显式类型化与“整消息哈希”整理；算法步骤/常量未改（非自研原语）。
 *
 * 为什么不直接用 CryptoArchitectureKit 的 SCRYPT：ScryptSpec 自 API 18 才提供，而本 APP
 * compatibleSdkVersion 为 12；且主机向量测试需要与 ArkTS 源码同源逐字节复算。纯 JS 移植在两端一致。
 */
function concat(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out: Uint8Array = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

function rotr(x: number, n: number): number {
  return (x >>> n) | (x << (32 - n));
}

function chi(x: number, y: number, z: number): number {
  return (x & y) ^ (~x & z);
}

function maj(x: number, y: number, z: number): number {
  return (x & y) ^ (x & z) ^ (y & z);
}

/** SHA-256 轮常量（FIPS 180-4；与 @noble/hashes sha2.ts SHA256_K 相同）。 */
const SHA256_K: Uint32Array = new Uint32Array([
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
]);

/** SHA-256 初始向量（与 @noble/hashes sha2.ts SHA256_IV 相同）。 */
const SHA256_IV: Uint32Array = new Uint32Array([
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
]);

function sha256Compress(state: Uint32Array, block: DataView, offset: number, w: Uint32Array): void {
  for (let i = 0; i < 16; i++) {
    w[i] = block.getUint32(offset + i * 4, false);
  }
  for (let i = 16; i < 64; i++) {
    const w15: number = w[i - 15];
    const w2: number = w[i - 2];
    const s0: number = rotr(w15, 7) ^ rotr(w15, 18) ^ (w15 >>> 3);
    const s1: number = rotr(w2, 17) ^ rotr(w2, 19) ^ (w2 >>> 10);
    w[i] = (s1 + w[i - 7] + s0 + w[i - 16]) | 0;
  }
  let a: number = state[0] | 0;
  let b: number = state[1] | 0;
  let c: number = state[2] | 0;
  let d: number = state[3] | 0;
  let e: number = state[4] | 0;
  let f: number = state[5] | 0;
  let g: number = state[6] | 0;
  let h: number = state[7] | 0;
  for (let i = 0; i < 64; i++) {
    const sigma1: number = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
    const t1: number = (h + sigma1 + chi(e, f, g) + SHA256_K[i] + w[i]) | 0;
    const sigma0: number = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
    const t2: number = (sigma0 + maj(a, b, c)) | 0;
    h = g;
    g = f;
    f = e;
    e = (d + t1) | 0;
    d = c;
    c = b;
    b = a;
    a = (t1 + t2) | 0;
  }
  state[0] = (state[0] + a) | 0;
  state[1] = (state[1] + b) | 0;
  state[2] = (state[2] + c) | 0;
  state[3] = (state[3] + d) | 0;
  state[4] = (state[4] + e) | 0;
  state[5] = (state[5] + f) | 0;
  state[6] = (state[6] + g) | 0;
  state[7] = (state[7] + h) | 0;
}

/** SHA-256（整消息）。 */
export function nobleSha256(data: Uint8Array): Uint8Array {
  const len: number = data.length;
  const padLen: number = ((len + 9 + 63) >> 6) << 6;
  const msg: Uint8Array = new Uint8Array(padLen);
  msg.set(data, 0);
  msg[len] = 0x80;
  const view: DataView = new DataView(msg.buffer);
  const bitLenHi: number = Math.floor(len / 536870912);
  const bitLenLo: number = (len * 8) >>> 0;
  view.setUint32(padLen - 8, bitLenHi, false);
  view.setUint32(padLen - 4, bitLenLo, false);
  const state: Uint32Array = new Uint32Array(8);
  for (let i = 0; i < 8; i++) { state[i] = SHA256_IV[i]; }
  const w: Uint32Array = new Uint32Array(64);
  for (let off = 0; off < padLen; off += 64) {
    sha256Compress(state, view, off, w);
  }
  const out: Uint8Array = new Uint8Array(32);
  const outView: DataView = new DataView(out.buffer);
  for (let i = 0; i < 8; i++) {
    outView.setUint32(i * 4, state[i], false);
  }
  w.fill(0);
  state.fill(0);
  return out;
}

/** HMAC-SHA256（与 @noble/hashes hmac.ts 等价；blockLen=64，outputLen=32）。 */
export function nobleHmacSha256(key: Uint8Array, data: Uint8Array): Uint8Array {
  const k: Uint8Array = key.length > 64 ? nobleSha256(key) : key;
  const pad: Uint8Array = new Uint8Array(64);
  pad.set(k, 0);
  for (let i = 0; i < 64; i++) { pad[i] ^= 0x36; }
  const inner: Uint8Array = nobleSha256(concat(pad, data));
  for (let i = 0; i < 64; i++) { pad[i] ^= 0x36 ^ 0x5c; }
  const out: Uint8Array = nobleSha256(concat(pad, inner));
  pad.fill(0);
  inner.fill(0);
  return out;
}

/** HKDF-SHA256（RFC 5869；salt 为空时按 RFC 用 32 个 0 字节，与 Node crypto.hkdfSync 一致）。 */
export function nobleHkdfSha256(ikm: Uint8Array, salt: Uint8Array, info: Uint8Array, length: number): Uint8Array {
  if (!Number.isSafeInteger(length) || length < 0 || length > 255 * 32) {
    throw new Error('hkdf: invalid length');
  }
  let realSalt: Uint8Array = salt;
  if (realSalt.length === 0) {
    realSalt = new Uint8Array(32);
  }
  const prk: Uint8Array = nobleHmacSha256(realSalt, ikm);
  const out: Uint8Array = new Uint8Array(length);
  if (length === 0) { return out; }
  let prev: Uint8Array = new Uint8Array(0);
  let filled: number = 0;
  let counter: number = 1;
  while (filled < length) {
    const input: Uint8Array = new Uint8Array(prev.length + info.length + 1);
    input.set(prev, 0);
    input.set(info, prev.length);
    input[input.length - 1] = counter & 0xff;
    prev = nobleHmacSha256(prk, input);
    const take: number = Math.min(prev.length, length - filled);
    out.set(prev.subarray(0, take), filled);
    filled += take;
    counter++;
  }
  return out;
}

/** PBKDF2-HMAC-SHA256（与 @noble/hashes pbkdf2.ts 等价）。 */
export function noblePbkdf2Sha256(password: Uint8Array, salt: Uint8Array, c: number, dkLen: number): Uint8Array {
  if (!Number.isSafeInteger(c) || c < 1) { throw new Error('pbkdf2: c must be >= 1'); }
  const blocks: number = Math.ceil(dkLen / 32);
  const out: Uint8Array = new Uint8Array(blocks * 32);
  const saltBlock: Uint8Array = new Uint8Array(salt.length + 4);
  saltBlock.set(salt, 0);
  const saltView: DataView = new DataView(saltBlock.buffer);
  for (let b = 1; b <= blocks; b++) {
    saltView.setUint32(salt.length, b, false);
    let u: Uint8Array = nobleHmacSha256(password, saltBlock);
    const t: Uint8Array = new Uint8Array(u.length);
    t.set(u, 0);
    for (let i = 1; i < c; i++) {
      u = nobleHmacSha256(password, u);
      for (let j = 0; j < t.length; j++) { t[j] ^= u[j]; }
    }
    out.set(t, (b - 1) * 32);
  }
  return out.subarray(0, dkLen);
}

function rotl(x: number, n: number): number {
  return (x << n) | (x >>> (32 - n));
}

/**
 * scrypt Salsa20/8 + block mix；逐行对应 @noble/hashes scrypt.ts 的 XorAndSalsa/BlockMix。
 * 注：noble 原实现在小端主机直接复用 Uint32Array 视图；这里显式按小端读写字节，
 * 与 Node x64 / 鸿蒙 arm64（均小端）上的 noble 结果一致。
 */
function xorAndSalsa(prev: Uint32Array, piStart: number, input: Uint32Array, iiStart: number,
  out: Uint32Array, oiStart: number): void {
  let pi: number = piStart;
  let ii: number = iiStart;
  const y00: number = prev[pi++] ^ input[ii++];
  const y01: number = prev[pi++] ^ input[ii++];
  const y02: number = prev[pi++] ^ input[ii++];
  const y03: number = prev[pi++] ^ input[ii++];
  const y04: number = prev[pi++] ^ input[ii++];
  const y05: number = prev[pi++] ^ input[ii++];
  const y06: number = prev[pi++] ^ input[ii++];
  const y07: number = prev[pi++] ^ input[ii++];
  const y08: number = prev[pi++] ^ input[ii++];
  const y09: number = prev[pi++] ^ input[ii++];
  const y10: number = prev[pi++] ^ input[ii++];
  const y11: number = prev[pi++] ^ input[ii++];
  const y12: number = prev[pi++] ^ input[ii++];
  const y13: number = prev[pi++] ^ input[ii++];
  const y14: number = prev[pi++] ^ input[ii++];
  const y15: number = prev[pi++] ^ input[ii++];
  let x00: number = y00;
  let x01: number = y01;
  let x02: number = y02;
  let x03: number = y03;
  let x04: number = y04;
  let x05: number = y05;
  let x06: number = y06;
  let x07: number = y07;
  let x08: number = y08;
  let x09: number = y09;
  let x10: number = y10;
  let x11: number = y11;
  let x12: number = y12;
  let x13: number = y13;
  let x14: number = y14;
  let x15: number = y15;
  for (let i = 0; i < 8; i += 2) {
    x04 ^= rotl(x00 + x12 | 0, 7); x08 ^= rotl(x04 + x00 | 0, 9);
    x12 ^= rotl(x08 + x04 | 0, 13); x00 ^= rotl(x12 + x08 | 0, 18);
    x09 ^= rotl(x05 + x01 | 0, 7); x13 ^= rotl(x09 + x05 | 0, 9);
    x01 ^= rotl(x13 + x09 | 0, 13); x05 ^= rotl(x01 + x13 | 0, 18);
    x14 ^= rotl(x10 + x06 | 0, 7); x02 ^= rotl(x14 + x10 | 0, 9);
    x06 ^= rotl(x02 + x14 | 0, 13); x10 ^= rotl(x06 + x02 | 0, 18);
    x03 ^= rotl(x15 + x11 | 0, 7); x07 ^= rotl(x03 + x15 | 0, 9);
    x11 ^= rotl(x07 + x03 | 0, 13); x15 ^= rotl(x11 + x07 | 0, 18);
    x01 ^= rotl(x00 + x03 | 0, 7); x02 ^= rotl(x01 + x00 | 0, 9);
    x03 ^= rotl(x02 + x01 | 0, 13); x00 ^= rotl(x03 + x02 | 0, 18);
    x06 ^= rotl(x05 + x04 | 0, 7); x07 ^= rotl(x06 + x05 | 0, 9);
    x04 ^= rotl(x07 + x06 | 0, 13); x05 ^= rotl(x04 + x07 | 0, 18);
    x11 ^= rotl(x10 + x09 | 0, 7); x08 ^= rotl(x11 + x10 | 0, 9);
    x09 ^= rotl(x08 + x11 | 0, 13); x10 ^= rotl(x09 + x08 | 0, 18);
    x12 ^= rotl(x15 + x14 | 0, 7); x13 ^= rotl(x12 + x15 | 0, 9);
    x14 ^= rotl(x13 + x12 | 0, 13); x15 ^= rotl(x14 + x13 | 0, 18);
  }
  let oi: number = oiStart;
  out[oi++] = (y00 + x00) | 0;
  out[oi++] = (y01 + x01) | 0;
  out[oi++] = (y02 + x02) | 0;
  out[oi++] = (y03 + x03) | 0;
  out[oi++] = (y04 + x04) | 0;
  out[oi++] = (y05 + x05) | 0;
  out[oi++] = (y06 + x06) | 0;
  out[oi++] = (y07 + x07) | 0;
  out[oi++] = (y08 + x08) | 0;
  out[oi++] = (y09 + x09) | 0;
  out[oi++] = (y10 + x10) | 0;
  out[oi++] = (y11 + x11) | 0;
  out[oi++] = (y12 + x12) | 0;
  out[oi++] = (y13 + x13) | 0;
  out[oi++] = (y14 + x14) | 0;
  out[oi++] = (y15 + x15) | 0;
}

function blockMix(input: Uint32Array, iiStart: number, out: Uint32Array, oiStart: number, r: number): void {
  let head: number = oiStart;
  let tail: number = oiStart + 16 * r;
  let ii: number = iiStart;
  for (let i = 0; i < 16; i++) {
    out[tail + i] = input[ii + (2 * r - 1) * 16 + i];
  }
  for (let i = 0; i < r; i++) {
    // 与 @noble/hashes scrypt.ts BlockMix 相同顺序：
    // XorAndSalsa(out, tail, input, ii, out, head);
    // if (i > 0) tail += 16;
    // XorAndSalsa(out, head, input, ii + 16, out, tail);
    // 循环末尾 head += 16, ii += 32（等价原库 for 更新 + 实参 ii += 16）。
    xorAndSalsa(out, tail, input, ii, out, head);
    if (i > 0) { tail += 16; }
    xorAndSalsa(out, head, input, ii + 16, out, tail);
    ii += 32;
    head += 16;
  }
}

function bytesToU32LE(bytes: Uint8Array): Uint32Array {
  const out: Uint32Array = new Uint32Array(bytes.length / 4);
  for (let i = 0; i < out.length; i++) {
    out[i] = bytes[i * 4] | (bytes[i * 4 + 1] << 8) | (bytes[i * 4 + 2] << 16) | (bytes[i * 4 + 3] << 24);
  }
  return out;
}

function u32LEToBytes(words: Uint32Array): Uint8Array {
  const out: Uint8Array = new Uint8Array(words.length * 4);
  for (let i = 0; i < words.length; i++) {
    const w: number = words[i];
    out[i * 4] = w & 255;
    out[i * 4 + 1] = (w >>> 8) & 255;
    out[i * 4 + 2] = (w >>> 16) & 255;
    out[i * 4 + 3] = (w >>> 24) & 255;
  }
  return out;
}

/** scrypt（RFC 7914）；语义/参数校验与 @noble/hashes scrypt.ts 同步版本一致。 */
export function nobleScrypt(password: Uint8Array, salt: Uint8Array, N: number, r: number, p: number,
  dkLen: number, maxmem: number): Uint8Array {
  const blockSize: number = 128 * r;
  const blockSize32: number = blockSize / 4;
  if (!Number.isSafeInteger(N) || N <= 1 || (N & (N - 1)) !== 0 || N > 4294967296) {
    throw new Error('scrypt: bad N');
  }
  if (!Number.isSafeInteger(r) || r < 1 || !Number.isSafeInteger(p) || p < 0) {
    throw new Error('scrypt: bad r/p');
  }
  if (!Number.isSafeInteger(dkLen) || dkLen < 0 || dkLen > 4294967295 * 32) {
    throw new Error('scrypt: bad dkLen');
  }
  const memUsed: number = blockSize * (N + p);
  if (memUsed > maxmem) {
    throw new Error('scrypt: maxmem exceeded');
  }
  const B: Uint8Array = noblePbkdf2Sha256(password, salt, 1, blockSize * p);
  const B32: Uint32Array = bytesToU32LE(B);
  const V: Uint32Array = new Uint32Array(blockSize32 * N);
  const tmp: Uint32Array = new Uint32Array(blockSize32);
  for (let pi = 0; pi < p; pi++) {
    const P0: number = blockSize32 * pi;
    for (let i = 0; i < blockSize32; i++) { V[i] = B32[P0 + i]; }
    let pos: number = 0;
    for (let i = 0; i < N - 1; i++) {
      blockMix(V, pos, V, pos + blockSize32, r);
      pos += blockSize32;
    }
    blockMix(V, (N - 1) * blockSize32, B32, P0, r);
    for (let i = 0; i < N; i++) {
      const j: number = B32[P0 + blockSize32 - 16] % N;
      for (let k = 0; k < blockSize32; k++) {
        tmp[k] = B32[P0 + k] ^ V[j * blockSize32 + k];
      }
      blockMix(tmp, 0, B32, P0, r);
    }
  }
  const bBytes: Uint8Array = u32LEToBytes(B32);
  const result: Uint8Array = noblePbkdf2Sha256(password, bBytes, 1, dkLen);
  B32.fill(0);
  V.fill(0);
  tmp.fill(0);
  return result;
}

/** 常量时间比较（长度不同直接 false，与 pake-js ctEqual 一致）。 */
export function ctBytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) { return false; }
  let diff: number = 0;
  for (let i = 0; i < a.length; i++) { diff |= a[i] ^ b[i]; }
  return diff === 0;
}
