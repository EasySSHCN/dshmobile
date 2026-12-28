/**
 * registry-store.ts：前期裁定 注册表落盘持久化（A 根修主方案，协调方 2026-12-23 裁定）。
 *
 * 根因（实证）：gateway `BridgeCommandQueue` 为纯内存队列（dist/e2e/service.js:79），
 * device.register 仅在配对完成时 enqueue 且 ack 即移除——bridge 重启（gateway 存活）
 * 后注册表无法重水合 → lan_offer 永久跳广播（B 热修空表守卫）。
 *
 * 方案：device.register/revoke 水合后把注册表快照原子落盘（绑定 gateway instanceId）；
 * bridge 启动/发现同一 instanceId 时回载。跨 gateway 实例（instanceId 变更）不回载
 * 且清空快照（applyGatewayIdentity 既有 clearRegistry 语义不动）。
 *
 * 原子性：写临时文件后 rename（同目录原子替换）；任何读侧形状异常 → 整体拒收
 * （不部分水合——半截注册表比空注册表更危险：会误导 lan_offer 广播）。
 */
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';

export interface RegistryEntry {
  readonly deviceId: string;
  readonly tokenHash: string;
}

export interface RegistrySnapshotParseResult {
  readonly ok: boolean;
  readonly instanceId?: string;
  readonly entries?: readonly RegistryEntry[];
}

/** relayTokenHash 形状（与 gateway.ts TOKEN_HASH_RE / relay crypto hashRelayToken 输出一致）。 */
const TOKEN_HASH_RE = /^[A-Za-z0-9_-]{43}$/;

function isSafeId(value: unknown): value is string {
  return typeof value === 'string' && /^[A-Za-z0-9_-]{8,64}$/.test(value);
}

function isSafeInstanceId(value: unknown): value is string {
  return typeof value === 'string' && value.length > 0 && value.length <= 128;
}

/** 快照序列化（纯函数，主机可复算）。 */
export function serializeRegistrySnapshot(instanceId: string, entries: readonly RegistryEntry[]): string {
  return JSON.stringify({ v: 1, instanceId, devices: entries.map((e) => ({ deviceId: e.deviceId, tokenHash: e.tokenHash })) });
}

/**
 * 快照解析（纯函数，主机可复算）：任何形状异常 → ok:false 整体拒收。
 * 空 devices 合法（吊销到 0 台的中间态快照）。
 */
export function parseRegistrySnapshot(text: string): RegistrySnapshotParseResult {
  let view: unknown;
  try {
    view = JSON.parse(text);
  } catch {
    return { ok: false };
  }
  if (typeof view !== 'object' || view === null || Array.isArray(view)) return { ok: false };
  const obj = view as Record<string, unknown>;
  if (obj.v !== 1) return { ok: false };
  if (!isSafeInstanceId(obj.instanceId)) return { ok: false };
  if (!Array.isArray(obj.devices)) return { ok: false };
  const entries: RegistryEntry[] = [];
  for (const item of obj.devices) {
    if (typeof item !== 'object' || item === null || Array.isArray(item)) return { ok: false };
    const rec = item as Record<string, unknown>;
    if (!isSafeId(rec.deviceId)) return { ok: false };
    if (typeof rec.tokenHash !== 'string' || !TOKEN_HASH_RE.test(rec.tokenHash)) return { ok: false };
    entries.push({ deviceId: rec.deviceId, tokenHash: rec.tokenHash });
  }
  return { ok: true, instanceId: obj.instanceId, entries };
}

/** 注册表快照落盘（原子写：tmp + rename；目录缺失自动创建；失败返回 false 不抛）。 */
export class RegistryPersistence {
  private readonly filePath: string;

  constructor(filePath: string) {
    this.filePath = filePath;
  }

  get path(): string {
    return this.filePath;
  }

  /**
   * 回载：仅当快照 instanceId 与当前 gateway 实例一致才返回条目；
   * 形状异常/实例不匹配 → 空数组（调用方不水合）。
   */
  load(instanceId: string): readonly RegistryEntry[] {
    let text: string;
    try {
      text = readFileSync(this.filePath, 'utf8').replace(/^\uFEFF/, '');
    } catch {
      return [];
    }
    const parsed = parseRegistrySnapshot(text);
    if (!parsed.ok || parsed.instanceId !== instanceId || parsed.entries === undefined) {
      return [];
    }
    return parsed.entries;
  }

  save(instanceId: string, entries: readonly RegistryEntry[]): boolean {
    try {
      mkdirSync(path.dirname(this.filePath), { recursive: true });
      const tmp = `${this.filePath}.tmp-${process.pid}`;
      writeFileSync(tmp, serializeRegistrySnapshot(instanceId, entries), 'utf8');
      renameSync(tmp, this.filePath);
      return true;
    } catch {
      return false;
    }
  }

  /** 清除快照（gateway 实例变更/显式清注册表时调用；文件不存在视作成功）。 */
  clear(): boolean {
    try {
      rmSync(this.filePath, { force: true });
      return true;
    } catch {
      return false;
    }
  }
}
