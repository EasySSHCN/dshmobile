/**
 * Mobile-source mapping store (0.2.7): records which prompt requestIds entered
 * through the mobile transport (dispatcher.handlePrompt), so consumers (the PC
 * side plugin / logs) can tag messages by joining `data.source.rpcId` from the
 * Host session log with this map.
 *
 * Design notes:
 * - The gateway cannot modify DSH's persisted message records (the Host prompt
 *   schema has no source field), and the phone protocol schema (0.2.6) rejects
 *   unknown keys in projected history items (`expectKeys`), so the mapping is
 *   exposed out-of-band instead of being injected into protocol items.
 * - File lives under the current user's data dir, written atomically with mode
 *   0600 (POSIX; Windows ACLs come from the user profile), same posture as the
 *   E2E device store. Contents are identifiers only — no tokens, no text.
 * - Bounded growth: entries older than TTL are dropped on load/record, capped
 *   at MAX_ENTRIES (newest kept).
 */

import { existsSync, readFileSync } from 'node:fs'
import { writeProtectedJsonSync } from './e2e/store.js'

export interface SourceMapEntry {
  readonly requestId: string
  readonly sessionId: string
  readonly deviceId: string
  /** Epoch ms when the prompt was accepted by the gateway. */
  readonly ts: number
}

type SourceMapFile = { v: 1; entries: SourceMapEntry[] }

export const SOURCE_MAP_MAX_ENTRIES = 5000
export const SOURCE_MAP_TTL_MS = 30 * 24 * 60 * 60 * 1000

const REQUEST_ID_RE = /^[A-Za-z0-9_-]{1,128}$/
const SESSION_ID_RE = /^[A-Za-z0-9_.:-]{1,128}$/
const DEVICE_ID_RE = /^[A-Za-z0-9_-]{1,128}$/

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function parseEntry(value: unknown): SourceMapEntry | undefined {
  if (!isRecord(value)) return undefined
  const { requestId, sessionId, deviceId, ts } = value
  if (typeof requestId !== 'string' || !REQUEST_ID_RE.test(requestId)) return undefined
  if (typeof sessionId !== 'string' || !SESSION_ID_RE.test(sessionId)) return undefined
  if (typeof deviceId !== 'string' || !DEVICE_ID_RE.test(deviceId)) return undefined
  if (typeof ts !== 'number' || !Number.isFinite(ts) || ts <= 0) return undefined
  return { requestId, sessionId, deviceId, ts }
}

/** Minimal store surface the dispatcher depends on (keeps tests decoupled). */
export interface SourceMapRecorder {
  record(requestId: string, sessionId: string, deviceId: string): boolean
  has(requestId: string): boolean
  bySession(sessionId: string, limit?: number): SourceMapEntry[]
}

export class SourceMapStore implements SourceMapRecorder {
  private readonly entries = new Map<string, SourceMapEntry>()
  private readonly maxEntries: number
  private readonly ttlMs: number
  private readonly now: () => number

  constructor(
    readonly file: string,
    options: { readonly maxEntries?: number; readonly ttlMs?: number; readonly now?: () => number } = {},
  ) {
    this.maxEntries = options.maxEntries ?? SOURCE_MAP_MAX_ENTRIES
    this.ttlMs = options.ttlMs ?? SOURCE_MAP_TTL_MS
    this.now = options.now ?? Date.now
  }

  /**
   * Load persisted entries; a missing or corrupt file starts empty (the store
   * must never break prompt handling because of its own persistence).
   */
  load(): void {
    this.entries.clear()
    if (!existsSync(this.file)) return
    let raw: unknown
    try {
      raw = JSON.parse(readFileSync(this.file, 'utf8'))
    } catch {
      return
    }
    if (!isRecord(raw) || raw.v !== 1 || !Array.isArray(raw.entries)) return
    const cutoff = this.now() - this.ttlMs
    for (const item of raw.entries) {
      const entry = parseEntry(item)
      if (entry === undefined || entry.ts < cutoff) continue
      this.entries.set(entry.requestId, entry)
    }
    this.trim()
  }

  /** Record one accepted mobile prompt; persists atomically. Returns success. */
  record(requestId: string, sessionId: string, deviceId: string): boolean {
    if (!REQUEST_ID_RE.test(requestId) || !SESSION_ID_RE.test(sessionId) || !DEVICE_ID_RE.test(deviceId)) {
      return false
    }
    const entry: SourceMapEntry = { requestId, sessionId, deviceId, ts: this.now() }
    const cutoff = entry.ts - this.ttlMs
    for (const [id, existing] of this.entries) {
      if (existing.ts < cutoff) this.entries.delete(id)
    }
    this.entries.set(requestId, entry)
    this.trim()
    return this.persist()
  }

  has(requestId: string): boolean {
    return this.entries.has(requestId)
  }

  /** Entries for one session, oldest first; newest `limit` kept when given. */
  bySession(sessionId: string, limit?: number): SourceMapEntry[] {
    const all = [...this.entries.values()].filter(entry => entry.sessionId === sessionId)
    all.sort((a, b) => a.ts - b.ts)
    return limit === undefined ? all : all.slice(Math.max(0, all.length - limit))
  }

  get size(): number {
    return this.entries.size
  }

  private trim(): void {
    if (this.entries.size <= this.maxEntries) return
    const ordered = [...this.entries.values()].sort((a, b) => a.ts - b.ts)
    for (const entry of ordered.slice(0, this.entries.size - this.maxEntries)) {
      this.entries.delete(entry.requestId)
    }
  }

  private persist(): boolean {
    const payload: SourceMapFile = { v: 1, entries: [...this.entries.values()].sort((a, b) => a.ts - b.ts) }
    try {
      writeProtectedJsonSync(this.file, payload)
      return true
    } catch {
      // Best effort: a failed map write must not fail the prompt path.
      return false
    }
  }
}
