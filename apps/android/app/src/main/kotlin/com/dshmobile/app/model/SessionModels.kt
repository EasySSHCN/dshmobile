package com.dshmobile.app.model

import com.dshmobile.core.ProtocolException
import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString

/**
 * M2 会话/消息数据模型与网关结果解析（对齐 Harmony model/Session.ets、Message.ets、Protocol.ets 校验口径）。
 * 仅构造内存视图；不落盘正文/图片/音频。
 */

data class SessionView(
    val sessionId: String,
    val title: String,
    val updatedAt: Long,
    val running: Boolean,
    val agentAvailable: Boolean,
    val archived: Boolean,
    val workspaceId: String? = null,
    val workspaceTitle: String? = null,
    val workspacePath: String? = null,
    /**
     * 0.4.4：列表行最新消息时间（session.list lastMessageAt opt-in 下发；
     * null = 旧网关降级/空白会话/扫描未命中 → 显示回退 updatedAt）。
     */
    val lastMessageAt: Long? = null,
)

object MessageState {
    const val DRAFT = "draft"
    const val SENDING = "sending"
    const val SUBMITTED = "submitted"
    const val PROCESSING = "processing"
    const val REPLIED = "replied"
    const val INPUT_REQUIRED = "input_required"
    const val TIMEOUT = "timeout"
    const val FAILED = "failed"
    const val CANCELLED = "cancelled"
}

data class ChatImageRef(
    val attachmentRef: String,
    val mediaType: String,
    val width: Int? = null,
    val height: Int? = null,
    val size: Int? = null,
    /** 仅内存：已拉取/待发送图片 base64（不持久化）。 */
    val data: String? = null,
)

data class ChatMessage(
    val localId: String,
    val seq: Long,
    val role: String,
    val text: String,
    val time: Long,
    val state: String,
    val requestId: String,
    /**
     * 0.4.4 消息来源标记：'phone'|'pc'（仅 user 投影项；session.history 请求带
     * includeSource 时由网关下发）。缺失 = 旧网关降级/合成注入/系统消息 → UI 无来源图标（静默降级）。
     */
    val source: String? = null,
    val truncated: Boolean,
    val interrupted: Boolean,
    val attachmentCount: Int,
    val images: List<ChatImageRef>,
    val optimistic: Boolean,
)

sealed class ProjectedItem {
    data class Message(val message: ChatMessage) : ProjectedItem()
    data class TurnEnd(val seq: Long, val turn: Long, val reason: String) : ProjectedItem()
}

data class SessionListResult(
    val items: List<SessionView>,
    val nextCursor: String?,
    val archiveSupported: Boolean?,
    /** 仅哨兵 query 的新网关结果携带；旧网关/普通 query 缺省为 null。 */
    val pinSupported: Boolean? = null,
)
data class SessionArchiveResult(val sessionId: String, val archived: Boolean)
data class SessionPinResult(val pinnedSessionIds: List<String>)
data class SessionCreateResult(val sessionId: String, val agentPreset: String?)
data class SessionHistoryResult(val items: List<ProjectedItem>, val hasMore: Boolean, val nextCursor: Long?)
data class SessionPromptResult(val accepted: Boolean, val requestId: String, val sessionId: String)
data class SessionAwaitResult(val status: String, val state: String, val items: List<ProjectedItem>, val truncated: Boolean)
data class VoiceTranscribeResult(val text: String, val language: String?)
data class AttachmentGetResult(val attachmentRef: String, val mediaType: String, val data: String, val size: Long)
data class SessionImageEntry(
    val seq: Long,
    val attachmentRef: String,
    val mediaType: String,
    val width: Int? = null,
    val height: Int? = null,
    val size: Int? = null,
)
data class SessionImagesResult(val images: List<SessionImageEntry>)

