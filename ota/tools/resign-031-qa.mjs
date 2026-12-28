#!/usr/bin/env node
// 2026-12-23 0.3.1/vc9 QA placeholder manifest re-sign (production key, local only, no upload).
// Base: current ota/out-qa/manifest.json (Android untouched). Only platforms.harmony.variants[0]
// is replaced with the 0.3.1/vc9 QA-only placeholder variant. URL stays under the
// client-forced prefix .../ota/mobile/files/harmony/. Resign + self-verify.
//
// Purpose: let a device on 0.3.0/vc8 see UPDATE_AVAILABLE through the QA manifest so the
// update-card three-button row (check / go official / later) can be rendered and verified.
// QA-only placeholder: never referenced by production release manifest.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'ota');
const QA_MANIFEST = path.join(OTA_DIR, 'out-qa', 'manifest.json');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');
const QA_FILE_PREFIX = '/dsh-mobile/ota/mobile/files/harmony/';

const hapPath = process.argv[2];
if (!hapPath || !fs.existsSync(hapPath)) {
  console.error('usage: node resign-031-qa.mjs <debug.hap>');
  process.exit(2);
}
const hapBytes = fs.readFileSync(hapPath);
const sha256 = createHash('sha256').update(hapBytes).digest('hex');
const hapName = path.basename(hapPath);
const size = hapBytes.length;

if (!/^dshmobile-0\.3\.1-debug-comdshmobile-[0-9a-f]{8}\.hap$/.test(hapName)) {
  console.error(`unexpected HAP basename for 0.3.1 QA placeholder: ${hapName}`);
  process.exit(2);
}
if (hapName.indexOf(`-${sha256.slice(0, 8)}.hap`) < 0) {
  console.error(`HAP basename hash suffix does not match sha256 prefix: ${hapName} vs ${sha256}`);
  process.exit(2);
}

const manifest = JSON.parse(fs.readFileSync(QA_MANIFEST, 'utf8'));
const before = JSON.parse(fs.readFileSync(QA_MANIFEST, 'utf8'));
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
const template = before.platforms.harmony.variants[0];

const variant = {
  ...template,
  version: '0.3.1',
  versionCode: 9,
  url: `https://gz.trae.show${QA_FILE_PREFIX}${hapName}`,
  sha256,
  size,
  abi: template.abi,
  api: template.api,
  channel: 'stable',
  minVersion: template.minVersion,
  notes: 'QA 专用占位：0.3.1/vc9 debug（临时版本 bump，构建后源树已还原 0.3.0/vc8），仅 mobile-qa 通道用于验证 0.3.0/vc8 设备 update_available 三按钮同行渲染；非正式发布，不用于生产 release',
  publishedAt: now,
  rolloutPercent: 100,
  minGatewayVersion: template.minGatewayVersion,
  protocolRange: template.protocolRange,
};

manifest.generatedAt = now;
manifest.platforms.harmony.variants[0] = variant;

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
  url: variant.url,
  manifestBytes: body.length,
  sigChars: sigB64.length,
  keyId: pubDoc.keyId,
  pubkeyStatus: pubDoc.status,
  verifyWithBuiltinPubkey: ok,
  androidUnchanged,
  generatedAt: manifest.generatedAt,
  publishedAt: variant.publishedAt,
}, null, 2));
if (!ok) process.exit(1);

fs.writeFileSync(QA_MANIFEST, body);
fs.writeFileSync(`${QA_MANIFEST}.sig`, sigB64, 'utf8');
