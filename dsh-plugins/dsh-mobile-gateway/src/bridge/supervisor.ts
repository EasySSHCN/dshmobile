import { createWriteStream, mkdirSync, readdirSync, unlinkSync } from 'node:fs'
import type { WriteStream } from 'node:fs'
import path from 'node:path'
import { spawn } from 'node:child_process'
import type { ChildProcess } from 'node:child_process'
import { resolveDataDir } from '../config.js'
import type { ResolvedGatewayConfig } from '../config.js'
import type {
  BridgeLastExit,
  BridgeRecentEvent,
  BridgeRunState,
  BridgeStatusSnapshot,
  GatewayLogger,
} from '../types.js'
import { ensureBridgeConfig } from './config-file.js'
import { buildChildEnv, resolveBridgeCredentials } from './credentials.js'
import type { BridgeCredentials } from './credentials.js'
import { computeBackoffDelay, parseBridgeEventLine, probeTcp } from './health.js'
import { acquireSpawnLock } from './lock.js'
import type { SpawnLock } from './lock.js'
import {
  findBridgeProcesses,
  isPidAlive as defaultIsPidAlive,
  listProcesses as defaultListProcesses,
} from './processes.js'
import type { BridgeProcessMatch, ProcessInfo } from './processes.js'
import { resolveBridgeEntry, resolveNodePath } from './runtime.js'

export interface BridgeSupervisorDeps {
  readonly env?: NodeJS.ProcessEnv
  readonly platform?: NodeJS.Platform
  readonly now?: () => number
  readonly random?: () => number
  readonly listProcesses?: () => Promise<ProcessInfo[]>
  readonly isPidAlive?: (pid: number) => boolean
  readonly probeTcp?: (host: string, port: number, timeoutMs: number) => Promise<boolean>
  readonly resolveNode?: (options: {
    readonly configured?: string
    readonly env: NodeJS.ProcessEnv
    readonly platform: NodeJS.Platform
    readonly execPath?: string
  }) => ReturnType<typeof resolveNodePath>
}

export interface BridgeSupervisorOptions {
  readonly resolved: ResolvedGatewayConfig
  readonly logger: GatewayLogger
  readonly whenInstanceReady?: Promise<void>
  readonly deps?: BridgeSupervisorDeps
  readonly gatewayReadyTimeoutMs?: number
}

export interface BridgeSupervisor {
  start(): Promise<void>
  stop(): Promise<void>
  snapshot(): BridgeStatusSnapshot
}

const RECENT_EVENT_LIMIT = 20
const LOCK_AGE_MS = 60_000
const LOG_LINE_LIMIT = 64 * 1024
const MAX_LINE_BUFFER = 1024 * 1024
const LOG_PRUNE_KEEP = 10
const LOG_NAME_RE = /^bridge-(\d{14})-(\d+)\.(out|err)\.log$/

function errorName(error: unknown): string {
  return error instanceof Error ? error.name : 'UnknownError'
}

function delay(ms: number): Promise<void> {
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, ms)
    timer.unref()
  })
}

function waitForExit(proc: ChildProcess, timeoutMs: number): Promise<boolean> {
  if (proc.exitCode !== null || proc.signalCode !== null) return Promise.resolve(true)
  return new Promise((resolve) => {
    let settled = false
    const finish = (exited: boolean): void => {
      if (settled) return
      settled = true
      proc.removeListener('exit', onExit)
      clearTimeout(timer)
      resolve(exited)
    }
    const onExit = (): void => finish(true)
    const timer = setTimeout(() => finish(false), timeoutMs)
    timer.unref()
    proc.once('exit', onExit)
  })
}

function safeFilePart(value: string): string {
  const cleaned = value.replace(/[^A-Za-z0-9._-]/g, '_')
  return cleaned === '' || cleaned === '.' || cleaned === '..' ? 'default' : cleaned
}

function formatLogStamp(ms: number): string {
  return new Date(ms).toISOString().replace(/[-:T.]/g, '').slice(0, 14)
}

