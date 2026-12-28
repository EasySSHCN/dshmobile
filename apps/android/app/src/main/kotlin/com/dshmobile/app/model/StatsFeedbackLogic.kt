package com.dshmobile.app.model

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject
import java.security.SecureRandom
import java.util.Locale

/**
 * DSHPlug 对接接口规范（DSHPlug/docs/App对接接口规范-20261223.md，v1）纯逻辑：
 *  - 访问统计（opt-in，默认关；24h 去抖；字段白名单）；
 *  - 用户反馈（5–2000 字、≤3 张图片、单张 ≤5MB；附件 id / 回执 ticket 校验）；
 *  - 客户端本地反馈记录编解码（ticket 只存本地安全存储，不写日志/不上报）。
 * 本文件不依赖 Android/OkHttp，JVM 单测可直接复算。
 */
data class StatsDeviceInfo(
    val version: String,
    val build: String = "",
    val os: String = "",
    val lang: String = "",
    val channel: String = "unknown",
)

data class FeedbackDeviceInfo(
    val appVersion: String,
    val os: String = "",
    val lang: String = "",
)

/** 待上传图片（原始字节 + MIME；Android 侧由 ImageCompressor 重编码为 JPEG，已去 EXIF/GPS）。 */
class OutgoingImage(val mime: String, val bytes: ByteArray)

data class FeedbackRecord(
    val id: String,
    val ticket: String,
    val type: String,
    val content: String,
    val contact: String = "",
    val createdAt: Long,
    val status: String = "new",
    val reply: String? = null,
    val repliedAt: Long? = null,
    val updatedAt: Long? = null,
)

object StatsLogic {
    const val SCHEMA = 1
    const val APP_ID = "dshmobile"
    const val PLATFORM_ANDROID = "android"
    const val DEFAULT_API_BASE = "https://dshplug.cn"
    const val STATS_PATH = "/api/v1/stats/report"
    const val DEBOUNCE_MS = 24L * 60 * 60 * 1000
    const val ANON_ID_MIN_HEX = 16
    const val ANON_ID_MAX_HEX = 64
    const val ANON_ID_RECOMMENDED_HEX = 32
    const val CHANNEL_UNKNOWN = "unknown"
    const val MAX_VERSION_LENGTH = 64

    private val anonIdRe = Regex("^[0-9a-f]{16,64}$")
    private val versionRe = Regex("^[0-9]+\\.[0-9]+\\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?$")

    val CHANNELS: Set<String> = setOf("official", "github", "gitee", "npm", "unknown")

    /** 规范 §1：请求体仅允许以下字段（多余字段服务端直接 400）。 */
    val PAYLOAD_FIELDS: Set<String> = setOf(
        "schema", "anonId", "app", "platform", "version", "build", "os", "lang", "channel", "ts",
    )

    fun isValidAnonId(value: String): Boolean = anonIdRe.matches(value)

    /** 16 随机字节 → 32 位小写 hex（推荐长度；不得由硬件派生）。 */
    fun generateAnonId(random: SecureRandom = SecureRandom()): String {
        val bytes = ByteArray(16)
        random.nextBytes(bytes)
        return bytes.joinToString("") { "%02x".format(it) }
    }

    fun normalizeChannel(raw: String?): String {
        val v = raw?.trim()?.lowercase(Locale.ROOT) ?: return CHANNEL_UNKNOWN
        return if (v in CHANNELS) v else CHANNEL_UNKNOWN
    }

    fun isValidVersion(value: String): Boolean = value.length <= MAX_VERSION_LENGTH && versionRe.matches(value)

