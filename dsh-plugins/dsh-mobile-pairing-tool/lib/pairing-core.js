/**
 * Core logic for the DSH Mobile pairing tool.
 *
 * Security boundary:
 * - Reads the local gateway instance/admin files only from the configured
 *   profile data directory (never from model-supplied arguments).
 * - The admin token stays in local variables; it is never written to logs,
 *   tool results, state files, or error messages.
 * - Only whitelisted, non-secret fields are returned to the model. The QR PNG
 *   itself necessarily contains the one-time pairing secret (that is what the
 *   phone scans), so it is written to a dedicated local directory and old
 *   files are removed whenever a new offer is produced.
 */
import path from 'node:path'
import os from 'node:os'
import { randomBytes } from 'node:crypto'
import { mkdir, readFile, readdir, rename, rm, writeFile } from 'node:fs/promises'
import QRCode from 'qrcode'

export const TOOL_NAME = 'dsh_mobile_pairing'
export const DEFAULT_RELAY = 'wss://gz.trae.show/dsh-mobile'
export const DEFAULT_PROFILE_ID = 'desktop'

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
const QR_FILE_RE = /^dsh-mobile-pairing-.*\.png$/
const QR_TMP_RE = /^\.dsh-mobile-pairing-.*\.tmp$/

/** Expected error types (ordinary tool outcomes, never thrown to the caller). */
class PairingFailure extends Error {
  constructor(code, message) {
    super(message)
    this.name = 'PairingFailure'
    this.code = code
  }
}

/** Error returned by the loopback gateway admin API (still secret-free). */
class GatewayApiError extends PairingFailure {
  constructor(code, message, status, remoteCode) {
    super(code, message)
    this.name = 'GatewayApiError'
    this.status = status
    this.remoteCode = remoteCode
  }
}

function nonEmptyString(value) {
  return typeof value === 'string' && value.trim() !== ''
}

function clampInt(value, fallback, min, max) {
  if (!Number.isInteger(value)) return fallback
  return Math.min(max, Math.max(min, value))
}

/** Resolve plugin configuration. Values come from profile config/env only. */
export function resolvePluginConfig(config = {}, env = process.env) {
  const safeConfig = config !== null && typeof config === 'object' ? config : {}
  const localAppData = nonEmptyString(env.LOCALAPPDATA)
    ? env.LOCALAPPDATA
    : process.platform === 'win32'
      ? path.join(os.homedir(), 'AppData', 'Local')
      : path.join(os.homedir(), '.local', 'share')
  const dataDir = nonEmptyString(safeConfig.dataDir)
    ? path.resolve(safeConfig.dataDir)
    : nonEmptyString(env.DSH_MOBILE_GATEWAY_DATA_DIR)
      ? path.resolve(env.DSH_MOBILE_GATEWAY_DATA_DIR)
      : path.join(localAppData, 'dsh-mobile-gateway')
  const profileId = nonEmptyString(safeConfig.profileId) ? safeConfig.profileId : DEFAULT_PROFILE_ID
  const qrDir = nonEmptyString(safeConfig.qrDir) ? path.resolve(safeConfig.qrDir) : path.join(dataDir, 'pairing-qr')
  return {
    dataDir,
    profileId,
    instanceFile: nonEmptyString(safeConfig.instanceFile)
      ? path.resolve(safeConfig.instanceFile)
      : path.join(dataDir, 'instances', `${profileId}.json`),
    adminTokenFile: nonEmptyString(safeConfig.adminTokenFile)
      ? path.resolve(safeConfig.adminTokenFile)
      : path.join(dataDir, 'admin', `${profileId}.json`),
    qrDir,
    stateFile: nonEmptyString(safeConfig.stateFile)
      ? path.resolve(safeConfig.stateFile)
      : path.join(qrDir, 'state.json'),
    relay: nonEmptyString(safeConfig.relay) ? safeConfig.relay : DEFAULT_RELAY,
    requestTimeoutMs: clampInt(safeConfig.requestTimeoutMs, 5000, 500, 30000),
  }
}

/** Build the documented failure result shape. */
export function failureResult(code, message, warnings = []) {
  return {
    ok: false,
    action: null,
    mode: null,
    apiVersion: null,
    qrImagePath: '',
    qrMarkdown: '',
    expiresAt: null,
    expiresInSec: null,
    code: null,
    pin: null,
    pairingId: null,
    cardUrl: '',
    cardExpiresAt: null,
    cardExpiresInSec: null,
    instructions: [],
    warnings: [...warnings],
    error: { code, message },
  }
}

async function readJsonFile(file, onMissing, onInvalid) {
  let raw
  try {
    raw = await readFile(file, 'utf8')
  } catch (error) {
    if (error?.code === 'ENOENT') throw new PairingFailure(...onMissing)
    throw new PairingFailure(...onInvalid)
  }
  try {
    return JSON.parse(raw)
  } catch {
    throw new PairingFailure(...onInvalid)
  }
}

