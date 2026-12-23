import { execFile } from 'node:child_process'
import { readFileSync, readdirSync } from 'node:fs'
import path from 'node:path'

export interface ProcessInfo {
  readonly pid: number
  readonly name?: string
  /** Raw command line from the OS (Windows/macOS). */
  readonly commandLine?: string
  /** Already-tokenized argv when the source provides it (Linux /proc). */
  readonly argv?: readonly string[]
}

export interface BridgeProcessMatch {
  readonly pid: number
  readonly scriptPath: string
  readonly configPath: string | null
}

export interface BridgeProcessClassification {
  readonly same: readonly BridgeProcessMatch[]
  readonly foreign: readonly BridgeProcessMatch[]
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function errorName(error: unknown): string {
  return error instanceof Error ? error.name : 'UnknownError'
}

function listWindowsProcesses(): Promise<ProcessInfo[]> {
  return new Promise((resolve, reject) => {
    const script = [
      '$ProgressPreference = \'SilentlyContinue\'',
      '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)',
      'Get-CimInstance Win32_Process | Select-Object ProcessId,Name,CommandLine | ConvertTo-Json -Compress -Depth 2',
    ].join('; ')
    execFile(
      'powershell.exe',
      ['-NoProfile', '-NonInteractive', '-Command', script],
      { encoding: 'utf8', maxBuffer: 32 * 1024 * 1024, timeout: 20000, windowsHide: true },
      (error, stdout) => {
        if (error !== null) {
          reject(new Error(`process_enumeration_failed:${errorName(error)}`))
          return
        }
        try {
          const text = stdout.trim()
          if (text === '' || text === 'null') {
            resolve([])
            return
          }
          const parsed: unknown = JSON.parse(text)
          const rows: unknown[] = Array.isArray(parsed) ? parsed : [parsed]
          const out: ProcessInfo[] = []
          for (const row of rows) {
            if (!isRecord(row)) continue
            const pid = typeof row.ProcessId === 'number'
              ? row.ProcessId
              : Number.parseInt(String(row.ProcessId ?? ''), 10)
            if (!Number.isFinite(pid) || pid <= 0) continue
            out.push({
              pid,
              ...(typeof row.Name === 'string' ? { name: row.Name } : {}),
              ...(typeof row.CommandLine === 'string' ? { commandLine: row.CommandLine } : {}),
            })
          }
          resolve(out)
        } catch (parseError) {
          reject(new Error(`process_enumeration_failed:${errorName(parseError)}`))
        }
      },
    )
  })
}

function listLinuxProcesses(): ProcessInfo[] {
  const out: ProcessInfo[] = []
  for (const entry of readdirSync('/proc')) {
    if (!/^\d+$/.test(entry)) continue
    const pid = Number.parseInt(entry, 10)
    if (!Number.isFinite(pid) || pid <= 0) continue
    try {
      const raw = readFileSync(`/proc/${entry}/cmdline`, 'utf8')
      const argv = raw.split('\0').filter(part => part !== '')
      if (argv.length === 0) continue
      out.push({ pid, commandLine: argv.join(' '), argv })
    } catch {
      // Process exited or is unreadable; skip it.
    }
  }
  return out
}

function listPsProcesses(): Promise<ProcessInfo[]> {
  return new Promise((resolve, reject) => {
    execFile('ps', ['-axo', 'pid=,comm=,command='], { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024, timeout: 10000 }, (error, stdout) => {
      if (error !== null) {
        reject(new Error(`process_enumeration_failed:${errorName(error)}`))
        return
      }
      const out: ProcessInfo[] = []
      for (const line of stdout.split(/\r?\n/)) {
        const match = /^\s*(\d+)\s+(\S+)\s+(.*)$/.exec(line)
        if (match === null) continue
        const pid = Number.parseInt(match[1] ?? '', 10)
        if (!Number.isFinite(pid) || pid <= 0) continue
        out.push({ pid, name: match[2], commandLine: match[3] })
      }
      resolve(out)
    })
  })
}

/** Enumerate processes with command lines; throws on enumeration failure. */
export async function listProcesses(options: { readonly platform?: NodeJS.Platform } = {}): Promise<ProcessInfo[]> {
  const platform = options.platform ?? process.platform
  if (platform === 'win32') return listWindowsProcesses()
  if (platform === 'linux') return listLinuxProcesses()
  return listPsProcesses()
}

/** Parse a Windows command line using the MSVCRT quoting rules. */
export function parseWindowsArgv(commandLine: string): string[] {
  const args: string[] = []
  let current = ''
  let started = false
  let inQuotes = false
  let i = 0
  while (i < commandLine.length) {
    const ch = commandLine[i] ?? ''
    if (ch === '\\') {
      let count = 0
      while (commandLine[i] === '\\') {
        count += 1
        i += 1
      }
      if (commandLine[i] === '"') {
        current += '\\'.repeat(Math.floor(count / 2))
        if (count % 2 === 1) {
          current += '"'
          i += 1
        } else {
          inQuotes = !inQuotes
          i += 1
        }
      } else {
        current += '\\'.repeat(count)
      }
      started = true
    } else if (ch === '"') {
      inQuotes = !inQuotes
      started = true
      i += 1
    } else if (/\s/.test(ch) && !inQuotes) {
      if (started) {
        args.push(current)
        current = ''
        started = false
      }
      i += 1
    } else {
      current += ch
      started = true
      i += 1
    }
  }
  if (started) args.push(current)
  return args
}

/** Parse a POSIX shell-style command line (single/double quotes and backslash escapes). */
export function parsePosixArgv(commandLine: string): string[] {
  const args: string[] = []
  let current = ''
  let started = false
  let inSingle = false
  let inDouble = false
  let i = 0
  while (i < commandLine.length) {
    const ch = commandLine[i] ?? ''
    if (inSingle) {
      if (ch === '\'') inSingle = false
      else current += ch
      started = true
      i += 1
      continue
    }
    if (ch === '\'') {
      inSingle = true
      started = true
      i += 1
      continue
    }
    if (ch === '"') {
      inDouble = !inDouble
      started = true
      i += 1
      continue
    }
    if (ch === '\\' && !inSingle) {
      const next = commandLine[i + 1]
      if (next !== undefined) {
        current += next
        i += 2
      } else {
        i += 1
      }
      started = true
      continue
    }
    if (/\s/.test(ch) && !inDouble) {
      if (started) {
        args.push(current)
        current = ''
        started = false
      }
      i += 1
      continue
    }
    current += ch
    started = true
    i += 1
  }
  if (started) args.push(current)
  return args
}

export function parseArgv(commandLine: string, platform: NodeJS.Platform = process.platform): string[] {
  return platform === 'win32' ? parseWindowsArgv(commandLine) : parsePosixArgv(commandLine)
}

export function normalizeForCompare(value: string, platform: NodeJS.Platform = process.platform): string {
  const api = platform === 'win32' ? path.win32 : path.posix
  const resolved = api.resolve(value)
  return platform === 'win32' ? resolved.toLowerCase() : resolved
}

function basenameFor(value: string, platform: NodeJS.Platform): string {
  const api = platform === 'win32' ? path.win32 : path.posix
  return api.basename(value)
}

export function parseConfigArg(argv: readonly string[]): string | null {
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]
    if (arg === undefined) continue
    if (arg === '--config') return argv[i + 1] ?? null
    if (arg.startsWith('--config=')) return arg.slice('--config='.length)
  }
  return null
}

