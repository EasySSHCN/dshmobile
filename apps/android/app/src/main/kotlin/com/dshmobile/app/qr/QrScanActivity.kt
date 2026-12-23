package com.dshmobile.app.qr

import android.Manifest
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.view.PreviewView

/**
 * 全屏扫码页（CameraX PreviewView + ZXing；仅 QR；自定义 UI 与鸿蒙扫码页外观对齐由 阶段 做样式细化）。
 *  - 结果契约见 [QrScanContract]：成功回传原始文本（未 trim/未重序列化）；取消/无权限/超时/相机不可用回错误码；
 *  - 权限最小化：仅 CAMERA（运行时申请；不申请存储/位置）；权限被拒 → 返回 camera_permission_denied，
 *    调用方按 [QrScanContract.CAMERA_PERMISSION_DENIED_HINT] 引导（可用“粘贴 JSON”备选）；
 *  - 超时默认 60s（可经 intent timeoutMs 覆盖）→ scan_timeout；
 *  - 首帧识别成功后立即停止分析并关闭页面（防重复提交）；不打印/不日志二维码内容。
 */
class QrScanActivity : ComponentActivity() {
    private var controller: QrScannerController? = null
    private var previewView: PreviewView? = null
    private lateinit var hintView: TextView
    private val handler = Handler(Looper.getMainLooper())
    private var finished = false
    private var permissionRequested = false

    private val cameraPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) startScanner() else finishWithError(QrScanContract.ERROR_PERMISSION_DENIED)
    }

    private val timeoutRunnable = Runnable { finishWithError(QrScanContract.ERROR_TIMEOUT) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val timeoutMs = intent.getLongExtra("timeoutMs", QrScanContract.DEFAULT_TIMEOUT_MS)
            .coerceIn(5_000L, 300_000L)

        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        val preview = PreviewView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT,
            )
        }
        root.addView(preview)
        previewView = preview

        val bottom = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(32, 24, 32, 48)
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM,
            )
        }
        hintView = TextView(this).apply {
            text = "将二维码放入框内，即可自动扫描"
            setTextColor(Color.WHITE)
            textSize = 16f
            gravity = Gravity.CENTER
        }
        bottom.addView(hintView)
        val cancel = Button(this).apply {
            text = "取消"
            setOnClickListener { finishWithError(QrScanContract.ERROR_CANCELLED) }
        }
        bottom.addView(cancel)
        root.addView(bottom)
        setContentView(root)

        handler.postDelayed(timeoutRunnable, timeoutMs)

        if (QrScanContract.isCameraGranted(this)) {
            startScanner()
        } else {
            hintView.text = QrScanContract.CAMERA_RATIONALE
            if (!permissionRequested) {
                permissionRequested = true
                cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
            }
        }
    }

    private fun startScanner() {
        if (finished) return
        val preview = previewView ?: return
        val c = QrScannerController(applicationContext, this, preview)
        controller = c
        c.start(
            onResult = { text -> finishWithText(text) },
            onError = { code -> finishWithError(code) },
        )
    }

    override fun onPause() {
        super.onPause()
        // 退后台/离开页面即停止相机分析（不保留相机占用）
        controller?.stop()
        controller = null
    }

    override fun onDestroy() {
        handler.removeCallbacks(timeoutRunnable)
        controller?.stop()
        controller = null
        super.onDestroy()
    }

    private fun finishWithText(text: String) {
        if (finished) return
        finished = true
        controller?.stop()
        setResult(RESULT_OK, Intent().putExtra(QrScanContract.EXTRA_RAW_TEXT, text))
        finish()
    }

    private fun finishWithError(code: String) {
        if (finished) return
        finished = true
        controller?.stop()
        setResult(RESULT_CANCELED, Intent().putExtra(QrScanContract.EXTRA_ERROR, code))
        finish()
    }
}
