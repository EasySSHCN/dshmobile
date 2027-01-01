import { createHash } from 'node:crypto'
import { AuditLogger } from './audit.js'
import { resolveConfig, type ResolvedGatewayConfig } from './config.js'
import { E2EError, b64urlDecode } from './e2e/keys.js'
import { validateWavPcm16Mono16k } from './e2e/envelope.js'
import { GatewayError, invalidArgument, toGatewayError } from './errors.js'
import { IdempotencyStore } from './idempotency.js'
import { checkImage, decodeBase64Strict, detectImageMediaType } from './image.js'
import { projectEvents, projectImageRef, readImageAttachmentRef, truncateUtf8 } from './project.js'
import { DeviceRateLimiter } from './rate-limit.js'
import type { SourceMapRecorder } from './source-map.js'
import {
  ensurePhoneWorkspace,
  isPhoneWorkspace,
  readMainDirectoryReader,
  resolveWorkspacePath,
  type WorkspaceMainDirectoryReader,
} from './workspace.js'
import type {
  AttachmentGetResult,
  DeviceContext,
  GatewayConfig,
  ImageAttachmentRef,
  ImageMediaType,
  InnerRequest,
  InnerResponse,
  InnerSuccessResponse,
  MobileSessionControllerApi,
  MobileWorkspace,
  MobileWorkspaceRegistryApi,
  PromptContentPart,
  SessionArchiveResult,
  SessionAttachmentImage,
  SessionAttachmentsListResult,
  SessionAwaitResult,
  SessionCreateResult,
  SessionHistoryResult,
  SessionId,
  SessionListCompatFn,
  SessionListItem,
  SessionListValue,
  SessionListResult,
  SessionHistoryRecord,
  SessionPageRequest,
  SessionPinResult,
  SessionPromptRequest,
  SessionPromptResult,
  SessionRequestId,
  SessionSummary,
  SessionWaitRequest,
  SessionState,
  VoiceAdapter,
  VoiceTranscribeResult,
} from './types.js'

const PROTOCOL_VERSION = 1
const READ_TIMEOUT_MS = 15000
const READ_PAGE_MESSAGES = 50
const HISTORY_MAX_ITEMS = 50
const PROTOCOL_MAX_IMAGES = 4
const PROTOCOL_MAX_TOTAL_IMAGE_BYTES = 8 * 1024 * 1024
const PROTOCOL_MAX_IMAGE_BYTES = 4 * 1024 * 1024
const PROTOCOL_MAX_AUDIO_BYTES = 60 * 16_000 * 2 + 64 * 1024
/** Protocol cap for session.attachments.list (keep the 256 entries with the largest seq). */
const PROTOCOL_MAX_ATTACHMENT_LIST_IMAGES = 256
/** Protocol cap for pinnedSessionIds (unique, order preserved). */
const PROTOCOL_MAX_PINNED_SESSIONS = 1000
const PIN_UNSUPPORTED_MESSAGE = 'pin_unsupported'
const PIN_ARCHIVED_MESSAGE = 'archived'
/** Mirror of protocol PIN_PROBE_QUERY: sentinel session.list query for pin capability probing. */
const PIN_PROBE_QUERY = '__dsh_pin_probe_7f3c2a9e__'
const ENVELOPE_KEYS: ReadonlySet<string> = new Set(['v', 'id', 'kind', 'method', 'params', 'ts'])
const IMAGE_KEYS: ReadonlySet<string> = new Set(['type', 'mediaType', 'data', 'name'])
const SESSION_ID_RE = /^[A-Za-z0-9_.:-]{1,128}$/
const SAFE_REF_RE = /^[A-Za-z0-9_.:-]{1,512}$/
const LANGUAGE_RE = /^[A-Za-z]{1,8}(?:-[A-Za-z0-9]{1,8}){0,4}$/
const ARCHIVED_MODES = ['all', 'active', 'archived', 'none'] as const
type ArchivedMode = (typeof ARCHIVED_MODES)[number]
const WORKSPACE_SCOPES = ['all', 'phone', 'pc'] as const
type WorkspaceScope = (typeof WORKSPACE_SCOPES)[number]
interface SessionWorkspaceInfo {
  readonly id: string
  readonly title: string
  readonly path: string
  readonly phone: boolean
}
const MAX_WORKSPACE_ID_BYTES = 128
const MAX_WORKSPACE_TITLE_BYTES = 256
const MAX_WORKSPACE_PATH_BYTES = 1024
const LIST_QUERY_MAX_BYTES = 128
const QUERY_HASH_RE = /^[0-9a-f]{64}$/
/**
 * session.list `lastMessageAt` scan bounds . One host events
 * read returns the newest `LAST_MESSAGE_SCAN_MESSAGES` message-aligned records
 * plus their trailing non-message events; the loop pages backwards at most
 * LAST_MESSAGE_SCAN_MAX_PAGES times when the window holds only non-projectable
 * events (synthetic/empty messages). Bounded so an opt-in list stays cheap.
 */
const LAST_MESSAGE_SCAN_MESSAGES = 4
const LAST_MESSAGE_SCAN_MAX_PAGES = 3
/** Soft wall-clock budget for the per-row scans of one opt-in list page. */
const LAST_MESSAGE_BUDGET_MS = 2500

export interface DispatcherDeps {
  readonly sessionController: MobileSessionControllerApi
  /** Raw plugin config; ignored when resolvedConfig is supplied. */
  readonly config?: GatewayConfig
  readonly resolvedConfig?: ResolvedGatewayConfig
  readonly audit?: AuditLogger
  /** Injected voice port; overrides config.voiceAdapter. */
  readonly voice?: VoiceAdapter
  readonly now?: () => number
  /**
   * Lazy authoritative archived session ids (workspaceRegistry.archivedSessionIds).
   * Returning undefined means archive state is unavailable (`archiveSupported: false`).
   */
  readonly getArchivedSessionIds?: () => readonly string[] | undefined
  /**
   * Lazy workspaceRegistry service (0.2.1). Used for workspace ownership/scope
   * in session.list, for session.archive/unarchive, and to ensure the phone
   * Workspace before session.create. Absence degrades as documented.
   */
  readonly getWorkspaceRegistry?: () => MobileWorkspaceRegistryApi | undefined
  /**
   * Mobile-source map (0.2.7): records requestId→(sessionId, deviceId) for
   * prompts accepted at the mobile transport so the PC side can tag messages.
   * Absence degrades silently (no mapping recorded).
   */
  readonly sourceMap?: SourceMapRecorder
}

