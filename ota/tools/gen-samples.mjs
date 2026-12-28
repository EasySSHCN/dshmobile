#!/usr/bin/env node
// Rebuild the TEST-KEY-SIGNED sample manifests and placeholder packages.
// NEVER uses the production private key. Outputs are NOT release artifacts:
//   - ota/samples/            : toolchain demo (2 variants, stable only)
//   - ota/production-samples/ : production-shaped sample manifest (4 variants: stable+beta)
//                               with placeholder packages, test-key signature, pending owner pubkey.
// coordinator ruling defaults: manifest URL /dsh-mobile/ota/mobile/manifest.json(.sig),
// package URL /dsh-mobile/ota/mobile/files/<platform>/<file>,
// Harmony 0.2.2/vc4, Android 0.2.2/vc2, minGatewayVersion 0.2.1,
// protocolRange app/gateway [1,2] (closed).

import fs from 'node:fs';
import path from 'node:path';
import {
  APP_ID_BY_PLATFORM,
  DEFAULT_PROTOCOL_RANGE,
  MIN_GATEWAY_VERSION,
  VERSION_BASELINE,
} from '../lib/constants.mjs';
import { validateManifest } from '../lib/manifest.mjs';
import { digestFile } from '../lib/publisher.mjs';
import {
  loadPrivateKeyFromFile,
  loadPublicKeyDocumentFromFile,
  publicKeyObjectFromDocument,
  publicKeyRawBase64FromPrivateKey,
  signBytes,
  verifyBytes,
} from '../lib/signing.mjs';
import { OTA_ROOT } from './defaults.mjs';

const TEST_KEY_PATH = path.join(OTA_ROOT, 'test-fixtures', 'TEST-ONLY-ed25519.key');
const TEST_PUBKEY_PATH = path.join(OTA_ROOT, 'test-fixtures', 'test-pubkey.json');
const PROD_PUBKEY_PATH = path.join(OTA_ROOT, 'mobile', 'manifest-pubkey.json');

const PLACEHOLDER_TEXT = Object.freeze({
  android:
    'PLACEHOLDER ONLY - NOT A REAL APK PACKAGE - DO NOT UPLOAD OR INSTALL.\n' +
    'Used by DshMobile/ota sample manifest tests to exercise size/SHA-256 read-back.\n',
  harmony:
    'PLACEHOLDER ONLY - NOT A REAL HAP PACKAGE - DO NOT UPLOAD OR INSTALL.\n' +
    'Used by DshMobile/ota sample manifest tests to exercise size/SHA-256 read-back.\n',
});

function serialize(manifest) {
  return Buffer.from(`${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
}

function writeText(filePath, text) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  fs.writeFileSync(filePath, text, 'utf8');
}

function variantFromPackage({ platform, channel, sdkField, sdkValue, minVersion, notes, publishedAt, rolloutPercent = 100 }) {
  const baseline = VERSION_BASELINE[platform];
  const fileName =
    platform === 'android'
      ? `dshmobile-${baseline.version}-android-arm64-v8a${channel === 'beta' ? '-beta' : ''}.apk`
      : `dshmobile-${baseline.version}-harmony-arm64${channel === 'beta' ? '-beta' : ''}.hap`;
  return {
    fileName,
    variant: {
      version: baseline.version,
      versionCode: baseline.versionCode,
      url: `https://gz.trae.show/dsh-mobile/ota/mobile/files/${platform}/${fileName}`,
      sha256: '',
      size: 0,
      abi: platform === 'android' ? 'arm64-v8a' : 'arm64',
      [sdkField]: sdkValue,
      channel,
      minVersion,
      notes,
      publishedAt,
      rolloutPercent,
      minGatewayVersion: MIN_GATEWAY_VERSION,
      protocolRange: {
        app: [...DEFAULT_PROTOCOL_RANGE.app],
        gateway: [...DEFAULT_PROTOCOL_RANGE.gateway],
      },
    },
  };
}

function buildSet({ root, generatedAt, publishedAt, notesPrefix, variants: spec }) {
  const placeholdersRoot = path.join(root, 'placeholders');
  const manifests = [];
  const packagePlan = [];
  for (const s of spec) {
    const built = variantFromPackage({ ...s, publishedAt });
    const filePath = path.join(placeholdersRoot, 'files', s.platform, built.fileName);
    writeText(filePath, PLACEHOLDER_TEXT[s.platform]);
    const digest = digestFile(filePath);
    built.variant.sha256 = digest.sha256;
    built.variant.size = digest.size;
    built.variant.notes = `${notesPrefix} ${built.variant.notes}`;
    manifests.push({ platform: s.platform, variant: built.variant });
    packagePlan.push({ platform: s.platform, fileName: built.fileName, filePath, size: digest.size, sha256: digest.sha256 });
  }
  const manifest = {
    schema: 'dshmobile-ota-v1',
    generatedAt,
    platforms: {
      android: {
        appId: APP_ID_BY_PLATFORM.android,
        variants: manifests.filter((m) => m.platform === 'android').map((m) => m.variant),
      },
      harmony: {
        appId: APP_ID_BY_PLATFORM.harmony,
        variants: manifests.filter((m) => m.platform === 'harmony').map((m) => m.variant),
      },
    },
  };
  const check = validateManifest(manifest, { requirePlatforms: ['android', 'harmony'], expectedAppIds: APP_ID_BY_PLATFORM });
  if (!check.ok) throw new Error(`generated sample manifest invalid: ${JSON.stringify(check.errors)}`);

  const bytes = serialize(manifest);
  return { root, manifest, bytes, packagePlan };
}