async function loadGateway(cfg) {
  const inst = await readJsonFile(
    cfg.instanceFile,
    ['gateway_unavailable', 'DSH Mobile 网关未在本机运行（未找到网关实例文件）。请确认 DSH 已加载 DSH Mobile 网关插件并已启动，然后重试。'],
    ['gateway_instance_unreadable', '无法读取 DSH Mobile 网关实例信息。请确认 DSH 正在正常运行后重试。'],
  )
  if (!inst || typeof inst !== 'object' || inst.v !== 1) {
    throw new PairingFailure('gateway_instance_invalid', 'DSH Mobile 网关实例信息无效。请重启 DSH 后重试。')
  }
  if (inst.host !== '127.0.0.1' || !Number.isInteger(inst.port) || inst.port < 1 || inst.port > 65535) {
    throw new PairingFailure('gateway_instance_invalid', 'DSH Mobile 网关实例信息无效（不是本机回环地址）。请重启 DSH 后重试。')
  }
  if (inst.pid !== process.pid) {
    throw new PairingFailure('gateway_not_current_host', 'DSH Mobile 网关实例不属于当前 DSH 进程（可能正在重启或残留旧实例）。请重启 DSH 后重试。')
  }
  if (!nonEmptyString(inst.bridgeToken)) {
    throw new PairingFailure('gateway_instance_invalid', 'DSH Mobile 网关实例信息不完整。请重启 DSH 后重试。')
  }

  const admin = await readJsonFile(
    cfg.adminTokenFile,
    ['gateway_admin_unavailable', '无法读取本机网关管理凭据（管理凭据文件不存在）。请确认网关与 DSH 以同一用户运行，必要时重启 DSH。'],
    ['gateway_admin_unavailable', '无法读取本机网关管理凭据（文件内容无效）。请确认网关与 DSH 以同一用户运行，必要时重启 DSH。'],
  )
  if (!admin || typeof admin !== 'object' || admin.pid !== inst.pid || !nonEmptyString(admin.token)) {
    throw new PairingFailure('gateway_admin_unavailable', '本机网关管理凭据与当前实例不匹配。请重启 DSH 后重试。')
  }
  return { port: inst.port, pid: inst.pid, adminToken: admin.token }
}

async function postManage(cfg, gateway, endpoint, body, signal) {
  const url = `http://127.0.0.1:${gateway.port}/dsh-mobile/v1/manage/pairing/${endpoint}`
  const signals = [AbortSignal.timeout(cfg.requestTimeoutMs)]
  if (signal) signals.push(signal)
  const combined = signals.length > 1 ? AbortSignal.any(signals) : signals[0]
  let res
  try {
    res = await fetch(url, {
      method: 'POST',
      headers: {
        authorization: `Bearer ${gateway.adminToken}`,
        'content-type': 'application/json',
        'cache-control': 'no-store',
      },
      body: JSON.stringify(body),
      signal: combined,
      redirect: 'error',
    })
  } catch (error) {
    if (signal?.aborted) throw new PairingFailure('cancelled', '配对操作已取消。')
    if (error?.name === 'TimeoutError') {
      throw new PairingFailure('gateway_timeout', '调用本机 DSH Mobile 网关超时。请确认 DSH 正常运行后重试。')
    }
    throw new PairingFailure('gateway_unreachable', '无法连接本机 DSH Mobile 网关（连接被拒绝）。请确认 DSH 正在运行且网关已加载。')
  }

  let text = ''
  try {
    text = await res.text()
  } catch {
    if (signal?.aborted) throw new PairingFailure('cancelled', '配对操作已取消。')
    throw new PairingFailure('gateway_bad_response', '本机网关返回了无法读取的响应。请稍后重试。')
  }
  let json
  try {
    json = text === '' ? undefined : JSON.parse(text)
  } catch {
    json = undefined
  }
  const remoteCode = typeof json?.error?.code === 'string' ? json.error.code : undefined

  if (res.ok) {
    if (!json || typeof json !== 'object') {
      throw new PairingFailure('gateway_bad_response', '本机网关返回了无效的配对响应。请稍后重试或重启 DSH。')
    }
    return json
  }
  if (res.status === 401 || res.status === 403) {
    throw new GatewayApiError('gateway_auth_failed', '本机网关管理凭据校验失败。请重启 DSH 以刷新网关实例后重试。', res.status, remoteCode)
  }
  if (res.status === 429) {
    throw new GatewayApiError('gateway_rate_limited', '生成配对邀请过于频繁，请稍等片刻再试。', res.status, remoteCode)
  }
  if (remoteCode === 'pairing_busy') {
    throw new GatewayApiError('pairing_busy', '已有进行中的配对邀请（一次只允许一个）。请等待其过期，或重新发起生成以替代旧邀请后重试。', res.status, remoteCode)
  }
  if (remoteCode === 'pairing_gone') {
    throw new GatewayApiError('pairing_gone', '该配对邀请已过期、已完成或被新邀请替代，请重新生成二维码。', res.status, remoteCode)
  }
  if (remoteCode === 'pairing_not_ready' || remoteCode === 'pairing_sas_not_ready') {
    throw new GatewayApiError('pairing_not_ready', '手机尚未完成握手，6 位 SAS 还未生成；请先让手机扫码并停留在配对页，再刷新本机核对卡片。', res.status, remoteCode)
  }
  if (remoteCode === 'sas_mismatch') {
    throw new GatewayApiError('sas_mismatch', 'SAS 安全码不一致，请重新核对后再确认；如持续不一致请取消并重新生成二维码。', res.status, remoteCode)
  }
  if (remoteCode === 'pairing_local_confirm_disabled') {
    throw new GatewayApiError('local_confirm_disabled', '该配对邀请未启用本机确认门，请重新向助手发起“我要连接手机”以启用本机核对卡片。', res.status, remoteCode)
  }
  if (remoteCode === 'not_found') {
    throw new GatewayApiError('pairing_not_found', '未找到该配对邀请（可能已过期或 DSH 已重启）。请重新向助手发起“我要连接手机”。', res.status, remoteCode)
  }
  throw new GatewayApiError(
    'gateway_error',
    `本机 DSH Mobile 网关操作失败（HTTP ${res.status}）。请稍后重试，或重启 DSH 后再试。`,
    res.status,
    remoteCode,
  )
}

