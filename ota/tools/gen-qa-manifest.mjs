#!/usr/bin/env node
// 2026-12-21 QA manifest 草案生成器（本地离线，零上传）。
// 基于生产 out-0.2.3-release/manifest.json：
//   - harmony variant 指向 debug 件 dshmobile-0.2.3-debug-showtrae-03269bef.hap（version 0.2.3 / vc5）；
//   - android variant 零改动（字节级同源）；
//   - variant URL 前缀遵守客户端 OtaManifest.ets OTA_VARIANT_URL_PREFIX 强制规则（…/ota/mobile/files/）；
//   - 生产 Ed25519 私钥重签 raw bytes；内置生产公钥复验 verify=true。
// 输出 ota/out-qa/{manifest.json,manifest.json.sig,README.md}；仅草案，由 协调方部署到 /dsh-mobile/ota/mobile-qa/。
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'ota');
const SRC_DIR = path.join(OTA_DIR, 'out-0.2.3-release');
const OUT_DIR = path.join(OTA_DIR, 'out-qa');
const REL_DIR = path.resolve(OTA_DIR, '..', 'apps', 'harmony', 'releases');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const hapName = 'dshmobile-0.2.3-debug-showtrae-03269bef.hap';
const hapPath = path.join(REL_DIR, hapName);
const hapBytes = fs.readFileSync(hapPath);
const sha256 = createHash('sha256').update(hapBytes).digest('hex');
const size = hapBytes.length;

const manifest = JSON.parse(fs.readFileSync(path.join(SRC_DIR, 'manifest.json'), 'utf8'));
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
manifest.generatedAt = now;
const h = manifest.platforms.harmony;
const v = h.variants[0];
// 客户端 OTA_VARIANT_URL_PREFIX 强制：文件必须落在 …/ota/mobile/files/harmony/（新增文件，不覆盖既有 release 件）。
v.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/harmony/${hapName}`;
v.sha256 = sha256;
v.size = size;
v.publishedAt = now;
if (!v.notes.includes('QA 草案')) v.notes = v.notes + '（QA 草案：harmony variant 为 debug 签名件）';
// android platforms 零改动：不改任何字段。
if (!fs.existsSync(OUT_DIR)) fs.mkdirSync(OUT_DIR, { recursive: true });
const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
const priv = loadPrivateKeyFromFile(KEY_PATH);
const sigB64 = signBytes(body, priv);
fs.writeFileSync(path.join(OUT_DIR, 'manifest.json'), body);
fs.writeFileSync(path.join(OUT_DIR, 'manifest.json.sig'), sigB64, 'utf8');
const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const ok = verifyBytes(body, sigB64, publicKeyObjectFromDocument(pubDoc));
console.log(JSON.stringify({ out: OUT_DIR, hap: hapName, size, sha256, manifestBytes: body.length, sigChars: sigB64.length, keyId: pubDoc.keyId, verifyWithBuiltinPubkey: ok }, null, 2));
if (!ok) process.exit(1);