export interface MobileDispatcher {
  readonly methods: readonly string[]
  handle(raw: unknown, context: DeviceContext): Promise<InnerResponse>
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function sha256(text: string): string {
  return createHash('sha256').update(text, 'utf8').digest('hex')
}

function fingerprintOf(value: unknown): string {
  return sha256(JSON.stringify(value))
}

/**
 * Newest projected-message time across one events page. projectEvents is the
 * exact projection session.history serves (human user/message + non-empty
 * assistant/message), so the value equals what the phone detail view would
 * show; turn_end items and non-message events never contribute.
 */
function newestMessageTimeOf(records: readonly SessionHistoryRecord[]): number | null {
  let newest: number | null = null
  for (const item of projectEvents(records)) {
    if (item.type !== 'message') continue
    if (newest === null || item.time > newest) newest = item.time
  }
  return newest
}

function isImageMediaType(value: unknown): value is ImageMediaType {
  return value === 'image/png' || value === 'image/jpeg' || value === 'image/webp' || value === 'image/gif'
}

function assertAllowedKeys(params: Readonly<Record<string, unknown>>, allowed: readonly string[]): void {
  for (const key of Object.keys(params)) {
    if (!allowed.includes(key)) throw invalidArgument(`unknown parameter "${key.slice(0, 48)}"`)
  }
}

/** Protocol `expectId`: 16 random bytes, unpadded base64url (22 chars). */
function requireProtocolId(params: Readonly<Record<string, unknown>>, key: string): string {
  const value = params[key]
  if (typeof value !== 'string') throw invalidArgument(`${key} must be a protocol id`)
  try {
    b64urlDecode(value, { bytes: 16, field: key })
  } catch {
    throw invalidArgument(`${key} must be a 16-byte base64url id`)
  }
  return value
}

function requireSafeString(
  params: Readonly<Record<string, unknown>>,
  key: string,
  maxBytes: number,
  pattern: RegExp,
): string {
  const value = params[key]
  if (typeof value !== 'string' || Buffer.byteLength(value, 'utf8') > maxBytes || !pattern.test(value)) {
    throw invalidArgument(`${key} is invalid`)
  }
  return value
}

function readOptionalNonNegativeInt(params: Readonly<Record<string, unknown>>, key: string): number | undefined {
  const value = params[key]
  if (value === undefined) return undefined
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    throw invalidArgument(`${key} must be a non-negative safe integer`)
  }
  return value
}

function readOptionalPositiveInt(
  params: Readonly<Record<string, unknown>>,
  key: string,
  max: number,
): number | undefined {
  const value = params[key]
  if (value === undefined) return undefined
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 1 || value > max) {
    throw invalidArgument(`${key} must be an integer between 1 and ${String(max)}`)
  }
  return value
}

/**
 * 0.3.0 opt-in flag (workspaceScope precedent): user messages
 * in session.history gain the `source` field only when the request explicitly
 * carried `includeSource` (boolean, or the string "1" for query-string style
 * callers). Absent/false keeps the exact legacy item shape so old exact-key
 * clients (0.4.3 APP schema) stay compatible. Anything else fails closed.
 */
function readIncludeSource(params: Readonly<Record<string, unknown>>): boolean {
  const value = params.includeSource
  if (value === undefined || value === false) return false
  if (value === true || value === '1') return true
  throw invalidArgument('includeSource must be true or "1"')
}

/**
 * 0.3.0 opt-in flag (session-list last-time, same fail-closed
 * shape as readIncludeSource): session.list rows gain the optional
 * `lastMessageAt` field (epoch ms of the newest message the phone detail view
 * would show) only when the request explicitly carried `lastMessageAt`
 * (boolean true, or the string "1" for query-string style callers). Absent or
 * false keeps the exact legacy row shape so old exact-key clients (0.4.3 APP
 * schema) stay compatible. Anything else fails closed.
 */
function readLastMessageAt(params: Readonly<Record<string, unknown>>): boolean {
  const value = params.lastMessageAt
  if (value === undefined || value === false) return false
  if (value === true || value === '1') return true
  throw invalidArgument('lastMessageAt must be true or "1"')
}

function encodeCursor(value: Record<string, unknown>): string {
  return Buffer.from(JSON.stringify(value), 'utf8').toString('base64url')
}

function decodeCursor(cursor: unknown, expectedType: string): Record<string, unknown> {
  if (typeof cursor !== 'string' || cursor.length === 0 || cursor.length > 512 || !SAFE_REF_RE.test(cursor)) {
    throw invalidArgument('invalid cursor')
  }
  let parsed: unknown
  try {
    parsed = JSON.parse(Buffer.from(cursor, 'base64url').toString('utf8'))
  } catch {
    throw invalidArgument('invalid cursor')
  }
  if (!isRecord(parsed) || parsed.v !== 1 || parsed.t !== expectedType) throw invalidArgument('invalid cursor')
  return parsed
}

function shortSessionId(id: string): string {
  if (id.startsWith('session-')) {
    const rest = id.slice('session-'.length)
    return rest.length > 0 ? `session-${rest.slice(0, 8)}` : 'session'
  }
  return id.slice(0, 8) || 'session'
}

/** Case-insensitive, width-insensitive (NFKC) title comparison key. */
function normalizeForSearch(text: string): string {
  return text.normalize('NFKC').toLowerCase()
}

function sanitizePendingInput(state: SessionState | undefined): string[] {
  const pending: string[] = []
  const record: Readonly<Record<string, unknown>> = isRecord(state) ? state : {}
  if (Array.isArray(record.pendingInput)) {
    for (const value of record.pendingInput) {
      if (value === 'approval' || value === 'question' || value === 'other') pending.push(value)
    }
  }
  return pending
}

/**
 * Opaque safe state string for protocol `session.await`:
 * `c:<cursor>.a:<active 0|1>.r:<running 0|1>.p:<pendingInput count>`.
 * Only the pattern `[A-Za-z0-9_.:-]{1,128}` is allowed on the wire.
 */
function encodeAwaitState(state: SessionState | undefined): string {
  const record: Readonly<Record<string, unknown>> = isRecord(state) ? state : {}
  const cursor = typeof record.cursor === 'number' && Number.isSafeInteger(record.cursor) && record.cursor >= 0
    ? record.cursor
    : 0
  const active = record.active === true ? 1 : 0
  const running = record.running === true ? 1 : 0
  const pendingCount = sanitizePendingInput(state).length
  return `c:${String(cursor)}.a:${String(active)}.r:${String(running)}.p:${String(pendingCount)}`
}

function parseEnvelope(raw: unknown): InnerRequest {
  if (!isRecord(raw)) throw invalidArgument('request must be an object')
  for (const key of Object.keys(raw)) {
    if (!ENVELOPE_KEYS.has(key)) throw invalidArgument(`unknown envelope field "${key.slice(0, 48)}"`)
  }
  if (raw.v !== PROTOCOL_VERSION) {
    if (typeof raw.v === 'number') throw new GatewayError('version_unsupported', 'unsupported protocol version')
    throw invalidArgument('v must be 1')
  }
  if (raw.kind !== 'req') throw invalidArgument('kind must be "req"')
  if (typeof raw.id !== 'string' || raw.id.length === 0 || raw.id.length > 128) {
    throw invalidArgument('id must be a non-empty string')
  }
  if (typeof raw.method !== 'string' || !/^[a-z][A-Za-z0-9.]{1,63}$/.test(raw.method)) {
    throw invalidArgument('invalid method')
  }
  if (!isRecord(raw.params)) throw invalidArgument('params must be an object')
  if (typeof raw.ts !== 'number' || !Number.isFinite(raw.ts)) throw invalidArgument('ts must be a finite number')
  return {
    v: 1,
    id: raw.id,
    kind: 'req',
    method: raw.method,
    params: raw.params as InnerRequest['params'],
    ts: raw.ts,
  }
}

function mapE2EError(error: E2EError): GatewayError {
  return new GatewayError(
    error.wireCode === 'too_large' ? 'too_large'
      : error.wireCode === 'invalid_argument' ? 'invalid_argument'
        : error.wireCode === 'version_unsupported' ? 'version_unsupported'
          : 'internal',
    'invalid argument',
  )
}

/**
 * Inner plaintext business dispatcher. It is NOT mounted on HTTP: the E2E
 * transport route is the only caller. Request/result shapes follow the
 * DSH mobile companion protocol v1 contract (and therefore the real DSH sessionController
 * signatures for the host-side calls).
 */
