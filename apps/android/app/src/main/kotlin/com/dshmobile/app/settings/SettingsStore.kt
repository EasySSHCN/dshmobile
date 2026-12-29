package com.dshmobile.app.settings

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.dshmobile.app.model.DraftStoreLogic
import com.dshmobile.app.model.FastPairingLogic
import com.dshmobile.app.model.NewSessionDraftLogic
import com.dshmobile.app.model.SessionListDiffLogic
import com.dshmobile.app.model.PinSyncLogic
import com.dshmobile.app.model.PinSyncMeta
import com.dshmobile.app.model.SessionDraft
import com.dshmobile.app.model.SessionOrderLogic
import com.dshmobile.app.model.SessionOrderState
import com.dshmobile.app.ota.OtaConstants
import com.dshmobile.app.ota.OtaInstallLogic
import com.dshmobile.app.ota.OtaPrefs
import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.settings.HiddenSessionMeta
import com.dshmobile.core.settings.HiddenSessions
import com.dshmobile.core.settings.SettingsContract
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import java.io.IOException
import java.security.SecureRandom

/** 非敏感设置的只读快照（默认值与 Harmony StoredSettings 一致，设备名默认统一为 DSH Phone）。 */
// TODO(二期·需求②连接保活): 镜像 Harmony 0.2.2 实现——档位约束(off/12h/24h/7d/永久)驱动周期探测节奏(60s/5min,
// 低于 relay deviceBurst=10/60rpm 限流 10x 余量) + 指数退避自动重连; 终态 1008/4000/4001 与
// unauthenticated/forbidden/conflict 永不自动重连(红线); classifyOfflineDetail 断因分类;
// SessionService ctrl 计数封顶(N=3 -> host_offline); rekey_required 不算断线; 重连走持久 relayToken
// -> ctrl device_connected -> ReconnectHost 新临时密钥 hs 三步, 不需重新配对; 四态状态点绿点锚定
// hs finish/e2e 实证时间戳(PC 离线不伪装在线)。方案: docs/方案-保活与设置分类-20261221.md §2.4。

data class AppSettings(
    val showActiveSessions: Boolean = SettingsContract.DEFAULT_SHOW_ACTIVE,
    val showArchivedSessions: Boolean = SettingsContract.DEFAULT_SHOW_ARCHIVED,
    val workspaceScope: String = SettingsContract.DEFAULT_WORKSPACE_SCOPE,
    val voiceMode: String = SettingsContract.DEFAULT_VOICE_MODE,
    /** 语音发送方式：hold 按住说话（默认）/ tap 按一下说话（持久化键 voice_send_mode；非法值回落 hold）。 */
    val voiceSendMode: String = com.dshmobile.app.model.VoiceSend.MODE_HOLD,
    val onlineVoiceEnabled: Boolean = false,
    val onlineTtsEnabled: Boolean = false,
    val ttsReadMode: String = SettingsContract.DEFAULT_TTS_READ_MODE,
    val diagnosticLogging: Boolean = false,
    val deviceName: String = SettingsContract.DEFAULT_DEVICE_NAME,
    val relayUrl: String = "",
    val hiddenSessionsJson: String = "",
    val demoMode: Boolean = false,
    /** 快速配对（自动确认 SAS）：默认关闭；仅影响显式配对的人工确认交互（不改加密/PAKE/SAS/服务器校验）。 */
    val fastPairingAutoConfirm: Boolean = FastPairingLogic.normalizeFastPairingAutoConfirm(false),
    /** 0.3.0 保活二期档位（off/hours/days/weeks/always；默认 off 零回归）。 */
    val keepaliveMode: String = com.dshmobile.app.model.KeepaliveLogic.MODE_OFF,
    /** 耗电提示一次性确认（仅 weeks/always 前台服务需要）。 */
    val keepaliveServiceConsent: Boolean = false,
    /** 新消息提示音开关（与 Harmony 同名键 newMessageSoundEnabled；默认开）。 */
    val newMessageSoundEnabled: Boolean = com.dshmobile.app.model.UnreadLogic.NEW_MESSAGE_SOUND_DEFAULT,
    /** 会话已读位点 JSON（仅 {sessionId,lastReadSeq}，不含正文）。 */
    val readPositionsJson: String = "",
    /** 会话最新 seq 位点 JSON（仅 {sessionId,lastSeq}，不含正文）。 */
    val seqCursorsJson: String = "",
    /** 匿名使用统计（DSHPlug 对接规范 2026-12-23；opt-in，默认关；关闭时不发任何统计请求）。 */
    val statsEnabled: Boolean = false,
    /** 统计/反馈 API 基地址（默认 https://dshplug.cn，可配置；归一化非法值回退默认）。 */
    val statsApiBaseUrl: String = com.dshmobile.app.model.StatsLogic.DEFAULT_API_BASE,
    /** 0.3.0 vc11 锁定竖屏开关：默认开（锁竖屏，保持原体验）；关闭恢复跟随系统可旋转。 */
    val portraitLockEnabled: Boolean = com.dshmobile.app.model.OrientationLogic.PORTRAIT_LOCK_DEFAULT,
    /** LAN 直连总开关（键名同 Harmony `lanDirectEnabled`；默认开；仅显式 false 关闭；未配对不生效）。 */
    val lanDirectEnabled: Boolean = true,
    /** 跨网直连开关（键名同 Harmony `srflxEnabled`；默认开；M2 使用，M1 仅持久化/UI）。 */
    val srflxEnabled: Boolean = true,
    /** 0.3.3 会话列表 diff 局部刷新回滚开关（键 sessionListDiffEnabled；默认 false = 原整表刷新路径）。 */
    val sessionListDiffEnabled: Boolean = false,
    /** P2 会话事件流本地开关（键 p2_session_events_enabled；默认 false；不暴露 UI，仅内部/调试配置）。 */
    val p2SessionEventsEnabled: Boolean = false,
    /** 0.4.0 首启隐私政策同意标记（键 privacyPolicyAccepted；默认未同意，首次启动弹窗）。 */
    val privacyPolicyAccepted: Boolean = com.dshmobile.app.model.PrivacyConsentLogic.PRIVACY_ACCEPTED_DEFAULT,
)

