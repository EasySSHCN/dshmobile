package com.dshmobile.app.model

/**
 * 待发送图片草稿纯逻辑（对齐 Harmony model/ImageDraft.ets 的限制与文案）。
 * 最多 4 张、单张 ≤4MiB、合计 ≤8MiB；JPEG ≤2048px，已移除 EXIF/GPS（由 Android 压缩器重编码保证）。
 */
data class PickedImage(
    val name: String,
    val mediaType: String,
    val base64: String,
    val byteLength: Int,
    val width: Int,
    val height: Int,
)

data class DraftSummary(val count: Int, val maxCount: Int, val totalBytes: Long, val canSend: Boolean)

object ImageDraftLogic {
    const val MAX_COUNT = 4
    const val MAX_IMAGE_BYTES = 4 * 1024 * 1024
    const val MAX_TOTAL_IMAGE_BYTES = 8 * 1024 * 1024
    const val MAX_EDGE_PX = 2048
    const val TOO_MANY_TEXT = "未添加图片：已达上限（最多 4 张、单张 ≤4MiB、合计 ≤8MiB）"
    const val OVER_LIMIT_TEXT = "图片超出限制（最多 4 张、单张 ≤4MiB、合计 ≤8MiB）"
    const val SUMMARY_PREFIX = "待发送图片"
    const val SUMMARY_SUFFIX = "（JPEG ≤2048px，已移除 EXIF/GPS）"
    const val LARGE_PREVIEW_TEXT = "大图预览（点按此处或再次点按缩略图关闭）"
    const val SEND_IMAGE_TEXT = "发送图片"
    const val CLEAR_TEXT = "清除"

    fun summarizeDraft(images: List<PickedImage>): DraftSummary {
        val total = images.sumOf { it.byteLength.toLong() }
        val within = images.size <= MAX_COUNT && images.all { it.byteLength in 1..MAX_IMAGE_BYTES } && total <= MAX_TOTAL_IMAGE_BYTES
        return DraftSummary(images.size, MAX_COUNT, total, images.isNotEmpty() && within)
    }

    /** 合并新选图片：遵守数量/单张/合计限制；返回可合并后的列表（不能加入的丢弃）。 */
    fun appendDraftImages(existing: List<PickedImage>, incoming: List<PickedImage>): List<PickedImage> {
        val out = existing.toMutableList()
        for (img in incoming) {
            if (out.size >= MAX_COUNT) break
            if (img.byteLength <= 0 || img.byteLength > MAX_IMAGE_BYTES) continue
            val total = out.sumOf { it.byteLength.toLong() } + img.byteLength
            if (total > MAX_TOTAL_IMAGE_BYTES) continue
            out.add(img)
        }
        return out
    }

    fun removeDraftImageAt(images: List<PickedImage>, index: Int): List<PickedImage> {
        if (index < 0 || index >= images.size) return images
        return images.filterIndexed { i, _ -> i != index }
    }

    fun formatByteSize(bytes: Long): String {
        if (bytes < 1024) return "$bytes B"
        if (bytes < 1024 * 1024) return String.format("%.1f KB", bytes / 1024.0)
        return String.format("%.2f MB", bytes / (1024.0 * 1024.0))
    }

    fun summaryText(summary: DraftSummary): String =
        "$SUMMARY_PREFIX ${summary.count}/${summary.maxCount} · ${formatByteSize(summary.totalBytes)}$SUMMARY_SUFFIX"
}
