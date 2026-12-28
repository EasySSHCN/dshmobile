#!/usr/bin/env node
// 2026-12-24 0.3.0 auto-rotation fix release (Harmony vc17 / Android vc11) OTA manifest update + re-sign.
// Local only, no upload. Updates:
//   - ota/out-0.3.0-release/manifest.json : harmony -> 0.3.0/vc17 release HAP, android -> 0.3.0/vc11 release APK
//   - ota/out-qa/manifest.json             : harmony -> 0.3.0/vc17 debug HAP,  android -> 0.3.0/vc11 release APK
// Copies artifacts into each files/{harmony,android}/, signs raw manifest bytes with the production
// Ed25519 key (strict-base64 88-char .sig), and self-verifies with the built-in pubkey.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';
import { loadPrivateKeyFromFile, signBytes, verifyBytes, publicKeyObjectFromDocument } from '../lib/signing.mjs';

const OTA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const KEY_PATH = path.join(OTA_DIR, '..', 'secrets', 'ota-manifest-ed25519.key');
const PUBKEY_PATH = path.join(OTA_DIR, 'mobile', 'manifest-pubkey.json');

const NOTES_HARMONY = 'DSH Mobile 0.3.0 正式发布：修复关闭竖屏锁后跟随传感器自动横屏（vc17）；新增「锁定竖屏」设置开关（设置→通用，默认开启锁竖屏；关闭后跟随传感器自动横屏，重启保持设置；切换即时生效）；新增「会话详情页」顶部改版（标题字号收小、会话 ID 移至标题右侧同行、下方一行显示当前会话主题并四语言兜底，长标题与长 ID 单行省略不溢出）；新增 PC 端本机 SAS 核对确认门（配对邀请可启用一次性本机核对卡片，卡片显示 6 位 SAS 与 PC 指纹，SAS 仅内存不落盘；启用后手机提示先在电脑端核对确认，再回手机确认，并禁用快速配对自动确认）；新增「匿名使用统计」开关（默认关闭；开启后仅上报版本、平台、系统主版本、语言等最小字段，不收集设备标识、地域或行为数据）与「用户反馈」（问题反馈/功能建议/其他，支持正文与最多 3 张图片，提交后可查看处理状态与官方回复）；跨网打洞直连二期——手机端消费 bridge 下发的 srflx 候选（公网 IP + 62308，优先级低于 host），候选带 HMAC（USERNAME 绑定/凭据轮换/MESSAGE-INTEGRITY/防回放），无候选或开关关闭时如实回退中继；四语言全界面；暗色主题修复；OS 提示音修复；更新卡三按钮同行；保活五档（关/12小时/24小时/7天/永久）同一行；列表顶部下拉刷新与直连徽标口径修复；官网下载页迁移 dshplug.cn/download/DshMobile/；会话列表多关键词 AND 搜索（空格分隔、大小写不敏感、标题范围、四语言占位）；回车提交搜索立即生效、清空 × 图标（48vp 触控目标）、刷新与设置同宽、搜索框吃掉余宽；四语言长文案不截断。';
const NOTES_ANDROID = 'DSH Mobile 0.3.0 正式发布（Android）：新增「锁定竖屏」设置开关（设置→通用，默认开启锁竖屏；关闭后跟随系统旋转，重启保持设置；切换即时生效）；新增「会话详情页」顶部改版（标题字号收小、会话 ID 移至标题右侧同行、下方一行显示当前会话主题，长标题与长 ID 单行省略不溢出）；新增 PC 端本机 SAS 核对确认门（配对邀请可启用一次性本机核对卡片，卡片显示 6 位 SAS 与 PC 指纹，SAS 仅内存不落盘；启用后手机提示先在电脑端核对确认，再回手机确认，并禁用快速配对自动确认）；新增「匿名使用统计」开关（默认关闭；开启后仅上报版本、平台、系统主版本、语言等最小字段，不收集设备标识、地域或行为数据）与「用户反馈」（问题反馈/功能建议/其他，支持正文与最多 3 张图片，提交后可查看处理状态与官方回复）；会话未读标记（红点+标题加粗）与新消息提示音（默认开，可关闭）；会话列表卡片、按钮与间距紧凑化，列表页搜索/刷新/新建同一行；保活二期五档（关/12小时/24小时/7天/永久）与周期探测；OTA 自动安装档（confirm 默认 / auto，系统安装器仍需确认）；会话列表多关键词 AND 搜索（空格分隔、大小写不敏感、标题范围）；回车（键盘搜索键）立即提交搜索、清空 × 图标（48dp 触控目标）、刷新与设置同宽（48dp）、搜索框吃掉余宽；下载页迁移 dshplug.cn/download/DshMobile/。';
const NOTES_QA_HARMONY = 'QA 专用 0.3.0/vc17 debug 联调件（含关闭竖屏锁后跟随传感器自动横屏修复、锁定竖屏设置开关、会话详情页顶部改版、PC 端本机 SAS 核对确认门与一次性本机卡片、匿名使用统计与用户反馈、多关键词 AND 搜索、回车提交搜索、清空 × 图标、刷新与设置同宽、四语言/暗色/提示音/三按钮同行/保活五档/srflx 候选消费）；bundleName=com.dshmobile.app，用于 mobile-qa 通道，非生产 release。';

