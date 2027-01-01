import type { IncomingMessage, ServerResponse } from 'node:http'
import type { ResolvedGatewayConfig } from './config.js'
import { E2EError, b64urlDecode } from './e2e/keys.js'
import type { E2EService } from './e2e/service.js'
import { PAIRING_CARD_HTML } from './pairing-card.js'
import { runSessionControllerProbe } from './probe.js'
import { authorizeRequest, isLoopbackAddress } from './security.js'
import type { SourceMapRecorder } from './source-map.js'
import type { BridgeStatusSnapshot, GatewayLogger, HealthResponse, SessionControllerApi } from './types.js'

export const ROUTE_PREFIX = '/dsh-mobile/v1'

export interface GatewayRuntime {
  readonly version: string
  readonly instanceId: string
  readonly bridgeToken: string
  readonly adminToken: string
  readonly cwd: string
  readonly probeTimeoutMs: number
  readonly sessionController: SessionControllerApi
  readonly logger: GatewayLogger
  readonly e2e: E2EService
  /** Mobile-source map (0.2.7); absent degrades GET /manage/source-map to empty. */
  readonly sourceMap?: SourceMapRecorder
  /** Process generation (0.2.7); exposed in GET /health when present. */
  readonly gatewayEpoch?: number
  readonly config: ResolvedGatewayConfig
  /** Optional live bridge supervisor snapshot for GET /manage/bridge. */
  readonly bridgeStatus?: () => BridgeStatusSnapshot | undefined
  /** Optional live loopback port used to build absolute card URLs. */
  readonly currentPort?: () => number | undefined
}

function errorBody(code: string, message: string): { readonly error: { readonly code: string; readonly message: string } } {
  return { error: { code, message } }
}

function errorName(error: unknown): string {
  return error instanceof Error ? error.name : 'UnknownError'
}

function sendJson(
  res: ServerResponse,
  status: number,
  body: unknown,
  extraHeaders: Readonly<Record<string, string>> = {},
): void {
  if (res.headersSent) {
    res.end()
    return
  }
  const payload = JSON.stringify(body)
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    'content-length': String(Buffer.byteLength(payload)),
    ...extraHeaders,
  })
  res.end(payload)
}

function sendHtml(res: ServerResponse, html: string): void {
  if (res.headersSent) {
    res.end()
    return
  }
  res.writeHead(200, {
    'content-type': 'text/html; charset=utf-8',
    'cache-control': 'no-store',
    'referrer-policy': 'no-referrer',
    'x-content-type-options': 'nosniff',
    'content-security-policy': "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
    'content-length': String(Buffer.byteLength(html)),
  })
  res.end(html)
}

function cardErrorStatus(error: unknown): { status: number; code: string; message: string } {
  if (error instanceof E2EError) {
    if (error.code === 'pairing_state') {
      if (error.rule === 'mismatch' || error.rule === 'format') {
        return { status: 400, code: 'sas_mismatch', message: 'SAS mismatch' }
      }
      if (error.rule === 'not_ready') {
        return { status: 409, code: 'pairing_not_ready', message: 'pairing not ready' }
      }
      if (error.rule === 'disabled') {
        return { status: 409, code: 'pairing_local_confirm_disabled', message: 'local confirmation disabled' }
      }
    }
    return { status: 410, code: 'card_expired', message: 'card expired' }
  }
  return { status: 500, code: 'internal', message: 'internal error' }
}

function manageErrorStatus(error: unknown): { status: number; code: string; message: string } {
  if (error instanceof E2EError) {
    if (error.code === 'pairing_unknown') return { status: 404, code: 'not_found', message: 'pairing not found' }
    if (error.code === 'pairing_expired' || error.code === 'pairing_used'
      || error.code === 'pairing_superseded' || error.code === 'pairing_attempts_exhausted') {
      return { status: 410, code: 'pairing_gone', message: 'pairing offer is no longer active' }
    }
    if (error.code === 'pairing_state') {
      if (error.rule === 'mismatch' || error.rule === 'format') {
        return { status: 400, code: 'sas_mismatch', message: 'SAS mismatch' }
      }
      if (error.rule === 'not_ready') {
        return { status: 409, code: 'pairing_sas_not_ready', message: 'SAS is not ready yet' }
      }
      if (error.rule === 'disabled') {
        return { status: 409, code: 'pairing_local_confirm_disabled', message: 'local confirmation is disabled for this offer' }
      }
      return { status: 409, code: 'pairing_state', message: 'invalid pairing state' }
    }
    if (error.code === 'schema_invalid' || error.code === 'pairing_bad_qr') {
      return { status: 400, code: 'invalid_argument', message: 'invalid request' }
    }
  }
  return { status: 500, code: 'internal', message: 'internal error' }
}

