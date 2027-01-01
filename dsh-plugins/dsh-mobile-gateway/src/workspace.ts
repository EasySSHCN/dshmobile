import { mkdirSync, realpathSync } from 'node:fs'
import path from 'node:path'
import type { MobileWorkspace, MobileWorkspaceRegistryApi } from './types.js'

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

/**
 * Whether a workspace is the phone Workspace. The canonical path of
 * `<cwd>/DshMobile/phone-sessions` is authoritative; a pre-existing workspace
 * already titled `手机端` is also treated as phone so `ensurePhoneWorkspace`
 * reuse and scope filtering never disagree about the same record.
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
): Promise<MobileWorkspace> {
  const target = phoneWorkspacePath(cwd)
  mkdirSync(target, { recursive: true })
  const canonicalTarget = canonicalizeWorkspacePath(target)
  const workspaces = registry.list()
  // 0.4.0-rc.2: entities expose no path; path-based reuse only applies when
  // a string path is present (0.2.x views), otherwise fall through to the
  // title reuse and create fallback below.
  const byPath = workspaces.find(
    workspace => typeof workspace.path === 'string'
      && canonicalizeWorkspacePath(workspace.path) === canonicalTarget,
  )
  if (byPath !== undefined) return byPath
  const byTitle = workspaces.find(workspace => workspace.title === PHONE_WORKSPACE_TITLE)
  if (byTitle !== undefined) return byTitle
  return await registry.create(target, PHONE_WORKSPACE_TITLE)
}
