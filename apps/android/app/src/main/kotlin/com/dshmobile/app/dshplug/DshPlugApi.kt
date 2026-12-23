package com.dshmobile.app.dshplug

import com.dshmobile.app.model.FeedbackLogic
import com.dshmobile.app.model.StatsLogic
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.io.IOException
import java.io.InterruptedIOException
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit

/**
 * DSHPlug 接口客户端（DSHPlug/docs/App对接接口规范-20261223.md）。
 *  - 接口化便于注入 mock；网络调用在 Dispatchers.IO，失败即返回 Error（调用方静默/重试由 UI 决定，无自动重试风暴）。
 *  - 错误码：invalid_argument(400) / unsupported_media(415) / rate_limited(429，带 Retry-After) / not_found(404) / internal(500)。
 */
sealed class ApiOutcome<out T> {
    data class Ok<T>(val value: T) : ApiOutcome<T>()
    data class Error(
        /** network / timeout / rate_limited / http / bad_response */
        val kind: String,
        val code: String = "",
        val message: String = "",
        val httpStatus: Int = 0,
        val retryAfterSec: Long = 0,
    ) : ApiOutcome<Nothing>() {
        val retryable: Boolean get() = kind == "network" || kind == "timeout" || kind == "rate_limited" || httpStatus >= 500
    }
}

data class StatsAck(val dedup: Boolean)

data class AttachmentInfo(val id: String, val mime: String, val width: Int, val height: Int)

data class FeedbackCreated(val id: String, val ticket: String)

data class FeedbackStatusInfo(
    val status: String,
    val reply: String?,
    val repliedAt: Long?,
    val updatedAt: Long?,
)

interface DshPlugApi {
    suspend fun reportStats(baseUrl: String, payloadJson: String): ApiOutcome<StatsAck>
    suspend fun uploadAttachment(baseUrl: String, anonId: String, mime: String, bytes: ByteArray): ApiOutcome<AttachmentInfo>
    suspend fun submitFeedback(baseUrl: String, payloadJson: String): ApiOutcome<FeedbackCreated>
    suspend fun queryFeedbackStatus(baseUrl: String, id: String, ticket: String): ApiOutcome<FeedbackStatusInfo>
}

/** 生产 OkHttp 实现；baseUrl 每次调用传入（设置页可配置，默认 https://dshplug.cn）。 */
class OkHttpDshPlugApi(private val client: OkHttpClient) : DshPlugApi {

    private val jsonMedia = "application/json; charset=utf-8".toMediaType()

    override suspend fun reportStats(baseUrl: String, payloadJson: String): ApiOutcome<StatsAck> = postJson(baseUrl, StatsLogic.STATS_PATH, payloadJson) { obj ->
        ApiOutcome.Ok(StatsAck(dedup = (obj["dedup"] as? com.dshmobile.core.json.JsonBoolean)?.value == true))
    }

    override suspend fun submitFeedback(baseUrl: String, payloadJson: String): ApiOutcome<FeedbackCreated> = postJson(baseUrl, FeedbackLogic.FEEDBACK_PATH, payloadJson) { obj ->
        val id = (obj["id"] as? JsonString)?.value ?: ""
        val ticket = (obj["ticket"] as? JsonString)?.value ?: ""
        ApiOutcome.Ok(FeedbackCreated(id, ticket))
    }

    override suspend fun uploadAttachment(baseUrl: String, anonId: String, mime: String, bytes: ByteArray): ApiOutcome<AttachmentInfo> {
        val url = buildUrl(baseUrl, FeedbackLogic.ATTACHMENTS_PATH) ?: return ApiOutcome.Error("network", code = "bad_url")
        val request = try {
            Request.Builder()
                .url(url)
                .header("Accept", "application/json")
                .header(FeedbackLogic.HEADER_CLIENT_ID, anonId)
                .post(bytes.toRequestBody(mime.toMediaType()))
                .build()
        } catch (_: IllegalArgumentException) {
            return ApiOutcome.Error("bad_response", code = "bad_mime")
        }
        return executeOutcome(request) { obj ->
            val id = (obj["id"] as? JsonString)?.value ?: ""
            val rmime = (obj["mime"] as? JsonString)?.value ?: mime
            val w = ((obj["width"] as? JsonNumber)?.raw?.toIntOrNull()) ?: 0
            val h = ((obj["height"] as? JsonNumber)?.raw?.toIntOrNull()) ?: 0
            ApiOutcome.Ok(AttachmentInfo(id, rmime, w, h))
        }
    }

