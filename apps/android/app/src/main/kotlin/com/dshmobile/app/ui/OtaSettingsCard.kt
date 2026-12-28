package com.dshmobile.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.dshmobile.app.ota.OtaCopy
import com.dshmobile.app.ota.OtaRules
import com.dshmobile.app.state.AppViewModel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private fun formatOtaTime(ms: Long): String = SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()).format(Date(ms))

/**
 * 设置页“检查更新”卡片（文案/步骤与 Harmony 0.2.2 对齐）：
 * 当前版本/最新版本/检查中/已是最新/发现新版/失败原因/重试/官网手动下载/下载并安装/进度/安装权限引导；
 * 自动检查频率（每次启动/每天/每周/关闭）、内测渠道、仅 Wi-Fi 下载；内部候选/公钥 pending 提示。
 * 不进入会话/配对页面。
 */
@Composable
fun OtaSettingsCard(vm: AppViewModel) {
    val ota by vm.ota.state.collectAsState()
    val st = ota.updateState
    val busy = ota.busy
    val checkEnabled = !busy && st.state != "downloading" && st.state != "verifying" &&
        st.state != "ready_to_install" && st.state != "permission_required" && st.state != "awaiting_system_install"

    SectionCard {
        SectionTitle(OtaCopy.copy("settings_update_section"))
        HintText(
            OtaCopy.formatCopy("current_version_with_code", mapOf("currentVersion" to ota.currentVersion, "versionCode" to ota.currentVersionCode)),
            UiColors.TEXT_SECONDARY, 12,
        )
        if (ota.trustPending) {
            HintText(OtaCopy.copy("internal_candidate_tag"), UiColors.WARN, 12)
            HintText(OtaCopy.copy("pubkey_pending"), UiColors.WARN, 11)
        }
        HintText(
            if (ota.lastCheckAtMs > 0) OtaCopy.formatCopy("last_check_at", mapOf("time" to formatOtaTime(ota.lastCheckAtMs)))
            else OtaCopy.copy("never_checked"),
            UiColors.TEXT_TERTIARY, 11,
        )

        val statusText = st.message ?: ""
        if (statusText.isNotEmpty()) {
            val color = when (st.state) {
                "failed" -> UiColors.DANGER
                "blocked" -> UiColors.WARN
                "up_to_date" -> UiColors.SUCCESS
                "update_available" -> UiColors.PRIMARY
                else -> UiColors.TEXT_SECONDARY
            }
            HintText(statusText, color, 13)
        }
        if (st.state == "checking") HintText(OtaCopy.copy("check_in_progress_hint"), UiColors.TEXT_TERTIARY, 11)
        if (st.state == "downloading") {
            LinearProgressIndicator(
                progress = { (st.progress.coerceIn(0, 100)) / 100f },
                modifier = Modifier.fillMaxWidth(),
            )
        }
        if (st.state == "failed" && !st.reason.isNullOrEmpty()) {
            HintText("原因：${st.reason}", UiColors.TEXT_TERTIARY, 11)
        }

        val variant = ota.variant
        if (variant != null && st.state == "update_available") {
            SectionTitle(OtaCopy.copy("update_available_title"))
            HintText(OtaCopy.formatCopy("settings_latest_version", mapOf("latestVersion" to variant.version)), UiColors.TEXT, 13)
            val channelLabel = if (variant.channel == "beta") OtaCopy.copy("channel_label_beta") else OtaCopy.copy("channel_label_stable")
            HintText(OtaCopy.formatCopy("channel_label", mapOf("channel" to channelLabel)), UiColors.TEXT_SECONDARY, 12)
            HintText(OtaCopy.formatCopy("size_label", mapOf("size" to OtaRules.formatSize(variant.size))), UiColors.TEXT_SECONDARY, 12)
            HintText(OtaCopy.copy("settings_release_notes") + "：\n" + variant.notes, UiColors.TEXT_SECONDARY, 12)
            HintText(
                OtaCopy.formatCopy(
                    "gateway_compat_info",
                    mapOf(
                        "minGatewayVersion" to variant.minGatewayVersion,
                        "appMin" to variant.protocolRange.app[0], "appMax" to variant.protocolRange.app[1],
                        "gwMin" to variant.protocolRange.gateway[0], "gwMax" to variant.protocolRange.gateway[1],
                    ),
                ),
                UiColors.TEXT_TERTIARY, 11,
            )
        }
        if (ota.notice.isNotEmpty()) HintText(ota.notice, UiColors.WARN, 12)
        if (ota.certDebugPin) HintText(OtaCopy.copy("debug_self_pin"), UiColors.WARN, 11)

        // 主操作行：检查更新 + 当前状态对应动作
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PillButton(
                text = OtaCopy.copy("settings_check_button"),
                enabled = checkEnabled,
                onClick = { vm.launch { vm.ota.checkForUpdates(manual = true) } },
            )
            when (st.state) {
                "update_available" -> PillButton(text = OtaCopy.copy("download_and_install"), onClick = { vm.ota.startDownload() })
                "downloading" -> PillButton(text = OtaCopy.copy("cancel"), primary = false, onClick = { vm.ota.cancelDownload() })
                "permission_required" -> PillButton(text = OtaCopy.copy("grant_install_permission"), onClick = { vm.ota.requestInstallPermissionAgain() })
                "ready_to_install" -> PillButton(text = OtaCopy.copy("install_now"), onClick = { vm.ota.install() })
                "failed", "cancelled" -> if (st.canRetry) PillButton(text = OtaCopy.copy("retry"), onClick = { vm.ota.retry() })
                "blocked" -> if (st.canRetry) PillButton(text = OtaCopy.copy("retry"), primary = false, onClick = { vm.ota.retry() })
                else -> {}
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PillButton(text = OtaCopy.copy("manual_download"), primary = false, onClick = { vm.ota.manualDownload() })
            if (st.state == "update_available") {
                PillButton(text = OtaCopy.copy("later"), primary = false, onClick = { vm.ota.dismiss() })
            }
        }
        HintText(OtaCopy.copy("official_download_hint"), UiColors.TEXT_TERTIARY, 11)

        // 自动检查频率（四选一）
        HintText(OtaCopy.copy("settings_auto_check"), UiColors.TEXT, 13)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val autoCheck = ota.prefs.autoCheck
            SelectedPill(OtaCopy.copy("settings_auto_check_launch"), autoCheck == "launch", { vm.ota.setAutoCheck("launch") })
            SelectedPill(OtaCopy.copy("settings_auto_check_daily"), autoCheck == "daily", { vm.ota.setAutoCheck("daily") })
            SelectedPill(OtaCopy.copy("settings_auto_check_weekly"), autoCheck == "weekly", { vm.ota.setAutoCheck("weekly") })
            SelectedPill(OtaCopy.copy("settings_auto_check_off"), autoCheck == "off", { vm.ota.setAutoCheck("off") })
        }
        HintText(OtaCopy.copy("auto_check_hint"), UiColors.TEXT_TERTIARY, 11)

        // 0.3.0 自动安装模式（confirm 默认 / auto；auto_silent 不做）
        HintText(OtaCopy.copy("settings_install_mode"), UiColors.TEXT, 13)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            SelectedPill(
                OtaCopy.copy("install_mode_confirm"), ota.prefs.installMode == "confirm",
                { vm.ota.setInstallMode("confirm") },
            )
            SelectedPill(
                OtaCopy.copy("install_mode_auto"), ota.prefs.installMode == "auto",
                { vm.ota.setInstallMode("auto") },
            )
        }
        HintText(
            if (ota.prefs.installMode == "auto") OtaCopy.copy("install_mode_auto_hint") else OtaCopy.copy("install_mode_confirm_hint"),
            UiColors.TEXT_TERTIARY, 11,
        )
        HintText(OtaCopy.copy("install_mode_auto_charging_note"), UiColors.WARN, 11)

        OtaSwitchRow(OtaCopy.copy("settings_beta_channel"), OtaCopy.copy("settings_beta_channel_hint"), ota.prefs.betaChannel) { vm.ota.setBetaChannel(it) }
        OtaSwitchRow(OtaCopy.copy("settings_wifi_only"), OtaCopy.copy("settings_wifi_only_hint"), ota.prefs.wifiOnly) { vm.ota.setWifiOnly(it) }
        HintText(OtaCopy.copy("wifi_only_android_hint"), UiColors.TEXT_TERTIARY, 11)
    }

    // 手动检查发现新版 → 弹窗（自动检查不弹窗）
    if (ota.showUpdateDialog) {
        val v = ota.variant
        if (v != null) {
            ConfirmDialog(
                title = OtaCopy.copy("update_available_title"),
                message = OtaCopy.formatCopy("update_available_message", mapOf("version" to v.version, "size" to OtaRules.formatSize(v.size))) +
                    "\n\n" + OtaCopy.copy("settings_release_notes") + "：\n" + v.notes,
                confirmText = OtaCopy.copy("download_and_install"),
                onConfirm = { vm.ota.startDownload() },
                onDismiss = { vm.ota.dismissUpdateDialog() },
                dismissText = OtaCopy.copy("later"),
            )
        }
    }
}

@Composable
private fun OtaSwitchRow(title: String, desc: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = title, fontSize = 14.sp, color = UiColors.TEXT)
            HintText(desc, UiColors.TEXT_TERTIARY, 11)
        }
        Switch(
            checked = checked, onCheckedChange = onChange,
            colors = SwitchDefaults.colors(checkedTrackColor = UiColors.PRIMARY, uncheckedTrackColor = Color(0xFFD1D5DB)),
        )
    }
}
