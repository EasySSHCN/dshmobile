/**
 * v2 pairing PAKE adapter (SPAKE2+ / RFC 9383, P-256) on top of
 * @cipherman/pake-js@0.1.1 (MIT, pre-1.0, no independent audit).
 *
 * - Suite: SPAKE2PLUS-P256-SHA256-HKDF-SHA256-HMAC-SHA256
 * - MHF: scrypt(N=16384, r=8, p=1, dkLen=80) over the app-layer encoded code + identities
 * - Roles: phone = prover (holds w1); gateway = verifier (stores w0, L=w1*G, never w1)
 * - pairingSecret = HKDF-SHA256(K_shared, salt=SHA-256(context), info="dsh-mobile/v2|pairing-secret", 16)
 *
 * No new primitives are implemented here; P-256 group operations and the SPAKE2+
 * transcript/key schedule come from pake-js/@noble-curves. Only production APIs are
 * used here (never the __*WithScalar test helpers).
 */

import { createHash, randomInt, scryptSync } from 'node:crypto'
import { p256 } from '@cipherman/pake-js/spake2plus'
import {
  E2EError,
  b64urlDecode,
  b64urlEncode,
  hkdfSha256,
  randomBytesBuffer,
} from './keys.js'

export const PAKE_SUITE = 'SPAKE2PLUS-P256-SHA256-HKDF-SHA256-HMAC-SHA256' as const

export const PAKE = {
  CODE_LENGTH: 8,
  CODE_MODULUS: 100_000_000,
  SALT_BYTES: 16,
  SHARE_BYTES: 65,
  CONFIRM_BYTES: 32,
  MHF_DK_LEN: 80,
  MHF_N: 16384,
  MHF_R: 8,
  MHF_P: 1,
  MHF_MAXMEM: 64 * 1024 * 1024,
  PW_DOMAIN: 'dsh-mobile/v2|pake-pw|',
  CONTEXT_DOMAIN: 'dsh-mobile/v2|pake',
  ID_PROVER_PREFIX: 'dsh-mobile/v2|device|',
  ID_VERIFIER_PREFIX: 'dsh-mobile/v2|host|',
  MHF_CANONICAL: 'scrypt:N=16384,r=8,p=1,dkLen=80',
  PAIRING_SECRET_INFO: 'dsh-mobile/v2|pairing-secret',
  PAIRING_SECRET_BYTES: 16,
} as const

export type PakeMhfParams = {
  name: 'scrypt'
  N: 16384
  r: 8
  p: 1
  dkLen: 80
}

export type PakeParams = {
  suite: string
  salt: string
  idP: string
  idV: string
  mhf: PakeMhfParams
}

export type PakeQrPayloadV2 = {
  v: 2
  mode: 'pake'
  relay: string
  pid: string
  hostPub: string
  hostFp: string
  exp: number
  pake: PakeParams
  code?: string
  /** A1 opt-in local confirmation gate marker (absent/false = legacy auto-confirm). */
  requireLocalSasConfirm?: boolean
}

/** Password-derived verifier material. `w1` must be discarded by the host after L is computed. */
export type PakeVerifierMaterial = {
  w0: Buffer
  w1: Buffer
  L: Buffer
}

/** 8-digit cryptographic random code, uniformly 00000000–99999999. */
export function generatePakeCode(): string {
  return String(randomInt(0, PAKE.CODE_MODULUS)).padStart(PAKE.CODE_LENGTH, '0')
}

export function normalizePakeCode(value: unknown, field = 'code'): string {
  if (typeof value !== 'string') {
    throw new E2EError('pairing_bad_qr', { field, rule: 'code_type' })
  }
  const digits = value.replace(/[ -]/g, '')
  if (!/^[0-9]{8}$/.test(digits)) {
    throw new E2EError('pairing_bad_qr', { field, rule: 'code_format' })
  }
  return digits
}

export function formatPakeCode(code: string): string {
  return `${code.slice(0, 4)} ${code.slice(4)}`
}

function u32be(value: number): Buffer {
  const out = Buffer.alloc(4)
  out.writeUInt32BE(value, 0)
  return out
}

/**
 * MHF input (identical on phone and gateway):
 *   "dsh-mobile/v2|pake-pw|" || u32be(len(code)) || code || u32be(len(idP)) || idP || u32be(len(idV)) || idV
 */
export function buildPakeMhfInput(code: string, idP: string, idV: string): Buffer {
  const normalized = normalizePakeCode(code, 'code')
  const codeBytes = Buffer.from(normalized, 'ascii')
  const idPBytes = Buffer.from(idP, 'utf8')
  const idVBytes = Buffer.from(idV, 'utf8')
  return Buffer.concat([
    Buffer.from(PAKE.PW_DOMAIN, 'ascii'),
    u32be(codeBytes.length),
    codeBytes,
    u32be(idPBytes.length),
    idPBytes,
    u32be(idVBytes.length),
    idVBytes,
  ])
}

export function derivePakeMhf(code: string, salt: Uint8Array, idP: string, idV: string): Buffer {
  if (!(salt instanceof Uint8Array) || salt.length !== PAKE.SALT_BYTES) {
    throw new E2EError('schema_invalid', { field: 'salt', rule: 'length' })
  }
  const input = buildPakeMhfInput(code, idP, idV)
  return scryptSync(input, Buffer.from(salt), PAKE.MHF_DK_LEN, {
    N: PAKE.MHF_N,
    r: PAKE.MHF_R,
    p: PAKE.MHF_P,
    maxmem: PAKE.MHF_MAXMEM,
  })
}