function normalizeV1(raw, warnings) {
  const candidate = raw && typeof raw === 'object' && raw.v === 1
    ? raw
    : raw && typeof raw === 'object' && raw.qr && typeof raw.qr === 'object' && raw.qr.v === 1
      ? raw.qr
      : null
  if (!candidate) {
    throw new PairingFailure('gateway_bad_response', '本机网关返回的二维码邀请格式无效（v1）。请稍后重试或重启 DSH。')
  }
  const { relay, pid, offer, hostPub, hostFp, exp } = candidate
  if (
    !nonEmptyString(relay) || !nonEmptyString(pid) || !nonEmptyString(offer)
    || !nonEmptyString(hostPub) || !nonEmptyString(hostFp)
    || typeof exp !== 'number' || !Number.isFinite(exp) || exp <= 0
  ) {
    throw new PairingFailure('gateway_bad_response', '本机网关返回的二维码邀请缺少必要字段。请稍后重试或重启 DSH。')
  }
  // Canonical v1 payload; no extra fields from the response are carried into the QR.
  // `requireLocalSasConfirm` is part of the invite protocol (only written when true),
  // so the phone-side confirm gate survives the v1 fallback rebuild.
  const payload = {
    v: 1, relay, pid, offer, hostPub, hostFp, exp: Math.floor(exp),
    ...(candidate.requireLocalSasConfirm === true ? { requireLocalSasConfirm: true } : {}),
  }
  return {
    apiVersion: 1,
    mode: 'qr',
    qrText: JSON.stringify(payload),
    expiresAt: Math.floor(exp),
    pairingId: pid,
    code: null,
    pin: null,
    warnings: [...warnings],
  }
}

function normalizeV2(raw, warnings) {
  if (!raw || typeof raw !== 'object') {
    throw new PairingFailure('gateway_bad_response', '本机网关返回的 8 位口令邀请格式无效。请稍后重试。')
  }
  let parsed = null
  let qrText = typeof raw.qrText === 'string' && raw.qrText !== '' ? raw.qrText : null
  if (qrText !== null) {
    try {
      parsed = JSON.parse(qrText)
    } catch {
      parsed = null
    }
  }
  if (!parsed && raw.qr && typeof raw.qr === 'object') {
    parsed = raw.qr
  }
  if (!parsed && raw.v === 2) parsed = raw
  if (!parsed || typeof parsed !== 'object' || parsed.v !== 2) {
    throw new PairingFailure('gateway_bad_response', '本机网关返回的 8 位口令邀请格式无效（v2）。请稍后重试。')
  }
  if (qrText === null) qrText = JSON.stringify(parsed)

  let expRaw = typeof raw.expiresAt === 'number' ? raw.expiresAt : parsed.exp
  if (typeof expRaw !== 'number' || !Number.isFinite(expRaw) || expRaw <= 0) {
    throw new PairingFailure('gateway_bad_response', '本机网关返回的 8 位口令邀请缺少有效期。请稍后重试。')
  }
  // Spec says Unix seconds; tolerate accidental millisecond timestamps without changing semantics.
  if (expRaw > 1e12) expRaw = Math.floor(expRaw / 1000)

  const codeSource = typeof raw.code === 'string' ? raw.code : typeof parsed.code === 'string' ? parsed.code : null
  let pin = null
  if (codeSource !== null && codeSource !== '') {
    const digits = codeSource.replace(/[\s-]/g, '')
    if (!/^\d{8}$/.test(digits)) {
      throw new PairingFailure('gateway_bad_response', '本机网关返回的 8 位口令格式无效。请稍后重试。')
    }
    pin = digits
  }
  const pairingId = nonEmptyString(raw.pairingId)
    ? raw.pairingId
    : nonEmptyString(parsed.pid)
      ? parsed.pid
      : null
  return {
    apiVersion: 2,
    mode: 'pake',
    qrText,
    expiresAt: Math.floor(expRaw),
    pairingId,
    code: pin === null ? null : `${pin.slice(0, 4)} ${pin.slice(4)}`,
    pin,
    embedCode: raw.embedCode !== false,
    warnings: [...warnings],
  }
}

