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
export declare const DEVICE_SESSION_ERROR_MESSAGES: Readonly<Record<DeviceSessionErrorCode, string>>;
export interface DeviceSessionErrorFrame {
    readonly v: 1;
    readonly t: 'error';
    readonly code: DeviceSessionErrorCode;
    readonly message: string;
    readonly retryable: false;
}
/** Strict allow-list mapping; other gateway errors are never mapped to these three codes. */
export declare function mapGatewayErrorToDeviceCode(error: GatewayTransportError): DeviceSessionErrorCode | undefined;
/** Pick the first mapped error for the single input frame (index 0 by default). */
export declare function firstMappedSessionError(errors: readonly GatewayTransportError[], index?: number): DeviceSessionErrorCode | undefined;
export declare function buildDeviceSessionErrorFrame(code: DeviceSessionErrorCode): DeviceSessionErrorFrame;
