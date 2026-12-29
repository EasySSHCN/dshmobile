/** Wire, discovery, command and log types for the local bridge skeleton. */
export const BRIDGE_VERSION = '0.1.0';
export function isRecord(value) {
    return typeof value === 'object' && value !== null && !Array.isArray(value);
}
export function parseJsonObject(text) {
    try {
        const parsed = JSON.parse(text);
        return isRecord(parsed) ? parsed : null;
    }
    catch {
        return null;
    }
}
export function safeId(value) {
    return typeof value === 'string' && /^[A-Za-z0-9_-]{4,128}$/.test(value);
}
export function safeToken(value) {
    return typeof value === 'string' && value.length > 0 && value.length <= 256 && /^[A-Za-z0-9._~-]+$/.test(value);
}
