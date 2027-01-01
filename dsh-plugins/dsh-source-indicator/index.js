/**
 * dsh-source-indicator — Host half.
 *
 * One read-only route answers "which messages in this session came from a
 * mobile client":
 *
 *   GET /dsh-source-indicator/source-map?sessionId=…&probe=1
 *
 * Two data sources are combined (evaluation report, route B + ④):
 *
 *  1. The persisted session log already records, on every genuine user message,
 *     the originating request id (`user/message` → `data.source.rpcId`, and the
 *     enclosing `turn/start` gives the turn number). Log frame schema verified
 *     against the dsh-conversation-jump plugin (one zstd frame per append; each
 *     line `{type, seq, time, data}`).
 *  2. The gateway keeps the reverse mapping: every prompt accepted on the
 *     mobile transport path records its request id. The query interface is
 *     `GET <gateway>/dsh-mobile/v1/manage/source-map?sessionId=…` (manage
 *     plane; shape `{ v: 1, sessionId?, entries: [{ requestId, deviceId, ts }] }`,
 *     gateway release is authoritative — see mock/gateway-source-map.mjs for
 *     the local contract copy); the route is auth/reachability-sensitive, and
 *     any failure degrades silently to an empty set.
 *     Since 0.1.1 the request carries `Authorization: Bearer <token>`; the
 *     token is read from the gateway admin token file (`readAdminToken`
 *     below). Red line: the token value is never logged, never embedded in
 *     error text, and never persisted anywhere by this plugin.
 *
 * Intersection of the two sets = messages sent from a mobile client. The client
 * half renders the icons; here we only serve data.
 *
 * The route is read-only and answers 200 with `ok:false` on structured failure
 * (a missing log is a normal answer, not an HTTP fault), matching the
 * dsh-conversation-jump handler style.
 */
import fsp from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import zlib from 'node:zlib'

export const name = 'dsh-source-indicator'

/** `webServer` serves the one read-only route below. */
export const inject = ['webServer']

export const SOURCE_ROUTE = '/dsh-source-indicator/source-map'

/** Gateway query interface (contract fixed with mock/gateway-source-map.mjs). */
export const GATEWAY_SOURCE_MAP_PATH = '/dsh-mobile/v1/manage/source-map'

const SESSION_FILE = /^session\.v(\d+)\.jsonl(\.zstd)?$/
/** Refuse absurd inputs instead of allocating without bound. */
const MAX_COMPRESSED_BYTES = 192 * 1024 * 1024
/** Frame-scan budgets: bounded, generous. */
const MAX_FRAME_CANDIDATES = 4096
const MAX_FRAME_TEXT_BYTES = 12 * 1024 * 1024
/** Hard stop for parsed JSONL lines of one log. */
const MAX_SCAN_LINES = 200000
/** Gateway fetch budget; past it we answer "unavailable", never hang. */
const GATEWAY_TIMEOUT_MS = 2500
/** Bounded read for the token file: it is a small JSON envelope, nothing more. */
const MAX_ADMIN_TOKEN_FILE_BYTES = 64 * 1024

/**
 * Gateway admin token file location (path resolution only — the token VALUE is
 * never written down anywhere in this repo): the gateway publishes its admin
 * credentials under
 *
 *   %LOCALAPPDATA%\dsh-mobile-gateway\admin\desktop.json
 *
 * i.e. `LOCALAPPDATA` env var → `dsh-mobile-gateway\admin\desktop.json`
 * (standard Windows layout under the user profile as fallback). The envelope's
 * top-level field carrying the credential is named `token` (shape:
 * `{ v, token, pid, profileId, startedAt }`; field name verified against the
 * gateway install — see the gateway's desktop.json writer, not this file).
 * @returns {string | null} absolute path, or null when no plausible base dir
 */
export function defaultAdminTokenFile() {
  const base = typeof process.env.LOCALAPPDATA === 'string' && process.env.LOCALAPPDATA !== ''
    ? process.env.LOCALAPPDATA
    : path.join(os.homedir(), 'AppData', 'Local')
  return path.join(base, 'dsh-mobile-gateway', 'admin', 'desktop.json')
}

/**
 * Read the gateway admin token from its token file. Every failure mode
 * (missing file, unreadable, oversized, malformed JSON, missing/empty
 * `token` field) yields `null` — never an exception, never a log line, and
 * the token value itself is only ever returned in memory to the caller that
 * attaches the Bearer header.
 * @param {string} file absolute token file path
 * @returns {Promise<string | null>}
 */