async function requestOffer(cfg, gateway, { mode, replace, signal }) {
  const warnings = []
  let gateSupported = true
  const pinUnavailable = (error) => (error.status === 400 && error.remoteCode === 'pairing_pin_unavailable')
    || error.status === 404
    || error.status === 405
  const legacyBody = (error) => error.status === 400 && error.remoteCode === 'invalid_argument'

  if (mode !== 'qr') {
    try {
      const raw = await postManage(cfg, gateway, 'pin', { mode: 'pake', replace, requireLocalSasConfirm: true }, signal)
      return { ...normalizeV2(raw, warnings), gateSupported }
    } catch (error) {
      if (!(error instanceof GatewayApiError)) throw error
      if (legacyBody(error)) {
        // Older gateway rejects the unknown opt-in field: retry without the gate.
        gateSupported = false
        warnings.push('当前 DSH Mobile 网关尚未支持本机确认门，已按旧版自动确认流程生成邀请（请在可信环境使用）。')
        try {
          const raw = await postManage(cfg, gateway, 'pin', { mode: 'pake', replace }, signal)
          return { ...normalizeV2(raw, warnings), gateSupported }
        } catch (retryError) {
          if (!(retryError instanceof GatewayApiError) || !pinUnavailable(retryError)) throw retryError
        }
      } else if (!pinUnavailable(error)) {
        throw error
      }
      warnings.push('当前 DSH Mobile 网关尚未支持 8 位口令配对（v2），已自动使用现有二维码配对（v1）。')
    }
  }
  let raw
  try {
    raw = await postManage(
      cfg,
      gateway,
      'offer',
      gateSupported ? { relay: cfg.relay, requireLocalSasConfirm: true } : { relay: cfg.relay },
      signal,
    )
  } catch (error) {
    if (gateSupported && error instanceof GatewayApiError && legacyBody(error)) {
      gateSupported = false
      warnings.push('当前 DSH Mobile 网关尚未支持本机确认门，已按旧版自动确认流程生成邀请（请在可信环境使用）。')
      raw = await postManage(cfg, gateway, 'offer', { relay: cfg.relay }, signal)
    } else {
      throw error
    }
  }
  return { ...normalizeV1(raw, warnings), gateSupported }
}

/** Ask the gateway for a one-time local card URL (never carries the SAS in tool output). */
async function requestDisplayTicket(cfg, gateway, pairingId, signal) {
  let raw
  try {
    raw = await postManage(cfg, gateway, 'display-ticket', { pairingId }, signal)
  } catch (error) {
    if (error instanceof GatewayApiError && (error.status === 404 || error.status === 405)) return null
    throw error
  }
  if (!raw || typeof raw !== 'object' || !nonEmptyString(raw.ticket) || typeof raw.expiresAt !== 'number') {
    throw new PairingFailure('gateway_bad_response', '本机网关返回的本机核对卡片信息无效。请稍后重试或重启 DSH。')
  }
  let cardUrl = nonEmptyString(raw.cardUrl) ? raw.cardUrl : ''
  if (cardUrl === '' && nonEmptyString(raw.cardPath) && raw.cardPath.startsWith('/')) {
    cardUrl = `http://127.0.0.1:${gateway.port}${raw.cardPath}`
  }
  if (cardUrl === '' || !/^http:\/\/127\.0\.0\.1:\d+\//.test(cardUrl)) {
    throw new PairingFailure('gateway_bad_response', '本机网关返回的本机核对卡片地址无效。请稍后重试或重启 DSH。')
  }
  return {
    ticket: raw.ticket,
    expiresAt: Math.floor(raw.expiresAt),
    cardUrl,
    confirmOrder: raw.confirmOrder === 'any' ? 'any' : null,
  }
}

function markdownImage(alt, filePath) {
  const posix = filePath.replace(/\\/g, '/')
  const needsAngle = /[\s()<>]/.test(posix)
  const dest = needsAngle ? `<${posix.replace(/>/g, '%3E')}>` : posix
  return `![${alt}](${dest})`
}