/**
 * DataStore Preferences 封装（M1b 基础设施，M2 UI 直接复用）：
 *  - key 与 Harmony Preferences 同名：showActiveSessions/showArchivedSessions/workspaceScope/voiceMode/
 *    onlineVoiceEnabled/onlineTtsEnabled/ttsReadMode/diagnosticLogging/deviceName/relayUrl/hiddenSessions；
 *  - 默认值：未归档开、已归档关、workspaceScope=all、voiceMode=pc_offline、ttsReadMode=manual、online 关；
 *  - 仅存非敏感设置；relay token/设备私钥绝不进入 DataStore（见 security/SecureStore）；
 *  - 损坏/旧值归一化：workspaceScope 非法 → all；voiceMode/ttsReadMode 非法 → 默认。
 */
class SettingsStore(private val dataStore: DataStore<Preferences>) {

    private object Keys {
        val showActive = booleanPreferencesKey(SettingsContract.KEY_SHOW_ACTIVE_SESSIONS)
        val showArchived = booleanPreferencesKey(SettingsContract.KEY_SHOW_ARCHIVED_SESSIONS)
        val workspaceScope = stringPreferencesKey(SettingsContract.KEY_WORKSPACE_SCOPE)
        val voiceMode = stringPreferencesKey(SettingsContract.KEY_VOICE_MODE)
        // 2026-12-24 语音发送方式（hold/tap；键 voice_send_mode）
        val voiceSendMode = stringPreferencesKey(SettingsContract.KEY_VOICE_SEND_MODE)
        val onlineVoice = booleanPreferencesKey(SettingsContract.KEY_ONLINE_VOICE_ENABLED)
        val onlineTts = booleanPreferencesKey(SettingsContract.KEY_ONLINE_TTS_ENABLED)
        val ttsReadMode = stringPreferencesKey(SettingsContract.KEY_TTS_READ_MODE)
        val diagnosticLogging = booleanPreferencesKey(SettingsContract.KEY_DIAGNOSTIC_LOGGING)
        val deviceName = stringPreferencesKey(SettingsContract.KEY_DEVICE_NAME)
        val relayUrl = stringPreferencesKey(SettingsContract.KEY_RELAY_URL)
        val hiddenSessions = stringPreferencesKey(SettingsContract.KEY_HIDDEN_SESSIONS)
        val demoMode = booleanPreferencesKey("demoMode")
        // 快速配对（0.2.2；与 Harmony Preferences 同名 fastPairingAutoConfirm）
        val fastPairingAutoConfirm = booleanPreferencesKey(FastPairingLogic.KEY_FAST_PAIRING_AUTO_CONFIRM)
        // OTA M4 非敏感设置（与 Harmony Preferences 同名）
        val otaAutoCheck = stringPreferencesKey("otaAutoCheck")
        val otaWifiOnly = booleanPreferencesKey("otaWifiOnly")
        val otaBetaChannel = booleanPreferencesKey("otaBetaChannel")
        val otaLastCheckAt = longPreferencesKey("otaLastCheckAt")
        val otaInstallId = stringPreferencesKey("otaInstallId")
        // 0.3.0 OTA 自动安装增量（追加式键）
        val otaInstallMode = stringPreferencesKey("otaInstallMode")
        val otaPendingInstallVersionCode = longPreferencesKey("otaPendingInstallVersionCode")
        val otaRelaunchGuardVersionCode = longPreferencesKey("otaRelaunchGuardVersionCode")
        // 0.3.0 保活二期
        val keepaliveMode = stringPreferencesKey("keepaliveMode")
        val keepaliveServiceConsent = booleanPreferencesKey("keepaliveServiceConsent")
        val keepaliveFirstDisconnectAt = longPreferencesKey("keepaliveFirstDisconnectAt")
        // 0.2.4 同步（Android 对齐 Harmony）：新消息提示音开关 / 已读位点 / 最新 seq 位点（新增键，不改既有键）
        val newMessageSoundEnabled = booleanPreferencesKey(com.dshmobile.app.model.UnreadLogic.NEW_MESSAGE_SOUND_KEY)
        val readPositions = stringPreferencesKey("readPositions")
        val seqCursors = stringPreferencesKey("seqCursors")
        // DSHPlug 对接（2026-12-23）：统计 opt-in / API 基地址 / 24h 去抖尝试位点 / 匿名安装 ID（随机，不由硬件派生）
        val statsEnabled = booleanPreferencesKey("statsEnabled")
        val statsApiBaseUrl = stringPreferencesKey("statsApiBaseUrl")
        val statsLastAttemptAt = longPreferencesKey("statsLastAttemptAt")
        val statsLastAttemptVersion = stringPreferencesKey("statsLastAttemptVersion")
        val anonId = stringPreferencesKey("anonId")
        // 0.3.0 vc11 锁定竖屏（与 Harmony Preferences 同名 portraitLockEnabled）
        val portraitLockEnabled = booleanPreferencesKey(com.dshmobile.app.model.OrientationLogic.PORTRAIT_LOCK_KEY)
        // 2026-12-24 会话列表排序/置顶（本机偏好；仅会话 id 与顺序，JSON v1）
        val sessionPinOrder = stringPreferencesKey(SessionOrderLogic.KEY_SESSION_PIN_ORDER_V1)
        // 2026-12-24 置顶联动同步元数据（session_pin_sync_v1）
        val sessionPinSync = stringPreferencesKey(PinSyncLogic.KEY_SESSION_PIN_SYNC_V1)
        // 2026-12-24 会话输入框草稿（本机持久化；JSON v1，≤500 会话 / ≤2MiB / 单条 256KiB）
        val sessionDrafts = stringPreferencesKey(DraftStoreLogic.KEY_SESSION_DRAFTS_V1)
        // 2026-12-25 LAN 直连开关（与 Harmony 同名键；默认开；仅非敏感布尔）
        val lanDirectEnabled = booleanPreferencesKey(LanTransportLogic.LAN_DIRECT_ENABLED_KEY)
        val srflxEnabled = booleanPreferencesKey(LanTransportLogic.SRFLX_ENABLED_KEY)
        // P0 懒创建：新会话草稿独立键（按设备/账号 scope 隔离；不与已有 server sessionId 绑定）
        val newSessionDraft = stringPreferencesKey(NewSessionDraftLogic.KEY_NEW_SESSION_DRAFT_V1)
        // 0.3.3 会话列表 diff 局部刷新回滚开关（默认 false；仅非敏感布尔）
        val sessionListDiffEnabled = booleanPreferencesKey(SessionListDiffLogic.KEY_SESSION_LIST_DIFF_ENABLED)
        // P2 会话事件流本地开关（默认 false；仅非敏感布尔）
        val p2SessionEventsEnabled = booleanPreferencesKey("p2_session_events_enabled")
        // 0.4.0 首启隐私政策同意标记（默认未同意；仅非敏感布尔；与 Harmony Preferences 键同名）
        val privacyPolicyAccepted = booleanPreferencesKey(com.dshmobile.app.model.PrivacyConsentLogic.KEY_PRIVACY_POLICY_ACCEPTED)
    }