    override suspend fun queryFeedbackStatus(baseUrl: String, id: String, ticket: String): ApiOutcome<FeedbackStatusInfo> {
        val base = buildUrl(baseUrl, FeedbackLogic.STATUS_PATH)?.toHttpUrlOrNull()
            ?: return ApiOutcome.Error("network", code = "bad_url")
        val url = base.newBuilder().addQueryParameter("id", id).addQueryParameter("ticket", ticket).build()
        val request = Request.Builder().url(url).header("Accept", "application/json").get().build()
        return executeOutcome(request) { obj ->
            ApiOutcome.Ok(
                FeedbackStatusInfo(
                    status = FeedbackLogic.normalizeStatus((obj["status"] as? JsonString)?.value),
                    reply = (obj["reply"] as? JsonString)?.value,
                    repliedAt = (obj["repliedAt"] as? JsonNumber)?.raw?.toLongOrNull(),
                    updatedAt = (obj["updatedAt"] as? JsonNumber)?.raw?.toLongOrNull(),
                ),
            )
        }
    }

    private suspend fun <T> postJson(
        baseUrl: String,
        path: String,
        payloadJson: String,
        parse: (JsonObject) -> ApiOutcome<T>,
    ): ApiOutcome<T> {
        val url = buildUrl(baseUrl, path) ?: return ApiOutcome.Error("network", code = "bad_url")
        val request = try {
            Request.Builder()
                .url(url)
                .header("Accept", "application/json")
                .post(payloadJson.toRequestBody(jsonMedia))
                .build()
        } catch (_: IllegalArgumentException) {
            return ApiOutcome.Error("network", code = "bad_url")
        }
        return executeOutcome(request, parse)
    }

    private fun buildUrl(baseUrl: String, path: String): String? {
        val base = StatsLogic.normalizeApiBase(baseUrl) ?: return null
        return base + path
    }

    private suspend fun <T> executeOutcome(request: Request, parse: (JsonObject) -> ApiOutcome<T>): ApiOutcome<T> =
        withContext(Dispatchers.IO) {
            try {
                client.newCall(request).execute().use { resp ->
                    val text = readLimited(resp.body?.string() ?: "")
                    val obj = parseObjectOrNull(text)
                    if (!resp.isSuccessful) {
                        val code = (obj?.get("error") as? JsonString)?.value ?: ""
                        val message = (obj?.get("message") as? JsonString)?.value ?: ""
                        val retryAfter = if (resp.code == 429) parseRetryAfter(resp.header("Retry-After")) else 0L
                        return@withContext when {
                            resp.code == 429 -> ApiOutcome.Error("rate_limited", code.ifEmpty { "rate_limited" }, message, resp.code, retryAfter)
                            else -> ApiOutcome.Error("http", code, message, resp.code, 0)
                        }
                    }
                    if (obj == null || !FeedbackLogic.boolOf(obj["ok"])) {
                        return@withContext ApiOutcome.Error("bad_response", code = "bad_json", httpStatus = resp.code)
                    }
                    parse(obj)
                }
            } catch (e: SocketTimeoutException) {
                ApiOutcome.Error("timeout", code = "timeout")
            } catch (e: InterruptedIOException) {
                ApiOutcome.Error("timeout", code = "timeout")
            } catch (e: IOException) {
                ApiOutcome.Error("network", code = "network")
            } catch (e: Exception) {
                ApiOutcome.Error("bad_response", code = "exception")
            }
        }

    private fun parseObjectOrNull(text: String): JsonObject? = try {
        MiniJson.parse(text) as? JsonObject
    } catch (_: Exception) {
        null
    }

    private fun parseRetryAfter(raw: String?): Long {
        val v = raw?.trim()?.toLongOrNull() ?: return 0L
        return v.coerceIn(0L, 86_400L)
    }

    private fun readLimited(text: String): String = if (text.length > MAX_RESPONSE_CHARS) text.substring(0, MAX_RESPONSE_CHARS) else text

    companion object {
        const val MAX_RESPONSE_CHARS = 64 * 1024

        /** 生产客户端：短超时、无自动连接重试（失败静默，避免重试风暴）。 */
        fun defaultClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .writeTimeout(20, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .callTimeout(40, TimeUnit.SECONDS)
            .retryOnConnectionFailure(false)
            .build()
    }
}

/** 错误 → 中文提示（不含敏感信息；message 取服务端中文说明）。 */
object ApiErrors {
    fun userMessage(error: ApiOutcome.Error): String = when (error.kind) {
        "network" -> "网络不可用，请检查网络后重试"
        "timeout" -> "网络超时，请稍后重试"
        "rate_limited" -> if (error.retryAfterSec > 0) "操作过于频繁，请 ${error.retryAfterSec} 秒后重试" else "操作过于频繁，请稍后重试"
        else -> when (error.code) {
            "not_found" -> "未找到该反馈（回执不匹配）"
            "invalid_argument" -> if (error.message.isNotBlank()) error.message else "提交内容不符合要求"
            "unsupported_media" -> "图片格式不受支持"
            "internal" -> "服务暂时不可用，请稍后重试"
            else -> if (error.message.isNotBlank()) error.message else if (error.kind == "bad_response") "服务器返回异常，请稍后重试" else "请求失败，请稍后重试"
        }
    }
}