// 新网关/通用快速配对说明：ON 自动确认 SAS；OFF 手工；电脑端是否仍需本机确认按版本行为说明。
// 仅用于新网关顺序无关分支与通用说明/技能/README；旧网关/无 confirmOrder 回退分支不得写入本段（不承诺快速配对/任一顺序）。
const FAST_PAIR_COPY = '手机设置里若已开启「快速配对（自动确认 SAS）」：手机端会自动确认 SAS（无需手工核对/点击）；未开启：需在手机端手工核对 SAS 并点“一致，确认配对”。电脑端是否仍需确认（本机确认卡门）按当前版本行为说明；快速配对开启时应免手机手工 SAS。'
const FAST_PAIR_COPY_DESC = '手机设置里若已开启「快速配对（自动确认 SAS）」：手机端会自动确认 SAS（无需手工核对/点击）；未开启：需在手机端手工核对 SAS 并点“一致，确认配对”。电脑端是否仍需确认（本机确认卡门）按当前版本行为说明；快速配对开启时应免手机手工 SAS；旧版/旧网关请按页面提示操作或升级。'

function buildCardInstructions(cardExpiresInSec, orderAny) {
  const seconds = Math.max(0, Math.floor(cardExpiresInSec))
  if (orderAny === true) {
    return [
      '在电脑浏览器打开上方一次性核对卡片（卡片显示 6 位 SAS、PC 指纹与配对 ID；SAS 只在卡片页面显示，不进入对话记录）。',
      '核对卡片上的 6 位 SAS 与手机配对页显示的 SAS 完全一致，并核对 PC 指纹。',
      '电脑端本机核对卡片与手机端任一先确认均可；两端都核对 SAS 一致后各点“一致，确认配对”，先确认的一端等待另一端。',
      '若手机端为旧版，请按手机端页面提示确认，或升级手机端。',
      FAST_PAIR_COPY,
      `卡片链接约 ${seconds} 秒内有效且只能成功读取一次；过期请让助手重新打开本机核对卡片。`,
    ]
  }
  return [
    '在电脑浏览器打开上方一次性核对卡片（卡片显示 6 位 SAS、PC 指纹与配对 ID；SAS 只在卡片页面显示，不进入对话记录）。',
    '核对卡片上的 6 位 SAS 与手机配对页显示的 SAS 完全一致，并核对 PC 指纹。',
    '按卡片页面与手机端页面提示操作；若手机端为旧版，请按手机端页面提示操作或升级手机端。',
    `卡片链接约 ${seconds} 秒内有效且只能成功读取一次；过期请让助手重新打开本机核对卡片。`,
  ]
}

function buildInstructions(offer, expiresInSec, gateSupported, cardReady, orderAny) {
  const seconds = Math.max(0, Math.floor(expiresInSec))
  const minutes = Math.max(1, Math.round(seconds / 60))
  const tail = [
    `本次配对邀请有效期约 ${seconds} 秒（约 ${minutes} 分钟），仅可使用一次；过期或配对失败请重新向助手说“我要连接手机”，生成新的二维码。`,
    '二维码与口令属于一次性配对秘密，请勿转发、截图分享或发给他人。',
  ]
  const gated = gateSupported === true
  const any = orderAny === true
  const cardStep = cardReady
    ? (any
      ? '电脑端本机核对卡片与手机端任一先确认均可；两端都核对 SAS 一致后各点“一致，确认配对”，先确认的一端等待另一端。若手机端为旧版，请按手机端页面提示确认，或升级手机端。'
      : '在电脑端打开本机核对卡片，按卡片页面与手机端页面提示操作；若手机端或电脑端为旧版，请按页面提示操作或升级。')
    : '请对助手说“打开本机核对卡片”，按页面提示操作；若手机端或电脑端为旧版，请按页面提示操作或升级。'
  if (offer.mode === 'pake') {
    const steps = [
      '打开手机上的 DSH Mobile，进入「配对」页。',
      '点击「扫二维码」扫描上方二维码（也可粘贴邀请 JSON）。',
      offer.pin
        ? '若扫码后未自动填入，请输入上方 8 位口令（空格与连字符可忽略）。'
        : '按手机页面提示输入 8 位口令。',
      gated ? cardStep : '核对 6 位 SAS 安全码一致后在手机上确认配对（本网关为旧版自动确认流程，请在可信环境使用）。',
      ...(gated && any ? [FAST_PAIR_COPY] : []),
    ]
    return [...steps, ...tail]
  }
  const steps = [
    '打开手机上的 DSH Mobile，进入「配对」页。',
    '使用配对页的「扫二维码」扫描上方二维码；若当前手机版本只提供输入框，请升级到支持扫码的版本（旧版需粘贴二维码中的邀请 JSON）。',
    gated ? cardStep : '核对 6 位 SAS 安全码一致后在手机上确认配对（本网关为旧版自动确认流程，请在可信环境使用）。',
    ...(gated && any ? [FAST_PAIR_COPY] : []),
  ]
  return [...steps, ...tail]
}

async function removeOldQrFiles(qrDir, keepName) {
  let removed = 0
  let failed = 0
  let entries = []
  try {
    entries = await readdir(qrDir, { withFileTypes: true })
  } catch {
    return { removed, failed: 1 }
  }
  for (const entry of entries) {
    if (!entry.isFile()) continue
    const isOldQr = QR_FILE_RE.test(entry.name) && entry.name !== keepName
    const isTemp = QR_TMP_RE.test(entry.name)
    if (!isOldQr && !isTemp) continue
    try {
      await rm(path.join(qrDir, entry.name), { force: true })
      removed += 1
    } catch {
      failed += 1
    }
  }
  return { removed, failed }
}

