import { createHash } from 'node:crypto'
import { appendFileSync, chmodSync, existsSync, mkdirSync, renameSync, rmSync, statSync } from 'node:fs'
import path from 'node:path'

/** Audit field set is fixed by plan §7; nothing else may be written. */
export interface AuditRecord {
  readonly ts: string
  readonly event: string
  readonly deviceId: string | null
  readonly sessionId: string | null
  readonly requestId: string | null
  readonly action: string
  readonly result: string
  readonly bytes: number
  readonly durationMs: number
}

export interface AuditOptions {
  readonly file: string
  readonly maxBytes: number
  readonly now?: () => number
}

/** Irreversible audit identifier: SHA-256 hex of the raw identifier. */
export function hashAuditId(value: string): string {
  return createHash('sha256').update(value, 'utf8').digest('hex')
}

/**
 * Append-only JSONL audit log with size rotation (`<file>` -> `<file>.1`).
 * The file is created with mode 0600 (on Windows the mode bit is advisory;
 * the parent directory inherits the user's profile ACL).
 */
export class AuditLogger {
  private readonly file: string
  private readonly maxBytes: number
  private readonly now: () => number
  private size: number | undefined

  constructor(options: AuditOptions) {
    this.file = options.file
    this.maxBytes = options.maxBytes
    this.now = options.now ?? Date.now
  }

  write(input: Omit<AuditRecord, 'ts'> & { readonly ts?: string }): void {
    const record: AuditRecord = {
      ts: input.ts ?? new Date(this.now()).toISOString(),
      event: input.event,
      deviceId: input.deviceId === null ? null : hashAuditId(input.deviceId),
      sessionId: input.sessionId === null ? null : hashAuditId(input.sessionId),
      requestId: input.requestId,
      action: input.action,
      result: input.result,
      bytes: input.bytes,
      durationMs: input.durationMs,
    }
    const line = `${JSON.stringify(record)}\n`
    const lineBytes = Buffer.byteLength(line, 'utf8')
    try {
      mkdirSync(path.dirname(this.file), { recursive: true })
      this.size ??= existsSync(this.file) ? statSync(this.file).size : 0
      if (this.size > 0 && this.size + lineBytes > this.maxBytes) {
        this.rotate()
      }
      const created = !existsSync(this.file)
      appendFileSync(this.file, line, { encoding: 'utf8', mode: 0o600 })
      if (created) this.restrict()
      this.size += lineBytes
    } catch {
      // Audit failures must never take the gateway down; the next request retries.
      this.size = undefined
    }
  }

  private rotate(): void {
    const previous = `${this.file}.1`
    try {
      rmSync(previous, { force: true })
      renameSync(this.file, previous)
      this.restrict(previous)
    } catch {
      // Rotation is best effort; a failed rename still allows appending.
    }
    this.size = 0
  }

  private restrict(file = this.file): void {
    try {
      chmodSync(file, 0o600)
    } catch {
      // Windows does not map POSIX mode bits; ACLs come from the user profile.
    }
  }
}