/** code + salt → scrypt → (w0, w1, L). Caller must scrub w1. */
export function derivePakeVerifierMaterial(
  code: string,
  salt: Uint8Array,
  idP: string,
  idV: string,
): PakeVerifierMaterial {
  const mhfOutput = derivePakeMhf(code, salt, idP, idV)
  try {
    const { w0, w1 } = p256.deriveScalars(mhfOutput)
    const L = p256.registerVerifier(w1)
    return { w0: Buffer.from(w0), w1: Buffer.from(w1), L: Buffer.from(L) }
  } catch (error) {
    if (error instanceof E2EError) throw error
    throw new E2EError('pake_failed', { field: 'code', rule: 'derive' })
  } finally {
    mhfOutput.fill(0)
  }
}

/** PAKE context transcript: domain + 4-byte big-endian length-prefixed UTF-8 fields. */
export function buildPakeContext(params: {
  suite: string
  relay: string
  pid: string
  hostPub: string
  hostFp: string
  exp: number
  pake: PakeParams
}): Buffer {
  const fields = [
    params.suite,
    params.relay,
    params.pid,
    params.hostPub,
    params.hostFp,
    String(params.exp),
    params.pake.salt,
    params.pake.idP,
    params.pake.idV,
    PAKE.MHF_CANONICAL,
  ]
  const parts: Buffer[] = []
  for (const field of [PAKE.CONTEXT_DOMAIN, ...fields]) {
    const bytes = Buffer.from(field, 'utf8')
    parts.push(u32be(bytes.length), bytes)
  }
  return Buffer.concat(parts)
}

export function buildPakeContextFromInvite(invite: PakeQrPayloadV2): Buffer {
  return buildPakeContext({
    suite: invite.pake.suite,
    relay: invite.relay,
    pid: invite.pid,
    hostPub: invite.hostPub,
    hostFp: invite.hostFp,
    exp: invite.exp,
    pake: invite.pake,
  })
}

/** pairingSecret = HKDF-SHA256(K_shared, salt=SHA-256(context), info="dsh-mobile/v2|pairing-secret", 16). */
export function derivePairingSecretFromPake(kShared: Uint8Array, context: Uint8Array): Buffer {
  const salt = createHash('sha256').update(Buffer.from(context)).digest()
  return hkdfSha256(
    Buffer.from(kShared),
    salt,
    Buffer.from(PAKE.PAIRING_SECRET_INFO, 'utf8'),
    PAKE.PAIRING_SECRET_BYTES,
  )
}

export type PakeServerPending = {
  expectedConfirmP: Buffer
  pairingSecret: Buffer
}

/**
 * Verifier side: process shareP → (shareV, confirmV) + pending confirmation material.
 * Output buffers are copies; sensitive intermediates are scrubbed before returning.
 */
export function pakeServerRespond(input: {
  w0: Uint8Array
  L: Uint8Array
  shareP: Uint8Array
  context: Uint8Array
  idP: string
  idV: string
}): { shareV: Buffer; confirmV: Buffer; pending: PakeServerPending } {
  let y: Uint8Array | undefined
  let Z: Uint8Array | undefined
  let V: Uint8Array | undefined
  let K_main: Uint8Array | undefined
  let K_confirmP: Uint8Array | undefined
  let K_confirmV: Uint8Array | undefined
  let K_shared: Uint8Array | undefined
  try {
    const responded = p256.serverRespond({ w0: input.w0, L: input.L, shareP: input.shareP })
    y = responded.y
    Z = responded.Z
    V = responded.V
    const keys = p256.deriveKeys({
      context: input.context,
      idProver: Buffer.from(input.idP, 'utf8'),
      idVerifier: Buffer.from(input.idV, 'utf8'),
      w0: input.w0,
      shareP: input.shareP,
      shareV: responded.shareV,
      Z: responded.Z,
      V: responded.V,
    })
    K_main = keys.K_main
    K_confirmP = keys.K_confirmP
    K_confirmV = keys.K_confirmV
    K_shared = keys.K_shared
    return {
      shareV: Buffer.from(responded.shareV),
      confirmV: Buffer.from(keys.confirmV),
      pending: {
        expectedConfirmP: Buffer.from(keys.confirmP),
        pairingSecret: derivePairingSecretFromPake(keys.K_shared, input.context),
      },
    }
  } catch (error) {
    if (error instanceof E2EError) throw error
    throw new E2EError('pake_failed', { field: 'shareP', rule: 'pake' })
  } finally {
    for (const buf of [y, Z, V, K_main, K_confirmP, K_confirmV, K_shared]) {
      if (buf instanceof Uint8Array) buf.fill(0)
    }
  }
}

/** Constant-time confirmation MAC check (delegates to pake-js ctEqual). */
export function verifyPakeConfirm(expected: Uint8Array, received: Uint8Array): boolean {
  return p256.verifyConfirmation(expected, received)
}

export function decodePakeShare(value: string, field: string): Buffer {
  const raw = b64urlDecode(value, { bytes: PAKE.SHARE_BYTES, field })
  if (raw[0] !== 0x04) {
    throw new E2EError('schema_invalid', { field, rule: 'uncompressed_point' })
  }
  return raw
}

export function newPakeSalt(): Buffer {
  return randomBytesBuffer(PAKE.SALT_BYTES)
}

export { b64urlEncode }
