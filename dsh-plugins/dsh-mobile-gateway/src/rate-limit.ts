import type { ResolvedRateLimitConfig } from './config.js'

interface Bucket {
  tokens: number
  lastRefill: number
}

export type RateLimitDecision =
  | { readonly ok: true }
  | { readonly ok: false; readonly retryAfterMs: number }

const MAX_BUCKETS = 10000

/** Per-device token bucket: `burst` capacity, refilled at requestsPerMinute / 60000 per ms. */
export class DeviceRateLimiter {
  private readonly buckets = new Map<string, Bucket>()
  private readonly ratePerMs: number
  private readonly capacity: number

  constructor(config: ResolvedRateLimitConfig) {
    this.capacity = config.burst
    this.ratePerMs = config.requestsPerMinute / 60000
  }

  consume(deviceId: string, now: number): RateLimitDecision {
    let bucket = this.buckets.get(deviceId)
    if (bucket === undefined) {
      if (this.buckets.size >= MAX_BUCKETS) this.prune(now)
      bucket = { tokens: this.capacity, lastRefill: now }
      this.buckets.set(deviceId, bucket)
    }
    const elapsed = Math.max(0, now - bucket.lastRefill)
    bucket.tokens = Math.min(this.capacity, bucket.tokens + elapsed * this.ratePerMs)
    bucket.lastRefill = now
    if (bucket.tokens >= 1) {
      bucket.tokens -= 1
      return { ok: true }
    }
    const missing = 1 - bucket.tokens
    const retryAfterMs = Math.max(1, Math.ceil(missing / this.ratePerMs))
    return { ok: false, retryAfterMs }
  }

  /** Drop buckets idle for over an hour. */
  private prune(now: number): void {
    for (const [key, bucket] of this.buckets) {
      if (now - bucket.lastRefill > 60 * 60 * 1000) this.buckets.delete(key)
    }
  }
}
