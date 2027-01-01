/**
 * Contract types used by the P0 gateway.
 *
 * The installed DSH app ships JavaScript only (no `.d.ts`), so the DSH shapes
 * below are field-for-field mirrors of the shipped TypeScript sources:
 *
 *  - `@deepseek-ai/dsh-api-session-controller/src/types.ts` (0.2.2-rc.5)
 *  - `@deepseek-ai/dsh-api-session-controller/src/index.ts` (method signatures)
 *  - `@deepseek-ai/dsh-host-webserver/src/index.ts` (WebRoute / WebServer)
 *  - `@deepseek-ai/dsh-brand/src/index.ts` (Branded)
 *  - `@deepseek-ai/dsh-attachment/src/types.ts` (ImageMediaType)
 *  - `@deepseek-ai/dsh-util-values/src/index.ts` (JsonValue)
 *  - `@deepseek-ai/cordis/src/logger.ts` (LoggerService callable shape)
 *
 * Only the parts this plugin actually calls are declared. Do not add fields
 * that the shipped contracts do not have.
 */

import type { IncomingHttpHeaders, IncomingMessage, ServerResponse } from 'node:http'

// --- dsh-brand/src/index.ts:22 ------------------------------------------------
declare const BRAND: unique symbol
export type Branded<B extends string> = string & { readonly [BRAND]: B }

// --- branded ids used by the session API -------------------------------------
export type SessionId = Branded<'SessionId'>
export type WorkspaceId = Branded<'WorkspaceId'>
export type SessionRequestId = Branded<'session-request-id'>

// --- dsh-util-values/src/index.ts:4 ------------------------------------------
export type JsonValue = null | boolean | number | string | JsonValue[] | { [key: string]: JsonValue }

// --- dsh-attachment/src/types.ts:8 -------------------------------------------
export type ImageMediaType = 'image/png' | 'image/jpeg' | 'image/webp' | 'image/gif'

// --- dsh-api-session-controller/src/types.ts ---------------------------------

/** types.ts:33-38 */
export interface SessionListMetadata {
  readonly blank: boolean
  readonly lastPromptAt: number | null
}

/**
 * types.ts:48-61. `values` mirrors `Partial<SessionProjectionSummaryValues>`;
 * that alias is a declaration-merged map owned by other packages, so it is
 * represented here as a JSON record (this plugin never reads the field).
 */
export interface SessionProjectionHints {
  readonly kind: 'cached' | 'sequenced'
  readonly asOfSeq: number
  readonly values: Readonly<Record<string, JsonValue>>
}

/** types.ts:154-167 */
export interface SessionSummary {
  readonly agentAvailable: boolean
  readonly formatStatus?: 'current' | 'migration-required'
  readonly sessionId: SessionId
  readonly updatedAt: number
  readonly running: boolean
  readonly blank: boolean
  readonly parentSessionId?: SessionId
  readonly origin?: 'subagent'
  readonly cwd?: string
  readonly projections?: SessionProjectionHints
}

/** types.ts:247-249 */
export interface SessionListRequest {
  readonly cursor?: string
}

/** types.ts:252-254 */
export interface SessionListValue {
  readonly items: readonly SessionSummary[]
}

/**
 * 0.4.0-rc.2 compat (gateway 0.2.9): the Host `sessionController.list`
 * accepts either the 0.2.x two-arg form `list(request, signal) -> {items}` or
 * the single-arg `list(signal?) -> SessionSummary[]` (updatedAt-sorted array).
 * Callers probe `list.length` at runtime and call the matching shape.
 */
export type SessionListCompatFn = ((request: SessionListRequest, signal: AbortSignal) => Promise<SessionListValue>)
  & ((signal?: AbortSignal) => Promise<SessionListValue | readonly SessionSummary[]>)

/** Probe step value for `list`: 0.2.x returns `{items}`; 0.4.0-rc.2 returns the array itself. */
export type SessionListProbeValue = SessionListValue | readonly SessionSummary[]

/** types.ts:268-277 */
export interface SessionCreateRequest {
  readonly workspaceId?: WorkspaceId
  readonly cwd?: string
  readonly sessionId?: SessionId
  readonly agentPreset?: string
}

