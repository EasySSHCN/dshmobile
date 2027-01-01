import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import type { GatewayBridgeConfig, GatewayConfig, VoiceAdapter } from './types.js'

export interface ResolvedRateLimitConfig {
  readonly requestsPerMinute: number
  readonly burst: number
}

export interface ResolvedVoiceConfig {
  readonly enabled: boolean
  readonly providerId: string
  readonly language: string
  readonly timeoutMs: number
}

export interface ResolvedBridgeConfig {
  readonly enabled: 'auto' | boolean
  readonly entry: string
  readonly configFile: string
  /** True when configFile came from config/env rather than the derived default. */
  readonly configFileExplicit: boolean
  readonly secretsFile: string
  readonly node: string | undefined
  readonly logDir: string
  readonly lanEnable: boolean
  readonly lanPort: number
  readonly stunHost: string | undefined
  readonly stunPort: number | undefined
  readonly portMappingEnable: boolean | undefined
  readonly autoStart: boolean
  readonly conflictPolicy: 'block' | 'warn'
  readonly adoptExternal: boolean
  readonly healthIntervalMs: number
  readonly startTimeoutMs: number
  readonly backoffBaseMs: number
  readonly backoffMaxMs: number
  readonly backoffJitter: number
  readonly stableResetMs: number
  readonly stopGraceMs: number
  readonly allowInsecureLocalRelay: boolean
}

export interface ResolvedGatewayConfig {
  // P0 fields.
  readonly profileId: string
  readonly cwd: string
  readonly instanceFile: string
  readonly probeTimeoutMs: number
  // P1 fields (plan §7).
  readonly relayUrl: string | null
  readonly maxTextBytes: number
  readonly maxImages: number
  readonly maxImageBytes: number
  readonly maxTotalImageBytes: number
  readonly pairingTtlSec: number
  readonly dedupeTtlSec: number
  readonly createDedupeTtlSec: number
  readonly rateLimit: ResolvedRateLimitConfig
  readonly voice: ResolvedVoiceConfig
  readonly voiceAdapter: VoiceAdapter | undefined
  readonly logLevel: 'debug' | 'info' | 'warn' | 'error'
  readonly supportedDshRange: string
  readonly auditFile: string
  readonly auditMaxBytes: number
  readonly listPageSize: number
  readonly awaitTimeoutMs: number
  readonly awaitMaxMessages: number
  readonly maxAudioBytes: number
  readonly attachmentScanMaxPages: number
  readonly devicesFile: string
  readonly sourceMapFile: string
  readonly epochFile: string
  readonly hostKeyFile: string
  readonly adminTokenFile: string
  readonly pairingMaxAttempts: number
  readonly pairingPinEnabled: boolean
  readonly pairingPinTtlSec: number
  readonly pairingPinEmbedCode: boolean
  readonly pairingPinCooldownMs: number
  readonly bridgeCommandTtlMs: number
  readonly maxTransportFrames: number
  readonly maxTransportBodyBytes: number
  readonly bridge: ResolvedBridgeConfig
}

export const DEFAULT_MAX_TEXT_BYTES = 32768
export const DEFAULT_MAX_IMAGES = 4
export const DEFAULT_MAX_IMAGE_BYTES = 4 * 1024 * 1024
export const DEFAULT_MAX_TOTAL_IMAGE_BYTES = 8 * 1024 * 1024
export const DEFAULT_PAIRING_TTL_SEC = 300
export const DEFAULT_DEDUPE_TTL_SEC = 86400
export const DEFAULT_CREATE_DEDUPE_TTL_SEC = 300
export const DEFAULT_REQUESTS_PER_MINUTE = 60
export const DEFAULT_BURST = 10
export const DEFAULT_AUDIT_MAX_BYTES = 1024 * 1024
export const DEFAULT_LIST_PAGE_SIZE = 20
export const DEFAULT_AWAIT_TIMEOUT_MS = 20000
export const DEFAULT_AWAIT_MAX_MESSAGES = 20
export const DEFAULT_MAX_AUDIO_BYTES = 2000000
export const DEFAULT_ATTACHMENT_SCAN_MAX_PAGES = 40
export const DEFAULT_PAIRING_MAX_ATTEMPTS = 5
export const DEFAULT_PAIRING_PIN_TTL_SEC = 300
export const DEFAULT_PAIRING_PIN_COOLDOWN_MS = 5000
export const DEFAULT_BRIDGE_COMMAND_TTL_MS = 10 * 60 * 1000
export const DEFAULT_MAX_TRANSPORT_FRAMES = 64
export const DEFAULT_MAX_TRANSPORT_BODY_BYTES = 17 * 1024 * 1024
export const DEFAULT_SUPPORTED_DSH_RANGE = '>=0.2.2-rc.5 <0.3.0'
export const DEFAULT_VOICE_ENABLED = true
export const DEFAULT_VOICE_PROVIDER_ID = 'sensevoice-local'
export const DEFAULT_VOICE_LANGUAGE = 'auto'
export const DEFAULT_VOICE_TIMEOUT_MS = 120_000
export const VOICE_PROVIDER_ID_RE = /^[A-Za-z0-9_.:-]{1,128}$/
export const VOICE_LANGUAGE_RE = /^[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8}){0,4}$/

