import { mkdirSync, realpathSync } from 'node:fs'
import path from 'node:path'
import type {
  MobileWorkspace,
  MobileWorkspaceEnvironmentsApi,
  MobileWorkspaceRegistryApi,
} from './types.js'

/** Display title of the Workspace that owns sessions created from the phone. */
export const PHONE_WORKSPACE_TITLE = '手机端'

/** Relative directory (under gateway `config.cwd`) owned by the phone Workspace. */
export const PHONE_WORKSPACE_SEGMENTS = ['DshMobile', 'phone-sessions'] as const

/**
 * Fully qualified (not yet canonical) directory for the phone Workspace:
 * `<config.cwd>/DshMobile/phone-sessions`.
 */
export function phoneWorkspacePath(cwd: string): string {
  return path.resolve(cwd, ...PHONE_WORKSPACE_SEGMENTS)
}

/**
 * Canonical form used only for path comparison. Mirrors DSH's
 * `realpathNormalize` when the directory exists; falls back to `path.resolve`
 * when it does not (so comparisons still work for stale registrations).
 * Windows paths are compared case-insensitively.
 */
export function canonicalizeWorkspacePath(value: string | undefined): string {
  // 0.4.0-rc.2: workspace entities carry no path field (v3 records); callers
  // may pass undefined. An empty canonical value never equals a real path.
  if (typeof value !== 'string' || value.length === 0)
    return ''
  let resolved = path.resolve(value)
  try {
    resolved = realpathSync.native(resolved)
  } catch {
    // Missing path: compare the resolved spelling.
  }
  return process.platform === 'win32' ? resolved.toLowerCase() : resolved
}

/** Reads a workspace main directory from its environment id. Never throws. */
export type WorkspaceMainDirectoryReader = (environmentId: string) => string

/**
 * Extracts the `environments.mainDirectory` reader from a registry without
 * guessing: any absence/malformation yields `undefined` and callers degrade to
 * no path resolution. The returned reader is bound to the store instance.
 */
export function readMainDirectoryReader(
  registry: MobileWorkspaceRegistryApi | undefined | null,
): WorkspaceMainDirectoryReader | undefined {
  if (registry === undefined || registry === null) return undefined
  const environments: unknown = (registry as { readonly environments?: unknown }).environments
  if (typeof environments !== 'object' || environments === null) return undefined
  const store = environments as Partial<MobileWorkspaceEnvironmentsApi>
  const mainDirectory: unknown = store.mainDirectory
  if (typeof mainDirectory !== 'function') return undefined
  const bound = mainDirectory as (this: unknown, environmentId: string) => string
  return (environmentId: string): string => bound.call(store, environmentId)
}

/**
 * Resolves a workspace's main-directory path for comparison/wire use:
 *  - 0.2.x views carry `path` directly (returned as-is);
 *  - 0.4.0-rc.2 v3 records carry only `defaultEnvironmentId`, resolved through
 *    the registry environments store (`environments.mainDirectory`), which is
 *    the same projection the PC Web UI feed uses (dsh-api-workspace-controller
 *    `workspaceView`). Absent field, unreachable store, thrown lookup, or a
 *    non-string result degrades to `''` — the path is never fabricated.
 */
export function resolveWorkspacePath(
  workspace: Pick<MobileWorkspace, 'path' | 'defaultEnvironmentId'>,
  readMainDirectory?: WorkspaceMainDirectoryReader,
): string {
  if (typeof workspace.path === 'string' && workspace.path.length > 0) return workspace.path
  const environmentId = workspace.defaultEnvironmentId
  if (typeof environmentId !== 'string' || environmentId.length === 0 || readMainDirectory === undefined) return ''
  try {
    const resolved: unknown = readMainDirectory(environmentId)
    return typeof resolved === 'string' && resolved.length > 0 ? resolved : ''
  } catch {
    return ''
  }
}

/**
 * Whether a workspace is the phone Workspace. The canonical path of
 * `<cwd>/DshMobile/phone-sessions` is authoritative; a pre-existing workspace
 * already titled `手机端` is also treated as phone so `ensurePhoneWorkspace`
 * reuse and scope filtering never disagree about the same record.
 *
 * Callers feeding v3 records (no `path` field) resolve the path first via
 * `resolveWorkspacePath` and pass it here, so path detection stays precise.
 */
export function isPhoneWorkspace(
  workspace: Pick<MobileWorkspace, 'title' | 'path'>,
  cwd: string,
): boolean {
  if (workspace.title === PHONE_WORKSPACE_TITLE) return true
  // 0.4.0-rc.2: without a string path (path lives behind
  // defaultEnvironmentId -> environments.mainDirectory), fall back to the
  // title check above only.
  if (typeof workspace.path !== 'string' || workspace.path.length === 0) return false
  return canonicalizeWorkspacePath(workspace.path) === canonicalizeWorkspacePath(phoneWorkspacePath(cwd))
}

/**
 * Ensure the phone Workspace exists and return it.
 *
 * Reuse order:
 *  1. an existing workspace whose canonical path equals the phone path;
 *  2. an existing workspace titled `手机端` (title duplicate);
 *  3. otherwise create one via `workspaceRegistry.create(path, title)`.
 *
 * The directory is created recursively first because DSH `create` requires an
 * existing directory. DSH's own registry serializes `create` writes and reuses
 * by canonical path, so repeated or concurrent calls cannot create duplicates.
 */
export async function ensurePhoneWorkspace(
  registry: MobileWorkspaceRegistryApi,
  cwd: string,
  readMainDirectory?: WorkspaceMainDirectoryReader,
): Promise<MobileWorkspace> {
  const target = phoneWorkspacePath(cwd)
  mkdirSync(target, { recursive: true })
  const canonicalTarget = canonicalizeWorkspacePath(target)
  const workspaces = registry.list()
  // 0.4.0-rc.2: entities expose no path; reuse resolves it via the registry
  // environments store when reachable (readMainDirectory), otherwise falls
  // through to the title reuse and create fallback below.
  const byPath = workspaces.find(
    workspace => {
      const resolved = resolveWorkspacePath(workspace, readMainDirectory)
      return resolved.length > 0 && canonicalizeWorkspacePath(resolved) === canonicalTarget
    },
  )
  if (byPath !== undefined) return byPath
  const byTitle = workspaces.find(workspace => workspace.title === PHONE_WORKSPACE_TITLE)
  if (byTitle !== undefined) return byTitle
  return await registry.create(target, PHONE_WORKSPACE_TITLE)
}
