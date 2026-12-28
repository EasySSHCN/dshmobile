package com.dshmobile.app

import android.content.Context
import android.os.Build
import com.dshmobile.app.clipboard.PairingClipboard
import com.dshmobile.app.diag.DiagFileStore
import com.dshmobile.app.diag.DiagSink
import com.dshmobile.app.dshplug.DshPlugApi
import com.dshmobile.app.dshplug.FeedbackRepository
import com.dshmobile.app.dshplug.FeedbackTicketStore
import com.dshmobile.app.dshplug.OkHttpDshPlugApi
import com.dshmobile.app.dshplug.SettingsStatsAccess
import com.dshmobile.app.dshplug.StatsReporter
import com.dshmobile.app.model.FeedbackDeviceInfo
import com.dshmobile.app.model.StatsDeviceInfo
import com.dshmobile.app.net.DeviceClient
import com.dshmobile.app.net.LanDirectClient
import com.dshmobile.app.net.LanLocalAddrProvider
import com.dshmobile.app.net.LanPinStore
import com.dshmobile.app.net.LanTransportManager
import com.dshmobile.app.net.LanWsPingProbe
import com.dshmobile.app.net.NetworkInterfaceLocalAddrProvider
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
import java.io.File
import java.util.Locale

/**
 * 最小依赖容器（M1b 基础设施；M2 UI 从这里取单例，不自行 new 安全存储/网络客户端）：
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

    /** LAN 直连（M1）：lanCertFp 首次 TOFU 存 SecureStore 非敏感 blob（公开证书指纹，非 token/密钥）。 */
    val lanPinStore: LanPinStore = object : LanPinStore {
        override fun load(): String? = secureStore.loadLanCertFp()
        override fun storeIfAbsent(fp: String): Boolean = secureStore.storeLanCertFpIfAbsent(fp)
    }
    val lanLocalAddrProvider: LanLocalAddrProvider = NetworkInterfaceLocalAddrProvider()
    /**
     * M2：允许消费 bridge 下发的 srflx 候选（DIRECT-REMOTE）；是否实际尝试由运行时 `srflxEnabled`
     * 开关门控（AppController.init 同步持久化设置，默认开；关闭只丢 srflx、host 不受影响）。
     * 手机侧不做 STUN/UDP/HMAC；srflx 候选仍要求 lanCertFp pin 与 wss。
     */
    val lanTransportManager: LanTransportManager = LanTransportManager(
        localAddr = lanLocalAddrProvider,
        pinStore = lanPinStore,
        direct = LanDirectClient(),
        probe = LanWsPingProbe(),
        allowSrflx = true,
    )
    val deviceClient: DeviceClient = DeviceClient(relayClient, lan = lanTransportManager)

    /**
     * M3 脱敏诊断 event 环 + 私有文件持久化：只在设置项 diagnosticLogging 开启时写入固定字段 JSON 行
     * （事件白名单/结果安全词/字节数；不含 token、正文、证书指纹、设备标识、完整地址）；
     * 设置页可复制/清空；清除本地数据一并清空。
     */
    val diagStore: DiagFileStore = DiagFileStore(File(appContext.filesDir, "diag/events.jsonl"))
    val diagSink: DiagSink = DiagSink(store = diagStore)

    val clipboard: PairingClipboard = PairingClipboard(appContext)
    val scanHandoff: PairingScanHandoff = PairingScanHandoff(clipboard, relayUrlPolicy)
    val tts: TtsService = TtsService(appContext)

    /** 新消息提示音（MediaPlayer 通知流，对齐 Harmony AVPlayer；res/raw/new_message.wav）。进程级单例，声音失败静默。 */
    val notificationSound: NotificationSound = NotificationSound(appContext)

    /** OTA M4 信任配置（生产公钥 active 已内置；release 证书 pin 待新 release 证书更新）与 Android 平台实现。 */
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
