import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';

const BASE64URL_RE = /^[A-Za-z0-9_-]+$/;

export function sha256Base64url(data: string | Buffer): string {
  return createHash('sha256').update(data).digest('base64url');
}

/** Bridge tokens are verified by SHA-256 over the UTF-8 token string. */
export function hashBridgeToken(token: string): string {
  return sha256Base64url(Buffer.from(token, 'utf8'));
}

/**
 * Relay token hash aligned with the documented protocol convention:
 * base64url(SHA-256("dsh-mobile/v1|relay-token|" || rawTokenBytes)).
 */
export function hashRelayToken(token: string): { readonly ok: true; readonly hash: string } | { readonly ok: false } {
  if (!BASE64URL_RE.test(token)) return { ok: false };
  const raw = Buffer.from(token, 'base64url');
  if (raw.length !== 32) return { ok: false };
  if (raw.toString('base64url') !== token) return { ok: false };
  const hash = createHash('sha256')
    .update('dsh-mobile/v1|relay-token|', 'utf8')
    .update(raw)
    .digest('base64url');
  return { ok: true, hash };
}

export function isTokenHash(value: unknown): value is string {
  if (typeof value !== 'string' || !BASE64URL_RE.test(value)) return false;
  const raw = Buffer.from(value, 'base64url');
  return raw.length === 32 && raw.toString('base64url') === value;
}

export function safeEqualStrings(a: string, b: string): boolean {
  const left = Buffer.from(a, 'utf8');
  const right = Buffer.from(b, 'utf8');
  if (left.length !== right.length) return false;
  return timingSafeEqual(left, right);
}

export function randomConnectionId(): string {
  return `c_${randomBytes(9).toString('base64url')}`;
}

export function shortRouteHash(route: string): string {
  return createHash('sha256').update(route, 'utf8').digest('hex').slice(0, 12);
}