    private fun Preferences.toAppSettings(): AppSettings = AppSettings(
        showActiveSessions = this[Keys.showActive] ?: SettingsContract.DEFAULT_SHOW_ACTIVE,
        showArchivedSessions = this[Keys.showArchived] ?: SettingsContract.DEFAULT_SHOW_ARCHIVED,
        workspaceScope = SettingsContract.normalizeWorkspaceScope(this[Keys.workspaceScope]),
        voiceMode = SettingsContract.normalizeVoiceMode(this[Keys.voiceMode]),
        voiceSendMode = com.dshmobile.app.model.VoiceSend.normalizeVoiceSendMode(this[Keys.voiceSendMode]),
        onlineVoiceEnabled = this[Keys.onlineVoice] ?: false,
        onlineTtsEnabled = this[Keys.onlineTts] ?: false,
        ttsReadMode = SettingsContract.normalizeTtsReadMode(this[Keys.ttsReadMode]),
        diagnosticLogging = this[Keys.diagnosticLogging] ?: false,
        deviceName = this[Keys.deviceName]?.takeIf { it.isNotBlank() } ?: SettingsContract.DEFAULT_DEVICE_NAME,
        relayUrl = this[Keys.relayUrl] ?: "",
        hiddenSessionsJson = this[Keys.hiddenSessions] ?: "",
        demoMode = this[Keys.demoMode] ?: false,
        fastPairingAutoConfirm = FastPairingLogic.normalizeFastPairingAutoConfirm(this[Keys.fastPairingAutoConfirm]),
        keepaliveMode = com.dshmobile.app.model.KeepaliveLogic.normalizeKeepaliveMode(this[Keys.keepaliveMode]),
        keepaliveServiceConsent = this[Keys.keepaliveServiceConsent] ?: false,
        newMessageSoundEnabled = com.dshmobile.app.model.UnreadLogic.normalizeNewMessageSoundEnabled(this[Keys.newMessageSoundEnabled]),
        readPositionsJson = this[Keys.readPositions] ?: "",
        seqCursorsJson = this[Keys.seqCursors] ?: "",
        statsEnabled = this[Keys.statsEnabled] ?: false,
        statsApiBaseUrl = com.dshmobile.app.model.StatsLogic.effectiveApiBase(this[Keys.statsApiBaseUrl]),
        portraitLockEnabled = com.dshmobile.app.model.OrientationLogic.normalizePortraitLockEnabled(
            this[Keys.portraitLockEnabled] ?: com.dshmobile.app.model.OrientationLogic.PORTRAIT_LOCK_DEFAULT,
        ),
        lanDirectEnabled = LanTransportLogic.normalizeLanDirectEnabled(this[Keys.lanDirectEnabled]),
        srflxEnabled = LanTransportLogic.normalizeSrflxEnabled(this[Keys.srflxEnabled]),
        sessionListDiffEnabled = this[Keys.sessionListDiffEnabled] ?: false,
        p2SessionEventsEnabled = this[Keys.p2SessionEventsEnabled] ?: false,
        privacyPolicyAccepted = com.dshmobile.app.model.PrivacyConsentLogic.normalizeAccepted(
            this[Keys.privacyPolicyAccepted] ?: com.dshmobile.app.model.PrivacyConsentLogic.PRIVACY_ACCEPTED_DEFAULT,
        ),
    )

