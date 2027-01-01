import { readFileSync } from 'node:fs';
import { loopbackHttpRequest } from './http.js';
import { isDshHostCommandLine } from './system.js';
import {
  isRecord,
  parseJsonObject,
  safeId,
  safeToken,
  type DiscoveryResult,
  type HealthResponse,
  type InstanceFile,
  type SystemProbe,
} from './types.js';

export interface InstanceFileRead {
  readonly ok: true;
  readonly raw: Buffer;
  readonly instance: InstanceFile;
}

export interface InstanceFileError {
  readonly ok: false;
  readonly reason: 'instance_file_missing' | 'instance_file_invalid';
}

const MAX_INSTANCE_FILE_BYTES = 16 * 1024;

function validInstance(value: unknown): value is InstanceFile {
  if (!isRecord(value)) return false;
  if (value.v !== 1) return false;
  if (!safeId(value.instanceId)) return false;
  if (typeof value.pid !== 'number' || !Number.isInteger(value.pid) || value.pid <= 0) return false;
  if (value.host !== '127.0.0.1') return false;
  if (typeof value.port !== 'number' || !Number.isInteger(value.port) || value.port <= 0 || value.port > 65535) return false;
  if (!safeToken(value.bridgeToken)) return false;
  if (typeof value.profileId !== 'string' || value.profileId.trim() === '' || value.profileId.length > 128) return false;
  if (typeof value.startedAt !== 'string' || value.startedAt.trim() === '') return false;
  return true;
}

export function readInstanceFile(filePath: string): InstanceFileRead | InstanceFileError {
  let raw: Buffer;
  try {
    raw = readFileSync(filePath);
  } catch (error) {
    const code = (error as { code?: unknown }).code;
    return { ok: false, reason: code === 'ENOENT' ? 'instance_file_missing' : 'instance_file_invalid' };
  }
  if (raw.length === 0 || raw.length > MAX_INSTANCE_FILE_BYTES) return { ok: false, reason: 'instance_file_invalid' };
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw.toString('utf8'));
  } catch {
    return { ok: false, reason: 'instance_file_invalid' };
  }
  if (!validInstance(parsed)) return { ok: false, reason: 'instance_file_invalid' };
  return { ok: true, raw, instance: parsed };
}

export interface DiscoverOptions {
  readonly instanceFile: string;
  readonly profileId: string;
  readonly probe: SystemProbe;
  readonly httpTimeoutMs: number;
}

async function fetchHealth(instance: InstanceFile, timeoutMs: number): Promise<HealthResponse | undefined> {
  try {
    const res = await loopbackHttpRequest({
      port: instance.port,
      path: '/dsh-mobile/v1/health',
      method: 'GET',
      headers: { authorization: `Bearer ${instance.bridgeToken}` },
      timeoutMs,
      maxResponseBytes: 64 * 1024,
    });
    if (res.status !== 200) return undefined;
    const text = res.body.toString('utf8');
    const parsed = parseJsonObject(text);
    if (parsed === null) return undefined;
    if (typeof parsed.instanceId !== 'string') return undefined;
    if (parsed.pid !== undefined && (typeof parsed.pid !== 'number' || parsed.pid !== instance.pid)) {
      // A health response for another PID is treated as a mismatch, not a connection failure.
      return { instanceId: parsed.instanceId, ...(typeof parsed.pid === 'number' ? { pid: parsed.pid } : {}) };
    }
    return {
      instanceId: parsed.instanceId,
      ...(typeof parsed.pid === 'number' ? { pid: parsed.pid } : {}),
      ...(typeof parsed.version === 'string' ? { version: parsed.version } : {}),
      ...(parsed.capabilities === undefined ? {} : { capabilities: parsed.capabilities }),
    };
  } catch {
    return undefined;
  }
}

/**
 * Four-way validation: PID exists, that PID listens on the instance-file port,
 * its command line is a DSH Host entry, and authenticated health reports the
 * same instanceId. The file is untrusted input; nothing is guessed or scanned.
 */
export async function discoverGateway(options: DiscoverOptions): Promise<DiscoveryResult> {
  const file = readInstanceFile(options.instanceFile);
  if (!file.ok) return { ok: false, reason: file.reason };
  const instance = file.instance;
  if (instance.profileId !== options.profileId) return { ok: false, reason: 'profile_mismatch' };

  // probe 异常（probeProcess throw）只代表探测本身失败，不代表 PID 已死：
  // 立即重试 1 次；重试成功则继续四路校验，重试仍失败才强断 gateway_invalid。
  // PID 真缺失（探测返回 exists=false）不重试，立即 gateway_invalid 强断。
  // lan-flap 根修（2027-01-01）：探测手段失败（probeFailed，wmic/PowerShell/netstat
  // 超时或不可用）单独成类——返回 probe_unavailable，由桥侧按连续失败容忍；
  // 不再把它与「PID 已死」混为 gateway_invalid 首击强断。
  let probeResult;
  try {
    probeResult = await options.probe.probeProcess(instance.pid);
  } catch {
    try {
      probeResult = await options.probe.probeProcess(instance.pid);
    } catch {
      return { ok: false, reason: 'gateway_invalid' };
    }
    if (!probeResult.exists) return { ok: false, reason: 'gateway_invalid' };
  }
  if (probeResult.probeFailed === true) return { ok: false, reason: 'probe_unavailable' };
  if (!probeResult.exists) return { ok: false, reason: 'gateway_invalid' };
  if (!probeResult.listeningPorts.includes(instance.port)) return { ok: false, reason: 'port_not_listening' };
  if (probeResult.commandLine === null || !isDshHostCommandLine(probeResult.commandLine)) {
    return { ok: false, reason: 'command_not_dsh_host' };
  }

  const health = await fetchHealth(instance, options.httpTimeoutMs);
  if (health === undefined) return { ok: false, reason: 'health_unreachable' };
  if (health.instanceId !== instance.instanceId) return { ok: false, reason: 'health_mismatch' };
  if (health.pid !== undefined && health.pid !== instance.pid) return { ok: false, reason: 'health_mismatch' };
  return { ok: true, instance, health };
}
