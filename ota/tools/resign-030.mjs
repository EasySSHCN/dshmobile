#!/usr/bin/env node
// 2026-12-23 0.3.0/vc8 OTA manifest update + re-sign (production key, local only, no upload).
// Base = out-0.2.5-release/manifest.json; harmony variant updated to 0.3.0/vc8 with the new
// release HAP (url/sha256/size/version/versionCode) and 0.3.0 notes; Android variant untouched.
// Signs raw manifest bytes with the production Ed25519 key, writes strict-base64 .sig,
// self-verifies with the built-in production public key.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'ota');
const BASE_DIR = path.join(OTA_DIR, 'out-0.2.5-release');
const BASE_MANIFEST = path.join(BASE_DIR, 'manifest.json');
const OUT_DIR = path.join(OTA_DIR, 'out-0.3.0-release');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const NOTES_030 = 'DSH Mobile 0.3.0 正式发布：跨网打洞直连二期——手机端消费 bridge 下发的 srflx 候选（公网 IP + 62308，优先级低于 host），候选带 HMAC（USERNAME 绑定/凭据轮换/MESSAGE-INTEGRITY/防回放），无候选或开关关闭时如实回退中继；四语言全界面；暗色主题修复；OS 提示音修复；更新卡三按钮同行；保活五档（关/12小时/24小时/7天/永久）同一行；列表顶部下拉刷新与直连徽标口径修复；官网下载页迁移 dshplug.cn。';

const hapPath = process.argv[2];
if (!hapPath || !fs.existsSync(hapPath)) {
  console.error('usage: node resign-030.mjs <release.hap>');
  process.exit(2);
}
const hapBytes = fs.readFileSync(hapPath);
const sha256 = createHash('sha256').update(hapBytes).digest('hex');
const hapName = path.basename(hapPath);
const size = hapBytes.length;

const manifest = JSON.parse(fs.readFileSync(BASE_MANIFEST, 'utf8'));
const before = JSON.parse(fs.readFileSync(BASE_MANIFEST, 'utf8'));
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
manifest.generatedAt = now;
const v = manifest.platforms.harmony.variants[0];
v.version = '0.3.0';
v.versionCode = 8;
v.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/harmony/${hapName}`;
v.sha256 = sha256;
v.size = size;
v.notes = NOTES_030;
v.publishedAt = now;
if (v.minVersion === undefined) v.minVersion = '0.2.1';

if (JSON.stringify(manifest.platforms.android) !== JSON.stringify(before.platforms.android)) {
  console.error('android platform changed unexpectedly');
  process.exit(2);
}

fs.mkdirSync(OUT_DIR, { recursive: true });
const filesHarmony = path.join(OUT_DIR, 'files', 'harmony');
const filesAndroid = path.join(OUT_DIR, 'files', 'android');
fs.mkdirSync(filesHarmony, { recursive: true });
fs.mkdirSync(filesAndroid, { recursive: true });
fs.writeFileSync(path.join(filesHarmony, hapName), hapBytes);
for (const f of fs.readdirSync(path.join(BASE_DIR, 'files', 'android'))) {
  fs.copyFileSync(path.join(BASE_DIR, 'files', 'android', f), path.join(filesAndroid, f));
}

const manifestPath = path.join(OUT_DIR, 'manifest.json');
const sigPath = `${manifestPath}.sig`;
const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
const priv = loadPrivateKeyFromFile(KEY_PATH);
const sigB64 = signBytes(body, priv);
fs.writeFileSync(manifestPath, body);
fs.writeFileSync(sigPath, sigB64, 'utf8');

const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const pubObj = publicKeyObjectFromDocument(pubDoc);
const ok = verifyBytes(body, sigB64, pubObj);
console.log(JSON.stringify({
  hap: hapName, size, sha256, manifestBytes: body.length, sigChars: sigB64.length,
  keyId: pubDoc.keyId, pubkeyStatus: pubDoc.status, verifyWithBuiltinPubkey: ok,
  notesLength: NOTES_030.length, androidUnchanged: true,
}, null, 2));
if (!ok) process.exit(1);
