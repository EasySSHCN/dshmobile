import { createHash, randomBytes, timingSafeEqual } from 'node:crypto'
import type { IncomingHttpHeaders } from 'node:http'
import type { RequestAuthInput } from './types.js'

export const BRIDGE_TOKEN_BYTES = 32

/** 32 random bytes, base64url encoded (no padding, URL/header safe). */
export function generateBridgeToken(): string {
  return randomBytes(BRIDGE_TOKEN_BYTES).toString('base64url')
}

/**
 * Constant-time token equality. Both sides are SHA-256 hashed first so the
 * comparison length is fixed regardless of the candidate's length.
 */
export function constantTimeTokenEqual(provided: string, expected: string): boolean {
  const a = createHash('sha256').update(provided, 'utf8').digest()
  const b = createHash('sha256').update(expected, 'utf8').digest()
  return timingSafeEqual(a, b)
}

/** Extract the token from `Authorization: Bearer <token>`; return undefined otherwise. */
export function extractBearerToken(headers: IncomingHttpHeaders): string | undefined {
  const raw = headers.authorization
  if (typeof raw !== 'string') return undefined
  const match = /^Bearer[ \t]+(\S+)$/i.exec(raw)
  return match?.[1]
}

/** True for 127.0.0.0/8, ::1 and IPv4-mapped loopback addresses. */
export function isLoopbackAddress(address: string | undefined): boolean {
  if (address === undefined || address === '') return false
  let candidate = address
  if (candidate.startsWith('::ffff:')) candidate = candidate.slice('::ffff:'.length)
  if (candidate === '::1') return true
  const octets = candidate.split('.')
  if (octets.length !== 4) return false
  if (!octets.every((part) => /^\d{1,3}$/.test(part) && Number(part) <= 255)) return false
  return octets[0] === '127'
}

export type AuthResult =
  | { readonly ok: true }
  | {
    readonly ok: false
    readonly status: 401 | 403
    readonly code: 'unauthenticated' | 'forbidden'
    readonly message: string
  }

/**
 * Route authorization: loopback source first, then the bridge bearer token.
 * Forwarding headers are deliberately ignored; only the socket peer counts.
 */
export function authorizeRequest(input: RequestAuthInput, expectedToken: string): AuthResult {
  if (!isLoopbackAddress(input.remoteAddress)) {
    return { ok: false, status: 403, code: 'forbidden', message: 'loopback source required' }
  }
  const provided = extractBearerToken(input.headers)
  if (provided === undefined) {
    return { ok: false, status: 401, code: 'unauthenticated', message: 'missing bearer token' }
  }
  if (!constantTimeTokenEqual(provided, expectedToken)) {
    return { ok: false, status: 401, code: 'unauthenticated', message: 'invalid bearer token' }
  }
  return { ok: true }
}
