// M1 publisher/verifier core: read package -> sha256/size -> build/merge manifest ->
// sign raw bytes with Ed25519 -> self-verify -> re-read package -> write out manifest.json
// + manifest.json.sig. Never uploads. Single local write point.

import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  ABI_BY_PLATFORM,
  APP_ID_BY_PLATFORM,
  CHANNELS,
  MAX_NOTES_LENGTH,
  MAX_ROLLOUT_PERCENT,
  MIN_ROLLOUT_PERCENT,
  MANIFEST_SIG_URL,
  MANIFEST_URL,
  OTA_BASE_URL,
  PACKAGE_BASE_URL,
  PLATFORMS,
  SCHEMA_ID,
  SDK_FIELD_BY_PLATFORM,
} from './constants.mjs';
import {
  isPlainObject,
  isValidAppId,
  isValidTimestamp,
  validateManifest,
  validateProtocolRange,
  validateVariantUrl,
} from './manifest.mjs';
import {
  loadPrivateKeyFromFile,
  loadPublicKeyDocumentFromFile,
  publicKeyObjectFromDocument,
  publicKeyRawBase64FromPrivateKey,
  signBytes,
  verifyBytes,
} from './signing.mjs';
import { compareVersions, isValidVersion, isValidVersionCode } from './version.mjs';

const LIB_DIR = path.dirname(fileURLToPath(import.meta.url));
export const OTA_ROOT = path.resolve(LIB_DIR, '..');
export const DSH_ROOT = path.resolve(OTA_ROOT, '..');
export const WORKSPACE_ROOT = path.resolve(DSH_ROOT, '..');

export function nowUtcIso(date = new Date()) {
  return date.toISOString().replace(/\.\d{3}Z$/, 'Z');
}

export function sha256Hex(data) {
  return createHash('sha256').update(data).digest('hex');
}

export function digestFile(filePath) {
  const stat = fs.statSync(filePath);
  if (!stat.isFile()) throw new Error(`not a regular file: ${filePath}`);
  if (stat.size <= 0) throw new Error(`package file is empty: ${filePath}`);
  const hash = createHash('sha256');
  const fd = fs.openSync(filePath, 'r');
  let size = 0;
  try {
    const buf = Buffer.allocUnsafe(1024 * 1024);
    for (;;) {
      const n = fs.readSync(fd, buf, 0, buf.length, null);
      if (n === 0) break;
      hash.update(buf.subarray(0, n));
      size += n;
    }
  } finally {
    fs.closeSync(fd);
  }
  return { size, sha256: hash.digest('hex') };
}

function fail(code, message, details) {
  const e = new Error(message);
  e.code = code;
  if (details !== undefined) e.details = details;
  return e;
}

function normalizeNotesText(text, sourceLabel) {
  const normalized = String(text).replace(/\r\n?/g, '\n').trim();
  if (normalized.length === 0) throw fail('NOTES_EMPTY', `release notes from ${sourceLabel} are empty`);
  if (normalized.length > MAX_NOTES_LENGTH) {
    throw fail('NOTES_TOO_LONG', `release notes length ${normalized.length} exceeds ${MAX_NOTES_LENGTH}`);
  }
  return normalized;
}