/** 网关结果解析（字段形状对齐 Harmony Protocol.ets validate*；不合形状 → ProtocolException("schema_invalid")）。 */
object GatewayResults {
    private fun bad(path: String): Nothing = throw ProtocolException("schema_invalid", path)
    private fun JsonObject.str(key: String, path: String, required: Boolean = true): String? {
        val v = this[key]
        if (v == null) return if (required) bad(path) else null
        return (v as? JsonString)?.value ?: bad(path)
    }
    private fun JsonObject.lng(key: String, path: String, required: Boolean = true): Long? {
        val v = this[key]
        if (v == null) return if (required) bad(path) else null
        val d = (v as? JsonNumber)?.raw?.toDoubleOrNull() ?: bad(path)
        if (!d.isFinite() || d != Math.floor(d)) bad(path)
        return d.toLong()
    }
    private fun JsonObject.bool(key: String, path: String, required: Boolean = true): Boolean? {
        val v = this[key]
        if (v == null) return if (required) bad(path) else null
        return (v as? JsonBoolean)?.value ?: bad(path)
    }
    private fun JsonObject.obj(key: String, path: String): JsonObject = (this[key] as? JsonObject) ?: bad(path)
    private fun JsonObject.arr(key: String, path: String): JsonArray = (this[key] as? JsonArray) ?: bad(path)

    private fun parseSummary(o: JsonObject): SessionView {
        val sid = o.str("sessionId", "session.sessionId")!!
        if (sid.isEmpty()) bad("session.sessionId")
        val rawTitle = o.str("title", "session.title", required = false)
        val title = if (!rawTitle.isNullOrEmpty()) rawTitle else if (sid.length > 8) sid.substring(0, 8) else sid
        return SessionView(
            sessionId = sid,
            title = title,
            updatedAt = o.lng("updatedAt", "session.updatedAt")!!,
            running = o.bool("running", "session.running")!!,
            agentAvailable = o.bool("agentAvailable", "session.agentAvailable")!!,
            archived = o.bool("archived", "session.archived", required = false) ?: false,
            workspaceId = o.str("workspaceId", "session.workspaceId", required = false),
            workspaceTitle = o.str("workspaceTitle", "session.workspaceTitle", required = false),
            workspacePath = o.str("workspacePath", "session.workspacePath", required = false),
            // 0.4.4：可选行字段（请求带 lastMessageAt 且有消息才下发）。
            lastMessageAt = o.lng("lastMessageAt", "session.lastMessageAt", required = false),
        )
    }

    private fun parseImage(o: JsonObject): ChatImageRef {
        val ref = o.str("attachmentRef", "item.image.attachmentRef")!!
        val mediaType = o.str("mediaType", "item.image.mediaType")!!
        return ChatImageRef(
            attachmentRef = ref,
            mediaType = mediaType,
            width = o.lng("width", "item.image.width", required = false)?.toInt(),
            height = o.lng("height", "item.image.height", required = false)?.toInt(),
            size = o.lng("size", "item.image.size", required = false)?.toInt(),
        )
    }

    private fun parseProjectedMessage(o: JsonObject, seq: Long): ChatMessage {
        val role = o.str("role", "item.role")!!
        if (role != "user" && role != "assistant") bad("item.role")
        val time = o.lng("time", "item.time")!!
        // 0.4.4 fail-closed：source 仅允许出现在 role=user 项（assistant 带即拒）；枚举 phone|pc；
        // 不带参请求网关绝不下发本键（响应形状逐字节不变）；turn_end 项携带即拒（见 parseProjectedItem）。
        val rawSource = o.str("source", "item.source", required = false)
        if (rawSource != null) {
            if (role != "user") bad("item.source")
            if (rawSource != "phone" && rawSource != "pc") bad("item.source")
        }
        var images: List<ChatImageRef> = emptyList()
        if (o.has("images")) {
            if (role != "assistant") bad("item.images")
            val arr = o.arr("images", "item.images")
            images = arr.items.map { parseImage(it as? JsonObject ?: bad("item.images")) }
        }
        return ChatMessage(
            localId = "m_${seq}_$time",
            seq = seq,
            role = role,
            text = o.str("text", "item.text")!!,
            time = time,
            state = if (role == "assistant") MessageState.REPLIED else MessageState.SUBMITTED,
            requestId = o.str("requestId", "item.requestId", required = false) ?: "",
            source = rawSource,
            truncated = o.bool("truncated", "item.truncated", required = false) ?: false,
            interrupted = o.bool("interrupted", "item.interrupted", required = false) ?: false,
            attachmentCount = o.lng("attachments", "item.attachments", required = false)?.toInt() ?: 0,
            images = images,
            optimistic = false,
        )
    }

