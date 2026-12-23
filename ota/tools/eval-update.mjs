#!/usr/bin/env node
// 阶段 reference CLI: verify signed manifest (if --sig/--pubkey provided with --manifest)
// and evaluate update eligibility for a simulated device.

import fs from 'node:fs';
import path from 'node:path';
import { APP_ID_BY_PLATFORM, DEFAULT_PUBKEY_PATH, WORKSPACE_ROOT } from './defaults.mjs';
import { checkUpdate, evaluateUpdate } from '../lib/client-rules.mjs';
import { loadPublicKeyDocumentFromFile, publicKeyObjectFromDocument } from '../lib/signing.mjs';
import { optionalString, parseArgs, requireInt, requireString } from './cli-utils.mjs';

function main() {
  const { options } = parseArgs(process.argv.slice(2));
  const platform = requireString(options, 'platform');
  const device = {
    platform,
    appId: optionalString(options, 'appId') ?? APP_ID_BY_PLATFORM[platform],
    currentVersion: requireString(options, 'currentVersion'),
    currentVersionCode: requireInt(options, 'currentVersionCode'),
    abi: requireString(options, 'abi'),
    installId: optionalString(options, 'installId'),
    betaEnabled: options.beta === true,
  };
  if (platform === 'android') device.minSdk = requireInt(options, 'minSdk');
  if (platform === 'harmony') device.api = requireInt(options, 'api');

  const manifestPath = optionalString(options, 'manifest');
  let result;
  if (manifestPath !== undefined) {
    const manifestBytes = fs.readFileSync(path.resolve(manifestPath));
    const sigPath = path.resolve(optionalString(options, 'sig') ?? `${manifestPath}.sig`);
    const pubkeyPath = path.resolve(optionalString(options, 'pubkey') ?? path.join(WORKSPACE_ROOT, DEFAULT_PUBKEY_PATH));
    const signatureBase64 = fs.readFileSync(sigPath, 'utf8');
    const pubkeyDoc = loadPublicKeyDocumentFromFile(pubkeyPath);
    result = checkUpdate({
      manifestBytes,
      signatureBase64,
      publicKey: publicKeyObjectFromDocument(pubkeyDoc),
      device,
    });
  } else {
    const manifestJsonPath = requireString(options, 'manifestJson');
    const manifest = JSON.parse(fs.readFileSync(path.resolve(manifestJsonPath), 'utf8'));
    result = evaluateUpdate({ manifest, device });
  }
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
}

try {
  main();
} catch (e) {
  process.stderr.write(`${JSON.stringify({ ok: false, error: { code: e.code ?? 'ERROR', message: e.message } }, null, 2)}\n`);
  process.exitCode = 1;
}
