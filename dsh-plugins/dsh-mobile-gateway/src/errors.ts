import type { GatewayErrorCode, InnerError } from './types.js'

const RETRYABLE: Readonly<Record<GatewayErrorCode, boolean>> = {
  invalid_argument: false,
  unauthenticated: false,
  forbidden: false,
  not_found: false,
  conflict: false,
  too_large: false,
  rate_limited: true,
  peer_offline: true,
  timeout: true,
  'input-required': false,
  voice_unavailable: false,
  gateway_restarted: true,
  version_unsupported: false,
  internal: false,
}

/** Plugin-owned error with a stable wire code and a safe, body-free message. */
export class GatewayError extends Error {
  readonly code: GatewayErrorCode
  readonly retryable: boolean
  readonly retryAfterMs: number | undefined

  constructor(code: GatewayErrorCode, message: string, options: { readonly retryable?: boolean; readonly retryAfterMs?: number } = {}) {
    super(message)
    this.name = 'GatewayError'
    this.code = code
    this.retryable = options.retryable ?? RETRYABLE[code]
    this.retryAfterMs = options.retryAfterMs
  }

  toInnerError(): InnerError {
    const validRetryAfter = this.retryAfterMs !== undefined
      && Number.isSafeInteger(this.retryAfterMs)
      && this.retryAfterMs >= 1
    return validRetryAfter
      ? { code: this.code, message: this.message, retryable: this.retryable, retryAfterMs: this.retryAfterMs }
      : { code: this.code, message: this.message, retryable: this.retryable }
  }
}

export function invalidArgument(message: string): GatewayError {
  return new GatewayError('invalid_argument', message)
}

/** Map an unknown thrown value to a safe GatewayError without echoing its message. */
export function toGatewayError(error: unknown): GatewayError {
  if (error instanceof GatewayError) return error
  const code = remoteErrorCode(error)
  if (code !== undefined) return mapRemoteErrorCode(code)
  if (isAbortError(error)) return new GatewayError('timeout', 'request timed out')
  return new GatewayError('internal', 'internal error')
}

function isAbortError(error: unknown): boolean {
  return typeof error === 'object' && error !== null
    && (error as { readonly name?: unknown }).name === 'AbortError'
}

/**
 * Read a RemoteError code structurally. The Host's RemoteError carries
 * `isDSHRemoteError: true` and a stable string `code` (dsh-typert-protocol).
 */
export function remoteErrorCode(error: unknown): string | undefined {
  if (typeof error !== 'object' || error === null) return undefined
  const record = error as { readonly code?: unknown; readonly isDSHRemoteError?: unknown; readonly name?: unknown }
  if (record.isDSHRemoteError === true && typeof record.code === 'string') return record.code
  // Some internal Host wrappers surface plain Errors with a string `code`.
  if (record.name === 'RemoteError' && typeof record.code === 'string') return record.code
  return undefined
}

/** Map Host session-controller error codes to the plan §5.5 vocabulary. */
export function mapRemoteErrorCode(code: string): GatewayError {
  switch (code) {
    case 'session/not-found':
    case 'subagent/not-found':
      return new GatewayError('not_found', 'session not found')
    case 'subagent/unauthorized':
      return new GatewayError('forbidden', 'session access denied')
    case 'gateway/bad-request':
    case 'session/invalid-time-zone':
    case 'session/attachment-invalid':
      return new GatewayError('invalid_argument', 'invalid argument')
    case 'session/conflict':
    case 'agent-preset/conflict':
      return new GatewayError('conflict', 'session conflict')
    case 'session/agent-busy':
    case 'session/writer-held':
      return new GatewayError('conflict', 'session busy', { retryable: true })
    case 'session/wait-timeout':
    case 'session/observation-ended':
      return new GatewayError('timeout', 'session wait timed out')
    case 'gateway/cancelled':
      return new GatewayError('timeout', 'request cancelled')
    case 'gateway/internal':
      return new GatewayError('internal', 'internal error')
    default:
      return new GatewayError('internal', 'internal error')
  }
}