async function writeStateFile(file, state) {
  const tmp = `${file}.${process.pid}.${randomBytes(4).toString('hex')}.tmp`
  try {
    await writeFile(tmp, `${JSON.stringify(state)}\n`, { encoding: 'utf8', mode: 0o600 })
    await rename(tmp, file)
  } catch (error) {
    await rm(tmp, { force: true }).catch(() => undefined)
    throw error
  }
}

const RESULT_FIELDS = [
  'ok', 'action', 'mode', 'apiVersion', 'qrImagePath', 'qrMarkdown', 'expiresAt', 'expiresInSec',
  'code', 'pin', 'pairingId', 'cardUrl', 'cardExpiresAt', 'cardExpiresInSec', 'instructions', 'warnings', 'error',
]

function successResult(fields) {
  const base = failureResult('unknown', '')
  const merged = { ...base, ok: true, error: null, ...fields }
  const out = {}
  for (const key of RESULT_FIELDS) out[key] = merged[key]
  return out
}

/**
 * Create the stateful pairing service used by the plugin (one per Host process).
 * Calls are serialized so concurrent tool invocations cannot race on the
 * "one active offer" invariant.
 */
export function createPairingService(rawConfig = {}, deps = {}) {
  const cfg = resolvePluginConfig(rawConfig, deps.env ?? process.env)
  const now = typeof deps.now === 'function' ? deps.now : () => Date.now()
  let queue = Promise.resolve()

  async function generateOnce(args = {}, exec = {}) {
    const mode = args?.mode === 'qr' ? 'qr' : 'auto'
    try {
      const gateway = await loadGateway(cfg)
      const offer = await requestOffer(cfg, gateway, { mode, replace: true, signal: exec?.signal })
      const nowMs = now()
      const expiresInSec = Math.max(0, Math.floor(offer.expiresAt - Math.floor(nowMs / 1000)))
      if (expiresInSec <= 0) {
        throw new PairingFailure('offer_expired', '网关返回的配对邀请已过期。请重新发起生成。')
      }

      const width = Buffer.byteLength(offer.qrText, 'utf8') <= 300 ? 320 : 384
      const png = await QRCode.toBuffer(offer.qrText, {
        type: 'png',
        errorCorrectionLevel: 'M',
        margin: 2,
        width,
      })
      if (!Buffer.isBuffer(png) || png.length < 9 || !png.subarray(0, 8).equals(PNG_SIGNATURE)) {
        throw new PairingFailure('qr_generation_failed', '二维码图片生成失败。请稍后重试。')
      }

      await mkdir(cfg.qrDir, { recursive: true, mode: 0o700 })
      const stamp = new Date(nowMs).toISOString().replace(/[-:.TZ]/g, '').slice(0, 14)
      const fileName = `dsh-mobile-pairing-${stamp}-${randomBytes(4).toString('hex')}.png`
      const finalPath = path.join(cfg.qrDir, fileName)
      const tmpPath = path.join(cfg.qrDir, `.dsh-mobile-pairing-${stamp}-${randomBytes(4).toString('hex')}.tmp`)
      try {
        await writeFile(tmpPath, png, { mode: 0o600 })
        await rename(tmpPath, finalPath)
      } catch {
        await rm(tmpPath, { force: true }).catch(() => undefined)
        throw new PairingFailure('qr_write_failed', '无法写入二维码图片文件。请检查本机网关数据目录的写入权限后重试。')
      }

      const warnings = [...offer.warnings]
      let card = null
      if (offer.gateSupported === true && offer.pairingId) {
        try {
          card = await requestDisplayTicket(cfg, gateway, offer.pairingId, exec?.signal)
          if (card === null) {
            warnings.push('当前网关未提供本机核对卡片接口；请确认网关与 APP 均为启用本机确认门的版本。')
          }
        } catch (error) {
          if (error instanceof PairingFailure) throw error
          throw new PairingFailure('gateway_bad_response', '本机核对卡片创建失败。请稍后重试或重启 DSH。')
        }
      }
      const cardExpiresInSec = card === null
        ? null
        : Math.max(0, Math.floor(card.expiresAt - Math.floor(nowMs / 1000)))
      const cleanup = await removeOldQrFiles(cfg.qrDir, fileName)
      if (cleanup.failed > 0) {
        warnings.push('旧二维码文件未能全部清理；旧邀请在网关侧到期/被替代后即失效，请勿继续使用旧二维码。')
      }
      try {
        await writeStateFile(cfg.stateFile, {
          v: 1,
          qrFile: fileName,
          expiresAt: offer.expiresAt,
          updatedAt: new Date(nowMs).toISOString(),
        })
      } catch {
        warnings.push('未能记录最新二维码状态文件（不影响本次配对）；旧二维码已在本地删除。')
      }

      const instructions = buildInstructions(
        offer,
        expiresInSec,
        offer.gateSupported === true,
        card !== null,
        card?.confirmOrder === 'any',
      )
      return successResult({
        ok: true,
        action: 'generate',
        mode: offer.mode,
        apiVersion: offer.apiVersion,
        qrImagePath: finalPath,
        qrMarkdown: markdownImage('DSH 手机配对二维码', finalPath),
        expiresAt: offer.expiresAt,
        expiresInSec,
        code: offer.code,
        pin: offer.pin,
        pairingId: offer.pairingId,
        cardUrl: card === null ? '' : card.cardUrl,
        cardExpiresAt: card === null ? null : card.expiresAt,
        cardExpiresInSec,
        instructions,
        warnings,
        error: null,
      })
    } catch (error) {
      if (error instanceof PairingFailure) return failureResult(error.code, error.message)
      if (error?.name === 'AbortError' || exec?.signal?.aborted) {
        return failureResult('cancelled', '配对操作已取消。')
      }
      // Never surface raw exception text: it may contain local paths/credentials from lower layers.
      return failureResult('internal_error', '生成配对二维码时发生内部错误。请重试；若持续失败请重启 DSH。')
    }
  }

  async function cardOnce(args = {}, exec = {}) {
    const pairingId = typeof args?.pairingId === 'string' ? args.pairingId.trim() : ''
    if (!/^[A-Za-z0-9_-]{4,128}$/.test(pairingId)) {
      return failureResult('pairing_id_required', '请提供有效的 pairingId（配对邀请结果中的 pairingId）。')
    }
    try {
      const gateway = await loadGateway(cfg)
      const ticket = await requestDisplayTicket(cfg, gateway, pairingId, exec?.signal)
      if (ticket === null) {
        return failureResult('card_unavailable', '当前 DSH Mobile 网关未提供本机核对卡片接口。请确认 DSH 已加载 0.2.4 及以上网关后重试。')
      }
      const nowSec = Math.floor(now() / 1000)
      const expiresInSec = Math.max(0, Math.floor(ticket.expiresAt - nowSec))
      if (expiresInSec <= 0) {
        return failureResult('card_expired', '本机核对卡片已过期，请重新打开；若配对邀请也已过期，请重新生成二维码。')
      }
      return successResult({
        ok: true,
        action: 'card',
        pairingId,
        cardUrl: ticket.cardUrl,
        cardExpiresAt: ticket.expiresAt,
        cardExpiresInSec: expiresInSec,
        instructions: buildCardInstructions(expiresInSec, ticket.confirmOrder === 'any'),
        warnings: [],
        error: null,
      })
    } catch (error) {
      if (error instanceof PairingFailure) return failureResult(error.code, error.message)
      if (error?.name === 'AbortError' || exec?.signal?.aborted) {
        return failureResult('cancelled', '配对操作已取消。')
      }
      return failureResult('internal_error', '创建本机核对卡片时发生内部错误。请重试；若持续失败请重启 DSH。')
    }
  }

  function enqueue(fn) {
    const run = queue.then(fn)
    queue = run.then(() => undefined, () => undefined)
    return run
  }

  function generate(args, exec) {
    return enqueue(() => generateOnce(args, exec))
  }

  function card(args, exec) {
    return enqueue(() => cardOnce(args, exec))
  }

  return { config: cfg, generate, card }
}

