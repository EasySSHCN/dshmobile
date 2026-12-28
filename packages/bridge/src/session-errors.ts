/**
 * Device-facing gateway session error codes (I-01).
 *
 * Gateway 0.2.4 reports per-frame failures in the /transport `errors` array:
 *   - { code: 'gateway_restarted', reason: 'session_absent' }
 *   - { code: 'unauthenticated', reason: 'rekey_required' }
 * The bridge maps those explicit, device-scoped conditions to the three codes
 * Android/Harmony already handle in their session-invalidation path. No gateway
 * frame schema or auth semantics change; the outer relay error frame schema
 * already accepts these code strings.
 */

export type DeviceSessionErrorCode = 'gateway_restarted' | 'session_absent' | 'rekey_required';

export interface GatewayTransportError {
  readonly index: number;
  readonly code: string;
  readonly reason?: string;
}

export const DEVICE_SESSION_ERROR_MESSAGES: Readonly<Record<DeviceSessionErrorCode, string>> = {
  gateway_restarted: 'The gateway restarted.',
  session_absent: 'The gateway session is absent.',
  rekey_required: 'Re-keying is required.',
};

export interface DeviceSessionErrorFrame {
  readonly v: 1;
  readonly t: 'error';
  readonly code: DeviceSessionErrorCode;
  readonly message: string;
  readonly retryable: false;
}

/** Strict allow-list mapping; other gateway errors are never mapped to these three codes. */
export function mapGatewayErrorToDeviceCode(error: GatewayTransportError): DeviceSessionErrorCode | undefined {
  if (error.code === 'gateway_restarted') {
    return error.reason === 'session_absent' ? 'session_absent' : 'gateway_restarted';
  }
  if (error.code === 'session_absent' || error.code === 'rekey_required') return error.code;
  if (error.code === 'unauthenticated' && error.reason === 'rekey_required') return 'rekey_required';
  return undefined;
}

/** Pick the first mapped error for the single input frame (index 0 by default). */
export function firstMappedSessionError(
  errors: readonly GatewayTransportError[],
  index: number = 0,
): DeviceSessionErrorCode | undefined {
  for (const error of errors) {
    if (error.index !== index) continue;
    const code = mapGatewayErrorToDeviceCode(error);
    if (code !== undefined) return code;
  }
  return undefined;
}

export function buildDeviceSessionErrorFrame(code: DeviceSessionErrorCode): DeviceSessionErrorFrame {
  return {
    v: 1,
    t: 'error',
    code,
    message: DEVICE_SESSION_ERROR_MESSAGES[code],
    retryable: false,
  };
}
