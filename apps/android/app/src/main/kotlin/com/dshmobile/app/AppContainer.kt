package com.dshmobile.app

import android.content.Context
import android.os.Build
import com.dshmobile.app.clipboard.PairingClipboard
import com.dshmobile.app.dshplug.DshPlugApi
import com.dshmobile.app.dshplug.FeedbackRepository
import com.dshmobile.app.dshplug.FeedbackTicketStore
import com.dshmobile.app.dshplug.OkHttpDshPlugApi
import com.dshmobile.app.dshplug.SettingsStatsAccess
import com.dshmobile.app.dshplug.StatsReporter
import com.dshmobile.app.model.FeedbackDeviceInfo
import com.dshmobile.app.model.StatsDeviceInfo
import com.dshmobile.app.net.DeviceClient
import com.dshmobile.app.net.RelayClient
import com.dshmobile.app.ota.AndroidOtaPlatform
import com.dshmobile.app.ota.OtaPlatform
import com.dshmobile.app.ota.OtaTrustConfig
import com.dshmobile.app.pairing.PairingController
import com.dshmobile.app.pairing.PairingScanHandoff
import com.dshmobile.app.pairing.RelayPairingTransport
import com.dshmobile.app.security.AndroidKeystoreVault
import com.dshmobile.app.security.SecretVault
import com.dshmobile.app.security.SecureStore
import com.dshmobile.app.security.SharedPreferencesBlobStore
import com.dshmobile.app.settings.HiddenSessionsRepository
import com.dshmobile.app.settings.SettingsStore
import com.dshmobile.app.settings.settingsDataStore
import com.dshmobile.app.sound.NotificationSound
import com.dshmobile.app.tts.TtsService
import com.dshmobile.core.relay.RelayUrlPolicy
import java.util.Locale

/**
 * 最小依赖容器（阶段 基础设施；阶段 UI 从这里取单例，不自行 new 安全存储/网络客户端）：
 *  - secureStore：Android Keystore AES-GCM 包裹的设备 X25519 私钥 + relay token + 配对元数据；
 *  - settingsStore / hiddenSessions：DataStore Preferences 非敏感设置（key 与 Harmony 同名）；
 *  - relayClient + deviceClient：设备通道 WSS 与 E2E 业务 API；配对通道使用独立 RelayClient
 *    （每次配对 new PairingController(RelayPairingTransport(RelayClient()))，配对结束 close）；
 *  - clipboard / scanHandoff：扫码/粘贴/剪贴板/回填/自动提交底层接口；
 *  - tts：系统 TTS 封装。
 * 应用进程内单例：AppContainer.get(context)。
 */
class AppContainer private constructor(context: Context) {
    private val appContext: Context = context.applicationContext

    val vault: SecretVault = AndroidKeystoreVault()
    val blobStore: SharedPreferencesBlobStore = SharedPreferencesBlobStore.from(appContext)
    val secureStore: SecureStore = SecureStore(vault, blobStore)
    val settingsStore: SettingsStore = SettingsStore(appContext.settingsDataStore)
    val hiddenSessions: HiddenSessionsRepository = HiddenSessionsRepository(settingsStore)

    /** 设备通道（/v1/ws/device）relay 客户端与 E2E 会话客户端。 */
    /**
     * relay URL 策略：debug 构建（BuildConfig.DEBUG=true）额外允许 ws://127.0.0.1:<port> /
     * ws://localhost:<port>（USB adb reverse 本地隔离栈）；release 中 BuildConfig.DEBUG 为
     * 编译期常量 false → RelayUrlPolicy.STRICT（仅 wss://）。
     */
    val relayUrlPolicy: RelayUrlPolicy = RelayUrlPolicy.forBuild(BuildConfig.DEBUG)

    val relayClient: RelayClient = RelayClient(allowLocalhostWs = BuildConfig.DEBUG)
    val deviceClient: DeviceClient = DeviceClient(relayClient)

    val clipboard: PairingClipboard = PairingClipboard(appContext)
    val scanHandoff: PairingScanHandoff = PairingScanHandoff(clipboard, relayUrlPolicy)
    val tts: TtsService = TtsService(appContext)

    /** 新消息提示音（MediaPlayer 通知流，对齐 Harmony AVPlayer；res/raw/new_message.wav）。进程级单例，声音失败静默。 */
    val notificationSound: NotificationSound = NotificationSound(appContext)

    /** OTA 阶段 信任配置（生产公钥 active 已内置；release 证书 pin 待新 release 证书更新）与 Android 平台实现。 */
    val otaTrust: OtaTrustConfig = OtaTrustConfig.embedded()
    val otaPlatform: OtaPlatform = AndroidOtaPlatform(appContext, settingsStore)

    // ---- DSHPlug 对接（统计 opt-in + 用户反馈；独立于 relay/会话通道，不触碰 OTA/配对语义） ----
    private val dshPlugApi: DshPlugApi = OkHttpDshPlugApi(OkHttpDshPlugApi.defaultClient())
    val statsReporter: StatsReporter = StatsReporter(
        api = dshPlugApi,
        access = SettingsStatsAccess(settingsStore),
        device = {
            StatsDeviceInfo(
                version = BuildConfig.VERSION_NAME,
                build = BuildConfig.VERSION_CODE.toString(),
                os = androidOsLabel(),
                lang = deviceLangTag(),
                channel = "unknown",
            )
        },
    )
    val feedbackTickets: FeedbackTicketStore = FeedbackTicketStore(vault, blobStore)
    val feedback: FeedbackRepository = FeedbackRepository(
        api = dshPlugApi,
        tickets = feedbackTickets,
        anonId = { settingsStore.getOrCreateAnonId() },
        apiBaseUrl = { settingsStore.statsApiBaseUrl() },
        device = { FeedbackDeviceInfo(appVersion = BuildConfig.VERSION_NAME, os = androidOsLabel(), lang = deviceLangTag()) },
    )

    /** 系统主版本（≤40 字符）：如 "Android 15"（不采设备型号/标识）。 */
    private fun androidOsLabel(): String {
        return try {
            val release = Build.VERSION.RELEASE ?: ""
            val major = release.substringBefore('.').trim()
            val label = if (major.isEmpty()) "Android" else "Android $major"
            label.take(40)
        } catch (_: Exception) {
            "Android"
        }
    }

    /** 系统语言标签（按语言，≤16 字符）：如 zh-CN。 */
    private fun deviceLangTag(): String {
        return try {
            Locale.getDefault().toLanguageTag().take(16)
        } catch (_: Exception) {
            ""
        }
    }

    /** 新建配对控制器（配对通道独立 RelayClient，close 时随 cancel/finish 关闭）。 */
    fun newPairingController(): PairingController =
        PairingController(RelayPairingTransport(RelayClient(allowLocalhostWs = BuildConfig.DEBUG)), relayPolicy = relayUrlPolicy)

    companion object {
        @Volatile
        private var instance: AppContainer? = null

        fun get(context: Context): AppContainer {
            val existing = instance
            if (existing != null) return existing
            synchronized(this) {
                val again = instance
                if (again != null) return again
                val created = AppContainer(context)
                instance = created
                return created
            }
        }
    }
}