function stepStatus(step: { readonly ok: boolean; readonly skipped?: boolean }): string {
  return step.ok ? 'ok' : step.skipped === true ? 'skipped' : 'error'
}

function parsePathname(rawUrl: string | undefined): string | undefined {
  try {
    return new URL(rawUrl ?? '/', 'http://127.0.0.1').pathname
  } catch {
    return undefined
  }
}

class BodyTooLargeError extends Error {}

async function readBody(req: IncomingMessage, maxBytes: number): Promise<Buffer> {
  const chunks: Buffer[] = []
  let total = 0
  let tooLarge = false
  for await (const chunk of req) {
    const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk as string)
    total += buf.length
    if (total > maxBytes) {
      tooLarge = true
      chunks.length = 0
      continue
    }
    if (!tooLarge) chunks.push(buf)
  }
  if (tooLarge) throw new BodyTooLargeError('body too large')
  return Buffer.concat(chunks)
}

async function readJson(req: IncomingMessage, maxBytes: number): Promise<unknown> {
  const bytes = await readBody(req, maxBytes)
  if (bytes.length === 0) return undefined
  let text: string
  try {
    text = new TextDecoder('utf-8', { fatal: true }).decode(bytes)
  } catch {
    throw new Error('invalid utf8')
  }
  try {
    return JSON.parse(text) as unknown
  } catch {
    throw new Error('invalid json')
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function isSafePositiveInt(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 1
}

function isProtocolDeviceId(value: unknown): value is string {
  if (typeof value !== 'string') return false
  try {
    b64urlDecode(value, { bytes: 16, field: 'deviceId' })
    return true
  } catch {
    return false
  }
}

/**
 * Build the Node HTTP handler registered at `/dsh-mobile/v1`.
 * Every request passes loopback auth first: bridge routes use the per-start
 * bridgeToken, local management routes use a separate current-user admin token.
 */
export function createRequestHandler(runtime: GatewayRuntime): (req: IncomingMessage, res: ServerResponse) => Promise<void> {
  return async (req, res) => {
    const pathname = parsePathname(req.url)
    const method = req.method ?? 'GET'

    // --- A1 local SAS card: loopback only, one-time ticket / short session auth ---
    const isCardPage = pathname === `${ROUTE_PREFIX}/pairing/card`
    const isCardRead = pathname === `${ROUTE_PREFIX}/pairing/card/read`
    const isCardConfirm = pathname === `${ROUTE_PREFIX}/pairing/card/confirm`
    const isCardStatus = pathname === `${ROUTE_PREFIX}/pairing/card/status`
    const isCardCancel = pathname === `${ROUTE_PREFIX}/pairing/card/cancel`
    if (isCardPage || isCardRead || isCardConfirm || isCardStatus || isCardCancel) {
      if (!isLoopbackAddress(req.socket.remoteAddress)) {
        req.resume()
        sendJson(res, 403, errorBody('forbidden', 'loopback source required'))
        return
      }
      try {
        if (isCardPage) {
          if (method !== 'GET') {
            req.resume()
            sendJson(res, 405, errorBody('method_not_allowed', 'GET required'), { allow: 'GET' })
            return
          }
          req.resume()
          sendHtml(res, PAIRING_CARD_HTML)
          return
        }
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        let body: unknown
        try {
          body = await readJson(req, 4 * 1024)
        } catch {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        if (isCardRead) {
          if (!isRecord(body) || Object.keys(body).some(key => key !== 'ticket')
            || typeof body.ticket !== 'string' || body.ticket.length < 16 || body.ticket.length > 128) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            return
          }
          sendJson(res, 200, runtime.e2e.cardRead(body.ticket))
          return
        }
        if (isCardStatus || isCardCancel) {
          if (!isRecord(body) || Object.keys(body).some(key => key !== 'cardToken')
            || typeof body.cardToken !== 'string' || body.cardToken.length < 16 || body.cardToken.length > 128) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            return
          }
          const status = isCardStatus
            ? runtime.e2e.cardStatus(body.cardToken)
            : runtime.e2e.cardCancel(body.cardToken)
          sendJson(res, 200, { v: 1, ...status })
          return
        }
        if (!isRecord(body) || Object.keys(body).some(key => key !== 'sessionToken' && key !== 'sas')
          || typeof body.sessionToken !== 'string' || body.sessionToken.length < 16 || body.sessionToken.length > 128
          || typeof body.sas !== 'string' || !/^[0-9]{6}$/.test(body.sas)) {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        const confirmed = runtime.e2e.cardConfirm(body.sessionToken, body.sas)
        sendJson(res, 200, {
          v: 1,
          pairingId: confirmed.pairingId,
          state: confirmed.state,
          expiresAt: confirmed.expiresAtMs,
          requireLocalSasConfirm: confirmed.requireLocalSasConfirm,
          localSasConfirmed: confirmed.localSasConfirmed,
          phoneConfirmed: confirmed.phoneConfirmed,
          peerOrderAgnostic: confirmed.peerOrderAgnostic,
          legacyPhoneBlocked: confirmed.legacyPhoneBlocked,
          confirmDeadlineAtMs: confirmed.confirmDeadlineAtMs,
          cancelReason: confirmed.cancelReason,
        })
        return
      } catch (error) {
        if (!(error instanceof E2EError)) runtime.logger.error(`card route failed (${errorName(error)})`)
        const mapped = cardErrorStatus(error)
        sendJson(res, mapped.status, errorBody(mapped.code, mapped.message))
        return
      }
    }

    const isManage = pathname !== undefined
      && (pathname === `${ROUTE_PREFIX}/manage` || pathname.startsWith(`${ROUTE_PREFIX}/manage/`))
    const expectedToken = isManage ? runtime.adminToken : runtime.bridgeToken

    const auth = authorizeRequest(
      { headers: req.headers, remoteAddress: req.socket.remoteAddress },
      expectedToken,
    )
    if (!auth.ok) {
      req.resume()
      sendJson(res, auth.status, errorBody(auth.code, auth.message))
      return
    }

    if (pathname === undefined || (pathname !== ROUTE_PREFIX && !pathname.startsWith(`${ROUTE_PREFIX}/`))) {
      req.resume()
      sendJson(res, 404, errorBody('not_found', 'not found'))
      return
    }

    try {
      if (pathname === `${ROUTE_PREFIX}/health`) {
        if (method !== 'GET') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'GET required'), { allow: 'GET' })
          return
        }
        req.resume()
        const body: HealthResponse = {
          version: runtime.version,
          instanceId: runtime.instanceId,
          pid: process.pid,
          capabilities: { probeSessionController: true, e2eTransport: true, pairing: 'qr' },
          ...(runtime.gatewayEpoch === undefined ? {} : { gatewayEpoch: runtime.gatewayEpoch }),
        }
        sendJson(res, 200, body)
        return
      }

      if (pathname === `${ROUTE_PREFIX}/probe/session-controller`) {
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        req.resume()
        try {
          const result = await runSessionControllerProbe(runtime.sessionController, runtime.cwd, runtime.probeTimeoutMs)
          runtime.logger.info(
            `probe/session-controller ok=${String(result.ok)}`
            + ` list=${stepStatus(result.steps.list)}`
            + ` create=${stepStatus(result.steps.create)}`
            + ` prompt=${stepStatus(result.steps.prompt)}`
            + ` events=${stepStatus(result.steps.events)}`,
          )
          sendJson(res, 200, result)
        } catch (error) {
          runtime.logger.error(`probe/session-controller unexpected failure (${errorName(error)})`)
          sendJson(res, 500, errorBody('internal', 'probe failed'))
        }
        return
      }

      // --- Bridge control plane (§5.1) -------------------------------------
      if (pathname === `${ROUTE_PREFIX}/bridge/commands`) {
        if (method !== 'GET') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'GET required'), { allow: 'GET' })
          return
        }
        req.resume()
        sendJson(res, 200, { v: 1, commands: runtime.e2e.bridgeCommands.list() })
        return
      }

      if (pathname === `${ROUTE_PREFIX}/bridge/ack`) {
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        const body = await readJson(req, 64 * 1024)
        if (!isRecord(body)) {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        if (Object.keys(body).some(key => key !== 'seqs' && key !== 'seq')) {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        const seqs: number[] = []
        if (body.seq !== undefined) {
          if (!isSafePositiveInt(body.seq)) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            return
          }
          seqs.push(body.seq)
        }
        if (body.seqs !== undefined) {
          if (!Array.isArray(body.seqs) || body.seqs.length > 1024 || !body.seqs.every(isSafePositiveInt)) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            return
          }
          for (const seq of body.seqs) seqs.push(seq)
        }
        if (seqs.length === 0) {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        sendJson(res, 200, runtime.e2e.bridgeCommands.ack(seqs))
        return
      }

      // --- Mobile-source map (0.2.7, read-only) ------------------------------
      // Local management plane: loopback + admin token. Consumers (PC-side
      // plugin) join Host session-log `data.source.rpcId` with these requestIds
      // to tag messages as mobile-originated. Identifiers only in responses.
      if (pathname === `${ROUTE_PREFIX}/manage/source-map`) {
        if (method !== 'GET') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'GET required'), { allow: 'GET' })
          return
        }
        let sessionId: string | undefined
        try {
          const url = new URL(req.url ?? '/', 'http://127.0.0.1')
          const raw = url.searchParams.get('sessionId')
          if (raw !== null) {
            if (!/^[A-Za-z0-9_.:-]{1,128}$/.test(raw)) {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            sessionId = raw
          }
        } catch {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        req.resume()
        const entries = sessionId === undefined
          ? []
          : runtime.sourceMap?.bySession(sessionId, 1000) ?? []
        sendJson(res, 200, { v: 1, ...(sessionId === undefined ? {} : { sessionId }), entries })
        return
      }

      // --- E2E transport (§5.1) --------------------------------------------
      if (pathname === `${ROUTE_PREFIX}/transport`) {
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        let body: unknown
        try {
          body = await readJson(req, runtime.config.maxTransportBodyBytes)
        } catch (error) {
          if (error instanceof BodyTooLargeError) {
            sendJson(res, 413, errorBody('too_large', 'payload too large'))
          } else {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          }
          return
        }
        if (!isRecord(body) || Object.keys(body).some(key => key !== 'frames')
          || !Array.isArray(body.frames) || body.frames.length > runtime.config.maxTransportFrames) {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        const result = await runtime.e2e.processFrames(body.frames)
        runtime.logger.info(
          `transport in=${String(body.frames.length)} out=${String(result.frames.length)} errors=${String(result.errors.length)}`,
        )
        sendJson(res, 200, result)
        return
      }

      // --- Local management plane (loopback + admin token, never phone) ----
      if (pathname === `${ROUTE_PREFIX}/manage/pairing/offer`) {
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        let body: unknown
        try {
          body = await readJson(req, 4 * 1024)
        } catch {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        let relay: string | undefined
        let requireLocalSasConfirm = false
        let fastPairing = false
        if (body !== undefined) {
          if (!isRecord(body) || Object.keys(body).some(key => key !== 'relay' && key !== 'requireLocalSasConfirm'
            && key !== 'fastPairing')) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            return
          }
          if (body.relay !== undefined) {
            if (typeof body.relay !== 'string' || body.relay.length > 512) {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            relay = body.relay
          }
          if (body.requireLocalSasConfirm !== undefined) {
            if (typeof body.requireLocalSasConfirm !== 'boolean') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            requireLocalSasConfirm = body.requireLocalSasConfirm
          }
          if (body.fastPairing !== undefined) {
            if (typeof body.fastPairing !== 'boolean') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            fastPairing = body.fastPairing
          }
        }
        try {
          const qr = runtime.e2e.createPairingOffer({
            ...(relay === undefined ? {} : { relay }),
            requireLocalSasConfirm,
            fastPairing,
          })
          sendJson(res, 200, qr)
        } catch (error) {
          if (error instanceof E2EError && (error.code === 'pairing_bad_qr' || error.code === 'schema_invalid')) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid relay url'))
          } else {
            runtime.logger.error(`pairing offer failed (${errorName(error)})`)
            sendJson(res, 500, errorBody('internal', 'internal error'))
          }
        }
        return
      }

      if (pathname === `${ROUTE_PREFIX}/manage/pairing/pin`) {
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        let body: unknown
        try {
          body = await readJson(req, 4 * 1024)
        } catch {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        let mode: string | undefined
        let replace = true
        let embedCode: boolean | undefined
        let requireLocalSasConfirm = false
        let fastPairing = false
        if (body !== undefined) {
          if (!isRecord(body) || Object.keys(body).some(key => key !== 'mode' && key !== 'replace'
            && key !== 'embedCode' && key !== 'requireLocalSasConfirm' && key !== 'fastPairing')) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            return
          }
          if (body.requireLocalSasConfirm !== undefined) {
            if (typeof body.requireLocalSasConfirm !== 'boolean') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            requireLocalSasConfirm = body.requireLocalSasConfirm
          }
          if (body.fastPairing !== undefined) {
            if (typeof body.fastPairing !== 'boolean') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            fastPairing = body.fastPairing
          }
          if (body.mode !== undefined) {
            if (typeof body.mode !== 'string') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            mode = body.mode
          }
          if (body.replace !== undefined) {
            if (typeof body.replace !== 'boolean') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            replace = body.replace
          }
          if (body.embedCode !== undefined) {
            if (typeof body.embedCode !== 'boolean') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            embedCode = body.embedCode
          }
        }
        if (mode !== undefined && mode !== 'pake') {
          // Only PAKE mode is supported on this endpoint; tool falls back to v1 /offer.
          sendJson(res, 400, errorBody('pairing_pin_unavailable', 'pairing pin unavailable'))
          return
        }
        try {
          const result = runtime.e2e.createPinOffer({
            ...(mode === undefined ? {} : { mode }),
            replace,
            ...(embedCode === undefined ? {} : { embedCode }),
            requireLocalSasConfirm,
            fastPairing,
          })
          sendJson(res, 200, result)
        } catch (error) {
          if (error instanceof E2EError) {
            if (error.code === 'pake_unavailable') {
              sendJson(res, 400, errorBody('pairing_pin_unavailable', 'pairing pin unavailable'))
            } else if (error.code === 'pairing_busy') {
              const expMs = runtime.e2e.pairingHost.getActivePakeExpiresAt()
              const busyBody = expMs === undefined
                ? errorBody('pairing_busy', 'pairing already in progress')
                : { error: { code: 'pairing_busy', message: 'pairing already in progress', expiresAt: Math.floor(expMs / 1000) } }
              sendJson(res, 409, busyBody)
            } else if (error.code === 'pairing_rate_limited') {
              sendJson(res, 429, errorBody('rate_limited', 'too many pairing requests'))
            } else if (error.code === 'pairing_bad_qr' || error.code === 'schema_invalid' || error.code === 'pake_failed') {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            } else {
              runtime.logger.error(`pairing pin failed (${errorName(error)})`)
              sendJson(res, 500, errorBody('internal', 'internal error'))
            }
          } else {
            runtime.logger.error(`pairing pin failed (${errorName(error)})`)
            sendJson(res, 500, errorBody('internal', 'internal error'))
          }
        }
        return
      }

      if (pathname === `${ROUTE_PREFIX}/manage/pairing/status`
        || pathname === `${ROUTE_PREFIX}/manage/pairing/confirm-sas`
        || pathname === `${ROUTE_PREFIX}/manage/pairing/display-ticket`) {
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        let body: unknown
        try {
          body = await readJson(req, 4 * 1024)
        } catch {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        try {
          if (pathname.endsWith('/status')) {
            if (!isRecord(body) || Object.keys(body).some(key => key !== 'pairingId')
              || typeof body.pairingId !== 'string' || body.pairingId.length < 4 || body.pairingId.length > 128) {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            const status = runtime.e2e.getPairingStatus(body.pairingId)
            sendJson(res, 200, { v: 1, ...status })
            return
          }
          if (pathname.endsWith('/confirm-sas')) {
            if (!isRecord(body) || Object.keys(body).some(key => key !== 'pairingId' && key !== 'sas')
              || typeof body.pairingId !== 'string' || body.pairingId.length < 4 || body.pairingId.length > 128
              || typeof body.sas !== 'string' || !/^[0-9]{6}$/.test(body.sas)) {
              sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
              return
            }
            const status = runtime.e2e.confirmLocalSas(body.pairingId, body.sas)
            sendJson(res, 200, {
              v: 1,
              pairingId: status.pairingId,
              state: status.state,
              expiresAt: status.expiresAtMs,
              requireLocalSasConfirm: status.requireLocalSasConfirm,
              localSasConfirmed: status.localSasConfirmed,
              phoneConfirmed: status.phoneConfirmed,
              peerOrderAgnostic: status.peerOrderAgnostic,
              legacyPhoneBlocked: status.legacyPhoneBlocked,
              confirmDeadlineAtMs: status.confirmDeadlineAtMs,
              cancelReason: status.cancelReason,
            })
            return
          }
          if (!isRecord(body) || Object.keys(body).some(key => key !== 'pairingId')
            || typeof body.pairingId !== 'string' || body.pairingId.length < 4 || body.pairingId.length > 128) {
            sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
            return
          }
          const ticket = runtime.e2e.createDisplayTicket(body.pairingId)
          const port = runtime.currentPort?.()
          const cardUrl = typeof port === 'number' && Number.isInteger(port) && port > 0 && port <= 65535
            ? `http://127.0.0.1:${port}${ticket.cardPath}`
            : undefined
          sendJson(res, 200, { ...ticket, ...(cardUrl === undefined ? {} : { cardUrl }) })
          return
        } catch (error) {
          const mapped = manageErrorStatus(error)
          if (mapped.status === 500) runtime.logger.error(`pairing manage failed (${errorName(error)})`)
          sendJson(res, mapped.status, errorBody(mapped.code, mapped.message))
          return
        }
      }

      if (pathname === `${ROUTE_PREFIX}/manage/devices`) {
        if (method !== 'GET') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'GET required'), { allow: 'GET' })
          return
        }
        req.resume()
        sendJson(res, 200, { v: 1, devices: runtime.e2e.listDevices() })
        return
      }

      // Read-only bridge supervisor status (admin token, loopback only). Never
      // carries credentials or secrets-file contents.
      if (pathname === `${ROUTE_PREFIX}/manage/bridge`) {
        if (method !== 'GET') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'GET required'), { allow: 'GET' })
          return
        }
        req.resume()
        const snapshot = runtime.bridgeStatus?.()
        sendJson(res, 200, snapshot === undefined ? { v: 1, state: 'disabled' } : { v: 1, ...snapshot })
        return
      }

      if (pathname === `${ROUTE_PREFIX}/manage/devices/revoke`) {
        if (method !== 'POST') {
          req.resume()
          sendJson(res, 405, errorBody('method_not_allowed', 'POST required'), { allow: 'POST' })
          return
        }
        let body: unknown
        try {
          body = await readJson(req, 4 * 1024)
        } catch {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        if (!isRecord(body) || Object.keys(body).some(key => key !== 'deviceId') || !isProtocolDeviceId(body.deviceId)) {
          sendJson(res, 400, errorBody('invalid_argument', 'invalid request'))
          return
        }
        try {
          const result = runtime.e2e.revokeDevice(body.deviceId)
          sendJson(res, 200, { v: 1, ...result })
        } catch (error) {
          if (error instanceof E2EError && error.code === 'device_unknown') {
            sendJson(res, 404, errorBody('not_found', 'device not found'))
          } else {
            runtime.logger.error(`device revoke failed (${errorName(error)})`)
            sendJson(res, 500, errorBody('internal', 'internal error'))
          }
        }
        return
      }

      req.resume()
      sendJson(res, 404, errorBody('not_found', 'not found'))
    } catch (error) {
      runtime.logger.error(`route failure (${errorName(error)})`)
      if (!res.headersSent) {
        sendJson(res, error instanceof BodyTooLargeError ? 413 : 500,
          error instanceof BodyTooLargeError ? errorBody('too_large', 'payload too large') : errorBody('internal', 'internal error'))
      } else {
        res.end()
      }
    }
  }
}