function findScriptArg(argv: readonly string[]): string | null {
  for (let i = 1; i < argv.length; i += 1) {
    const arg = argv[i]
    if (arg === undefined || arg.startsWith('-')) continue
    if (/\.[cm]?js$/i.test(arg)) return arg
  }
  return null
}

function isNodeLikeExecutable(executable: string, nodePath: string | undefined, platform: NodeJS.Platform): boolean {
  const base = basenameFor(executable, platform).toLowerCase()
  if (/^(node|electron)(\.exe)?$/.test(base)) return true
  if (nodePath !== undefined && base === basenameFor(nodePath, platform).toLowerCase()) return true
  return false
}

function configMatchesIdentity(
  configPath: string,
  profileId: string,
  instanceFile: string,
  platform: NodeJS.Platform,
): boolean {
  try {
    const raw = readFileSync(configPath, 'utf8')
    if (raw.length > 512 * 1024) return false
    const parsed: unknown = JSON.parse(raw.replace(/^\uFEFF/, ''))
    if (!isRecord(parsed)) return false
    if (parsed.profileId !== profileId) return false
    const instance = parsed.instanceFile
    if (typeof instance !== 'string' || instance.trim() === '') return false
    return normalizeForCompare(instance, platform) === normalizeForCompare(instanceFile, platform)
  } catch {
    return false
  }
}

export interface FindBridgeProcessesInput {
  readonly entry: string
  readonly configPath: string
  readonly profileId: string
  readonly instanceFile: string
  readonly processes: readonly ProcessInfo[]
  readonly platform?: NodeJS.Platform
  readonly excludePids?: readonly number[]
  readonly nodePath?: string
}

/**
 * Classify running processes relative to this supervisor's bridge entry/config.
 * `same` = exact entry+config; `foreign` = another bridge-shaped server.js or
 * a bridge config targeting the same profileId+instanceFile.
 */
export function findBridgeProcesses(input: FindBridgeProcessesInput): BridgeProcessClassification {
  const platform = input.platform ?? process.platform
  const excluded = new Set<number>(input.excludePids ?? [])
  const normEntry = normalizeForCompare(input.entry, platform)
  const normConfig = normalizeForCompare(input.configPath, platform)
  const same: BridgeProcessMatch[] = []
  const foreign: BridgeProcessMatch[] = []

  for (const proc of input.processes) {
    if (!Number.isFinite(proc.pid) || proc.pid <= 0 || excluded.has(proc.pid)) continue
    const argv = proc.argv ?? (proc.commandLine === undefined ? [] : parseArgv(proc.commandLine, platform))
    if (argv.length < 2) continue
    const executable = argv[0] ?? ''
    if (!isNodeLikeExecutable(executable, input.nodePath, platform)) continue
    const scriptPath = findScriptArg(argv)
    if (scriptPath === null) continue
    const configArg = parseConfigArg(argv)
    const normScript = normalizeForCompare(scriptPath, platform)

    if (normScript === normEntry && configArg !== null && normalizeForCompare(configArg, platform) === normConfig) {
      same.push({ pid: proc.pid, scriptPath, configPath: configArg })
      continue
    }

    const scriptBase = basenameFor(scriptPath, platform).toLowerCase()
    const segments = scriptPath.split(/[\\/]/).map(part => part.toLowerCase())
    const foreignByShape = scriptBase === 'server.js' && segments.includes('bridge')
    const foreignByIdentity = configArg !== null
      && configMatchesIdentity(configArg, input.profileId, input.instanceFile, platform)
    if (foreignByShape || foreignByIdentity) {
      foreign.push({ pid: proc.pid, scriptPath, configPath: configArg })
    }
  }
  return { same, foreign }
}

export function isPidAlive(pid: number): boolean {
  if (!Number.isFinite(pid) || pid <= 0) return false
  try {
    process.kill(pid, 0)
    return true
  } catch (error) {
    return (error as NodeJS.ErrnoException | undefined)?.code === 'EPERM'
  }
}