// --- dsh-workspace/src/{index,types,entity}.ts (0.2.1 gateway additions) ------

/**
 * Subset of the 0.4.0-rc.2 registry `environments` store the gateway reads:
 * `mainDirectory(defaultEnvironmentId)` returns the workspace's main directory
 * (dsh-workspace lib/index.js:386 -> mainDirectoryOf lib/index.js:303, the
 * physical absolute path of the environment's first resource). It throws
 * synchronously for an unknown environment id; callers must degrade.
 */
export interface MobileWorkspaceEnvironmentsApi {
  mainDirectory(environmentId: string): string
}

/** The subset of a `Workspace` entity the gateway reads. */
export interface MobileWorkspace {
  readonly id: WorkspaceId
  readonly title: string
  /**
   * 0.2.x workspace views expose `path`; 0.4.0-rc.2 v3 records do not (the
   * path lives behind defaultEnvironmentId -> environments.mainDirectory).
   * Consumers must degrade when the field is absent.
   */
  readonly path?: string
  /**
   * 0.4.0-rc.2 v3 records name the environment that owns the main directory;
   * the path is derived via the registry's environments store when reachable.
   */
  readonly defaultEnvironmentId?: string
  readonly sessionIds: readonly SessionId[]
}

/**
 * The subset of `ctx.workspaceRegistry` the gateway uses:
 *   create(path, title?)            dsh-workspace/src/index.ts:254
 *   list()                          dsh-workspace/src/index.ts:308
 *   archiveSession(id, options?)    dsh-workspace/src/index.ts:381
 *   unarchiveSession(id)            dsh-workspace/src/index.ts:420
 *   archivedSessionIds              dsh-workspace/src/index.ts:360
 */
export interface MobileWorkspaceRegistryApi {
  list(): readonly MobileWorkspace[]
  create(path: string, title?: string): Promise<MobileWorkspace>
  archiveSession(
    sessionId: SessionId,
    options?: { readonly stopActivity?: boolean },
  ): Promise<void>
  unarchiveSession(sessionId: SessionId): Promise<void>
  readonly archivedSessionIds?: readonly SessionId[]
  /**
   * 0.4.0-rc.2 : the registry exposes its `environments`
   * store; the gateway uses it to resolve the workspace main directory behind
   * v3 records (`defaultEnvironmentId` -> `mainDirectory`). Optional so older
   * or partial registries degrade to no path resolution.
   */
  readonly environments?: MobileWorkspaceEnvironmentsApi
  /**
   * 置顶联动（Host `dsh-workspace` 现有方法，不新增 Host API）：
   *   pinSession(id)            prepends; duplicate is a no-op; unknown → WorkspaceUnknownSessionError;
   *                             archived → WorkspaceArchivedSessionPinError
   *   unpinSession(id)          idempotent
   *   pinnedSessionIds          registry-global, most recently pinned first
   * Optional so older Host registries without pin support degrade to `pin_unsupported`.
   */
  pinSession?(sessionId: SessionId): Promise<void>
  unpinSession?(sessionId: SessionId): Promise<void>
  readonly pinnedSessionIds?: readonly SessionId[]
}

/** types.ts:280-285 */
export interface SessionCreateValue {
  readonly sessionId: SessionId
  readonly agentPreset?: string
}

/** types.ts:80-88 */
export type PromptContentPart =
  | { readonly type: 'text'; readonly text: string }
  | {
    readonly type: 'image'
    readonly mediaType: ImageMediaType
    readonly data: string
    readonly name?: string
  }
  | { readonly type: 'file'; readonly receiptId: Branded<'file-upload-receipt-id'> }

/** types.ts:324-332 */
export interface SessionPromptRequest {
  readonly requestId: SessionRequestId
  readonly sessionId: SessionId
  readonly mode: 'queue' | 'steer'
  readonly content: readonly PromptContentPart[]
  readonly clientTimeZone?: string
}

/** types.ts:335-337 */
export interface SessionPromptValue {
  readonly accepted: true
}

