package com.dshmobile.app.dshplug

import com.dshmobile.app.model.FeedbackDeviceInfo
import com.dshmobile.app.model.FeedbackLogic
import com.dshmobile.app.model.FeedbackRecord
import com.dshmobile.app.model.OutgoingImage
import com.dshmobile.app.model.StatsLogic
import com.dshmobile.core.json.MiniJson
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

sealed class SubmitOutcome {
    data class Submitted(val record: FeedbackRecord) : SubmitOutcome()
    /** 服务端已收（拿到 id+ticket），但本机安全存储写入失败（回执无法持久化）。 */
    data class SubmittedTicketNotSaved(val record: FeedbackRecord) : SubmitOutcome()
    data class Invalid(val message: String) : SubmitOutcome()
    data class Failed(val message: String, val retryable: Boolean) : SubmitOutcome()
}

sealed class StatusOutcome {
    data class Updated(val record: FeedbackRecord) : StatusOutcome()
    data class Invalid(val message: String) : StatusOutcome()
    data class Failed(val message: String, val retryable: Boolean) : StatusOutcome()
}

/**
 * 用户反馈仓库（纯逻辑 + 注入网络/存储；JVM 单测用 mock 形状对齐规范）：
 *  - 提交流程：校验 → 逐张 POST /api/v1/feedback/attachments（原始二进制 ≤5MB + X-Client-Id）→
 *    POST /api/v1/feedback（content + ≤3 附件）→ 本地安全保存 id+ticket；
 *  - 状态查询：GET /api/v1/feedback/status?id&ticket → 更新本地记录的 status/reply/repliedAt/updatedAt；
 *  - 失败不丢表单（由 UI 保留输入）；ticket 不写日志、不展示完整值。
 */
class FeedbackRepository(
    private val api: DshPlugApi,
    private val tickets: FeedbackTicketStore,
    private val anonId: suspend () -> String,
    private val apiBaseUrl: suspend () -> String,
    private val device: () -> FeedbackDeviceInfo,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    suspend fun records(): List<FeedbackRecord> = tickets.loadAll().sortedByDescending { it.createdAt }

    /**
     * 删除本机反馈回执（仅本地：从加密回执存储移除，不影响已提交到服务端的反馈）。
     * 当前 DSHPlug 接口无服务端删除 API，本方法不发起任何网络请求。
     */
    suspend fun delete(id: String): Boolean = tickets.delete(id)

    suspend fun submit(
        type: String,
        content: String,
        contact: String,
        images: List<OutgoingImage>,
    ): SubmitOutcome {
        FeedbackLogic.validateContent(content)?.let { return SubmitOutcome.Invalid(it) }
        FeedbackLogic.validateContact(contact)?.let { return SubmitOutcome.Invalid(it) }
        if (images.size > FeedbackLogic.MAX_ATTACHMENTS) return SubmitOutcome.Invalid("最多上传 3 张图片")
        images.forEachIndexed { i, img ->
            FeedbackLogic.validateAttachment(img.mime, img.bytes)?.let { return SubmitOutcome.Invalid("图片 ${i + 1}：$it") }
        }
        val base = StatsLogic.effectiveApiBase(apiBaseUrl())
        val clientId = anonId()
        if (!StatsLogic.isValidAnonId(clientId)) return SubmitOutcome.Invalid("匿名标识不可用，请稍后重试")

        val attachmentIds = ArrayList<String>(images.size)
        images.forEachIndexed { i, img ->
            when (val r = api.uploadAttachment(base, clientId, img.mime.trim().lowercase(), img.bytes)) {
                is ApiOutcome.Ok -> {
                    if (!FeedbackLogic.isValidAttachmentId(r.value.id)) return SubmitOutcome.Failed("图片 ${i + 1} 上传返回异常，请稍后重试", true)
                    attachmentIds.add(r.value.id)
                }
                is ApiOutcome.Error -> return SubmitOutcome.Failed("图片 ${i + 1} 上传失败：" + ApiErrors.userMessage(r), r.retryable)
            }
        }

        val dev = device()
        val payload = FeedbackLogic.buildFeedbackPayload(
            type = type,
            content = content,
            contact = contact,
            appVersion = dev.appVersion,
            os = dev.os,
            lang = dev.lang,
            anonId = clientId,
            attachmentIds = attachmentIds,
        ) ?: return SubmitOutcome.Invalid("提交内容不符合要求，请检查后重试")

        val created = when (val r = api.submitFeedback(base, MiniJson.stringify(payload))) {
            is ApiOutcome.Ok -> r.value
            is ApiOutcome.Error -> return SubmitOutcome.Failed(ApiErrors.userMessage(r), r.retryable)
        }
        if (!FeedbackLogic.isValidFeedbackId(created.id) || !FeedbackLogic.isValidTicket(created.ticket)) {
            return SubmitOutcome.Failed("服务器返回异常，请稍后重试", true)
        }
        val record = FeedbackRecord(
            id = created.id,
            ticket = created.ticket,
            type = FeedbackLogic.normalizeType(type),
            content = content.trim(),
            contact = contact.trim(),
            createdAt = now(),
            status = "new",
        )
        return try {
            tickets.add(record)
            SubmitOutcome.Submitted(record)
        } catch (_: Exception) {
            SubmitOutcome.SubmittedTicketNotSaved(record)
        }
    }

    /** 查询单条反馈状态并更新本地记录（record 含 ticket；无记录则 Invalid）。 */
    suspend fun refreshStatus(id: String): StatusOutcome {
        val rec = try {
            tickets.find(id)
        } catch (_: Exception) {
            return StatusOutcome.Invalid("本地反馈记录不可用，无法查询状态")
        } ?: return StatusOutcome.Invalid("未找到该反馈回执")
        val base = StatsLogic.effectiveApiBase(apiBaseUrl())
        val info = when (val r = api.queryFeedbackStatus(base, rec.id, rec.ticket)) {
            is ApiOutcome.Ok -> r.value
            is ApiOutcome.Error -> return StatusOutcome.Failed(ApiErrors.userMessage(r), r.retryable)
        }
        val updated = rec.copy(
            status = FeedbackLogic.normalizeStatus(info.status),
            reply = info.reply,
            repliedAt = info.repliedAt,
            updatedAt = info.updatedAt,
        )
        return try {
            tickets.update(updated)
            StatusOutcome.Updated(updated)
        } catch (_: Exception) {
            StatusOutcome.Invalid("本地反馈记录保存失败")
        }
    }
}
