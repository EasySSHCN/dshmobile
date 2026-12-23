package com.dshmobile.app.qr

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat

/**
 * 扫码结果契约（QrScanActivity ↔ 阶段 配对页）：
 *  - 成功：RESULT_OK + EXTRA_RAW_TEXT（二维码解码原始文本，未 trim/未重序列化）
 *  - 取消/失败：RESULT_CANCELED（或 RESULT_OK 带 EXTRA_ERROR）：
 *      cancelled / camera_permission_denied / scan_timeout / camera_unavailable / scan_failed
 *  - 只有合法 DSH 载荷才会写剪贴板/填框/自动提交（由 PairingScanHandoff + core PairingScanLogic 判定）；
 *    非 DSH/过期/非法 QR 的提示文案由 core PairingScanLogic 给出（与 Harmony 同源）。
 */
object QrScanContract {
    const val EXTRA_RAW_TEXT = "dshmobile.scan.RAW_TEXT"
    const val EXTRA_ERROR = "dshmobile.scan.ERROR"

    const val ERROR_CANCELLED = "cancelled"
    const val ERROR_PERMISSION_DENIED = "camera_permission_denied"
    const val ERROR_TIMEOUT = "scan_timeout"
    const val ERROR_CAMERA_UNAVAILABLE = "camera_unavailable"
    const val ERROR_SCAN_FAILED = "scan_failed"

    const val DEFAULT_TIMEOUT_MS = 60_000L
    const val REQUEST_CODE_CAMERA = 4101

    /** 应用内扫码说明（与 Harmony B 方案同源；阶段 配对页在拉起扫码前显示）。 */
    const val CAMERA_RATIONALE = "相机仅用于扫描电脑端配对二维码；不拍照、不保存、不上传。"
    /** Android 独有的首次系统相机授权弹窗（白名单）；拒绝后引导文案（阶段 可微调，两端统一口径由文档记录）。 */
    const val CAMERA_PERMISSION_DENIED_HINT = "未授予相机权限，无法扫码；可改用“粘贴 JSON”配对，或到系统设置中开启相机权限。"

    fun isCameraGranted(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    fun requestCamera(activity: Activity) {
        ActivityCompat.requestPermissions(activity, arrayOf(Manifest.permission.CAMERA), REQUEST_CODE_CAMERA)
    }

    fun newIntent(context: Context, timeoutMs: Long = DEFAULT_TIMEOUT_MS): Intent =
        Intent(context, QrScanActivity::class.java).apply {
            putExtra("timeoutMs", timeoutMs)
        }
}