    fun parseProjectedItem(value: Any?): ProjectedItem {
        val o = value as? JsonObject ?: bad("item")
        val type = o.str("type", "item.type")!!
        val seq = o.lng("seq", "item.seq")!!
        if (type == "message") return ProjectedItem.Message(parseProjectedMessage(o, seq))
        if (type == "turn_end") {
            if (o.has("source")) bad("item.source")
            val turn = o.lng("turn", "item.turn")!!
            val reason = o.str("reason", "item.reason")!!
            return ProjectedItem.TurnEnd(seq, turn, reason)
        }
        bad("item.type")
    }

    private fun parseItems(arr: JsonArray): List<ProjectedItem> = arr.items.map { parseProjectedItem(it) }

    fun parseSessionList(result: JsonObject): SessionListResult {
        val arr = result.arr("items", "result.items")
        val items = arr.items.map { parseSummary(it as? JsonObject ?: bad("result.items")) }
        val nextRaw = result["nextCursor"]
        var next: String? = null
        if (nextRaw != null && nextRaw !is com.dshmobile.core.json.JsonNull) {
            next = (nextRaw as? JsonString)?.value ?: bad("result.nextCursor")
            if (next.isEmpty()) bad("result.nextCursor")
        }
        return SessionListResult(
            items, next,
            result.bool("archiveSupported", "result.archiveSupported", required = false),
            result.bool("pinSupported", "result.pinSupported", required = false),
        )
    }

    fun parseArchive(result: JsonObject): SessionArchiveResult =
        SessionArchiveResult(result.str("sessionId", "result.sessionId")!!, result.bool("archived", "result.archived")!!)

    /**
     * session.pin / session.unpin / session.pinSet 严格解析：顶层仅 pinnedSessionIds；
     * 数组 ≤1000、每项合法 sessionId、唯一（重复即 schema_invalid）、保持 Host 顺序。
     */
    fun parseSessionPin(result: JsonObject): SessionPinResult {
        if (result.keys != setOf("pinnedSessionIds")) bad("result")
        val arr = result.arr("pinnedSessionIds", "result.pinnedSessionIds")
        if (arr.items.size > PinSyncLogic.MAX_HOST_PINS) bad("result.pinnedSessionIds")
        val out = ArrayList<String>(arr.items.size)
        val seen = HashSet<String>()
        for (raw in arr.items) {
            val id = (raw as? JsonString)?.value ?: bad("result.pinnedSessionIds")
            if (!PinSyncLogic.isValidSessionId(id)) bad("result.pinnedSessionIds")
            if (!seen.add(id)) bad("result.pinnedSessionIds")
            out.add(id)
        }
        return SessionPinResult(out)
    }

    fun parseCreate(result: JsonObject): SessionCreateResult =
        SessionCreateResult(result.str("sessionId", "result.sessionId")!!, result.str("agentPreset", "result.agentPreset", required = false))

