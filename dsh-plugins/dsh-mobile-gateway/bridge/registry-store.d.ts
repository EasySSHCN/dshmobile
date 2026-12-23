export interface RegistryEntry {
    readonly deviceId: string;
    readonly tokenHash: string;
}
export interface RegistrySnapshotParseResult {
    readonly ok: boolean;
    readonly instanceId?: string;
    readonly entries?: readonly RegistryEntry[];
}
/** 快照序列化（纯函数，主机可复算）。 */
export declare function serializeRegistrySnapshot(instanceId: string, entries: readonly RegistryEntry[]): string;
/**
 * 快照解析（纯函数，主机可复算）：任何形状异常 → ok:false 整体拒收。
 * 空 devices 合法（吊销到 0 台的中间态快照）。
 */
export declare function parseRegistrySnapshot(text: string): RegistrySnapshotParseResult;
/** 注册表快照落盘（原子写：tmp + rename；目录缺失自动创建；失败返回 false 不抛）。 */
export declare class RegistryPersistence {
    private readonly filePath;
    constructor(filePath: string);
    get path(): string;
    /**
     * 回载：仅当快照 instanceId 与当前 gateway 实例一致才返回条目；
     * 形状异常/实例不匹配 → 空数组（调用方不水合）。
     */
    load(instanceId: string): readonly RegistryEntry[];
    save(instanceId: string, entries: readonly RegistryEntry[]): boolean;
    /** 清除快照（gateway 实例变更/显式清注册表时调用；文件不存在视作成功）。 */
    clear(): boolean;
}
