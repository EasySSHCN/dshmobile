import { randomUUID } from 'node:crypto'
import { readFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { AuditLogger } from './audit.js'
import { createBridgeSupervisor } from './bridge/supervisor.js'
import { resolveConfig } from './config.js'
import { createDispatcher, type MobileDispatcher } from './dispatcher.js'
import { createSpeechServiceVoiceAdapter, type SpeechToTextService } from './voice/sensevoice.js'
import { E2EService } from './e2e/service.js'
import { GatewayEpochStore } from './e2e/epoch.js'
import {
  DeviceStore,
  generateAdminToken,
  loadOrCreateHostIdentity,
  removeAdminTokenFileIfOwned,
  writeAdminTokenFile,
} from './e2e/store.js'
import { removeInstanceFileIfOwned, writeInstanceFile } from './instance.js'
import { createRequestHandler, ROUTE_PREFIX } from './routes.js'
import { generateBridgeToken } from './security.js'
import { SourceMapStore } from './source-map.js'
import type {
  BridgeStatusSnapshot,
  GatewayConfig,
  GatewayContext,
  InstanceFile,
  MobileWorkspaceRegistryApi,
  WebRoute,
} from './types.js'

/** Cordis plugin name. */
export const name = '@dsh-shot/dshmobile-gateway'

/** Cordis services this plugin waits for before `apply` runs. */
export const inject = ['webServer', 'sessionController']

export interface GatewayRegistration {
  readonly instanceId: string
  readonly bridgeToken: string
  readonly instanceFile: string
  /** Loopback management token (current-user admin file); separate from bridgeToken. */
  readonly adminToken: string
  readonly adminTokenFile: string
  /** P1 inner dispatcher; NOT mounted on HTTP (E2E transport calls it). */
  readonly dispatcher: MobileDispatcher
  /** E2E transport / pairing / bridge command service (also mounted under /dsh-mobile/v1). */
  readonly e2e: E2EService
  /** Settles after the first instance-file write attempt (or disposal/deadline). */
  readonly whenInstanceReady: Promise<void>
  /** Attach the bridge supervisor snapshot source used by GET /manage/bridge. */
  readonly setBridgeStatusProvider: (provider: (() => BridgeStatusSnapshot) | undefined) => void
}

function errorName(error: unknown): string {
  return error instanceof Error ? error.name : 'UnknownError'
}

/**
 * Reads the authoritative archived-session ids from the optional
 * `workspaceRegistry` Cordis service. Any absence/error/unsupported shape is
 * reported as `undefined` so `session.list` degrades to archiveSupported:false
 * instead of guessing archive state.
 */
export function readArchivedSessionIds(ctx: GatewayContext): readonly string[] | undefined {
  if (typeof ctx.get !== 'function') return undefined
  try {
    const registry = ctx.get('workspaceRegistry') as { readonly archivedSessionIds?: unknown } | undefined
    const ids = registry?.archivedSessionIds
    if (!Array.isArray(ids)) return undefined
    return ids.filter((id): id is string => typeof id === 'string')
  } catch {
    return undefined
  }
}

/**
 * Reads the optional `workspaceRegistry` Cordis service when it exposes the
 * methods the 0.2.1 gateway needs. Missing/partial/erroring services return
 * `undefined`; callers degrade as documented instead of guessing.
 */
export function readWorkspaceRegistry(ctx: GatewayContext): MobileWorkspaceRegistryApi | undefined {
  if (typeof ctx.get !== 'function') return undefined
  try {
    const registry = ctx.get('workspaceRegistry') as Partial<MobileWorkspaceRegistryApi> | undefined
    if (registry === undefined || registry === null || typeof registry !== 'object') return undefined
    if (typeof registry.list !== 'function') return undefined
    if (typeof registry.create !== 'function') return undefined
    if (typeof registry.archiveSession !== 'function') return undefined
    if (typeof registry.unarchiveSession !== 'function') return undefined
    return registry as MobileWorkspaceRegistryApi
  } catch {
    return undefined
  }
}

/** Read this package's version by walking up from the compiled module. */
function readVersion(): string {
  let dir = path.dirname(fileURLToPath(import.meta.url))
  for (let depth = 0; depth < 4; depth += 1) {
    try {
      const raw = readFileSync(path.join(dir, 'package.json'), 'utf8')
      const parsed: unknown = JSON.parse(raw)
      if (
        typeof parsed === 'object'
        && parsed !== null
        && 'name' in parsed
        && (parsed as { readonly name?: unknown }).name === name
        && 'version' in parsed
        && typeof (parsed as { readonly version?: unknown }).version === 'string'
      ) {
        return (parsed as { readonly version: string }).version
      }
    } catch {
      // No package.json at this level; try the parent.
    }
    const parent = path.dirname(dir)
    if (parent === dir) break
    dir = parent
  }
  return '0.0.0'
}

/**
 * Register the gateway route and expose a per-startup bridge token through the
 * instance file. The token is generated here, kept in memory, and never logged.
 */
export function registerGateway(
  ctx: GatewayContext,
  config: GatewayConfig | undefined,
  version: string,
): GatewayRegistration {
  const resolved = resolveConfig(config)
  const instanceId = randomUUID()
  const bridgeToken = generateBridgeToken()
  const adminToken = generateAdminToken()
  const startedAt = new Date().toISOString()
  const logger = ctx.logger(name)
  // The voice-input bundle is optional. Look the service up lazily on every
  // request so plugin load order cannot strand a not-yet-active service, and
  // fall back to `voice_unavailable` when the bundle is disabled/absent.
  const voiceAdapter = resolved.voiceAdapter ?? (resolved.voice.enabled
    ? createSpeechServiceVoiceAdapter({
      getService: () => (typeof ctx.get === 'function'
        ? ctx.get('speechToText')
        : undefined) as SpeechToTextService | undefined,
      providerId: resolved.voice.providerId,
      language: resolved.voice.language,
    })
    : undefined)
  const audit = new AuditLogger({ file: resolved.auditFile, maxBytes: resolved.auditMaxBytes })
  // Mobile-source map (0.2.7): persisted requestId→deviceId map for prompts
  // accepted at the mobile transport; exposed read-only via GET /manage/source-map.
  const sourceMap = new SourceMapStore(resolved.sourceMapFile)
  sourceMap.load()
  const dispatcher = createDispatcher({
    sessionController: ctx.sessionController,
    resolvedConfig: resolved,
    audit,
    sourceMap,
    ...(voiceAdapter === undefined ? {} : { voice: voiceAdapter }),
    getArchivedSessionIds: () => readArchivedSessionIds(ctx),
    getWorkspaceRegistry: () => readWorkspaceRegistry(ctx),
  })
  // Persistent host identity + device records (current-user data dir, mode 0600 best effort).
  const hostIdentity = loadOrCreateHostIdentity(resolved.hostKeyFile)
  const devices = new DeviceStore(resolved.devicesFile)
  // Process epoch (0.2.7): increments once per start; retired kids map old
  // generation frames to gateway_restarted for the phone invalidation guard.
  const epochStore = new GatewayEpochStore(resolved.epochFile)
  const gatewayEpoch = epochStore.nextEpoch()
  const e2e = new E2EService({
    identity: hostIdentity.identity,
    devices,
    dispatcher,
    config: resolved,
    logger,
    audit,
    epochStore,
  })
  try {
    writeAdminTokenFile(resolved.adminTokenFile, {
      v: 1,
      token: adminToken,
      pid: process.pid,
      profileId: resolved.profileId,
      startedAt,
    })
  } catch (error) {
    logger.warn(`admin token file write failed (${errorName(error)})`)
  }
  let bridgeStatusProvider: (() => BridgeStatusSnapshot) | undefined
  const handler = createRequestHandler({
    version,
    instanceId,
    bridgeToken,
    adminToken,
    cwd: resolved.cwd,
    probeTimeoutMs: resolved.probeTimeoutMs,
    sessionController: ctx.sessionController,
    logger,
    e2e,
    sourceMap,
    gatewayEpoch,
    config: resolved,
    bridgeStatus: () => bridgeStatusProvider?.(),
    currentPort: () => ctx.webServer.port,
  })
  // auth 'anonymous': the 0.4.x Host skips its own token auth for this route;
  // the gateway handler keeps its own admin/bridge token checks (0.2.9).
  const route: WebRoute = { kind: 'prefix', path: ROUTE_PREFIX, handler, auth: 'anonymous' }

  // Register on the Host web server; the returned disposer removes the route.
  ctx.effect(() => ctx.webServer.register(route))

  let disposed = false
  let written = false
  let timer: NodeJS.Timeout | undefined
  let resolveReady: () => void = () => undefined
  const whenInstanceReady = new Promise<void>((resolve) => { resolveReady = resolve })
  const deadline = Date.now() + 60_000
  const baseFile: Omit<InstanceFile, 'port'> = {
    v: 1,
    instanceId,
    pid: process.pid,
    host: '127.0.0.1',
    bridgeToken,
    profileId: resolved.profileId,
    startedAt,
  }

  const tryWrite = async (): Promise<void> => {
    if (disposed || written) return
    const port = ctx.webServer.port
    if (typeof port !== 'number' || !Number.isInteger(port) || port <= 0) {
      if (Date.now() > deadline) {
        logger.warn('instance file not written: webServer port stayed unavailable')
        resolveReady()
        return
      }
      timer = setTimeout(() => {
        timer = undefined
        void tryWrite()
      }, 25)
      timer.unref()
      return
    }
    try {
      await writeInstanceFile(resolved.instanceFile, { ...baseFile, port })
      written = true
      logger.info(`instance file ready profile=${resolved.profileId} port=${String(port)}`)
    } catch (error) {
      logger.warn(`instance file write failed (${errorName(error)})`)
    } finally {
      resolveReady()
    }
    if (disposed) {
      await removeInstanceFileIfOwned(resolved.instanceFile, instanceId).catch(() => false)
    }
  }
  void tryWrite()

  ctx.effect(() => () => {
    disposed = true
    if (timer !== undefined) {
      clearTimeout(timer)
      timer = undefined
    }
    resolveReady()
    removeAdminTokenFileIfOwned(resolved.adminTokenFile, adminToken)
    if (written) {
      return removeInstanceFileIfOwned(resolved.instanceFile, instanceId).catch(() => false)
    }
    return undefined
  })

  logger.info(`registered prefix=${ROUTE_PREFIX} profile=${resolved.profileId}`)
  return {
    instanceId,
    bridgeToken,
    instanceFile: resolved.instanceFile,
    adminToken,
    adminTokenFile: resolved.adminTokenFile,
    dispatcher,
    e2e,
    whenInstanceReady,
    setBridgeStatusProvider(provider: (() => BridgeStatusSnapshot) | undefined): void {
      bridgeStatusProvider = provider
    },
  }
}

/** Cordis entry point. */
export function apply(ctx: GatewayContext, config?: GatewayConfig): void {
  const version = readVersion()
  const registration = registerGateway(ctx, config, version)
  const resolved = resolveConfig(config)
  const supervisor = createBridgeSupervisor({
    resolved,
    logger: ctx.logger(name),
    whenInstanceReady: registration.whenInstanceReady,
  })
  registration.setBridgeStatusProvider(() => supervisor.snapshot())
  // Registered after the gateway route effect, so disposal (reverse order)
  // stops the bridge supervisor before the gateway route is removed.
  ctx.effect(() => {
    void supervisor.start().catch((error: unknown) => {
      const detail = error instanceof Error ? error.name : 'UnknownError'
      ctx.logger(name).warn(`bridge supervisor start failed (${detail})`)
    })
    return () => supervisor.stop()
  }, 'dsh-mobile-bridge-supervisor')
}

export { resolveConfig, resolveBridgeDataDir } from './config.js'
export { createBridgeSupervisor } from './bridge/supervisor.js'
export type {
  BridgeSupervisor,
  BridgeSupervisorDeps,
  BridgeSupervisorOptions,
} from './bridge/supervisor.js'
export {
  buildChildEnv,
  resolveBridgeCredentials,
  validateCredentialValues,
} from './bridge/credentials.js'
export { ensureBridgeConfig, desiredBridgeConfig, findCredentialFields } from './bridge/config-file.js'
export {
  computeBackoffDelay,
  parseBridgeEventLine,
  probeTcp,
} from './bridge/health.js'
export {
  findBridgeProcesses,
  listProcesses,
  normalizeForCompare,
  parseArgv,
  parseConfigArg,
  parsePosixArgv,
  parseWindowsArgv,
} from './bridge/processes.js'
export type { BridgeProcessClassification, BridgeProcessMatch, ProcessInfo } from './bridge/processes.js'
export { acquireSpawnLock } from './bridge/lock.js'
export { resolveNodePath, resolveBridgeEntry } from './bridge/runtime.js'
export { emptyBridgeSnapshot } from './bridge/status.js'
export { createDispatcher } from './dispatcher.js'
export type { DispatcherDeps, MobileDispatcher } from './dispatcher.js'
export {
  SpeechServiceVoiceAdapter,
  createSpeechServiceVoiceAdapter,
  type SpeechToTextService,
  type SpeechProvider,
  type SpeechProviderInfo,
  type SpeechSnapshot,
  type SpeechSpec,
  type SpeechServiceVoiceAdapterOptions,
  type Transcript,
} from './voice/sensevoice.js'
export { writeInstanceFile } from './instance.js'
export {
  authorizeRequest,
  constantTimeTokenEqual,
  extractBearerToken,
  generateBridgeToken,
  isLoopbackAddress,
} from './security.js'
export { runSessionControllerProbe, PROBE_EVENTS_MAX_MESSAGES, PROBE_PROMPT_TEXT } from './probe.js'
export { createRequestHandler, ROUTE_PREFIX } from './routes.js'
export { GatewayError, mapRemoteErrorCode, toGatewayError } from './errors.js'
export { projectEvents, truncateUtf8, ASSISTANT_TEXT_MAX_BYTES } from './project.js'
export { AuditLogger, hashAuditId } from './audit.js'
export {
  PHONE_WORKSPACE_TITLE,
  PHONE_WORKSPACE_SEGMENTS,
  phoneWorkspacePath,
  canonicalizeWorkspacePath,
  isPhoneWorkspace,
  ensurePhoneWorkspace,
} from './workspace.js'
export { DeviceRateLimiter } from './rate-limit.js'
export { IdempotencyStore } from './idempotency.js'
export { checkImage, detectImageMediaType, decodeBase64Strict } from './image.js'
export {
  E2EError,
  isE2EError,
  toWireError,
  makeWireError,
  deriveConnectionKeys,
  derivePairingKeySchedule,
  hashRelayToken,
  generateRelayToken,
  hostIdentityFromKeyPair,
  createHostIdentity,
  type HostIdentity,
  type DeviceRecord,
  type DeviceRegistryLike,
} from './e2e/index.js'
export {
  E2EService,
  BridgeCommandQueue,
  type TransportResult,
  type TransportError,
  type BridgeCommandView,
} from './e2e/service.js'
export { DeviceStore, loadOrCreateHostIdentity } from './e2e/store.js'
export { SessionChannel, ReplayGuard, NonceSequence, ProcessedMessageGuard } from './e2e/replay.js'
export {
  validateInnerMessage,
  validateResult,
  validateRequestParams,
  validateControlFrame,
  validateWireError,
  serializeEnvelope,
  parseEnvelopeObject,
  buildAadString,
  seal,
  open,
} from './e2e/envelope.js'
export type * from './types.js'
