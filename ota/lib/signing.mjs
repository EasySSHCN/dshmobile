// Ed25519 sign/verify over raw manifest bytes with Node built-in crypto only.
// `.sig` encoding: strict standard base64 of the 64-byte raw Ed25519 signature,
// exactly 88 ASCII characters (one trailing '='), no whitespace and no newline.

import {
  createHash,
  createPrivateKey,
  createPublicKey,
  generateKeyPairSync,
  sign,
  verify,
} from 'node:crypto';
import fs from 'node:fs';
import {
  ED25519_SPKI_DER_PREFIX_HEX,
  KEY_ID_PREFIX,
  MANIFEST_SIG_URL,
  MANIFEST_URL,
  PRODUCTION_PUBKEY_STATUSES,
  PUBLIC_KEY_BYTES,
  PUBLIC_KEY_ENCODING,
  PUBKEY_SCHEMA_ID,
  SIGNATURE_ALGORITHM,
  SIGNATURE_BASE64_LENGTH,
  SIGNATURE_BYTES,
  SIGNATURE_ENCODING,
} from './constants.mjs';
import { isPlainObject } from './manifest.mjs';

const SPKI_PREFIX = Buffer.from(ED25519_SPKI_DER_PREFIX_HEX, 'hex');
const BASE64_RE = /^[A-Za-z0-9+/]+={0,2}$/;

export function generateEd25519KeyPair() {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  return { publicKey, privateKey };
}

export function exportPrivateKeyPem(privateKey) {
  return privateKey.export({ format: 'pem', type: 'pkcs8' });
}

export function rawPublicKeyBytes(publicKey) {
  const key = publicKey instanceof Object && typeof publicKey.export === 'function' ? publicKey : null;
  if (key === null) throw new TypeError('publicKey KeyObject required');
  const der = key.export({ format: 'der', type: 'spki' });
  if (!Buffer.isBuffer(der) || der.length !== SPKI_PREFIX.length + PUBLIC_KEY_BYTES || !der.subarray(0, SPKI_PREFIX.length).equals(SPKI_PREFIX)) {
    throw new Error('unexpected Ed25519 SPKI encoding');
  }
  return der.subarray(SPKI_PREFIX.length);
}

export function exportPublicKeyRawBase64(publicKey) {
  return rawPublicKeyBytes(publicKey).toString('base64');
}

export function exportPublicKeySpkiDerBase64(publicKey) {
  return publicKey.export({ format: 'der', type: 'spki' }).toString('base64');
}

export function publicKeyObjectFromRawBase64(rawBase64) {
  const raw = decodeStrictBase64(rawBase64, PUBLIC_KEY_BYTES);
  const der = Buffer.concat([SPKI_PREFIX, raw]);
  return createPublicKey({ key: der, format: 'der', type: 'spki' });
}

export function keyIdFromRawPublicKey(rawBase64) {
  const raw = decodeStrictBase64(rawBase64, PUBLIC_KEY_BYTES);
  const fingerprint = createHash('sha256').update(raw).digest('hex');
  return `${KEY_ID_PREFIX}${fingerprint.slice(0, 16)}`;
}

export function buildPublicKeyDocument({ publicKey, createdAt, status = 'active', keyId }) {
  const rawBase64 = exportPublicKeyRawBase64(publicKey);
  const id = keyId ?? keyIdFromRawPublicKey(rawBase64);
  return {
    schema: PUBKEY_SCHEMA_ID,
    algorithm: SIGNATURE_ALGORITHM,
    keyId: id,
    publicKey: rawBase64,
    publicKeyEncoding: PUBLIC_KEY_ENCODING,
    publicKeySpkiDerBase64: exportPublicKeySpkiDerBase64(publicKey),
    signatureEncoding: SIGNATURE_ENCODING,
    signatureBytes: SIGNATURE_BYTES,
    manifestUrl: MANIFEST_URL,
    manifestSigUrl: MANIFEST_SIG_URL,
    createdAt,
    status,
  };
}

export function validatePublicKeyDocument(doc) {
  const errors = [];
  if (!isPlainObject(doc)) {
    return { ok: false, errors: [{ code: 'pubkey_not_object', path: '', message: 'public key document must be an object' }] };
  }
  if (doc.schema !== PUBKEY_SCHEMA_ID) errors.push({ code: 'pubkey_schema_invalid', path: 'schema', message: `schema must be ${PUBKEY_SCHEMA_ID}` });
  if (doc.algorithm !== SIGNATURE_ALGORITHM) errors.push({ code: 'pubkey_algorithm_invalid', path: 'algorithm', message: `algorithm must be ${SIGNATURE_ALGORITHM}` });
  if (doc.signatureEncoding !== SIGNATURE_ENCODING) errors.push({ code: 'pubkey_sig_encoding_invalid', path: 'signatureEncoding', message: `signatureEncoding must be ${SIGNATURE_ENCODING}` });
  if (typeof doc.status !== 'string' || !PRODUCTION_PUBKEY_STATUSES.includes(doc.status)) {
    errors.push({
      code: 'pubkey_status_invalid',
      path: 'status',
      message: `status must be one of ${PRODUCTION_PUBKEY_STATUSES.join(', ')}`,
    });
  }
  if (typeof doc.keyId !== 'string' || !doc.keyId.startsWith(KEY_ID_PREFIX)) errors.push({ code: 'pubkey_keyid_invalid', path: 'keyId', message: 'keyId invalid' });
  try {
    const raw = decodeStrictBase64(doc.publicKey, PUBLIC_KEY_BYTES);
    const expectedKeyId = keyIdFromRawPublicKey(raw.toString('base64'));
    if (typeof doc.keyId === 'string' && doc.keyId !== expectedKeyId) {
      errors.push({ code: 'pubkey_keyid_mismatch', path: 'keyId', message: 'keyId does not match public key fingerprint' });
    }
    if (doc.publicKeySpkiDerBase64 !== undefined) {
      const spki = Buffer.from(doc.publicKeySpkiDerBase64, 'base64');
      if (!spki.subarray(0, SPKI_PREFIX.length).equals(SPKI_PREFIX) || !spki.subarray(SPKI_PREFIX.length).equals(raw)) {
        errors.push({ code: 'pubkey_spki_mismatch', path: 'publicKeySpkiDerBase64', message: 'SPKI public key does not match raw publicKey' });
      }
    }
  } catch {
    errors.push({ code: 'pubkey_invalid', path: 'publicKey', message: 'publicKey must be strict base64 of 32 bytes' });
  }
  return { ok: errors.length === 0, errors };
}

