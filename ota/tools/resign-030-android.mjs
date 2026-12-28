#!/usr/bin/env node
// 2026-12-23 0.3.0/vc3 Android OTA manifest sync + re-sign (production key, local only, no upload).
// Updates ONLY platforms.android.variants[0] in:
//   - ota/out-0.3.0-release/manifest.json (production manifest; harmony stays 0.3.0/vc8)
//   - ota/out-qa/manifest.json            (QA manifest; android references the same release APK)
// Copies the APK into each manifest directory's files/android/, signs raw manifest bytes with the
// production Ed25519 key (strict-base64 88-char .sig), and self-verifies with the built-in pubkey.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const ANDROID_NOTES_030 = 'DSH Mobile 0.3.0 正式发布（Android）：新增会话未读标记（红点+标题加粗）与新消息提示音（默认开，可关闭）；会话列表卡片、按钮与间距紧凑化，列表页搜索/刷新/新建同一行；保活二期五档（关/12小时/24小时/7天/永久）与周期探测；OTA 自动安装档（confirm 默认 / auto，系统安装器仍需确认）。';

const apkPath = process.argv[2];
if (!apkPath || !fs.existsSync(apkPath)) {
  console.error('usage: node resign-030-android.mjs <release.apk>');
  process.exit(2);
}
const apkBytes = fs.readFileSync(apkPath);
const sha256 = createHash('sha256').update(apkBytes).digest('hex');
const apkName = path.basename(apkPath);
const size = apkBytes.length;
if (!apkName.startsWith('dshmobile-0.3.0-release-') || !apkName.endsWith(`-${sha256.slice(0, 8).toUpperCase()}.apk`)) {
  console.error(`APK name/sha mismatch: ${apkName} sha=${sha256}`);
  process.exit(2);
}

const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const pubObj = publicKeyObjectFromDocument(pubDoc);
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
const priv = loadPrivateKeyFromFile(KEY_PATH);

function updateDir(outDir, label) {
  const manifestPath = path.join(outDir, 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  const harmonyBefore = JSON.stringify(manifest.platforms.harmony);
  const androidPlatform = manifest.platforms.android;
  if (!androidPlatform || !Array.isArray(androidPlatform.variants) || androidPlatform.variants.length !== 1) {
    throw new Error(`${label}: expected exactly one android variant`);
  }
  const v = androidPlatform.variants[0];
  // Preserve policy fields; only identity/artifact/notes fields change.
  const preserved = {
    abi: v.abi, minSdk: v.minSdk, channel: v.channel, minVersion: v.minVersion,
    minGatewayVersion: v.minGatewayVersion, protocolRange: JSON.stringify(v.protocolRange), rolloutPercent: v.rolloutPercent,
  };
  manifest.generatedAt = now;
  v.version = '0.3.0';
  v.versionCode = 3;
  v.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/android/${apkName}`;
  v.sha256 = sha256;
  v.size = size;
  v.notes = ANDROID_NOTES_030;
  v.publishedAt = now;
  if (JSON.stringify(manifest.platforms.harmony) !== harmonyBefore) {
    throw new Error(`${label}: harmony platform changed unexpectedly`);
  }
  const afterPreserved = {
    abi: v.abi, minSdk: v.minSdk, channel: v.channel, minVersion: v.minVersion,
    minGatewayVersion: v.minGatewayVersion, protocolRange: JSON.stringify(v.protocolRange), rolloutPercent: v.rolloutPercent,
  };
  if (JSON.stringify(preserved) !== JSON.stringify(afterPreserved)) {
    throw new Error(`${label}: android policy fields changed unexpectedly`);
  }
  const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
  const sigB64 = signBytes(body, priv);
  const verify = verifyBytes(body, sigB64, pubObj);
  if (!verify.ok) throw new Error(`${label}: self-verify failed: ${verify.reason}`);
  if (sigB64.length !== 88) throw new Error(`${label}: unexpected signature length ${sigB64.length}`);
  const filesAndroid = path.join(outDir, 'files', 'android');
  fs.mkdirSync(filesAndroid, { recursive: true });
  const apkDest = path.join(filesAndroid, apkName);
  fs.writeFileSync(apkDest, apkBytes);
  fs.writeFileSync(manifestPath, body);
  fs.writeFileSync(`${manifestPath}.sig`, sigB64, 'utf8');
  return {
    label,
    manifestPath,
    manifestBytes: body.length,
    manifestSha256: createHash('sha256').update(body).digest('hex'),
    sigPath: `${manifestPath}.sig`,
    sigBytes: Buffer.byteLength(sigB64),
    sigSha256: createHash('sha256').update(sigB64).digest('hex'),
    verifyWithBuiltinPubkey: verify.ok,
    harmonyUnchanged: true,
    android: { version: v.version, versionCode: v.versionCode, url: v.url, sha256: v.sha256, size: v.size },
    generatedAt: manifest.generatedAt,
  };
}

const results = [
  updateDir(path.join(OTA_DIR, 'out-0.3.0-release'), 'prod'),
  updateDir(path.join(OTA_DIR, 'out-qa'), 'qa'),
];
const out = {
  apk: apkName,
  size,
  sha256,
  keyId: pubDoc.keyId,
  pubkeyStatus: pubDoc.status,
  notesLength: ANDROID_NOTES_030.length,
  results,
};
console.log(JSON.stringify(out, null, 2));
