import { randomBytes } from 'node:crypto'
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import path from 'node:path'
import type { InstanceFile } from './types.js'

/**
 * Write the instance file atomically: a same-directory temp file is written
 * with user-only permissions, then renamed over the target.
 */
export async function writeInstanceFile(filePath: string, value: InstanceFile): Promise<void> {
  const dir = path.dirname(filePath)
  await mkdir(dir, { recursive: true })
  const tmp = path.join(dir, `.${path.basename(filePath)}.${process.pid}.${randomBytes(6).toString('hex')}.tmp`)
  try {
    await writeFile(tmp, `${JSON.stringify(value)}\n`, { encoding: 'utf8', mode: 0o600 })
    await rename(tmp, filePath)
  } catch (error) {
    await rm(tmp, { force: true }).catch(() => undefined)
    throw error
  }
}

/** Remove the file only when it still carries this instance's id. */
export async function removeInstanceFileIfOwned(filePath: string, instanceId: string): Promise<boolean> {
  try {
    const raw = await readFile(filePath, 'utf8')
    const parsed: unknown = JSON.parse(raw)
    if (
      typeof parsed === 'object'
      && parsed !== null
      && 'instanceId' in parsed
      && (parsed as { readonly instanceId?: unknown }).instanceId === instanceId
    ) {
      await rm(filePath, { force: true })
      return true
    }
  } catch {
    // Missing or unreadable file: nothing to remove.
  }
  return false
}