function escapeRegExp(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

export function extractChangelogSection(text, version) {
  const lines = String(text).replace(/\r\n?/g, '\n').split('\n');
  const headingRe = new RegExp(`^(#{1,3})\\s+\\[?v?${escapeRegExp(version)}\\]?(?:\\s|$|[-—:：])`);
  for (let i = 0; i < lines.length; i += 1) {
    const m = headingRe.exec(lines[i].trim());
    if (m === null) continue;
    const level = m[1].length;
    const body = [];
    for (let j = i + 1; j < lines.length; j += 1) {
      const h = /^(#{1,3})\s+/.exec(lines[j].trim());
      if (h !== null && h[1].length <= level) break;
      body.push(lines[j]);
    }
    const section = body.join('\n').trim();
    if (section.length > 0) return section;
  }
  return null;
}

export function extractReleaseNotes({
  version,
  notes,
  notesFile,
  dshRoot = DSH_ROOT,
  workspaceRoot = WORKSPACE_ROOT,
} = {}) {
  if (typeof notes === 'string' && notes.trim().length > 0) {
    return { notes: normalizeNotesText(notes, '--notes'), source: 'argument' };
  }
  if (typeof notesFile === 'string' && notesFile.length > 0) {
    let text;
    try {
      text = fs.readFileSync(notesFile, 'utf8');
    } catch {
      throw fail('NOTES_FILE_UNREADABLE', `failed to read notes file: ${notesFile}`);
    }
    return { notes: normalizeNotesText(text, notesFile), source: `file:${notesFile}` };
  }
  // Explicit per-version release-notes files under DshMobile/docs/ (project convention uses Chinese doc names,
  // these ASCII aliases are optional; no file => next candidate).
  const versioned = [
    path.join(dshRoot, 'docs', `RELEASE_NOTES-v${version}.md`),
    path.join(dshRoot, 'docs', `release-notes-v${version}.md`),
  ];
  for (const p of versioned) {
    if (!fs.existsSync(p)) continue;
    const text = fs.readFileSync(p, 'utf8');
    if (text.trim().length > 0) return { notes: normalizeNotesText(text, p), source: `file:${p}` };
  }
  const changelogs = [
    path.join(dshRoot, 'CHANGELOG.md'),
    path.join(dshRoot, 'docs', 'CHANGELOG.md'),
    path.join(workspaceRoot, 'CHANGELOG.md'),
  ];
  for (const p of changelogs) {
    if (!fs.existsSync(p)) continue;
    const section = extractChangelogSection(fs.readFileSync(p, 'utf8'), version);
    if (section !== null) return { notes: normalizeNotesText(section, p), source: `changelog:${p}#${version}` };
  }
  const template = `DshMobile v${version} 更新：稳定性改进与问题修复。`;
  return { notes: normalizeNotesText(template, 'template'), source: 'template' };
}

function assertProtocolRangeInput(protocolRange) {
  const errors = [];
  validateProtocolRange(protocolRange, 'protocolRange', errors);
  if (errors.length > 0) throw fail('PROTOCOL_RANGE_INVALID', errors.map((e) => `${e.path}: ${e.message}`).join('; '), errors);
}

function assertBaseManifestSigned(baseManifestPath, baseSigPath, pubkeyDoc) {
  const sigPath = baseSigPath ?? `${baseManifestPath}.sig`;
  if (!fs.existsSync(baseManifestPath)) throw fail('BASE_MANIFEST_MISSING', `base manifest not found: ${baseManifestPath}`);
  if (!fs.existsSync(sigPath)) throw fail('BASE_SIGNATURE_MISSING', `base manifest signature not found: ${sigPath}`);
  const bytes = fs.readFileSync(baseManifestPath);
  const sig = fs.readFileSync(sigPath, 'utf8');
  const v = verifyBytes(bytes, sig, publicKeyObjectFromDocument(pubkeyDoc));
  if (!v.ok) throw fail('BASE_SIGNATURE_INVALID', `base manifest signature verification failed (${v.reason})`);
  let base;
  try {
    base = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
  } catch {
    throw fail('BASE_MANIFEST_INVALID', 'base manifest is not valid UTF-8 JSON');
  }
  const check = validateManifest(base);
  if (!check.ok) throw fail('BASE_MANIFEST_INVALID', 'base manifest schema validation failed', check.errors);
  return base;
}

export function buildMergedManifest({ baseManifest, platform, variant, generatedAt, appId }) {
  let manifest;
  if (baseManifest !== undefined && baseManifest !== null) {
    manifest = structuredClone(baseManifest);
    if (!isPlainObject(manifest.platforms) || !isPlainObject(manifest.platforms[platform])) {
      throw fail('BASE_MANIFEST_INVALID', `base manifest has no platforms.${platform}`);
    }
    const currentAppId = manifest.platforms[platform].appId;
    if (currentAppId !== appId) {
      throw fail('APP_ID_MISMATCH', `base manifest appId ${currentAppId} does not match ${appId}`);
    }
    const variants = manifest.platforms[platform].variants;
    const matches = [];
    variants.forEach((v, i) => {
      if (isPlainObject(v) && v.abi === variant.abi && v.channel === variant.channel) matches.push(i);
    });
    if (matches.length > 1) {
      throw fail('BASE_VARIANT_AMBIGUOUS', `base manifest has multiple variants for ${platform}/${variant.abi}/${variant.channel}`);
    }
    if (matches.length === 1) {
      const prev = variants[matches[0]];
      if (variant.versionCode <= prev.versionCode) {
        throw fail(
          'VERSION_CODE_NOT_INCREASING',
          `versionCode must strictly increase: previous ${prev.versionCode}, new ${variant.versionCode}`,
        );
      }
      if (compareVersions(variant.version, prev.version) <= 0) {
        throw fail('VERSION_NOT_INCREASING', `version must strictly increase: previous ${prev.version}, new ${variant.version}`);
      }
      variants[matches[0]] = variant;
    } else {
      variants.push(variant);
    }
    manifest.generatedAt = generatedAt;
  } else {
    manifest = {
      schema: SCHEMA_ID,
      generatedAt,
      platforms: {
        android: { appId: platform === 'android' ? appId : APP_ID_BY_PLATFORM.android, variants: [] },
        harmony: { appId: platform === 'harmony' ? appId : APP_ID_BY_PLATFORM.harmony, variants: [] },
      },
    };
    manifest.platforms[platform].variants.push(variant);
  }
  manifest.generatedAt = generatedAt;
  const check = validateManifest(manifest);
  if (!check.ok) throw fail('MANIFEST_INVALID', 'generated manifest failed schema validation', check.errors);
  return manifest;
}

function writeAtomic(filePath, data) {
  const dir = path.dirname(filePath);
  fs.mkdirSync(dir, { recursive: true });
  const tmp = path.join(dir, `.${path.basename(filePath)}.tmp-${process.pid}-${Date.now()}-${Math.random().toString(16).slice(2)}`);
  fs.writeFileSync(tmp, data, { flag: 'wx' });
  try {
    fs.renameSync(tmp, filePath);
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch {}
    throw e;
  }
}

export function serializeManifest(manifest) {
  return Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
}

export function publishManifest(options) {
  const {
    platform,
    packagePath,
    version,
    versionCode,
    abi,
    channel,
    minVersion,
    rolloutPercent,
    minGatewayVersion,
    protocolRange,
    keyPath,
    pubkeyPath,
    outDir,
    check = false,
    requirePlatforms,
  } = options;
  const appId = options.appId ?? APP_ID_BY_PLATFORM[platform];
  if (appId === undefined) throw fail('APP_ID_INVALID', `no default appId for platform: ${String(platform)}`);
  if (!PLATFORMS.includes(platform)) throw fail('PLATFORM_INVALID', `platform must be one of ${PLATFORMS.join(', ')}`);
  if (!isValidVersion(version)) throw fail('VERSION_INVALID', `invalid version: ${String(version)}`);
  if (!isValidVersionCode(versionCode)) throw fail('VERSION_CODE_INVALID', `invalid versionCode: ${String(versionCode)}`);
  if (!CHANNELS.includes(channel)) throw fail('CHANNEL_INVALID', `channel must be one of ${CHANNELS.join(', ')}`);
  if (!isValidVersion(minVersion)) throw fail('MIN_VERSION_INVALID', `invalid minVersion: ${String(minVersion)}`);
  if (!isValidVersion(minGatewayVersion)) throw fail('MIN_GATEWAY_VERSION_INVALID', `invalid minGatewayVersion: ${String(minGatewayVersion)}`);
  if (!Number.isSafeInteger(rolloutPercent) || rolloutPercent < MIN_ROLLOUT_PERCENT || rolloutPercent > MAX_ROLLOUT_PERCENT) {
    throw fail('ROLLOUT_INVALID', `rolloutPercent must be ${MIN_ROLLOUT_PERCENT}..${MAX_ROLLOUT_PERCENT}`);
  }
  if (!isValidAppId(appId)) throw fail('APP_ID_INVALID', `invalid appId: ${String(appId)}`);
  if (typeof abi !== 'string' || !ABI_BY_PLATFORM[platform].includes(abi)) {
    throw fail('ABI_INVALID', `abi must be one of ${ABI_BY_PLATFORM[platform].join(', ')} for ${platform}`);
  }
  const sdkField = SDK_FIELD_BY_PLATFORM[platform];
  const sdkValue = options[sdkField];
  if (!Number.isSafeInteger(sdkValue) || sdkValue < 1 || sdkValue > 100000) {
    throw fail(sdkField === 'minSdk' ? 'MIN_SDK_INVALID' : 'API_INVALID', `${sdkField} must be a positive integer`);
  }
  assertProtocolRangeInput(protocolRange);
  if (typeof keyPath !== 'string' || typeof pubkeyPath !== 'string') throw fail('KEY_PATH_REQUIRED', 'keyPath and pubkeyPath are required');
  if (typeof outDir !== 'string' || outDir.length === 0) throw fail('OUT_DIR_REQUIRED', 'outDir is required');
  if (typeof packagePath !== 'string' || !fs.existsSync(packagePath)) throw fail('PACKAGE_MISSING', `package not found: ${packagePath}`);

  const publishedAt = options.publishedAt ?? nowUtcIso();
  const generatedAt = options.generatedAt ?? nowUtcIso();
  if (!isValidTimestamp(publishedAt)) throw fail('TIMESTAMP_INVALID', `publishedAt invalid: ${String(publishedAt)}`);
  if (!isValidTimestamp(generatedAt)) throw fail('TIMESTAMP_INVALID', `generatedAt invalid: ${String(generatedAt)}`);

  // Default package URL: https://gz.trae.show/dsh-mobile/ota/mobile/files/<platform>/<file>
  const url = options.url ?? `${PACKAGE_BASE_URL}${platform}/${path.basename(packagePath)}`;
  const urlError = validateVariantUrl(platform, url);
  if (urlError !== null) throw fail('URL_INVALID', urlError);

  let privateKey;
  let pubkeyDoc;
  try {
    privateKey = loadPrivateKeyFromFile(keyPath);
    pubkeyDoc = loadPublicKeyDocumentFromFile(pubkeyPath);
  } catch (e) {
    throw fail('KEY_LOAD_FAILED', e.message);
  }
  const derivedRaw = publicKeyRawBase64FromPrivateKey(privateKey);
  if (derivedRaw !== pubkeyDoc.publicKey) {
    throw fail('KEY_PUBKEY_MISMATCH', 'private key does not match manifest-pubkey.json');
  }

  const notesResult = extractReleaseNotes({
    version,
    notes: options.notes,
    notesFile: options.notesFile,
    dshRoot: DSH_ROOT,
    workspaceRoot: WORKSPACE_ROOT,
  });

  // 1) First package read -> manifest fields.
  const firstDigest = digestFile(packagePath);
  const variant = {
    version,
    versionCode,
    url,
    sha256: firstDigest.sha256,
    size: firstDigest.size,
    abi,
    [sdkField]: sdkValue,
    channel,
    minVersion,
    notes: notesResult.notes,
    publishedAt,
    rolloutPercent,
    minGatewayVersion,
    protocolRange: { app: [...protocolRange.app], gateway: [...protocolRange.gateway] },
  };

  let baseManifest = null;
  if (typeof options.baseManifestPath === 'string' && options.baseManifestPath.length > 0) {
    baseManifest = assertBaseManifestSigned(options.baseManifestPath, options.baseSigPath, pubkeyDoc);
  }

  const manifest = buildMergedManifest({ baseManifest, platform, variant, generatedAt, appId });
  const expectedAppIds = { ...APP_ID_BY_PLATFORM, [platform]: appId };
  const gate = validateManifest(manifest, {
    expectedAppIds,
    requirePlatforms: Array.isArray(requirePlatforms) ? requirePlatforms : undefined,
  });
  if (!gate.ok) throw fail('MANIFEST_INVALID', 'generated manifest failed release schema validation', gate.errors);

  const manifestBytes = serializeManifest(manifest);
  const signatureBase64 = signBytes(manifestBytes, privateKey);
  const selfVerify = verifyBytes(manifestBytes, signatureBase64, publicKeyObjectFromDocument(pubkeyDoc));
  if (!selfVerify.ok) throw fail('SELF_VERIFY_FAILED', `generated signature failed self-verification (${selfVerify.reason})`);

  // 2) Re-read package right before writing; abort if bytes/size changed.
  const secondDigest = digestFile(packagePath);
  if (secondDigest.sha256 !== firstDigest.sha256 || secondDigest.size !== firstDigest.size) {
    throw fail('PACKAGE_CHANGED_DURING_RELEASE', 'package changed between digest and manifest write; aborting');
  }

  const manifestPath = path.join(outDir, 'manifest.json');
  const sigPath = path.join(outDir, 'manifest.json.sig');
  const summary = {
    ok: true,
    check: Boolean(check),
    platform,
    version,
    versionCode,
    channel,
    abi,
    appId,
    url,
    sha256: firstDigest.sha256,
    size: firstDigest.size,
    keyId: pubkeyDoc.keyId,
    notesSource: notesResult.source,
    notesLength: notesResult.notes.length,
    manifestUrl: MANIFEST_URL,
    manifestSigUrl: MANIFEST_SIG_URL,
    generatedAt,
    publishedAt,
    variants: {
      android: manifest.platforms.android.variants.length,
      harmony: manifest.platforms.harmony.variants.length,
    },
  };

  if (!check) {
    writeAtomic(manifestPath, manifestBytes);
    writeAtomic(sigPath, Buffer.from(signatureBase64, 'ascii'));
    // Read-back verification after single write point.
    const readBackBytes = fs.readFileSync(manifestPath);
    const readBackSig = fs.readFileSync(sigPath, 'utf8');
    const rbVerify = verifyBytes(readBackBytes, readBackSig, publicKeyObjectFromDocument(pubkeyDoc));
    const rbManifest = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(readBackBytes));
    const rbSchema = validateManifest(rbManifest, { expectedAppIds });
    if (!rbVerify.ok || !rbSchema.ok) {
      throw fail('READBACK_VERIFY_FAILED', 'written manifest/signature failed read-back verification');
    }
    summary.manifestPath = manifestPath;
    summary.sigPath = sigPath;
  }
  return summary;
}

export function verifyArtifacts(options) {
  const errors = [];
  const push = (code, pathStr, message) => errors.push({ code, path: pathStr, message });
  let manifestBytes;
  let sigText;
  let pubkeyDoc;
  try {
    manifestBytes = fs.readFileSync(options.manifestPath);
  } catch {
    push('manifest_missing', options.manifestPath, 'manifest file could not be read');
    return { ok: false, errors };
  }
  try {
    sigText = fs.readFileSync(options.sigPath, 'utf8');
  } catch {
    push('signature_missing', options.sigPath, 'signature file could not be read');
    return { ok: false, errors };
  }
  try {
    pubkeyDoc = loadPublicKeyDocumentFromFile(options.pubkeyPath);
  } catch (e) {
    push('pubkey_invalid', options.pubkeyPath, e.message);
    return { ok: false, errors };
  }
  const sig = verifyBytes(manifestBytes, sigText, publicKeyObjectFromDocument(pubkeyDoc));
  if (!sig.ok) push('signature_invalid', options.sigPath, `signature verification failed: ${sig.reason}`);
  let manifest;
  try {
    manifest = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(manifestBytes));
  } catch {
    push('manifest_parse_error', options.manifestPath, 'manifest is not valid UTF-8 JSON');
    return { ok: false, errors };
  }
  const schema = validateManifest(manifest, {
    expectedAppId: options.expectedAppId,
    expectedAppIds: options.expectedAppIds,
    requirePlatforms: options.requirePlatforms,
  });
  if (!schema.ok) {
    for (const e of schema.errors) push(e.code, e.path, e.message);
  }
  const checkedPackages = [];
  if (typeof options.packageRoot === 'string' && options.packageRoot.length > 0 && isPlainObject(manifest?.platforms)) {
    const root = path.resolve(options.packageRoot);
    for (const platform of PLATFORMS) {
      const entry = manifest.platforms[platform];
      if (!isPlainObject(entry) || !Array.isArray(entry.variants)) continue;
      entry.variants.forEach((variant, index) => {
        if (!isPlainObject(variant) || typeof variant.url !== 'string' || !variant.url.startsWith(OTA_BASE_URL)) return;
        const rel = variant.url.slice(OTA_BASE_URL.length);
        const filePath = path.resolve(root, rel);
        if (filePath !== root && !filePath.startsWith(root + path.sep)) {
          push('package_path_escape', `platforms.${platform}.variants[${index}].url`, 'variant url escapes package root');
          return;
        }
        if (!fs.existsSync(filePath)) {
          push('package_missing', filePath, 'package file missing');
          return;
        }
        try {
          const d = digestFile(filePath);
          if (d.size !== variant.size) {
            push('size_mismatch', filePath, `size ${d.size} != manifest ${variant.size}`);
          }
          if (d.sha256 !== variant.sha256) {
            push('sha256_mismatch', filePath, `sha256 ${d.sha256} != manifest ${variant.sha256}`);
          }
          checkedPackages.push({ path: filePath, size: d.size, sha256: d.sha256, platform, version: variant.version, versionCode: variant.versionCode });
        } catch (e) {
          push('package_unreadable', filePath, e.message);
        }
      });
    }
  }
  return {
    ok: errors.length === 0,
    errors,
    manifest,
    checkedPackages,
    pubkeyKeyId: pubkeyDoc.keyId,
    pubkeyStatus: pubkeyDoc.status,
  };
}
