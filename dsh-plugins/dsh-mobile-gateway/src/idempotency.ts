export interface IdempotencyEntry {
  readonly fingerprint: string
  readonly expiresAt: number
  readonly state: 'pending' | 'done'
  readonly result?: unknown
  /** Settles when the first caller finishes; present only while pending. */
  readonly promise?: Promise<unknown>
}

const MAX_ENTRIES = 10000

/** In-memory TTL idempotency table; expired entries are pruned on access. */
export class IdempotencyStore {
  private readonly entries = new Map<string, IdempotencyEntry>()

  constructor(private readonly maxEntries = MAX_ENTRIES) {}

  get(key: string, now: number): IdempotencyEntry | undefined {
    this.prune(now)
    return this.entries.get(key)
  }

  put(key: string, entry: IdempotencyEntry, now: number): void {
    this.prune(now)
    if (this.entries.size >= this.maxEntries && !this.entries.has(key)) {
      // Evict the oldest insertion to keep memory bounded.
      const oldest = this.entries.keys().next()
      if (oldest.done === false) this.entries.delete(oldest.value)
    }
    this.entries.set(key, entry)
  }

  delete(key: string): void {
    this.entries.delete(key)
  }

  get size(): number {
    return this.entries.size
  }

  private prune(now: number): void {
    for (const [key, entry] of this.entries) {
      if (entry.expiresAt <= now) this.entries.delete(key)
    }
  }
}
