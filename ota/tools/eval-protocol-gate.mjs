#!/usr/bin/env node
// 阶段 reference CLI: PC <-> phone version/protocol gate evaluation.

import {
  DSHMOBILE_0_2_2_COMPAT,
  DSHMOBILE_RUNTIME_APPS,
  evaluateProtocolGate,
  handleHandshakeRejection,
} from '../lib/protocol-gate.mjs';
import { optionalInt, optionalString, parseArgs, parseRangeArg } from './cli-utils.mjs';

function main() {
  const { options } = parseArgs(process.argv.slice(2));
  const platform = optionalString(options, 'platform') ?? 'harmony';
  const runtimeApp = DSHMOBILE_RUNTIME_APPS[platform];
  if (runtimeApp === undefined) throw new Error('--platform must be harmony or android');
  const app = {
    version: optionalString(options, 'appVersion') ?? runtimeApp.version,
    versionCode: optionalInt(options, 'appVersionCode') ?? runtimeApp.versionCode,
    protocolSupport: optionalString(options, 'appProtocol') ? parseRangeArg(options.appProtocol, 'app-protocol') : [...runtimeApp.protocolSupport],
  };
  const compat = {
    minGatewayVersion: optionalString(options, 'minGatewayVersion') ?? DSHMOBILE_0_2_2_COMPAT.minGatewayVersion,
    protocolRange: {
      app: optionalString(options, 'protocolRangeApp') ? parseRangeArg(options.protocolRangeApp, 'protocol-range-app') : [...DSHMOBILE_0_2_2_COMPAT.protocolRange.app],
      gateway: optionalString(options, 'protocolRangeGateway') ? parseRangeArg(options.protocolRangeGateway, 'protocol-range-gateway') : [...DSHMOBILE_0_2_2_COMPAT.protocolRange.gateway],
    },
  };
  const gateway = {
    version: optionalString(options, 'gatewayVersion') ?? null,
    protocolRange: optionalString(options, 'gatewayProtocol') ? parseRangeArg(options.gatewayProtocol, 'gateway-protocol') : null,
    minAppVersionCode: optionalInt(options, 'gatewayMinAppVersionCode') ?? null,
  };
  const flow = optionalString(options, 'flow') ?? 'data';
  let result = evaluateProtocolGate({ app, compat, gateway, flow });
  if (optionalString(options, 'handshakeError') === 'version_unsupported') {
    result = handleHandshakeRejection({
      errorCode: 'version_unsupported',
      commonRange: result.commonRange ?? compat.protocolRange.gateway,
      flow,
      attemptedVersion: optionalInt(options, 'attemptedVersion') ?? (flow === 'pair' ? 2 : 1),
    });
  }
  process.stdout.write(`${JSON.stringify(result, null, 2)}\n`);
}

try {
  main();
} catch (e) {
  process.stderr.write(`${JSON.stringify({ ok: false, error: { code: e.code ?? 'ERROR', message: e.message } }, null, 2)}\n`);
  process.exitCode = 1;
}