    /**
     * 服务地址归一化：必须 https://（本地回环 http://127.0.0.1 / http://localhost 供隔离 mock）；
     * 去尾部斜杠；非法返回 null。
     */
    fun normalizeApiBase(raw: String?): String? {
        val v = raw?.trim()?.trimEnd('/') ?: return null
        if (v.isEmpty() || v.length > 200 || v.any { it.isWhitespace() }) return null
        val lower = v.lowercase(Locale.ROOT)
        val loopback = lower.startsWith("http://127.0.0.1") || lower.startsWith("http://localhost")
        if (!lower.startsWith("https://") && !loopback) return null
        val rest = v.substringAfter("://")
        val hostPort = rest.substringBefore('/').substringBefore('?').substringBefore('#')
        if (hostPort.isEmpty() || hostPort.startsWith(":") || hostPort.contains('@')) return null
        return v
    }

    fun effectiveApiBase(raw: String?): String = normalizeApiBase(raw) ?: DEFAULT_API_BASE

    /** 构造统计上报体；anonId/version 非法返回 null（调用方静默放弃）。 */
    fun buildStatsPayload(anonId: String, info: StatsDeviceInfo, ts: Long): JsonObject? {
        if (!isValidAnonId(anonId)) return null
        if (!isValidVersion(info.version)) return null
        return jsonObject {
            put("schema", SCHEMA)
            put("anonId", anonId)
            put("app", APP_ID)
            put("platform", PLATFORM_ANDROID)
            put("version", info.version)
            val build = info.build.trim()
            if (build.isNotEmpty()) put("build", build.take(32))
            val os = info.os.trim()
            if (os.isNotEmpty()) put("os", os.take(40))
            val lang = info.lang.trim()
            if (lang.isNotEmpty()) put("lang", lang.take(16))
            put("channel", normalizeChannel(info.channel))
            if (ts > 0) put("ts", ts)
        }
    }

    /**
     * 客户端 24h 去抖（规范 §1 客户端要求）：
     *  - 关闭：绝不请求；
     *  - 开启：同版本距上次尝试（含失败/去重）≥24h 才再报；版本变化立即上报一次；
     *  - 时钟回拨：保守不报（避免重复风暴）。
     */
    fun shouldReport(
        enabled: Boolean,
        nowMs: Long,
        lastAttemptAtMs: Long,
        lastAttemptVersion: String,
        currentVersion: String,
    ): Boolean {
        if (!enabled) return false
        if (currentVersion.isEmpty()) return false
        if (lastAttemptAtMs <= 0L) return true
        if (lastAttemptVersion != currentVersion) return true
        if (nowMs < lastAttemptAtMs) return false
        return nowMs - lastAttemptAtMs >= DEBOUNCE_MS
    }

    /** 统计上报成功/失败归类（失败静默、不重试风暴）。 */
    enum class ReportOutcome { SKIPPED, REPORTED, DEDUP, FAILED }
}

object FeedbackLogic {
    const val SCHEMA = 1
    const val PLATFORM_ANDROID = "android"
    const val ATTACHMENTS_PATH = "/api/v1/feedback/attachments"
    const val FEEDBACK_PATH = "/api/v1/feedback"
    const val STATUS_PATH = "/api/v1/feedback/status"
    const val CONTENT_MIN = 5
    const val CONTENT_MAX = 2000
    const val CONTACT_MAX = 120
    const val MAX_ATTACHMENTS = 3
    const val MAX_ATTACHMENT_BYTES = 5 * 1024 * 1024
    const val HEADER_CLIENT_ID = "X-Client-Id"
    const val TICKET_HEX_LENGTH = 64

    val TYPES: List<String> = listOf("bug", "feature", "other")
    val MIMES: Set<String> = setOf("image/jpeg", "image/png", "image/webp")
    val STATUSES: List<String> = listOf("new", "triaged", "replied", "closed", "spam")

    /** 规范 §3.2 禁止字段（字段名包含即 400）。 */
    val FORBIDDEN_FIELD_PATTERNS: List<String> = listOf(
        "imei", "mac", "serial", "devicemodel", "location", "latitude", "longitude", "session", "message", "content_",
    )

    private val attachmentIdRe = Regex("^att_[0-9a-f]{16}$")
    private val feedbackIdRe = Regex("^fb_[0-9A-Za-z_-]{1,64}$")
    private val ticketRe = Regex("^[0-9a-f]{64}$")
    private val hexRe = Regex("^[0-9a-f]+$")

