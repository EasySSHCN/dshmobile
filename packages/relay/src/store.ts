import { mkdirSync } from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import type { BridgeRecord, DeviceRecord } from './types.js';

interface SqlBridgeRow {
  bridge_id: string;
  token_hash: string;
  created_at: number;
  updated_at: number;
}

interface SqlDeviceRow {
  device_id: string;
  bridge_id: string;
  token_hash: string;
  metadata: string;
  created_at: number;
  updated_at: number;
}

function isBridgeRow(value: unknown): value is SqlBridgeRow {
  if (typeof value !== 'object' || value === null) return false;
  const row = value as Record<string, unknown>;
  return typeof row.bridge_id === 'string'
    && typeof row.token_hash === 'string'
    && typeof row.created_at === 'number'
    && typeof row.updated_at === 'number';
}

function isDeviceRow(value: unknown): value is SqlDeviceRow {
  if (typeof value !== 'object' || value === null) return false;
  const row = value as Record<string, unknown>;
  return typeof row.device_id === 'string'
    && typeof row.bridge_id === 'string'
    && typeof row.token_hash === 'string'
    && typeof row.metadata === 'string'
    && typeof row.created_at === 'number'
    && typeof row.updated_at === 'number';
}

/**
 * SQLite (WAL) persistence for token hashes, bridge routes, device routes and
 * non-sensitive device metadata. Online presence and pairing offers live only
 * in the relay process memory.
 */
export class RelayStore {
  private readonly db: DatabaseSync;

  constructor(storagePath: string) {
    if (storagePath !== ':memory:') mkdirSync(path.dirname(storagePath), { recursive: true });
    this.db = new DatabaseSync(storagePath);
    this.db.exec('PRAGMA journal_mode = WAL;');
    this.db.exec('PRAGMA foreign_keys = ON;');
    this.db.exec('PRAGMA busy_timeout = 5000;');
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS bridges (
        bridge_id TEXT PRIMARY KEY,
        token_hash TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS devices (
        device_id TEXT PRIMARY KEY,
        bridge_id TEXT NOT NULL REFERENCES bridges(bridge_id) ON DELETE CASCADE,
        token_hash TEXT NOT NULL,
        metadata TEXT NOT NULL DEFAULT '{}',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_devices_bridge ON devices(bridge_id);
    `);
  }

  upsertBridge(bridgeId: string, tokenHash: string, now = Date.now()): void {
    this.db.prepare(`
      INSERT INTO bridges (bridge_id, token_hash, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(bridge_id) DO UPDATE SET
        token_hash = excluded.token_hash,
        updated_at = excluded.updated_at
    `).run(bridgeId, tokenHash, now, now);
  }

  getBridge(bridgeId: string): BridgeRecord | null {
    const row = this.db.prepare('SELECT bridge_id, token_hash, created_at, updated_at FROM bridges WHERE bridge_id = ?').get(bridgeId);
    if (!isBridgeRow(row)) return null;
    return {
      bridgeId: row.bridge_id,
      tokenHash: row.token_hash,
      createdAt: row.created_at,
      updatedAt: row.updated_at,
    };
  }

  listBridgeIds(): string[] {
    const rows = this.db.prepare('SELECT bridge_id FROM bridges').all();
    const ids: string[] = [];
    for (const row of rows) {
      if (typeof row === 'object' && row !== null && typeof (row as { bridge_id?: unknown }).bridge_id === 'string') {
        ids.push((row as { bridge_id: string }).bridge_id);
      }
    }
    return ids;
  }

  /** Insert or update a device under the same bridge; ownership changes are rejected. */
  upsertDevice(input: {
    readonly deviceId: string;
    readonly bridgeId: string;
    readonly tokenHash: string;
    readonly metadata: string;
    readonly now?: number;
  }): { readonly ok: true; readonly created: boolean } | { readonly ok: false; readonly reason: 'conflict' } {
    const now = input.now ?? Date.now();
    const existing = this.getDevice(input.deviceId);
    if (existing !== null && existing.bridgeId !== input.bridgeId) {
      return { ok: false, reason: 'conflict' };
    }
    if (existing === null) {
      this.db.prepare(`
        INSERT INTO devices (device_id, bridge_id, token_hash, metadata, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
      `).run(input.deviceId, input.bridgeId, input.tokenHash, input.metadata, now, now);
      return { ok: true, created: true };
    }
    this.db.prepare(`
      UPDATE devices SET token_hash = ?, metadata = ?, updated_at = ?
      WHERE device_id = ? AND bridge_id = ?
    `).run(input.tokenHash, input.metadata, now, input.deviceId, input.bridgeId);
    return { ok: true, created: false };
  }

  /**
   * Controlled ownership re-association (hello self-heal path only, relay.ts
   * authenticateDevice). Unlike upsertDevice this bypasses the bridge-conflict
   * guard on purpose: the caller must have proven the orphan condition
   * (recorded bridge offline AND exactly one online bridge candidate).
   * Terminal (revoked) devices are gone from the store and report false.
   */
  reassociateDevice(deviceId: string, bridgeId: string, now = Date.now()): boolean {
    const existing = this.getDevice(deviceId);
    if (existing === null || existing.bridgeId === bridgeId) return false;
    if (this.getBridge(bridgeId) === null) return false;
    const result = this.db.prepare(
      'UPDATE devices SET bridge_id = ?, updated_at = ? WHERE device_id = ?'
    ).run(bridgeId, now, deviceId);
    return Number(result.changes) > 0;
  }

  getDevice(deviceId: string): DeviceRecord | null {
    const row = this.db.prepare(`
      SELECT device_id, bridge_id, token_hash, metadata, created_at, updated_at
      FROM devices WHERE device_id = ?
    `).get(deviceId);
    if (!isDeviceRow(row)) return null;
    return {
      deviceId: row.device_id,
      bridgeId: row.bridge_id,
      tokenHash: row.token_hash,
      metadata: row.metadata,
      createdAt: row.created_at,
      updatedAt: row.updated_at,
    };
  }

  revokeDevice(deviceId: string): boolean {
    const result = this.db.prepare('DELETE FROM devices WHERE device_id = ?').run(deviceId);
    return Number(result.changes) > 0;
  }

  journalMode(): string {
    const row = this.db.prepare('PRAGMA journal_mode').get();
    if (typeof row === 'object' && row !== null && typeof (row as { journal_mode?: unknown }).journal_mode === 'string') {
      return (row as { journal_mode: string }).journal_mode;
    }
    return 'unknown';
  }

  close(): void {
    this.db.close();
  }
}
