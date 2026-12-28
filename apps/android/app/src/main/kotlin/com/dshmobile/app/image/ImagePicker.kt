package com.dshmobile.app.image

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import android.util.Base64
import com.dshmobile.app.model.ImageDraftLogic
import com.dshmobile.app.model.PickedImage
import java.io.ByteArrayOutputStream

/**
 * 选图（Android Photo Picker / 系统选择器）+ 压缩（对齐 Harmony ImageService / ImageDraft）：
 *  - 最长边缩到 ≤2048px；重新编码为 JPEG（Bitmap.compress 不写 EXIF，EXIF/GPS 自然移除；ImageDecoder 已按 EXIF 方向旋转）；
 *  - 单张 ≤4MiB（质量 85 → 80 → 70 递减尝试，仍超限则继续缩放）；
 *  - 仅内存流转（base64 存内存，不落盘、不日志正文）。
 * 选图器外观 / 无 Photo Picker 时的系统文件选择器属 OS 白名单差异。
 */
object ImageCompressor {
    fun compress(context: Context, uri: Uri): PickedImage? {
        val resolver = context.contentResolver
        val source = ImageDecoder.createSource(resolver, uri)
        val bitmap: Bitmap = try {
            ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val w = info.size.width
                val h = info.size.height
                val maxEdge = maxOf(w, h)
                if (maxEdge > ImageDraftLogic.MAX_EDGE_PX) {
                    val scale = ImageDraftLogic.MAX_EDGE_PX.toFloat() / maxEdge.toFloat()
                    decoder.setTargetSize((w * scale).toInt().coerceAtLeast(1), (h * scale).toInt().coerceAtLeast(1))
                }
            }
        } catch (_: Exception) {
            return null
        }
        // 与 Harmony ImageService 同参：最多 4 轮；质量 85 起、每轮超限 -10 且不低于 50；最长边每轮 ×0.85 且不低于 1024
        val edge = maxOf(bitmap.width, bitmap.height)
        var targetEdge = minOf(edge, ImageDraftLogic.MAX_EDGE_PX)
        var quality = 85
        var bytes: ByteArray? = null
        var outW = bitmap.width
        var outH = bitmap.height
        for (attempt in 0 until 4) {
            val scale = targetEdge.toFloat() / edge.toFloat()
            outW = maxOf(1, Math.round(bitmap.width * scale))
            outH = maxOf(1, Math.round(bitmap.height * scale))
            val frame = if (outW == bitmap.width && outH == bitmap.height) bitmap else Bitmap.createScaledBitmap(bitmap, outW, outH, true)
            val out = ByteArrayOutputStream()
            frame.compress(Bitmap.CompressFormat.JPEG, quality, out)
            val b = out.toByteArray()
            if (frame !== bitmap) { try { frame.recycle() } catch (_: Exception) {} }
            if (b.isNotEmpty() && b.size <= ImageDraftLogic.MAX_IMAGE_BYTES) { bytes = b; break }
            quality = maxOf(50, quality - 10)
            targetEdge = maxOf(1024, Math.floor(targetEdge * 0.85).toInt())
        }
        try { bitmap.recycle() } catch (_: Exception) {}
        val data = bytes ?: return null
        return PickedImage(
            name = "image.jpg", mediaType = "image/jpeg",
            base64 = Base64.encodeToString(data, Base64.NO_WRAP),
            byteLength = data.size, width = outW, height = outH,
        )
    }
}