    fun normalizeType(raw: String?): String {
        val v = raw?.trim()?.lowercase(Locale.ROOT) ?: return "other"
        return if (v in TYPES) v else "other"
    }

    /** 校验正文：trim 后 5–2000 字；null 表示合法。 */
    fun validateContent(raw: String): String? {
        val t = raw.trim()
        if (t.length < CONTENT_MIN) return "反馈内容至少 5 个字"
        if (t.length > CONTENT_MAX) return "反馈内容最多 2000 个字"
        return null
    }

    /** 校验联系方式（可选）：trim 后 ≤120 字符；null 表示合法。 */
    fun validateContact(raw: String): String? =
        if (raw.trim().length > CONTACT_MAX) "联系方式最多 120 个字符" else null

    fun detectImageMime(bytes: ByteArray): String? {
        if (bytes.size >= 8 &&
            bytes[0] == 0x89.toByte() && bytes[1] == 0x50.toByte() && bytes[2] == 0x4E.toByte() && bytes[3] == 0x47.toByte() &&
            bytes[4] == 0x0D.toByte() && bytes[5] == 0x0A.toByte() && bytes[6] == 0x1A.toByte() && bytes[7] == 0x0A.toByte()
        ) return "image/png"
        if (bytes.size >= 3 && bytes[0] == 0xFF.toByte() && bytes[1] == 0xD8.toByte() && bytes[2] == 0xFF.toByte()) return "image/jpeg"
        if (bytes.size >= 12 &&
            bytes[0] == 'R'.code.toByte() && bytes[1] == 'I'.code.toByte() && bytes[2] == 'F'.code.toByte() && bytes[3] == 'F'.code.toByte() &&
            bytes[8] == 'W'.code.toByte() && bytes[9] == 'E'.code.toByte() && bytes[10] == 'B'.code.toByte() && bytes[11] == 'P'.code.toByte()
        ) return "image/webp"
        return null
    }

    /** 附件前置校验（MIME 白名单 / 非空 / ≤5MB / 魔数与声明一致）；null 表示合法。 */
    fun validateAttachment(mime: String, bytes: ByteArray): String? {
        val m = mime.trim().lowercase(Locale.ROOT)
        if (m !in MIMES) return "仅支持 JPG、PNG、WebP 图片"
        if (bytes.isEmpty()) return "图片内容为空"
        if (bytes.size > MAX_ATTACHMENT_BYTES) return "单张图片不能超过 5MB"
        val detected = detectImageMime(bytes) ?: return "图片格式无法识别"
        if (detected != m) return "图片格式与声明类型不一致"
        return null
    }

    fun isValidAttachmentId(id: String): Boolean = attachmentIdRe.matches(id)
    fun isValidFeedbackId(id: String): Boolean = feedbackIdRe.matches(id)
    fun isValidTicket(ticket: String): Boolean = ticketRe.matches(ticket)

    fun normalizeStatus(raw: String?): String {
        val v = raw?.trim()?.lowercase(Locale.ROOT) ?: return "new"
        return if (v in STATUSES) v else "new"
    }

    fun statusLabel(status: String): String = when (normalizeStatus(status)) {
        "triaged" -> "已受理"
        "replied" -> "已回复"
        "closed" -> "已关闭"
        "spam" -> "已标记无效"
        else -> "已提交，等待处理"
    }

    fun isForbiddenFieldName(name: String): Boolean {
        val n = name.lowercase(Locale.ROOT)
        return FORBIDDEN_FIELD_PATTERNS.any { n.contains(it) }
    }

