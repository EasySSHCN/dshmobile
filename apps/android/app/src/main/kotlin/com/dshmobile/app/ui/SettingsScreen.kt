
// TODO(二期·需求②连接保活): 镜像 Harmony 0.2.2 实现——档位约束(off/12h/24h/7d/永久)驱动周期探测节奏(60s/5min,
// 低于 relay deviceBurst=10/60rpm 限流 10x 余量) + 指数退避自动重连; 终态 1008/4000/4001 与
// unauthenticated/forbidden/conflict 永不自动重连(红线); classifyOfflineDetail 断因分类;
// SessionService ctrl 计数封顶(N=3 -> host_offline); rekey_required 不算断线; 重连走持久 relayToken
// -> ctrl device_connected -> ReconnectHost 新临时密钥 hs 三步, 不需重新配对; 四态状态点绿点锚定
// hs finish/e2e 实证时间戳(PC 离线不伪装在线)。方案: docs/方案-保活与设置分类-20261221.md §2.4。
package com.dshmobile.app.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import com.dshmobile.app.model.KeepaliveLogic
import com.dshmobile.app.model.SettingsSections
import com.dshmobile.app.service.KeepaliveService
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.dshmobile.app.model.E2eStatusCopy
import com.dshmobile.app.model.SessionDiffCopy
import com.dshmobile.app.model.SessionListLogic
import com.dshmobile.app.model.UiTexts
import com.dshmobile.app.model.TransportCopy
import com.dshmobile.app.model.VoiceModeCopy
import com.dshmobile.app.model.VoiceSend
import com.dshmobile.app.state.AppController
import com.dshmobile.app.state.AppViewModel
import com.dshmobile.core.settings.HiddenSessionMeta
import com.dshmobile.core.settings.HiddenSessions
import java.util.Locale

private enum class SettingsDialog { NONE, RESTORE_ALL, UNPAIR, ROTATE, CLEAR, ONLINE_VOICE, KEEPALIVE_BATTERY }