export async function readAdminToken(file) {
  if (typeof file !== 'string' || file === '') return null
  let stat = null
  try {
    stat = await fsp.stat(file)
  } catch (error) {
    return null
  }
  if (stat === null || !stat.isFile() || stat.size <= 0 || stat.size > MAX_ADMIN_TOKEN_FILE_BYTES) return null
  let text = null
  try {
    text = await fsp.readFile(file, 'utf8')
  } catch (error) {
    return null
  }
  let payload = null
  try {
    payload = JSON.parse(text)
  } catch (error) {
    payload = null
  }
  if (payload === null || typeof payload !== 'object') return null
  const token = payload.token
  return typeof token === 'string' && token !== '' ? token : null
}

function sessionsRoot() {
  return path.join(os.homedir(), '.dsh', 'sessions')
}

/**
 * Newest log file for one session, found without hard-coding a workspace key
 * (same traversal as dsh-conversation-jump).
 * @param {string} sessionId
 * @returns {Promise<string | null>}
 */
export async function findSessionLog(sessionId) {
  if (typeof sessionId !== 'string' || sessionId === '' || /[/\\]/.test(sessionId)) return null
  let workspaces
  try {
    workspaces = await fsp.readdir(sessionsRoot(), { withFileTypes: true })
  } catch (error) {
    return null
  }
  let best = null
  let bestVersion = -1
  for (const entry of workspaces) {
    if (!entry.isDirectory()) continue
    const dir = path.join(sessionsRoot(), entry.name, sessionId)
    let files
    try {
      files = await fsp.readdir(dir)
    } catch (error) {
      continue
    }
    for (const file of files) {
      const match = SESSION_FILE.exec(file)
      if (match === null) continue
      const version = Number(match[1])
      if (version <= bestVersion) continue
      bestVersion = version
      best = path.join(dir, file)
    }
  }
  return best
}

/**
 * The session log is a sequence of zstd frames (one per append). Scan frame
 * magics and decompress from each candidate; false positives fail to decode and
 * are skipped (approach proven by dsh-conversation-jump).
 * @param {Buffer} bytes
 * @returns {string} concatenated decoded text
 */
export function readLogFrames(bytes) {
  const MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd])
  const offsets = []
  let at = bytes.indexOf(MAGIC, 0)
  while (at >= 0 && offsets.length < MAX_FRAME_CANDIDATES) {
    offsets.push(at)
    at = bytes.indexOf(MAGIC, at + 1)
  }
  let text = ''
  for (const offset of offsets) {
    let piece = null
    try {
      piece = zlib.zstdDecompressSync(bytes.subarray(offset)).toString('utf8')
    } catch (error) {
      piece = null
    }
    if (piece === null || piece.length === 0) continue
    const head = piece.replace(/^\uFEFF/, '').trimStart()
    if (!head.startsWith('{') && !head.startsWith('[')) continue
    text += piece
    if (text.length >= MAX_FRAME_TEXT_BYTES) break
  }
  return text
}

/**
 * Extract every genuine user message entry from decoded log text.
 * Synthetic user-role events (no `source.rpcId`) are excluded: they have no
 * client channel and therefore never get an icon.
 * @param {string} text decoded JSONL log text
 * @returns {Array<{ seq: number, turn: number | null, rpcId: string }>}
 */
export function parseUserRpc(text) {
  const out = []
  let seen = 0
  let currentTurn = null
  for (const line of String(text).split('\n')) {
    if (line === '') continue
    if (++seen > MAX_SCAN_LINES) break
    let event = null
    try { event = JSON.parse(line) } catch (error) { event = null }
    if (event === null || typeof event !== 'object') continue
    const data = event.data !== null && typeof event.data === 'object' ? event.data : null
    if (data === null) continue
    const type = String(event.type || '')
    if (type === 'turn/start' && Number.isFinite(data.turn)) currentTurn = data.turn
    if (type !== 'user/message') continue
    const source = data.source !== null && typeof data.source === 'object' ? data.source : {}
    const rpcId = typeof source.rpcId === 'string' ? source.rpcId : null
    if (rpcId === null || rpcId === '') continue
    const seq = Number.isFinite(event.seq) ? event.seq : null
    if (seq === null) continue
    out.push({ seq, turn: Number.isFinite(currentTurn) ? currentTurn : null, rpcId })
  }
  return out
}

