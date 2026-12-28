package com.dshmobile.app.diag

import com.dshmobile.core.common.Diagnostics
import java.io.File

/**
 * 诊断环的私有文件持久化（M3）：写入 App 私有目录 `files/diag/events.jsonl`（无存储权限、不导出到外部）。
 *
 *  - 只接收 [DiagSink] 已脱敏的固定字段行（再次拒绝空行/超长行/含换行符的行，防注入）；
 *  - 最多保留 [maxLines] 行（默认 [Diagnostics.RING_CAPACITY]），超出丢最旧（重写临时文件后替换）；
 *  - [read] 只读；[clear] 删除文件；IO 异常全部吞掉（诊断失败不影响业务）。
 *
 * CH-A debug 验证件取证（只读）：`adb exec-out run-as com.dshmobile.app cat files/diag/events.jsonl`
 */
class DiagFileStore(
    private val file: File,
    private val maxLines: Int = Diagnostics.RING_CAPACITY,
) : DiagStore {
    private val lock = Any()
    private val maxEntries: Int = maxLines.coerceAtLeast(1)

    override fun append(line: String) {
        if (line.isEmpty() || line.length > Diagnostics.LINE_MAX_CHARS) return
        if (line.contains('\n') || line.contains('\r')) return
        synchronized(lock) {
            try {
                val lines = ArrayList(readLinesLocked())
                lines.add(line)
                while (lines.size > maxEntries) lines.removeAt(0)
                writeLocked(lines)
            } catch (_: Exception) {
                // 诊断失败不影响业务
            }
        }
    }

    override fun read(): List<String> = synchronized(lock) {
        try {
            readLinesLocked()
        } catch (_: Exception) {
            emptyList()
        }
    }

    override fun clear() {
        synchronized(lock) {
            try {
                if (file.exists()) file.delete()
            } catch (_: Exception) {
                // 诊断失败不影响业务
            }
        }
    }

    private fun readLinesLocked(): List<String> {
        if (!file.isFile) return emptyList()
        return file.readLines(Charsets.UTF_8).filter { it.isNotBlank() }.takeLast(maxEntries)
    }

    private fun writeLocked(lines: List<String>) {
        val parent = file.parentFile
        if (parent != null && !parent.exists()) parent.mkdirs()
        val text = lines.joinToString("\n")
        val tmp = File(parent, file.name + ".tmp")
        tmp.writeText(text, Charsets.UTF_8)
        if (file.exists()) file.delete()
        if (!tmp.renameTo(file)) {
            file.writeText(text, Charsets.UTF_8)
            tmp.delete()
        }
    }
}
