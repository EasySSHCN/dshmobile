package com.dshmobile.app.ui

import android.app.Activity
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import com.dshmobile.app.model.PrivacyConsentLogic
import com.dshmobile.app.state.AppViewModel

/**
 * 0.4.0 首启隐私政策弹窗（LEAD 裁定②）：摘要 + 隐私政策全文链接（可点击）+
 * 「同意并继续」/「不同意退出」。同意后写入标记不再弹；不同意直接退出应用。
 * zh-CN 文案（Android 现状仅 zh-Hans 冻结文案表，见 UiTexts 口径）。
 */
private const val PRIVACY_TITLE = "隐私政策"
private const val PRIVACY_BODY =
    "欢迎使用 DSH手控。使用前请阅读并同意《隐私政策》：\n\n" +
        "· 配对与会话数据经端到端加密传输，本机不存储会话正文以外的敏感信息；\n" +
        "· 统计与反馈功能默认关闭，仅在您显式开启后匿名上报；\n" +
        "· 隐私政策全文（含数据收集范围与您的权利）见下方链接。"
private const val PRIVACY_LINK_TEXT = "《隐私政策》全文（dshplug.cn/privacy.html）"
private const val PRIVACY_AGREE = "同意并继续"
private const val PRIVACY_DECLINE = "不同意退出"

@Composable
fun PrivacyConsentDialog(vm: AppViewModel) {
    val uriHandler = LocalUriHandler.current
    val context = LocalContext.current
    AlertDialog(
        onDismissRequest = { /* 首启门：不允许点外部关闭（不弹后续会视为未同意） */ },
        title = { Text(text = PRIVACY_TITLE, fontSize = 17.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT) },
        text = {
            Column(modifier = Modifier.fillMaxWidth()) {
                Text(text = PRIVACY_BODY, fontSize = 14.sp, color = UiColors.TEXT_SECONDARY)
                TextButton(onClick = { uriHandler.openUri(PrivacyConsentLogic.PRIVACY_POLICY_URL) }) {
                    Text(text = PRIVACY_LINK_TEXT, fontSize = 13.sp, color = UiColors.PRIMARY)
                }
            }
        },
        confirmButton = {
            PillButton(
                text = PRIVACY_AGREE,
                onClick = { vm.controller.setPrivacyPolicyAccepted(true) },
                primary = true,
            )
        },
        dismissButton = {
            PillButton(
                text = PRIVACY_DECLINE,
                onClick = { (context as? Activity)?.finishAffinity() },
                primary = false,
            )
        },
        containerColor = UiColors.CARD,
    )
}