export function decodeStrictBase64(text, expectedBytes) {
  if (typeof text !== 'string') {
    const e = new Error('base64 must be a string');
    e.reason = 'signature_encoding_invalid';
    throw e;
  }
  if (text.length === 0 || text.length % 4 !== 0 || !BASE64_RE.test(text)) {
    const e = new Error('base64 encoding invalid');
    e.reason = 'signature_encoding_invalid';
    throw e;
  }
  const buf = Buffer.from(text, 'base64');
  if (buf.toString('base64') !== text) {
    const e = new Error('base64 is not canonical');
    e.reason = 'signature_encoding_invalid';
    throw e;
  }
  if (expectedBytes !== undefined && buf.length !== expectedBytes) {
    const e = new Error(`base64 decoded to ${buf.length} bytes, expected ${expectedBytes}`);
    e.reason = 'signature_length_invalid';
    throw e;
  }
  return buf;
}

export function signBytes(bytes, privateKey) {
  const key = privateKey instanceof Object && typeof privateKey.export === 'function' ? privateKey : null;
  if (key === null) throw new TypeError('privateKey KeyObject required');
  const input = Buffer.isBuffer(bytes) ? bytes : Buffer.from(bytes);
  const sig = sign(null, input, key);
  if (sig.length !== SIGNATURE_BYTES) throw new Error('unexpected Ed25519 signature length');
  return sig.toString('base64');
}

export function verifyBytes(bytes, sigBase64, publicKeyLike) {
  let key;
  try {
    key = normalizePublicKey(publicKeyLike);
  } catch {
    return { ok: false, reason: 'public_key_invalid', message: 'public key invalid' };
  }
  let sig;
  try {
    if (typeof sigBase64 !== 'string' || sigBase64.length !== SIGNATURE_BASE64_LENGTH) {
      const e = new Error('signature base64 must be exactly 88 characters');
      e.reason = typeof sigBase64 === 'string' && /[^A-Za-z0-9+/=]/.test(sigBase64) ? 'signature_encoding_invalid' : (typeof sigBase64 === 'string' && sigBase64.length % 4 === 0 ? 'signature_length_invalid' : 'signature_encoding_invalid');
      throw e;
    }
    sig = decodeStrictBase64(sigBase64, SIGNATURE_BYTES);
  } catch (e) {
    return { ok: false, reason: e.reason ?? 'signature_encoding_invalid', message: e.message };
  }
  const input = Buffer.isBuffer(bytes) ? bytes : Buffer.from(bytes);
  let ok = false;
  try {
    ok = verify(null, input, key, sig);
  } catch {
    ok = false;
  }
  if (!ok) return { ok: false, reason: 'signature_invalid', message: 'Ed25519 signature verification failed' };
  return { ok: true };
}

export function normalizePublicKey(publicKeyLike) {
  if (publicKeyLike && typeof publicKeyLike.export === 'function') return publicKeyLike;
  if (typeof publicKeyLike === 'string') {
    if (publicKeyLike.includes('-----BEGIN PUBLIC KEY-----')) return createPublicKey(publicKeyLike);
    return publicKeyObjectFromRawBase64(publicKeyLike.trim());
  }
  if (isPlainObject(publicKeyLike)) {
    if (typeof publicKeyLike.publicKey !== 'string') throw new TypeError('public key document missing publicKey');
    return publicKeyObjectFromRawBase64(publicKeyLike.publicKey);
  }
  throw new TypeError('unsupported public key input');
}

export function loadPrivateKeyFromFile(keyPath) {
  let pem;
  try {
    pem = fs.readFileSync(keyPath, 'utf8');
    const key = createPrivateKey(pem);
    if (key.asymmetricKeyType !== 'ed25519') throw new Error('not ed25519');
    return key;
  } catch {
    // Never include key material or parser details in errors/logs.
    throw new Error(`failed to load Ed25519 private key from ${keyPath}`);
  }
}

export function loadPublicKeyDocumentFromFile(pubkeyPath) {
  let text;
  try {
    text = fs.readFileSync(pubkeyPath, 'utf8');
  } catch {
    throw new Error(`failed to read public key file: ${pubkeyPath}`);
  }
  let doc;
  try {
    doc = JSON.parse(text);
  } catch {
    throw new Error(`public key file is not JSON: ${pubkeyPath}`);
  }
  const check = validatePublicKeyDocument(doc);
  if (!check.ok) throw new Error(`invalid public key document: ${check.errors.map((e) => e.code).join(', ')}`);
  return doc;
}

export function publicKeyObjectFromDocument(doc) {
  return publicKeyObjectFromRawBase64(doc.publicKey);
}

export function publicKeyRawBase64FromPrivateKey(privateKey) {
  return exportPublicKeyRawBase64(createPublicKey(privateKey));
}
