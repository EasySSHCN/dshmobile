package com.dshmobile.core.relay

import com.dshmobile.core.pairing.PairingLimits

/**
 * LAN 直连 URL 独立校验（Android M1，2026-12-25）。
 *
 * 与既有 [RelayUrlPolicy] 完全独立：**不修改** relay wss/回环规则，只新增直连 endpoint 规则。
 * 对齐 Harmony `common/RelayUrlPolicy.ets isLanDirectUrl`：
 *  - 仅 `wss://`（安全严格不降级：token 永不出 TLS，禁止 ws:// 明文直连）；
 *  - 长度 ≤512B；禁 `@ | ? # \`、控制字符/空白（≤0x20、0x7f）；
 *  - 主机必须是 IPv4 点分字面量或 `[IPv6]` 字面量，**禁域名/localhost**；
 *  - 端口显式必填（IPv4 `a.b.c.d:port`，IPv6 `[addr]:port`），十进制 1..65535 无前导 0；
 *  - 禁回环（127.*、::1）与链路本地（169.254.*、fe80::/10）；
 *  - 路径只允许空或以 `/` 开头。
 *
 * 候选到 URL 由 [LanTransportLogic.candidateUrl] 生成并再次经本函数校验。
 */
object LanUrlPolicy {
    private const val MAX_URL_BYTES = PairingLimits.MAX_RELAY_URL_BYTES
    private const val PREFIX = "wss://"

    fun isLanDirectUrl(url: String?): Boolean {
        if (url == null) return false
        if (url.isEmpty() || url.toByteArray(Charsets.UTF_8).size > MAX_URL_BYTES) return false
        if (url.indexOf('@') >= 0 || url.indexOf('|') >= 0 || url.indexOf('?') >= 0 || url.indexOf('#') >= 0) return false
        for (ch in url) {
            val code = ch.code
            if (code <= 0x20 || code == 0x5c || code == 0x7f) return false
        }
        if (!url.startsWith(PREFIX)) return false
        var rest = url.substring(PREFIX.length)
        if (rest.isEmpty()) return false
        val slash = rest.indexOf('/')
        val path: String
        if (slash >= 0) {
            path = rest.substring(slash)
            rest = rest.substring(0, slash)
        } else {
            path = ""
        }
        if (rest.isEmpty()) return false
        val host: String
        if (rest.startsWith("[")) {
            val close = rest.indexOf(']')
            if (close < 0) return false
            host = rest.substring(0, close + 1)
            val portText = rest.substring(close + 1)
            if (!portText.startsWith(":")) return false
            if (!isDecimalPort(portText.substring(1))) return false
        } else {
            // IPv4 必须带显式端口（bridge lan-listener 动态端口，无 443 默认语义）
            val colon = rest.lastIndexOf(':')
            if (colon < 0) return false
            host = rest.substring(0, colon)
            if (!isDecimalPort(rest.substring(colon + 1))) return false
        }
        if (!isIpLiteral(host)) return false
        // B-01：数值判断拒绝未指定（0.0.0.0/::）、回环、链路本地与 IPv4-mapped（如 ::ffff:7f00:1/a9fe:1）
        if (LanTransportLogic.isForbiddenHostLiteral(host)) return false
        return path.isEmpty() || path.startsWith("/")
    }

    private fun isDecimalPort(text: String): Boolean {
        if (text.isEmpty() || text.length > 5) return false
        for (ch in text) {
            if (ch < '0' || ch > '9') return false
        }
        if (text[0] == '0') return false
        val port = text.toIntOrNull() ?: return false
        return port in 1..65535
    }

    /** IP 字面量（IPv4 点分或 [IPv6] 方括号形式；域名/localhost 一律 false）。 */
    private fun isIpLiteral(host: String): Boolean {
        if (host.startsWith("[")) {
            if (!host.endsWith("]") || host.length < 4) return false
            return isValidIpv6Shape(host.substring(1, host.length - 1))
        }
        val parts = host.split('.')
        if (parts.size != 4) return false
        for (p in parts) {
            if (p.isEmpty() || p.length > 3) return false
            for (ch in p) {
                if (ch < '0' || ch > '9') return false
            }
            val v = p.toIntOrNull() ?: return false
            if (v > 255) return false
            if (p.length > 1 && p[0] == '0') return false
        }
        return true
    }

    /**
     * IPv6 字面量形状校验（与 Harmony expandIpv6Shape 对齐）：
     * 允许一处 `::` 压缩；无压缩必须 8 组；有压缩时实际组数 1..7；不允许 zone id（%）。
     */
    fun isValidIpv6Shape(addr: String): Boolean {
        if (addr.isEmpty() || addr.length > 45) return false
        val lower = addr.lowercase()
        if (lower.contains('%')) return false
        if (lower.contains(":::")) return false
        val dbl = lower.indexOf("::")
        if (dbl >= 0 && lower.indexOf("::", dbl + 2) >= 0) return false
        val headText: String
        val tailText: String
        if (dbl >= 0) {
            headText = lower.substring(0, dbl)
            tailText = lower.substring(dbl + 2)
        } else {
            headText = lower
            tailText = ""
        }
        fun parseGroups(text: String): Int? {
            if (text.isEmpty()) return 0
            val groups = text.split(':')
            var count = 0
            for (g in groups) {
                if (g.isEmpty() || g.length > 4) return null
                for (ch in g) {
                    if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) return null
                }
                count++
            }
            return count
        }
        val head = parseGroups(headText) ?: return false
        val tail = parseGroups(tailText) ?: return false
        return if (dbl >= 0) {
            head + tail in 1..7
        } else {
            head == 8
        }
    }
}
