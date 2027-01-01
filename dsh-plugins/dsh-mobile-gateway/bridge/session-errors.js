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
export const DEVICE_SESSION_ERROR_MESSAGES = {
    gateway_restarted: 'The gateway restarted.',
    session_absent: 'The gateway session is absent.',
    rekey_required: 'Re-keying is required.',
};
/** Strict allow-list mapping; other gateway errors are never mapped to these three codes. */
export function mapGatewayErrorToDeviceCode(error) {
    if (error.code === 'gateway_restarted') {
        return error.reason === 'session_absent' ? 'session_absent' : 'gateway_restarted';
    }
    if (error.code === 'session_absent' || error.code === 'rekey_required')
        return error.code;
    if (error.code === 'unauthenticated' && error.reason === 'rekey_required')
        return 'rekey_required';
    return undefined;
}
/** Pick the first mapped error for the single input frame (index 0 by default). */
export function firstMappedSessionError(errors, index = 0) {
    for (const error of errors) {
        if (error.index !== index)
            continue;
        const code = mapGatewayErrorToDeviceCode(error);
        if (code !== undefined)
            return code;
    }
    return undefined;
}
export function buildDeviceSessionErrorFrame(code) {
    return {
        v: 1,
        t: 'error',
        code,
        message: DEVICE_SESSION_ERROR_MESSAGES[code],
        retryable: false,
    };
}