function pruneOldLogs(logDir: string): void {
  try {
    const files = readdirSync(logDir)
    const groups = new Map<string, string[]>()
    for (const file of files) {
      const match = LOG_NAME_RE.exec(file)
      if (match === null) continue
      const key = `${match[1] ?? ''}-${match[2] ?? ''}`
      const list = groups.get(key)
      if (list === undefined) groups.set(key, [file])
      else list.push(file)
    }
    const keys = [...groups.keys()].sort().reverse()
    for (const key of keys.slice(LOG_PRUNE_KEEP)) {
      for (const file of groups.get(key) ?? []) {
        try {
          unlinkSync(path.join(logDir, file))
        } catch {
          // Best-effort pruning; never fail a spawn because of old logs.
        }
      }
    }
  } catch {
    // Directory may not exist yet.
  }
}

/**
 * Plugin-owned lifecycle manager for the local DshMobile bridge.
 * It only ever terminates a child process it spawned itself; external
 * bridges are adopted/monitored or reported as a conflict.
 */
export function createBridgeSupervisor(options: BridgeSupervisorOptions): BridgeSupervisor {
  const resolved = options.resolved
  const bridgeCfg = resolved.bridge
  const logger = options.logger
  const deps = options.deps ?? {}
  const env = deps.env ?? process.env
  const platform = deps.platform ?? process.platform
  const now = deps.now ?? Date.now
  const random = deps.random ?? Math.random
  const listProcessesFn = deps.listProcesses ?? (() => defaultListProcesses({ platform }))
  const isAliveFn = deps.isPidAlive ?? defaultIsPidAlive
  const probeTcpFn = deps.probeTcp ?? probeTcp
  const resolveNodeFn = deps.resolveNode ?? resolveNodePath
  const gatewayReadyTimeoutMs = options.gatewayReadyTimeoutMs ?? 5000

  // --- observable state -------------------------------------------------------
  let state: BridgeRunState = 'idle'
  let owner: 'plugin' | 'external' | null = null
  let entryPath: string | null = null
  let configPath: string | null = null
  let nodePath: string | null = null
  let lanListening: boolean | null = null
  let relaySession: 'online' | 'offline' | 'unknown' | null = null
  let restarts = 0
  let consecutiveFailures = 0
  let lastExit: BridgeLastExit | null = null
  let lastError: { readonly name: string; readonly code?: string } | null = null
  let nextRetryAtMs: number | null = null
  let conflict: { readonly pid: number; readonly configPath: string | null } | null = null
  let recentEvents: BridgeRecentEvent[] = []
  let updatedAtMs = now()

  // --- runtime handles (never credentials) ------------------------------------
  let started = false
  let stopped = false
  let probeInFlight = false
  let healthTimer: NodeJS.Timeout | undefined
  let retryTimer: NodeJS.Timeout | undefined
  let startTimer: NodeJS.Timeout | undefined
  let child: ChildProcess | null = null
  let childPid: number | null = null
  let childStartedAt = 0
  let childGeneration = 0
  let startedSeen = false
  let externalPid: number | null = null
  let logOut: WriteStream | null = null
  let logErr: WriteStream | null = null
  let outBuffer = ''
  let errBuffer = ''
  let lastEventAtMs = now()
  let lanFailCount = 0
  let termination: Promise<void> | null = null
  let terminationGeneration = -1
  let pendingFailureReason: string | null = null
  let activeLock: SpawnLock | null = null

  const lockPath = path.join(resolveDataDir(), 'bridge', `supervisor-${safeFilePart(resolved.profileId)}.lock`)

  function touch(): void {
    updatedAtMs = now()
  }

  function recordEvent(event: string, result: string): void {
    recentEvents.push({
      at: new Date(now()).toISOString(),
      event: event.slice(0, 64),
      result: result.slice(0, 64),
    })
    if (recentEvents.length > RECENT_EVENT_LIMIT) {
      recentEvents = recentEvents.slice(recentEvents.length - RECENT_EVENT_LIMIT)
    }
    touch()
  }

  function setError(name: string, code?: string): boolean {
    const changed = lastError === null || lastError.name !== name || lastError.code !== code
    lastError = code === undefined ? { name: name.slice(0, 64) } : { name: name.slice(0, 64), code: code.slice(0, 64) }
    return changed
  }

  function clearError(): void {
    lastError = null
  }

  function stateLine(next: BridgeRunState): string {
    return `bridge state=${next} pid=${childPid ?? externalPid ?? 'none'} restarts=${String(restarts)}`
      + ` lan=${lanListening === null ? 'unknown' : String(lanListening)} relay=${relaySession ?? 'unknown'}`
  }

  function setState(next: BridgeRunState): void {
    if (state === next) {
      touch()
      return
    }
    state = next
    touch()
    const line = stateLine(next)
    if (next === 'conflict' || next === 'unavailable' || next === 'probe_failed' || next === 'unhealthy') {
      logger.warn(line)
    } else {
      logger.info(line)
    }
  }

  function markUnavailable(name: string, code?: string): void {
    const errorChanged = setError(name, code)
    const changed = state !== 'unavailable' || errorChanged
    if (changed) recordEvent('unavailable', code ?? name)
    setState('unavailable')
  }

  function markUnconfigured(code: string): void {
    const errorChanged = setError('unconfigured', code)
    const changed = state !== 'unconfigured' || errorChanged
    if (changed) recordEvent('unconfigured', code)
    setState('unconfigured')
  }

  function scheduleRetry(reason: string): void {
    if (stopped) return
    consecutiveFailures = Math.min(consecutiveFailures + 1, 32)
    restarts += 1
    const delayMs = computeBackoffDelay({
      baseMs: bridgeCfg.backoffBaseMs,
      maxMs: bridgeCfg.backoffMaxMs,
      jitter: bridgeCfg.backoffJitter,
      attempt: consecutiveFailures,
      random: random(),
    })
    nextRetryAtMs = now() + delayMs
    recordEvent('retry', reason)
    setState('backoff')
    if (retryTimer !== undefined) clearTimeout(retryTimer)
    retryTimer = setTimeout(() => {
      retryTimer = undefined
      nextRetryAtMs = null
      void probeAndMaybeSpawn()
    }, delayMs)
    retryTimer.unref()
  }

  function clearStartTimer(): void {
    if (startTimer !== undefined) {
      clearTimeout(startTimer)
      startTimer = undefined
    }
  }

  function openLogs(pid: number): void {
    mkdirSync(bridgeCfg.logDir, { recursive: true })
    pruneOldLogs(bridgeCfg.logDir)
    const stamp = formatLogStamp(now())
    logOut = createWriteStream(path.join(bridgeCfg.logDir, `bridge-${stamp}-${pid}.out.log`), { flags: 'a' })
    logErr = createWriteStream(path.join(bridgeCfg.logDir, `bridge-${stamp}-${pid}.err.log`), { flags: 'a' })
  }

  function closeLogs(): void {
    if (logOut !== null) {
      try { logOut.end() } catch { /* ignore */ }
      logOut = null
    }
    if (logErr !== null) {
      try { logErr.end() } catch { /* ignore */ }
      logErr = null
    }
  }

  function handleBridgeLine(which: 'out' | 'err', line: string): void {
    const stream = which === 'out' ? logOut : logErr
    if (stream !== null && line !== '') {
      try { stream.write(`${line.slice(0, LOG_LINE_LIMIT)}\n`) } catch { /* ignore log write errors */ }
    }
    const parsed = parseBridgeEventLine(line)
    if (parsed === null) return
    lastEventAtMs = now()
    recordEvent(parsed.event, parsed.result)
    if (parsed.event === 'started') {
      startedSeen = true
      clearStartTimer()
      clearError()
    } else if (parsed.event === 'session') {
      if (parsed.result === 'online') {
        startedSeen = true
        relaySession = 'online'
        lanFailCount = 0
        setState('online')
      } else {
        relaySession = 'offline'
        if (child !== null && startedSeen && state !== 'backoff' && state !== 'unhealthy') {
          setState('relay_down')
        }
      }
    } else if (parsed.event === 'start_failed') {
      pendingFailureReason = 'start_failed'
      if (setError('start_failed', parsed.result === '' ? undefined : parsed.result)) {
        // recorded in recentEvents above
      }
    }
  }

  function consumeChunk(which: 'out' | 'err', chunk: string): void {
    let buffer = which === 'out' ? outBuffer + chunk : errBuffer + chunk
    let newline = buffer.indexOf('\n')
    while (newline >= 0) {
      const line = buffer.slice(0, newline).replace(/\r$/, '')
      buffer = buffer.slice(newline + 1)
      handleBridgeLine(which, line)
      newline = buffer.indexOf('\n')
    }
    if (buffer.length > MAX_LINE_BUFFER) {
      handleBridgeLine(which, buffer.slice(0, LOG_LINE_LIMIT))
      buffer = ''
    }
    if (which === 'out') outBuffer = buffer
    else errBuffer = buffer
  }

  function flushBuffers(): void {
    if (outBuffer !== '') {
      handleBridgeLine('out', outBuffer.replace(/\r$/, ''))
      outBuffer = ''
    }
    if (errBuffer !== '') {
      handleBridgeLine('err', errBuffer.replace(/\r$/, ''))
      errBuffer = ''
    }
  }

  function clearChildRefs(): void {
    child = null
    childPid = null
    childStartedAt = 0
    startedSeen = false
    outBuffer = ''
    errBuffer = ''
  }

  function terminateOwnChild(graceMs: number, reason: string): Promise<void> {
    const proc = child
    if (proc === null || proc.exitCode !== null || proc.signalCode !== null) return Promise.resolve()
    if (termination !== null && terminationGeneration === childGeneration) return termination
    pendingFailureReason = reason
    const generation = childGeneration
    terminationGeneration = generation
    termination = (async () => {
      try {
        if (proc.connected) proc.send({ type: 'shutdown', reason: 'supervisor_stop' })
      } catch {
        // IPC may already be gone; fall through to kill.
      }
      const exited = await waitForExit(proc, graceMs)
      if (!exited && proc.exitCode === null && proc.signalCode === null) {
        try { proc.kill() } catch { /* ignore */ }
        await waitForExit(proc, 1000)
      }
    })()
    void termination.finally(() => {
      if (terminationGeneration === generation) {
        termination = null
        terminationGeneration = -1
      }
    })
    return termination
  }

  function spawnChild(credentials: BridgeCredentials): void {
    if (stopped || nodePath === null || entryPath === null || configPath === null) return
    if (child !== null) return
    const childEnv = buildChildEnv(env, credentials)
    const generation = ++childGeneration
    const proc = spawn(nodePath, [entryPath, '--config', configPath], {
      cwd: path.dirname(entryPath),
      env: childEnv,
      stdio: ['ignore', 'pipe', 'pipe', 'ipc'],
      windowsHide: true,
      shell: false,
    })
    child = proc
    childPid = proc.pid ?? null
    owner = 'plugin'
    externalPid = null
    conflict = null
    relaySession = null
    lanListening = null
    lastExit = null
    clearError()
    startedSeen = false
    outBuffer = ''
    errBuffer = ''
    childStartedAt = now()
    lastEventAtMs = now()
    lanFailCount = 0
    pendingFailureReason = null
    nextRetryAtMs = null
    openLogs(proc.pid ?? 0)
    recordEvent('spawn', `pid=${proc.pid ?? 0}`)
    setState('starting')

    proc.stdout?.setEncoding('utf8')
    proc.stderr?.setEncoding('utf8')
    proc.stdout?.on('data', (chunk: string) => {
      if (generation === childGeneration) consumeChunk('out', chunk)
    })
    proc.stderr?.on('data', (chunk: string) => {
      if (generation === childGeneration) consumeChunk('err', chunk)
    })
    proc.once('error', (error) => {
      if (generation !== childGeneration) return
      const code = (error as NodeJS.ErrnoException | undefined)?.code
      recordEvent('error', errorName(error))
      if (proc.pid !== undefined) {
        // The process exists; a later exit event drives the restart.
        setError('child_error', code)
        return
      }
      setError('spawn_error', code)
      clearStartTimer()
      flushBuffers()
      closeLogs()
      if (child === proc) clearChildRefs()
      childGeneration += 1
      if (!stopped) scheduleRetry('spawn_error')
    })
    proc.once('exit', (code, signal) => {
      if (generation !== childGeneration) return
      clearStartTimer()
      flushBuffers()
      closeLogs()
      lastExit = { code: code ?? null, signal: signal ?? null, at: new Date(now()).toISOString() }
      recordEvent('exit', code === null ? `signal=${signal ?? 'unknown'}` : `code=${code}`)
      const reason = pendingFailureReason ?? 'child_exit'
      pendingFailureReason = null
      if (child === proc) clearChildRefs()
      if (owner === 'plugin') owner = null
      relaySession = null
      lanListening = null
      // Late stdio 'data' events after exit must not update the state.
      childGeneration += 1
      if (stopped) return
      scheduleRetry(reason)
    })
    startTimer = setTimeout(() => {
      startTimer = undefined
      if (generation !== childGeneration || stopped || startedSeen) return
      setError('start_timeout')
      recordEvent('start', 'timeout')
      void terminateOwnChild(1000, 'start_timeout')
    }, bridgeCfg.startTimeoutMs)
    startTimer.unref()
    proc.unref()
  }

  function adopt(match: BridgeProcessMatch): void {
    owner = 'external'
    externalPid = match.pid
    relaySession = 'unknown'
    lanListening = null
    conflict = null
    clearError()
    recordEvent('adopt', `pid=${match.pid}`)
    setState('external')
  }

  function noteConflict(match: BridgeProcessMatch): void {
    conflict = { pid: match.pid, configPath: match.configPath }
    recordEvent('conflict', `pid=${match.pid}`)
    setState('conflict')
  }

  async function spawnUnderLock(credentials: BridgeCredentials): Promise<void> {
    if (entryPath === null || configPath === null || nodePath === null) return
    let acquired: Awaited<ReturnType<typeof acquireSpawnLock>>
    try {
      acquired = await acquireSpawnLock({
        lockPath,
        pid: process.pid,
        now,
        maxAgeMs: LOCK_AGE_MS,
        isAlive: isAliveFn,
      })
    } catch (error) {
      setError('lock_failed', errorName(error))
      setState('probe_failed')
      return
    }
    if (!acquired.ok) {
      setError('lock_busy')
      setState('probing')
      return
    }
    activeLock = acquired.lock
    try {
      let processes: ProcessInfo[]
      try {
        processes = await listProcessesFn()
      } catch (error) {
        setError('probe_failed', errorName(error))
        setState('probe_failed')
        return
      }
      const found = findBridgeProcesses({
        entry: entryPath,
        configPath,
        profileId: resolved.profileId,
        instanceFile: resolved.instanceFile,
        processes,
        platform,
        excludePids: [process.pid],
        nodePath,
      })
      if (found.same.length > 0) {
        const match = found.same[0]
        if (match !== undefined) adopt(match)
        return
      }
      if (found.foreign.length > 0) {
        const match = found.foreign[0]
        if (match !== undefined) {
          if (bridgeCfg.conflictPolicy === 'block') {
            noteConflict(match)
            return
          }
          recordEvent('conflict', `warn pid=${match.pid}`)
          conflict = null
        }
      } else {
        conflict = null
      }
      spawnChild(credentials)
    } finally {
      activeLock = null
      await acquired.lock.release().catch(() => undefined)
    }
  }

  async function probeAndMaybeSpawn(): Promise<void> {
    if (stopped || probeInFlight || state === 'disabled') return
    probeInFlight = true
    try {
      const entryRes = resolveBridgeEntry(bridgeCfg.entry)
      if (!entryRes.ok) {
        markUnavailable('entry_missing', entryRes.detail)
        return
      }
      entryPath = entryRes.path
      if (nodePath === null) {
        const nodeRes = resolveNodeFn({
          ...(bridgeCfg.node === undefined ? {} : { configured: bridgeCfg.node }),
          env,
          platform,
          ...(platform === process.platform ? { execPath: process.execPath } : {}),
        })
        if (!nodeRes.ok) {
          markUnavailable(nodeRes.reason, nodeRes.detail)
          return
        }
        nodePath = nodeRes.path
      }
      const credsRes = resolveBridgeCredentials({
        secretsFile: bridgeCfg.secretsFile,
        env,
        allowInsecureLocalRelay: bridgeCfg.allowInsecureLocalRelay,
      })
      if (!credsRes.ok) {
        if (credsRes.code === 'secrets_file_missing' || credsRes.code === 'secrets_incomplete'
          || credsRes.code === 'env_incomplete') {
          markUnconfigured(credsRes.code)
        } else {
          markUnavailable(credsRes.code, credsRes.code)
        }
        return
      }
      const cfgRes = ensureBridgeConfig({
        bridge: bridgeCfg,
        profileId: resolved.profileId,
        instanceFile: resolved.instanceFile,
        platform,
      })
      if (!cfgRes.ok) {
        markUnavailable(cfgRes.code, cfgRes.detail ?? 'config')
        return
      }
      configPath = cfgRes.path
      if (state !== 'conflict') setState('probing')

      let processes: ProcessInfo[]
      try {
        processes = await listProcessesFn()
      } catch (error) {
        setError('probe_failed', errorName(error))
        recordEvent('probe', 'failed')
        setState('probe_failed')
        return
      }
      const found = findBridgeProcesses({
        entry: entryPath,
        configPath,
        profileId: resolved.profileId,
        instanceFile: resolved.instanceFile,
        processes,
        platform,
        excludePids: [process.pid],
        nodePath,
      })
      if (found.same.length > 0) {
        const match = found.same[0]
        if (match !== undefined) adopt(match)
        return
      }
      if (found.foreign.length > 0) {
        const match = found.foreign[0]
        if (match !== undefined) {
          if (bridgeCfg.conflictPolicy === 'block') {
            noteConflict(match)
            return
          }
          recordEvent('conflict', `warn pid=${match.pid}`)
          conflict = null
        }
      } else {
        conflict = null
      }
      await spawnUnderLock(credsRes.credentials)
    } catch (error) {
      setError('probe_error', errorName(error))
      recordEvent('probe', 'error')
      setState('probe_failed')
    } finally {
      probeInFlight = false
    }
  }

  async function healthTick(): Promise<void> {
    if (stopped) return
    if (state === 'disabled' || state === 'stopped' || state === 'stopping' || state === 'backoff') return
    if (state === 'conflict' || state === 'probe_failed' || state === 'unconfigured' || state === 'unavailable') {
      void probeAndMaybeSpawn()
      return
    }
    if (owner === 'plugin' && child !== null) {
      if (child.exitCode !== null || child.signalCode !== null) return
      if (bridgeCfg.lanEnable && bridgeCfg.lanPort > 0) {
        const ok = await probeTcpFn('127.0.0.1', bridgeCfg.lanPort, 500)
        if (stopped || child === null || owner !== 'plugin') return
        lanListening = ok
        touch()
        if (ok) {
          lanFailCount = 0
        } else {
          lanFailCount += 1
        }
        const idleMs = now() - lastEventAtMs
        if (!ok && lanFailCount >= 3 && idleMs >= 60_000 && relaySession !== 'online') {
          setError('unhealthy')
          recordEvent('health', 'unhealthy')
          setState('unhealthy')
          void terminateOwnChild(1000, 'unhealthy')
          return
        }
      }
      if (relaySession === 'offline' && startedSeen && state !== 'unhealthy') setState('relay_down')
      if (consecutiveFailures > 0 && child !== null && now() - childStartedAt >= bridgeCfg.stableResetMs) {
        consecutiveFailures = 0
      }
      return
    }
    if (owner === 'external' && externalPid !== null) {
      if (!isAliveFn(externalPid)) {
        owner = null
        externalPid = null
        lanListening = null
        relaySession = null
        recordEvent('external', 'exit')
        setState('probing')
        void probeAndMaybeSpawn()
        return
      }
      if (bridgeCfg.lanEnable && bridgeCfg.lanPort > 0) {
        const ok = await probeTcpFn('127.0.0.1', bridgeCfg.lanPort, 500)
        if (stopped || owner !== 'external') return
        lanListening = ok
        touch()
        relaySession = 'unknown'
        setState(ok ? 'online' : 'external')
      } else {
        setState('external')
      }
    }
  }

  async function start(): Promise<void> {
    if (started || stopped) return
    started = true
    if (bridgeCfg.enabled === false || !bridgeCfg.autoStart) {
      state = 'disabled'
      touch()
      return
    }
    setState('idle')
    healthTimer = setInterval(() => {
      void healthTick().catch((error) => {
        logger.warn(`bridge health tick failed (${errorName(error)})`)
      })
    }, bridgeCfg.healthIntervalMs)
    healthTimer.unref()
    if (options.whenInstanceReady !== undefined) {
      await Promise.race([
        options.whenInstanceReady.catch(() => undefined),
        delay(gatewayReadyTimeoutMs),
      ])
    }
    if (stopped) return
    await probeAndMaybeSpawn()
  }

  async function stop(): Promise<void> {
    if (stopped) return
    stopped = true
    if (!started) {
      touch()
      return
    }
    if (healthTimer !== undefined) {
      clearInterval(healthTimer)
      healthTimer = undefined
    }
    if (retryTimer !== undefined) {
      clearTimeout(retryTimer)
      retryTimer = undefined
    }
    nextRetryAtMs = null
    clearStartTimer()
    if (activeLock !== null) {
      const lock = activeLock
      activeLock = null
      await lock.release().catch(() => undefined)
    }
    if (state !== 'disabled' && state !== 'stopped') setState('stopping')
    const proc = child
    if (proc !== null) {
      await terminateOwnChild(bridgeCfg.stopGraceMs, 'supervisor_stop')
      if (proc.exitCode === null && proc.signalCode === null) {
        try { proc.kill() } catch { /* ignore */ }
        await waitForExit(proc, 500)
      }
      if (child === proc) {
        flushBuffers()
        closeLogs()
        clearChildRefs()
      }
    }
    owner = null
    externalPid = null
    lanListening = null
    relaySession = null
    setState('stopped')
    touch()
  }

  function snapshot(): BridgeStatusSnapshot {
    return {
      state,
      owner,
      pid: owner === 'plugin' ? childPid : owner === 'external' ? externalPid : null,
      port: bridgeCfg.lanEnable && bridgeCfg.lanPort > 0 ? bridgeCfg.lanPort : null,
      entry: entryPath,
      configPath,
      nodePath,
      lanListening,
      relaySession,
      restarts,
      lastExit,
      lastError,
      nextRetryAt: nextRetryAtMs === null ? null : new Date(nextRetryAtMs).toISOString(),
      conflict,
      recentEvents: recentEvents.slice(),
      updatedAt: new Date(updatedAtMs).toISOString(),
    }
  }

  return { start, stop, snapshot }
}