export function resolveDataDir(): string {
  const localAppData = process.env.LOCALAPPDATA
  if (typeof localAppData === 'string' && localAppData.trim() !== '') {
    return path.join(localAppData, 'dsh-mobile-gateway')
  }
  if (process.platform === 'win32') {
    return path.join(os.homedir(), 'AppData', 'Local', 'dsh-mobile-gateway')
  }
  const xdg = process.env.XDG_DATA_HOME
  const base = typeof xdg === 'string' && xdg.trim() !== '' ? xdg : path.join(os.homedir(), '.local', 'share')
  return path.join(base, 'dsh-mobile-gateway')
}

function safeFilePart(value: string): string {
  const cleaned = value.replace(/[^A-Za-z0-9._-]/g, '_')
  return cleaned === '' || cleaned === '.' || cleaned === '..' ? 'default' : cleaned
}

/** Bridge-owned data dir (secrets/logs/lan certs): %LOCALAPPDATA%/dsh-mobile-bridge (or XDG). */
export function resolveBridgeDataDir(): string {
  const localAppData = process.env.LOCALAPPDATA
  let base: string
  if (typeof localAppData === 'string' && localAppData.trim() !== '') {
    base = localAppData
  } else if (process.platform === 'win32') {
    base = path.join(os.homedir(), 'AppData', 'Local')
  } else {
    const xdg = process.env.XDG_DATA_HOME
    base = typeof xdg === 'string' && xdg.trim() !== '' ? xdg : path.join(os.homedir(), '.local', 'share')
  }
  return path.join(base, 'dsh-mobile-bridge')
}

/** Plugin package root (this file lives in `<pluginRoot>/dist` or test-dist/src). */
function pluginRootDir(): string {
  return path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() !== '' ? value.trim() : undefined
}

function parseBridgeEnabled(value: unknown): 'auto' | boolean | undefined {
  if (value === true || value === false) return value
  if (typeof value !== 'string') return undefined
  const normalized = value.trim().toLowerCase()
  if (normalized === '') return undefined
  if (normalized === 'auto') return 'auto'
  if (normalized === 'true' || normalized === '1' || normalized === 'on' || normalized === 'yes') return true
  if (normalized === 'false' || normalized === '0' || normalized === 'off' || normalized === 'no') return false
  return undefined
}

function nonNegativeInt(value: unknown, fallback: number, max = Number.MAX_SAFE_INTEGER): number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
    ? Math.min(max, Math.floor(value))
    : fallback
}

function fraction01(value: unknown, fallback: number): number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 && value <= 1
    ? value
    : fallback
}

export const DEFAULT_BRIDGE_LAN_PORT = 62308

