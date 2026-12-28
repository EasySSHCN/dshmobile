package com.dshmobile.app.ui

import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.dshmobile.app.dshplug.StatusOutcome
import com.dshmobile.app.dshplug.SubmitOutcome
import com.dshmobile.app.image.ImageCompressor
import com.dshmobile.app.model.FeedbackLogic
import com.dshmobile.app.model.FeedbackRecord
import com.dshmobile.app.model.ImageDraftLogic
import com.dshmobile.app.model.OutgoingImage
import com.dshmobile.app.model.PickedImage
import com.dshmobile.app.model.UiTexts
import com.dshmobile.app.state.AppViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 用户反馈页（DSHPlug 对接接口规范 2026-12-23 §3）：
 *  - 表单：类型 bug/feature/other、正文 5–2000 字、联系方式可选 ≤120 字符；
 *  - 图片：系统 Photo Picker（无需存储权限），最多 3 张；ImageCompressor 重编码 JPEG（≤4MiB、去 EXIF/GPS）；
 *  - 提交：附件逐张上传（原始二进制 + X-Client-Id）→ 提交反馈 → 本地安全保存 id+ticket；
 *  - 「我的反馈」：本地记录列表 + 状态查询（GET status?id&ticket）+ replied 时展示回复正文；
 *  - 失败保留表单内容、提示可重试；ticket 不显示完整值、不写日志。
 */
