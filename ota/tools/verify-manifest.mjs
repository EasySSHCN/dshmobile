#!/usr/bin/env node
// Verify an existing manifest.json + manifest.json.sig against a public key document,
// validate schema, and optionally verify local package files (--package-root maps the
// URL path under https://gz.trae.show/dsh-mobile/ota/mobile/ to local files, i.e. local
// root/files/<platform>/<file>).

import path from 'node:path';
import {
  APP_ID_BY_PLATFORM,
  DEFAULT_PUBKEY_PATH,
  OTA_ROOT,
  WORKSPACE_ROOT,
} from './defaults.mjs';
import { verifyArtifacts } from '../lib/publisher.mjs';
import { optionalString, parseArgs, parseCsvArg, requireString } from './cli-utils.mjs';

function main() {
  const { options } = parseArgs(process.argv.slice(2));
  const manifestPath = path.resolve(optionalString(options, 'manifest') ?? path.join(OTA_ROOT, 'out', 'manifest.json'));
  const sigPath = path.resolve(optionalString(options, 'sig') ?? `${manifestPath}.sig`);
  const pubkeyPath = path.resolve(optionalString(options, 'pubkey') ?? path.join(WORKSPACE_ROOT, DEFAULT_PUBKEY_PATH));
  const packageRoot = optionalString(options, 'packageRoot') ? path.resolve(optionalString(options, 'packageRoot')) : undefined;
  const requirePlatforms = parseCsvArg(options.requirePlatforms);
  const expectedAppId = optionalString(options, 'appId');
  // Default: enforce the per-platform ownership ids (Android com.dshmobile.app,
  // Harmony show.trae.dshmobile). An explicit --appId overrides both for legacy checks.
  const expectedAppIds = expectedAppId === undefined
    ? { ...APP_ID_BY_PLATFORM }
    : { android: expectedAppId, harmony: expectedAppId };
  const result = verifyArtifacts({
    manifestPath,
    sigPath,
    pubkeyPath,
    packageRoot,
    requirePlatforms,
    expectedAppIds,
  });
  const output = {
    ok: result.ok,
    manifestPath,
    sigPath,
    pubkeyPath,
    keyId: result.pubkeyKeyId,
    pubkeyStatus: result.pubkeyStatus,
    errorCount: result.errors.length,
    errors: result.errors,
    checkedPackages: result.checkedPackages ?? [],
    summary: result.manifest
      ? {
          schema: result.manifest.schema,
          generatedAt: result.manifest.generatedAt,
          android: {
            appId: result.manifest.platforms?.android?.appId,
            variants: (result.manifest.platforms?.android?.variants ?? []).map((v) => ({
              version: v.version,
              versionCode: v.versionCode,
              abi: v.abi,
              channel: v.channel,
              rolloutPercent: v.rolloutPercent,
            })),
          },
          harmony: {
            appId: result.manifest.platforms?.harmony?.appId,
            variants: (result.manifest.platforms?.harmony?.variants ?? []).map((v) => ({
              version: v.version,
              versionCode: v.versionCode,
              abi: v.abi,
              api: v.api,
              channel: v.channel,
              rolloutPercent: v.rolloutPercent,
            })),
          },
        }
      : null,
  };
  process.stdout.write(`${JSON.stringify(output, null, 2)}\n`);
  if (!result.ok) process.exitCode = 1;
}

try {
  main();
} catch (e) {
  process.stderr.write(`${JSON.stringify({ ok: false, error: { code: e.code ?? 'ERROR', message: e.message } }, null, 2)}\n`);
  process.exitCode = 1;
}