/** types.ts:407-414 */
export type SessionAddress =
  | { readonly kind: 'session'; readonly sessionId: SessionId }
  | {
    readonly kind: 'subagent'
    readonly parentSessionId: SessionId
    readonly childSessionId: SessionId
    readonly mode: 'one-shot' | 'continuable' | 'unknown'
  }

/** types.ts:428-431 */
export interface SessionEventEntry {
  readonly type: 'event'
  readonly event: SessionWireEvent
}

/** types.ts:460-470 */
export interface SessionWireEvent {
  readonly type: string
  readonly seq: number
  readonly time: number
  readonly data: JsonValue
  readonly ignorable?: true
  readonly sourceEventSeqs?: JsonValue
  readonly surfaceOp?: JsonValue
}

/** types.ts:453 */
export type SessionHistoryRecord = SessionEventEntry

/** types.ts:473-489 */
export interface SessionPageRequest {
  readonly address: SessionAddress
  readonly throughSeq?: number
  readonly beforeSeq?: number
  readonly maxMessages?: number
  readonly turnWindow?: {
    readonly minMessages: number
    readonly minTurns: number
  }
}

/** types.ts:553-556 */
export interface SessionPage {
  readonly records: readonly SessionHistoryRecord[]
  readonly hasMore: boolean
}

/** types.ts:655-657 */
export interface SessionEventsPage extends SessionPage {
  readonly cursor: number
}

/**
 * The four sessionController methods the P0 probe calls, with the exact
 * signatures in dsh-api-session-controller/src/index.ts:
 *   list   :281-285
 *   create :306-309
 *   prompt :467-468
 *   events :542-545 (the deprecated `page` alias at :531-534 calls the same
 *            HistoryController.events implementation; P1 uses `events`)
 */
export interface SessionControllerApi {
  list(request: SessionListRequest, signal: AbortSignal): Promise<SessionListValue>
  create(request: SessionCreateRequest): Promise<SessionCreateValue>
  prompt(request: SessionPromptRequest, signal: AbortSignal): Promise<SessionPromptValue>
  events(request: SessionPageRequest, signal: AbortSignal): Promise<SessionEventsPage>
}

// --- dsh-attachment/src/types.ts ---------------------------------------------

/** brand.ts: AttachmentId = Branded<'AttachmentId'> */
export type AttachmentId = Branded<'AttachmentId'>

/** types.ts: ImageAttachmentRef (durable, serializable normalized image reference). */
export interface ImageAttachmentRef {
  readonly attachmentId: AttachmentId
  readonly mediaType: ImageMediaType
  readonly bytes: number
  readonly width: number
  readonly height: number
  readonly name?: string
  readonly originalDimensions?: { readonly width: number; readonly height: number }
}

// --- dsh-api-session-controller/src/types.ts (P1 additions) ------------------

/** types.ts:340-344 */
export interface SessionAttachmentRequest {
  readonly sessionId: SessionId
  readonly attachment: ImageAttachmentRef
}

/** types.ts:347-351 */
export interface SessionAttachmentValue {
  readonly attachment: ImageAttachmentRef
  readonly data: string
}

/** types.ts:607-621 */
export type SessionPendingInput = 'approval' | 'question' | 'other'

export interface SessionState {
  readonly cursor: number
  readonly active: boolean
  readonly running: boolean
  readonly queue: readonly {
    readonly id: string
    readonly placement: 'queued' | 'steering' | 'context'
    readonly rpcId?: SessionRequestId
    readonly content: readonly JsonValue[]
  }[] | null
  readonly pendingInput: readonly SessionPendingInput[]
}

/** types.ts:629-635 — note: keyed by `sessionId`, NOT by `address`. */
export interface SessionWaitRequest {
  readonly sessionId: SessionId
  readonly timeoutMs?: number
  readonly afterSeq?: number
  readonly maxMessages?: number
}

/** types.ts:638-642 */
export interface SessionWaitOutput {
  readonly records: readonly SessionHistoryRecord[]
  readonly truncated: boolean
}

/** types.ts:645-649 */
export interface SessionWaitValue {
  readonly reason: 'idle' | 'input-required' | 'timeout'
  readonly state: SessionState
  readonly output: SessionWaitOutput
}

