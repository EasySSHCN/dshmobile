package com.dshmobile.app.state

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.dshmobile.app.AppContainer
import com.dshmobile.app.BuildConfig
import com.dshmobile.app.model.KeepaliveLogic
import com.dshmobile.app.ota.OtaManager
import com.dshmobile.app.service.KeepaliveService
import com.dshmobile.app.voice.AudioRecorder
import com.dshmobile.app.work.KeepaliveWorker
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

/** M2/M4 ViewModel：把 AppContainer 的 M1b 基础设施接到纯 Kotlin 的 AppController 上，并持有 OTA 管理器。 */
class AppViewModel(application: Application) : AndroidViewModel(application) {
    private val container = AppContainer.get(application)
    private val controllerScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    val controller: AppController = AppController(
        settings = SettingsStorePort(container.settingsStore, container.hiddenSessions),
        secure = SecureStorePort(container.secureStore),
        device = DeviceClientPort(container.deviceClient),
        pairing = PairingControllerPort({ container.newPairingController() }, container.relayUrlPolicy),
        tts = TtsServicePort(container.tts),
        clipboard = container.clipboard,
        sound = container.notificationSound,
        scope = controllerScope,
        relayUrlPolicy = container.relayUrlPolicy,
        diagSink = container.diagSink,
    )

    /** OTA M4：独立于会话/配对管线；状态在 Settings 的“检查更新”卡片/弹窗展示。 */
    val ota: OtaManager = OtaManager(
        platform = container.otaPlatform,
        trust = container.otaTrust,
        scope = controllerScope,
    )

    val state = controller.state
    val recorder = AudioRecorder()

    init {
        controllerScope.launch {
            // 启动初始化含 Keystore 解包/创建设备身份与 DataStore 读取：放到 IO，避免主线程首帧阻塞；
            // StateFlow 线程安全，Compose 在主线程收集；TTS 初始化（TextToSpeech 绑定）留在主线程。
            withContext(Dispatchers.IO) { controller.init() }
            controller.initTts()
        }
        // DSHPlug 对接：首次启动生成随机匿名安装 ID（本地持久化，不联网）；正式构建才触发统计上报
        // （opt-in 默认关；关闭时 StatsReporter 直接跳过、不读 anonId、不发请求；失败静默不阻塞启动）。
        controllerScope.launch {
            withContext(Dispatchers.IO) {
                runCatching { container.settingsStore.getOrCreateAnonId() }
                if (!BuildConfig.DEBUG) runCatching { container.statsReporter.onAppStart() }
            }
        }
        // 启动后延迟检查（默认 3s，不阻塞 UI/会话连接）；频率/开关按设置持久化。
        ota.start()
        observeKeepalive()
    }

    /** 用户反馈仓库（DSHPlug 对接：附件上传 → 提交 → 本地回执保存 → 状态查询）。 */
    val feedback: com.dshmobile.app.dshplug.FeedbackRepository get() = container.feedback

    /**
     * 0.3.0 保活二期编排：
     *  - weeks/always 档 + 用户已确认耗电提示 → 前台服务（off/hours/days 不启动，零回归）；
     *  - 任意非 off 档 → 注册 WorkManager 15min 周期探测兜底（前台服务活着时 Worker 空转跳过）；
     *  - 前台服务运行期间按 otaAutoCheck 周期触发 OTA 自动检查（复用 onAutoTimer 到期判定）。
     */
    private fun observeKeepalive() {
        controllerScope.launch {
            controller.state.map { Triple(it.paired, it.settings.keepaliveMode, it.settings.keepaliveServiceConsent) }
                .distinctUntilChanged()
                .collect { (paired, mode, consent) ->
                    val app = getApplication<Application>()
                    val shouldRun = paired && KeepaliveLogic.foregroundServiceEnabled(mode, consent)
                    if (shouldRun) {
                        KeepaliveService.start(app)
                    } else {
                        KeepaliveService.stop(app)
                    }
                    val wm = WorkManager.getInstance(app)
                    if (paired && KeepaliveLogic.normalizeKeepaliveMode(mode) != KeepaliveLogic.MODE_OFF) {
                        val request = PeriodicWorkRequestBuilder<KeepaliveWorker>(
                            KeepaliveLogic.WORKER_INTERVAL_MINUTES, TimeUnit.MINUTES,
                        ).setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
                        wm.enqueueUniquePeriodicWork(KeepaliveWorker.UNIQUE_NAME, ExistingPeriodicWorkPolicy.UPDATE, request)
                    } else {
                        wm.cancelUniqueWork(KeepaliveWorker.UNIQUE_NAME)
                    }
                }
        }
        controllerScope.launch {
            while (true) {
                delay(60_000L)
                if (KeepaliveService.running) {
                    try { ota.onAutoTimer() } catch (_: Exception) {}
                }
            }
        }
    }

    /** 在 UI 协程作用域执行挂起操作（错误由 controller 写入 state，不抛给 UI）。 */
    fun launch(block: suspend () -> Unit) {
        viewModelScope.launch { block() }
    }

    /** MainActivity.onResume：处理“安装未知应用”授权页 / 系统安装器返回。 */
    fun onHostResume() {
        controller.onHostResume()
        controllerScope.launch { ota.onHostResume() }
    }

    override fun onCleared() {
        super.onCleared()
        // 注意：不在此停止 KeepaliveService（保活服务生命周期由档位/配对状态与系统决定，不随 Activity 销毁停止）。
        try { container.tts.stop() } catch (_: Exception) {}
        try { container.deviceClient.disconnect() } catch (_: Exception) {}
        recorder.cancel()
        controllerScope.cancel()
    }
}
