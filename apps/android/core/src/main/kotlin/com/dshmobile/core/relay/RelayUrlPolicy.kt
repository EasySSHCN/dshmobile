package com.dshmobile.core.relay

import com.dshmobile.core.pairing.PairingLimits
import java.net.URI
import java.net.URISyntaxException

/**
 * Relay URL 校验策略（Android 0.2.2，debug-only 本地传输）。
 *
 *  - [STRICT]（默认，生产/release 唯一策略）：只接受 `wss://`（host 非空、无 userinfo、≤512B、
 *    不含 `@`/`|`/`\`）；任何 `ws://` 明文地址一律拒绝。
 *  - [DEBUG_LOCALHOST_WS]（仅 debug 构建可由 app 层用 `BuildConfig.DEBUG` 选择）：
 *    在 STRICT 规则之外，额外允许经 USB `adb reverse tcp:PORT tcp:PORT` 的本地隔离 relay：
 *    `ws://127.0.0.1:<显式端口>` 与 `ws://localhost:<显式端口>`（必须带端口、无 userinfo、
 *    无 query/fragment、路径可带 `/v1/ws/pair|device`）。仅 loopback 主机，不允许任意主机明文。
 *
 * 该策略只决定"哪些 URL 可被解析/连接"；是否真正允许明文流量还由 Android
 * debug-only `network_security_config.xml`（仅 127.0.0.1/localhost）约束。
 */
class RelayUrlPolicy private constructor(val allowLocalhostWs: Boolean) {
    fun isValidRelayUrl(relay: String): Boolean {
        if (relay.isEmpty()) return false
        if (relay.toByteArray(Charsets.UTF_8).size > PairingLimits.MAX_RELAY_URL_BYTES) return false
        if (relay.indexOf('@') >= 0 || relay.indexOf('|') >= 0 || relay.indexOf('\\') >= 0) return false
        val sep = relay.indexOf("://")
        if (sep <= 0) return false
        val scheme = relay.substring(0, sep)
        if (scheme != "wss" && scheme != "ws") return false
        val uri: URI = try {
            URI(relay)
        } catch (_: URISyntaxException) {
            return false
        }
        if (!uri.isAbsolute || uri.rawUserInfo != null) return false
        val host = uri.host ?: return false
        if (host.isEmpty()) return false
        if (scheme == "wss") return true
        // 以下是 debug-only 的 loopback 明文例外；生产策略在此直接拒绝。
        if (!allowLocalhostWs) return false
        val lowerHost = host.lowercase()
        if (lowerHost != "127.0.0.1" && lowerHost != "localhost") return false
        if (uri.port !in 1..65535) return false
        if (uri.rawQuery != null || uri.rawFragment != null) return false
        return true
    }

    fun isLoopbackWsUrl(relay: String): Boolean =
        isValidRelayUrl(relay) && relay.startsWith("ws://") && !relay.startsWith("wss://")

    companion object {
        /** 生产/release：仅 wss://（默认策略）。 */
        @JvmField
        val STRICT = RelayUrlPolicy(false)

        /** 仅 debug 构建：额外允许 ws://127.0.0.1:<port> / ws://localhost:<port>。 */
        @JvmField
        val DEBUG_LOCALHOST_WS = RelayUrlPolicy(true)

        /** 由构建类型选择策略：release 的 BuildConfig.DEBUG 为 false → STRICT。 */
        fun forBuild(debug: Boolean): RelayUrlPolicy = if (debug) DEBUG_LOCALHOST_WS else STRICT
    }
}