function info(p) {
  const bytes = fs.readFileSync(p);
  return { bytes, name: path.basename(p), size: bytes.length, sha: createHash('sha256').update(bytes).digest('hex') };
}
function needArg(i) {
  const v = process.argv[i];
  if (!v || !fs.existsSync(v)) {
    console.error(`usage: node resign-030-vc17vc11.mjs <release.hap> <debug.hap> <release.apk>`);
    process.exit(2);
  }
  return info(v);
}
const hap = needArg(2);
const dbg = needArg(3);
const apk = needArg(4);
for (const [art, prefix, suffix] of [
  [hap, 'dshmobile-0.3.0-release-', '.hap'],
  [dbg, 'dshmobile-0.3.0-debug-comdshmobile-', '.hap'],
  [apk, 'dshmobile-0.3.0-release-', '.apk'],
]) {
  if (!art.name.startsWith(prefix) || !art.name.toLowerCase().endsWith(`-${art.sha.slice(0, 8)}${suffix}`)) {
    console.error(`artifact name/sha mismatch: ${art.name} sha=${art.sha}`);
    process.exit(2);
  }
}

const pubDoc = JSON.parse(fs.readFileSync(PUBKEY_PATH, 'utf8'));
const pubObj = publicKeyObjectFromDocument(pubDoc);
const now = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
const priv = loadPrivateKeyFromFile(KEY_PATH);