/**
 * The full sessionController surface used by P1. Extends the real signatures:
 *   wait       : index.ts:597-600  wait(request: SessionWaitRequest, signal)
 *   attachment : index.ts:499-502  attachment(request: SessionAttachmentRequest)  (no signal)
 */
export interface MobileSessionControllerApi extends SessionControllerApi {
  wait(request: SessionWaitRequest, signal: AbortSignal): Promise<SessionWaitValue>
  attachment(request: SessionAttachmentRequest): Promise<SessionAttachmentValue>
}

// --- dsh-host-webserver/src/index.ts -----------------------------------------

/** index.ts:49-58 (handler variant; the resource variant is not used here). */
export type WebRouteKind = 'exact' | 'prefix'

export interface WebRoute {
  kind: WebRouteKind
  path: string
  handler: (req: IncomingMessage, res: ServerResponse) => void | Promise<void>
  /**
   * 0.4.x Host webserver field: `auth: 'anonymous'` makes the Host skip its
   * own token auth for the route; the gateway handler keeps its own
   * admin/bridge token checks. 0.2.x Hosts ignore the field.
   */
  auth?: string
}

/** The subset of WebServer (`index.ts:357-452`) this plugin uses. */
export interface WebServerApi {
  readonly port: number | undefined
  readonly host: string
  register(route: WebRoute): () => void
}

// --- cordis/src/logger.ts:15-16, LoggerService:183-186 ------------------------

export type LoggerMethod = (format: unknown, ...param: unknown[]) => void

export interface GatewayLogger {
  error: LoggerMethod
  info: LoggerMethod
  warn: LoggerMethod
  debug: LoggerMethod
}

export interface GatewayLoggerService extends GatewayLogger {
  (name?: string): GatewayLogger
}

/** The Cordis Context surface this plugin consumes. */
export interface GatewayContext {
  webServer: WebServerApi
  sessionController: MobileSessionControllerApi
  logger: GatewayLoggerService
  effect(execute: () => (() => void) | void, label?: string): unknown
  /**
   * Cordis service lookup without an inject requirement. Optional so test
   * contexts stay valid; the real Host context always provides it.
   */
  get?(name: string): unknown
}

// --- plugin-owned wire/file shapes (P0 + P1) ---------------------------------

/** Local voice transcription port. Implementations must stay on this machine. */
export interface VoiceAdapter {
  /**
   * Transcribe one canonical 16 kHz mono PCM16 WAV held in memory.
   * `options.signal` is aborted by the gateway on timeout/cancellation; adapters
   * should stop the provider request and release any session resources.
   */
  transcribe(audio: Uint8Array, options?: VoiceTranscribeOptions): Promise<VoiceTranscription>
}

export interface VoiceTranscribeOptions {
  readonly signal?: AbortSignal
}

export interface VoiceTranscription {
  readonly text: string
  readonly language?: string
}

/** Gateway-side voice settings (the DSH voice bundle owns provider/model paths). */
export interface GatewayVoiceConfig {
  /** Auto adapter switch; default true. `false` forces `voice_unavailable`. */
  readonly enabled?: boolean
  /** Host-local speech provider id; default `sensevoice-local`. */
  readonly providerId?: string
  /** Language hint passed to the provider; default `auto`. */
  readonly language?: string
  /** Gateway-side timeout per transcription in ms; default 120000. */
  readonly timeoutMs?: number
}

export interface GatewayRateLimitConfig {
  /** Sustained request budget per device per minute; default 60. */
  readonly requestsPerMinute?: number
  /** Token-bucket capacity (burst); default 10. */
  readonly burst?: number
}

/**
 * Plugin-managed local bridge lifecycle settings (`bridge` section).
 * Every field is optional; defaults derive from the gateway profile/data dirs.
 */
