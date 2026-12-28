#!/usr/bin/env node
// 2026-12-23 0.3.0/vc8 QA manifest sync + re-sign (production key, local only, no upload).
// Base: current ota/out-qa/manifest.json (Android untouched).
// Harmony variant comes from evidence/r12-bump030-20261223/qa-manifest-0.3.0-prep.json
// and must point at the 0.3.0/vc8 debug verification HAP. URL stays under the
// client-forced prefix .../ota/mobile/files/harmony/. Resign + self-verify.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'ota');
const QA_MANIFEST = path.join(OTA_DIR, 'out-qa', 'manifest.json');
// Prep file is selectable per round (r12 default; r18 = 514a5b66). Must still be a 0.3.0/vc8 variant.
const PREP_PATH = process.env.DSH_QA_PREP
  ? path.resolve(process.env.DSH_QA_PREP)
  : path.join(OTA_DIR, '..', 'evidence', 'r12-bump030-20261223', 'qa-manifest-0.3.0-prep.json');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const hapPath = process.argv[2];
if (!hapPath || !fs.existsSync(hapPath)) {
  console.error('usage: node resign-030-qa.mjs <debug.hap>');
  process.exit(2);
}
const hapBytes = fs.readFileSync(hapPath);
const sha256 = createHash('sha256').update(hapBytes).digest('hex');
const hapName = path.basename(hapPath);
const size = hapBytes.length;

const prep = JSON.parse(fs.readFileSync(PREP_PATH, 'utf8'));
const prepared = prep?.preparedVariant;
if (!prepared || typeof prepared !== 'object') {
  console.error('prep file missing preparedVariant');
  process.exit(2);
}
const prepUrl = new URL(prepared.url);
if (path.posix.basename(prepUrl.pathname) !== hapName) {
  console.error(`HAP basename differs from prep url: ${hapName} != ${path.posix.basename(prepUrl.pathname)}`);
  process.exit(2);
}
if (prepared.version !== '0.3.0' || prepared.versionCode !== 8) {
  console.error('prep variant must be 0.3.0/vc8');
  process.exit(2);
}
if (String(prepared.sha256).toLowerCase() !== sha256 || prepared.size !== size) {
  console.error('HAP sha256/size differs from prep variant');
  process.exit(2);
}

const manifest = JSON.parse(fs.readFileSync(QA_MANIFEST, 'utf8'));
const before = JSON.parse(fs.readFileSync(QA_MANIFEST, 'utf8'));
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
manifest.generatedAt = now;
manifest.platforms.harmony.variants[0] = { ...prepared, publishedAt: now };

const androidUnchanged = JSON.stringify(manifest.platforms.android) === JSON.stringify(before.platforms.android);
if (!androidUnchanged) {
  console.error('android platform changed unexpectedly');
  process.exit(2);
}

const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
const priv = loadPrivateKeyFromFile(KEY_PATH);
const sigB64 = signBytes(body, priv);

const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const pubObj = publicKeyObjectFromDocument(pubDoc);
const ok = verifyBytes(body, sigB64, pubObj).ok;
console.log(JSON.stringify({
  qa: true,
  hap: hapName,
  size,
  sha256,
  url: prepared.url,
  manifestBytes: body.length,
  sigChars: sigB64.length,
  keyId: pubDoc.keyId,
  pubkeyStatus: pubDoc.status,
  verifyWithBuiltinPubkey: ok,
  androidUnchanged,
  generatedAt: manifest.generatedAt,
  publishedAt: manifest.platforms.harmony.variants[0].publishedAt,
}, null, 2));
if (!ok) process.exit(1);

fs.writeFileSync(QA_MANIFEST, body);
fs.writeFileSync(`${QA_MANIFEST}.sig`, sigB64, 'utf8');