@Composable
fun FeedbackScreen(vm: AppViewModel, onBack: () -> Unit) {
    val context = LocalContext.current
    var type by remember { mutableStateOf("bug") }
    var content by remember { mutableStateOf("") }
    var contact by remember { mutableStateOf("") }
    var images by remember { mutableStateOf(listOf<PickedImage>()) }
    var submitting by remember { mutableStateOf(false) }
    var formNotice by remember { mutableStateOf("") }
    var formNoticeIsError by remember { mutableStateOf(false) }
    var records by remember { mutableStateOf(listOf<FeedbackRecord>()) }
    var listError by remember { mutableStateOf("") }
    var listNotice by remember { mutableStateOf("") }
    var queryingId by remember { mutableStateOf("") }
    var pendingDelete by remember { mutableStateOf<FeedbackRecord?>(null) }

    fun reloadList() {
        vm.launch {
            try {
                records = vm.feedback.records()
                listError = ""
            } catch (_: Exception) {
                listError = UiTexts.FEEDBACK_LOAD_FAILED
            }
        }
    }

    LaunchedEffect(Unit) { reloadList() }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(3)) { uris ->
        if (uris.isNotEmpty()) {
            vm.launch {
                val picked = withContext(Dispatchers.IO) {
                    uris.mapNotNull { uri -> runCatching { ImageCompressor.compress(context, uri) }.getOrNull() }
                }
                images = (images + picked).take(3)
                if (picked.size < uris.size) {
                    formNotice = UiTexts.FEEDBACK_IMAGE_READ_FAILED
                    formNoticeIsError = true
                }
            }
        }
    }

    fun submit() {
        if (submitting) return
        val snapshot = images
        submitting = true
        formNotice = ""
        vm.launch {
            val outcome = try {
                // base64 解码可能涉及数 MB 数据，放 IO 线程；提交逻辑自身也会切 IO。
                val outgoing = withContext(Dispatchers.IO) {
                    snapshot.map { OutgoingImage(it.mediaType, Base64.decode(it.base64, Base64.DEFAULT)) }
                }
                vm.feedback.submit(type, content, contact, outgoing)
            } catch (_: Exception) {
                SubmitOutcome.Failed(UiTexts.FEEDBACK_SUBMIT_FAILED, true)
            }
            submitting = false
            when (outcome) {
                is SubmitOutcome.Submitted -> {
                    content = ""
                    contact = ""
                    images = emptyList()
                    formNotice = UiTexts.FEEDBACK_SUBMIT_OK
                    formNoticeIsError = false
                    try {
                        records = vm.feedback.records()
                        listError = ""
                    } catch (_: Exception) {
                        listError = UiTexts.FEEDBACK_LOAD_FAILED
                    }
                }
                is SubmitOutcome.SubmittedTicketNotSaved -> {
                    content = ""
                    contact = ""
                    images = emptyList()
                    formNotice = UiTexts.FEEDBACK_SUBMIT_TICKET_UNSAVED
                    formNoticeIsError = true
                }
                is SubmitOutcome.Invalid -> {
                    formNotice = outcome.message
                    formNoticeIsError = true
                }
                is SubmitOutcome.Failed -> {
                    // 失败保留表单内容，用户可直接重试；不做自动重试。
                    formNotice = outcome.message
                    formNoticeIsError = true
                }
            }
        }
    }

    fun deleteLocal(id: String) {
        listNotice = ""
        vm.launch {
            try {
                vm.feedback.delete(id)
                records = vm.feedback.records()
                listError = ""
                listNotice = UiTexts.FEEDBACK_DELETED
            } catch (_: Exception) {
                listNotice = UiTexts.FEEDBACK_DELETE_FAILED
            }
        }
    }

    fun query(id: String) {
        if (queryingId.isNotEmpty()) return
        queryingId = id
        listNotice = ""
        vm.launch {
            val outcome = try {
                vm.feedback.refreshStatus(id)
            } catch (_: Exception) {
                StatusOutcome.Failed(UiTexts.FEEDBACK_SUBMIT_FAILED, true)
            }
            queryingId = ""
            when (outcome) {
                is StatusOutcome.Updated -> {
                    try {
                        records = vm.feedback.records()
                        listError = ""
                    } catch (_: Exception) {
                        listError = UiTexts.FEEDBACK_LOAD_FAILED
                    }
                }
                is StatusOutcome.Invalid -> listNotice = outcome.message
                is StatusOutcome.Failed -> listNotice = outcome.message
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            PillButton(text = UiTexts.BACK, onClick = onBack, primary = false)
            PageTitle(UiTexts.FEEDBACK_TITLE)
        }
        Column(
            modifier = Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (formNotice.isNotEmpty()) StatusBanner(formNotice, if (formNoticeIsError) "error" else "success")

            SectionCard {
                SectionTitle(UiTexts.FEEDBACK_TYPE_LABEL)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SelectedPill(UiTexts.FEEDBACK_TYPE_BUG, type == "bug", { type = "bug" })
                    SelectedPill(UiTexts.FEEDBACK_TYPE_FEATURE, type == "feature", { type = "feature" })
                    SelectedPill(UiTexts.FEEDBACK_TYPE_OTHER, type == "other", { type = "other" })
                }
                AppTextField(
                    value = content,
                    onValueChange = { if (it.length <= FeedbackLogic.CONTENT_MAX + 200) content = it },
                    placeholder = UiTexts.FEEDBACK_CONTENT_PLACEHOLDER,
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = false,
                    minLines = 5,
                    enabled = !submitting,
                )
                HintText(
                    UiTexts.FEEDBACK_CONTENT_COUNT_PREFIX + content.trim().length + UiTexts.FEEDBACK_CONTENT_COUNT_SUFFIX,
                    UiColors.TEXT_TERTIARY, 11,
                )
                AppTextField(
                    value = contact,
                    onValueChange = { contact = it.take(FeedbackLogic.CONTACT_MAX + 20) },
                    placeholder = UiTexts.FEEDBACK_CONTACT_PLACEHOLDER,
                    modifier = Modifier.fillMaxWidth(),
                    enabled = !submitting,
                )
            }

            SectionCard {
                SectionTitle(UiTexts.FEEDBACK_IMAGES_LABEL)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PillButton(
                        text = UiTexts.FEEDBACK_ADD_IMAGES,
                        primary = false,
                        enabled = images.size < FeedbackLogic.MAX_ATTACHMENTS && !submitting,
                        onClick = {
                            picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                        },
                    )
                    PillButton(
                        text = UiTexts.FEEDBACK_CLEAR_IMAGES,
                        primary = false,
                        enabled = images.isNotEmpty() && !submitting,
                        onClick = { images = emptyList() },
                    )
                }
                HintText(
                    UiTexts.FEEDBACK_IMAGES_COUNT_PREFIX + images.size + UiTexts.FEEDBACK_IMAGES_COUNT_SUFFIX,
                    UiColors.TEXT_SECONDARY, 12,
                )
                images.forEachIndexed { index, img ->
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        HintText(
                            UiTexts.FEEDBACK_IMAGE_ITEM_PREFIX + (index + 1) + " · " + img.width + "×" + img.height + " · " +
                                ImageDraftLogic.formatByteSize(img.byteLength.toLong()),
                            UiColors.TEXT_SECONDARY, 12, Modifier.weight(1f),
                        )
                        PillButton(
                            text = UiTexts.FEEDBACK_IMAGE_REMOVE,
                            primary = false,
                            enabled = !submitting,
                            onClick = { images = images.filterIndexed { i, _ -> i != index } },
                        )
                    }
                }
                PillButton(
                    text = if (submitting) UiTexts.FEEDBACK_SUBMITTING else UiTexts.FEEDBACK_SUBMIT,
                    enabled = !submitting,
                    onClick = { submit() },
                )
                HintText(UiTexts.FEEDBACK_PRIVACY_NOTE, UiColors.TEXT_TERTIARY, 11)
            }

            SectionCard {
                SectionTitle(UiTexts.FEEDBACK_MY_LIST)
                if (listNotice.isNotEmpty()) HintText(listNotice, UiColors.WARN, 12)
                if (listError.isNotEmpty()) HintText(listError, UiColors.WARN, 12)
                if (records.isEmpty()) {
                    HintText(UiTexts.FEEDBACK_EMPTY, UiColors.TEXT_TERTIARY, 12)
                } else {
                    records.forEach { record ->
                        FeedbackRecordRow(
                            record = record,
                            querying = queryingId == record.id,
                            onQuery = { query(record.id) },
                            onDelete = { pendingDelete = record },
                        )
                    }
                }
            }
        }
    }

    pendingDelete?.let { rec ->
        ConfirmDialog(
            title = UiTexts.FEEDBACK_DELETE_TITLE,
            message = UiTexts.FEEDBACK_DELETE_MESSAGE,
            confirmText = UiTexts.FEEDBACK_DELETE_CONFIRM,
            onConfirm = {
                pendingDelete = null
                deleteLocal(rec.id)
            },
            onDismiss = { pendingDelete = null },
        )
    }
}

