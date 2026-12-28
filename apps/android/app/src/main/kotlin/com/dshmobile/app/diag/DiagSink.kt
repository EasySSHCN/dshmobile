package com.dshmobile.app.diag

import com.dshmobile.core.common.Diagnostics

/**
 * 诊断持久化端口（生产 = [DiagFileStore]；JVM 测试 = 内存替身）。
 * 只接收 [DiagSink] 已脱敏的固定字段 JSON 行；不接收任何原值/正文/token/证书。
 */
interface DiagStore {
    fun append(line: String)
    fun read(): List<String>
    fun clear()
}

/** 无持久化（JVM 单测/默认依赖）：只保留内存环。 */
object NoDiagStore : DiagStore {
    override fun append(line: String) {}
    override fun read(): List<String> = emptyList()
    override fun clear() {}
}

/**
 * 脱敏诊断 event 环（Android 直连 P0 · M3，2026-12-25）。
 *
 *  - 仅在 `diagnosticLogging` 开启时记录（开关由 AppController 同步 `setEnabled`）；
 *  - 每条记录先经 [Diagnostics.encodeLine]：固定事件白名单 + 安全词结果 + 固定五字段，
 *    不记录 token/密钥/证书/指纹/设备标识/会话正文/转写原文/完整 IP；
 *  - 内存环容量默认 [Diagnostics.RING_CAPACITY]（超出丢最旧）；可选持久化到 [DiagStore]；
 *  - 只读：[snapshot]/[exportText]/[count]；可清理：[clear]（同时清内存环与持久化）。
 *  - 线程安全（网络回调线程写、UI 线程读）。
 */
class DiagSink(
    capacity: Int = Diagnostics.RING_CAPACITY,
    private val store: DiagStore = NoDiagStore,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    private val maxEntries: Int = capacity.coerceAtLeast(1)
    private val lock = Any()
    private val ring = ArrayDeque<String>()

    @Volatile
    private var enabled: Boolean = false

    init {
        // 进程重启后回读最近的脱敏行（文件本身只可能由 encodeLine 写入；仍按容量截断）。
        val restored = runCatching { store.read() }.getOrDefault(emptyList())
        for (line in restored.filter { it.isNotEmpty() }.takeLast(maxEntries)) ring.addLast(line)
    }

    /** 诊断开关（对应设置项 diagnosticLogging；默认关，关闭时不记录任何事件）。 */
    fun setEnabled(value: Boolean) {
        enabled = value
    }

    fun isEnabled(): Boolean = enabled

    /**
     * 记录一条诊断事件。关闭时直接丢弃；事件不在白名单/结果非法时按 [Diagnostics.encodeLine] 处理
     * （未知事件丢弃，非法结果词归一为 `invalid`）。
     */
    fun record(event: String, result: String, bytes: Int = 0, durationMs: Long = 0L) {
        if (!enabled) return
        val line = Diagnostics.encodeLine(event, result, bytes, durationMs, now()) ?: return
        synchronized(lock) {
            ring.addLast(line)
            while (ring.size > maxEntries) ring.removeFirst()
        }
        runCatching { store.append(line) }
    }

    /** 只读快照（按写入顺序）。 */
    fun snapshot(): List<String> = synchronized(lock) { ring.toList() }

    fun count(): Int = synchronized(lock) { ring.size }

    /** 导出为换行分隔的脱敏 JSON 行（供设置页复制/CH-A 证据读取）。 */
    fun exportText(): String = snapshot().joinToString("\n")

    /** 清空内存环与持久化（设置页“清空诊断日志”/清除本地数据）。 */
    fun clear() {
        synchronized(lock) { ring.clear() }
        runCatching { store.clear() }
    }
}