export interface GatewayBridgeConfig {
  /** `'auto'` (default): start when credentials/resources are present; `true`: force; `false`: off. */
  readonly enabled?: 'auto' | boolean
  /** Bridge entry (`server.js`); default the plugin-bundled `bridge/server.js`. */
  readonly entry?: string
  /** Explicit bridge config JSON (must match profileId/instanceFile); default generated file. */
  readonly configFile?: string
  /** Credentials file (`relayUrl/bridgeId/bridgeToken`); default `%LOCALAPPDATA%/dsh-mobile-bridge/secrets.json`. */
  readonly secretsFile?: string
  /** Node 24+ executable; default resolved via DSH_PRIMARY_RUNTIME then PATH. */
  readonly node?: string
  /** Bridge stdout/stderr log directory; default `%LOCALAPPDATA%/dsh-mobile-bridge/logs`. */
  readonly logDir?: string
  /** Write `lanEnable` into the generated bridge config; default true. */
  readonly lanEnable?: boolean
  /** Write `lanPort` into the generated bridge config; default 62308. */
  readonly lanPort?: number
  /** Optional STUN host written into the generated bridge config. */
  readonly stunHost?: string
  /** Optional STUN port written into the generated bridge config. */
  readonly stunPort?: number
  /** Optional explicit port-mapping switch written into the generated bridge config. */
  readonly portMappingEnable?: boolean
  /** Start the supervisor from `apply`; default true. */
  readonly autoStart?: boolean
  /** Behavior when a foreign bridge is found; default `'block'`. */
  readonly conflictPolicy?: 'block' | 'warn'
  /** Adopt (monitor without killing) an already-running exact entry+config bridge; default true. */
  readonly adoptExternal?: boolean
  /** Health check interval in ms; default 10000. */
  readonly healthIntervalMs?: number
  /** Time allowed for the bridge `started` event; default 15000. */
  readonly startTimeoutMs?: number
  /** Restart backoff base in ms; default 1000. */
  readonly backoffBaseMs?: number
  /** Restart backoff ceiling in ms; default 60000. */
  readonly backoffMaxMs?: number
  /** Backoff jitter ratio 0..1; default 0.2. */
  readonly backoffJitter?: number
  /** Stable period before the backoff counter resets; default 60000. */
  readonly stableResetMs?: number
  /** Grace period for IPC shutdown before kill; default 5000. */
  readonly stopGraceMs?: number
  /** Allow `ws://` relay URLs on loopback only (tests); default false. */
  readonly allowInsecureLocalRelay?: boolean
}

/** Bridge supervisor run state (mirrors the design doc §4.5, plus probe_failed/idle/stopped). */
export type BridgeRunState =
  | 'disabled'
  | 'unconfigured'
  | 'unavailable'
  | 'idle'
  | 'probing'
  | 'starting'
  | 'online'
  | 'relay_down'
  | 'unhealthy'
  | 'backoff'
  | 'conflict'
  | 'external'
  | 'probe_failed'
  | 'stopping'
  | 'stopped'

export interface BridgeRecentEvent {
  readonly at: string
  readonly event: string
  readonly result: string
}

export interface BridgeLastExit {
  readonly code: number | null
  readonly signal: string | null
  readonly at: string
}

/**
 * Public read-only bridge status (`GET /manage/bridge`). Never contains
 * credentials, token values, or secrets-file contents/paths.
 */
export interface BridgeStatusSnapshot {
  readonly state: BridgeRunState
  readonly owner: 'plugin' | 'external' | null
  readonly pid: number | null
  readonly port: number | null
  readonly entry: string | null
  readonly configPath: string | null
  readonly nodePath: string | null
  readonly lanListening: boolean | null
  readonly relaySession: 'online' | 'offline' | 'unknown' | null
  readonly restarts: number
  readonly lastExit: BridgeLastExit | null
  readonly lastError: { readonly name: string; readonly code?: string } | null
  readonly nextRetryAt: string | null
  readonly conflict: { readonly pid: number; readonly configPath: string | null } | null
  readonly recentEvents: readonly BridgeRecentEvent[]
  readonly updatedAt: string
}

