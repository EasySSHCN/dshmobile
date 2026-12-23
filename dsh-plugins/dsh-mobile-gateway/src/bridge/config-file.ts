import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { randomBytes } from 'node:crypto'
import type { ResolvedBridgeConfig } from '../config.js'

export type EnsureBridgeConfigErrorCode =
  | 'config_missing'
  | 'config_unreadable'
  | 'config_invalid'
  | 'credential_field_in_config'
  | 'config_mismatch'

export type EnsureBridgeConfigResult =
  | { readonly ok: true; readonly path: string; readonly generated: boolean }
  | { readonly ok: false; readonly code: EnsureBridgeConfigErrorCode; readonly detail?: string }

const CREDENTIAL_FIELDS = ['relayUrl', 'bridgeId', 'bridgeToken'] as const
const MAX_CONFIG_BYTES = 512 * 1024

function normPath(value: string, platform: NodeJS.Platform): string {
  const resolved = path.resolve(value)
  return platform === 'win32' ? resolved.toLowerCase() : resolved
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

export function findCredentialFields(value: unknown): string[] {
  if (!isRecord(value)) return []
  return CREDENTIAL_FIELDS.filter(field => Object.prototype.hasOwnProperty.call(value, field))
}

function readConfig(file: string): { ok: true; value: Record<string, unknown> } | { ok: false; code: EnsureBridgeConfigErrorCode } {
  let raw: string
  try {
    raw = readFileSync(file, 'utf8')
  } catch (error) {
    const code = (error as NodeJS.ErrnoException | undefined)?.code
    return { ok: false, code: code === 'ENOENT' ? 'config_missing' : 'config_unreadable' }
  }
  if (raw.length > MAX_CONFIG_BYTES) return { ok: false, code: 'config_unreadable' }
  try {
    const parsed: unknown = JSON.parse(raw.replace(/^\uFEFF/, ''))
    if (!isRecord(parsed)) return { ok: false, code: 'config_invalid' }
    return { ok: true, value: parsed }
  } catch {
    return { ok: false, code: 'config_invalid' }
  }
}

/** Desired generated bridge config: never carries credentials. */
export function desiredBridgeConfig(
  bridge: ResolvedBridgeConfig,
  profileId: string,
  instanceFile: string,
): Record<string, unknown> {
  const desired: Record<string, unknown> = {
    profileId,
    instanceFile: path.resolve(instanceFile),
    lanEnable: bridge.lanEnable,
    lanPort: bridge.lanPort,
  }
  if (bridge.stunHost !== undefined) desired.stunHost = bridge.stunHost
  if (bridge.stunPort !== undefined) desired.stunPort = bridge.stunPort
  if (bridge.portMappingEnable !== undefined) desired.portMappingEnable = bridge.portMappingEnable
  return desired
}

/**
 * Validate or generate the bridge JSON config. Explicit files are validated
 * (no credential fields, profileId/instanceFile match the gateway) and never
 * overwritten. The plugin-owned default file is generated atomically when
 * absent or stale.
 */
export function ensureBridgeConfig(options: {
  readonly bridge: ResolvedBridgeConfig
  readonly profileId: string
  readonly instanceFile: string
  readonly platform?: NodeJS.Platform
}): EnsureBridgeConfigResult {
  const platform = options.platform ?? process.platform
  const expectedInstance = normPath(options.instanceFile, platform)
  const desired = desiredBridgeConfig(options.bridge, options.profileId, options.instanceFile)

  if (options.bridge.configFileExplicit) {
    const existing = readConfig(options.bridge.configFile)
    if (!existing.ok) return { ok: false, code: existing.code }
    const credentialFields = findCredentialFields(existing.value)
    if (credentialFields.length > 0) {
      return { ok: false, code: 'credential_field_in_config', detail: credentialFields.join(',') }
    }
    const profile = existing.value.profileId
    const instance = existing.value.instanceFile
    if (typeof profile !== 'string' || profile !== options.profileId) {
      return { ok: false, code: 'config_mismatch', detail: 'profileId' }
    }
    if (typeof instance !== 'string' || !path.isAbsolute(instance)
      || normPath(instance, platform) !== expectedInstance) {
      return { ok: false, code: 'config_mismatch', detail: 'instanceFile' }
    }
    return { ok: true, path: options.bridge.configFile, generated: false }
  }

  const existing = readConfig(options.bridge.configFile)
  if (existing.ok) {
    const credentialFields = findCredentialFields(existing.value)
    if (credentialFields.length > 0) {
      return { ok: false, code: 'credential_field_in_config', detail: credentialFields.join(',') }
    }
    if (JSON.stringify(existing.value) === JSON.stringify(desired)) {
      return { ok: true, path: options.bridge.configFile, generated: false }
    }
  } else if (existing.code !== 'config_missing') {
    return { ok: false, code: existing.code }
  }

  try {
    mkdirSync(path.dirname(options.bridge.configFile), { recursive: true })
    const tmp = `${options.bridge.configFile}.tmp-${process.pid}-${randomBytes(6).toString('hex')}`
    writeFileSync(tmp, `${JSON.stringify(desired, null, 2)}\n`, { encoding: 'utf8', mode: 0o600 })
    renameSync(tmp, options.bridge.configFile)
  } catch {
    return { ok: false, code: 'config_unreadable' }
  }
  return { ok: true, path: options.bridge.configFile, generated: true }
}

