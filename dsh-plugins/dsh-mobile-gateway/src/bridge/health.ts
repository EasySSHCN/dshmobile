import net from 'node:net'

/** TCP connect probe. Any connect success means the listener is accepting. */
export function probeTcp(host: string, port: number, timeoutMs: number): Promise<boolean> {
  return new Promise((resolve) => {
    let settled = false
    const socket = net.connect({ host, port })
    const finish = (ok: boolean): void => {
      if (settled) return
      settled = true
      socket.removeAllListeners()
      socket.destroy()
      resolve(ok)
    }
    socket.setTimeout(timeoutMs, () => finish(false))
    socket.once('connect', () => finish(true))
    socket.once('error', () => finish(false))
  })
}

export interface ParsedBridgeLine {
  readonly event: string
  readonly result: string
}

/**
 * Parse one bridge stdout/stderr JSON line into a bounded, allowlisted view
 * (`event` + `result` only). Non-JSON lines and lines without an event return
 * null; unknown fields (e.g. profileId/connectionId) are not retained.
 */
export function parseBridgeEventLine(line: string): ParsedBridgeLine | null {
  const trimmed = line.trim()
  if (trimmed === '' || trimmed[0] !== '{') return null
  if (trimmed.length > 64 * 1024) return null
  let parsed: unknown
  try {
    parsed = JSON.parse(trimmed)
  } catch {
    return null
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return null
  const record = parsed as Record<string, unknown>
  if (typeof record.event !== 'string' || record.event === '') return null
  let result = ''
  if (typeof record.result === 'string') result = record.result
  else if (typeof record.error === 'string') result = record.error
  else if (typeof record.signal === 'string') result = record.signal
  else if (record.event === 'started') result = 'ok'
  return {
    event: record.event.slice(0, 64),
    result: result.slice(0, 64),
  }
}

/** Exponential backoff delay with jitter; attempts are 1-based. */
export function computeBackoffDelay(options: {
  readonly baseMs: number
  readonly maxMs: number
  readonly jitter: number
  readonly attempt: number
  readonly random: number
}): number {
  const attempt = Math.max(1, Math.floor(options.attempt))
  const exponent = Math.min(30, attempt - 1)
  const raw = Math.min(options.maxMs, options.baseMs * 2 ** exponent)
  const jitter = Math.min(1, Math.max(0, options.jitter))
  const random = Math.min(1, Math.max(0, options.random))
  const factor = 1 + (random * 2 - 1) * jitter
  return Math.max(0, Math.min(options.maxMs, Math.round(raw * factor)))
}
