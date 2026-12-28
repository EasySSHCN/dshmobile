package com.dshmobile.app.ui

import android.app.Activity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.dshmobile.app.model.UiTexts
import com.dshmobile.app.qr.QrScanContract
import com.dshmobile.app.state.AppViewModel
import com.dshmobile.core.pairing.PairingLogic
import com.dshmobile.core.pairing.PairingScanLogic
import kotlinx.coroutines.delay

@Composable
fun PairingScreen(vm: AppViewModel, onBack: () -> Unit) {
    val state by vm.state.collectAsState()
    val context = LocalContext.current
    val p = state.pairing
    val paired = state.paired
    val controller = vm.controller

    val scanLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val data = result.data
        val raw = data?.getStringExtra(QrScanContract.EXTRA_RAW_TEXT)
        if (result.resultCode == Activity.RESULT_OK && raw != null) {
            controller.onScanResult(raw, null)
        } else {
            val err = data?.getStringExtra(QrScanContract.EXTRA_ERROR) ?: if (result.resultCode == Activity.RESULT_CANCELED) QrScanContract.ERROR_CANCELLED else QrScanContract.ERROR_SCAN_FAILED
            controller.onScanResult(null, err)
        }
    }

    // 口令输入框：显式管理 text + selection（P-06）。第 5 位起显示串会插入连字符，
    // 必须用 applyPairCodeFieldEdit 把光标按“光标前数字个数”映射回显示串，不能沿用 String 版旧 offset。
    var codeField by remember { mutableStateOf(TextFieldValue("")) }
    var lastLocalDigits by remember { mutableStateOf("") }
    val formattedCode = PairingScanLogic.displayPairCodeInput(p.codeInput)
    // 外部变化（扫码/粘贴/清空/复位）时同步文本；文本相同不覆盖，避免打断用户编辑中的光标。
    // lastLocalDigits 防止“本地输入已写入 codeField、模型状态尚未回传到本帧”时旧组合帧把新输入覆盖回旧值。
    LaunchedEffect(formattedCode) {
        if (formattedCode != lastLocalDigits && codeField.text != formattedCode) {
            codeField = TextFieldValue(formattedCode, selection = TextRange(formattedCode.length))
            lastLocalDigits = formattedCode
        }
    }

    // 配对页可见即暂停设备通道（旧配对记录也不抢连）；退出时恢复/取消由 onPairingPageLeave 统一处理。
    LaunchedEffect(Unit) { controller.onPairingPageEnter() }

    DisposableEffect(Unit) {
        onDispose { controller.onPairingPageLeave() }
    }

    LaunchedEffect(p.deadlineMs, p.state) {
        while (p.deadlineMs > 0L && (p.state == "waiting_host" || p.state == "sas" || p.state == "starting")) {
            controller.tickPairing()
            delay(500)
        }
    }

    // 配对状态卡片在长表单的最下方（首屏外）。状态一变化就立即滚到卡片：
    //  - ON 自动确认：SAS 必须真正上屏并至少停留 1200ms，否则 1200ms 后自动确认时用户什么都没看到；
    //  - 完成后 done 卡片（进入会话列表）与失败卡片同样必须可见，不能停在看似 idle 的表单首屏。
    val scrollState = rememberScrollState()
    LaunchedEffect(p.state, p.sas) {
        val statusVisible = p.state == "starting" || p.state == "waiting_host" || p.state == "sas" ||
            p.state == "confirming" || p.state == "done" || p.state == "failed"
        if (!statusVisible) return@LaunchedEffect
        withFrameNanos { }                       // 等新状态卡片完成一次布局
        scrollState.scrollTo(scrollState.maxValue)
        withFrameNanos { }                       // 等滚动后的卡片完成布局/绘制
        if (scrollState.value < scrollState.maxValue) scrollState.scrollTo(scrollState.maxValue)
        withFrameNanos { }                       // 再多等一帧：确保卡片已真正画到屏幕上
        if (p.state == "sas" && p.sas.isNotEmpty()) controller.onSasDisplayed()
    }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            PillButton(text = UiTexts.BACK, onClick = onBack, primary = false)
            PageTitle(UiTexts.PAIR_TITLE)
        }
        StatusBanner(state.errorText, "error")
        Column(
            modifier = Modifier.fillMaxWidth().weight(1f).verticalScroll(scrollState).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(text = UiTexts.PAIR_LOCAL_DEVICE + state.deviceName, fontSize = 13.sp, color = Color(0xFF374151))

            // 扫描二维码（QrScanActivity；首次 CAMERA 系统弹窗 + 应用内说明属白名单）
            PillButton(
                text = if (p.scanning) UiTexts.SCANNING_QR else UiTexts.SCAN_QR,
                onClick = {
                    if (!p.scanning && !state.pairingBusy) {
                        controller.onScanStarted()
                        scanLauncher.launch(QrScanContract.newIntent(context))
                    }
                },
                enabled = !p.scanning && !state.pairingBusy,
                modifier = Modifier.fillMaxWidth(),
            )
            HintText(UiTexts.SCAN_RATIONALE, UiColors.TEXT_SECONDARY, 12)

            if (p.scanNotice.isNotEmpty()) {
                Text(
                    text = p.scanNotice, fontSize = 12.sp,
                    color = if (p.scanNoticeIsError) UiColors.DANGER else UiColors.PRIMARY,
                    modifier = Modifier.fillMaxWidth().background(
                        if (p.scanNoticeIsError) Color(0xFFFEF2F2) else Color(0xFFEFF6FF), RoundedCornerShape(8.dp),
                    ).padding(10.dp),
                )
            }

            Text(text = UiTexts.PAIR_CONTENT_LABEL, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT)
            AppTextField(
                value = p.inviteText,
                onValueChange = { controller.onInviteTextChange(it) },
                placeholder = UiTexts.PAIR_CONTENT_PLACEHOLDER,
                enabled = !state.pairingBusy,
                singleLine = false,
                minLines = 5,
                modifier = Modifier.fillMaxWidth(),
            )
            PillButton(text = UiTexts.PASTE, onClick = { controller.onPasteClicked() }, primary = false, modifier = Modifier.fillMaxWidth())
            PillButton(
                text = if (state.pairingBusy) UiTexts.PAIRING_IN_PROGRESS else UiTexts.START_PAIRING,
                onClick = { controller.submitFromScreen() },
                enabled = p.inviteText.trim().isNotEmpty() && !state.pairingBusy && !p.scanning,
                modifier = Modifier.fillMaxWidth(),
            )
            HintText(UiTexts.PASTE_HINT, UiColors.TEXT_SECONDARY, 12)

            HorizontalDivider(color = UiColors.BORDER)
            Text(text = UiTexts.CODE_SECTION, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT)
            HintText(UiTexts.CODE_SECTION_DESC, UiColors.TEXT_SECONDARY, 12)
            val codeEnabled = controller.pairingCodeInputEnabled(p.inviteText, System.currentTimeMillis()) && !state.pairingBusy
            AppTextField(
                value = codeField,
                onValueChange = { newValue ->
                    val edit = PairingScanLogic.applyPairCodeFieldEdit(newValue.text, newValue.selection.end)
                    lastLocalDigits = edit.digits
                    codeField = TextFieldValue(edit.formatted, selection = TextRange(edit.cursor))
                    controller.onCodeChange(edit.digits)
                },
                placeholder = UiTexts.CODE_PLACEHOLDER,
                enabled = codeEnabled,
                modifier = Modifier.fillMaxWidth(),
            )
            if (p.codePreview.isNotEmpty()) {
                Text(text = p.codePreview, fontSize = 13.sp, color = Color(0xFF111827))
            }
            if (!codeEnabled && !state.pairingBusy) {
                HintText(UiTexts.CODE_REQUIRES_INVITE, UiColors.WARN, 12)
            }

            HorizontalDivider(color = UiColors.BORDER)
            Text(text = UiTexts.USAGE_TITLE, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT)
            HintText(UiTexts.USAGE_BODY, UiColors.TEXT_SECONDARY, 12)
            PillButton(text = UiTexts.CLEAR_PAIR_CLIPBOARD, onClick = { controller.clearPairingClipboard() }, primary = false, modifier = Modifier.fillMaxWidth())

            // ---- 配对状态区 ----
            when (p.state) {
                "starting", "waiting_host" -> Column(
                    modifier = Modifier.fillMaxWidth().background(UiColors.CARD, RoundedCornerShape(12.dp)).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp), horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(text = UiTexts.WAITING_HOST, fontSize = 14.sp, color = UiColors.PRIMARY)
                    if (p.deadlineMs > 0L) {
                        Text(text = PairingLogic.pairCountdownText(p.remainingSec), fontSize = 13.sp, color = UiColors.WARN)
                    }
                    HintText(UiTexts.WAITING_HOST_HINT, UiColors.TEXT_SECONDARY, 12)
                    PillButton(text = UiTexts.PAIR_CANCEL, onClick = { controller.cancelPairing() }, primary = false)
                }
                "sas" -> Column(
                    modifier = Modifier.fillMaxWidth().background(UiColors.CARD, RoundedCornerShape(12.dp)).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp), horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(text = UiTexts.SAS_TITLE, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT)
                    if (p.localConfirmRequired) {
                        HintText(UiTexts.LOCAL_CONFIRM_HINT, UiColors.WARN, 12)
                    }
                    Text(text = p.sas, fontSize = 34.sp, fontWeight = FontWeight.Bold, color = Color(0xFF111827), letterSpacing = 6.sp)
                    HintText(UiTexts.SAS_FP_PREFIX + p.hostFp, UiColors.TEXT_SECONDARY, 12)
                    Text(text = PairingLogic.pairCountdownText(p.remainingSec), fontSize = 13.sp, color = UiColors.WARN)
                    Text(text = UiTexts.SAS_MISMATCH_HINT, fontSize = 12.sp, color = UiColors.WARN, textAlign = TextAlign.Center)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        PillButton(text = UiTexts.SAS_CANCEL, onClick = { controller.cancelPairing() }, primary = false)
                        PillButton(text = UiTexts.SAS_CONFIRM, onClick = { controller.confirmSas() })
                    }
                }
                "confirming" -> Text(text = UiTexts.CONFIRMING, fontSize = 14.sp, color = UiColors.PRIMARY)
                "done" -> Column(
                    modifier = Modifier.fillMaxWidth().background(UiColors.CARD, RoundedCornerShape(12.dp)).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(text = UiTexts.PAIRED_TITLE, fontSize = 16.sp, fontWeight = FontWeight.Medium, color = UiColors.SUCCESS)
                    HintText(UiTexts.PAIRED_RECORD_SAVED, UiColors.TEXT_SECONDARY, 12)
                    HintText(UiTexts.PAIRED_CLIPBOARD_HINT, UiColors.TEXT_SECONDARY, 12)
                    PillButton(text = UiTexts.ENTER_SESSION_LIST, onClick = onBack, modifier = Modifier.fillMaxWidth())
                }
                "failed" -> Column(
                    modifier = Modifier.fillMaxWidth().background(UiColors.CARD, RoundedCornerShape(12.dp)).padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(text = p.error.ifEmpty { PairingLogic.pairFailureDisplay("") }, fontSize = 14.sp, color = UiColors.DANGER)
                    HintText(UiTexts.RETRY_PAIRING_HINT, UiColors.TEXT_SECONDARY, 12)
                    PillButton(text = UiTexts.RETRY, onClick = { controller.retryPairing() }, modifier = Modifier.fillMaxWidth())
                }
                else -> {}
            }
            if (paired && p.state != "done") {
                PillButton(text = UiTexts.ENTER_SESSION_LIST, onClick = onBack, primary = false, modifier = Modifier.fillMaxWidth())
            }
        }
    }
}