@Composable
private fun FeedbackRecordRow(record: FeedbackRecord, querying: Boolean, onQuery: () -> Unit, onDelete: () -> Unit) {
    val time = remember(record.createdAt) {
        try {
            SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()).format(Date(record.createdAt))
        } catch (_: Exception) {
            ""
        }
    }
    val typeLabel = when (FeedbackLogic.normalizeType(record.type)) {
        "bug" -> UiTexts.FEEDBACK_TYPE_BUG
        "feature" -> UiTexts.FEEDBACK_TYPE_FEATURE
        else -> UiTexts.FEEDBACK_TYPE_OTHER
    }
    Column(modifier = Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(text = UiTexts.FEEDBACK_ID_PREFIX + record.id, fontSize = 13.sp, color = UiColors.TEXT)
        HintText(time + " · " + typeLabel + " · " + FeedbackLogic.statusLabel(record.status), UiColors.TEXT_SECONDARY, 12)
        if (record.content.isNotEmpty()) {
            HintText(
                record.content.take(120) + if (record.content.length > 120) "…" else "",
                UiColors.TEXT_TERTIARY, 12,
            )
        }
        val reply = record.reply
        if (!reply.isNullOrBlank()) {
            HintText(UiTexts.FEEDBACK_REPLY_PREFIX + reply, UiColors.TEXT, 12)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            PillButton(
                text = if (querying) UiTexts.FEEDBACK_STATUS_QUERYING else UiTexts.FEEDBACK_STATUS_QUERY,
                primary = false,
                enabled = !querying,
                onClick = onQuery,
            )
            PillButton(
                text = UiTexts.FEEDBACK_DELETE_LOCAL,
                primary = false,
                danger = true,
                modifier = Modifier.testTag("feedbackDelete_${record.id}")
                    .semantics { contentDescription = UiTexts.FEEDBACK_DELETE_LOCAL },
                onClick = onDelete,
            )
        }
    }
}
