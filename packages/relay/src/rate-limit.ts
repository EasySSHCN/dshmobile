/** In-memory token buckets and sliding-window limiters. */

export class TokenBucket {
  private tokens: number;
  private lastRefill: number;
  private readonly capacity: number;
  private readonly refillPerMs: number;

  constructor(capacity: number, refillPerMs: number, now = Date.now()) {
    this.capacity = Math.max(1, capacity);
    this.refillPerMs = Math.max(0, refillPerMs);
    this.tokens = this.capacity;
    this.lastRefill = now;
  }

  private refill(now: number): void {
    if (now <= this.lastRefill) return;
    const elapsed = now - this.lastRefill;
    this.tokens = Math.min(this.capacity, this.tokens + elapsed * this.refillPerMs);
    this.lastRefill = now;
  }

  tryTake(now = Date.now()): boolean {
    this.refill(now);
    if (this.tokens >= 1) {
      this.tokens -= 1;
      return true;
    }
    return false;
  }

  retryAfterMs(now = Date.now()): number {
    this.refill(now);
    if (this.tokens >= 1) return 0;
    if (this.refillPerMs <= 0) return 60_000;
    return Math.ceil((1 - this.tokens) / this.refillPerMs);
  }
}

export class KeyedTokenBuckets {
  private readonly buckets = new Map<string, TokenBucket>();
  private readonly capacity: number;
  private readonly refillPerMs: number;
  private readonly maxKeys: number;

  constructor(requestsPerWindow: number, windowMs: number, burst: number, maxKeys = 10_000) {
    this.capacity = Math.max(1, burst);
    this.refillPerMs = Math.max(0, requestsPerWindow) / Math.max(1, windowMs);
    this.maxKeys = Math.max(16, maxKeys);
  }

  tryTake(key: string, now = Date.now()): { readonly allowed: boolean; readonly retryAfterMs: number } {
    let bucket = this.buckets.get(key);
    if (bucket === undefined) {
      if (this.buckets.size >= this.maxKeys) {
        const oldest = this.buckets.keys().next().value;
        if (typeof oldest === 'string') this.buckets.delete(oldest);
      }
      bucket = new TokenBucket(this.capacity, this.refillPerMs, now);
      this.buckets.set(key, bucket);
    }
    const allowed = bucket.tryTake(now);
    return { allowed, retryAfterMs: allowed ? 0 : bucket.retryAfterMs(now) };
  }

  delete(key: string): void {
    this.buckets.delete(key);
  }
}

/** Sliding-window limiter, used for unpaired pairing attempts per IP. */
export class SlidingWindowLimiter {
  private readonly hits = new Map<string, number[]>();
  private readonly maxHits: number;
  private readonly windowMs: number;
  private readonly maxKeys: number;

  constructor(maxHits: number, windowMs: number, maxKeys = 10_000) {
    this.maxHits = Math.max(1, maxHits);
    this.windowMs = Math.max(1, windowMs);
    this.maxKeys = Math.max(16, maxKeys);
  }

  tryTake(key: string, now = Date.now()): { readonly allowed: boolean; readonly retryAfterMs: number } {
    const cutoff = now - this.windowMs;
    let entries = this.hits.get(key);
    if (entries === undefined) {
      if (this.hits.size >= this.maxKeys) {
        const oldest = this.hits.keys().next().value;
        if (typeof oldest === 'string') this.hits.delete(oldest);
      }
      entries = [];
      this.hits.set(key, entries);
    }
    while (entries.length > 0 && (entries[0] ?? 0) <= cutoff) entries.shift();
    if (entries.length >= this.maxHits) {
      const oldest = entries[0] ?? now;
      return { allowed: false, retryAfterMs: Math.max(1, oldest + this.windowMs - now) };
    }
    entries.push(now);
    return { allowed: true, retryAfterMs: 0 };
  }

  cleanup(now = Date.now()): void {
    const cutoff = now - this.windowMs;
    for (const [key, entries] of this.hits) {
      while (entries.length > 0 && (entries[0] ?? 0) <= cutoff) entries.shift();
      if (entries.length === 0) this.hits.delete(key);
    }
  }
}
