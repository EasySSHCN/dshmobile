import { readFileSync } from 'node:fs'

export interface BridgeCredentials {
  readonly relayUrl: string
  readonly bridgeId: string
  readonly bridgeToken: string
}

export type BridgeCredentialsErrorCode =
  | 'secrets_file_missing'
  | 'secrets_file_unreadable'
  | 'secrets_file_invalid_json'
  | 'secrets_incomplete'
  | 'env_incomplete'
  | 'invalid_relay_url'
  | 'invalid_bridge_id'
  | 'invalid_bridge_token'

export type BridgeCredentialsResult =
  | { readonly ok: true; readonly credentials: BridgeCredentials; readonly source: 'env' | 'file' }
  | { readonly ok: false; readonly code: BridgeCredentialsErrorCode; readonly field?: string }

export const BRIDGE_RELAY_ENV = 'DSH_MOBILE_RELAY_URL'
export const BRIDGE_ID_ENV = 'DSH_MOBILE_BRIDGE_ID'
export const BRIDGE_TOKEN_ENV = 'DSH_MOBILE_BRIDGE_TOKEN'
export const BRIDGE_MANAGED_ENV = 'DSH_MOBILE_BRIDGE_MANAGED'

const MIN_TOKEN_LENGTH = 16
const MAX_TOKEN_LENGTH = 4096
const MAX_SECRETS_BYTES = 256 * 1024

function errorName(error: unknown): string {
  return error instanceof Error ? error.name : 'UnknownError'
}

function readSecretsFile(file: string): { ok: true; value: unknown } | { ok: false; code: BridgeCredentialsErrorCode } {
  let raw: string
  try {
    raw = readFileSync(file, 'utf8')
  } catch (error) {
    const code = (error as NodeJS.ErrnoException | undefined)?.code
    if (code === 'ENOENT') return { ok: false, code: 'secrets_file_missing' }
    return { ok: false, code: 'secrets_file_unreadable' }
  }
  if (raw.length > MAX_SECRETS_BYTES) return { ok: false, code: 'secrets_file_unreadable' }
  try {
    return { ok: true, value: JSON.parse(raw.replace(/^\uFEFF/, '')) as unknown }
  } catch (error) {
    // Never surface the parser message: it can echo fragments of the file.
    void errorName(error)
    return { ok: false, code: 'secrets_file_invalid_json' }
  }
}

/**
 * Validate the three credential values. Error results carry only a code and
 * field name; values (especially the token) never appear in any message.
 */
export function validateCredentialValues(
  raw: unknown,
  options: { readonly allowInsecureLocalRelay?: boolean } = {},
): BridgeCredentialsResult {
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) {
    return { ok: false, code: 'secrets_incomplete' }
  }
  const record = raw as Record<string, unknown>
  const relayUrlRaw = typeof record.relayUrl === 'string' ? record.relayUrl.trim() : ''
  const bridgeIdRaw = typeof record.bridgeId === 'string' ? record.bridgeId.trim() : ''
  const bridgeTokenRaw = typeof record.bridgeToken === 'string' ? record.bridgeToken : ''
  if (relayUrlRaw === '') return { ok: false, code: 'secrets_incomplete', field: 'relayUrl' }
  if (bridgeIdRaw === '') return { ok: false, code: 'secrets_incomplete', field: 'bridgeId' }
  if (bridgeTokenRaw.trim() === '') return { ok: false, code: 'secrets_incomplete', field: 'bridgeToken' }

  let url: URL
  try {
    url = new URL(relayUrlRaw)
  } catch {
    return { ok: false, code: 'invalid_relay_url' }
  }
  if (url.username !== '' || url.password !== '' || url.search !== '' || url.hash !== '') {
    return { ok: false, code: 'invalid_relay_url' }
  }
  const host = url.hostname.toLowerCase()
  const isLoopbackHost = host === '127.0.0.1' || host === 'localhost' || host === '::1' || host === '[::1]'
  const protocolOk = url.protocol === 'wss:'
    || (url.protocol === 'ws:' && options.allowInsecureLocalRelay === true && isLoopbackHost)
  if (!protocolOk) return { ok: false, code: 'invalid_relay_url' }

  if (bridgeIdRaw.length > 256) return { ok: false, code: 'invalid_bridge_id' }
  if (bridgeTokenRaw.length < MIN_TOKEN_LENGTH || bridgeTokenRaw.length > MAX_TOKEN_LENGTH) {
    return { ok: false, code: 'invalid_bridge_token' }
  }
  return {
    ok: true,
    source: 'file',
    credentials: {
      relayUrl: url.toString(),
      bridgeId: bridgeIdRaw,
      bridgeToken: bridgeTokenRaw,
    },
  }
}

/**
 * Resolve credentials: complete host env triple first, then the secrets file.
 * Incomplete env falls through to the file; missing pieces stay `unconfigured`
 * without logging any values.
 */
export function resolveBridgeCredentials(options: {
  readonly secretsFile: string
  readonly env: NodeJS.ProcessEnv
  readonly allowInsecureLocalRelay?: boolean
}): BridgeCredentialsResult {
  const envRelay = options.env[BRIDGE_RELAY_ENV]
  const envId = options.env[BRIDGE_ID_ENV]
  const envToken = options.env[BRIDGE_TOKEN_ENV]
  const envPresent = [envRelay, envId, envToken].filter(v => typeof v === 'string' && v.trim() !== '').length
  if (envPresent === 3) {
    const validated = validateCredentialValues(
      { relayUrl: envRelay, bridgeId: envId, bridgeToken: envToken },
      { allowInsecureLocalRelay: options.allowInsecureLocalRelay },
    )
    return validated.ok ? { ...validated, source: 'env' } : validated
  }
  const file = readSecretsFile(options.secretsFile)
  if (!file.ok) return file
  return validateCredentialValues(file.value, { allowInsecureLocalRelay: options.allowInsecureLocalRelay })
}

/**
 * Build the child environment. Credentials exist only in this object (passed
 * to spawn); the base env is not mutated and every other DSH_MOBILE_* variable
 * is scrubbed so stale shell values cannot override the generated config.
 */
export function buildChildEnv(baseEnv: NodeJS.ProcessEnv, credentials: BridgeCredentials): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {}
  for (const [key, value] of Object.entries(baseEnv)) {
    if (value === undefined) continue
    if (key.toUpperCase().startsWith('DSH_MOBILE_')) continue
    env[key] = value
  }
  env[BRIDGE_RELAY_ENV] = credentials.relayUrl
  env[BRIDGE_ID_ENV] = credentials.bridgeId
  env[BRIDGE_TOKEN_ENV] = credentials.bridgeToken
  env[BRIDGE_MANAGED_ENV] = '1'
  return env
}
