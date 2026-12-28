package com.dshmobile.app.ota

import okhttp3.CacheControl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.io.InterruptedIOException
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.io.IOException

sealed class OtaHttpOutcome {
    class Ok(val bytes: ByteArray) : OtaHttpOutcome()
    data class Failure(val result: OtaCheckResult) : OtaHttpOutcome()
}

/**
 * OTA HTTP 原语（纯 JVM/OkHttp，可被 MockWebServer 单测）：
 * - 仅 https（`requireHttps=true`）；请求头 `Cache-Control: no-cache`；客户端 `cache(null)`、不跟随重定向；
 * - GET 非 200 → HTTP 404=`HTTP_NOT_FOUND`，其它=`HTTP_ERROR(status)`；响应体超限 → `HTTP_ERROR`；
 * - 超时（SocketTimeout/InterruptedIO）→ `TIMEOUT`；其它 IO/URL 异常 → `NETWORK_ERROR`；
 * - 下载：流式写 `.part`，进度回调，取消（isCancelled/调用取消）→ 删除 `.part` 并返回 Cancelled；
 *   非 200/IO 失败 → 删除 `.part` 并返回 `DOWNLOAD_FAILED`；成功后重命名到目标文件并返回实际 size + SHA-256。
 */
object OtaHttp {
    private class CancelledException : Exception()

    private fun isHttps(url: String): Boolean = url.startsWith("https://")

    fun getBytesLimited(client: OkHttpClient, url: String, maxBytes: Int, requireHttps: Boolean = true): OtaHttpOutcome {
        if (requireHttps && !isHttps(url)) return OtaHttpOutcome.Failure(OtaRules.checkFailure("NETWORK_ERROR"))
        val request = try {
            Request.Builder()
                .url(url)
                .cacheControl(CacheControl.Builder().noCache().build())
                .header("Cache-Control", "no-cache")
                .header("Pragma", "no-cache")
                .get()
                .build()
        } catch (_: IllegalArgumentException) {
            return OtaHttpOutcome.Failure(OtaRules.checkFailure("NETWORK_ERROR"))
        }
        try {
            client.newCall(request).execute().use { resp ->
                if (resp.code != 200) return OtaHttpOutcome.Failure(OtaRules.httpErrorFromStatus(resp.code))
                val body = resp.body ?: return OtaHttpOutcome.Failure(OtaRules.checkFailure("NETWORK_ERROR"))
                val source = body.source()
                val out = java.io.ByteArrayOutputStream()
                val buf = ByteArray(8192)
                var total = 0
                while (true) {
                    val n = source.read(buf, 0, buf.size)
                    if (n == -1) break
                    total += n
                    if (total > maxBytes) return OtaHttpOutcome.Failure(OtaRules.checkFailure("HTTP_ERROR", mapOf("status" to resp.code)))
                    out.write(buf, 0, n)
                }
                return OtaHttpOutcome.Ok(out.toByteArray())
            }
        } catch (e: SocketTimeoutException) {
            return OtaHttpOutcome.Failure(OtaRules.checkFailure("TIMEOUT"))
        } catch (e: InterruptedIOException) {
            return OtaHttpOutcome.Failure(OtaRules.checkFailure("TIMEOUT"))
        } catch (e: IOException) {
            return OtaHttpOutcome.Failure(OtaRules.checkFailure("NETWORK_ERROR"))
        } catch (e: IllegalArgumentException) {
            return OtaHttpOutcome.Failure(OtaRules.checkFailure("NETWORK_ERROR"))
        }
    }

    fun downloadToFile(
        client: OkHttpClient,
        url: String,
        expectedSize: Long,
        part: File,
        target: File,
        onProgress: (Int) -> Unit,
        isCancelled: () -> Boolean,
        requireHttps: Boolean = true,
    ): OtaDownloadOutcome {
        try {
            if (part.exists()) part.delete()
        } catch (_: Exception) {
        }
        if (requireHttps && !isHttps(url)) return OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
        val request = try {
            Request.Builder()
                .url(url)
                .cacheControl(CacheControl.Builder().noCache().build())
                .header("Cache-Control", "no-cache")
                .get()
                .build()
        } catch (_: IllegalArgumentException) {
            return OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
        }
        val call = client.newCall(request)
        try {
            call.execute().use { resp ->
                if (resp.code != 200) return OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
                val body = resp.body ?: return OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
                val digest = MessageDigest.getInstance("SHA-256")
                var total = 0L
                var lastPct = -1
                FileOutputStream(part).use { out ->
                    val input = body.byteStream()
                    val buf = ByteArray(16 * 1024)
                    while (true) {
                        if (isCancelled()) {
                            call.cancel()
                            throw CancelledException()
                        }
                        val n = input.read(buf)
                        if (n == -1) break
                        out.write(buf, 0, n)
                        digest.update(buf, 0, n)
                        total += n
                        val pct = if (expectedSize > 0) ((total * 100L) / expectedSize).toInt().coerceIn(0, 100) else 0
                        if (pct != lastPct) {
                            lastPct = pct
                            onProgress(pct)
                        }
                        if (total > expectedSize) break // 超出清单大小：停止写入，交由 size 校验报错
                    }
                    out.flush()
                }
                if (isCancelled()) throw CancelledException()
                val sha = OtaCrypto.hexEncode(digest.digest())
                if (target.exists()) target.delete()
                if (!part.renameTo(target)) {
                    part.delete()
                    return OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
                }
                onProgress(100)
                return OtaDownloadOutcome.Downloaded(target.absolutePath, total, sha)
            }
        } catch (e: CancelledException) {
            call.cancel()
            part.delete()
            return OtaDownloadOutcome.Cancelled
        } catch (e: IOException) {
            part.delete()
            return if (call.isCanceled() || isCancelled()) OtaDownloadOutcome.Cancelled else OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
        } catch (e: Exception) {
            part.delete()
            return OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
        }
    }
}
