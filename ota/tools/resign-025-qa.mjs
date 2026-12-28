#!/usr/bin/env node
// 2026-12-22 0.2.5 QA manifest sync + re-sign (production key, local only, no upload).
// qa (mobile-qa) manifest harmony variant -> 0.2.5/vc7 pointing at the newest 0.2.5 debug
// verification piece (e01c8134, r5) so the qa client sees version >= installed and can upgrade.
// URL stays under the client-forced prefix .../ota/mobile/files/harmony/.
// Android variant untouched. Resign + self-verify.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'ota');
const QA_MANIFEST = path.join(OTA_DIR, 'out-qa', 'manifest.json');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const hapPath = process.argv[2];
if (!hapPath || !fs.existsSync(hapPath)) {
  console.error('usage: node resign-025-qa.mjs <debug.hap>');
  process.exit(2);
}
const hapBytes = fs.readFileSync(hapPath);
const sha256 = createHash('sha256').update(hapBytes).digest('hex');
const hapName = path.basename(hapPath);
const size = hapBytes.length;

const manifest = JSON.parse(fs.readFileSync(QA_MANIFEST, 'utf8'));
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
manifest.generatedAt = now;
const v = manifest.platforms.harmony.variants[0];
v.version = '0.2.5';
v.versionCode = 7;
v.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/harmony/${hapName}`;
v.sha256 = sha256;
v.size = size;
v.publishedAt = now;

const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
const priv = loadPrivateKeyFromFile(KEY_PATH);
const sigB64 = signBytes(body, priv);
fs.writeFileSync(QA_MANIFEST, body);
fs.writeFileSync(`${QA_MANIFEST}.sig`, sigB64, 'utf8');

const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const pubObj = publicKeyObjectFromDocument(pubDoc);
const ok = verifyBytes(body, sigB64, pubObj);
console.log(JSON.stringify({
  qa: true, hap: hapName, size, sha256, manifestBytes: body.length, sigChars: sigB64.length,
  keyId: pubDoc.keyId, verifyWithBuiltinPubkey: ok,
}, null, 2));
if (!ok) process.exit(1);