function signAndWrite(set, testPrivateKey, testPubkeyDoc) {
  const sigBase64 = signBytes(set.bytes, testPrivateKey);
  const selfCheck = verifyBytes(set.bytes, sigBase64, publicKeyObjectFromDocument(testPubkeyDoc));
  if (!selfCheck.ok) throw new Error(`test-key self verification failed: ${selfCheck.reason}`);
  const manifestPath = path.join(set.root, 'mobile', 'manifest.json');
  const sigPath = path.join(set.root, 'mobile', 'manifest.json.sig');
  writeText(manifestPath, set.bytes.toString('utf8'));
  writeText(sigPath, sigBase64);
  writeText(path.join(set.root, 'mobile', 'manifest-pubkey.test.json'), `${JSON.stringify(testPubkeyDoc, null, 2)}\n`);
  return { manifestPath, sigPath, sigBase64 };
}

function main() {
  // Safety: only the TEST-ONLY key may be loaded here.
  if (!TEST_KEY_PATH.endsWith('TEST-ONLY-ed25519.key')) throw new Error('refusing non-test key path');
  if (/ota-manifest-ed25519\.key$/i.test(TEST_KEY_PATH)) throw new Error('refusing production key path');
  const testPrivateKey = loadPrivateKeyFromFile(TEST_KEY_PATH);
  const testPubkeyDoc = loadPublicKeyDocumentFromFile(TEST_PUBKEY_PATH);
  const derivedRaw = publicKeyRawBase64FromPrivateKey(testPrivateKey);
  if (derivedRaw !== testPubkeyDoc.publicKey) throw new Error('TEST-ONLY key does not match test-pubkey.json');
  const prodPubkeyDoc = loadPublicKeyDocumentFromFile(PROD_PUBKEY_PATH);
  if (derivedRaw === prodPubkeyDoc.publicKey) throw new Error('test key must not equal production key');

  const sampleSet = buildSet({
    root: path.join(OTA_ROOT, 'samples'),
    generatedAt: '2026-12-19T16:00:00Z',
    publishedAt: '2026-12-19T16:00:00Z',
    notesPrefix: '示例清单（占位，未发布）：',
    variants: [
      {
        platform: 'android',
        channel: 'stable',
        sdkField: 'minSdk',
        sdkValue: 28,
        minVersion: '0.1.0',
        notes: 'DshMobile v0.2.2 更新。',
      },
      {
        platform: 'harmony',
        channel: 'stable',
        sdkField: 'api',
        sdkValue: 12,
        minVersion: '0.2.1',
        notes: 'DshMobile v0.2.2 更新。',
      },
    ],
  });

  const productionSet = buildSet({
    root: path.join(OTA_ROOT, 'production-samples'),
    generatedAt: '2026-12-20T00:00:00Z',
    publishedAt: '2026-12-20T00:00:00Z',
    notesPrefix: '生产样例（非发布物，占位包，待上传；公钥待 决策人确认，测试密钥签名）：',
    variants: [
      {
        platform: 'android',
        channel: 'stable',
        sdkField: 'minSdk',
        sdkValue: 28,
        minVersion: '0.1.0',
        notes: 'DshMobile v0.2.2 Android stable 更新。',
      },
      {
        platform: 'android',
        channel: 'beta',
        sdkField: 'minSdk',
        sdkValue: 28,
        minVersion: '0.1.0',
        notes: 'DshMobile v0.2.2 Android beta 更新。',
      },
      {
        platform: 'harmony',
        channel: 'stable',
        sdkField: 'api',
        sdkValue: 12,
        minVersion: '0.2.1',
        notes: 'DshMobile v0.2.2 Harmony stable 更新。',
      },
      {
        platform: 'harmony',
        channel: 'beta',
        sdkField: 'api',
        sdkValue: 12,
        minVersion: '0.2.1',
        notes: 'DshMobile v0.2.2 Harmony beta 更新。',
      },
    ],
  });

  const sampleWritten = signAndWrite(sampleSet, testPrivateKey, testPubkeyDoc);
  const productionWritten = signAndWrite(productionSet, testPrivateKey, testPubkeyDoc);

  // Production samples MUST fail verification with the production public key
  // (the production private key was never used; owner custody/confirmation pending).
  const prodPub = publicKeyObjectFromDocument(prodPubkeyDoc);
  const prodVerifyProduction = verifyBytes(productionSet.bytes, productionWritten.sigBase64, prodPub);
  if (prodVerifyProduction.ok) throw new Error('production samples unexpectedly verify with production public key');

  const summary = {
    ok: true,
    keyId: testPubkeyDoc.keyId,
    productionPubkeyStatus: prodPubkeyDoc.status,
    samples: {
      manifestPath: sampleWritten.manifestPath,
      sigPath: sampleWritten.sigPath,
      variants: sampleSet.manifest.platforms.android.variants.length + sampleSet.manifest.platforms.harmony.variants.length,
      packages: sampleSet.packagePlan,
    },
    productionSamples: {
      manifestPath: productionWritten.manifestPath,
      sigPath: productionWritten.sigPath,
      variants: productionSet.manifest.platforms.android.variants.length + productionSet.manifest.platforms.harmony.variants.length,
      packages: productionSet.packagePlan,
      verifiesWithTestKey: true,
      verifiesWithProductionKey: false,
    },
  };
  process.stdout.write(`${JSON.stringify(summary, null, 2)}\n`);
}

try {
  main();
} catch (e) {
  process.stderr.write(`${JSON.stringify({ ok: false, error: e.message })}\n`);
  process.exitCode = 1;
}
