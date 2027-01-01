/**
 * E2E service: bridge command queue, QR pairing orchestration, per-device
 * encrypted sessions, reconnect handshakes and transport frame processing.
 *
 * The HTTP route layer only does loopback + bearer authentication and JSON
 * framing; all protocol decisions live here.
 */

import { randomBytes } from 'node:crypto'
import type { AuditLogger } from '../audit.js'
import type { ResolvedGatewayConfig } from '../config.js'
import type { MobileDispatcher } from '../dispatcher.js'
import type { GatewayLogger } from '../types.js'
import type { GatewayEpochStore } from './epoch.js'
import {
  E2EError,
  LIMITS,
  WIRE_ERROR_CODES,
  WIRE_ERROR_MESSAGES,
  WIRE_ERROR_RETRYABLE,
  b64urlEncode,
  generateX25519KeyPair,
  makeWireError,
  parseJsonText,
  sha256,
  type WireErrorCode,
} from './keys.js'
import {
  expectObject,
  parseEnvelopeObject as parseOuter,
  validateControlFrame,
  validateInnerMessage,
  validateResult,
  type InnerRequest,
  type InnerResponse as ProtocolInnerResponse,
} from './envelope.js'
import {
  PairingHost,
  ReconnectHost,
  buildPairConfirmPolicy,
  isTerminalPairingPhase,
  toPairConfirmStatus,
  type HostIdentity,
  type HsDeviceHello,
  type HsHostFinish,
  type HsHostHello,
  type PairHostHello,
  type PakeErrorReason,
  type PairingOfferStatus,
  type PairPakeError,
  type QrPayload,
} from './pairing.js'
import type { PakeQrPayloadV2 } from './pake.js'
import { ProcessedMessageGuard, SessionChannel } from './replay.js'
import type { DeviceStore, PublicDeviceView } from './store.js'

export type BridgeCommandType = 'pair.offer' | 'device.register' | 'device.revoke'

export type BridgeCommandView = {
  seq: number
  type: BridgeCommandType
  createdAt: number
  expiresAt: number
  [key: string]: unknown
}

type BridgeCommand = {
  seq: number
  type: BridgeCommandType
  data: Record<string, unknown>
  createdAt: number
  expiresAt: number
}

export type BridgeCommandQueueOptions = {
  readonly ttlMs: number
  readonly maxCommands?: number
  readonly now?: () => number
  /**
   * LAN 直连修复（landirect-20270101）：gateway 进程生命周期内首次被 bridge 拉取
   * 命令（list()）时触发一次。gateway 重启换 instanceId 后，bridge 侧注册表快照
   * 按设计跨实例不回载（bridge/registry-store.ts），而已配对设备的 device.register
   * 只在配对完成时 enqueue 一次 → bridge LAN 注册表永久空表 → lan_offer 永久跳
   * 广播（手机只能走 relay）。回调把持久化 DeviceStore 的 active 设备重灌为
   * device.register（与 relay 校验同源，不伪造数据）。回调异常必须吞掉：不得
   * 影响 bridge 命令拉取主链。
   */
  readonly onFirstList?: () => void
}

/**
 * In-memory bridge control queue. Commands stay until acknowledged or until
 * their short TTL expires; nothing is persisted (plan §8.1).
 */
export class BridgeCommandQueue {
  private readonly ttlMs: number
  private readonly maxCommands: number
  private readonly now: () => number
  private readonly commands: BridgeCommand[] = []
  private readonly onFirstList: (() => void) | undefined
  private firstListSeen = false
  private nextSeq = 1

  constructor(options: BridgeCommandQueueOptions) {
    this.ttlMs = options.ttlMs
    this.maxCommands = options.maxCommands ?? 256
    this.now = options.now ?? Date.now
    this.onFirstList = options.onFirstList
  }

  enqueue(type: BridgeCommandType, data: Record<string, unknown>, expiresAt?: number): BridgeCommandView {
    this.prune()
    const at = this.now()
    const command: BridgeCommand = {
      seq: this.nextSeq,
      type,
      data: { ...data },
      createdAt: at,
      expiresAt: expiresAt ?? at + this.ttlMs,
    }
    this.nextSeq += 1
    this.commands.push(command)
    while (this.commands.length > this.maxCommands) this.commands.shift()
    return this.view(command)
  }

  list(): BridgeCommandView[] {
    if (!this.firstListSeen) {
      this.firstListSeen = true
      try {
        this.onFirstList?.()
      } catch {
        // 重灌失败不影响 bridge 命令拉取主链；同 gateway 进程内不重试。
      }
    }
    this.prune()
    return this.commands.map(command => this.view(command))
  }

  ack(seqs: readonly number[]): { v: 1; acked: number[]; unknown: number[] } {
    this.prune()
    const acked: number[] = []
    const unknown: number[] = []
    for (const seq of seqs) {
      const index = this.commands.findIndex(command => command.seq === seq)
      if (index === -1) {
        unknown.push(seq)
      } else {
        this.commands.splice(index, 1)
        acked.push(seq)
      }
    }
    return { v: 1, acked, unknown }
  }