/** Tool description shown to the model; trigger keywords are intentional. */
export const TOOL_DESCRIPTION = [
  '生成 DSH Mobile 手机配对二维码（本机 PNG 文件）并给出手机配对操作说明。',
  '当用户说“我要连接手机”“让手机连接我”“手机连电脑”“手机连过来”“连手机”“配对手机”“手机配对”“用手机连一下”“扫二维码配对”等任何表达想把手机连接到这台电脑/DSH 时，立即调用本工具；不要先追问，也不要用文字代替二维码。',
  '工具每次生成一个新的、一次性且限时的配对邀请（默认 300 秒；新邀请替代旧邀请并删除旧二维码图片）；若网关支持 v2 会同时返回 8 位口令，否则返回兼容的 v1 二维码。',
  '调用成功后，最终回复必须原样包含工具返回的 qrMarkdown（独占一行，绝对路径保持不变），并附 8 位口令（若有）、有效期、本机核对卡片 URL（若有）与手机操作步骤；不要只给路径，不要编造二维码或路径。',
  '本机确认门流程：电脑端本机核对卡片与手机端任一先确认均可；两端都核对 SAS 与 PC 指纹一致后各点“一致，确认配对”，先确认的一端等待另一端。打开工具返回的一次性本机核对卡片（action=card 可重新获取卡片链接），SAS 只在卡片页面显示，不要在对话中索要或输出 SAS。若手机或电脑为旧版，按页面提示操作或升级。',
  '快速配对说明：' + FAST_PAIR_COPY_DESC,
  '失败时把中文原因与处理建议告诉用户；不要输出任何管理令牌、私钥或完整邀请原始 JSON。',
].join('')