    /**
     * 构造反馈提交体（schema/type/content/contact/appVersion/platform/os/lang/anonId/attachments）；
     * 任何校验失败返回 null（调用方提示文案后不联网）。
     */
    fun buildFeedbackPayload(
        type: String,
        content: String,
        contact: String,
        appVersion: String,
        os: String,
        lang: String,
        anonId: String,
        attachmentIds: List<String>,
    ): JsonObject? {
        if (validateContent(content) != null) return null
        if (validateContact(contact) != null) return null
        if (!StatsLogic.isValidAnonId(anonId)) return null
        if (appVersion.isBlank() || appVersion.length > StatsLogic.MAX_VERSION_LENGTH) return null
        if (attachmentIds.size > MAX_ATTACHMENTS) return null
        if (attachmentIds.any { !isValidAttachmentId(it) }) return null
        if (attachmentIds.size != attachmentIds.toSet().size) return null
        return jsonObject {
            put("schema", SCHEMA)
            put("type", normalizeType(type))
            put("content", content.trim())
            val c = contact.trim()
            if (c.isNotEmpty()) put("contact", c)
            put("appVersion", appVersion.trim())
            put("platform", PLATFORM_ANDROID)
            put("os", os.trim().take(40))
            put("lang", lang.trim().take(16))
            put("anonId", anonId)
            if (attachmentIds.isNotEmpty()) put("attachments", JsonArray(attachmentIds.map { JsonString(it) }))
        }
    }

    // ---- 本地反馈记录（ticket 只存本机安全存储）编解码 ----

    fun encodeRecords(records: List<FeedbackRecord>): String {
        val arr = records.map { r ->
            val fields = LinkedHashMap<String, JsonValue>()
            fields["id"] = JsonString(r.id)
            fields["ticket"] = JsonString(r.ticket)
            fields["type"] = JsonString(normalizeType(r.type))
            fields["content"] = JsonString(r.content)
            fields["contact"] = JsonString(r.contact)
            fields["createdAt"] = JsonNumber(r.createdAt.toString())
            fields["status"] = JsonString(normalizeStatus(r.status))
            r.reply?.let { fields["reply"] = JsonString(it) }
            r.repliedAt?.let { fields["repliedAt"] = JsonNumber(it.toString()) }
            r.updatedAt?.let { fields["updatedAt"] = JsonNumber(it.toString()) }
            JsonObject(fields)
        }
        return MiniJson.stringify(jsonObject {
            put("v", 1)
            put("records", JsonArray(arr))
        })
    }

    /** 解码本地记录；结构非法/含非法 id/ticket 的条目跳过（不抛异常）。 */
    fun decodeRecords(text: String): List<FeedbackRecord> {
        val root = try {
            MiniJson.parse(text) as? JsonObject
        } catch (_: Exception) {
            null
        } ?: return emptyList()
        val arr = root["records"] as? JsonArray ?: return emptyList()
        return arr.items.mapNotNull { item ->
            val o = item as? JsonObject ?: return@mapNotNull null
            val id = (o["id"] as? JsonString)?.value ?: return@mapNotNull null
            val ticket = (o["ticket"] as? JsonString)?.value ?: return@mapNotNull null
            if (!isValidFeedbackId(id) || !isValidTicket(ticket)) return@mapNotNull null
            val createdAt = (o["createdAt"] as? JsonNumber)?.raw?.toLongOrNull() ?: return@mapNotNull null
            FeedbackRecord(
                id = id,
                ticket = ticket,
                type = normalizeType((o["type"] as? JsonString)?.value),
                content = (o["content"] as? JsonString)?.value ?: "",
                contact = (o["contact"] as? JsonString)?.value ?: "",
                createdAt = createdAt,
                status = normalizeStatus((o["status"] as? JsonString)?.value),
                reply = (o["reply"] as? JsonString)?.value,
                repliedAt = (o["repliedAt"] as? JsonNumber)?.raw?.toLongOrNull(),
                updatedAt = (o["updatedAt"] as? JsonNumber)?.raw?.toLongOrNull(),
            )
        }
    }

    fun isHexLower(value: String): Boolean = value.isNotEmpty() && (value.length % 2 == 0) && hexRe.matches(value)

    /** 测试/防御用：JSON 值里的布尔读取。 */
    fun boolOf(value: JsonValue?): Boolean = (value as? JsonBoolean)?.value ?: false
}
