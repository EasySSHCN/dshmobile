import { randomBytes } from 'node:crypto'
import { mkdir, open, readFile, unlink } from 'node:fs/promises'
import path from 'node:path'
import { isPidAlive as defaultIsPidAlive } from './processes.js'

export interface SpawnLock {
  readonly path: string
  release(): Promise<void>
}

export interface AcquireSpawnLockOptions {
  readonly lockPath: string
  readonly pid: number
  readonly now: () => number
  readonly maxAgeMs?: number
  readonly isAlive?: (pid: number) => boolean
}

type LockRecord = { readonly pid: number; readonly startedAt: number; readonly nonce: string }

function parseLock(raw: string): LockRecord | null {
  try {
    const value: unknown = JSON.parse(raw)
    if (typeof value !== 'object' || value === null || Array.isArray(value)) return null
    const record = value as Record<string, unknown>
    if (typeof record.pid !== 'number' || !Number.isFinite(record.pid) || record.pid <= 0) return null
    if (typeof record.startedAt !== 'number' || !Number.isFinite(record.startedAt)) return null
    if (typeof record.nonce !== 'string' || record.nonce === '') return null
    return { pid: record.pid, startedAt: record.startedAt, nonce: record.nonce }
  } catch {
    return null
  }
}

async function removeIfPresent(file: string): Promise<void> {
  try {
    await unlink(file)
  } catch (error) {
    if ((error as NodeJS.ErrnoException | undefined)?.code !== 'ENOENT') throw error
  }
}

async function tryCreate(lockPath: string, record: LockRecord): Promise<boolean> {
  try {
    const handle = await open(lockPath, 'wx')
    try {
      await handle.writeFile(JSON.stringify(record), 'utf8')
    } finally {
      await handle.close()
    }
    return true
  } catch (error) {
    if ((error as NodeJS.ErrnoException | undefined)?.code === 'EEXIST') return false
    throw error
  }
}

/**
 * Best-effort spawn race lock. Stale locks (dead owner or older than 60s) are
 * cleared; a live lock makes the caller skip spawning this cycle.
 */
export async function acquireSpawnLock(
  options: AcquireSpawnLockOptions,
): Promise<{ readonly ok: true; readonly lock: SpawnLock } | { readonly ok: false; readonly reason: 'lock_busy' }> {
  const maxAgeMs = options.maxAgeMs ?? 60_000
  const isAlive = options.isAlive ?? defaultIsPidAlive
  const nonce = randomBytes(12).toString('hex')
  const record: LockRecord = { pid: options.pid, startedAt: options.now(), nonce }
  await mkdir(path.dirname(options.lockPath), { recursive: true })

  for (let attempt = 0; attempt < 2; attempt += 1) {
    if (await tryCreate(options.lockPath, record)) {
      return {
        ok: true,
        lock: {
          path: options.lockPath,
          async release(): Promise<void> {
            try {
              const raw = await readFile(options.lockPath, 'utf8')
              const current = parseLock(raw)
              if (current !== null && current.nonce !== nonce) return
              await removeIfPresent(options.lockPath)
            } catch (error) {
              if ((error as NodeJS.ErrnoException | undefined)?.code !== 'ENOENT') throw error
            }
          },
        },
      }
    }
    let existing: LockRecord | null = null
    try {
      existing = parseLock(await readFile(options.lockPath, 'utf8'))
    } catch {
      existing = null
    }
    const stale = existing === null
      || !isAlive(existing.pid)
      || options.now() - existing.startedAt > maxAgeMs
      || options.now() < existing.startedAt - maxAgeMs
    if (!stale) return { ok: false, reason: 'lock_busy' }
    await removeIfPresent(options.lockPath)
  }
  return { ok: false, reason: 'lock_busy' }
}