    /** 设置流（IO 异常 → 空偏好/默认值，不崩溃）。 */
    val settings: Flow<AppSettings> = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .map { it.toAppSettings() }

    suspend fun snapshot(): AppSettings = settings.first()

    suspend fun setShowActiveSessions(value: Boolean) = dataStore.edit { it[Keys.showActive] = value }
    suspend fun setShowArchivedSessions(value: Boolean) = dataStore.edit { it[Keys.showArchived] = value }
    suspend fun setWorkspaceScope(value: String) = dataStore.edit {
        it[Keys.workspaceScope] = SettingsContract.normalizeWorkspaceScope(value)
    }

    suspend fun setVoiceMode(value: String) = dataStore.edit {
        it[Keys.voiceMode] = SettingsContract.normalizeVoiceMode(value)
    }

    /** 语音发送方式（hold/tap；非法值归一化回落 hold；键 voice_send_mode）。 */
    suspend fun setVoiceSendMode(value: String) = dataStore.edit {
        it[Keys.voiceSendMode] = com.dshmobile.app.model.VoiceSend.normalizeVoiceSendMode(value)
    }

    /** 在线能力开关默认关闭；未配置在线引擎时 M2 UI 置灰，此处不提供在线配置入口（始终写 false）。 */
    @Suppress("UNUSED_PARAMETER")
    suspend fun setOnlineVoiceEnabled(value: Boolean) = dataStore.edit {
        it[Keys.onlineVoice] = false
    }

    @Suppress("UNUSED_PARAMETER")
    suspend fun setOnlineTtsEnabled(value: Boolean) = dataStore.edit {
        it[Keys.onlineTts] = false
    }

    suspend fun setTtsReadMode(value: String) = dataStore.edit {
        it[Keys.ttsReadMode] = SettingsContract.normalizeTtsReadMode(value)
    }

