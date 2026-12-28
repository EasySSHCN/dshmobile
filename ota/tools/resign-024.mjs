#!/usr/bin/env node
// 2026-12-22 0.2.4 OTA manifest update + re-sign (production key, local only, no upload).
// Base = out-0.2.3-release/manifest.json; harmony variant updated to 0.2.4/vc6 with the new
// release HAP (url/sha256/size/version/versionCode), Android variant untouched.
// Signs raw manifest bytes with the production Ed25519 key, writes strict-base64 .sig,
// self-verifies with the built-in production public key.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'ota');
const BASE_MANIFEST = path.join(OTA_DIR, 'out-0.2.3-release', 'manifest.json');
const OUT_DIR = path.join(OTA_DIR, 'out-0.2.4-release');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const hapPath = process.argv[2];
if (!hapPath || !fs.existsSync(hapPath)) {
  console.error('usage: node resign-024.mjs <release.hap>');
  process.exit(2);
}
const hapBytes = fs.readFileSync(hapPath);
const sha256 = createHash('sha256').update(hapBytes).digest('hex');
const hapName = path.basename(hapPath);
const size = hapBytes.length;

const manifest = JSON.parse(fs.readFileSync(BASE_MANIFEST, 'utf8'));
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
manifest.generatedAt = now;
const v = manifest.platforms.harmony.variants[0];
v.version = '0.2.4';
v.versionCode = 6;
v.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/harmony/${hapName}`;
v.sha256 = sha256;
v.size = size;
v.publishedAt = now;
if (v.minVersion === undefined) v.minVersion = '0.2.1';

fs.mkdirSync(OUT_DIR, { recursive: true });
const manifestPath = path.join(OUT_DIR, 'manifest.json');
const sigPath = `${manifestPath}.sig`;
const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
const priv = loadPrivateKeyFromFile(KEY_PATH);
const sigB64 = signBytes(body, priv);
fs.writeFileSync(manifestPath, body);
fs.writeFileSync(sigPath, sigB64, 'utf8'); // strict base64: exactly 88 ASCII chars, no trailing newline

const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const pubObj = publicKeyObjectFromDocument(pubDoc);
const ok = verifyBytes(body, sigB64, pubObj);
console.log(JSON.stringify({
  hap: hapName, size, sha256, manifestBytes: body.length, sigChars: sigB64.length,
  keyId: pubDoc.keyId, pubkeyStatus: pubDoc.status, verifyWithBuiltinPubkey: ok,
}, null, 2));
if (!ok) process.exit(1);
