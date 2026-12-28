/** Shared wire and log types for the relay skeleton. */

export const RELAY_VERSION = '0.2.3';

export type RelayRole = 'bridge' | 'device' | 'pair';

export interface BridgeHelloFrame {
  readonly v: 1;
  readonly t: 'bridge.hello';
  readonly bridgeId: string;
  readonly token: string;
}

export interface DeviceHelloFrame {
  readonly v: 1;
  readonly t: 'device.hello';
  readonly deviceId: string;
  readonly token: string;
}

export type ErrorCode =
  | 'invalid_argument'
  | 'unauthenticated'
  | 'forbidden'
  | 'not_found'
  | 'conflict'
  | 'too_large'
  | 'rate_limited'
  | 'peer_offline'
  | 'internal'
  | 'version_unsupported';

export interface RelayErrorFrame {
  readonly v: 1;
  readonly t: 'error';
  readonly code: ErrorCode;
  readonly message: string;
  readonly retryable: boolean;
  readonly ref?: string;
  readonly retryAfterMs?: number;
}

export interface RelayLogEntry {
  readonly ts?: string;
  readonly component?: 'relay';
  readonly event: string;
  readonly result: string;
  readonly bytes?: number;
  readonly connectionId?: string;
  readonly routeId?: string;
  readonly oldBridgeId?: string;
  readonly newBridgeId?: string;
  readonly deviceId?: string;
}

export interface BridgeRecord {
  readonly bridgeId: string;
  readonly tokenHash: string;
  readonly createdAt: number;
  readonly updatedAt: number;
}

export interface DeviceRecord {
  readonly deviceId: string;
  readonly bridgeId: string;
  readonly tokenHash: string;
  readonly metadata: string;
  readonly createdAt: number;
  readonly updatedAt: number;
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function parseJsonObject(raw: Buffer): Record<string, unknown> | null {
  try {
    const parsed: unknown = JSON.parse(raw.toString('utf8'));
    return isRecord(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

export function safeId(value: unknown): value is string {
  return typeof value === 'string' && /^[A-Za-z0-9_-]{4,128}$/.test(value);
}

export function safeTokenString(value: unknown): value is string {
  return typeof value === 'string' && value.length > 0 && value.length <= 256 && /^[A-Za-z0-9._~-]+$/.test(value);
}

export function deviceRouteId(deviceId: string): string {
  return `d:${deviceId}`;
}

export function pairRouteId(pairingId: string): string {
  return `pair:${pairingId}`;
}
