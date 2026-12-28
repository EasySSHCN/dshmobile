#!/usr/bin/env node
// Generate an Ed25519 OTA manifest keypair.
// Private key is written ONLY to --out-key (default DshMobile/secrets/ota-manifest-ed25519.key)
// and is never printed. Public key document goes to --out-pub (default ota/mobile/manifest-pubkey.json).
// For tests use temporary --out-key/--out-pub paths; never reuse production keys in tests.

import fs from 'node:fs';
import path from 'node:path';
import {
  DEFAULT_PRIVATE_KEY_PATH,
  PUBKEY_SCHEMA_ID,
  DEFAULT_PUBKEY_PATH,
  PRODUCTION_PUBKEY_STATUS_PENDING,
} from '../lib/constants.mjs';
import { isValidTimestamp } from '../lib/manifest.mjs';
import { WORKSPACE_ROOT, nowUtcIso } from '../lib/publisher.mjs';
import {
  buildPublicKeyDocument,
  exportPrivateKeyPem,
  generateEd25519KeyPair,
  validatePublicKeyDocument,
} from '../lib/signing.mjs';
import { optionalString, parseArgs } from './cli-utils.mjs';

function main() {
  const { options } = parseArgs(process.argv.slice(2));
  const keyPath = path.resolve(optionalString(options, 'outKey') ?? path.join(WORKSPACE_ROOT, DEFAULT_PRIVATE_KEY_PATH));
  const pubPath = path.resolve(optionalString(options, 'outPub') ?? path.join(WORKSPACE_ROOT, DEFAULT_PUBKEY_PATH));
  const force = options.force === true;
  const createdAt = optionalString(options, 'createdAt') ?? nowUtcIso();
  if (!isValidTimestamp(createdAt)) throw new Error('--created-at must be an ISO-8601 UTC timestamp ending in Z');
  const keyDir = path.dirname(keyPath);
  const pubDir = path.dirname(pubPath);
  if (!fs.existsSync(keyDir) || !fs.statSync(keyDir).isDirectory()) {
    throw new Error(`private key directory must already exist: ${keyDir}`);
  }
  fs.mkdirSync(pubDir, { recursive: true });
  if (!force && fs.existsSync(keyPath)) throw new Error(`refusing to overwrite existing private key (use --force to rotate): ${keyPath}`);
  if (!force && fs.existsSync(pubPath)) throw new Error(`refusing to overwrite existing public key document (use --force to rotate): ${pubPath}`);

  const { publicKey, privateKey } = generateEd25519KeyPair();
  const pem = exportPrivateKeyPem(privateKey);
  const doc = buildPublicKeyDocument({
    publicKey,
    createdAt,
    keyId: optionalString(options, 'keyId'),
    // Newly generated keys stay pending owner confirmation (never auto-active in 0.2.2).
    status: PRODUCTION_PUBKEY_STATUS_PENDING,
  });
  const check = validatePublicKeyDocument(doc);
  if (!check.ok) throw new Error(`generated public key document invalid: ${check.errors.map((e) => e.code).join(', ')}`);

  fs.writeFileSync(keyPath, pem, { encoding: 'utf8', mode: 0o600, flag: force ? 'w' : 'wx' });
  fs.writeFileSync(pubPath, `${JSON.stringify(doc, null, 2)}\n`, { encoding: 'utf8', flag: force ? 'w' : 'wx' });

  // Never print private key contents. Only paths/public material/metadata.
  process.stdout.write(`${JSON.stringify({
    ok: true,
    privateKeyPath: keyPath,
    publicKeyPath: pubPath,
    keyId: doc.keyId,
    algorithm: doc.algorithm,
    publicKey: doc.publicKey,
    publicKeySpkiDerBase64: doc.publicKeySpkiDerBase64,
    publicKeySchema: PUBKEY_SCHEMA_ID,
    createdAt: doc.createdAt,
    overwritten: force,
  }, null, 2)}\n`);
}

try {
  main();
} catch (e) {
  process.stderr.write(`${JSON.stringify({ ok: false, error: e.message })}\n`);
  process.exitCode = 1;
}