function updateDir(outDir, label, harmonyArt, harmonyNotes) {
  const manifestPath = path.join(outDir, 'manifest.json');
  const before = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  const manifest = JSON.parse(JSON.stringify(before));
  const hv = manifest.platforms.harmony.variants[0];
  const av = manifest.platforms.android.variants[0];
  const hPolicy = JSON.stringify({ abi: hv.abi, api: hv.api, channel: hv.channel, minVersion: hv.minVersion, minGatewayVersion: hv.minGatewayVersion, protocolRange: hv.protocolRange, rolloutPercent: hv.rolloutPercent });
  const aPolicy = JSON.stringify({ abi: av.abi, minSdk: av.minSdk, channel: av.channel, minVersion: av.minVersion, minGatewayVersion: av.minGatewayVersion, protocolRange: av.protocolRange, rolloutPercent: av.rolloutPercent });

  manifest.generatedAt = now;
  hv.version = '0.3.0';
  hv.versionCode = 17;
  hv.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/harmony/${harmonyArt.name}`;
  hv.sha256 = harmonyArt.sha;
  hv.size = harmonyArt.size;
  hv.notes = harmonyNotes;
  hv.publishedAt = now;
  av.version = '0.3.0';
  av.versionCode = 11;
  av.url = `https://gz.trae.show/dsh-mobile/ota/mobile/files/android/${apk.name}`;
  av.sha256 = apk.sha;
  av.size = apk.size;
  av.notes = NOTES_ANDROID;
  av.publishedAt = now;

  const hPolicyAfter = JSON.stringify({ abi: hv.abi, api: hv.api, channel: hv.channel, minVersion: hv.minVersion, minGatewayVersion: hv.minGatewayVersion, protocolRange: hv.protocolRange, rolloutPercent: hv.rolloutPercent });
  const aPolicyAfter = JSON.stringify({ abi: av.abi, minSdk: av.minSdk, channel: av.channel, minVersion: av.minVersion, minGatewayVersion: av.minGatewayVersion, protocolRange: av.protocolRange, rolloutPercent: av.rolloutPercent });
  if (hPolicy !== hPolicyAfter) throw new Error(`${label}: harmony policy fields changed`);
  if (aPolicy !== aPolicyAfter) throw new Error(`${label}: android policy fields changed`);
  if (JSON.stringify(manifest.platforms.harmony.appId) !== JSON.stringify(before.platforms.harmony.appId)) throw new Error(`${label}: harmony appId changed`);
  if (JSON.stringify(manifest.platforms.android.appId) !== JSON.stringify(before.platforms.android.appId)) throw new Error(`${label}: android appId changed`);

  const body = Buffer.from(JSON.stringify(manifest, null, 2) + '\n', 'utf8');
  const sigB64 = signBytes(body, priv);
  const verify = verifyBytes(body, sigB64, pubObj);
  if (!verify.ok) throw new Error(`${label}: self-verify failed: ${verify.reason}`);
  if (sigB64.length !== 88) throw new Error(`${label}: unexpected signature length ${sigB64.length}`);

  fs.mkdirSync(path.join(outDir, 'files', 'harmony'), { recursive: true });
  fs.mkdirSync(path.join(outDir, 'files', 'android'), { recursive: true });
  fs.writeFileSync(path.join(outDir, 'files', 'harmony', harmonyArt.name), harmonyArt.bytes);
  fs.writeFileSync(path.join(outDir, 'files', 'android', apk.name), apk.bytes);
  fs.writeFileSync(manifestPath, body);
  fs.writeFileSync(`${manifestPath}.sig`, sigB64, 'utf8');

  return {
    label,
    manifestBytes: body.length,
    manifestSha256: createHash('sha256').update(body).digest('hex'),
    sigBytes: Buffer.byteLength(sigB64),
    sigSha256: createHash('sha256').update(sigB64).digest('hex'),
    verifyWithBuiltinPubkey: verify.ok,
    harmony: { version: hv.version, versionCode: hv.versionCode, url: hv.url, sha256: hv.sha256, size: hv.size },
    android: { version: av.version, versionCode: av.versionCode, url: av.url, sha256: av.sha256, size: av.size },
    generatedAt: manifest.generatedAt,
  };
}

const results = [
  updateDir(path.join(OTA_DIR, 'out-0.3.0-release'), 'prod', hap, NOTES_HARMONY),
  updateDir(path.join(OTA_DIR, 'out-qa'), 'qa', dbg, NOTES_QA_HARMONY),
];
const summary = {
  keyId: pubDoc.keyId,
  pubkeyStatus: pubDoc.status,
  releaseHap: { name: hap.name, size: hap.size, sha256: hap.sha },
  debugHap: { name: dbg.name, size: dbg.size, sha256: dbg.sha },
  apk: { name: apk.name, size: apk.size, sha256: apk.sha },
  notesHarmonyLength: NOTES_HARMONY.length,
  notesAndroidLength: NOTES_ANDROID.length,
  results,
};
const text = JSON.stringify(summary, null, 2) + '\n';
const outPath = process.env.DSHMOBILE_RESIGN_RESULT;
if (outPath) fs.writeFileSync(outPath, text, 'utf8');
console.log(text);
