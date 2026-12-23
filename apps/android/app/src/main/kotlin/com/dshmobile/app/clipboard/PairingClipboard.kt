package com.dshmobile.app.clipboard

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.PersistableBundle

/** 剪贴板端口（JVM 测试用内存替身；生产 = PairingClipboard）。 */
interface ClipboardPort {
    fun writeRawText(raw: String): Boolean
    fun readText(): String?
    fun clear(): Boolean
}

/**
 * 系统剪贴板（Android ClipboardManager；不申请任何读剪贴板权限，前台 Activity 内用户手势触发读取）。
 *
 *  - 写入：ClipData.newPlainText + 原始文本（逐字节，不 trim/不重序列化），仅由 PairingScanHandoff 在
 *    core PairingScanLogic 判定为合法 DSH 载荷后调用；API 33+ 在 ClipDescription extras 设
 *    EXTRA_IS_SENSITIVE=true（降低系统剪贴板预览暴露配对秘密）；不打印/不日志内容。
 *  - 读取（粘贴 JSON 备选）：仅当 hasPrimaryClip 且首项 coerceToText 成功；Android 10+ 仅前台可读，
 *    系统可能显示“已粘贴”提示（OS 白名单，文档已记录）。
 *  - 清除：API 28+ ClipboardManager.clearPrimaryClip()。
 */
class PairingClipboard(context: Context) : ClipboardPort {
    private val manager: ClipboardManager =
        context.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    override fun writeRawText(raw: String): Boolean {
        return try {
            val clip = ClipData.newPlainText(LABEL, raw)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val extras = PersistableBundle()
                extras.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
                clip.description.extras = extras
            }
            manager.setPrimaryClip(clip)
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun readText(): String? {
        return try {
            if (!manager.hasPrimaryClip()) return null
            val clip = manager.primaryClip ?: return null
            if (clip.itemCount == 0) return null
            clip.getItemAt(0).coerceToText(managerContext())?.toString()
        } catch (_: Exception) {
            null
        }
    }

    override fun clear(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                manager.clearPrimaryClip()
                true
            } else {
                manager.setPrimaryClip(ClipData.newPlainText(LABEL, ""))
                true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun managerContext(): Context = appContext

    private var appContext: Context = context.applicationContext

    companion object {
        /** 剪贴板标签（不含任何配对内容/秘密）。 */
        const val LABEL = "DSH pairing"
    }
}