/**
 * Intersect: keep the log entries whose request id the gateway reports as
 * mobile-originated.
 * @param {Array<{ seq: number, turn: number | null, rpcId: string }>} entries
 * @param {Iterable<string>} mobileRequestIds
 * @returns {Array<{ seq: number, turn: number | null }>}
 */
export function intersectMobile(entries, mobileRequestIds) {
  const set = new Set()
  for (const id of mobileRequestIds) {
    if (typeof id === 'string' && id !== '') set.add(id)
  }
  const out = []
  const seen = new Set()
  for (const entry of entries) {
    if (!set.has(entry.rpcId)) continue
    const key = String(entry.seq)
    if (seen.has(key)) continue
    seen.add(key)
    out.push({ seq: entry.seq, turn: entry.turn })
  }
  return out
}

/**
 * Query the gateway source-map interface. Injectable for tests and for the
 * mock (gateway release pending); any failure degrades to an empty set.
 * @param {string} sessionId
 * @param {{ gatewaySourceMapUrl?: string, adminTokenFile?: string | null, fetchImpl?: Function, timeoutMs?: number }} [options]
 *   `adminTokenFile` (0.1.1) is the Bearer source for the manage plane: when
 *   set and unreadable we degrade to `unavailable` BEFORE any fetch (silent,
 *   per contract); when absent the request stays unauthenticated (legacy
 *   shape used by the mock/self-test harness — production `apply()` always
 *   wires it via `defaultAdminTokenFile()`).
 * @returns {Promise<{ state: 'ok' | 'unavailable' | 'disabled', requestIds: string[] }>}
 */
export async function queryGatewaySourceMap(sessionId, options) {
  const opts = options === undefined || options === null ? {} : options
  const url = typeof opts.gatewaySourceMapUrl === 'string' && opts.gatewaySourceMapUrl !== ''
    ? opts.gatewaySourceMapUrl
    : null
  if (url === null) return { state: 'disabled', requestIds: [] }
  const doFetch = typeof opts.fetchImpl === 'function' ? opts.fetchImpl : (typeof fetch === 'function' ? fetch : null)
  if (doFetch === null) return { state: 'unavailable', requestIds: [] }
  // Auth (0.1.1): the manage plane is Bearer-gated. `adminTokenFile` set means
  // "auth is wired" — an unreadable token degrades to `unavailable` BEFORE any
  // fetch (silent, never throws, token value never surfaces in the failure
  // path). Option absent → request goes out unauthenticated (legacy/mock).
  const headers = {}
  if (typeof opts.adminTokenFile === 'string' && opts.adminTokenFile !== '') {
    const token = await readAdminToken(opts.adminTokenFile)
    if (token === null) return { state: 'unavailable', requestIds: [] }
    headers.Authorization = 'Bearer ' + token
  }
  const target = url + (url.includes('?') ? '&' : '?') + 'sessionId=' + encodeURIComponent(sessionId)
  const timeoutMs = Number.isFinite(opts.timeoutMs) ? opts.timeoutMs : GATEWAY_TIMEOUT_MS
  try {
    const controller = typeof AbortController === 'function' ? new AbortController() : null
    const timer = controller === null ? null : setTimeout(() => controller.abort(), timeoutMs)
    try {
      const init = { signal: controller === null ? undefined : controller.signal }
      if (headers.Authorization !== undefined) init.headers = headers
      const response = await doFetch(target, init)
      // Non-2xx (e.g. manage-plane 401) → degrade before even parsing the body.
      const status = typeof response.status === 'number' ? response.status : 200
      if (status < 200 || status >= 300) return { state: 'unavailable', requestIds: [] }
      const payload = await response.json()
      if (payload === null || typeof payload !== 'object' || payload.ok === false) {
        return { state: 'unavailable', requestIds: [] }
      }
      // Gateway-authoritative shape (0.2.7): `{ v: 1, sessionId?, entries: [{ requestId, deviceId, ts }] }`.
      // The manage-plane route may also be unreachable / auth-gated from here:
      // every deviation degrades to an empty set, never an error.
      if (payload.v !== 1 || !Array.isArray(payload.entries)) {
        return { state: 'unavailable', requestIds: [] }
      }
      const ids = payload.entries
        .map((entry) => (entry !== null && typeof entry === 'object' ? entry.requestId : null))
        .filter((id) => typeof id === 'string' && id !== '')
      return { state: 'ok', requestIds: ids }
    } finally {
      if (timer !== null) clearTimeout(timer)
    }
  } catch (error) {
    return { state: 'unavailable', requestIds: [] }
  }
}