export interface GatewayConfig {
  /** Instance-file selector; default `default`. */
  readonly profileId?: string
  /** Fixed cwd for sessions created through the gateway; default `process.cwd()`. */
  readonly cwd?: string
  /** Override the instance file path (tests / non-standard deployments). */
  readonly instanceFile?: string
  /** Internal probe deadline; default 30000 ms. */
  readonly probeTimeoutMs?: number
  /** Relay URL recorded for pairing/QR output (not contacted by this plugin). */
  readonly relayUrl?: string
  /** Max prompt text size in UTF-8 bytes; default 32768. */
  readonly maxTextBytes?: number
  /** Max images per prompt; default 4. */
  readonly maxImages?: number
  /** Max decoded bytes per image; default 4194304. */
  readonly maxImageBytes?: number
  /** Max decoded bytes across one prompt's images; default 8388608. */
  readonly maxTotalImageBytes?: number
  /** Pairing offer TTL (configuration passthrough); default 300 s. */
  readonly pairingTtlSec?: number
  /** Prompt requestId idempotency TTL; default 86400 s. */
  readonly dedupeTtlSec?: number
  /** Rate-limit settings per device. */
  readonly rateLimit?: GatewayRateLimitConfig
  /** Optional voice adapter (injected instead of config in tests). */
  readonly voiceAdapter?: VoiceAdapter
  /** Voice adapter settings; omitted fields use defaults. */
  readonly voice?: GatewayVoiceConfig
  /** Log level passthrough; default `info`. */
  readonly logLevel?: 'debug' | 'info' | 'warn' | 'error'
  /** Declared supported DSH range; default `>=0.2.2-rc.5 <0.3.0`. */
  readonly supportedDshRange?: string
  /** Audit JSONL file path; default user-data-dir/audit/<profileId>.jsonl. */
  readonly auditFile?: string
  /** Audit rotation threshold in bytes; default 1048576. */
  readonly auditMaxBytes?: number
  /** Page size for plugin-side session.list pagination; default 20. */
  readonly listPageSize?: number
  /** session.await Host timeout; default 20000 ms. */
  readonly awaitTimeoutMs?: number
  /** session.await Host max assistant records; default 20. */
  readonly awaitMaxMessages?: number
  /** Max audio bytes accepted by voice.transcribe; default 2000000. */
  readonly maxAudioBytes?: number
  /** Max history pages scanned inside the requested session to authorize an assistant image ref; default 40. */
  readonly attachmentScanMaxPages?: number
  /** Device record file (JSON, current-user data dir); default dataDir/devices/<profileId>.json. */
  readonly devicesFile?: string
  /** Mobile-source map file (JSON, current-user data dir); default dataDir/source-map/<profileId>.json. */
  readonly sourceMapFile?: string
  /** Process-epoch store file (JSON, current-user data dir); default dataDir/epochs/<profileId>.json. */
  readonly epochFile?: string
  /** Host static X25519 identity file; default dataDir/identities/<profileId>.json. */
  readonly hostKeyFile?: string
  /** Loopback admin token file (current-user only); default dataDir/admin/<profileId>.json. */
  readonly adminTokenFile?: string
  /** Pairing offer attempt limit; default 5 (protocol constant). */
  readonly pairingMaxAttempts?: number
  /** Enable v2 8-digit PAKE pairing (POST /manage/pairing/pin); default true. */
  readonly pairingPinEnabled?: boolean
  /** v2 PAKE invite TTL in seconds; default 300. */
  readonly pairingPinTtlSec?: number
  /** Embed the 8-digit code in the v2 QR text by default; default true. */
  readonly pairingPinEmbedCode?: boolean
  /** Minimum interval between v2 invite creations in ms; default 5000 (0 disables). */
  readonly pairingPinCooldownMs?: number
  /** Bridge control command TTL in memory; default 600000 ms (10 min). */
  readonly bridgeCommandTtlMs?: number
  /** Max frames accepted per POST /transport request; default 64. */
  readonly maxTransportFrames?: number
  /** Max POST /transport request body bytes; default 17 MiB. */
  readonly maxTransportBodyBytes?: number
  /** Optional plugin-managed local bridge lifecycle settings. */
  readonly bridge?: GatewayBridgeConfig
}

export interface InstanceFile {
  readonly v: 1
  readonly instanceId: string
  readonly pid: number
  readonly host: '127.0.0.1'
  readonly port: number
  readonly bridgeToken: string
  readonly profileId: string
  readonly startedAt: string
}

export interface HealthCapabilities {
  readonly probeSessionController: true
  readonly e2eTransport: true
  readonly pairing: 'qr'
}