    suspend fun setDiagnosticLogging(value: Boolean) = dataStore.edit { it[Keys.diagnosticLogging] = value }
    suspend fun setDeviceName(value: String) = dataStore.edit {
        it[Keys.deviceName] = value.takeIf { v -> v.isNotBlank() } ?: SettingsContract.DEFAULT_DEVICE_NAME
    }

    suspend fun setRelayUrl(value: String) = dataStore.edit { it[Keys.relayUrl] = value }
    suspend fun setDemoMode(value: Boolean) = dataStore.edit { it[Keys.demoMode] = value }
    /** 0.3.0 vc11 锁定竖屏开关（默认开；显式 false 才关闭）。 */
    suspend fun setPortraitLockEnabled(value: Boolean) = dataStore.edit {
        it[Keys.portraitLockEnabled] = com.dshmobile.app.model.OrientationLogic.normalizePortraitLockEnabled(value)
    }
    suspend fun setHiddenSessionsJson(raw: String) = dataStore.edit { it[Keys.hiddenSessions] = raw }

    /** LAN 直连总开关（默认开；仅显式 false 关闭；键 lanDirectEnabled）。 */
    suspend fun setLanDirectEnabled(value: Boolean) = dataStore.edit {
        it[Keys.lanDirectEnabled] = LanTransportLogic.normalizeLanDirectEnabled(value)
    }

    /** 跨网直连开关（默认开；仅显式 false 关闭；键 srflxEnabled）。 */
    suspend fun setSrflxEnabled(value: Boolean) = dataStore.edit {
        it[Keys.srflxEnabled] = LanTransportLogic.normalizeSrflxEnabled(value)
    }

    /** P0 新会话草稿（独立键 new_session_draft_v1；读取容错 → 空串；scope 校验在 NewSessionDraftLogic.parse）。 */
    suspend fun loadNewSessionDraftRaw(): String = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .first()[Keys.newSessionDraft] ?: ""

    suspend fun saveNewSessionDraftRaw(raw: String) = dataStore.edit {
        if (raw.isEmpty()) it.remove(Keys.newSessionDraft) else it[Keys.newSessionDraft] = raw
    }

    /** 0.3.3 会话列表 diff 局部刷新回滚开关（默认 false；键 sessionListDiffEnabled）。 */
    suspend fun setSessionListDiffEnabled(value: Boolean) = dataStore.edit {
        it[Keys.sessionListDiffEnabled] = value
    }

    /** P2 会话事件流本地开关（默认 false；键 p2_session_events_enabled；不暴露 UI）。 */
    suspend fun setP2SessionEventsEnabled(value: Boolean) = dataStore.edit {
        it[Keys.p2SessionEventsEnabled] = value
    }

    /** 0.4.0 首启隐私政策同意标记（同意后写 true，再次启动不再弹窗）。 */
    suspend fun setPrivacyPolicyAccepted(value: Boolean) = dataStore.edit {
        it[Keys.privacyPolicyAccepted] = com.dshmobile.app.model.PrivacyConsentLogic.normalizeAccepted(value)
    }

    /** 会话列表排序/置顶记录（键 session_pin_order_v1；损坏/非法 JSON → 空态，不崩溃）。 */
    suspend fun loadSessionOrder(): SessionOrderState = SessionOrderLogic.parseOrderState(
        dataStore.data.catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
            .first()[Keys.sessionPinOrder] ?: "",
    )

    /** 保存会话列表排序/置顶记录（归一化 + 上限由 SessionOrderLogic 保证）。 */
    suspend fun saveSessionOrder(state: SessionOrderState) = dataStore.edit {
        it[Keys.sessionPinOrder] = SessionOrderLogic.serializeOrderState(state)
    }

    /** 置顶联动同步元数据（键 session_pin_sync_v1；坏 JSON/旧版本 → 空态，不崩溃）。 */
    suspend fun loadPinSyncMeta(): PinSyncMeta = PinSyncLogic.parseMeta(
        dataStore.data.catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
            .first()[Keys.sessionPinSync] ?: "",
    )

    /** 保存置顶联动同步元数据（归一化 + 不变量由 PinSyncLogic 保证）。 */
    suspend fun savePinSyncMeta(meta: PinSyncMeta) = dataStore.edit {
        it[Keys.sessionPinSync] = PinSyncLogic.serializeMeta(meta)
    }

    /** 会话输入框草稿（键 session_drafts_v1；坏 JSON/字段类型不对逐字段回退，不崩溃）。 */
    suspend fun loadSessionDrafts(): List<SessionDraft> = DraftStoreLogic.parse(
        dataStore.data.catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
            .first()[Keys.sessionDrafts] ?: "",
    )