    fun parseHistory(result: JsonObject): SessionHistoryResult {
        val items = parseItems(result.arr("items", "result.items"))
        val hasMore = result.bool("hasMore", "result.hasMore")!!
        var next: Long? = null
        val raw = result["nextCursor"]
        if (raw != null && raw !is com.dshmobile.core.json.JsonNull) {
            next = (raw as? JsonNumber)?.raw?.toLongOrNull() ?: bad("result.nextCursor")
        }
        return SessionHistoryResult(items, hasMore, next)
    }

    fun parsePrompt(result: JsonObject): SessionPromptResult {
        val accepted = result.bool("accepted", "result.accepted")!!
        if (!accepted) bad("result.accepted")
        return SessionPromptResult(true, result.str("requestId", "result.requestId")!!, result.str("sessionId", "result.sessionId")!!)
    }

    fun parseAwait(result: JsonObject): SessionAwaitResult {
        val status = result.str("status", "result.status")!!
        if (status != "idle" && status != "processing" && status != "input-required" && status != "timeout") bad("result.status")
        result.str("state", "result.state")!!
        val items = parseItems(result.arr("items", "result.items"))
        val truncated = result.bool("truncated", "result.truncated", required = false) ?: false
        return SessionAwaitResult(status, result.str("state", "result.state")!!, items, truncated)
    }

    fun parseTranscribe(result: JsonObject): VoiceTranscribeResult =
        VoiceTranscribeResult(result.str("text", "result.text")!!, result.str("language", "result.language", required = false))

    fun parseAttachment(result: JsonObject): AttachmentGetResult {
        val data = result.str("data", "result.data")!!
        val size = result.lng("size", "result.size")!!
        return AttachmentGetResult(result.str("attachmentRef", "result.attachmentRef")!!, result.str("mediaType", "result.mediaType")!!, data, size)
    }

    private const val MAX_SESSION_IMAGES = 256
    private const val MAX_IMAGE_DIMENSION = 100_000L
    private const val MAX_IMAGE_BYTES = 4L * 1024 * 1024
    private val SAFE_REF = Regex("^[A-Za-z0-9_.:-]{1,512}$")
    private val IMAGE_MEDIA_TYPES = setOf("image/png", "image/jpeg", "image/webp", "image/gif")
    private val SESSION_IMAGE_KEYS = setOf("seq", "attachmentRef", "mediaType", "width", "height", "size")

    /** session.attachments.list 严格解析：顶层仅 images；条目仅白名单键；越界/坏类型/多余键一律 schema_invalid。 */
    fun parseSessionImages(result: JsonObject): SessionImagesResult {
        if (result.keys != setOf("images")) bad("result.images")
        val arr = result.arr("images", "result.images")
        if (arr.items.size > MAX_SESSION_IMAGES) bad("result.images")
        val images = arr.items.map { raw ->
            val o = raw as? JsonObject ?: bad("result.images")
            if (!SESSION_IMAGE_KEYS.containsAll(o.keys)) bad("result.images")
            val seq = o.lng("seq", "result.images.seq")!!
            if (seq < 0L) bad("result.images.seq")
            val ref = o.str("attachmentRef", "result.images.attachmentRef")!!
            if (!SAFE_REF.matches(ref)) bad("result.images.attachmentRef")
            val mediaType = o.str("mediaType", "result.images.mediaType")!!
            if (mediaType !in IMAGE_MEDIA_TYPES) bad("result.images.mediaType")
            val width = o.lng("width", "result.images.width", required = false)?.let {
                if (it < 0L || it > MAX_IMAGE_DIMENSION) bad("result.images.width"); it.toInt()
            }
            val height = o.lng("height", "result.images.height", required = false)?.let {
                if (it < 0L || it > MAX_IMAGE_DIMENSION) bad("result.images.height"); it.toInt()
            }
            val size = o.lng("size", "result.images.size", required = false)?.let {
                if (it < 0L || it > MAX_IMAGE_BYTES) bad("result.images.size"); it.toInt()
            }
            SessionImageEntry(seq, ref, mediaType, width, height, size)
        }
        return SessionImagesResult(images)
    }
}