/**
 * Full resolution for one session: log × gateway → mobile message set.
 * @param {string} sessionId
 * @param {{ gatewaySourceMapUrl?: string, adminTokenFile?: string | null, fetchImpl?: Function, timeoutMs?: number, logText?: string }} [options]
 *   `logText` lets tests inject decoded log text instead of reading a file.
 */
export async function resolveSourceMap(sessionId, options) {
  const opts = options === undefined || options === null ? {} : options
  const gateway = await queryGatewaySourceMap(sessionId, opts)
  let entries = []
  let logState = 'ok'
  if (typeof opts.logText === 'string') {
    entries = parseUserRpc(opts.logText)
  } else {
    const file = await findSessionLog(sessionId)
    if (file === null) {
      logState = 'session-log-not-found'
    } else {
      try {
        const stat = await fsp.stat(file)
        if (stat.size > MAX_COMPRESSED_BYTES) {
          logState = 'too-large'
        } else if (file.endsWith('.zstd')) {
          entries = parseUserRpc(readLogFrames(await fsp.readFile(file)))
        } else {
          entries = parseUserRpc((await fsp.readFile(file)).toString('utf8'))
        }
      } catch (error) {
        logState = 'read-failed'
      }
    }
  }
  const mobile = logState === 'ok' ? intersectMobile(entries, gateway.requestIds) : []
  return {
    ok: true,
    sessionId,
    log: logState,
    gateway: gateway.state,
    mobile,
    /** Client-facing turn set for convenience (null turns are dropped). */
    mobileTurns: [...new Set(mobile.map((m) => m.turn).filter((t) => t !== null))],
  }
}

function handleSourceMap(req, res, options) {
  const json = (code, body) => {
    res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' })
    res.end(JSON.stringify(body))
  }
  const url = new URL(req.url || '/', 'http://localhost')
  if (!url.pathname.startsWith(SOURCE_ROUTE)) return json(404, { ok: false, reason: 'unknown-route' })
  if (req.method !== 'GET') return json(405, { ok: false, reason: 'get-required' })
  const sessionId = String(url.searchParams.get('sessionId') || '')
  if (sessionId === '') return json(400, { ok: false, reason: 'missing-session-id' })
  if (url.searchParams.get('probe') === '1') {
    return json(200, {
      ok: true,
      plugin: name,
      route: SOURCE_ROUTE,
      gatewayPath: GATEWAY_SOURCE_MAP_PATH,
      sessionsRoot: sessionsRoot(),
    })
  }
  void (async () => {
    try {
      return json(200, await resolveSourceMap(sessionId, options))
    } catch (error) {
      return json(200, { ok: false, reason: 'resolve-failed' })
    }
  })()
}

/** @param {unknown} ctx @param {{ enabled?: boolean, gatewaySourceMapUrl?: string, adminTokenFile?: string, fetchImpl?: Function, timeoutMs?: number } | undefined} config */
export function apply(ctx, config) {
  if (config?.enabled === false) return
  const root = /** @type {{ webServer?: { register?: Function }, effect?: Function }} */ (ctx)
  if (root.webServer === undefined || typeof root.webServer.register !== 'function') return
  const handlerOptions = {
    gatewaySourceMapUrl: config?.gatewaySourceMapUrl,
    fetchImpl: config?.fetchImpl,
    timeoutMs: config?.timeoutMs,
    /**
     * Bearer source for the gateway manage plane (0.1.1): token FILE path only
     * — the value itself is read per query (gateway may rotate it on restart)
     * and never cached, logged, or persisted. Override via config for tests.
     */
    adminTokenFile: typeof config?.adminTokenFile === 'string' && config.adminTokenFile !== ''
      ? config.adminTokenFile
      : defaultAdminTokenFile(),
  }
  const register = () => root.webServer.register({
    kind: 'prefix',
    path: '/dsh-source-indicator',
    // auth:'anonymous'：0.4.0 webServer 默认 auth=required；本路由只读、由 handler 自行校验
    // gateway adminToken Bearer（fail-closed 保持），与 coord/gateway 适配同口径。
    auth: 'anonymous',
    handler: (req, res) => handleSourceMap(req, res, handlerOptions),
  })
  if (typeof root.effect === 'function') root.effect(register)
  else register()
}
