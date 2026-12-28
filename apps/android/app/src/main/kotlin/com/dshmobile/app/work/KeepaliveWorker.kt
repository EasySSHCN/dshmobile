package com.dshmobile.app.work

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import com.dshmobile.app.AppContainer
import com.dshmobile.app.BuildConfig
import com.dshmobile.app.model.KeepaliveLogic
import com.dshmobile.app.net.RelayClient
import com.dshmobile.app.service.KeepaliveService
import com.dshmobile.app.settings.SettingsStore
import com.dshmobile.app.settings.settingsDataStore
import com.dshmobile.core.relay.RelayLogic
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.resume

/**
 * 0.3.0 保活二期 WorkManager 周期探测兜底（系统下限 ≥15min；非 off 档、档位窗口内、前台服务未运行时）：
 *  - 探测 = 一次 relay 设备通道连接尝试（device.hello → device.welcome 认证即完成），不发多余应用帧；
 *  - 连接即探测，对 relay deviceBurst=10 / 60rpm 安全余量远大于 10×；
 *  - 前台服务活着时直接跳过；不承载 OTA 下载（设计稿排除项）。
 */
class KeepaliveWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {
    override suspend fun doWork(): Result {
        val store = SettingsStore(applicationContext.settingsDataStore)
        val mode = try { store.snapshot().keepaliveMode } catch (_: Exception) { KeepaliveLogic.MODE_OFF }
        if (KeepaliveLogic.normalizeKeepaliveMode(mode) == KeepaliveLogic.MODE_OFF) return Result.success()
        if (KeepaliveService.running) return Result.success()
        val container = AppContainer.get(applicationContext)
        val record = try { container.secureStore.loadPairedRecord() } catch (_: Exception) { null }
        val firstDisconnectAt = try { store.keepaliveFirstDisconnectAt() } catch (_: Exception) { 0L }
        if (!KeepaliveLogic.workerShouldProbe(
                mode = mode, firstDisconnectAtMs = firstDisconnectAt, nowMs = System.currentTimeMillis(),
                serviceRunning = KeepaliveService.running, paired = record != null,
            )
        ) return Result.success()
        // 探测连接（认证成功即完成；终态/超时不算成功也不无限重试——WorkManager 下周期再来）。
        val relay = RelayClient(allowLocalhostWs = BuildConfig.DEBUG)
        val authenticated = withTimeoutOrNull(PROBE_TIMEOUT_MS) {
            suspendCancellableCoroutine { cont ->
                try {
                    relay.connect(
                        RelayLogic.deviceEndpointFromPairing(record!!.relayUrl),
                        record.relayToken,
                        record.deviceId,
                        object : RelayClient.Callbacks {
                            var done = false
                            override fun onState(state: String, detail: String) {
                                if (!done && (state == "authenticated" || state == "offline" || state == "error")) {
                                    done = true
                                    if (cont.isActive) cont.resume(state == "authenticated")
                                }
                            }
                        },
                    )
                } catch (_: Exception) {
                    if (cont.isActive) cont.resume(false)
                }
            }
        }
        try { relay.close() } catch (_: Exception) {}
        return if (authenticated == true) Result.success() else Result.retry()
    }

    companion object {
        const val UNIQUE_NAME = "dshmobile-keepalive-probe"
        const val PROBE_TIMEOUT_MS = 20_000L
    }
}