@Composable
fun SettingsScreen(vm: AppViewModel, onBack: () -> Unit, onOpenFeedback: () -> Unit = {}) {
    val state by vm.state.collectAsState()
    val controller = vm.controller
    val context = LocalContext.current
    // 语音发送方式文案（四语言最小层；按系统 locale 解析）
    val voiceCopy = remember { VoiceModeCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    // 0.3.3 会话列表局部刷新开关文案（四语言最小层；按系统 locale 解析）
    val diffCopy = remember { SessionDiffCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    // M1 新增文案四语言最小层（与 Harmony UiTexts 逐字一致；按系统 locale 解析）
    val transportCopy = remember { TransportCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    // P0 端到端加密就绪状态四语言最小层（保活卡显示“端到端加密已就绪/未就绪”；绿色=已连接）
    val e2eCopy = remember { E2eStatusCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    var localMessage by remember { mutableStateOf("") }
    var dialog by remember { mutableStateOf(SettingsDialog.NONE) }
    val notificationPermissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { /* 通知权限拒绝时服务仍可运行（通知不可见）；不阻断保活 */ }

    // 授权状态（相机/麦克风）：进入页面与 ON_RESUME 时刷新
    var camGranted by remember { mutableStateOf(false) }
    var micGranted by remember { mutableStateOf(false) }
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val refresh = {
            camGranted = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
            micGranted = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        }
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) refresh() }
        lifecycleOwner.lifecycle.addObserver(observer)
        refresh()
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(Unit) { controller.initTts() }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            PillButton(text = UiTexts.BACK, onClick = onBack, primary = false)
            PageTitle(UiTexts.SETTINGS_TITLE)
        }
        Column(
            modifier = Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (localMessage.isNotEmpty()) StatusBanner(localMessage, "success")

            // ---- 组头：通用（需求③方案B：卡片分组+吸顶组头；组头纯静态，不承载交互） ----
            SectionHeader(UiTexts.SECTION_GENERAL)

            // ---- 会话列表显示（归档两开关） ----
            SectionCard {
                SectionTitle(UiTexts.SESSION_LIST_DISPLAY)
                SwitchRow(UiTexts.SHOW_ACTIVE, UiTexts.SHOW_ACTIVE_DESC, state.settings.showActiveSessions) { controller.setShowActive(it) }
                SwitchRow(UiTexts.SHOW_ARCHIVED, UiTexts.SHOW_ARCHIVED_DESC, state.settings.showArchivedSessions) { controller.setShowArchived(it) }
                HintText(UiTexts.BOTH_OFF_HINT, UiColors.TEXT_TERTIARY, 11)
                // 0.3.3：会话列表 diff 局部刷新实验开关（默认关闭；关闭即回退旧整表刷新；仅本机偏好，不改电脑端/协议）
                SwitchRow(
                    diffCopy.sessionListDiffTitle,
                    diffCopy.sessionListDiffDesc,
                    state.settings.sessionListDiffEnabled,
                ) { controller.setSessionListDiffEnabled(it) }
            }

            // ---- 会话范围（三档） ----
            SectionCard {
                SectionTitle(UiTexts.SESSION_SCOPE)
                HintText(UiTexts.SESSION_SCOPE_DESC, UiColors.TEXT_TERTIARY, 11)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val scope = state.scope
                    SelectedPill(UiTexts.SCOPE_ALL, scope == "all", { controller.setWorkspaceScope("all") })
                    SelectedPill(UiTexts.SCOPE_PHONE, scope == "phone", { controller.setWorkspaceScope("phone") })
                    SelectedPill(UiTexts.SCOPE_PC, scope == "pc", { controller.setWorkspaceScope("pc") })
                }
                HintText(UiTexts.SCOPE_CURRENT_PREFIX + SessionListLogic.workspaceScopeLabel(state.scope) + UiTexts.SCOPE_FOOTNOTE, UiColors.TEXT_TERTIARY, 11)
            }

            // ---- 已隐藏的会话 ----
            SectionCard {
                SectionTitle(UiTexts.HIDDEN_SESSIONS)
                HintText(UiTexts.HIDDEN_SESSIONS_DESC, UiColors.TEXT_TERTIARY, 11)
                val hidden = state.hiddenSessions
                if (hidden.isEmpty()) {
                    HintText(UiTexts.HIDDEN_EMPTY, UiColors.TEXT_TERTIARY, 12)
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(text = UiTexts.HIDDEN_COUNT_PREFIX + hidden.size + UiTexts.HIDDEN_COUNT_SUFFIX, fontSize = 12.sp, color = UiColors.TEXT_SECONDARY, modifier = Modifier.weight(1f))
                        PillButton(text = UiTexts.RESTORE_ALL, onClick = { dialog = SettingsDialog.RESTORE_ALL }, primary = false)
                    }
                    for (h in hidden) HiddenRow(h) {
                        vm.launch { controller.restoreHiddenSession(h.sessionId) }
                        localMessage = "已恢复显示"
                    }
                }
            }

            // ---- 0.3.0 vc11 锁定竖屏（默认开=锁竖屏；关闭=跟随系统可旋转；即时生效+持久化） ----
            SectionCard(modifier = Modifier.testTag(SettingsSections.CARD_PORTRAIT_LOCK)) {
                SwitchRow(
                    title = UiTexts.PORTRAIT_LOCK_TITLE,
                    desc = UiTexts.PORTRAIT_LOCK_DESC,
                    checked = state.settings.portraitLockEnabled,
                ) { controller.setPortraitLockEnabled(it) }
            }

            // ---- 组头：语音 ----
            SectionHeader(UiTexts.SECTION_VOICE)

            // ---- 语音引擎三态 ----
            SectionCard {
                SectionTitle(UiTexts.VOICE_ENGINE)
                HintText(UiTexts.VOICE_ENGINE_DESC, UiColors.TEXT_SECONDARY, 12)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SelectedPill(UiTexts.VOICE_PC_OFFLINE, state.settings.voiceMode == "pc_offline", { controller.setVoiceMode("pc_offline") })
                    SelectedPill(UiTexts.VOICE_PHONE_OFFLINE, false, { localMessage = UiTexts.VOICE_PHONE_OFFLINE_UNSUPPORTED })
                    SelectedPill(UiTexts.VOICE_ONLINE, false, { dialog = SettingsDialog.ONLINE_VOICE })
                }
                HintText(UiTexts.VOICE_PHONE_ONLINE_DESC, UiColors.TEXT_TERTIARY, 11)
            }

            // ---- 语音发送方式（2026-12-24：按住说话 默认 / 按一下说话；即时生效 + 持久化 voice_send_mode） ----
            SectionCard(modifier = Modifier.testTag("settingsCardVoiceSendMode")) {
                SectionTitle(voiceCopy.voiceSendModeTitle)
                val sendMode = VoiceSend.normalizeVoiceSendMode(state.settings.voiceSendMode)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    SelectedPill(
                        text = voiceCopy.voiceSendModeHold,
                        selected = sendMode == VoiceSend.MODE_HOLD,
                        onClick = { controller.setVoiceSendMode(VoiceSend.MODE_HOLD) },
                        modifier = Modifier.weight(1f).testTag("voiceSendModeHold")
                            .semantics { contentDescription = voiceCopy.voiceSendModeHold },
                    )
                    SelectedPill(
                        text = voiceCopy.voiceSendModeTap,
                        selected = sendMode == VoiceSend.MODE_TAP,
                        onClick = { controller.setVoiceSendMode(VoiceSend.MODE_TAP) },
                        modifier = Modifier.weight(1f).testTag("voiceSendModeTap")
                            .semantics { contentDescription = voiceCopy.voiceSendModeTap },
                    )
                }
            }

            // ---- 在线能力开关（默认关闭、置灰） ----
            SectionCard {
                SectionTitle(UiTexts.ONLINE_SWITCHES_TITLE)
                SwitchRow(UiTexts.ONLINE_VOICE, UiTexts.ONLINE_VOICE_DESC, false, enabled = false) {}
                SwitchRow(UiTexts.ONLINE_TTS, UiTexts.ONLINE_TTS_DESC, false, enabled = false) {}
                HintText(UiTexts.ONLINE_CONFIRM_HINT, UiColors.WARN, 11)
            }

            // ---- 回复朗读（TTS 三档） ----
            SectionCard {
                SectionTitle(UiTexts.READ_ALOUD_TITLE)
                HintText(UiTexts.READ_ALOUD_DESC, UiColors.TEXT_TERTIARY, 11)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val m = state.settings.ttsReadMode
                    SelectedPill(UiTexts.TTS_OFF, m == "off", { controller.setTtsReadMode("off") })
                    SelectedPill(UiTexts.TTS_MANUAL, m == "manual", { controller.setTtsReadMode("manual") })
                    SelectedPill(UiTexts.TTS_AUTO, m == "auto", { controller.setTtsReadMode("auto") })
                }
                PillButton(text = UiTexts.PROBE_TTS, onClick = { controller.probeTts() }, primary = false)
                if (state.ttsProbeText.isNotEmpty()) HintText(state.ttsProbeText, Color(0xFF374151), 12)
                if (state.tts.error.isNotEmpty()) HintText(state.tts.error, UiColors.WARN, 12)
                // 0.2.4 同步（Harmony）：新消息提示音开关（默认开；短提示音≠自动朗读，两者可并存）
                SwitchRow(
                    title = UiTexts.NEW_MESSAGE_SOUND_TITLE,
                    desc = UiTexts.NEW_MESSAGE_SOUND_DESC,
                    checked = state.settings.newMessageSoundEnabled,
                ) { controller.setNewMessageSoundEnabled(it) }
            }

            // ---- 组头：更新（OTA 卡挂“更新”组） ----
            SectionHeader(UiTexts.SECTION_UPDATE)
            OtaSettingsCard(vm)

            // ---- 组头：连接（0.3.0 保活二期 + 快速配对 + 服务器与设备） ----
            SectionHeader(UiTexts.SECTION_CONNECTION)

            // ---- LAN 直连（M1）：当前连接方式 + 局域网直连/跨网直连开关（默认开；键名同 Harmony） ----
            SectionCard {
                SectionTitle(transportCopy.connectionMethodTitle)
                val nowMs = System.currentTimeMillis()
                // 仅 paired 且 authenticated/open/reconnecting 才显示标签；connecting/offline/error 显示 “—” 不声称已连接。
                val transportNow = if (state.showTransportLabel()) state.transportLabel(nowMs) else "—"
                Text(text = transportNow, fontSize = 13.sp, color = Color(0xFF374151))
                SwitchRow(
                    title = transportCopy.stLanDirect,
                    desc = transportCopy.stLanDirectDesc,
                    checked = state.settings.lanDirectEnabled,
                ) { controller.setLanDirectEnabled(it) }
                SwitchRow(
                    title = transportCopy.stSrflx,
                    desc = transportCopy.stSrflxDesc,
                    checked = state.settings.srflxEnabled,
                ) { controller.setSrflxEnabled(it) }
            }

            // ---- 0.3.0 连接保活（off/hours/days/weeks/always；off 默认零回归） ----
            SectionCard {
                SectionTitle(UiTexts.KEEPALIVE_TITLE)
                HintText(UiTexts.KEEPALIVE_DESC, UiColors.TEXT_TERTIARY, 11)
                val km = KeepaliveLogic.normalizeKeepaliveMode(state.settings.keepaliveMode)
                fun pick(mode: String) {
                    controller.setKeepaliveMode(mode)
                    if (KeepaliveLogic.requiresForegroundService(mode) && !state.settings.keepaliveServiceConsent) {
                        dialog = SettingsDialog.KEEPALIVE_BATTERY
                    }
                }
                // r18 对齐 Harmony：五档 关/12小时/24小时/7天/永久 同一行不换行（等分权重 + 紧凑内边距 + 单行裁切）
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    SelectedPill(UiTexts.KEEPALIVE_LABEL_OFF, km == KeepaliveLogic.MODE_OFF, { pick(KeepaliveLogic.MODE_OFF) }, modifier = Modifier.weight(1f), compact = true)
                    SelectedPill(UiTexts.KEEPALIVE_LABEL_HOURS, km == KeepaliveLogic.MODE_HOURS, { pick(KeepaliveLogic.MODE_HOURS) }, modifier = Modifier.weight(1f), compact = true)
                    SelectedPill(UiTexts.KEEPALIVE_LABEL_DAYS, km == KeepaliveLogic.MODE_DAYS, { pick(KeepaliveLogic.MODE_DAYS) }, modifier = Modifier.weight(1f), compact = true)
                    SelectedPill(UiTexts.KEEPALIVE_LABEL_WEEKS, km == KeepaliveLogic.MODE_WEEKS, { pick(KeepaliveLogic.MODE_WEEKS) }, modifier = Modifier.weight(1f), compact = true)
                    SelectedPill(UiTexts.KEEPALIVE_LABEL_ALWAYS, km == KeepaliveLogic.MODE_ALWAYS, { pick(KeepaliveLogic.MODE_ALWAYS) }, modifier = Modifier.weight(1f), compact = true)
                }
                // 需求方2026-12-25：按 Harmony “连接保活”卡片结构与文案对齐——档位按钮之后、
                // 说明/服务状态之前放状态行：圆点状态色 + 连接状态文案 + 上次在线（同 Text 空格拼接）+ 传输标签（单独一行）。
                // 仅本卡片显示（会话列表/顶栏不显示上次在线）；状态与时间共用 keepaliveNowMs 快照；窄屏允许换行、不截断。
                val keepaliveNowMs = System.currentTimeMillis()
                val keepaliveStatus = state.connectionStatus(keepaliveNowMs)
                val keepaliveDotColor = when (keepaliveStatus) {
                    "green" -> Color(0xFF16A34A)
                    "yellow" -> Color(0xFFD97706)
                    "red" -> Color(0xFFDC2626)
                    else -> Color(0xFF9CA3AF)
                }
                val keepaliveStatusText = when {
                    // authenticated = 已连接（绿色=已连接且加密已就绪；黄色=已连接但加密实证缺失/过期）
                    state.connection == "authenticated" -> e2eCopy.connGreen
                    keepaliveStatus == "red" -> UiTexts.KEEPALIVE_STATUS_RED
                    keepaliveStatus == "yellow" -> when (state.connection) {
                        "reconnecting" -> UiTexts.KEEPALIVE_STATUS_RECONNECTING
                        "open" -> UiTexts.KEEPALIVE_STATUS_HANDSHAKING
                        else -> UiTexts.KEEPALIVE_STATUS_CONNECTING
                    }
                    else -> UiTexts.KEEPALIVE_STATUS_DISCONNECTED
                }
                // P0：端到端加密就绪状态（按现有 connectionStatus 判定，不新造状态）：绿色=已就绪；其余/异常=未就绪
                val keepaliveE2eReady = keepaliveStatus == "green"
                val keepaliveE2eText = if (keepaliveE2eReady) e2eCopy.e2eReady else e2eCopy.e2eNotReady
                // 有配对且 lastEvidenceAtMs>0 才显示上次在线（始终 HH:MM，包括 <60s；不按 connection 隐藏）；传输标签按实际枚举/文案。
                // 与 Harmony 结构对齐：圆点（状态色）+ 状态文案 + 上次在线同一行文本流（可换行，不截断）；传输标签单独一行。
                val keepaliveLastOnline = KeepaliveLogic.lastOnlineText(state.paired, state.lastEvidenceAtMs, keepaliveNowMs)
                val keepaliveStatusLine = buildAnnotatedString {
                    withStyle(SpanStyle(color = keepaliveDotColor)) { append("● ") }
                    append(keepaliveStatusText)
                    if (keepaliveLastOnline.isNotEmpty()) {
                        append(" ")
                        append(keepaliveLastOnline)
                    }
                }
                val keepaliveTransport = if (state.showTransportLabel()) state.transportLabel(keepaliveNowMs) else ""
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = keepaliveStatusLine,
                        fontSize = 13.sp,
                        color = UiColors.TEXT_SECONDARY,
                        softWrap = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    if (keepaliveTransport.isNotEmpty()) {
                        Text(
                            text = "· " + keepaliveTransport,
                            fontSize = 13.sp,
                            color = UiColors.TEXT_TERTIARY,
                            softWrap = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    // P0：端到端加密就绪状态独立一行（绿色=已就绪；非绿色/异常=未就绪）
                    Text(
                        text = keepaliveE2eText,
                        fontSize = 13.sp,
                        color = if (keepaliveE2eReady) UiColors.SUCCESS else UiColors.WARN,
                        softWrap = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                HintText(UiTexts.KEEPALIVE_ALWAYS_NOTE, UiColors.TEXT_TERTIARY, 11)
                val serviceEnabled = state.paired && KeepaliveLogic.foregroundServiceEnabled(km, state.settings.keepaliveServiceConsent)
                HintText(
                    if (serviceEnabled) UiTexts.KEEPALIVE_SERVICE_RUNNING else UiTexts.KEEPALIVE_SERVICE_NOT_RUNNING,
                    if (serviceEnabled) UiColors.SUCCESS else UiColors.TEXT_SECONDARY, 12,
                )
                HintText(UiTexts.KEEPALIVE_APPROX_NOTE, UiColors.WARN, 11)
            }

            // ---- 配对：快速配对（自动确认 SAS）开关（0.2.2；默认关闭；文案与 Harmony 共用逐字一致） ----
            SectionCard {
                SectionTitle(UiTexts.PAIR)
                SwitchRow(
                    title = UiTexts.FAST_PAIRING_AUTO_CONFIRM,
                    desc = UiTexts.FAST_PAIRING_AUTO_CONFIRM_DESC,
                    checked = state.settings.fastPairingAutoConfirm,
                ) { controller.setFastPairingAutoConfirm(it) }
            }

            // ---- 服务器与设备 ----
            SectionCard {
                SectionTitle(UiTexts.SERVER_TITLE)
                Text(text = state.relayUrl.ifEmpty { UiTexts.NO_SERVER }, fontSize = 13.sp, color = Color(0xFF374151))
                Text(text = UiTexts.LOCAL_DEVICE_NAME + state.deviceName, fontSize = 13.sp, color = Color(0xFF374151))
                Text(text = UiTexts.PC_FINGERPRINT + state.hostFingerprint.ifEmpty { "—" }, fontSize = 13.sp, color = Color(0xFF374151))
                Text(text = UiTexts.DEVICE_ID + state.deviceId.ifEmpty { "—" }, fontSize = 13.sp, color = Color(0xFF374151))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PillButton(text = UiTexts.UNPAIR, onClick = { dialog = SettingsDialog.UNPAIR }, enabled = state.paired, danger = true)
                    PillButton(text = UiTexts.ROTATE_KEYS, onClick = { dialog = SettingsDialog.ROTATE }, enabled = state.paired, danger = true)
                    PillButton(text = UiTexts.CLEAR_LOCAL, onClick = { dialog = SettingsDialog.CLEAR }, danger = true)
                }
                HintText(UiTexts.DEVICE_MANAGEMENT + "：" + UiTexts.DEVICE_MANAGEMENT_DESC, UiColors.TEXT_TERTIARY, 11)
            }

            // ---- 权限引导（Android 平台说明） ----
            SectionCard {
                SectionTitle(UiTexts.PERMISSION_GUIDE)
                HintText(UiTexts.PERMISSION_GUIDE_CAMERA + "（" + (if (camGranted) UiTexts.PERMISSION_GRANTED else UiTexts.PERMISSION_DENIED) + "）", UiColors.TEXT_SECONDARY, 12)
                HintText(UiTexts.PERMISSION_GUIDE_MIC + "（" + (if (micGranted) UiTexts.PERMISSION_GRANTED else UiTexts.PERMISSION_DENIED) + "）", UiColors.TEXT_SECONDARY, 12)
                PillButton(
                    text = UiTexts.OPEN_SYSTEM_SETTINGS, primary = false,
                    onClick = {
                        try {
                            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + context.packageName))
                            context.startActivity(intent)
                        } catch (_: Exception) {}
                    },
                )
            }

            // ---- 组头：关于（权限引导 + 版本与诊断） ----
            SectionHeader(UiTexts.SECTION_ABOUT)

            // ---- 版本与诊断 ----
            SectionCard {
                SectionTitle(UiTexts.VERSION_DIAG)
                HintText("DSH手控 ${state.appVersion}（Android · com.dshmobile.app）", UiColors.TEXT_SECONDARY, 12)
                HintText(UiTexts.SOLUTION_LINE, UiColors.TEXT_SECONDARY, 12)
                SwitchRow(UiTexts.DIAG_LOG, UiTexts.DIAG_LOG_DESC, state.settings.diagnosticLogging) { controller.setDiagnosticLogging(it) }
                // M3：脱敏诊断环（仅 diagnosticLogging 开启时记录）——只读条数 + 复制/清空（证据导出/可清理）。
                // 只展示固定字段脱敏行，不在界面/剪贴板输出 token、正文、证书指纹、设备标识或完整地址。
                if (state.settings.diagnosticLogging) {
                    val diagCount = controller.diagCount()
                    HintText(UiTexts.DIAG_COUNT_PREFIX + diagCount + UiTexts.DIAG_COUNT_SUFFIX, UiColors.TEXT_TERTIARY, 11)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        PillButton(
                            text = UiTexts.DIAG_COPY,
                            primary = false,
                            modifier = Modifier.testTag("diagLogCopy"),
                            onClick = {
                                localMessage = if (controller.copyDiagLog()) UiTexts.DIAG_COPY_DONE else UiTexts.DIAG_COPY_EMPTY
                            },
                        )
                        PillButton(
                            text = UiTexts.DIAG_CLEAR,
                            primary = false,
                            modifier = Modifier.testTag("diagLogClear"),
                            onClick = {
                                controller.clearDiagLog()
                                localMessage = UiTexts.DIAG_CLEARED
                            },
                        )
                    }
                }
                SwitchRow(UiTexts.DEMO_DATA, UiTexts.DEMO_DATA_DESC, state.settings.demoMode) {
                    controller.setDemoMode(it)
                    if (it) localMessage = "已开启本地演示数据（占位，仅 UI 预览）" else localMessage = "已关闭本地演示数据"
                }
            }

            // ---- 匿名使用统计（opt-in，默认关；DSHPlug 对接规范 2026-12-23 §1） ----
            SectionCard {
                SectionTitle(UiTexts.STATS_OPT_IN)
                SwitchRow(
                    title = UiTexts.STATS_OPT_IN,
                    desc = UiTexts.STATS_OPT_IN_DESC,
                    checked = state.settings.statsEnabled,
                ) { controller.setStatsEnabled(it) }
                HintText(UiTexts.STATS_PRIVACY_NOTE, UiColors.TEXT_TERTIARY, 11)
                PillButton(
                    text = UiTexts.STATS_RESET_ANON_ID,
                    primary = false,
                    modifier = Modifier.testTag("statsResetAnonId"),
                    onClick = {
                        vm.launch {
                            try {
                                controller.resetAnonId()
                                context.toast(UiTexts.STATS_RESET_ANON_ID_DONE)
                            } catch (_: Exception) {
                                context.toast(UiTexts.STATS_RESET_ANON_ID_FAILED)
                            }
                        }
                    },
                )
                HintText(UiTexts.STATS_RESET_ANON_ID_DESC, UiColors.TEXT_TERTIARY, 11)
                var apiBaseInput by remember(state.settings.statsApiBaseUrl) { mutableStateOf(state.settings.statsApiBaseUrl) }
                Text(text = UiTexts.STATS_API_BASE_LABEL, fontSize = 13.sp, color = UiColors.TEXT)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    AppTextField(
                        value = apiBaseInput,
                        onValueChange = { apiBaseInput = it },
                        placeholder = UiTexts.STATS_API_BASE_PLACEHOLDER,
                        modifier = Modifier.weight(1f),
                    )
                    PillButton(
                        text = UiTexts.STATS_API_BASE_SAVE,
                        primary = false,
                        onClick = {
                            val normalized = com.dshmobile.app.model.StatsLogic.normalizeApiBase(apiBaseInput)
                            if (normalized == null) {
                                context.toast(UiTexts.STATS_API_BASE_INVALID)
                            } else {
                                apiBaseInput = normalized
                                vm.launch { controller.setStatsApiBaseUrl(normalized) }
                                context.toast(UiTexts.STATS_API_BASE_SAVED)
                            }
                        },
                    )
                }
            }

            // ---- 用户反馈入口（DSHPlug 对接规范 2026-12-23 §3；仅 App 内，不公开） ----
            SectionCard {
                SectionTitle(UiTexts.FEEDBACK_ENTRY)
                HintText(UiTexts.FEEDBACK_ENTRY_DESC, UiColors.TEXT_TERTIARY, 11)
                PillButton(text = UiTexts.FEEDBACK_ENTRY, onClick = onOpenFeedback, primary = false)
            }
        }
    }

    when (dialog) {
        SettingsDialog.RESTORE_ALL -> ConfirmDialog(
            title = UiTexts.RESTORE_ALL_TITLE, message = UiTexts.RESTORE_ALL_MESSAGE, confirmText = UiTexts.RESTORE_ALL,
            onConfirm = {
                dialog = SettingsDialog.NONE
                vm.launch { controller.restoreAllHiddenSessions() }
                localMessage = "已恢复全部已隐藏的会话"
            },
            onDismiss = { dialog = SettingsDialog.NONE },
        )
        SettingsDialog.UNPAIR -> ConfirmDialog(
            title = UiTexts.UNPAIR_TITLE, message = UiTexts.UNPAIR_MESSAGE, confirmText = UiTexts.UNPAIR,
            onConfirm = {
                dialog = SettingsDialog.NONE
                vm.launch { controller.unpair(); localMessage = UiTexts.PAIRING_CLEARED }
            },
            onDismiss = { dialog = SettingsDialog.NONE },
        )
        SettingsDialog.ROTATE -> ConfirmDialog(
            title = UiTexts.ROTATE_TITLE, message = UiTexts.ROTATE_MESSAGE, confirmText = UiTexts.ROTATE_KEYS,
            onConfirm = {
                dialog = SettingsDialog.NONE
                vm.launch { controller.rotateKeys(); localMessage = UiTexts.ROTATED }
            },
            onDismiss = { dialog = SettingsDialog.NONE },
        )
        SettingsDialog.CLEAR -> ConfirmDialog(
            title = UiTexts.CLEAR_TITLE, message = UiTexts.CLEAR_MESSAGE, confirmText = UiTexts.CLEAR_LOCAL_DIALOG,
            onConfirm = {
                dialog = SettingsDialog.NONE
                vm.launch { controller.clearLocalData(); vm.ota.onLocalDataCleared(); localMessage = UiTexts.CLEARED }
            },
            onDismiss = { dialog = SettingsDialog.NONE },
        )
        SettingsDialog.KEEPALIVE_BATTERY -> ConfirmDialog(
            title = UiTexts.KEEPALIVE_BATTERY_TITLE, message = UiTexts.KEEPALIVE_BATTERY_MESSAGE,
            confirmText = UiTexts.KEEPALIVE_BATTERY_CONFIRM,
            onConfirm = {
                dialog = SettingsDialog.NONE
                controller.setKeepaliveServiceConsent(true)
                if (Build.VERSION.SDK_INT >= 33 &&
                    ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                ) {
                    notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                }
            },
            onDismiss = { dialog = SettingsDialog.NONE },
            dismissText = UiTexts.KEEPALIVE_BATTERY_CANCEL,
        )
        SettingsDialog.ONLINE_VOICE -> ConfirmDialog(
            title = UiTexts.ONLINE_VOICE_TITLE, message = UiTexts.ONLINE_VOICE_MESSAGE, confirmText = UiTexts.KNOW_IT,
            onConfirm = { dialog = SettingsDialog.NONE }, onDismiss = { dialog = SettingsDialog.NONE }, singleButton = true,
        )
        SettingsDialog.NONE -> {}
    }
}

