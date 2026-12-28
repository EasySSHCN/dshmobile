package com.dshmobile.app.net

import com.dshmobile.core.relay.LanTransportLogic
import com.dshmobile.core.relay.RelayLogic
import okhttp3.ConnectionSpec
import okhttp3.OkHttpClient
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSession
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * LAN 直连 TLS 证书 pin（Android M1，2026-12-25；协调方 决策 1：P1 `lanCertFp` + 首次 TOFU）。
 *
 * 安全口径（严格不降级）：
 *  - 叶子证书 DER SHA-256 == pin（规范形 64 位小写 hex），**不使用系统 CA 兜底**；
 *  - `X509TrustManager.checkServerTrusted`：链必须非空；叶证书 `checkValidity()`；pin 不符抛
 *    `CertificateException("lan_pin_mismatch")`；任何情况下不信任非 pin 证书；
 *  - `HostnameVerifier`：bridge 自签证书 CN 不是 IP 且无 IP SAN，因此不比较主机名，改为从
 *    `SSLSession.peerCertificates[0]` **再次**核对同一 pin（双层校验），且校验证书有效期；
 *  - 仅 LAN client 使用该 SSLSocketFactory/TrustManager/HostnameVerifier，不复用 relay 系统信任
 *    client，不添加明文许可；`usesCleartextTraffic=false` 保持不变；
 *  - 诊断/日志只记 ok|mismatch，不打印证书或指纹原值。
 */
class LanPinnedTrustManager(pinnedFp: String) : X509TrustManager {
    private val pin: String = LanTransportLogic.normalizeFingerprint(pinnedFp)

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        if (chain == null || chain.isEmpty()) throw CertificateException("lan_pin_missing_cert")
        val leaf = chain[0] ?: throw CertificateException("lan_pin_missing_cert")
        verifyLeaf(leaf)
    }

    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
        throw CertificateException("lan_client_auth_unsupported")
    }

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

    fun verifyLeaf(leaf: X509Certificate) {
        if (!LanTransportLogic.isValidLanCertFp(pin)) throw CertificateException("lan_pin_invalid")
        try {
            leaf.checkValidity()
        } catch (e: Exception) {
            throw CertificateException("lan_cert_invalid", e)
        }
        val observed = sha256Hex(leaf.encoded)
        if (!LanTransportLogic.verifyHostFingerprint(pin, observed)) {
            throw CertificateException("lan_pin_mismatch")
        }
    }

    companion object {
        fun sha256Hex(bytes: ByteArray): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
            val sb = StringBuilder(digest.size * 2)
            for (b in digest) {
                val v = b.toInt() and 0xFF
                sb.append("0123456789abcdef"[v ushr 4])
                sb.append("0123456789abcdef"[v and 0x0F])
            }
            return sb.toString()
        }
    }
}

/** 只按 pin 校验对端叶证书（bridge 自签 CN 非 IP），再次读 peerCertificates[0] 核对同一 pin。 */
class LanPinnedHostnameVerifier(pinnedFp: String) : HostnameVerifier {
    private val pin: String = LanTransportLogic.normalizeFingerprint(pinnedFp)

    override fun verify(hostname: String?, session: SSLSession?): Boolean {
        if (session == null) return false
        val leaf: X509Certificate = try {
            session.peerCertificates.firstOrNull() as? X509Certificate ?: return false
        } catch (_: Exception) {
            return false
        }
        if (!LanTransportLogic.isValidLanCertFp(pin)) return false
        return try {
            leaf.checkValidity()
            LanTransportLogic.verifyHostFingerprint(pin, LanPinnedTrustManager.sha256Hex(leaf.encoded))
        } catch (_: Exception) {
            false
        }
    }
}

object LanPinnedTls {
    /** LAN 专用 SSLContext：只含 pin TrustManager，无系统信任锚。 */
    fun sslContext(pin: String): SSLContext {
        val normalized = LanTransportLogic.normalizeFingerprint(pin)
        val tm = LanPinnedTrustManager(normalized)
        val ctx = SSLContext.getInstance("TLS")
        ctx.init(null, arrayOf<TrustManager>(tm), null)
        return ctx
    }

    fun socketFactory(pin: String): SSLSocketFactory = sslContext(pin).socketFactory

    /**
     * LAN 直连 OkHttpClient（仅此 client 使用 pin 配置；relay client 不受影响）：
     *  - 自定义 SSLSocketFactory + X509TrustManager + HostnameVerifier（双层 pin）；
     *  - RESTRICTED_TLS（无明文）；pingInterval=25s（对齐 relay/bridge 心跳）；
     *  - 不自动重连（retryOnConnectionFailure=false），失败上抛管理器。
     */
    fun createClient(
        pin: String,
        pingIntervalMs: Long = RelayLogic.HEARTBEAT_INTERVAL_MS,
        connectTimeoutMs: Long = 5_000L,
    ): OkHttpClient {
        val normalized = LanTransportLogic.normalizeFingerprint(pin)
        val tm = LanPinnedTrustManager(normalized)
        val ctx = sslContext(normalized)
        val builder = OkHttpClient.Builder()
            .sslSocketFactory(ctx.socketFactory, tm)
            .hostnameVerifier(LanPinnedHostnameVerifier(normalized))
            .connectionSpecs(listOf(ConnectionSpec.RESTRICTED_TLS))
            .connectTimeout(connectTimeoutMs, TimeUnit.MILLISECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .writeTimeout(10_000L, TimeUnit.MILLISECONDS)
            .pingInterval(if (pingIntervalMs > 0) pingIntervalMs else 0L, TimeUnit.MILLISECONDS)
            .retryOnConnectionFailure(false)
        return builder.build()
    }
}