export interface HealthResponse {
  readonly version: string
  readonly instanceId: string
  readonly pid: number
  readonly capabilities: HealthCapabilities
  /** Process generation (0.2.7); increments on every gateway start. */
  readonly gatewayEpoch?: number
}

export interface ProbeError {
  readonly name: string
  readonly code?: string
  readonly message: string
}

export type ProbeStep<T> =
  | { readonly ok: true; readonly value: T }
  | { readonly ok: false; readonly error: ProbeError; readonly skipped?: boolean }

/** Event records are summarized without `data` so probe output never carries body text. */
export interface ProbeEventSummary {
  readonly type: 'event'
  readonly eventType: string
  readonly seq: number
  readonly time: number
}

export interface ProbeEventsValue {
  readonly cursor: number
  readonly hasMore: boolean
  readonly records: readonly ProbeEventSummary[]
}

export interface SessionControllerProbeSteps {
  readonly list: ProbeStep<SessionListProbeValue>
  readonly create: ProbeStep<SessionCreateValue>
  readonly prompt: ProbeStep<SessionPromptValue>
  readonly events: ProbeStep<ProbeEventsValue>
}

export interface SessionControllerProbeResult {
  readonly ok: boolean
  readonly steps: SessionControllerProbeSteps
}

/** Minimal request surface `authorizeRequest` reads. */
export interface RequestAuthInput {
  readonly headers: IncomingHttpHeaders
  readonly remoteAddress: string | undefined
}

// --- P1 inner plaintext layer (decrypted by the E2E transport later) ---------

/** Error codes from the plan §5.5 table (plus `version_unsupported` §5.2). */
export type GatewayErrorCode =
  | 'invalid_argument'
  | 'unauthenticated'
  | 'forbidden'
  | 'not_found'
  | 'conflict'
  | 'too_large'
  | 'rate_limited'
  | 'peer_offline'
  | 'timeout'
  | 'input-required'
  | 'voice_unavailable'
  | 'gateway_restarted'
  | 'version_unsupported'
  | 'internal'

export interface InnerRequest {
  readonly v: 1
  readonly id: string
  readonly kind: 'req'
  readonly method: string
  readonly params: Readonly<Record<string, JsonValue>>
  readonly ts: number
}

export interface DeviceContext {
  readonly deviceId: string
}

export interface InnerError {
  readonly code: GatewayErrorCode
  readonly message: string
  readonly retryable: boolean
  /** Suggested minimum wait before retrying (positive integer ms), when present. */
  readonly retryAfterMs?: number
}

export interface InnerSuccessResponse<T = unknown> {
  readonly id: string
  readonly ok: true
  readonly result: T
}

export interface InnerErrorResponse {
  readonly id: string
  readonly ok: false
  readonly error: InnerError
}

export type InnerResponse<T = unknown> = InnerSuccessResponse<T> | InnerErrorResponse

// --- projected event items (§5.4 + §10.3) -----------------------------------

export interface ProjectedImageRef {
  /** ImageAttachmentRef.attachmentId (opaque storage id, never a path). */
  readonly attachmentRef: string
  readonly mediaType: ImageMediaType
  readonly width?: number
  readonly height?: number
  /** Encoded byte length of the stored image. */
  readonly size?: number
}

/**
 * Message origin tag (0.3.0). Coarse two-value enum: the
 * gateway cannot see PC prompts at all (they go straight to the Host), so the
 * only discrimination needed is phone vs everything else.
 */
export type MessageSource = 'phone' | 'pc'

export interface ProjectedMessageItem {
  readonly type: 'message'
  readonly seq: number
  readonly role: 'user' | 'assistant'
  readonly time: number
  readonly text: string
  readonly requestId?: string
  /**
   * Present ONLY when the session.history request explicitly carried
   * `includeSource` (workspaceScope precedent: absent request keeps the exact
   * legacy item shape so old exact-key clients stay compatible). User messages
   * only; assistant/turn_end items never carry it.
   */
  readonly source?: MessageSource
  readonly truncated?: boolean
  /** Host assistant/message data.interrupted === true, passed through. */
  readonly interrupted?: boolean
  readonly attachments?: number
  readonly images?: readonly ProjectedImageRef[]
}