    /** 保存会话输入框草稿（归一化 + 500 条 / 2MiB 上限由 DraftStoreLogic 保证）。 */
    suspend fun saveSessionDrafts(drafts: List<SessionDraft>) = dataStore.edit {
        it[Keys.sessionDrafts] = DraftStoreLogic.serialize(drafts)
    }

    /** 快速配对（自动确认 SAS）开关：默认关闭；仅写非敏感布尔偏好。 */
    suspend fun setFastPairingAutoConfirm(value: Boolean) = dataStore.edit {
        it[Keys.fastPairingAutoConfirm] = FastPairingLogic.normalizeFastPairingAutoConfirm(value)
    }

    // ---- 0.3.0 保活二期 ----

    suspend fun setKeepaliveMode(value: String) = dataStore.edit {
        it[Keys.keepaliveMode] = com.dshmobile.app.model.KeepaliveLogic.normalizeKeepaliveMode(value)
    }

    suspend fun setKeepaliveServiceConsent(value: Boolean) = dataStore.edit {
        it[Keys.keepaliveServiceConsent] = value
    }

    suspend fun keepaliveFirstDisconnectAt(): Long {
        val prefs = dataStore.data.catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }.first()
        return prefs[Keys.keepaliveFirstDisconnectAt] ?: 0L
    }

    suspend fun setKeepaliveFirstDisconnectAt(ms: Long) = dataStore.edit {
        it[Keys.keepaliveFirstDisconnectAt] = ms
    }

    // ---- 0.2.4 同步（Android 对齐 Harmony）：新消息提示音开关 / 已读位点 / 最新 seq 位点 ----

    suspend fun setNewMessageSoundEnabled(value: Boolean) = dataStore.edit {
        it[Keys.newMessageSoundEnabled] = com.dshmobile.app.model.UnreadLogic.normalizeNewMessageSoundEnabled(value)
    }

    suspend fun setReadPositionsJson(raw: String) = dataStore.edit { it[Keys.readPositions] = raw }

    suspend fun setSeqCursorsJson(raw: String) = dataStore.edit { it[Keys.seqCursors] = raw }

    // ---- DSHPlug 对接：匿名统计（opt-in 默认关）+ 反馈 API 基地址 + 匿名安装 ID ----

    /**
     * 设置统计开关；开启时把「上次尝试时间/版本」基线记为当前（规范：开启后次日首启上报，
     * 版本变化时立即上报一次），从而避免开启瞬间立即上报。
     */
    suspend fun setStatsEnabled(value: Boolean, nowMs: Long, version: String) = dataStore.edit { prefs ->
        prefs[Keys.statsEnabled] = value
        if (value) {
            prefs[Keys.statsLastAttemptAt] = nowMs
            prefs[Keys.statsLastAttemptVersion] = version
        }
    }

    suspend fun setStatsApiBaseUrl(raw: String) = dataStore.edit {
        it[Keys.statsApiBaseUrl] = com.dshmobile.app.model.StatsLogic.effectiveApiBase(raw)
    }

    suspend fun statsEnabled(): Boolean = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .map { it[Keys.statsEnabled] ?: false }.first()

    suspend fun statsLastAttemptAtMs(): Long = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .map { it[Keys.statsLastAttemptAt] ?: 0L }.first()

    suspend fun statsLastAttemptVersion(): String = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .map { it[Keys.statsLastAttemptVersion] ?: "" }.first()

    suspend fun markStatsAttempt(atMs: Long, version: String) = dataStore.edit {
        it[Keys.statsLastAttemptAt] = atMs
        it[Keys.statsLastAttemptVersion] = version
    }

    suspend fun statsApiBaseUrl(): String = dataStore.data
        .catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }
        .map { com.dshmobile.app.model.StatsLogic.effectiveApiBase(it[Keys.statsApiBaseUrl]) }.first()

    /** 匿名安装 ID：首次需要时随机生成（32 位小写 hex）并持久化；非法旧值重新生成。 */
    suspend fun getOrCreateAnonId(random: SecureRandom = SecureRandom()): String {
        val config = dataStore.edit { prefs ->
            val cur = prefs[Keys.anonId]
            if (cur == null || !com.dshmobile.app.model.StatsLogic.isValidAnonId(cur)) {
                prefs[Keys.anonId] = com.dshmobile.app.model.StatsLogic.generateAnonId(random)
            }
        }
        val id = config[Keys.anonId]
        if (id != null && com.dshmobile.app.model.StatsLogic.isValidAnonId(id)) return id
        // 极端情况（DataStore 写入未回读）：返回新生成的合法值，下一次写入时纠正。
        return com.dshmobile.app.model.StatsLogic.generateAnonId(random)
    }

    /**
     * 重置匿名统计标识（合规修复②）：生成新的合法 anonId（32 位小写 hex）并持久化，
     * 同时清空去抖基线（statsLastAttemptAt/statsLastAttemptVersion），使下次冷启按版本变化立即上报新标识；
     * statsEnabled 开关保持不变（不修改该键）。旧值缺失/非法时同样生成合法新值。
     */
    suspend fun resetAnonId(random: SecureRandom = SecureRandom()): String {
        val updated = dataStore.edit { prefs ->
            val old = prefs[Keys.anonId]
            var next = com.dshmobile.app.model.StatsLogic.generateAnonId(random)
            // 旧值若恰好与随机结果相同（极小概率/确定性测试替身），继续生成直到不同。
            while (next == old) next = com.dshmobile.app.model.StatsLogic.generateAnonId(random)
            prefs[Keys.anonId] = next
            prefs.remove(Keys.statsLastAttemptAt)
            prefs.remove(Keys.statsLastAttemptVersion)
        }
        val id = updated[Keys.anonId]
        if (id != null && com.dshmobile.app.model.StatsLogic.isValidAnonId(id)) return id
        // 极端情况（DataStore 写入未回读）：返回新生成的合法值，下一次写入时纠正。
        return com.dshmobile.app.model.StatsLogic.generateAnonId(random)
    }

    // ---- OTA M4（非敏感：自动检查频率/仅 Wi-Fi/内测渠道/上次检查时间/安装 ID；不含 token/密钥/清单内容） ----

    private fun normalizeOtaAutoCheck(value: String?): String =
        if (value != null && value in OtaConstants.AUTO_CHECK_FREQUENCIES) value else OtaConstants.DEFAULT_AUTO_CHECK

    /** OTA 设置快照；损坏/非法值归一化（autoCheck 非法 → daily；缺失 → 默认值）。 */
    suspend fun otaSnapshot(): OtaPrefs {
        val prefs = dataStore.data.catch { e -> if (e is IOException) emit(emptyPreferences()) else throw e }.first()
        return OtaPrefs(
            autoCheck = normalizeOtaAutoCheck(prefs[Keys.otaAutoCheck]),
            wifiOnly = prefs[Keys.otaWifiOnly] ?: OtaConstants.DEFAULT_WIFI_ONLY,
            betaChannel = prefs[Keys.otaBetaChannel] ?: OtaConstants.DEFAULT_BETA_CHANNEL,
            lastCheckAtMs = prefs[Keys.otaLastCheckAt] ?: 0L,
            installId = prefs[Keys.otaInstallId] ?: "",
            installMode = OtaInstallLogic.normalizeInstallMode(prefs[Keys.otaInstallMode]),
            pendingInstallVersionCode = prefs[Keys.otaPendingInstallVersionCode] ?: 0L,
            relaunchGuardVersionCode = prefs[Keys.otaRelaunchGuardVersionCode] ?: 0L,
        )
    }

    suspend fun setOtaAutoCheck(value: String) = dataStore.edit { it[Keys.otaAutoCheck] = normalizeOtaAutoCheck(value) }
    suspend fun setOtaInstallMode(value: String) = dataStore.edit { it[Keys.otaInstallMode] = OtaInstallLogic.normalizeInstallMode(value) }
    suspend fun setOtaPendingInstallVersionCode(code: Long) = dataStore.edit { it[Keys.otaPendingInstallVersionCode] = code }
    suspend fun setOtaRelaunchGuardVersionCode(code: Long) = dataStore.edit { it[Keys.otaRelaunchGuardVersionCode] = code }
    suspend fun setOtaWifiOnly(value: Boolean) = dataStore.edit { it[Keys.otaWifiOnly] = value }
    suspend fun setOtaBetaChannel(value: Boolean) = dataStore.edit { it[Keys.otaBetaChannel] = value }
    suspend fun setOtaLastCheckAt(ms: Long) = dataStore.edit { it[Keys.otaLastCheckAt] = ms }
    suspend fun setOtaInstallId(id: String) = dataStore.edit { it[Keys.otaInstallId] = id }

    /**
     * 清除本地数据（非敏感设置复位；不删除设备名，避免改名副作用）。
     * 不触碰安全存储 — 调用方同时调用 SecureStore.eraseAll()/erasePairingOnly()。
     * 隐藏会话集合属于本机偏好：解除配对保留、清除本地数据清空（对齐 0.2.1 对齐文档 §3.3）。
     */
    suspend fun clearLocalData() = dataStore.edit { prefs ->
        prefs.remove(Keys.hiddenSessions)
        prefs.remove(Keys.showActive)
        prefs.remove(Keys.showArchived)
        prefs.remove(Keys.workspaceScope)
        prefs.remove(Keys.voiceMode)
        // 2026-12-24：语音发送方式随清除本地数据回落默认 hold
        prefs.remove(Keys.voiceSendMode)
        prefs.remove(Keys.onlineVoice)
        prefs.remove(Keys.onlineTts)
        prefs.remove(Keys.ttsReadMode)
        prefs.remove(Keys.diagnosticLogging)
        prefs.remove(Keys.relayUrl)
        prefs.remove(Keys.demoMode)
        prefs.remove(Keys.portraitLockEnabled)
        // 快速配对开关随清除本地数据复位为默认关闭（与 Harmony clearLocalData/Preferences 清理一致）
        prefs.remove(Keys.fastPairingAutoConfirm)
        // OTA 设置随清除本地数据复位（与 Harmony clearLocalData 一致；安装 ID 随后重新生成）
        prefs.remove(Keys.otaAutoCheck)
        prefs.remove(Keys.otaWifiOnly)
        prefs.remove(Keys.otaBetaChannel)
        prefs.remove(Keys.otaLastCheckAt)
        prefs.remove(Keys.otaInstallId)
        // 0.3.0 增量键
        prefs.remove(Keys.otaInstallMode)
        prefs.remove(Keys.otaPendingInstallVersionCode)
        prefs.remove(Keys.otaRelaunchGuardVersionCode)
        prefs.remove(Keys.keepaliveMode)
        prefs.remove(Keys.keepaliveServiceConsent)
        prefs.remove(Keys.keepaliveFirstDisconnectAt)
        // 0.2.4 同步：提示音开关复位默认开；已读/最新位点清空（与 Harmony clearLocalData 一致）
        prefs.remove(Keys.newMessageSoundEnabled)
        prefs.remove(Keys.readPositions)
        prefs.remove(Keys.seqCursors)
        // DSHPlug 对接：统计开关复位默认关（并清去抖位点）；API 地址回默认；匿名安装 ID 保留（安装级标识）
        prefs.remove(Keys.statsEnabled)
        prefs.remove(Keys.statsLastAttemptAt)
        prefs.remove(Keys.statsLastAttemptVersion)
        prefs.remove(Keys.statsApiBaseUrl)
        // 2026-12-24：会话列表排序/置顶属本机偏好，随「清除本地数据」一并清除（与隐藏会话同口径）
        prefs.remove(Keys.sessionPinOrder)
        prefs.remove(Keys.sessionPinSync)
        // 2026-12-24：会话输入框草稿（本机持久化）随「清除本地数据」一并清除
        prefs.remove(Keys.sessionDrafts)
        // 2026-12-25：LAN 直连/跨网开关随清除本地数据复位默认开（移除键 → 读取默认 true）
        prefs.remove(Keys.lanDirectEnabled)
        prefs.remove(Keys.srflxEnabled)
        // P0 新会话草稿随「清除本地数据」清除
        prefs.remove(Keys.newSessionDraft)
        // 0.3.3 会话列表 diff 开关随「清除本地数据」复位默认关闭
        prefs.remove(Keys.sessionListDiffEnabled)
        // P2 会话事件流开关随「清除本地数据」复位默认关闭
        prefs.remove(Keys.p2SessionEventsEnabled)
        // 0.4.0 隐私同意标记随清除本地数据复位（回到首次启动弹窗态，与清数据语义一致）
        prefs.remove(Keys.privacyPolicyAccepted)
    }

    companion object {
        const val DATA_STORE_NAME = "dshmobile_settings"
    }
}

/** DataStore 单例委托（应用上下文单实例）。 */
val Context.settingsDataStore: DataStore<Preferences> by preferencesDataStore(name = SettingsStore.DATA_STORE_NAME)

/** 本机隐藏集合仓库（DataStore key `hiddenSessions`，JSON 仅 {sessionId,title,hiddenAt}）。 */
class HiddenSessionsRepository(
    private val store: SettingsStore,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    suspend fun load(): List<HiddenSessionMeta> = HiddenSessions.parse(store.snapshot().hiddenSessionsJson)

    suspend fun hide(sessionId: String, title: String): List<HiddenSessionMeta> {
        val updated = HiddenSessions.add(load(), sessionId, title, now())
        store.setHiddenSessionsJson(HiddenSessions.serialize(updated))
        return updated
    }

    suspend fun restore(sessionId: String): List<HiddenSessionMeta> {
        val updated = HiddenSessions.remove(load(), sessionId)
        store.setHiddenSessionsJson(HiddenSessions.serialize(updated))
        return updated
    }

    suspend fun restoreAll(): List<HiddenSessionMeta> {
        store.setHiddenSessionsJson(HiddenSessions.serialize(emptyList()))
        return emptyList()
    }
}
