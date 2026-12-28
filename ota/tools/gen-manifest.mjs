#!/usr/bin/env node
// M1 release tool: package file -> sha256/size -> mobile manifest -> Ed25519 signature
// over raw manifest bytes -> self-verify -> re-read package -> write manifest.json +
// manifest.json.sig into --out (default DshMobile/ota/out). Never uploads.
//
// --check runs every gate (inputs, base signature, monotonic versionCode/version,
// package re-read, schema, self-verify) without writing any file.
//
// Defaults (coordinator ruling 2026-12-20):
//   version/versionCode -> VERSION_BASELINE[platform] (harmony 0.2.2/vc4, android 0.2.2/vc2)
//   minGatewayVersion   -> 0.2.1
//   protocolRange       -> app [1,2], gateway [1,2] (closed intervals)
//   package url         -> https://gz.trae.show/dsh-mobile/ota/mobile/files/<platform>/<file>
// Example:
//   node DshMobile/ota/tools/gen-manifest.mjs --platform harmony \
//     --package build/dshmobile-0.2.2-harmony-arm64.hap \
//     --abi arm64 --api 12 --channel stable --min-version 0.2.1 --rollout-percent 100 \
//     --base-manifest DshMobile/ota/out/manifest.json --check

import path from 'node:path';
import {
  APP_ID_BY_PLATFORM,
  DEFAULT_PRIVATE_KEY_PATH,
  DEFAULT_PROTOCOL_RANGE,
  DEFAULT_PUBKEY_PATH,
  MIN_GATEWAY_VERSION,
  OTA_ROOT,
  VERSION_BASELINE,
  WORKSPACE_ROOT,
} from './defaults.mjs';
import { publishManifest } from '../lib/publisher.mjs';
import {
  optionalInt,
  optionalString,
  parseArgs,
  parseCsvArg,
  parseRangeArg,
  requireInt,
  requireString,
} from './cli-utils.mjs';

function main() {
  const { options } = parseArgs(process.argv.slice(2));
  const platform = requireString(options, 'platform');
  const packagePath = path.resolve(requireString(options, 'package'));
  const outDir = path.resolve(optionalString(options, 'out') ?? path.join(OTA_ROOT, 'out'));
  const keyPath = path.resolve(optionalString(options, 'key') ?? path.join(WORKSPACE_ROOT, DEFAULT_PRIVATE_KEY_PATH));
  const pubkeyPath = path.resolve(optionalString(options, 'pubkey') ?? path.join(WORKSPACE_ROOT, DEFAULT_PUBKEY_PATH));
  const baseline = VERSION_BASELINE[platform];
  if (baseline === undefined) {
    throw new Error(`platform must be one of ${Object.keys(VERSION_BASELINE).join(', ')}`);
  }
  const protocolRange = {
    app: optionalString(options, 'protocolRangeApp')
      ? parseRangeArg(optionalString(options, 'protocolRangeApp'), 'protocol-range-app')
      : [...DEFAULT_PROTOCOL_RANGE.app],
    gateway: optionalString(options, 'protocolRangeGateway')
      ? parseRangeArg(optionalString(options, 'protocolRangeGateway'), 'protocol-range-gateway')
      : [...DEFAULT_PROTOCOL_RANGE.gateway],
  };
  const sdkOptions = {};
  if (options.minSdk !== undefined) sdkOptions.minSdk = requireInt(options, 'minSdk');
  if (options.api !== undefined) sdkOptions.api = requireInt(options, 'api');

  const summary = publishManifest({
    platform,
    packagePath,
    version: optionalString(options, 'version') ?? baseline.version,
    versionCode: optionalInt(options, 'versionCode') ?? baseline.versionCode,
    abi: requireString(options, 'abi'),
    ...sdkOptions,
    channel: requireString(options, 'channel'),
    minVersion: requireString(options, 'minVersion'),
    rolloutPercent: requireInt(options, 'rolloutPercent'),
    minGatewayVersion: optionalString(options, 'minGatewayVersion') ?? MIN_GATEWAY_VERSION,
    protocolRange,
    url: optionalString(options, 'url'),
    notes: optionalString(options, 'notes'),
    notesFile: optionalString(options, 'notesFile') ? path.resolve(optionalString(options, 'notesFile')) : undefined,
    baseManifestPath: optionalString(options, 'baseManifest') ? path.resolve(optionalString(options, 'baseManifest')) : undefined,
    baseSigPath: optionalString(options, 'baseSig') ? path.resolve(optionalString(options, 'baseSig')) : undefined,
    appId: optionalString(options, 'appId') ?? APP_ID_BY_PLATFORM[platform],
    publishedAt: optionalString(options, 'publishedAt'),
    generatedAt: optionalString(options, 'generatedAt'),
    keyPath,
    pubkeyPath,
    outDir,
    check: options.check === true,
    requirePlatforms: parseCsvArg(options.requirePlatforms),
  });
  process.stdout.write(`${JSON.stringify(summary, null, 2)}\n`);
}

try {
  main();
} catch (e) {
  process.stderr.write(`${JSON.stringify({ ok: false, error: { code: e.code ?? 'ERROR', message: e.message, details: e.details } }, null, 2)}\n`);
  process.exitCode = 1;
}