function resolveBridgeSection(
  raw: GatewayBridgeConfig | undefined,
  profileId: string,
  env: NodeJS.ProcessEnv,
): ResolvedBridgeConfig {
  const enabled = parseBridgeEnabled(env.DSH_MOBILE_BRIDGE_ENABLED)
    ?? parseBridgeEnabled(raw?.enabled)
    ?? 'auto'
  const rawEntry = nonEmptyString(env.DSH_MOBILE_BRIDGE_ENTRY) ?? nonEmptyString(raw?.entry)
  const entry = rawEntry === undefined
    ? path.join(pluginRootDir(), 'bridge', 'server.js')
    : path.resolve(rawEntry)
  const rawConfig = nonEmptyString(env.DSH_MOBILE_BRIDGE_CONFIG) ?? nonEmptyString(raw?.configFile)
  const configFileExplicit = rawConfig !== undefined
  const configFile = rawConfig === undefined
    ? path.join(resolveDataDir(), 'bridge', `${safeFilePart(profileId)}.json`)
    : path.resolve(rawConfig)
  const rawSecrets = nonEmptyString(env.DSH_MOBILE_BRIDGE_SECRETS_FILE) ?? nonEmptyString(raw?.secretsFile)
  const secretsFile = rawSecrets === undefined
    ? path.join(resolveBridgeDataDir(), 'secrets.json')
    : path.resolve(rawSecrets)
  const rawNode = nonEmptyString(env.DSH_MOBILE_BRIDGE_NODE) ?? nonEmptyString(raw?.node)
  const rawLogDir = nonEmptyString(env.DSH_MOBILE_BRIDGE_LOG_DIR) ?? nonEmptyString(raw?.logDir)
  const logDir = rawLogDir === undefined
    ? path.join(resolveBridgeDataDir(), 'logs')
    : path.resolve(rawLogDir)
  const lanEnable = raw?.lanEnable !== false
  const lanPort = raw?.lanPort === undefined
    ? DEFAULT_BRIDGE_LAN_PORT
    : nonNegativeInt(raw.lanPort, DEFAULT_BRIDGE_LAN_PORT, 65535)
  const stunHost = nonEmptyString(raw?.stunHost)
  const stunPort = raw?.stunPort === undefined
    ? undefined
    : positiveInt(raw.stunPort, 3478, 65535)
  const portMappingEnable = typeof raw?.portMappingEnable === 'boolean' ? raw.portMappingEnable : undefined
  const base = raw?.backoffBaseMs === undefined ? 1000 : positiveInt(raw.backoffBaseMs, 1000, 60 * 60 * 1000)
  const max = raw?.backoffMaxMs === undefined ? 60000 : positiveInt(raw.backoffMaxMs, 60000, 60 * 60 * 1000)
  return {
    enabled,
    entry,
    configFile,
    configFileExplicit,
    secretsFile,
    node: rawNode === undefined ? undefined : path.resolve(rawNode),
    logDir,
    lanEnable,
    lanPort,
    stunHost,
    stunPort,
    portMappingEnable,
    autoStart: raw?.autoStart !== false,
    conflictPolicy: raw?.conflictPolicy === 'warn' ? 'warn' : 'block',
    adoptExternal: raw?.adoptExternal !== false,
    healthIntervalMs: positiveInt(raw?.healthIntervalMs, 10000, 10 * 60 * 1000),
    startTimeoutMs: positiveInt(raw?.startTimeoutMs, 15000, 10 * 60 * 1000),
    backoffBaseMs: base,
    backoffMaxMs: Math.max(base, max),
    backoffJitter: fraction01(raw?.backoffJitter, 0.2),
    stableResetMs: positiveInt(raw?.stableResetMs, 60000, 24 * 60 * 60 * 1000),
    stopGraceMs: positiveInt(raw?.stopGraceMs, 5000, 60 * 1000),
    allowInsecureLocalRelay: raw?.allowInsecureLocalRelay === true,
  }
}

/** Positive integer with a fallback default; invalid values are ignored. */
function positiveInt(value: unknown, fallback: number, max = Number.MAX_SAFE_INTEGER): number {
  return typeof value === 'number' && Number.isFinite(value) && value > 0
    ? Math.min(max, Math.floor(value))
    : fallback
}

