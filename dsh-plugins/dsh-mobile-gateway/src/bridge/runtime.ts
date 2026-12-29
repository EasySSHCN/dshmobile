import { spawnSync } from 'node:child_process'
import { existsSync, statSync } from 'node:fs'
import path from 'node:path'

export type NodeResolutionResult =
  | { readonly ok: true; readonly path: string; readonly version: string }
  | { readonly ok: false; readonly reason: 'node_unavailable'; readonly detail: string }

export interface NodeResolutionOptions {
  readonly configured?: string
  readonly env: NodeJS.ProcessEnv
  readonly platform?: NodeJS.Platform
  readonly execPath?: string
}

function isFile(candidate: string): boolean {
  try {
    return existsSync(candidate) && statSync(candidate).isFile()
  } catch {
    return false
  }
}

function parseMajor(versionOutput: string): number | undefined {
  const match = /^v(\d+)\./.exec(versionOutput.trim())
  return match === null ? undefined : Number.parseInt(match[1] ?? '', 10)
}

function checkNode(candidate: string, env: NodeJS.ProcessEnv, electronNodeMode: boolean): { ok: true; version: string } | { ok: false } {
  const childEnv = electronNodeMode ? { ...env, ELECTRON_RUN_AS_NODE: '1' } : env
  const result = spawnSync(candidate, ['--version'], {
    encoding: 'utf8',
    timeout: 5000,
    windowsHide: true,
    shell: false,
    env: childEnv,
  })
  if (result.error !== undefined || result.status !== 0) return { ok: false }
  const output = (result.stdout ?? '').trim()
  const major = parseMajor(output)
  if (major === undefined || major < 24) return { ok: false }
  return { ok: true, version: output }
}

function pathNodeCandidates(env: NodeJS.ProcessEnv, platform: NodeJS.Platform): string[] {
  const delimiter = platform === 'win32' ? ';' : ':'
  const names = platform === 'win32' ? ['node.exe'] : ['node']
  const out: string[] = []
  for (const dir of (env.PATH ?? '').split(delimiter)) {
    const trimmed = dir.trim().replace(/^"|"$/g, '')
    if (trimmed === '') continue
    for (const name of names) out.push(path.join(trimmed, name))
  }
  return out
}

/**
 * Resolve a Node >=24 executable. Order: explicit config/env, DSH's bundled
 * primary runtime (DSH_PRIMARY_RUNTIME), the current runtime when it is a real
 * Node / Electron-as-Node, then PATH. Each candidate is version-checked.
 */
export function resolveNodePath(options: NodeResolutionOptions): NodeResolutionResult {
  const platform = options.platform ?? process.platform
  const env = options.env
  const candidates: Array<{ path: string; electronNodeMode: boolean }> = []
  const seen = new Set<string>()
  const add = (candidate: string | undefined, electronNodeMode = false): void => {
    if (candidate === undefined || candidate.trim() === '') return
    const normalized = path.resolve(candidate.trim())
    const key = platform === 'win32' ? normalized.toLowerCase() : normalized
    if (seen.has(key)) return
    seen.add(key)
    candidates.push({ path: normalized, electronNodeMode })
  }

  add(options.configured ?? env.DSH_MOBILE_BRIDGE_NODE)
  const primaryRuntime = env.DSH_PRIMARY_RUNTIME
  if (typeof primaryRuntime === 'string' && primaryRuntime.trim() !== '') {
    add(path.join(primaryRuntime.trim(), 'dependencies', 'node', 'bin', platform === 'win32' ? 'node.exe' : 'node'))
  }
  const execPath = options.execPath ?? process.execPath
  add(execPath)
  for (const candidate of pathNodeCandidates(env, platform)) add(candidate)

  let sawCandidate = false
  for (const candidate of candidates) {
    if (!isFile(candidate.path)) continue
    sawCandidate = true
    const base = path.basename(candidate.path).toLowerCase()
    const isRealNode = base === 'node' || base === 'node.exe'
    // Non-Node executables (Electron host) only count in ELECTRON_RUN_AS_NODE mode.
    const result = checkNode(candidate.path, env, candidate.electronNodeMode || !isRealNode)
    if (result.ok) return { ok: true, path: candidate.path, version: result.version }
  }
  return {
    ok: false,
    reason: 'node_unavailable',
    detail: sawCandidate ? 'node_version_unsupported' : 'node_not_found',
  }
}

export function resolveBridgeEntry(configured: string): { ok: true; path: string } | { ok: false; detail: string } {
  const pathValue = path.resolve(configured)
  return isFile(pathValue) ? { ok: true, path: pathValue } : { ok: false, detail: 'entry_missing' }
}