/** Protocol turn_end.reason enum (Host error/blocked/max-tokens/unknown map to failed). */
export type NormalizedTurnEndReason = 'completed' | 'failed' | 'cancelled' | 'interrupted'

export interface ProjectedTurnEndItem {
  readonly type: 'turn_end'
  readonly seq: number
  readonly turn: number
  readonly reason: NormalizedTurnEndReason
}

export type ProjectedItem = ProjectedMessageItem | ProjectedTurnEndItem

// --- P1 method results -------------------------------------------------------

export interface SessionListItem {
  readonly sessionId: string
  readonly title: string
  readonly updatedAt: number
  readonly running: boolean
  readonly agentAvailable: boolean
  /** Present only when the request carried `archived` (old clients keep exact-key compatibility). */
  readonly archived?: boolean
  /**
   * Present only when the request carried `workspaceScope` AND the session is
   * accounted by a workspace (old clients keep exact-key compatibility).
   */
  readonly workspaceId?: string
  readonly workspaceTitle?: string
  readonly workspacePath?: string
  /**
   * 0.3.0 opt-in (session-list last-time): epoch ms of the
   * newest message the phone detail projection would show (human user/message
   * or non-empty assistant/message). Present only when the request carried
   * `lastMessageAt` AND a projectable message exists in the bounded scan
   * window; absent otherwise (no opt-in, blank session, scan miss) so old
   * exact-key clients keep the legacy row shape byte-for-byte.
   */
  readonly lastMessageAt?: number
}

/** Protocol `session.archive` result. */
export interface SessionArchiveResult {
  readonly sessionId: string
  readonly archived: boolean
}

export interface SessionListResult {
  readonly items: readonly SessionListItem[]
  readonly nextCursor: string | null
  /** Present only when the request carried `archived`; false when workspaceRegistry is unavailable. */
  readonly archiveSupported?: boolean
  /** Present only when the request carried `probe: "pin"`; true when workspaceRegistry has pin capability. */
  readonly pinSupported?: boolean
}

export interface SessionCreateResult {
  readonly sessionId: string
  readonly agentPreset?: string
}

/** Protocol contract: history page `{items, hasMore, nextCursor?}` (ascending by seq). */
export interface SessionHistoryResult {
  readonly items: readonly ProjectedItem[]
  readonly hasMore: boolean
  /** Next `beforeSeq` (oldest returned seq) or null when no older page remains. */
  readonly nextCursor?: number | null
}

export interface SessionPromptResult {
  readonly accepted: true
  readonly requestId: string
  readonly sessionId: string
}

/** Protocol contract: `{status, state}` where state is an opaque safe string. */
export interface SessionAwaitResult {
  readonly status: 'idle' | 'input-required' | 'timeout'
  /** Opaque safe string encoding Host state: `c:<cursor>.a:<0|1>.r:<0|1>.p:<pendingCount>`. */
  readonly state: string
  readonly items: readonly ProjectedItem[]
  /** Host wait output.truncated (or plugin item cap) omitted older assistant messages. */
  readonly truncated?: boolean
}

/** Protocol `attachments.get` result: bytes + size (request carries sessionId). */
export interface AttachmentGetResult {
  readonly attachmentRef: string
  readonly mediaType: ImageMediaType
  readonly data: string
  readonly size: number
}

/** One `session.attachments.list` entry: message seq + attachment ref metadata (no image bytes). */
export interface SessionAttachmentImage {
  readonly seq: number
  readonly attachmentRef: string
  readonly mediaType: ImageMediaType
  readonly width?: number
  readonly height?: number
  readonly size?: number
}

/** Protocol `session.attachments.list` result (max 256 entries, ascending seq). */
export interface SessionAttachmentsListResult {
  readonly images: readonly SessionAttachmentImage[]
}

/** Protocol `session.pin` / `session.unpin` / `session.pinSet` result (full pin set, most recent first). */
export interface SessionPinResult {
  readonly pinnedSessionIds: readonly string[]
}

export interface VoiceTranscribeResult {
  readonly text: string
  readonly language?: string
}
