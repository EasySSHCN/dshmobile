/**
 * User-data persistence for the gateway E2E layer.
 *
 * Files live under the current user's data directory and are written
 * atomically with mode 0600 (POSIX; on Windows the user-profile ACL is the
 * effective boundary, same posture as the P0 instance file).
 * Plaintext relay tokens are never written or logged.
 */

import { randomBytes } from 'node:crypto'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import path from 'node:path'
import {
  CRYPTO,
  E2EError,
  b64urlDecode,
  b64urlEncode,
  constantTimeEqual,
  generateX25519KeyPair,
  hostFingerprintFromPublicKey,
  randomId,
  verifyRelayToken,
  x25519PublicFromPrivate,
  type RawKeyPair,
} from './keys.js'
import {
  hostIdentityFromKeyPair,
  type DeviceRecord,
  type DeviceRegistryLike,
  type HostIdentity,
} from './pairing.js'

function restrict(file: string): void {
  try {
    chmodSync(file, 0o600)
  } catch {
    // Windows does not map POSIX mode bits; ACLs come from the user profile.
  }
}

/** Atomic JSON write with a same-directory temp file + rename. */
export function writeProtectedJsonSync(file: string, value: unknown): void {
  const dir = path.dirname(file)
  mkdirSync(dir, { recursive: true })
  const tmp = path.join(dir, `.${path.basename(file)}.${process.pid}.${randomBytes(6).toString('hex')}.tmp`)
  try {
    writeFileSync(tmp, `${JSON.stringify(value)}\n`, { encoding: 'utf8', mode: 0o600 })
    restrict(tmp)
    renameSync(tmp, file)
    restrict(file)
  } catch (error) {
    rmSync(tmp, { force: true })
    throw error
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

/** Stored device record: public fields only; no plaintext relay token. */
export type StoredDevice = {
  deviceId: string
  /** Cleared (null) on revoke so no usable public key remains. */
  deviceStaticPub: string | null
  deviceName: string
  /** base64url(SHA-256(deviceStaticPub)[0..16]) captured at pairing time. */
  fingerprint: string
  relayTokenHash: string
  createdAt: number
  revokedAt: number | null
}

export type PublicDeviceView = {
  deviceId: string
  name: string
  fingerprint: string
  createdAt: number
  revokedAt: number | null
  status: 'active' | 'revoked'
}

type DeviceFile = { v: 1; devices: StoredDevice[] }

function parseStoredDevice(value: unknown): StoredDevice | undefined {
  if (!isRecord(value)) return undefined
  const { deviceId, deviceStaticPub, deviceName, fingerprint, relayTokenHash, createdAt, revokedAt } = value
  if (typeof deviceId !== 'string' || deviceId.length === 0 || deviceId.length > 128) return undefined
  if (deviceStaticPub !== null && (typeof deviceStaticPub !== 'string' || deviceStaticPub.length === 0)) return undefined
  if (typeof deviceName !== 'string' || deviceName.length === 0 || deviceName.length > 256) return undefined
  if (typeof fingerprint !== 'string' || fingerprint.length === 0 || fingerprint.length > 128) return undefined
  if (typeof relayTokenHash !== 'string' || relayTokenHash.length === 0 || relayTokenHash.length > 128) return undefined
  if (typeof createdAt !== 'number' || !Number.isSafeInteger(createdAt) || createdAt < 0) return undefined
  if (revokedAt !== null && (typeof revokedAt !== 'number' || !Number.isSafeInteger(revokedAt) || revokedAt < 0)) return undefined
  return { deviceId, deviceStaticPub, deviceName, fingerprint, relayTokenHash, createdAt, revokedAt }
}

export class DeviceStore implements DeviceRegistryLike {
  private readonly file: string
  private readonly now: () => number
  private readonly devices = new Map<string, StoredDevice>()

  constructor(file: string, now: () => number = Date.now) {
    this.file = file
    this.now = now
    this.load()
  }

  private load(): void {
    if (!existsSync(this.file)) return
    let parsed: unknown
    try {
      parsed = JSON.parse(readFileSync(this.file, 'utf8'))
    } catch {
      throw new Error('device store is unreadable')
    }
    if (!isRecord(parsed) || parsed.v !== 1 || !Array.isArray(parsed.devices)) {
      throw new Error('device store has an invalid shape')
    }
    for (const raw of parsed.devices) {
      const record = parseStoredDevice(raw)
      if (record === undefined) throw new Error('device store contains an invalid record')
      if (this.devices.has(record.deviceId)) throw new Error('device store contains duplicate device ids')
      this.devices.set(record.deviceId, record)
    }
  }

  private save(): void {
    const payload: DeviceFile = { v: 1, devices: [...this.devices.values()].map(record => ({ ...record })) }
    writeProtectedJsonSync(this.file, payload)
  }

  private toRecord(stored: StoredDevice): DeviceRecord {
    return {
      deviceId: stored.deviceId,
      deviceStaticPub: stored.deviceStaticPub ?? '',
      deviceName: stored.deviceName,
      relayTokenHash: stored.relayTokenHash,
      pairedAt: stored.createdAt,
      status: stored.revokedAt === null ? 'active' : 'revoked',
    }
  }

  get(deviceId: string): DeviceRecord | undefined {
    const stored = this.devices.get(deviceId)
    return stored === undefined ? undefined : this.toRecord(stored)
  }

  requireActive(deviceId: string): DeviceRecord {
    const stored = this.devices.get(deviceId)
    if (stored === undefined) throw new E2EError('device_unknown', { field: 'deviceId', rule: 'exists' })
    if (stored.revokedAt !== null) throw new E2EError('device_revoked', { field: 'deviceId', rule: 'active' })
    return this.toRecord(stored)
  }

  add(record: DeviceRecord): void {
    if (this.devices.has(record.deviceId)) {
      throw new E2EError('device_exists', { field: 'deviceId', rule: 'duplicate' })
    }
    const rawPub = b64urlDecode(record.deviceStaticPub, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: 'deviceStaticPub' })
    const stored: StoredDevice = {
      deviceId: record.deviceId,
      deviceStaticPub: record.deviceStaticPub,
      deviceName: record.deviceName,
      fingerprint: hostFingerprintFromPublicKey(rawPub),
      relayTokenHash: record.relayTokenHash,
      createdAt: record.pairedAt,
      revokedAt: null,
    }
    this.devices.set(record.deviceId, stored)
    this.save()
  }

  revoke(deviceId: string): boolean {
    const stored = this.devices.get(deviceId)
    if (stored === undefined) return false
    if (stored.revokedAt === null) {
      stored.revokedAt = this.now()
      stored.deviceStaticPub = null
      this.save()
    }
    return true
  }

  updateDeviceName(deviceId: string, name: string): void {
    const stored = this.devices.get(deviceId)
    if (stored === undefined) throw new E2EError('device_unknown', { field: 'deviceId', rule: 'exists' })
    stored.deviceName = name
    this.save()
  }

  list(): DeviceRecord[] {
    return [...this.devices.values()].map(stored => this.toRecord(stored))
  }

  listPublic(): PublicDeviceView[] {
    return [...this.devices.values()].map(stored => ({
      deviceId: stored.deviceId,
      name: stored.deviceName,
      fingerprint: stored.fingerprint,
      createdAt: stored.createdAt,
      revokedAt: stored.revokedAt,
      status: stored.revokedAt === null ? 'active' : 'revoked',
    }))
  }

  findByRelayToken(token: string): DeviceRecord | null {
    for (const stored of this.devices.values()) {
      if (stored.revokedAt !== null) continue
      if (verifyRelayToken(token, stored.relayTokenHash)) return this.toRecord(stored)
    }
    return null
  }

  /** Test/diagnostic helper: raw persisted entries (no token field exists). */
  snapshot(): StoredDevice[] {
    return [...this.devices.values()].map(stored => ({ ...stored }))
  }
}

// ---------------------------------------------------------------------------
// Host static identity
// ---------------------------------------------------------------------------

type HostIdentityFile = {
  v: 1
  privateKey: string
  publicKey: string
  fingerprint: string
  createdAt: number
}

/** Load the persistent host X25519 identity or create and persist a new one. */
export function loadOrCreateHostIdentity(file: string, now: () => number = Date.now): { identity: HostIdentity; created: boolean } {
  if (existsSync(file)) {
    let parsed: unknown
    try {
      parsed = JSON.parse(readFileSync(file, 'utf8'))
    } catch {
      throw new Error('host identity file is unreadable')
    }
    if (!isRecord(parsed) || parsed.v !== 1 || typeof parsed.privateKey !== 'string' || typeof parsed.publicKey !== 'string') {
      throw new Error('host identity file has an invalid shape')
    }
    const privateKey = b64urlDecode(parsed.privateKey, { bytes: CRYPTO.KEY_BYTES, field: 'hostIdentity.privateKey' })
    const publicKey = b64urlDecode(parsed.publicKey, { bytes: CRYPTO.PUBLIC_KEY_BYTES, field: 'hostIdentity.publicKey' })
    const derived = x25519PublicFromPrivate(privateKey)
    if (!constantTimeEqual(derived, publicKey)) throw new Error('host identity key pair mismatch')
    const identity = hostIdentityFromKeyPair({ privateKey, publicKey })
    if (typeof parsed.fingerprint === 'string' && parsed.fingerprint !== identity.hostFingerprint) {
      throw new Error('host identity fingerprint mismatch')
    }
    return { identity, created: false }
  }
  const keyPair: RawKeyPair = generateX25519KeyPair()
  const identity = hostIdentityFromKeyPair(keyPair)
  const fileValue: HostIdentityFile = {
    v: 1,
    privateKey: b64urlEncode(keyPair.privateKey),
    publicKey: b64urlEncode(keyPair.publicKey),
    fingerprint: identity.hostFingerprint,
    createdAt: now(),
  }
  writeProtectedJsonSync(file, fileValue)
  return { identity, created: true }
}

// ---------------------------------------------------------------------------
// Admin token file (loopback + current-user possession)
// ---------------------------------------------------------------------------

export type AdminTokenFile = {
  v: 1
  token: string
  pid: number
  profileId: string
  startedAt: string
}

export function writeAdminTokenFile(file: string, value: AdminTokenFile): void {
  writeProtectedJsonSync(file, value)
}

export function removeAdminTokenFileIfOwned(file: string, token: string): boolean {
  try {
    const parsed: unknown = JSON.parse(readFileSync(file, 'utf8'))
    if (isRecord(parsed) && parsed.token === token) {
      rmSync(file, { force: true })
      return true
    }
  } catch {
    // Missing or unreadable: nothing to remove.
  }
  return false
}

/** Generate the loopback management token (32 random bytes, base64url). */
export function generateAdminToken(): string {
  return b64urlEncode(randomBytes(32))
}

/** Generate a fresh 128-bit base64url id (for tests and pairing helpers). */
export function freshId(): string {
  return randomId()
}