export function createDispatcher(deps: DispatcherDeps): MobileDispatcher {
  const config = deps.resolvedConfig ?? resolveConfig(deps.config)
  const controller = deps.sessionController
  const now = deps.now ?? Date.now
  const audit = deps.audit ?? new AuditLogger({ file: config.auditFile, maxBytes: config.auditMaxBytes, now })
  const rateLimiter = new DeviceRateLimiter(config.rateLimit)
  const idempotency = new IdempotencyStore()
  const voice = deps.voice ?? config.voiceAdapter
  const sourceMap = deps.sourceMap
  const inFlightSessions = new Set<string>()

  const withSignal = async <T>(timeoutMs: number, run: (signal: AbortSignal) => Promise<T>): Promise<T> => {
    const abort = new AbortController()
    const timer = setTimeout(() => { abort.abort() }, timeoutMs)
    timer.unref()
    try {
      return await run(abort.signal)
    } finally {
      clearTimeout(timer)
    }
  }

  const idempotent = async <T>(
    key: string,
    fingerprint: string,
    ttlMs: number,
    work: () => Promise<T>,
  ): Promise<T> => {
    const existing = idempotency.get(key, now())
    if (existing !== undefined) {
      if (existing.fingerprint !== fingerprint) {
        throw new GatewayError('conflict', 'requestId was reused with a different payload')
      }
      if (existing.state === 'done') return existing.result as T
      return await (existing.promise as Promise<T>)
    }
    let resolvePromise!: (value: T) => void
    let rejectPromise!: (error: unknown) => void
    const promise = new Promise<T>((resolve, reject) => {
      resolvePromise = resolve
      rejectPromise = reject
    })
    promise.catch(() => undefined)
    idempotency.put(key, { fingerprint, expiresAt: now() + ttlMs, state: 'pending', promise }, now())
    try {
      const result = await work()
      idempotency.put(key, { fingerprint, expiresAt: now() + ttlMs, state: 'done', result }, now())
      resolvePromise(result)
      return result
    } catch (error) {
      idempotency.delete(key)
      rejectPromise(error)
      throw error
    }
  }

  const hasPinCapability = (): boolean => {
    let registry: MobileWorkspaceRegistryApi | undefined
    try {
      registry = deps.getWorkspaceRegistry?.()
    } catch {
      return false
    }
    if (registry === undefined) return false
    const rawPinned: unknown = (registry as { readonly pinnedSessionIds?: unknown }).pinnedSessionIds
    return typeof registry.pinSession === 'function'
      && typeof registry.unpinSession === 'function'
      && Array.isArray(rawPinned)
  }

  const handleList = async (params: Readonly<Record<string, unknown>>): Promise<SessionListResult> => {
    assertAllowedKeys(params, ['cursor', 'archived', 'query', 'workspaceScope', 'lastMessageAt'])
    const archivedRequested = params.archived !== undefined
    let archivedMode: ArchivedMode = 'all'
    if (params.archived !== undefined) {
      if (typeof params.archived !== 'string'
        || !(ARCHIVED_MODES as readonly string[]).includes(params.archived)) {
        throw invalidArgument('archived must be one of "all", "active", "archived", "none"')
      }
      archivedMode = params.archived as ArchivedMode
    }
    // 0.2.1: workspaceScope both filters rows and (when explicitly present)
    // opts in to the workspace* fields on items.
    const workspaceRequested = params.workspaceScope !== undefined
    let workspaceScope: WorkspaceScope = 'all'
    if (params.workspaceScope !== undefined) {
      if (typeof params.workspaceScope !== 'string'
        || !(WORKSPACE_SCOPES as readonly string[]).includes(params.workspaceScope)) {
        throw invalidArgument('workspaceScope must be one of "all", "phone", "pc"')
      }
      workspaceScope = params.workspaceScope as WorkspaceScope
    }
    const lastMessageRequested = readLastMessageAt(params)
    let normalizedQuery = ''
    let queryTerms: string[] = []
    if (params.query !== undefined) {
      if (typeof params.query !== 'string') throw invalidArgument('query must be a string')
      if (Buffer.byteLength(params.query, 'utf8') > LIST_QUERY_MAX_BYTES) {
        throw invalidArgument('query exceeds the 128-byte limit')
      }
      if (params.query.includes('\u0000')) throw invalidArgument('query contains invalid characters')
      // r20 多关键词 AND：NFKC + 小写后按空白拆词，标题需同时包含全部关键词；
      // 规范化词以单空格重连既用于游标哈希（空白变体共享游标），也用于分页前过滤。
      const normalized = normalizeForSearch(params.query).trim()
      queryTerms = normalized.split(/\s+/).filter((term) => term.length > 0)
      normalizedQuery = queryTerms.join(' ')
    }
    const queryHash = normalizedQuery.length > 0 ? sha256(normalizedQuery) : undefined

    // Pin capability probe: sentinel query only, never performs a real search.
    // Old gateways accept the query as a normal string and simply return a list
    // without `pinSupported` (no error/timeout); new gateways return the flag.
    if (params.query === PIN_PROBE_QUERY) {
      let probeArchiveSupported = false
      try {
        probeArchiveSupported = Array.isArray(deps.getArchivedSessionIds?.())
      } catch {
        probeArchiveSupported = false
      }
      return {
        items: [],
        nextCursor: null,
        ...(archivedRequested ? { archiveSupported: probeArchiveSupported } : {}),
        pinSupported: hasPinCapability(),
      }
    }

    let offset = 0
    if (params.cursor !== undefined) {
      const parsed = decodeCursor(params.cursor, 'list')
      if (typeof parsed.o !== 'number' || !Number.isSafeInteger(parsed.o) || parsed.o < 0) {
        throw invalidArgument('invalid cursor')
      }
      const cursorMode = parsed.a === undefined ? 'all' : parsed.a
      if (typeof cursorMode !== 'string' || !(ARCHIVED_MODES as readonly string[]).includes(cursorMode)) {
        throw invalidArgument('invalid cursor')
      }
      if (parsed.q !== undefined && (typeof parsed.q !== 'string' || !QUERY_HASH_RE.test(parsed.q))) {
        throw invalidArgument('invalid cursor')
      }
      const cursorScope = parsed.s === undefined ? 'all' : parsed.s
      if (typeof cursorScope !== 'string'
        || !(WORKSPACE_SCOPES as readonly string[]).includes(cursorScope)) {
        throw invalidArgument('invalid cursor')
      }
      // The opaque cursor is bound to every filter dimension: reusing it after
      // switching archived mode, query, or workspace scope would silently mix pages.
      if (cursorMode !== archivedMode
        || (parsed.q as string | undefined) !== queryHash
        || cursorScope !== workspaceScope) {
        throw invalidArgument('cursor does not match list filters')
      }
      offset = parsed.o
    }

    let archivedIdsRaw: readonly string[] | undefined
    try {
      archivedIdsRaw = deps.getArchivedSessionIds?.()
    } catch {
      archivedIdsRaw = undefined
    }
    const archiveSupported = Array.isArray(archivedIdsRaw)
    const archivedIds: ReadonlySet<string> = archiveSupported
      ? new Set((archivedIdsRaw as readonly unknown[]).filter((id): id is string => typeof id === 'string'))
      : new Set<string>()
    const archiveFields: Pick<SessionListResult, 'archiveSupported'> = archivedRequested
      ? { archiveSupported }
      : {}
    if (archivedMode === 'none') {
      return { items: [], nextCursor: null, ...archiveFields }
    }

    // Workspace ownership snapshot (authoritative workspaceRegistry.list()).
    // Absence/errors degrade to "no workspace mapping": no workspace* fields,
    // phone scope is empty, pc scope keeps every readable session.
    let workspaces: readonly MobileWorkspace[] = []
    let readMainDirectory: WorkspaceMainDirectoryReader | undefined
    try {
      const registry = deps.getWorkspaceRegistry?.()
      if (registry !== undefined) {
        workspaces = registry.list()
        // 0.4.0-rc.2 : resolve the v3 main directory behind
        // each record (defaultEnvironmentId -> environments.mainDirectory),
        // mirroring the PC Web UI feed projection.
        readMainDirectory = readMainDirectoryReader(registry)
      }
    } catch {
      workspaces = []
    }
    const workspaceBySession = new Map<string, SessionWorkspaceInfo>()
    for (const workspace of workspaces) {
      if (!isRecord(workspace as unknown)) continue
      const resolvedPath = resolveWorkspacePath(workspace, readMainDirectory)
      const info: SessionWorkspaceInfo = {
        id: String(workspace.id),
        title: String(workspace.title),
        // Resolved main directory when reachable; '' degrades without
        // fabricating a path.
        path: resolvedPath,
        phone: isPhoneWorkspace({ title: workspace.title, path: resolvedPath }, config.cwd),
      }
      const sessionIds: unknown = workspace.sessionIds
      if (!Array.isArray(sessionIds)) continue
      for (const id of sessionIds) {
        if (typeof id === 'string' && !workspaceBySession.has(id)) workspaceBySession.set(id, info)
      }
    }

    // DSH 0.4.0-rc.2 sessionController.list(signal) single-arg; 0.2.x host
    // kept list({}, signal).
    const value = await withSignal(READ_TIMEOUT_MS, signal => (controller.list as SessionListCompatFn).length <= 1
      ? (controller.list as SessionListCompatFn)(signal)
      : controller.list({}, signal))
    // rev2: 0.4.0-rc.2 list(signal) returns the items array itself
    // (updatedAt-sorted); 0.2.x host wrapped it as {items}.
    const arr = Array.isArray(value) ? value : ((value as SessionListValue | undefined)?.items ?? [])
    const rows: {
      summary: SessionSummary
      title: string
      archived: boolean
      workspace?: SessionWorkspaceInfo
    }[] = []
    for (const summary of arr) {
      // Readability (DSH `events` address validation): subagent sessions report
      // session/agent-busy and sessions without a cwd report session/not-found.
      if (summary.origin === 'subagent' || summary.cwd === undefined) continue
      const workspace = workspaceBySession.get(String(summary.sessionId))
      const isPhone = workspace?.phone === true
      if (workspaceScope === 'phone' && !isPhone) continue
      if (workspaceScope === 'pc' && isPhone) continue
      const archived = archivedIds.has(String(summary.sessionId))
      if (archivedMode === 'active' && archived) continue
      if (archivedMode === 'archived' && !archived) continue
      const values = isRecord(summary.projections) && isRecord(summary.projections.values)
        ? summary.projections.values
        : undefined
      const projectedTitle = values !== undefined ? values.title : undefined
      // Protocol schema caps session title at 256 UTF-8 bytes.
      const title = typeof projectedTitle === 'string' && projectedTitle.trim() !== ''
        ? truncateUtf8(projectedTitle, 256).text
        : shortSessionId(String(summary.sessionId))
      if (queryTerms.length > 0) {
        const normalizedTitle = normalizeForSearch(title)
        if (!queryTerms.every((term) => normalizedTitle.includes(term))) continue
      }
      rows.push({ summary, title, archived, ...(workspace === undefined ? {} : { workspace }) })
    }
    rows.sort((a, b) => {
      if (b.summary.updatedAt !== a.summary.updatedAt) return b.summary.updatedAt - a.summary.updatedAt
      return String(a.summary.sessionId).localeCompare(String(b.summary.sessionId))
    })
    const page = rows.slice(offset, offset + config.listPageSize)
    const nextOffset = offset + page.length
    const nextCursor = nextOffset < rows.length
      ? encodeCursor({
        v: 1,
        t: 'list',
        o: nextOffset,
        ...(archivedMode === 'all' ? {} : { a: archivedMode }),
        ...(queryHash === undefined ? {} : { q: queryHash }),
        ...(workspaceScope === 'all' ? {} : { s: workspaceScope }),
      })
      : null
    const items = page.map(({ summary, title, archived, workspace }) => {
      const workspaceFields: {
        workspaceId?: string
        workspaceTitle?: string
        workspacePath?: string
      } = {}
      if (workspaceRequested && workspace !== undefined
        && SAFE_REF_RE.test(workspace.id)
        && Buffer.byteLength(workspace.id, 'utf8') <= MAX_WORKSPACE_ID_BYTES) {
        // workspace-grouping: id+title identify the workspace for phone grouping
        // even when the v3 path is not resolvable; workspacePath is emitted
        // only for a real resolved path and never fabricated.
        workspaceFields.workspaceId = workspace.id
        workspaceFields.workspaceTitle = truncateUtf8(workspace.title, MAX_WORKSPACE_TITLE_BYTES).text
        if (workspace.path.length > 0 && !workspace.path.includes('\u0000')
          && Buffer.byteLength(workspace.path, 'utf8') <= MAX_WORKSPACE_PATH_BYTES) {
          workspaceFields.workspacePath = workspace.path
        }
      }
      return {
        sessionId: String(summary.sessionId),
        title,
        updatedAt: summary.updatedAt,
        running: summary.running === true,
        agentAvailable: summary.agentAvailable === true,
        ...(archivedRequested ? { archived } : {}),
        ...workspaceFields,
      }
    })
    if (!lastMessageRequested) return { items, nextCursor, ...archiveFields }
    // opt-in rows gain `lastMessageAt` = newest projected
    // message time. The scan window is bounded (messages per page × pages) and
    // budgeted in wall-clock time; a scan miss (blank session, window of only
    // synthetic/empty messages) or a per-row failure (session deleted between
    // list and scan) omits the field for that row and never fails the list.
    const decorated: SessionListItem[] = []
    const deadline = now() + LAST_MESSAGE_BUDGET_MS
    for (const item of items) {
      let lastMessageAt: number | null = null
      if (now() <= deadline) {
        try {
          lastMessageAt = await lastMessageTimeOf(item.sessionId)
        } catch {
          lastMessageAt = null
        }
      }
      decorated.push({ ...item, ...(lastMessageAt !== null ? { lastMessageAt } : {}) })
    }
    return { items: decorated, nextCursor, ...archiveFields }
  }

  /**
   * Newest message time for one session, read backwards from the log head in
   * message-aligned windows. The host cut guarantees at least one message
   * record per page when any projectable message exists within the window, so
   * the common case is a single read.
   */
  const lastMessageTimeOf = async (sessionId: string): Promise<number | null> => {
    let beforeSeq: number | undefined
    for (let pageIndex = 0; pageIndex < LAST_MESSAGE_SCAN_MAX_PAGES; pageIndex++) {
      const page = await withSignal(READ_TIMEOUT_MS, signal => controller.events({
        address: { kind: 'session', sessionId: sessionId as SessionId },
        maxMessages: LAST_MESSAGE_SCAN_MESSAGES,
        ...(beforeSeq === undefined ? {} : { beforeSeq }),
      }, signal))
      const records = [...page.records].sort((a, b) => a.event.seq - b.event.seq)
      const newest = newestMessageTimeOf(records)
      if (newest !== null) return newest
      if (page.hasMore !== true) return null
      const oldest = records[0]?.event.seq
      if (typeof oldest !== 'number' || !Number.isSafeInteger(oldest) || oldest <= 0) return null
      beforeSeq = oldest
    }
    return null
  }

  // 0.2.1: the phone Workspace is ensured lazily once per gateway instance.
  // A failed ensure is not cached, so a later create can retry.
  let phoneWorkspacePromise: Promise<MobileWorkspace> | undefined
  const ensurePhoneWorkspaceForCreate = async (): Promise<MobileWorkspace> => {
    const registry = deps.getWorkspaceRegistry?.()
    if (registry === undefined) {
      throw new GatewayError('internal', 'phone workspace is unavailable')
    }
    if (phoneWorkspacePromise === undefined) {
      const pending = ensurePhoneWorkspace(registry, config.cwd, readMainDirectoryReader(registry))
      phoneWorkspacePromise = pending
      pending.catch(() => {
        if (phoneWorkspacePromise === pending) phoneWorkspacePromise = undefined
      })
    }
    return await phoneWorkspacePromise
  }

  const handleCreate = async (
    params: Readonly<Record<string, unknown>>,
    deviceId: string,
  ): Promise<SessionCreateResult> => {
    assertAllowedKeys(params, ['requestId'])
    const requestId = requireProtocolId(params, 'requestId')
    const workspace = await ensurePhoneWorkspaceForCreate()
    const fingerprint = fingerprintOf({ v: 1, method: 'session.create', workspaceId: String(workspace.id) })
    return await idempotent(`${deviceId}\u0000${requestId}`, fingerprint, config.createDedupeTtlSec * 1000, async () => {
      // workspaceId and cwd are mutually exclusive in DSH sessionController.create.
      const value = await controller.create({ workspaceId: workspace.id })
      const result: SessionCreateResult = {
        sessionId: String(value.sessionId),
        ...(value.agentPreset === undefined ? {} : { agentPreset: value.agentPreset }),
      }
      return result
    })
  }

  const errorNameOf = (error: unknown): string | undefined =>
    typeof error === 'object' && error !== null
      ? (() => {
        const name = (error as { readonly name?: unknown }).name
        return typeof name === 'string' ? name : undefined
      })()
      : undefined

  const errorCodeOf = (error: unknown): string | undefined =>
    typeof error === 'object' && error !== null
      ? (() => {
        const code = (error as { readonly code?: unknown }).code
        return typeof code === 'string' ? code : undefined
      })()
      : undefined

  const errorMessageOf = (error: unknown): string =>
    error instanceof Error ? error.message : ''

  const isArchivedPinError = (error: unknown): boolean => {
    const name = errorNameOf(error)
    const code = errorCodeOf(error)
    if (name === 'WorkspaceArchivedSessionPinError' || code === 'WorkspaceArchivedSessionPinError') return true
    if (name !== undefined && /Archived.*Pin/.test(name)) return true
    const message = errorMessageOf(error)
    return /archived/i.test(message) && /pin/i.test(message)
  }

  const isUnknownWorkspaceSessionError = (error: unknown): boolean => {
    const name = errorNameOf(error)
    const code = errorCodeOf(error)
    if (name === 'WorkspaceUnknownSessionError' || code === 'WorkspaceUnknownSessionError') return true
    if (code === 'session/not-found') return true
    const message = errorMessageOf(error)
    return /no such session|unknown session/i.test(message)
  }

  type PinCapability = 'pin' | 'unpin' | 'read'

  const requirePinRegistry = (capability: PinCapability): MobileWorkspaceRegistryApi => {
    const registry = deps.getWorkspaceRegistry?.()
    if (registry === undefined) throw invalidArgument(PIN_UNSUPPORTED_MESSAGE)
    const rawPinned: unknown = (registry as { readonly pinnedSessionIds?: unknown }).pinnedSessionIds
    // Absent property means the Host registry has no pin capability; a present but
    // malformed value is a Host contract violation and becomes `internal` on read.
    const hasRead = rawPinned !== undefined
    if (capability === 'pin' && (typeof registry.pinSession !== 'function' || !hasRead)) {
      throw invalidArgument(PIN_UNSUPPORTED_MESSAGE)
    }
    if (capability === 'unpin' && (typeof registry.unpinSession !== 'function' || !hasRead)) {
      throw invalidArgument(PIN_UNSUPPORTED_MESSAGE)
    }
    if (capability === 'read' && !hasRead) throw invalidArgument(PIN_UNSUPPORTED_MESSAGE)
    return registry
  }

  /** Strict gateway-side validation of the Host pin set before it goes on the wire. */
  const readPinnedSessionIds = (registry: MobileWorkspaceRegistryApi): string[] => {
    const raw: unknown = registry.pinnedSessionIds
    if (!Array.isArray(raw) || raw.length > PROTOCOL_MAX_PINNED_SESSIONS) {
      throw new GatewayError('internal', 'invalid pinned session list')
    }
    const seen = new Set<string>()
    const ids: string[] = []
    for (const item of raw) {
      if (typeof item !== 'string'
        || Buffer.byteLength(item, 'utf8') > 128
        || !SESSION_ID_RE.test(item)
        || seen.has(item)) {
        throw new GatewayError('internal', 'invalid pinned session list')
      }
      seen.add(item)
      ids.push(item)
    }
    return ids
  }

  const handlePin = async (
    params: Readonly<Record<string, unknown>>,
  ): Promise<SessionPinResult> => {
    assertAllowedKeys(params, ['sessionId'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    const registry = requirePinRegistry('pin')
    try {
      await registry.pinSession!(sessionId as SessionId)
    } catch (error) {
      if (isArchivedPinError(error)) throw invalidArgument(PIN_ARCHIVED_MESSAGE)
      if (isUnknownWorkspaceSessionError(error)) throw new GatewayError('not_found', 'session not found')
      throw toGatewayError(error)
    }
    return { pinnedSessionIds: readPinnedSessionIds(registry) }
  }

  const handleUnpin = async (
    params: Readonly<Record<string, unknown>>,
  ): Promise<SessionPinResult> => {
    assertAllowedKeys(params, ['sessionId'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    const registry = requirePinRegistry('unpin')
    try {
      // Host unpinSession is idempotent (unpinned/unknown ids are no-ops).
      await registry.unpinSession!(sessionId as SessionId)
    } catch (error) {
      if (isUnknownWorkspaceSessionError(error)) throw new GatewayError('not_found', 'session not found')
      throw toGatewayError(error)
    }
    return { pinnedSessionIds: readPinnedSessionIds(registry) }
  }

  const handlePinSet = async (
    params: Readonly<Record<string, unknown>>,
  ): Promise<SessionPinResult> => {
    assertAllowedKeys(params, [])
    const registry = requirePinRegistry('read')
    return { pinnedSessionIds: readPinnedSessionIds(registry) }
  }

  const handleArchive = async (
    params: Readonly<Record<string, unknown>>,
  ): Promise<SessionArchiveResult> => {
    assertAllowedKeys(params, ['sessionId', 'archived'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    let archived = true
    if (params.archived !== undefined) {
      if (typeof params.archived !== 'boolean') throw invalidArgument('archived must be a boolean')
      archived = params.archived
    }
    const registry = deps.getWorkspaceRegistry?.()
    if (registry === undefined) {
      throw new GatewayError('internal', 'archive is unavailable')
    }
    // Visibility gate mirrors session.list: subagent sessions and sessions
    // without a cwd are not exposed to the phone, so they cannot be archived.
    // DSH 0.4.0-rc.2 sessionController.list(signal) single-arg; 0.2.x host
    // kept list({}, signal).
    const value = await withSignal(READ_TIMEOUT_MS, signal => (controller.list as SessionListCompatFn).length <= 1
      ? (controller.list as SessionListCompatFn)(signal)
      : controller.list({}, signal))
    // rev2: accept both the raw items array (0.4.0) and the {items} wrapper (0.2.x).
    const arr = Array.isArray(value) ? value : ((value as SessionListValue | undefined)?.items ?? [])
    const summary = arr.find(item => String(item.sessionId) === sessionId)
    if (summary === undefined) throw new GatewayError('not_found', 'session not found')
    if (summary.origin === 'subagent') throw new GatewayError('forbidden', 'session access denied')
    if (summary.cwd === undefined) throw new GatewayError('not_found', 'session not found')
    try {
      // No stopActivity: DSH refuses active sessions before writing anything.
      if (archived) await registry.archiveSession(sessionId as SessionId)
      else await registry.unarchiveSession(sessionId as SessionId)
    } catch (error) {
      const errorName = typeof error === 'object' && error !== null
        ? (error as { readonly name?: unknown }).name
        : undefined
      if (errorName === 'WorkspaceUnknownSessionError') {
        throw new GatewayError('not_found', 'session not found')
      }
      if (errorName === 'WorkspaceActiveSessionError') {
        throw new GatewayError('conflict', 'session is active')
      }
      throw toGatewayError(error)
    }
    const archivedIds = registry.archivedSessionIds
    if (!Array.isArray(archivedIds)) {
      throw new GatewayError('internal', 'archive is unavailable')
    }
    return { sessionId, archived: archivedIds.some(id => String(id) === sessionId) }
  }

  const handleHistory = async (params: Readonly<Record<string, unknown>>): Promise<SessionHistoryResult> => {
    assertAllowedKeys(params, ['sessionId', 'beforeSeq', 'limit', 'includeSource'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    const beforeSeq = readOptionalNonNegativeInt(params, 'beforeSeq')
    const limit = readOptionalPositiveInt(params, 'limit', HISTORY_MAX_ITEMS) ?? HISTORY_MAX_ITEMS
    const includeSource = readIncludeSource(params)
    const request: SessionPageRequest = {
      address: { kind: 'session', sessionId: sessionId as SessionId },
      maxMessages: limit,
      ...(beforeSeq === undefined ? {} : { beforeSeq }),
    }
    // Host `events` returns chronological records for the requested cut and
    // `hasMore` meaning older events remain; `cursor` is the observation head.
    const page = await withSignal(READ_TIMEOUT_MS, signal => controller.events(request, signal))
    const records = [...page.records].sort((a, b) => a.event.seq - b.event.seq)
    const projected = projectEvents(records, {
      ...(includeSource ? { includeSource: true } : {}),
      ...(includeSource && sourceMap !== undefined ? { sourceMap } : {}),
    })
    const dropped = projected.length > limit
    const items = dropped ? projected.slice(projected.length - limit) : projected
    const oldestItemSeq = items[0]?.seq
    const oldestRecordSeq = records[0]?.event.seq
    const oldestSeq = oldestItemSeq ?? oldestRecordSeq
    const hasMore = page.hasMore === true || dropped
    const nextCursor = hasMore && oldestSeq !== undefined && Number.isSafeInteger(oldestSeq) && oldestSeq > 0
      ? oldestSeq
      : null
    return { items, hasMore: hasMore && nextCursor !== null, nextCursor }
  }

  const handlePrompt = async (
    params: Readonly<Record<string, unknown>>,
    deviceId: string,
  ): Promise<SessionPromptResult> => {
    assertAllowedKeys(params, ['sessionId', 'requestId', 'mode', 'content'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    const requestId = requireProtocolId(params, 'requestId')
    if (params.mode !== 'queue') throw invalidArgument('mode must be "queue"')
    if (!Array.isArray(params.content)) throw invalidArgument('content must be an array')
    if (params.content.length < 1 || params.content.length > 16) {
      throw invalidArgument('content must contain between 1 and 16 items')
    }
    let totalTextBytes = 0
    let totalImageBytes = 0
    let imageCount = 0
    const maxImages = Math.min(config.maxImages, PROTOCOL_MAX_IMAGES)
    const maxImageBytes = Math.min(config.maxImageBytes, PROTOCOL_MAX_IMAGE_BYTES)
    const maxTotalImageBytes = Math.min(config.maxTotalImageBytes, PROTOCOL_MAX_TOTAL_IMAGE_BYTES)
    const prepared: ({
      readonly kind: 'text'
      readonly text: string
    } | {
      readonly kind: 'image'
      readonly mediaType: ImageMediaType
      readonly data: string
      readonly name?: string
      readonly digest: string
    })[] = []
    for (const rawItem of params.content) {
      if (!isRecord(rawItem)) throw invalidArgument('content item must be an object')
      if (rawItem.type === 'text') {
        for (const key of Object.keys(rawItem)) {
          if (key !== 'type' && key !== 'text') throw invalidArgument('unknown text content field')
        }
        if (typeof rawItem.text !== 'string') throw invalidArgument('text content must have a string text')
        const bytes = Buffer.byteLength(rawItem.text, 'utf8')
        if (bytes > config.maxTextBytes || Buffer.byteLength(rawItem.text, 'utf8') > 32 * 1024) {
          throw new GatewayError('too_large', 'text exceeds size limit')
        }
        totalTextBytes += bytes
        if (totalTextBytes > config.maxTextBytes || totalTextBytes > 32 * 1024) {
          throw new GatewayError('too_large', 'text exceeds size limit')
        }
        prepared.push({ kind: 'text', text: rawItem.text })
      } else if (rawItem.type === 'image') {
        for (const key of Object.keys(rawItem)) {
          if (!IMAGE_KEYS.has(key)) throw invalidArgument(`unknown image field "${key.slice(0, 48)}"`)
        }
        imageCount += 1
        if (imageCount > maxImages) throw new GatewayError('too_large', 'too many images')
        if (rawItem.name !== undefined) {
          if (typeof rawItem.name !== 'string' || rawItem.name.length === 0 || Buffer.byteLength(rawItem.name, 'utf8') > 128) {
            throw invalidArgument('image name must be a string up to 128 bytes')
          }
        }
        const remaining = maxTotalImageBytes - totalImageBytes
        const limit = Math.min(maxImageBytes, remaining)
        if (limit <= 0) throw new GatewayError('too_large', 'images exceed total size limit')
        const checked = checkImage({ mediaType: rawItem.mediaType, data: rawItem.data, maxBytes: limit })
        if (!checked.ok) {
          throw new GatewayError(checked.reason === 'too_large' ? 'too_large' : 'invalid_argument', checked.message)
        }
        totalImageBytes += checked.bytes.length
        if (totalImageBytes > maxTotalImageBytes) throw new GatewayError('too_large', 'images exceed total size limit')
        prepared.push({
          kind: 'image',
          mediaType: checked.mediaType,
          data: rawItem.data as string,
          ...(rawItem.name === undefined ? {} : { name: rawItem.name as string }),
          digest: sha256(checked.bytes.toString('base64')),
        })
      } else {
        throw invalidArgument('content item type must be "text" or "image"')
      }
    }
    const hasVisibleText = prepared.some(item => item.kind === 'text' && item.text.trim().length > 0)
    const hasImage = prepared.some(item => item.kind === 'image')
    if (!hasVisibleText && !hasImage) {
      throw invalidArgument('prompt requires non-whitespace text or an image')
    }
    // Mobile-source tag (0.2.7): this requestId entered through the mobile
    // transport (PC prompts never reach the gateway). Record it for the PC
    // side (query route / logs); identifiers only, best effort.
    sourceMap?.record(requestId, sessionId, deviceId)
    const fingerprint = fingerprintOf({
      v: 1,
      method: 'session.prompt',
      sessionId,
      content: prepared.map(item => item.kind === 'text'
        ? { type: 'text', text: item.text }
        : { type: 'image', mediaType: item.mediaType, digest: item.digest, name: item.name ?? null }),
    })
    const key = `${deviceId}\u0000${requestId}`
    return await idempotent(key, fingerprint, config.dedupeTtlSec * 1000, async () => {
      if (inFlightSessions.has(sessionId)) {
        throw new GatewayError('conflict', 'another prompt is already in flight for this session', { retryable: true })
      }
      inFlightSessions.add(sessionId)
      try {
        const content: PromptContentPart[] = []
        for (const item of prepared) {
          if (item.kind === 'text') {
            content.push({ type: 'text', text: item.text })
          } else {
            content.push({
              type: 'image',
              mediaType: item.mediaType,
              data: item.data,
              ...(item.name === undefined ? {} : { name: item.name }),
            })
          }
        }
        const request: SessionPromptRequest = {
          requestId: requestId as SessionRequestId,
          sessionId: sessionId as SessionId,
          mode: 'queue',
          content,
        }
        await withSignal(READ_TIMEOUT_MS, signal => controller.prompt(request, signal))
        return { accepted: true as const, requestId, sessionId }
      } finally {
        inFlightSessions.delete(sessionId)
      }
    })
  }

  const handleAwait = async (params: Readonly<Record<string, unknown>>): Promise<SessionAwaitResult> => {
    assertAllowedKeys(params, ['sessionId', 'afterSeq', 'timeoutMs'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    const afterSeq = readOptionalNonNegativeInt(params, 'afterSeq')
    const requestedTimeout = readOptionalPositiveInt(params, 'timeoutMs', 60_000)
    const timeoutMs = requestedTimeout ?? Math.min(config.awaitTimeoutMs, 60_000)
    const request: SessionWaitRequest = {
      sessionId: sessionId as SessionId,
      timeoutMs,
      maxMessages: config.awaitMaxMessages,
      ...(afterSeq === undefined ? {} : { afterSeq }),
    }
    const value = await withSignal(timeoutMs + 5000, signal => controller.wait(request, signal))
    const status = value.reason === 'idle' || value.reason === 'input-required' || value.reason === 'timeout'
      ? value.reason
      : 'timeout'
    const chronological = [...value.output.records].reverse()
    const projected = projectEvents(chronological)
    const dropped = projected.length > HISTORY_MAX_ITEMS
    const items = dropped ? projected.slice(projected.length - HISTORY_MAX_ITEMS) : projected
    return {
      status,
      state: encodeAwaitState(value.state),
      items,
      truncated: value.output.truncated === true || dropped,
    }
  }

  /**
   * Scan one session's events for image attachment refs, user and assistant
   * messages alike. Pagination/limit mirror the original assistant-only scan:
   * READ_PAGE_MESSAGES per page, at most `config.attachmentScanMaxPages` pages
   * (newest page first, walking older via beforeSeq).
   * user/message carries `data.content`; assistant/message carries
   * `data.message.content`; both role blocks expose `block.attachment`.
   */
  async function* scanSessionImageRefs(
    sessionId: string,
  ): AsyncGenerator<{ readonly seq: number; readonly ref: ImageAttachmentRef }> {
    let beforeSeq: number | undefined
    for (let pageIndex = 0; pageIndex < config.attachmentScanMaxPages; pageIndex += 1) {
      const request: SessionPageRequest = {
        address: { kind: 'session', sessionId: sessionId as SessionId },
        maxMessages: READ_PAGE_MESSAGES,
        ...(beforeSeq === undefined ? {} : { beforeSeq }),
      }
      const page = await withSignal(READ_TIMEOUT_MS, signal => controller.events(request, signal))
      const records = [...page.records].sort((a, b) => a.event.seq - b.event.seq)
      for (const record of records) {
        if (record.type !== 'event') continue
        const event = record.event
        let content: unknown
        const data: unknown = event.data
        if (event.type === 'user/message') {
          content = isRecord(data) ? data.content : undefined
        } else if (event.type === 'assistant/message') {
          content = isRecord(data) && isRecord(data.message) ? data.message.content : undefined
        } else {
          continue
        }
        if (!Array.isArray(content)) continue
        const seq = event.seq
        if (!Number.isSafeInteger(seq) || seq < 0) continue
        for (const block of content) {
          if (!isRecord(block) || block.type !== 'image') continue
          const ref = readImageAttachmentRef(block.attachment)
          if (ref !== undefined) yield { seq, ref }
        }
      }
      if (page.hasMore !== true) break
      const first = records[0]
      const firstSeq = first === undefined ? undefined : first.event.seq
      if (firstSeq === undefined || !Number.isSafeInteger(firstSeq) || firstSeq <= 0) break
      if (beforeSeq !== undefined && firstSeq >= beforeSeq) break
      beforeSeq = firstSeq
    }
  }

  const findImageRef = async (
    sessionId: string,
    attachmentRef: string,
  ): Promise<ImageAttachmentRef | undefined> => {
    for await (const { ref } of scanSessionImageRefs(sessionId)) {
      if (ref.attachmentId === attachmentRef) return ref
    }
    return undefined
  }

  /**
   * Protocol `session.attachments.list` carries exactly `{sessionId}`. It
   * returns image reference metadata (no bytes) for user and assistant
   * messages of that session, deduplicated by (seq, attachmentRef), ascending
   * seq, capped at the 256 entries with the largest seq.
   */
  const handleAttachmentsList = async (
    params: Readonly<Record<string, unknown>>,
  ): Promise<SessionAttachmentsListResult> => {
    assertAllowedKeys(params, ['sessionId'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    const seen = new Set<string>()
    const collected: SessionAttachmentImage[] = []
    for await (const { seq, ref } of scanSessionImageRefs(sessionId)) {
      if (!SAFE_REF_RE.test(ref.attachmentId)) continue
      const key = `${String(seq)}\u0000${ref.attachmentId}`
      if (seen.has(key)) continue
      seen.add(key)
      collected.push({ seq, ...projectImageRef(ref) })
    }
    collected.sort((a, b) => a.seq - b.seq)
    const images = collected.length > PROTOCOL_MAX_ATTACHMENT_LIST_IMAGES
      ? collected.slice(collected.length - PROTOCOL_MAX_ATTACHMENT_LIST_IMAGES)
      : collected
    return { images }
  }

  /**
   * Protocol `attachments.get` carries `{sessionId, attachmentRef, maxBytes?}`
   * (the real DSH attachment API needs a sessionId). The gateway only scans
   * that session's user and assistant messages (bounded by
   * `attachmentScanMaxPages`) to authorize the ref, then fetches it with the
   * ref found there.
   */
  const handleAttachmentGet = async (
    params: Readonly<Record<string, unknown>>,
  ): Promise<AttachmentGetResult> => {
    assertAllowedKeys(params, ['sessionId', 'attachmentRef', 'maxBytes'])
    const sessionId = requireSafeString(params, 'sessionId', 128, SESSION_ID_RE)
    const attachmentRef = requireSafeString(params, 'attachmentRef', 512, SAFE_REF_RE)
    const requestedMax = readOptionalPositiveInt(params, 'maxBytes', PROTOCOL_MAX_IMAGE_BYTES)
    const maxBytes = Math.min(config.maxImageBytes, PROTOCOL_MAX_IMAGE_BYTES, requestedMax ?? PROTOCOL_MAX_IMAGE_BYTES)
    const found = await findImageRef(sessionId, attachmentRef)
    if (found === undefined) throw new GatewayError('not_found', 'attachment not found')
    const value = await controller.attachment({ sessionId: sessionId as SessionId, attachment: found })
    if (!isRecord(value) || typeof value.data !== 'string') throw new GatewayError('internal', 'invalid attachment response')
    const returned = readImageAttachmentRef(value.attachment)
    if (returned === undefined) throw new GatewayError('internal', 'invalid attachment response')
    const bytes = decodeBase64Strict(value.data)
    if (bytes === undefined) throw new GatewayError('internal', 'invalid attachment response')
    if (bytes.length > maxBytes || returned.bytes > maxBytes) {
      throw new GatewayError('too_large', 'attachment exceeds size limit')
    }
    if (detectImageMediaType(bytes) !== returned.mediaType) {
      throw new GatewayError('internal', 'invalid attachment response')
    }
    return {
      attachmentRef,
      mediaType: returned.mediaType,
      data: value.data,
      size: bytes.length,
    }
  }

  const handleVoice = async (params: Readonly<Record<string, unknown>>): Promise<VoiceTranscribeResult> => {
    assertAllowedKeys(params, ['mediaType', 'data', 'durationMs'])
    if (params.mediaType !== 'audio/wav') throw invalidArgument('mediaType must be "audio/wav"')
    const data = params.data
    if (typeof data !== 'string' || data.length === 0) throw invalidArgument('data must be non-empty base64')
    const maxBytes = Math.min(config.maxAudioBytes, PROTOCOL_MAX_AUDIO_BYTES)
    if (Math.floor((data.length * 3) / 4) > maxBytes + 3) {
      throw new GatewayError('too_large', 'audio exceeds size limit')
    }
    const bytes = decodeBase64Strict(data)
    if (bytes === undefined) throw invalidArgument('audio must be canonical base64')
    if (bytes.length > maxBytes) throw new GatewayError('too_large', 'audio exceeds size limit')
    const durationMs = readOptionalPositiveInt(params, 'durationMs', 60_000)
    void durationMs
    try {
      validateWavPcm16Mono16k(bytes, 'data')
    } catch (error) {
      if (error instanceof E2EError) throw mapE2EError(error)
      throw invalidArgument('audio must be a 16kHz mono PCM16 WAV')
    }
    if (voice === undefined) throw new GatewayError('voice_unavailable', 'voice transcription is unavailable')
    const abort = new AbortController()
    let timer: ReturnType<typeof setTimeout> | undefined
    let timedOut = false
    const timeout = new Promise<never>((_resolve, reject) => {
      timer = setTimeout(() => {
        timedOut = true
        abort.abort()
        reject(new GatewayError('timeout', 'voice transcription timed out'))
      }, config.voice.timeoutMs)
      timer.unref()
    })
    let transcription: unknown
    try {
      const pending = voice.transcribe(new Uint8Array(bytes), { signal: abort.signal })
      // A timeout must not leave an unhandled rejection from the late adapter promise.
      void Promise.resolve(pending).catch(() => undefined)
      transcription = await Promise.race([pending, timeout])
    } catch (error) {
      if (error instanceof GatewayError) throw error
      if (timedOut || abort.signal.aborted) throw new GatewayError('timeout', 'voice transcription timed out')
      throw new GatewayError('voice_unavailable', 'voice transcription failed')
    } finally {
      if (timer !== undefined) clearTimeout(timer)
    }
    if (!isRecord(transcription) || typeof transcription.text !== 'string') {
      throw new GatewayError('voice_unavailable', 'voice transcription failed')
    }
    if (Buffer.byteLength(transcription.text, 'utf8') > 32 * 1024) {
      throw new GatewayError('too_large', 'transcript exceeds size limit')
    }
    const language = typeof transcription.language === 'string'
      && Buffer.byteLength(transcription.language, 'utf8') <= 32
      && LANGUAGE_RE.test(transcription.language)
      ? transcription.language
      : undefined
    return {
      text: transcription.text,
      ...(language === undefined ? {} : { language }),
    }
  }

  const dispatchMethod = async (
    request: InnerRequest,
    deviceId: string,
  ): Promise<unknown> => {
    const params = request.params as Readonly<Record<string, unknown>>
    switch (request.method) {
      case 'session.list': return await handleList(params)
      case 'session.create': return await handleCreate(params, deviceId)
      case 'session.history': return await handleHistory(params)
      case 'session.prompt': return await handlePrompt(params, deviceId)
      case 'session.await': return await handleAwait(params)
      case 'attachments.get': return await handleAttachmentGet(params)
      case 'session.attachments.list': return await handleAttachmentsList(params)
      case 'session.archive': return await handleArchive(params)
      case 'session.pin': return await handlePin(params)
      case 'session.unpin': return await handleUnpin(params)
      case 'session.pinSet': return await handlePinSet(params)
      case 'voice.transcribe': return await handleVoice(params)
      default:
        throw invalidArgument('unknown method')
    }
  }

  const methods = [
    'session.list',
    'session.create',
    'session.history',
    'session.prompt',
    'session.await',
    'voice.transcribe',
    'attachments.get',
    'session.archive',
    'session.attachments.list',
    'session.pin',
    'session.unpin',
    'session.pinSet',
  ] as const

  const handle = async (raw: unknown, context: DeviceContext): Promise<InnerResponse> => {
    const started = now()
    let id = ''
    let methodForAudit = 'invalid'
    let deviceIdForAudit: string | null = null
    let sessionIdForAudit: string | null = null
    let response: InnerResponse
    try {
      if (!isRecord(context) || typeof context.deviceId !== 'string'
        || context.deviceId.length === 0 || context.deviceId.length > 256) {
        throw invalidArgument('device context is required')
      }
      const deviceId = context.deviceId
      deviceIdForAudit = deviceId
      if (isRecord(raw) && typeof raw.id === 'string') id = raw.id.slice(0, 128)
      if (isRecord(raw) && typeof raw.method === 'string') methodForAudit = raw.method.slice(0, 64)
      const request = parseEnvelope(raw)
      id = request.id
      methodForAudit = request.method
      if (typeof request.params.sessionId === 'string') sessionIdForAudit = request.params.sessionId
      const decision = rateLimiter.consume(deviceId, started)
      if (!decision.ok) {
        throw new GatewayError('rate_limited', 'rate limit exceeded', {
          retryable: true,
          retryAfterMs: decision.retryAfterMs,
        })
      }
      const result = await dispatchMethod(request, deviceId)
      if (sessionIdForAudit === null && isRecord(result) && typeof result.sessionId === 'string') {
        sessionIdForAudit = result.sessionId
      }
      const ok: InnerSuccessResponse = { id, ok: true, result }
      response = ok
    } catch (error) {
      const gatewayError = toGatewayError(error)
      response = { id, ok: false, error: gatewayError.toInnerError() }
    }
    const durationMs = Math.max(0, Math.round(now() - started))
    try {
      const payload = response.ok ? response.result : response.error
      audit.write({
        event: 'request',
        deviceId: deviceIdForAudit,
        sessionId: sessionIdForAudit,
        requestId: id.length > 0 ? id : null,
        action: methodForAudit,
        result: response.ok ? 'ok' : response.error.code,
        bytes: Buffer.byteLength(JSON.stringify(payload) ?? '', 'utf8'),
        durationMs,
      })
    } catch {
      // Audit is best effort and never changes the response.
    }
    return response
  }

  return { methods, handle }
}