@Composable
private fun SectionHeader(title: String) {
    Text(
        text = title,
        fontSize = 13.sp,
        fontWeight = FontWeight.Bold,
        color = UiColors.TEXT_TERTIARY,
        modifier = Modifier.fillMaxWidth().semantics { contentDescription = title },
    )
}

@Composable
private fun SwitchRow(title: String, desc: String, checked: Boolean, enabled: Boolean = true, onChange: (Boolean) -> Unit) {
    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(text = title, fontSize = 14.sp, color = UiColors.TEXT)
            HintText(desc, UiColors.TEXT_TERTIARY, 11)
        }
        Switch(
            checked = checked, onCheckedChange = onChange, enabled = enabled,
            modifier = Modifier.semantics { contentDescription = title },
            colors = SwitchDefaults.colors(checkedTrackColor = UiColors.PRIMARY, uncheckedTrackColor = Color(0xFFD1D5DB)),
        )
    }
}

@Composable
private fun HiddenRow(h: HiddenSessionMeta, onRestore: () -> Unit) {
    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = HiddenSessions.hiddenSessionDisplayTitle(h), fontSize = 14.sp, color = UiColors.TEXT, maxLines = 1)
            HintText("会话 ID：" + h.sessionId.take(8) + "…", UiColors.TEXT_TERTIARY, 11)
        }
        PillButton(text = UiTexts.RESTORE, onClick = onRestore)
    }
}
