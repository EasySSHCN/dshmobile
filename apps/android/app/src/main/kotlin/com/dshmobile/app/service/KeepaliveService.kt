package com.dshmobile.app.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.dshmobile.app.MainActivity
import com.dshmobile.app.R
import com.dshmobile.app.model.UiTexts

/**
 * 0.3.0 保活二期前台服务（先例 TtsService 模式）：
 *  - 仅 weeks/always 档且用户已确认耗电提示后由 AppViewModel 启动；off/hours/days 档不启动（零回归）；
 *  - 常驻通知（可被用户隐藏，但服务语义不变）+ FOREGROUND_SERVICE_DATA_SYNC（API 34 必需）；
 *  - 常驻 WSS 心跳（OkHttp pingInterval）与自动重连由同进程 RelayClient 承载，本服务提升息屏存活率；
 *  - 不持有/不复制任何 token/密钥；不伪装在线（状态由 hs finish/e2e 实证决定）。
 */
class KeepaliveService : Service() {
    override fun onCreate() {
        super.onCreate()
        running = true
        ensureChannel(this)
        val notification = buildNotification(this)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            running = false
            stopSelf()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        running = true
        return START_STICKY
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        const val CHANNEL_ID = "dshmobile_keepalive"
        const val NOTIFICATION_ID = 4101
        @Volatile
        var running: Boolean = false
            private set

        fun start(context: Context): Boolean {
            return try {
                val intent = Intent(context, KeepaliveService::class.java)
                ContextCompat.startForegroundService(context, intent)
                true
            } catch (_: Exception) {
                false
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, KeepaliveService::class.java))
            } catch (_: Exception) {
            }
        }

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (nm.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                UiTexts.KEEPALIVE_NOTIFICATION_CHANNEL,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = UiTexts.KEEPALIVE_DESC
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
        }

        fun buildNotification(context: Context): Notification {
            val launch = PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            return NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(UiTexts.KEEPALIVE_NOTIFICATION_TITLE)
                .setContentText(UiTexts.KEEPALIVE_NOTIFICATION_TEXT)
                .setContentIntent(launch)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .build()
        }
    }
}