  /** 队列内 device.register 覆盖的 deviceId 视图（重灌去重输入；不改变队列语义）。 */
  queuedRegisterDeviceIds(): Set<string> {
    const ids = new Set<string>()
    for (const command of this.commands) {
      if (command.type === 'device.register' && typeof command.data.deviceId === 'string') {
        ids.add(command.data.deviceId)
      }
    }
    return ids
  }

  prune(): void {
    const at = this.now()
    for (let i = this.commands.length - 1; i >= 0; i -= 1) {
      const command = this.commands[i]
      if (command !== undefined && command.expiresAt <= at) this.commands.splice(i, 1)
    }
  }

  get size(): number {
    return this.commands.length
  }

  private view(command: BridgeCommand): BridgeCommandView {
    return {
      seq: command.seq,
      type: command.type,
      ...command.data,
      createdAt: command.createdAt,
      expiresAt: command.expiresAt,
    }
  }
}

/**
 * LAN 直连修复（landirect-20270101）：把持久化 DeviceStore 里的 active 设备重灌为
 * bridge device.register 命令。gateway 重启换 instanceId 后 bridge 跨实例不回载快照
 * （bridge/registry-store.ts 语义），而 device.register 原本只在配对完成时 enqueue
 * 一次——已配对设备从此无人重发，bridge LAN 注册表永久空表 → lan_offer 永久跳广播
 * （B 热修空表守卫），手机只能走 relay。数据源是 gateway 自身持久化设备表
 * （relayTokenHash 与 relay 校验同源），不伪造内容。吊销设备不重灌；队列里已有
 * 同设备 device.register（如同 gateway 进程内刚完成的配对）也不重复 enqueue——
 * 首次 poll 与新配对同帧时保持"每设备一条 register"的原有契约。
 */
export function replayActiveDeviceRegistrations(
  queue: BridgeCommandQueue,
  devices: Pick<DeviceStore, 'list'>,
  log?: (message: string) => void,
): number {
  let count = 0
  const queued = queue.queuedRegisterDeviceIds()
  for (const record of devices.list()) {
    if (record.status !== 'active') continue
    if (queued.has(record.deviceId)) continue
    queue.enqueue('device.register', {
      deviceId: record.deviceId,
      relayTokenHash: record.relayTokenHash,
      deviceName: record.deviceName,
    })
    count += 1
  }
  if (count > 0) log?.(`bridge registry replayed devices=${String(count)}`)
  return count
}

export type TransportError = {
  index: number
  code: WireErrorCode
  message: string
  retryable: boolean
  /** Internal protocol failure code (fixed literal, safe to expose to the bridge). */
  reason?: string
}

export type TransportResult = {
  v: 1
  frames: unknown[]
  errors: TransportError[]
}

class TransportFailure extends Error {
  readonly code: WireErrorCode
  readonly reason: string | undefined

  constructor(code: WireErrorCode, reason?: string) {
    super(WIRE_ERROR_MESSAGES[code])
    this.name = 'TransportFailure'
    this.code = code
    this.reason = reason
  }
}

export type E2EServiceOptions = {
  readonly identity: HostIdentity
  readonly devices: DeviceStore
  readonly dispatcher: MobileDispatcher
  readonly config: ResolvedGatewayConfig
  readonly now?: () => number
  readonly logger?: GatewayLogger
  /** Optional audit sink for pairing metadata (never codes/keys); wired in production index. */
  readonly audit?: AuditLogger
  /**
   * Process epoch store (0.2.7): generation counter + retired session kids.
   * Old-generation frames answer gateway_restarted instead of kid_mismatch.
   */
  readonly epochStore?: GatewayEpochStore
}

/** One-time local card: tickets/session tokens live in memory only (DSMP1-03: >=120s). */
export const PAIRING_CARD_TTL_MS = 120_000

export type PairingDisplayTicketResponse = {
  readonly v: 1
  readonly ticket: string
  readonly expiresAt: number
  readonly cardPath: string
  readonly confirmOrder: 'any'
}

export type PairingCardReadResponse =
  | {
    readonly v: 1
    readonly ready: false
    readonly state: string
    readonly expiresAt: number
  }
  | {
    readonly v: 1
    readonly ready: true
    readonly sas: string
    readonly hostFp: string
    readonly offerId: string
    readonly state: string
    /** true → fast-pairing branch: display-only card, PC confirm is not required. */
    readonly fastPairing: boolean
    readonly expiresAt: number
    readonly sessionToken: string
    readonly cardToken: string
  }

type CardTicketState = { readonly pairingId: string; readonly expiresAtMs: number }
type CardSessionState = { readonly pairingId: string; readonly expiresAtMs: number }
type CardTokenState = { readonly pairingId: string; readonly expiresAtMs: number }

