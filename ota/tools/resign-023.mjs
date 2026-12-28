#!/usr/bin/env node
// 2026-12-21 0.2.3 OTA manifest update + re-sign (production key, local only, no upload).
// Updates harmony variant (version/versionCode/url/sha256/size/publishedAt + generatedAt),
// Android variant untouched, then signs raw manifest bytes with the production Ed25519 key
// and writes strict-base64 .sig. Verifies with the built-in production public key.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'ota');
const OUT_DIR = path.join(OTA_DIR, 'out-0.2.3-release');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const hapPath = process.argv[2];
if (!hapPath || !fs.existsSync(hapPath)) {
  console.error('usage: node resign-023.mjs <release.hap>');
  process.exit(2);
}
const hapBytes = fs.readFileSync(hapPath);
const { createHash } = await import('node:crypto');
const sha256 = createHash('sha256').update(hapBytes).digest('hex');
const hapName = path.basename(hapPath);
const size = hapBytes.length;

const manifestPath = path.join(OUT_DIR, 'manifest.json');
const sigPath = `${manifestPath}.sig`;
const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
manifest.generatedAt = now;
const h = manifest.platforms.harmony;
const v = h.variants[0];
v.version = '0.2.3';
v.versionCode = 5;
v.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/harmony/${hapName}`;
v.sha256 = sha256;
v.size = size;
v.publishedAt = now;
if (v.minVersion === undefined) v.minVersion = '0.2.2';
// deterministic canonical serialization (2-space, stable key order as constructed)
const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
const priv = loadPrivateKeyFromFile(KEY_PATH);
const sigB64 = signBytes(body, priv);
fs.writeFileSync(manifestPath, body);
fs.writeFileSync(sigPath, sigB64, 'utf8'); // strict base64: exactly 88 ASCII chars, no trailing newline

// self-verify against built-in production pubkey
const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const pubObj = publicKeyObjectFromDocument(pubDoc);
const ok = verifyBytes(body, sigB64, pubObj);
console.log(JSON.stringify({
  hap: hapName, size, sha256, manifestBytes: body.length, sigChars: sigB64.length,
  keyId: pubDoc.keyId, pubkeyStatus: pubDoc.status, verifyWithBuiltinPubkey: ok,
}, null, 2));
if (!ok) process.exit(1);