export function resolveConfig(config: GatewayConfig | undefined): ResolvedGatewayConfig {
  const rawProfile = config?.profileId
  const profileId = typeof rawProfile === 'string' && rawProfile.trim() !== '' ? rawProfile.trim() : 'default'
  const rawCwd = config?.cwd
  const cwd = typeof rawCwd === 'string' && rawCwd.trim() !== '' ? path.resolve(rawCwd) : process.cwd()
  const rawFile = config?.instanceFile
  const instanceFile = typeof rawFile === 'string' && rawFile.trim() !== ''
    ? path.resolve(rawFile)
    : path.join(resolveDataDir(), 'instances', `${safeFilePart(profileId)}.json`)
  const probeTimeoutMs = positiveInt(config?.probeTimeoutMs, 30000)
  const relayUrl = typeof config?.relayUrl === 'string' && config.relayUrl.trim() !== '' ? config.relayUrl.trim() : null
  const maxTextBytes = positiveInt(config?.maxTextBytes, DEFAULT_MAX_TEXT_BYTES, 16 * 1024 * 1024)
  const maxImages = positiveInt(config?.maxImages, DEFAULT_MAX_IMAGES, 64)
  const maxImageBytes = positiveInt(config?.maxImageBytes, DEFAULT_MAX_IMAGE_BYTES, 256 * 1024 * 1024)
  const maxTotalImageBytes = positiveInt(
    config?.maxTotalImageBytes,
    Math.max(DEFAULT_MAX_TOTAL_IMAGE_BYTES, maxImageBytes),
    512 * 1024 * 1024,
  )
  const pairingTtlSec = positiveInt(config?.pairingTtlSec, DEFAULT_PAIRING_TTL_SEC, 86400)
  const dedupeTtlSec = positiveInt(config?.dedupeTtlSec, DEFAULT_DEDUPE_TTL_SEC, 30 * 86400)
  const createDedupeTtlSec = DEFAULT_CREATE_DEDUPE_TTL_SEC
  const rateLimit: ResolvedRateLimitConfig = {
    requestsPerMinute: positiveInt(config?.rateLimit?.requestsPerMinute, DEFAULT_REQUESTS_PER_MINUTE, 100000),
    burst: positiveInt(config?.rateLimit?.burst, DEFAULT_BURST, 100000),
  }
  const rawLevel = config?.logLevel
  const logLevel = rawLevel === 'debug' || rawLevel === 'warn' || rawLevel === 'error' ? rawLevel : 'info'
  const supportedDshRange = typeof config?.supportedDshRange === 'string' && config.supportedDshRange.trim() !== ''
    ? config.supportedDshRange.trim()
    : DEFAULT_SUPPORTED_DSH_RANGE
  const rawAudit = config?.auditFile
  const auditFile = typeof rawAudit === 'string' && rawAudit.trim() !== ''
    ? path.resolve(rawAudit)
    : path.join(resolveDataDir(), 'audit', `${safeFilePart(profileId)}.jsonl`)
  const auditMaxBytes = positiveInt(config?.auditMaxBytes, DEFAULT_AUDIT_MAX_BYTES, 1024 * 1024 * 1024)
  const listPageSize = positiveInt(config?.listPageSize, DEFAULT_LIST_PAGE_SIZE, 100)
  const awaitTimeoutMs = positiveInt(config?.awaitTimeoutMs, DEFAULT_AWAIT_TIMEOUT_MS, 10 * 60 * 1000)
  const awaitMaxMessages = positiveInt(config?.awaitMaxMessages, DEFAULT_AWAIT_MAX_MESSAGES, 50)
  const maxAudioBytes = positiveInt(config?.maxAudioBytes, DEFAULT_MAX_AUDIO_BYTES, 16 * 1024 * 1024)
  const attachmentScanMaxPages = positiveInt(config?.attachmentScanMaxPages, DEFAULT_ATTACHMENT_SCAN_MAX_PAGES, 500)
  const dataDir = resolveDataDir()
  const rawDevices = config?.devicesFile
  const devicesFile = typeof rawDevices === 'string' && rawDevices.trim() !== ''
    ? path.resolve(rawDevices)
    : path.join(dataDir, 'devices', `${safeFilePart(profileId)}.json`)
  const rawSourceMap = config?.sourceMapFile
  const sourceMapFile = typeof rawSourceMap === 'string' && rawSourceMap.trim() !== ''
    ? path.resolve(rawSourceMap)
    : path.join(dataDir, 'source-map', `${safeFilePart(profileId)}.json`)
  const rawEpoch = config?.epochFile
  const epochFile = typeof rawEpoch === 'string' && rawEpoch.trim() !== ''
    ? path.resolve(rawEpoch)
    : path.join(dataDir, 'epochs', `${safeFilePart(profileId)}.json`)
  const rawHostKey = config?.hostKeyFile
  const hostKeyFile = typeof rawHostKey === 'string' && rawHostKey.trim() !== ''
    ? path.resolve(rawHostKey)
    : path.join(dataDir, 'identities', `${safeFilePart(profileId)}.json`)
  const rawAdmin = config?.adminTokenFile
  const adminTokenFile = typeof rawAdmin === 'string' && rawAdmin.trim() !== ''
    ? path.resolve(rawAdmin)
    : path.join(dataDir, 'admin', `${safeFilePart(profileId)}.json`)
  const pairingMaxAttempts = positiveInt(config?.pairingMaxAttempts, DEFAULT_PAIRING_MAX_ATTEMPTS, 100)
  const pairingPinEnabled = config?.pairingPinEnabled !== false
  const pairingPinTtlSec = positiveInt(config?.pairingPinTtlSec, DEFAULT_PAIRING_PIN_TTL_SEC, 86400)
  const pairingPinEmbedCode = config?.pairingPinEmbedCode !== false
  const rawCooldown = config?.pairingPinCooldownMs
  const pairingPinCooldownMs = typeof rawCooldown === 'number' && Number.isFinite(rawCooldown) && rawCooldown >= 0
    ? Math.min(60_000, Math.floor(rawCooldown))
    : DEFAULT_PAIRING_PIN_COOLDOWN_MS
  const bridgeCommandTtlMs = positiveInt(config?.bridgeCommandTtlMs, DEFAULT_BRIDGE_COMMAND_TTL_MS, 24 * 60 * 60 * 1000)
  const maxTransportFrames = positiveInt(config?.maxTransportFrames, DEFAULT_MAX_TRANSPORT_FRAMES, 1024)
  const maxTransportBodyBytes = positiveInt(
    config?.maxTransportBodyBytes,
    DEFAULT_MAX_TRANSPORT_BODY_BYTES,
    64 * 1024 * 1024,
  )
  const bridge = resolveBridgeSection(config?.bridge, profileId, process.env)
  const rawVoice = config?.voiceAdapter
  const voiceAdapter: VoiceAdapter | undefined = rawVoice !== undefined
    && typeof rawVoice === 'object'
    && rawVoice !== null
    && typeof rawVoice.transcribe === 'function'
    ? rawVoice
    : undefined
  const rawVoiceConfig = config?.voice
  const voice: ResolvedVoiceConfig = {
    enabled: rawVoiceConfig?.enabled !== false,
    providerId: typeof rawVoiceConfig?.providerId === 'string'
      && VOICE_PROVIDER_ID_RE.test(rawVoiceConfig.providerId.trim())
      ? rawVoiceConfig.providerId.trim()
      : DEFAULT_VOICE_PROVIDER_ID,
    language: typeof rawVoiceConfig?.language === 'string'
      && VOICE_LANGUAGE_RE.test(rawVoiceConfig.language.trim())
      ? rawVoiceConfig.language.trim()
      : DEFAULT_VOICE_LANGUAGE,
    timeoutMs: positiveInt(rawVoiceConfig?.timeoutMs, DEFAULT_VOICE_TIMEOUT_MS, 300_000),
  }
  return {
    profileId,
    cwd,
    instanceFile,
    probeTimeoutMs,
    relayUrl,
    maxTextBytes,
    maxImages,
    maxImageBytes,
    maxTotalImageBytes,
    pairingTtlSec,
    dedupeTtlSec,
    createDedupeTtlSec,
    rateLimit,
    voice,
    voiceAdapter,
    logLevel,
    supportedDshRange,
    auditFile,
    auditMaxBytes,
    listPageSize,
    awaitTimeoutMs,
    awaitMaxMessages,
    maxAudioBytes,
    attachmentScanMaxPages,
    devicesFile,
    sourceMapFile,
    epochFile,
    hostKeyFile,
    adminTokenFile,
    pairingMaxAttempts,
    pairingPinEnabled,
    pairingPinTtlSec,
    pairingPinEmbedCode,
    pairingPinCooldownMs,
    bridgeCommandTtlMs,
    maxTransportFrames,
    maxTransportBodyBytes,
    bridge,
  }
}