export const TOOL_PARAMETERS = {
  type: 'object',
  properties: {
    action: {
      type: 'string',
      enum: ['generate', 'card'],
      description: 'generate（默认）：生成一次配对邀请（二维码/口令）与一次性本机核对卡片；card：为指定 pairingId 重新获取一次性本机核对卡片链接（卡片过期或需要重新打开时用）。',
    },
    mode: {
      type: 'string',
      enum: ['auto', 'qr'],
      description: 'action=generate 时生效。auto（默认）：优先请求 v2 二维码+8 位口令邀请，网关不支持时自动回退 v1 二维码；qr：仅生成 v1 二维码邀请。',
    },
    pairingId: {
      type: 'string',
      description: 'action=card 时必填：配对邀请结果中的 pairingId；不接受其他参数。',
    },
  },
  additionalProperties: false,
}

const nullableString = { oneOf: [{ type: 'string' }, { type: 'null' }] }

export const TOOL_OUTPUT_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: RESULT_FIELDS,
  properties: {
    ok: { type: 'boolean' },
    action: { oneOf: [{ type: 'string', enum: ['generate', 'card'] }, { type: 'null' }] },
    mode: { oneOf: [{ type: 'string', enum: ['qr', 'pake'] }, { type: 'null' }] },
    apiVersion: { oneOf: [{ type: 'integer', enum: [1, 2] }, { type: 'null' }] },
    qrImagePath: { type: 'string' },
    qrMarkdown: { type: 'string' },
    expiresAt: { oneOf: [{ type: 'integer' }, { type: 'null' }] },
    expiresInSec: { oneOf: [{ type: 'integer' }, { type: 'null' }] },
    code: nullableString,
    pin: nullableString,
    pairingId: nullableString,
    cardUrl: { type: 'string' },
    cardExpiresAt: { oneOf: [{ type: 'integer' }, { type: 'null' }] },
    cardExpiresInSec: { oneOf: [{ type: 'integer' }, { type: 'null' }] },
    instructions: { type: 'array', items: { type: 'string' } },
    warnings: { type: 'array', items: { type: 'string' } },
    error: {
      oneOf: [
        { type: 'null' },
        {
          type: 'object',
          additionalProperties: false,
          required: ['code', 'message'],
          properties: { code: { type: 'string' }, message: { type: 'string' } },
        },
      ],
    },
  },
}

/**
 * Render the canonical value into the text the model reads. The model must
 * repeat the qrMarkdown line verbatim in its final reply so the DSH Web UI
 * renders the absolute-path image.
 */
export function renderToolResult(value) {
  if (!value || value.ok !== true) {
    const code = value?.error?.code ?? 'unknown'
    const message = value?.error?.message ?? '未知错误'
    return [{
      type: 'text',
      text: `配对邀请生成失败（${code}）：${message}\n请直接用中文向用户说明原因与处理建议；不要编造二维码、图片路径或配对信息。`,
    }]
  }
  const lines = []
  if (value.action === 'card') {
    lines.push(`本机核对卡片已生成（约 ${value.cardExpiresInSec} 秒内有效，仅能成功读取一次，SAS 只在卡片页面显示）。`)
    lines.push('')
    lines.push(`卡片链接（一次性）：${value.cardUrl}`)
    lines.push('')
    lines.push('操作步骤：')
    value.instructions.forEach((step, index) => lines.push(`${index + 1}. ${step}`))
    lines.push('')
    lines.push('请把卡片链接与操作步骤回复给用户；不要在对话中输出 SAS、令牌、私钥或邀请原始 JSON。')
    return [{ type: 'text', text: lines.join('\n') }]
  }
  lines.push(`配对邀请已生成（有效期约 ${value.expiresInSec} 秒，仅一次有效）。`)
  lines.push('')
  lines.push('【最终回复必须原样包含下面这一行图片 Markdown：独占一行，使用绝对路径，不要改写或省略】')
  lines.push(value.qrMarkdown)
  lines.push('')
  if (value.code) lines.push(`8 位口令：${value.code}`)
  if (value.cardUrl) {
    lines.push(`一次性本机核对卡片（SAS 只在卡片页面显示，勿在对话中输出 SAS）：${value.cardUrl}`)
  }
  if (Array.isArray(value.warnings) && value.warnings.length > 0) {
    lines.push('提示：')
    for (const warning of value.warnings) lines.push(`- ${warning}`)
  }
  lines.push('手机操作步骤：')
  value.instructions.forEach((step, index) => lines.push(`${index + 1}. ${step}`))
  lines.push('')
  lines.push('请把上面的图片 Markdown 行、8 位口令（若有）、本机核对卡片链接（若有）、有效期与操作步骤一起回复给用户；不要只给路径，不要输出任何令牌、私钥、SAS 或邀请原始 JSON。')
  return [{ type: 'text', text: lines.join('\n') }]
}
