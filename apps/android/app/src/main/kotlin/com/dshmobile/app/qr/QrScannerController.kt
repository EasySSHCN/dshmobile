package com.dshmobile.app.qr

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * CameraX Preview + ImageAnalysis（YUV → ZXing QR）控制器（设计项：CameraX + ZXing core，无 ML Kit/GMS）。
 * 使用：由 QrScanActivity/阶段 扫码页创建，传入 LifecycleOwner 与 PreviewView；
 * start() 后首帧识别为 QR 即回调一次 onResult(rawText) 并停止分析；取消/超时/无相机权限由 Activity 处理。
 * 线程：分析在单线程 executor；结果/错误回主线程。
 */
class QrScannerController(
    private val context: Context,
    private val lifecycleOwner: LifecycleOwner,
    private val previewView: PreviewView,
) {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "dsh-qr-scan").apply { isDaemon = true }
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var stopped = false

    @Volatile
    private var delivered = false

    private var provider: ProcessCameraProvider? = null

    fun start(onResult: (String) -> Unit, onError: (String) -> Unit) {
        val future = ProcessCameraProvider.getInstance(context)
        future.addListener({
            if (stopped) return@addListener
            try {
                val cameraProvider = future.get()
                provider = cameraProvider
                val preview = Preview.Builder().build().also {
                    it.setSurfaceProvider(previewView.surfaceProvider)
                }
                val analysis = ImageAnalysis.Builder()
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .build()
                analysis.setAnalyzer(executor) { image ->
                    if (stopped || delivered) {
                        image.close()
                        return@setAnalyzer
                    }
                    var text: String? = null
                    try {
                        val plane = image.planes[0]
                        val buffer = plane.buffer
                        val bytes = ByteArray(buffer.remaining())
                        buffer.get(bytes)
                        text = ZxingQrDecoder.decodeYuv(
                            bytes, image.width, image.height, plane.rowStride, image.imageInfo.rotationDegrees,
                        )
                    } catch (_: Exception) {
                        text = null
                    } finally {
                        image.close()
                    }
                    val found = text
                    if (found != null && !delivered && !stopped) {
                        delivered = true
                        mainHandler.post { if (!stopped) onResult(found) }
                    }
                }
                cameraProvider.unbindAll()
                cameraProvider.bindToLifecycle(
                    lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis,
                )
            } catch (e: Exception) {
                mainHandler.post { if (!stopped) onError(QrScanContract.ERROR_CAMERA_UNAVAILABLE) }
            }
        }, ContextCompat.getMainExecutor(context))
    }

    /** 停止分析并解绑相机（Activity onPause/onDestroy/结果返回后调用；可重复调用）。 */
    fun stop() {
        if (stopped) return
        stopped = true
        try {
            provider?.unbindAll()
        } catch (_: Exception) {
        }
        provider = null
        try {
            executor.shutdownNow()
        } catch (_: Exception) {
        }
    }
}
