/** Wire, discovery, command and log types for the local bridge skeleton. */

export const BRIDGE_VERSION = '0.1.0';

export interface InstanceFile {
  readonly v: 1;
  readonly instanceId: string;
  readonly pid: number;
  readonly host: '127.0.0.1';
  readonly port: number;
  readonly bridgeToken: string;
  readonly profileId: string;
  readonly startedAt: string;
}

export interface HealthResponse {
  readonly version?: string;
  readonly instanceId: string;
  readonly pid?: number;
  readonly capabilities?: unknown;
}

export interface ProcessProbeResult {
  readonly exists: boolean;
  readonly commandLine: string | null;
  readonly listeningPorts: readonly number[];
  /**
   * lan-flap 根修（2027-01-01）：探测手段本身失败（wmic+PowerShell 双超时、netstat
   * 失败）时置位——「本轮探测不到」不等于「进程已死」。discovery 将其映射为
   * probe_unavailable，由桥侧按连续失败容忍（与 health_unreachable 同策略），
   * 避免高负载下健康中继会话被首击误拆。
   */
  readonly probeFailed?: boolean;
}

/** Injectable OS probe; the real implementation reads the Windows process table. */
export interface SystemProbe {
  probeProcess(pid: number): Promise<ProcessProbeResult>;
}

export type DiscoveryFailure =
  | 'instance_file_missing'
  | 'instance_file_invalid'
  | 'profile_mismatch'
  | 'pid_not_found'
  | 'gateway_invalid'
  | 'probe_unavailable'
  | 'port_not_listening'
  | 'command_not_dsh_host'
  | 'health_unreachable'
  | 'health_mismatch';

export interface DiscoveredInstance {
  readonly ok: true;
  readonly instance: InstanceFile;
  readonly health: HealthResponse;
}

export interface DiscoveryError {
  readonly ok: false;
  readonly reason: DiscoveryFailure;
}

export type DiscoveryResult = DiscoveredInstance | DiscoveryError;

/**
 * Command shape produced by the gateway's `BridgeCommandQueue`:
 * `{seq, type, ...data, createdAt, expiresAt}`. `relay`/`hostPub`/`hostFp`
 * fields on pair.offer are intentionally not carried through to the relay.
 */
export interface GatewayCommand {
  readonly seq: number;
  readonly type: 'pair.offer' | 'device.register' | 'device.revoke';
  readonly createdAt?: number;
  readonly expiresAt?: number;
  readonly pairingId?: string;
  /** Pairing offer expiry in Unix seconds (gateway field `exp`). */
  readonly exp?: number;
  readonly deviceId?: string;
  readonly relayTokenHash?: string;
  readonly deviceName?: string;
}

export interface BridgeErrorFrame {
  readonly v: 1;
  readonly t: 'error';
  readonly code: string;
  readonly message?: string;
  readonly retryable?: boolean;
  readonly ref?: string;
  readonly retryAfterMs?: number;
}

export interface BridgeLogEntry {
  readonly ts?: string;
  readonly component?: 'bridge';
  readonly event: string;
  readonly result: string;
  readonly bytes?: number;
  readonly connectionId?: string;
  readonly routeId?: string;
  /** Optional failure-reason qualifier (e.g. lan_auth unauthenticated attribution). */
  readonly reason?: string;
}

export interface OutboundFrame {
  readonly raw: string;
  readonly routeId?: string;
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function parseJsonObject(text: string): Record<string, unknown> | null {
  try {
    const parsed: unknown = JSON.parse(text);
    return isRecord(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

export function safeId(value: unknown): value is string {
  return typeof value === 'string' && /^[A-Za-z0-9_-]{4,128}$/.test(value);
}

export function safeToken(value: unknown): value is string {
  return typeof value === 'string' && value.length > 0 && value.length <= 256 && /^[A-Za-z0-9._~-]+$/.test(value);
}
