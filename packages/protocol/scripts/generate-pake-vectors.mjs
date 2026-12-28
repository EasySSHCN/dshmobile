// Generate v2 SPAKE2+ P-256 test vectors (RFC 9383 Appendix C + deterministic cross vector).
// Run after `npm run build` in packages/protocol:
//   node scripts/generate-pake-vectors.mjs
// Output: vectors/v2-pake.json (checked in; consumed by protocol + gateway tests and ArkTS port).
import { writeFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { p256 } from '@cipherman/pake-js/spake2plus'
import * as protocol from '../dist/index.js'

const here = path.dirname(fileURLToPath(import.meta.url))
const outFile = path.resolve(here, '../vectors/v2-pake.json')

const hex = (bytes) => Buffer.from(bytes).toString('hex')
const fromHex = (value) => Uint8Array.from(Buffer.from(value, 'hex'))
const b64u = (bytes) => protocol.b64urlEncode(bytes)

// ---------------------------------------------------------------------------
// 1. RFC 9383 Appendix C: SPAKE2+-P256-SHA256-HKDF-SHA256-HMAC-SHA256
//    https://www.rfc-editor.org/rfc/rfc9383.txt (Appendix C, first vector)
// ---------------------------------------------------------------------------
const rfc = {
  source: 'RFC 9383 Appendix C (SPAKE2+-P256-SHA256-HKDF-SHA256-HMAC-SHA256 test vector)',
  contextUtf8: 'SPAKE2+-P256-SHA256-HKDF-SHA256-HMAC-SHA256 Test Vectors',
  idProverUtf8: 'client',
  idVerifierUtf8: 'server',
  w0: 'bb8e1bbcf3c48f62c08db243652ae55d3e5586053fca77102994f23ad95491b3',
  w1: '7e945f34d78785b8a3ef44d0df5a1a97d6b3b460409a345ca7830387a74b1dba',
  L: '04eb7c9db3d9a9eb1f8adab81b5794c1f13ae3e225efbe91ea487425854c7fc00f00bfedcbd09b2400142d40a14f2064ef31dfaa903b91d1faea7093d835966efd',
  x: 'd1232c8e8693d02368976c174e2088851b8365d0d79a9eee709c6a05a2fad539',
  y: '717a72348a182085109c8d3917d6c43d59b224dc6a7fc4f0483232fa6516d8b3',
  shareP: '04ef3bd051bf78a2234ec0df197f7828060fe9856503579bb1733009042c15c0c1de127727f418b5966afadfdd95a6e4591d171056b333dab97a79c7193e341727',
  shareV: '04c0f65da0d11927bdf5d560c69e1d7d939a05b0e88291887d679fcadea75810fb5cc1ca7494db39e82ff2f50665255d76173e09986ab46742c798a9a68437b048',
  Z: '04bbfce7dd7f277819c8da21544afb7964705569bdf12fb92aa388059408d50091a0c5f1d3127f56813b5337f9e4e67e2ca633117a4fbd559946ab474356c41839',
  V: '0458bf27c6bca011c9ce1930e8984a797a3419797b936629a5a937cf2f11c8b9514b82b993da8a46e664f23db7c01edc87faa530db01c2ee405230b18997f16b68',
  K_main: '4c59e1ccf2cfb961aa31bd9434478a1089b56cd11542f53d3576fb6c2a438a29',
  K_confirmP: '871ae3f7b78445e34438fb284504240239031c39d80ac23eb5ab9be5ad6db58a',
  K_confirmV: 'ccd53c7c1fa37b64a462b40db8be101cedcf838950162902054e644b400f1680',
  confirmP: '926cc713504b9b4d76c9162ded04b5493e89109f6d89462cd33adc46fda27527',
  confirmV: '9747bcc4f8fe9f63defee53ac9b07876d907d55047e6ff2def2e7529089d3e68',
  K_shared: '0c5f8ccd1413423a54f6c1fb26ff01534a87f893779c6e68666d772bfd91f3e7',
}

// Self-check the RFC vector against pake-js before writing the file.
function eq(name, actual, expected) {
  const a = typeof actual === 'string' ? actual : hex(actual)
  if (a !== expected) {
    throw new Error(`RFC vector mismatch for ${name}:\n  actual   ${a}\n  expected ${expected}`)
  }
}
const w0 = fromHex(rfc.w0)
const w1 = fromHex(rfc.w1)
eq('L', p256.registerVerifier(w1), rfc.L)
const started = p256.__clientStartWithScalar(w0, BigInt('0x' + rfc.x))
eq('shareP', started.shareP, rfc.shareP)
const responded = p256.__serverRespondWithScalar(
  { w0, L: fromHex(rfc.L), shareP: fromHex(rfc.shareP) },
  BigInt('0x' + rfc.y),
)
eq('shareV', responded.shareV, rfc.shareV)
eq('Z(server)', responded.Z, rfc.Z)
eq('V(server)', responded.V, rfc.V)
const finished = p256.clientFinish({ w0, w1, x: started.x, shareV: fromHex(rfc.shareV) })
eq('Z(client)', finished.Z, rfc.Z)
eq('V(client)', finished.V, rfc.V)
const rfcKeys = p256.deriveKeys({
  context: Buffer.from(rfc.contextUtf8, 'utf8'),
  idProver: Buffer.from(rfc.idProverUtf8, 'utf8'),
  idVerifier: Buffer.from(rfc.idVerifierUtf8, 'utf8'),
  w0,
  shareP: fromHex(rfc.shareP),
  shareV: fromHex(rfc.shareV),
  Z: fromHex(rfc.Z),
  V: fromHex(rfc.V),
})
eq('K_main', rfcKeys.K_main, rfc.K_main)
eq('K_confirmP', rfcKeys.K_confirmP, rfc.K_confirmP)
eq('K_confirmV', rfcKeys.K_confirmV, rfc.K_confirmV)
eq('confirmP', rfcKeys.confirmP, rfc.confirmP)
eq('confirmV', rfcKeys.confirmV, rfc.confirmV)
eq('K_shared', rfcKeys.K_shared, rfc.K_shared)
eq('verifyConfirmation(confirmP)', p256.verifyConfirmation(rfcKeys.confirmP, fromHex(rfc.confirmP)) ? 'true' : 'false', 'true')

// ---------------------------------------------------------------------------
// 2. Deterministic cross vector for our v2 invite / MHF / context / pairingSecret
// ---------------------------------------------------------------------------
const code = '01234567'
const salt = Uint8Array.from({ length: 16 }, (_, i) => i)
const pidBytes = Uint8Array.from({ length: 16 }, (_, i) => 0x10 + i)
const hostPubBytes = Uint8Array.from({ length: 32 }, (_, i) => 0xa0 + i)
const hostPub = b64u(hostPubBytes)
const hostFp = protocol.hostFingerprintFromPublicKey(hostPubBytes)
const relay = 'wss://relay.example.test/dsh-mobile'
const exp = 1797650000
const pid = b64u(pidBytes)
const idP = protocol.PAKE.ID_PROVER_PREFIX + pid
const idV = protocol.PAKE.ID_VERIFIER_PREFIX + pid
const invite = {
  v: 2,
  mode: 'pake',
  relay,
  pid,
  hostPub,
  hostFp,
  exp,
  pake: {
    suite: protocol.PAKE_SUITE,
    salt: b64u(salt),
    idP,
    idV,
    mhf: { name: 'scrypt', N: 16384, r: 8, p: 1, dkLen: 80 },
  },
  code,
}
const mhfOutput = protocol.derivePakeMhf(code, salt, idP, idV)
const scalars = p256.deriveScalars(mhfOutput)
const L = p256.registerVerifier(scalars.w1)
const xHex = '11'.repeat(32)
const yHex = '22'.repeat(32)
const cStart = p256.__clientStartWithScalar(scalars.w0, BigInt('0x' + xHex))
const sResp = p256.__serverRespondWithScalar(
  { w0: scalars.w0, L, shareP: cStart.shareP },
  BigInt('0x' + yHex),
)
const cFinish = p256.clientFinish({ w0: scalars.w0, w1: scalars.w1, x: cStart.x, shareV: sResp.shareV })
if (hex(cFinish.Z) !== hex(sResp.Z) || hex(cFinish.V) !== hex(sResp.V)) {
  throw new Error('cross vector Z/V mismatch')
}
const context = protocol.buildPakeContextFromInvite(invite)
const keys = p256.deriveKeys({
  context,
  idProver: Buffer.from(idP, 'utf8'),
  idVerifier: Buffer.from(idV, 'utf8'),
  w0: scalars.w0,
  shareP: cStart.shareP,
  shareV: sResp.shareV,
  Z: sResp.Z,
  V: sResp.V,
})
const pairingSecret = protocol.derivePairingSecretFromPake(keys.K_shared, context)

const vector = {
  version: 2,
  generatedBy: 'DshMobile/packages/protocol/scripts/generate-pake-vectors.mjs',
  note: 'All byte strings are hex unless a field name ends with B64 or Utf8. w0/w1 are RFC-style big-endian scalar bytes; shareP/shareV/Z/V/L are 65-byte uncompressed P-256 points.',
  rfc9383P256Sha256: rfc,
  cross: {
    inputs: {
      code,
      saltHex: hex(salt),
      saltB64: b64u(salt),
      pidHex: hex(pidBytes),
      pidB64: pid,
      hostPubHex: hex(hostPubBytes),
      hostPubB64: hostPub,
      hostFpB64: hostFp,
      relay,
      exp,
      suite: protocol.PAKE_SUITE,
      idP,
      idV,
      mhfCanonical: protocol.PAKE.MHF_CANONICAL,
      xHex,
      yHex,
      inviteJson: JSON.stringify(invite),
    },
    contextHex: hex(context),
    mhfInputHex: hex(protocol.buildPakeMhfInput(code, idP, idV)),
    mhfOutputHex: hex(mhfOutput),
    w0Hex: hex(scalars.w0),
    w1Hex: hex(scalars.w1),
    LHex: hex(L),
    sharePHex: hex(cStart.shareP),
    shareVHex: hex(sResp.shareV),
    ZHex: hex(sResp.Z),
    VHex: hex(sResp.V),
    K_mainHex: hex(keys.K_main),
    K_confirmPHex: hex(keys.K_confirmP),
    K_confirmVHex: hex(keys.K_confirmV),
    K_sharedHex: hex(keys.K_shared),
    confirmPHex: hex(keys.confirmP),
    confirmVHex: hex(keys.confirmV),
    pairingSecretHex: hex(pairingSecret),
    pairingSecretB64: b64u(pairingSecret),
  },
}

writeFileSync(outFile, JSON.stringify(vector, null, 2) + '\n', 'utf8')
console.log(`wrote ${outFile}`)
console.log(`rfc9383 verified: K_main=${rfc.K_main.slice(0, 16)}... L=${rfc.L.slice(0, 16)}...`)
console.log(`cross: pairingSecret=${vector.cross.pairingSecretHex}`)
