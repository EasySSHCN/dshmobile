/**
 * Gateway process epoch (0.2.7 replay-loop hardening, tier 2 of
 * docs/重放帧断连循环-诊断-20270101.md).
 *
 * The epoch increments once per gateway process start and persists in the
 * current-user data dir, together with the kids of retired sessions. Frames
 * sealed under a retired (previous-generation) kid answer
 * `gateway_restarted(reason=session_absent)` instead of `kid_mismatch`, so the
 * phone-side three-code invalidation guard resets cleanly instead of looping.
 * The store never holds plaintext tokens — kids and counters only.
 */

import { existsSync, readFileSync } from 'node:fs'
import { writeProtectedJsonSync } from './store.js'

type EpochFile = { v: 1; epoch: number; retiredKids: Record<string, string[]>; lastKids?: Record<string, string> }

const KID_MAX_BYTES = 64
const DEVICE_ID_MAX_BYTES = 128

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

export class GatewayEpochStore {
  private epochValue = 0
  private readonly retired = new Map<string, Set<string>>()
  /** Current-generation kid per device (persisted so the NEXT start retires it). */
  private readonly lastKids = new Map<string, string>()
  private readonly maxRetiredPerDevice: number

  constructor(readonly file: string, options: { readonly maxRetiredPerDevice?: number } = {}) {
    this.maxRetiredPerDevice = options.maxRetiredPerDevice ?? 8
    this.load()
  }

  private load(): void {
    this.epochValue = 0
    this.retired.clear()
    if (!existsSync(this.file)) return
    let raw: unknown
    try {
      raw = JSON.parse(readFileSync(this.file, 'utf8'))
    } catch {
      return
    }
    if (!isRecord(raw) || raw.v !== 1) return
    if (typeof raw.epoch === 'number' && Number.isSafeInteger(raw.epoch) && raw.epoch > 0) {
      this.epochValue = raw.epoch
    }
    if (isRecord(raw.retiredKids)) {
      for (const [deviceId, kids] of Object.entries(raw.retiredKids)) {
        if (typeof deviceId !== 'string' || deviceId.length === 0 || deviceId.length > DEVICE_ID_MAX_BYTES) continue
        if (!Array.isArray(kids)) continue
        const set = new Set<string>()
        for (const kid of kids) {
          if (typeof kid === 'string' && kid.length > 0 && kid.length <= KID_MAX_BYTES) set.add(kid)
        }
        if (set.size > 0) this.retired.set(deviceId, set)
      }
    }
    // Kids recorded as "current" by the previous process belong to a retired
    // generation now: a fresh process must answer old-generation frames with
    // gateway_restarted even before the device re-handshakes.
    if (isRecord(raw.lastKids)) {
      for (const [deviceId, kid] of Object.entries(raw.lastKids)) {
        if (typeof deviceId !== 'string' || deviceId.length === 0 || deviceId.length > DEVICE_ID_MAX_BYTES) continue
        if (typeof kid !== 'string' || kid.length === 0 || kid.length > KID_MAX_BYTES) continue
        let set = this.retired.get(deviceId)
        if (set === undefined) {
          set = new Set<string>()
          this.retired.set(deviceId, set)
        }
        set.add(kid)
      }
    }
  }

  get epoch(): number {
    return this.epochValue
  }

  /** Increment the generation for a fresh process start; persists atomically. */
  nextEpoch(): number {
    this.epochValue += 1
    this.persist()
    return this.epochValue
  }

  /** Remember the kid of a replaced/removed session generation. */
  retireKid(deviceId: string, kid: string): void {
    if (deviceId.length === 0 || deviceId.length > DEVICE_ID_MAX_BYTES) return
    if (kid.length === 0 || kid.length > KID_MAX_BYTES) return
    let set = this.retired.get(deviceId)
    if (set === undefined) {
      set = new Set<string>()
      this.retired.set(deviceId, set)
    }
    if (set.has(kid)) return
    set.add(kid)
    while (set.size > this.maxRetiredPerDevice) {
      const oldest = set.values().next().value
      if (oldest === undefined) break
      set.delete(oldest)
    }
    this.persist()
  }

  isRetired(deviceId: string, kid: string): boolean {
    return this.retired.get(deviceId)?.has(kid) === true
  }

  /** Record the kid of the CURRENT-generation session for a device. */
  noteKid(deviceId: string, kid: string): void {
    if (deviceId.length === 0 || deviceId.length > DEVICE_ID_MAX_BYTES) return
    if (kid.length === 0 || kid.length > KID_MAX_BYTES) return
    if (this.lastKids.get(deviceId) === kid) return
    this.lastKids.set(deviceId, kid)
    this.persist()
  }

  private persist(): void {
    const retiredKids: Record<string, string[]> = {}
    for (const [deviceId, set] of this.retired) {
      retiredKids[deviceId] = [...set]
    }
    const lastKids: Record<string, string> = {}
    for (const [deviceId, kid] of this.lastKids) {
      lastKids[deviceId] = kid
    }
    const payload: EpochFile = { v: 1, epoch: this.epochValue, retiredKids, lastKids }
    try {
      writeProtectedJsonSync(this.file, payload)
    } catch {
      // Best effort: epoch persistence must not break the transport path.
    }
  }
}