export type PakeInviteResponse = {
  readonly v: 2
  readonly mode: 'pake'
  readonly qr: PakeQrPayloadV2
  readonly qrText: string
  readonly code: string
  readonly expiresAt: number
  readonly pairingId: string
  readonly embedCode: boolean
}

type PendingReconnect = {
  readonly deviceId: string
  readonly host: ReconnectHost
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function isWireErrorCode(value: string): value is WireErrorCode {
  const list: readonly string[] = WIRE_ERROR_CODES
  return list.includes(value)
}

/**
 * Owns all E2E state for one Host process: static identity stays stable,
 * per-connection keys/sessions live only in memory, and device records are
 * persisted without plaintext tokens.
 */
export class E2EService {
  readonly bridgeCommands: BridgeCommandQueue
  readonly pairingHost: PairingHost
  private readonly identity: HostIdentity
  private readonly devices: DeviceStore
  private readonly dispatcher: MobileDispatcher
  private readonly config: ResolvedGatewayConfig
  private readonly now: () => number
  private readonly logger: GatewayLogger | undefined
  private readonly audit: AuditLogger | undefined
  private lastPinCreatedAt: number | undefined
  private readonly cardTickets = new Map<string, CardTicketState>()
  private readonly cardSessions = new Map<string, CardSessionState>()
  private readonly cardTokens = new Map<string, CardTokenState>()
  private readonly sessions = new Map<string, SessionChannel>()
  private readonly pendingByConnId = new Map<string, PendingReconnect>()
  private readonly pendingByDevice = new Map<string, PendingReconnect>()
  private readonly processed = new ProcessedMessageGuard({ ttlMs: 10 * 60 * 1000 })
  private readonly epochStore: GatewayEpochStore | undefined

  /** Process generation (0.2.7); 0 when no epoch store is wired (tests). */
  get gatewayEpoch(): number {
    return this.epochStore?.epoch ?? 0
  }

  constructor(options: E2EServiceOptions) {
    this.identity = options.identity
    this.devices = options.devices
    this.dispatcher = options.dispatcher
    this.config = options.config
    this.now = options.now ?? Date.now
    this.logger = options.logger
    this.audit = options.audit
    this.epochStore = options.epochStore
    this.bridgeCommands = new BridgeCommandQueue({
      ttlMs: options.config.bridgeCommandTtlMs,
      maxCommands: 256,
      now: this.now,
      onFirstList: () => {
        replayActiveDeviceRegistrations(this.bridgeCommands, this.devices, message => this.logger?.info(message))
      },
    })
    this.pairingHost = new PairingHost(this.identity, this.devices, {
      now: this.now,
      ttlMs: options.config.pairingTtlSec * 1000,
      maxAttempts: options.config.pairingMaxAttempts,
    })
  }

  private pidHash(pairingId: string): string {
    return sha256(Buffer.from(pairingId, 'utf8')).toString('hex').slice(0, 16)
  }

  private auditPairing(pairingId: string, action: string, result: string): void {
    this.audit?.write({
      event: 'pairing',
      deviceId: null,
      sessionId: null,
      requestId: this.pidHash(pairingId),
      action,
      result,
      bytes: 0,
      durationMs: 0,
    })
  }

  // -------------------------------------------------------------------------
  // Local management (called only after loopback + admin token auth)
  // -------------------------------------------------------------------------

  createPairingOffer(input: { relay?: string; requireLocalSasConfirm?: boolean; fastPairing?: boolean }): QrPayload {
    const relay = input.relay ?? this.config.relayUrl
    if (typeof relay !== 'string' || relay.length === 0) {
      throw new E2EError('pairing_bad_qr', { field: 'relay', rule: 'required' })
    }
    const offer = this.pairingHost.createQrOffer({
      relay,
      requireLocalSasConfirm: input.requireLocalSasConfirm === true,
      fastPairing: input.fastPairing === true,
    })
    this.bridgeCommands.enqueue('pair.offer', {
      pairingId: offer.qr.pid,
      relay: offer.qr.relay,
      exp: offer.qr.exp,
      hostPub: offer.qr.hostPub,
      hostFp: offer.qr.hostFp,
    })
    this.logger?.info('pairing offer created')
    return offer.qr
  }

  /**
   * v2: create an 8-digit PAKE invite (loopback + admin auth enforced by the route).
   * One active v2 offer at a time; `replace` defaults to true. Returns the local-display
   * response (code included for the PC UI) while the relay-bound pair.offer never carries code.
   */
  createPinOffer(input: {
    mode?: string
    replace?: boolean
    embedCode?: boolean
    requireLocalSasConfirm?: boolean
    fastPairing?: boolean
  } = {}): PakeInviteResponse {
    if (!this.config.pairingPinEnabled) {
      throw new E2EError('pake_unavailable', { field: 'method', rule: 'disabled' })
    }
    if (input.mode !== undefined && input.mode !== 'pake') {
      throw new E2EError('pake_unavailable', { field: 'mode', rule: 'unsupported' })
    }
    const relay = this.config.relayUrl
    if (typeof relay !== 'string' || relay.length === 0) {
      throw new E2EError('pairing_bad_qr', { field: 'relay', rule: 'required' })
    }
    const nowMs = this.now()
    if (
      this.lastPinCreatedAt !== undefined
      && this.config.pairingPinCooldownMs > 0
      && nowMs - this.lastPinCreatedAt < this.config.pairingPinCooldownMs
    ) {
      throw new E2EError('pairing_rate_limited', { field: 'cooldown', rule: 'rate' })
    }
    const replace = input.replace !== false
    const embedCode = input.embedCode ?? this.config.pairingPinEmbedCode
    const offer = this.pairingHost.createPinOffer({
      relay,
      replace,
      embedCode,
      ttlMs: this.config.pairingPinTtlSec * 1000,
      requireLocalSasConfirm: input.requireLocalSasConfirm === true,
      fastPairing: input.fastPairing === true,
    })
    this.lastPinCreatedAt = nowMs
    // Relay/bridge only see the routing fields; code and PAKE params stay local/QR.
    this.bridgeCommands.enqueue('pair.offer', {
      pairingId: offer.pairingId,
      relay: offer.qr.relay,
      exp: offer.qr.exp,
      hostPub: offer.qr.hostPub,
      hostFp: offer.qr.hostFp,
    })
    this.auditPairing(offer.pairingId, 'offer_created', 'pake')
    this.logger?.info(`pairing offer created method=pake pidHash=${this.pidHash(offer.pairingId)}`)
    return {
      v: 2,
      mode: 'pake',
      qr: offer.qr,
      qrText: offer.qrText,
      code: offer.code,
      expiresAt: offer.qr.exp,
      pairingId: offer.pairingId,
      embedCode: offer.embedCode,
    }
  }

  // -------------------------------------------------------------------------
  // A1 local SAS card (admin-token management + one-time ticket card session)
  // -------------------------------------------------------------------------

  getPairingStatus(pairingId: string): PairingOfferStatus {
    const status = this.pairingHost.getOfferStatus(pairingId)
    return status
  }

  confirmLocalSas(pairingId: string, sas: string): PairingOfferStatus {
    const status = this.pairingHost.confirmLocalSas(pairingId, sas)
    this.auditPairing(pairingId, 'local_sas_confirmed', 'ok')
    return status
  }

  private pruneCardState(): void {
    const nowMs = this.now()
    for (const [ticket, state] of this.cardTickets) {
      if (nowMs >= state.expiresAtMs) this.cardTickets.delete(ticket)
    }
    for (const [token, state] of this.cardSessions) {
      if (nowMs >= state.expiresAtMs) this.cardSessions.delete(token)
    }
    for (const [token, state] of this.cardTokens) {
      if (nowMs >= state.expiresAtMs) this.cardTokens.delete(token)
    }
  }

  createDisplayTicket(pairingId: string): PairingDisplayTicketResponse {
    this.pruneCardState()
    const status = this.pairingHost.getOfferStatus(pairingId)
    // 0.2.6 fastPairing branch: zero card/URL/page — the offer auto-finishes on the
    // phone's confirm; no PC card session state is ever created for it.
    if (!status.requireLocalSasConfirm || status.fastPairing === true) {
      throw new E2EError('pairing_state', { field: 'requireLocalSasConfirm', rule: 'disabled' })
    }
    const ticket = b64urlEncode(randomBytes(32))
    const expiresAtMs = Math.min(this.now() + PAIRING_CARD_TTL_MS, status.expiresAtMs)
    this.cardTickets.set(ticket, { pairingId, expiresAtMs })
    this.auditPairing(pairingId, 'card_ticket_created', 'ok')
    const cardPath = `/dsh-mobile/v1/pairing/card?ticket=${ticket}`
    return { v: 1, ticket, expiresAt: Math.floor(expiresAtMs / 1000), cardPath, confirmOrder: 'any' }
  }

  /**
   * Consume a one-time ticket on the first successful SAS read. While the SAS
   * is not ready yet the ticket stays valid and returns ready:false so the
   * card page can poll. SAS is never logged or persisted.
   */
  cardRead(ticket: string): PairingCardReadResponse {
    this.pruneCardState()
    const state = this.cardTickets.get(ticket)
    if (state === undefined) {
      throw new E2EError('pairing_expired', { field: 'ticket', rule: 'unknown' })
    }
    if (this.now() >= state.expiresAtMs) {
      this.cardTickets.delete(ticket)
      throw new E2EError('pairing_expired', { field: 'ticket', rule: 'ttl' })
    }
    const status = this.pairingHost.getOfferStatus(state.pairingId)
    if (status.sas === null) {
      return {
        v: 1,
        ready: false,
        state: status.state,
        expiresAt: Math.floor(status.expiresAtMs / 1000),
      }
    }
    this.cardTickets.delete(ticket)
    const sessionToken = b64urlEncode(randomBytes(32))
    const cardToken = b64urlEncode(randomBytes(32))
    this.cardSessions.set(sessionToken, { pairingId: state.pairingId, expiresAtMs: status.expiresAtMs })
    this.cardTokens.set(cardToken, { pairingId: state.pairingId, expiresAtMs: status.expiresAtMs })
    return {
      v: 1,
      ready: true,
      sas: status.sas,
      hostFp: this.identity.hostFingerprint,
      offerId: state.pairingId,
      state: status.state,
      fastPairing: status.fastPairing,
      expiresAt: Math.floor(status.expiresAtMs / 1000),
      sessionToken,
      cardToken,
    }
  }

  cardConfirm(sessionToken: string, sas: string): PairingOfferStatus {
    this.pruneCardState()
    const session = this.cardSessions.get(sessionToken)
    if (session === undefined || this.now() >= session.expiresAtMs) {
      this.cardSessions.delete(sessionToken)
      throw new E2EError('pairing_expired', { field: 'sessionToken', rule: 'expired' })
    }
    const status = this.pairingHost.confirmLocalSas(session.pairingId, sas)
    this.cardSessions.delete(sessionToken)
    this.auditPairing(session.pairingId, 'local_sas_confirmed', 'card')
    return status
  }

  private cardTokenState(cardToken: string): CardTokenState {
    this.pruneCardState()
    const state = this.cardTokens.get(cardToken)
    if (state === undefined || this.now() >= state.expiresAtMs) {
      this.cardTokens.delete(cardToken)
      throw new E2EError('pairing_expired', { field: 'cardToken', rule: 'expired' })
    }
    return state
  }

  /** Card progress polling: never exposes SAS, never confirms/finishes. */
  cardStatus(cardToken: string): PairingOfferStatus {
    const state = this.cardTokenState(cardToken)
    return { ...this.pairingHost.getOfferDisplayStatus(state.pairingId), sas: null }
  }

  /** PC/card cancel by the card's read/control token. */
  cardCancel(cardToken: string): PairingOfferStatus {
    const state = this.cardTokenState(cardToken)
    const status = this.pairingHost.cancelLocal(state.pairingId, 'user_pc')
    this.auditPairing(state.pairingId, 'local_canceled', 'card')
    return { ...status, sas: null }
  }

  listDevices(): PublicDeviceView[] {
    return this.devices.listPublic()
  }

  revokeDevice(deviceId: string): { deviceId: string; revokedAt: number } {
    const existing = this.devices.get(deviceId)
    if (existing === undefined) throw new E2EError('device_unknown', { field: 'deviceId', rule: 'exists' })
    if (existing.status === 'revoked') {
      const stored = this.devices.listPublic().find(device => device.deviceId === deviceId)
      return { deviceId, revokedAt: stored?.revokedAt ?? this.now() }
    }
    this.devices.revoke(deviceId)
    this.dropDeviceState(deviceId)
    this.bridgeCommands.enqueue('device.revoke', { deviceId })
    this.logger?.info(`device revoked reason=local`)
    const stored = this.devices.listPublic().find(device => device.deviceId === deviceId)
    return { deviceId, revokedAt: stored?.revokedAt ?? this.now() }
  }

  private dropDeviceState(deviceId: string): void {
    const dropped = this.sessions.get(deviceId)
    if (dropped !== undefined) this.epochStore?.retireKid(deviceId, dropped.recvKID)
    this.sessions.delete(deviceId)
    const pending = this.pendingByDevice.get(deviceId)
    if (pending !== undefined) {
      this.pendingByDevice.delete(deviceId)
      for (const [connId, entry] of this.pendingByConnId) {
        if (entry === pending) this.pendingByConnId.delete(connId)
      }
    }
  }

  // -------------------------------------------------------------------------
  // Transport
  // -------------------------------------------------------------------------

  async processFrames(frames: readonly unknown[]): Promise<TransportResult> {
    const outFrames: unknown[] = []
    const errors: TransportError[] = []
    for (let index = 0; index < frames.length; index += 1) {
      try {
        const produced = await this.processFrame(frames[index])
        outFrames.push(...produced)
      } catch (error) {
        errors.push(this.toTransportError(index, error))
      }
    }
    return { v: 1, frames: outFrames, errors }
  }

  private normalizeFrame(raw: unknown): unknown {
    if (typeof raw === 'string') {
      return parseJsonText(raw, LIMITS.MAX_WSS_FRAME_BYTES, 'frame')
    }
    return raw
  }

  private async processFrame(raw: unknown): Promise<unknown[]> {
    const frame = this.normalizeFrame(raw)
    const obj = expectObject(frame, 'frame')
    const type = obj.t
    if (type === 'pair') return await this.processPairFrame(obj)
    if (type === 'hs') return await this.processHandshakeFrame(obj)
    if (type === 'ctrl') return this.processControlFrame(obj)
    if (type === 'e2e') return [await this.processOuterEnvelope(obj)]
    throw new E2EError('schema_invalid', { field: 'frame.t', rule: 'enum' })
  }

  private mapPakeErrorReason(error: E2EError): PakeErrorReason {
    switch (error.code) {
      case 'pairing_bad_proof':
        return 'pake_confirm_failed'
      case 'pairing_attempts_exhausted':
        return 'pairing_attempts_exhausted'
      case 'pairing_expired':
        return 'pairing_expired'
      case 'pairing_superseded':
        return 'pairing_superseded'
      case 'pairing_unknown':
        return 'pairing_not_found'
      case 'pairing_used':
        return 'pairing_used'
      case 'pairing_state':
        return 'pairing_state'
      case 'suite_unsupported':
        return 'suite_unsupported'
      case 'pake_unavailable':
        return 'pake_unavailable'
      case 'pake_failed':
        return 'pake_failed'
      case 'schema_invalid':
      case 'pairing_bad_qr':
      case 'base64_invalid':
      case 'invalid_json':
      case 'key_invalid':
      case 'version_unsupported':
        return 'schema_invalid'
      default:
        return 'pake_failed'
    }
  }

  private buildPakeErrorFrame(pairingId: string, error: E2EError): PairPakeError {
    const reason = this.mapPakeErrorReason(error)
    const frame: PairPakeError = { v: 2, t: 'pair', step: 'pake_error', pairingId, reason }
    const remaining = this.pairingHost.getAttemptsRemaining(pairingId)
    if (remaining !== undefined) frame.attemptsRemaining = remaining
    this.auditPairing(pairingId, 'pake_fail', reason)
    this.logger?.info(`pake failed reason=${reason} pidHash=${this.pidHash(pairingId)}`)
    return frame
  }

  private processPakeFrame(obj: Record<string, unknown>): unknown[] {
    const step = obj.step
    const pairingId = typeof obj.pairingId === 'string' ? obj.pairingId : undefined
    try {
      if (step === 'pake_start') {
        this.pairingHost.prune()
        const { message } = this.pairingHost.handlePakeStart(obj)
        if (pairingId !== undefined) this.auditPairing(pairingId, 'pake_start', 'ok')
        return [message]
      }
      if (step === 'pake_confirm') {
        this.pairingHost.handlePakeConfirm(obj)
        if (pairingId !== undefined) this.auditPairing(pairingId, 'pake_ok', 'ok')
        this.logger?.info(`pake verified pidHash=${pairingId === undefined ? '' : this.pidHash(pairingId)}`)
        return []
      }
      throw new E2EError('pairing_state', { field: 'step', rule: 'enum' })
    } catch (error) {
      if (!(error instanceof E2EError) || pairingId === undefined || pairingId.length === 0) throw error
      return [this.buildPakeErrorFrame(pairingId, error)]
    }
  }

  private async processPairFrame(obj: Record<string, unknown>): Promise<unknown[]> {
    const step = obj.step
    if (step === 'pake_start' || step === 'pake_confirm') return this.processPakeFrame(obj)
    if (step === 'device_hello') {
      this.pairingHost.prune()
      const { message }: { message: PairHostHello } = this.pairingHost.handleDeviceHello(obj)
      const policy = buildPairConfirmPolicy(this.pairingHost.getOfferStatus(message.pairingId))
      return policy === null ? [message] : [message, policy]
    }
    if (step === 'device_confirm') {
      const pairingId = obj.pairingId
      if (typeof pairingId !== 'string') throw new E2EError('pairing_state', { field: 'pairingId', rule: 'type_string' })
      const confirmOrderAny = obj.confirmOrder === 'any'
      const before = this.pairingHost.getOfferDisplayStatus(pairingId)
      if (isTerminalPairingPhase(before.state)) {
        // A new phone may still be retrying when the offer finished/canceled;
        // tell it the terminal status without replaying credentials.
        if (confirmOrderAny) return [toPairConfirmStatus(before)]
        this.pairingHost.getOfferStatus(pairingId) // preserves legacy error semantics
      }
      if (before.requireLocalSasConfirm === true && before.fastPairing !== true && before.localSasConfirmed !== true) {
        if (!confirmOrderAny) {
          // Old phone / old-order: keep A1 gate behavior and record a PC-visible hint.
          this.pairingHost.markLegacyPhoneBlocked(pairingId)
          throw new E2EError('pairing_sas_not_confirmed', { field: 'pairingId', rule: 'local_confirm' })
        }
        // New phone confirms first; allowed to wait for the PC.
        this.pairingHost.markPeerOrderAgnostic(pairingId)
      }
      const { sas: _sas } = this.pairingHost.handleDeviceConfirm(obj)
      const after = this.pairingHost.getOfferDisplayStatus(pairingId)
      if (after.requireLocalSasConfirm === true && after.fastPairing !== true && after.localSasConfirmed !== true) {
        return [toPairConfirmStatus(after)]
      }
      // Both sides have confirmed (or gate is off): finalize exactly once.
      this.pairingHost.confirmSas(pairingId)
      const finished = this.pairingHost.finish(pairingId)
      this.bridgeCommands.enqueue('device.register', {
        deviceId: finished.deviceId,
        relayTokenHash: finished.relayTokenHash,
        deviceName: finished.deviceName,
      })
      this.logger?.info('pairing completed')
      return [finished.envelope]
    }
    if (step === 'poll') {
      const result = this.pairingHost.handlePairPoll(obj)
      return result.policy === null ? [result.status] : [result.policy, result.status]
    }
    if (step === 'cancel') {
      return [this.pairingHost.handlePairCancel(obj)]
    }
    throw new E2EError('pairing_state', { field: 'step', rule: 'enum' })
  }

  private async processHandshakeFrame(obj: Record<string, unknown>): Promise<unknown[]> {
    if (obj.step !== 'device_hello') {
      throw new E2EError('handshake_state', { field: 'step', rule: 'expected_device_hello' })
    }
    const connId = obj.connId
    if (typeof connId !== 'string') {
      throw new E2EError('handshake_state', { field: 'connId', rule: 'type_string' })
    }
    const pending = this.pendingByConnId.get(connId)
    if (pending === undefined) {
      throw new E2EError('handshake_state', { field: 'connId', rule: 'unknown' })
    }
    if (obj.deviceId !== pending.deviceId) {
      this.pendingByConnId.delete(connId)
      this.pendingByDevice.delete(pending.deviceId)
      throw new E2EError('device_proof_invalid', { field: 'deviceId', rule: 'binding' })
    }
    const result = pending.host.onDeviceHello(obj as unknown as HsDeviceHello)
    this.pendingByConnId.delete(connId)
    this.pendingByDevice.delete(pending.deviceId)
    // Replace any previous channel for this device: new ephemeral keys, new kid.
    const replaced = this.sessions.get(result.device.deviceId)
    if (replaced !== undefined) this.epochStore?.retireKid(result.device.deviceId, replaced.recvKID)
    this.sessions.set(result.device.deviceId, result.channel)
    this.epochStore?.noteKid(result.device.deviceId, result.channel.recvKID)
    this.logger?.info('reconnect handshake completed')
    return [result.message as HsHostFinish]
  }

  private processControlFrame(obj: Record<string, unknown>): unknown[] {
    // Protocol control plane: strict {v:1,t:"ctrl",step,deviceId}.
    const frame = validateControlFrame(obj)
    if (frame.step === 'device_connected') {
      const hello: HsHostHello = this.startReconnect(frame.deviceId)
      return [hello]
    }
    this.dropDeviceState(frame.deviceId)
    return []
  }

  /** Start a fresh host-initiated reconnect handshake for a paired device. */
  startReconnect(deviceId: string): HsHostHello {
    this.devices.requireActive(deviceId)
    this.dropDeviceState(deviceId)
    const host = new ReconnectHost(this.identity, this.devices, {
      now: this.now,
      ephemeralKeyPairFactory: generateX25519KeyPair,
      // Device name changes require explicit user confirmation (fail-closed).
    })
    const hello = host.start()
    const entry: PendingReconnect = { deviceId, host }
    this.pendingByConnId.set(hello.connId, entry)
    this.pendingByDevice.set(deviceId, entry)
    return hello
  }

  private async processOuterEnvelope(obj: Record<string, unknown>): Promise<unknown> {
    const env = parseOuter(obj)
    if (!env.to.startsWith('d:')) {
      throw new E2EError('recipient_mismatch', { field: 'envelope.to', rule: 'device_handle' })
    }
    const deviceId = env.to.slice(2)
    // Device identity comes ONLY from the authenticated channel handle.
    this.devices.requireActive(deviceId)
    const session = this.sessions.get(deviceId)
    if (session === undefined) {
      throw new TransportFailure('gateway_restarted', 'session_absent')
    }
    if (session.recvKID !== env.kid) {
      // 0.2.7: a frame sealed under a retired (previous-generation) kid is a
      // restart/stale-session artifact — answer the phone invalidation code
      // (three-code guard resets) instead of kid_mismatch.
      if (this.epochStore?.isRetired(deviceId, env.kid) === true) {
        throw new TransportFailure('gateway_restarted', 'session_absent')
      }
      throw new E2EError('kid_mismatch', { field: 'envelope.kid', rule: 'expected_kid' })
    }
    const inner = session.decryptEnvelope(env, { expectedTo: env.to })
    if (inner.kind !== 'req') {
      return await this.encryptErrorResponse(session, env.to, inner.id, 'invalid_argument')
    }
    if (!this.processed.checkAndRemember(deviceId, inner.id)) {
      return await this.encryptErrorResponse(session, env.to, inner.id, 'conflict')
    }
    return await this.dispatchRequest(session, env.to, inner)
  }

  private async dispatchRequest(
    session: SessionChannel,
    to: string,
    request: InnerRequest,
  ): Promise<unknown> {
    let response: ProtocolInnerResponse
    try {
      const result = await this.dispatcher.handle(request, { deviceId: to.slice(2) })
      if (result.ok) {
        const validated = validateResult(request.method, result.result)
        response = {
          v: 1,
          id: request.id,
          kind: 'res',
          ok: true,
          result: validated,
          ts: Math.floor(this.now()),
        }
      } else {
        const code: WireErrorCode = isWireErrorCode(result.error.code) ? result.error.code : 'internal'
        // Only conflict may carry an instance-specific retryable (busy=true);
        // retryAfterMs is passed through only when it is a valid positive integer.
        const retryable = code === 'conflict' && result.error.retryable === true
          ? true
          : WIRE_ERROR_RETRYABLE[code]
        const retryAfterMs = typeof result.error.retryAfterMs === 'number'
          && Number.isSafeInteger(result.error.retryAfterMs)
          && result.error.retryAfterMs >= 1
          && result.error.retryAfterMs <= LIMITS.MAX_RETRY_AFTER_MS
          ? result.error.retryAfterMs
          : undefined
        response = {
          v: 1,
          id: request.id,
          kind: 'res',
          ok: false,
          // Safe contextual messages (invalid_argument: archived / pin_unsupported / unknown method)
          // are allow-listed by makeWireError; everything else falls back to the fixed catalogue.
          error: makeWireError(code, {
            retryable,
            ...(retryAfterMs === undefined ? {} : { retryAfterMs }),
            message: result.error.message,
          }),
          ts: Math.floor(this.now()),
        }
      }
    } catch (error) {
      this.logger?.warn(`transport dispatch failed (${error instanceof E2EError ? error.code : 'error'})`)
      response = {
        v: 1,
        id: request.id,
        kind: 'res',
        ok: false,
        error: makeWireError('internal'),
        ts: Math.floor(this.now()),
      }
    }
    try {
      validateInnerMessage(response)
    } catch (error) {
      this.logger?.warn(`transport response rejected schema (${error instanceof E2EError ? error.code : 'error'})`)
      response = {
        v: 1,
        id: request.id,
        kind: 'res',
        ok: false,
        error: makeWireError('internal'),
        ts: Math.floor(this.now()),
      }
    }
    try {
      return session.encryptInner(response, to).envelope
    } catch (error) {
      if (error instanceof E2EError && error.code === 'rekey_required') {
        // Drop the aged/exhausted channel so the device must re-handshake.
        const deviceId = to.slice(2)
        this.sessions.delete(deviceId)
        throw new TransportFailure('unauthenticated', 'rekey_required')
      }
      throw error
    }
  }

  private async encryptErrorResponse(
    session: SessionChannel,
    to: string,
    id: string,
    code: WireErrorCode,
  ): Promise<unknown> {
    const response: ProtocolInnerResponse = {
      v: 1,
      id,
      kind: 'res',
      ok: false,
      error: makeWireError(code),
      ts: Math.floor(this.now()),
    }
    try {
      return session.encryptInner(response, to).envelope
    } catch (error) {
      if (error instanceof E2EError && error.code === 'rekey_required') {
        this.sessions.delete(to.slice(2))
        throw new TransportFailure('unauthenticated', 'rekey_required')
      }
      throw error
    }
  }

  private toTransportError(index: number, error: unknown): TransportError {
    if (error instanceof TransportFailure) {
      return {
        index,
        code: error.code,
        message: WIRE_ERROR_MESSAGES[error.code],
        retryable: WIRE_ERROR_RETRYABLE[error.code],
        ...(error.reason === undefined ? {} : { reason: error.reason }),
      }
    }
    if (error instanceof E2EError) {
      const code = error.wireCode
      return {
        index,
        code,
        message: WIRE_ERROR_MESSAGES[code],
        retryable: WIRE_ERROR_RETRYABLE[code],
        reason: error.code,
      }
    }
    return {
      index,
      code: 'internal',
      message: WIRE_ERROR_MESSAGES.internal,
      retryable: WIRE_ERROR_RETRYABLE.internal,
      reason: 'internal',
    }
  }

  /** Test/diagnostic accessors (no key material). */
  activeSessionCount(): number {
    return this.sessions.size
  }

  hasSession(deviceId: string): boolean {
    return this.sessions.has(deviceId)
  }

  sessionKid(deviceId: string): string | undefined {
    return this.sessions.get(deviceId)?.recvKID
  }
}
