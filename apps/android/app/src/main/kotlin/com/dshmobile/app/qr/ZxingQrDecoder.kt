package com.dshmobile.app.qr

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.Result
import com.google.zxing.common.HybridBinarizer

/**
 * ZXing core 解码（仅 QR；无 ML Kit / 无 GMS 依赖，设计项）。
 * 只做「图像 → 原始文本」，不 trim、不重序列化：后续由 core PairingScanLogic 判定 v1/v2/非法。
 * 尝试解码失败返回 null（继续下一帧）；不抛异常到相机分析线程。
 */
object ZxingQrDecoder {
    private fun hints(): Map<DecodeHintType, Any> = mapOf(
        DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
        DecodeHintType.TRY_HARDER to true,
        DecodeHintType.CHARACTER_SET to "UTF-8",
    )

    /** 纯亮度/RGB 解码（可 JVM 单测：用 QRCodeWriter 生成矩阵 → RGBLuminanceSource）。 */
    fun decodeArgb(width: Int, height: Int, argbPixels: IntArray): String? {
        if (width <= 0 || height <= 0 || argbPixels.size < width * height) return null
        return try {
            val source = RGBLuminanceSource(width, height, argbPixels)
            decodeSource(source)
        } catch (_: Exception) {
            null
        }
    }

    private fun decodeSource(source: com.google.zxing.LuminanceSource): String? {
        val bitmap = BinaryBitmap(HybridBinarizer(source))
        val reader = MultiFormatReader()
        return try {
            val result: Result = reader.decode(bitmap, hints())
            if (result.barcodeFormat != BarcodeFormat.QR_CODE) null else result.text
        } catch (_: Exception) {
            null
        } finally {
            reader.reset()
        }
    }

    /**
     * CameraX ImageAnalysis 的 YUV_420_888（Y 平面）解码。
     * @param yBytes Y 平面数据（rowStride 可能大于 width；按行拷贝出紧凑 width*height）
     * @param rotationDegrees 图像相对屏幕的旋转（0/90/180/270，顺时针）；非 0 时旋转亮度图后再解码
     */
    fun decodeYuv(yBytes: ByteArray, width: Int, height: Int, rowStride: Int, rotationDegrees: Int): String? {
        if (width <= 0 || height <= 0) return null
        if (rowStride < width || yBytes.size < rowStride * (height - 1) + width) return null
        val y = ByteArray(width * height)
        if (rowStride == width) {
            System.arraycopy(yBytes, 0, y, 0, width * height)
        } else {
            for (row in 0 until height) {
                System.arraycopy(yBytes, row * rowStride, y, row * width, width)
            }
        }
        val rotated = when (((rotationDegrees % 360) + 360) % 360) {
            90 -> rotate90(y, width, height)
            180 -> rotate180(y, width, height)
            270 -> rotate270(y, width, height)
            else -> Rotated(y, width, height)
        }
        return try {
            val source = PlanarYUVLuminanceSource(
                rotated.bytes, rotated.width, rotated.height, 0, 0, rotated.width, rotated.height, false,
            )
            decodeSource(source)
        } catch (_: Exception) {
            null
        }
    }

    private class Rotated(val bytes: ByteArray, val width: Int, val height: Int)

    private fun rotate90(src: ByteArray, w: Int, h: Int): Rotated {
        // 顺时针 90°：dst[x'=h-1-y][y'=x]
        val dst = ByteArray(w * h)
        val nw = h
        for (y in 0 until h) for (x in 0 until w) {
            dst[x * nw + (h - 1 - y)] = src[y * w + x]
        }
        return Rotated(dst, h, w)
    }

    private fun rotate180(src: ByteArray, w: Int, h: Int): Rotated {
        val dst = ByteArray(w * h)
        for (i in 0 until w * h) dst[w * h - 1 - i] = src[i]
        return Rotated(dst, w, h)
    }

    private fun rotate270(src: ByteArray, w: Int, h: Int): Rotated {
        // 顺时针 270°（逆时针 90°）：dst[x'=y][y'=w-1-x]
        val dst = ByteArray(w * h)
        val nw = h
        for (y in 0 until h) for (x in 0 until w) {
            dst[(w - 1 - x) * nw + y] = src[y * w + x]
        }
        return Rotated(dst, h, w)
    }
}
