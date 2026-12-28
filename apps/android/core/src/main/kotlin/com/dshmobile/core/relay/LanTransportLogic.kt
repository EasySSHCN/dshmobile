package com.dshmobile.core.relay

import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson

/**
 * Android 局域网直连（M1）纯逻辑 —— 对齐 Harmony `model/LanTransportLogic.ets` 与
 * `docs/Android直连缺口-P0方案与排期-20261225.md` B 节；协调方 2026-12-25 决策：
 *  - `lanCertFp` 来自 relay 转发 `lan_offer` payload（P1）+ 首次 TOFU（[LanCertFpDecision]）；
 *    缺失/不匹配/证书变更一律 fail-closed 回 relay，不静默重学；P2 后续不做；
 *  - 前期裁定 采用策略 A（见 [PendingReplay]）：只重放从未成功交给传输的密封帧，不重放已 handed-off 帧；
 *    gateway seq 严格递增/重复即拒，因此绝不重放已交给 socket 的帧；切换不发新 hs；
 *  - 状态机 direct-lan / direct-remote / relay（M1 管理器只激活 direct-lan 与 relay）；
 *    3 次探测失败（2s/次）回退 relay；纯探测恢复 2 次成功迟滞；完整直连认证成功视为已达 2 次；
 *  - 终态码 1008/4000/4001 与 unauthenticated/forbidden/conflict 与 [RelayLogic] 同表；
 *  - 开关 `lanDirectEnabled`/`srflxEnabled` 默认开（仅显式 false 关闭），键名同 Harmony；
 *  - 状态标签：green + directEstablished 才显示直连，否则统一“中继连接”。
 *
 * 本文件仅依赖 core 的 JSON/JVM，可在主机 JVM 单测；不触 Android/OkHttp。
 */
object LanTransportLogic {
    const val LAN_FRAME_TYPE = "lan"
    const val LAN_STEP_OFFER = "lan_offer"

    const val CANDIDATE_TYPE_HOST = "host"
    const val CANDIDATE_TYPE_SRFLX = "srflx"
    const val CANDIDATE_TYPE_RELAY = "relay"
    const val PRIORITY_DEFAULT_HOST = 1000L
    const val PRIORITY_DEFAULT_SRFLX = 500L
    const val PRIORITY_DEFAULT_RELAY = 0L
    const val MAX_U32 = 4294967295L

    const val STATE_DIRECT_LAN = "direct-lan"
    const val STATE_DIRECT_REMOTE = "direct-remote"
    const val STATE_RELAY = "relay"

    const val TTL_MAX_MS = 60_000L
    const val TTL_DEFAULT_MS = 30_000L

    /** 一次探测（TLS+WS 升级 + WS ping/pong）上限 2s。 */
    const val PROBE_TIMEOUT_MS = 2_000L
    /** 连续 3 次探测失败 → 回退 RELAY（2s/次，总回退窗口约 6s，判据 ≤10s）。 */
    const val PROBE_FAIL_LIMIT = 3
    /** RELAY 态纯探测恢复迟滞：连续 2 次成功才迁移（完整直连认证成功视为已达 2 次）。 */
    const val PROBE_RECOVERY_OK_LIMIT = 2
    /** DIRECT 态周期复查间隔 60s。 */
    const val RECHECK_INTERVAL_MS = 60_000L

    /** 协调方 决策 7：RTT 迟滞常量（M2 使用；本次锁定常量值）。 */
    const val RTT_EWMA_ALPHA = 0.3
    const val RTT_SWITCH_MARGIN = 0.30
    const val RTT_MIN_SAMPLES = 2

    /** 直连通道应用帧白名单（`lan` 信令帧不得出现在直连通道；手机外发白名单不变）。 */
    val DIRECT_ALLOWED_FRAME_TYPES = setOf("e2e", "ctrl", "hs")

    /** 前期裁定 红线：传输切换永不发新 hs（E2E 会话密钥延续）。 */
    const val TRANSPORT_SWITCH_SENDS_NEW_HS = false

    const val LAN_DIRECT_ENABLED_KEY = "lanDirectEnabled"
    const val SRFLX_ENABLED_KEY = "srflxEnabled"

    const val LAN_CERT_FP_HEX_CHARS = 64
    private val HEX64_RE = Regex("^[0-9a-f]{64}$")
    private val INT_RE = Regex("^-?(0|[1-9][0-9]*)$")

    // ------------------------------------------------------------------ 数据模型

    /**
     * 候选（wire 对齐 bridge lan-offer / Harmony LanCandidate）：
     * `ice_ufrag`/`ice_pwd` wire 下划线形优先，camelCase 容错；`lanCertFp` 为 Android 新增必填。
     */
    data class LanCandidate(
        val addr: String,
        val port: Int,
        val family: String,
        val type: String,
        val gen: Long,
        val ttlMs: Long,
        val tokenHint: String,
        val priority: Long? = null,
        val relatedAddr: String? = null,
        val iceUfrag: String = "",
        val icePwd: String = "",
        val lanCertFp: String = "",
    ) {
        /** 判重键：`gen|type|addr|port`（同 gen 候选去重；gen 由管理器单独校验）。 */
        fun dedupeKey(): String = "$gen|$type|$addr|$port"
    }

    data class LanOfferParseResult(val ok: Boolean, val reason: String, val candidate: LanCandidate? = null)

    enum class LanCertFpDecision {
        /** 本机尚无 pin 且 offer 指纹合法：首次 TOFU，持久化后允许尝试。 */
        TOFU_LEARN,
        /** 与已保存 pin 一致：允许尝试。 */
        MATCH,
        /** 已保存 pin 与 offer 不一致（证书变更/非规范存储）：fail-closed 回 relay，不静默重学。 */
        MISMATCH,
        /** offer 缺失/非 64 hex：fail-closed 回 relay。 */
        MISSING,
    }

    // ------------------------------------------------------------------ 校验

    private fun safeShortText(text: String, maxLen: Int): Boolean {
        if (text.isEmpty() || text.length > maxLen) return false
        for (ch in text) {
            val code = ch.code
            if (code <= 0x20 || code == 0x7f) return false
        }
        return true
    }

    fun normalizeFingerprint(fp: String?): String {
        if (fp == null) return ""
        val out = StringBuilder(fp.length)
        for (ch in fp) {
            // 与 bridge normalizeLanCertFp 的 `[:\s]` 对齐：去冒号与全部空白（含 tab/换行等）
            if (ch == ':' || ch.isWhitespace()) continue
            out.append(if (ch in 'A'..'Z') ch + 32 else ch)
        }
        return out.toString()
    }

    /** 规范形 64 位小写 hex（SHA-256）。 */
    fun isValidLanCertFp(fp: String?): Boolean = HEX64_RE.matches(normalizeFingerprint(fp))

    /** 证书指纹 pin 比对：规范形 64 hex，逐字符累积异或（常数时间近似）；任一非法一律 false。 */
    fun verifyHostFingerprint(pinnedFp: String?, observedFp: String?): Boolean {
        val pin = normalizeFingerprint(pinnedFp)
        val obs = normalizeFingerprint(observedFp)
        if (!HEX64_RE.matches(pin) || !HEX64_RE.matches(obs)) return false
        var acc = 0
        for (i in pin.indices) acc = acc or (pin[i].code xor obs[i].code)
        return acc == 0
    }

    /**
     * TOFU 决策（协调方 决策 1）：
     *  - offer 指纹缺失/非法 → MISSING（fail-closed）；
     *  - 本机 pin 为空（首次）且 offer 合法 → TOFU_LEARN；
     *  - 本机 pin 存在且与 offer 一致 → MATCH；
     *  - 本机 pin 存在但不一致/损坏 → MISMATCH（不静默重学）。
     */
    fun lanCertFpDecision(storedFp: String?, offeredFp: String?): LanCertFpDecision {
        if (!isValidLanCertFp(offeredFp)) return LanCertFpDecision.MISSING
        val storedRaw = storedFp ?: ""
        if (storedRaw.isBlank()) return LanCertFpDecision.TOFU_LEARN
        val stored = normalizeFingerprint(storedRaw)
        if (!HEX64_RE.matches(stored)) return LanCertFpDecision.MISMATCH
        return if (verifyHostFingerprint(stored, normalizeFingerprint(offeredFp))) {
            LanCertFpDecision.MATCH
        } else {
            LanCertFpDecision.MISMATCH
        }
    }

    /** 未指定地址：IPv4 0.0.0.0 / IPv6 ::（数值判断，不依赖文本前缀）。 */
    fun isUnspecifiedAddress(addr: String): Boolean {
        val v4 = parseIpv4(stripBrackets(addr))
        if (v4 != null) return v4[0] == 0 && v4[1] == 0 && v4[2] == 0 && v4[3] == 0
        val v6 = expandIpv6(addr) ?: return false
        return v6.all { it == 0 }
    }

    /** 回环：IPv4 127.0.0.0/8、IPv6 ::1（数值判断，含展开写法）。 */
    fun isLoopbackAddress(addr: String): Boolean {
        val v4 = parseIpv4(stripBrackets(addr))
        if (v4 != null) return v4[0] == 127
        val v6 = expandIpv6(addr) ?: return false
        for (i in 0 until 7) if (v6[i] != 0) return false
        return v6[7] == 1
    }

    /** 链路本地：IPv4 169.254.0.0/16、IPv6 fe80::/10（数值判断）。 */
    fun isLinkLocalAddress(addr: String): Boolean {
        val v4 = parseIpv4(stripBrackets(addr))
        if (v4 != null) return v4[0] == 169 && v4[1] == 254
        val v6 = expandIpv6(addr) ?: return false
        return (v6[0] and 0xFFC0) == 0xFE80
    }

    /** IPv4-mapped IPv6（::ffff:a.b.c.d / ::ffff:xxxx:xxxx，十六进制组形式如 ::ffff:7f00:1）。 */
    fun isIpv4MappedIpv6(addr: String): Boolean {
        val v6 = expandIpv6(addr) ?: return false
        for (i in 0 until 5) if (v6[i] != 0) return false
        return v6[5] == 0xFFFF
    }

    /**
     * URL/候选 host 禁止判定：未指定（0.0.0.0 / ::）、回环、链路本地、IPv4-mapped（任意）
     * 或畸形一律 true。`host` 可带方括号（URL 形式）；候选地址在 validate 中另拒方括号。
     */
    fun isForbiddenHostLiteral(host: String): Boolean {
        val inner = stripBrackets(host)
        val v4 = parseIpv4(inner)
        if (v4 != null) {
            return isUnspecifiedAddress(inner) || isLoopbackAddress(inner) || isLinkLocalAddress(inner)
        }
        val v6 = expandIpv6(inner) ?: return true
        if (v6.all { it == 0 }) return true
        if (isLoopbackAddress(inner) || isLinkLocalAddress(inner)) return true
        if (isIpv4MappedIpv6(inner)) return true
        return false
    }

    private fun stripBrackets(addr: String): String =
        if (addr.startsWith("[") && addr.endsWith("]")) addr.substring(1, addr.length - 1) else addr

    /** 候选单字段校验：合法返回 ""，否则返回原因码（对齐 Harmony 矩阵 + lanCertFp + 地址族/未指定/mapped）。 */
    fun validateLanCandidate(c: LanCandidate?): String {
        if (c == null) return "schema_invalid"
        if (!safeShortText(c.addr, 64)) return "addr_invalid"
        if (c.port < 1 || c.port > 65535) return "port_invalid"
        // 候选地址必须是裸 IP 字面量（URL 才允许 [IPv6] 方括号）
        if (c.addr.contains('[') || c.addr.contains(']')) return "addr_invalid"
        val v4 = parseIpv4(c.addr)
        val v6 = if (v4 == null) expandIpv6(c.addr) else null
        if (v4 == null && v6 == null) return "addr_invalid"
        if (isUnspecifiedAddress(c.addr)) return "addr_unspecified"
        if (isLoopbackAddress(c.addr)) return "addr_loopback"
        if (isLinkLocalAddress(c.addr)) return "addr_linklocal"
        if (v6 != null && isIpv4MappedIpv6(c.addr)) return "addr_mapped"
        if (c.family != "ipv4" && c.family != "ipv6") return "family_invalid"
        if (c.family == "ipv4" && v4 == null) return "addr_family_mismatch"
        if (c.family == "ipv6" && v6 == null) return "addr_family_mismatch"
        if (c.type != CANDIDATE_TYPE_HOST && c.type != CANDIDATE_TYPE_SRFLX) return "type_invalid"
        if (c.gen < 0) return "gen_invalid"
        if (c.ttlMs <= 0 || c.ttlMs > TTL_MAX_MS) return "ttl_invalid"
        if (!safeShortText(c.tokenHint, 128)) return "tokenHint_invalid"
        c.priority?.let { if (it < 0 || it > MAX_U32) return "priority_invalid" }
        c.relatedAddr?.let { if (it.length > 64) return "relatedAddr_invalid" }
        if (c.iceUfrag.isNotEmpty() && !safeShortText(c.iceUfrag, 128)) return "ice_invalid"
        if (c.icePwd.isNotEmpty() && !safeShortText(c.icePwd, 128)) return "ice_invalid"
        if (c.lanCertFp.isBlank()) return "lanCertFp_missing"
        if (!isValidLanCertFp(c.lanCertFp)) return "lanCertFp_invalid"
        return ""
    }

    private fun jsonLong(value: Any?): Long? {
        val raw = (value as? JsonNumber)?.raw ?: return null
        if (!INT_RE.matches(raw)) return null
        return raw.toLongOrNull()
    }

    private fun jsonString(value: Any?): String? = (value as? JsonString)?.value

    /**
     * 解析 relay 下发的 `t:"lan"` 信令帧（lan_offer）。每个候选一帧；未知额外字段忽略；
     * `v` 不强制（对齐 Harmony）；`t` 必须 lan、step 必须 lan_offer；TTL 缺失按 30000；
     * family 缺失按 ipv4；type 缺失按 host；gen/addr/port/tokenHint/lanCertFp 缺失即失败。
     */
    fun parseLanOfferFrame(text: String): LanOfferParseResult {
        val root: JsonObject = try {
            MiniJson.parse(text) as? JsonObject ?: return LanOfferParseResult(false, "frame_json")
        } catch (_: Exception) {
            return LanOfferParseResult(false, "frame_json")
        }
        if (jsonString(root["t"]) != LAN_FRAME_TYPE) return LanOfferParseResult(false, "frame_type")
        if (jsonString(root["step"]) != LAN_STEP_OFFER) return LanOfferParseResult(false, "step_invalid")
        val payload = root["payload"] as? JsonObject
        val candidate: LanCandidate = if (payload == null) {
            LanCandidate(
                addr = "", port = 0, family = "ipv4", type = CANDIDATE_TYPE_HOST, gen = -1,
                ttlMs = TTL_DEFAULT_MS, tokenHint = "", lanCertFp = "",
            )
        } else {
            val addr = jsonString(payload["addr"]) ?: ""
            val port = jsonLong(payload["port"])
            val family = jsonString(payload["family"]) ?: "ipv4"
            val type = jsonString(payload["type"]) ?: CANDIDATE_TYPE_HOST
            val gen = jsonLong(payload["gen"])
            val ttl = if (payload.has("ttlMs")) jsonLong(payload["ttlMs"]) else TTL_DEFAULT_MS
            val tokenHint = jsonString(payload["tokenHint"]) ?: ""
            // 可选字段：出现即需合法形状（类型错误/越界 fail-closed）
            var priority: Long? = null
            if (payload.has("priority")) {
                priority = jsonLong(payload["priority"])
                    ?: return LanOfferParseResult(false, "priority_invalid")
            }
            var relatedAddr: String? = null
            if (payload.has("relatedAddr")) {
                relatedAddr = jsonString(payload["relatedAddr"])
                    ?: return LanOfferParseResult(false, "relatedAddr_invalid")
            }
            val ufrag = when {
                payload.has("ice_ufrag") -> jsonString(payload["ice_ufrag"]) ?: ""
                payload.has("iceUfrag") -> jsonString(payload["iceUfrag"]) ?: ""
                else -> ""
            }
            val pwd = when {
                payload.has("ice_pwd") -> jsonString(payload["ice_pwd"]) ?: ""
                payload.has("icePwd") -> jsonString(payload["icePwd"]) ?: ""
                else -> ""
            }
            val fp = jsonString(payload["lanCertFp"]) ?: ""
            LanCandidate(
                addr = addr,
                port = ((port ?: 0L).coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong())).toInt(),
                family = family,
                type = type,
                gen = gen ?: -1L,
                ttlMs = ttl ?: -1L,
                tokenHint = tokenHint,
                priority = priority,
                relatedAddr = relatedAddr,
                iceUfrag = ufrag,
                icePwd = pwd,
                lanCertFp = normalizeFingerprint(fp),
            )
        }
        // port 超 int 范围或非整数已在上面降级为 0 / Long；相关原因码保持 port_invalid/ttl_invalid。
        if (payload != null && jsonLong(payload["port"]) == null) {
            return LanOfferParseResult(false, if (payload.has("port")) "port_invalid" else "port_invalid")
        }
        if (payload != null && payload.has("ttlMs") && jsonLong(payload["ttlMs"]) == null) {
            return LanOfferParseResult(false, "ttl_invalid")
        }
        val reason = validateLanCandidate(candidate)
        if (reason.isNotEmpty()) return LanOfferParseResult(false, reason)
        return LanOfferParseResult(true, "", candidate)
    }

    // ------------------------------------------------------------------ TTL / gen / 门控

    /** TTL 防回放：收到时刻 + ttl > nowMs 才可用（过期候选不探测）。 */
    fun isLanOfferUsable(candidate: LanCandidate, receivedAtMs: Long, nowMs: Long): Boolean =
        candidate.ttlMs > 0 && candidate.ttlMs <= TTL_MAX_MS && nowMs < receivedAtMs + candidate.ttlMs && nowMs >= receivedAtMs

    /**
     * gen 门控：返回 true 表示接受（gen >= maxGen）。gen < maxGen 丢弃（旧候选回放）；
     * gen > maxGen 由调用方清空旧 gen 队列并更新 maxGen。
     */
    fun acceptGeneration(gen: Long, maxGenSeen: Long): Boolean = gen >= maxGenSeen

    /**
     * 候选前置条件（WiFi/开关/网段）：
     *  - 未配对 / lanDirectEnabled=false → 不尝试；
     *  - 候选非法 / TTL 过期 → 不尝试；
     *  - host → 必须与本机地址同网段（IPv4 默认 /24、IPv6 默认 /64；无本机地址视为不同段）；
     *  - srflx → 需要 srflxEnabled 且调用方允许跨网（M1 allowSrflx=false 不尝试）；
     * 说明：Android 不新增权限、不调用 WiFi 专用 API；本机网卡地址存在且同网段即视为同 LAN 前置条件。
     */
    fun isCandidateEligible(
        candidate: LanCandidate?,
        localAddr: String,
        paired: Boolean,
        lanDirectEnabled: Boolean,
        srflxEnabled: Boolean,
        receivedAtMs: Long,
        nowMs: Long,
        allowSrflx: Boolean = false,
        prefixLen: Int? = null,
    ): Boolean = isCandidateEligible(
        candidate, listOf(localAddr), paired, lanDirectEnabled, srflxEnabled,
        receivedAtMs, nowMs, allowSrflx, prefixLen,
    )

    /**
     * M-04 多网卡：host 候选与本机**任一**有效地址同网段即合格（Wi‑Fi + 蜂窝/VPN 并存时不再只看
     * 单个 selected() 地址，避免枚举顺序导致误判 not_same_subnet）。
     */
    fun isCandidateEligible(
        candidate: LanCandidate?,
        localAddrs: List<String>?,
        paired: Boolean,
        lanDirectEnabled: Boolean,
        srflxEnabled: Boolean,
        receivedAtMs: Long,
        nowMs: Long,
        allowSrflx: Boolean = false,
        prefixLen: Int? = null,
    ): Boolean {
        if (!paired || !lanDirectEnabled) return false
        if (candidate == null) return false
        if (validateLanCandidate(candidate).isNotEmpty()) return false
        if (!isLanOfferUsable(candidate, receivedAtMs, nowMs)) return false
        return when (candidate.type) {
            CANDIDATE_TYPE_HOST -> isSameSubnetAny(localAddrs, candidate.addr, prefixLen)
            CANDIDATE_TYPE_SRFLX -> srflxEnabled && allowSrflx
            else -> false
        }
    }

    /** host 同网段判定：与任一非空本机地址同网段即可；空列表/畸形全部不匹配。 */
    fun isSameSubnetAny(localAddrs: List<String>?, candidateAddr: String, prefixLen: Int? = null): Boolean {
        if (localAddrs == null) return false
        for (addr in localAddrs) {
            if (addr.isEmpty()) continue
            if (isSameSubnet(addr, candidateAddr, prefixLen)) return true
        }
        return false
    }

    /** 候选到直连 URL（IPv6 加方括号），并再次经独立 URL 规则校验；非法返回 null。 */
    fun candidateUrl(candidate: LanCandidate): String? {
        val host = if (candidate.addr.contains(':')) "[" + candidate.addr + "]" else candidate.addr
        val url = "wss://$host:${candidate.port}"
        return if (LanUrlPolicy.isLanDirectUrl(url)) url else null
    }

    // ------------------------------------------------------------------ 同网段判定

    private fun parseIpv4(addr: String): IntArray? {
        val parts = addr.split('.')
        if (parts.size != 4) return null
        val out = IntArray(4)
        for (i in 0 until 4) {
            val p = parts[i]
            if (p.isEmpty() || p.length > 3) return null
            for (ch in p) if (ch < '0' || ch > '9') return null
            val v = p.toIntOrNull() ?: return null
            if (v > 255) return null
            if (p.length > 1 && p[0] == '0') return null
            out[i] = v
        }
        return out
    }

    private fun expandIpv6(addr: String): IntArray? {
        var a = addr
        if (a.startsWith("[") && a.endsWith("]")) a = a.substring(1, a.length - 1)
        a = a.lowercase()
        if (a.contains('%') || a.contains(":::")) return null
        val dbl = a.indexOf("::")
        if (dbl >= 0 && a.indexOf("::", dbl + 2) >= 0) return null
        val headText = if (dbl >= 0) a.substring(0, dbl) else a
        val tailText = if (dbl >= 0) a.substring(dbl + 2) else ""
        fun parse(text: String): List<Int>? {
            if (text.isEmpty()) return emptyList()
            val groups = text.split(':')
            val out = ArrayList<Int>(groups.size)
            for (g in groups) {
                if (g.isEmpty() || g.length > 4) return null
                for (ch in g) if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) return null
                out.add(g.toInt(16))
            }
            return out
        }
        val head = parse(headText) ?: return null
        val tail = parse(tailText) ?: return null
        val missing = if (dbl >= 0) 8 - head.size - tail.size else 0
        if (dbl >= 0 && missing < 1) return null
        val all = ArrayList<Int>(8)
        all.addAll(head)
        repeat(if (dbl >= 0) missing else 0) { all.add(0) }
        all.addAll(tail)
        if (all.size != 8) return null
        return all.toIntArray()
    }

    /**
     * 同网段判定：IPv4 默认 /24，IPv6 默认 /64（可传 prefixLen 覆盖）。
     * Android 按实际前缀位严格比较（比 Harmony 仅整字节/整组更严格，安全不降级）；
     * 畸形地址/地址族混比一律 false（保守落 relay）。
     */
    fun isSameSubnet(localAddr: String, candidateAddr: String, prefixLen: Int? = null): Boolean {
        val v4a = parseIpv4(localAddr)
        val v4b = parseIpv4(candidateAddr)
        if (v4a != null && v4b != null) {
            val prefix = prefixLen ?: 24
            if (prefix < 0 || prefix > 32) return false
            val fullBytes = prefix / 8
            for (i in 0 until fullBytes) if (v4a[i] != v4b[i]) return false
            val rem = prefix % 8
            if (rem > 0) {
                val mask = (0xFF shl (8 - rem)) and 0xFF
                if ((v4a[fullBytes] and mask) != (v4b[fullBytes] and mask)) return false
            }
            return true
        }
        val v6a = expandIpv6(localAddr)
        val v6b = expandIpv6(candidateAddr)
        if (v6a != null && v6b != null) {
            val prefix = prefixLen ?: 64
            if (prefix < 0 || prefix > 128) return false
            val fullGroups = prefix / 16
            for (i in 0 until fullGroups) if (v6a[i] != v6b[i]) return false
            val rem = prefix % 16
            if (rem > 0) {
                val mask = (0xFFFF shl (16 - rem)) and 0xFFFF
                if ((v6a[fullGroups] and mask) != (v6b[fullGroups] and mask)) return false
            }
            return true
        }
        return false
    }

    // ------------------------------------------------------------------ 优先级

    fun defaultCandidatePriority(type: String): Long = when (type) {
        CANDIDATE_TYPE_RELAY -> PRIORITY_DEFAULT_RELAY
        CANDIDATE_TYPE_SRFLX -> PRIORITY_DEFAULT_SRFLX
        else -> PRIORITY_DEFAULT_HOST
    }

    /** relay 类型恒最低；显式 priority（0..u32）有效，否则按类型兜底。 */
    fun candidateEffectivePriority(candidate: LanCandidate): Long {
        if (candidate.type == CANDIDATE_TYPE_RELAY) return PRIORITY_DEFAULT_RELAY
        val p = candidate.priority
        if (p != null && p >= 0) return minOf(p, MAX_U32)
        return defaultCandidatePriority(candidate.type)
    }

    /** 按有效优先级降序稳定排序（不 mutate 入参；同值 relay 钉尾，其余保持原序）。 */
    fun sortByCandidatePriority(candidates: List<LanCandidate>?): List<LanCandidate> {
        if (candidates == null) return emptyList()
        val out = candidates.filterNotNull().toMutableList()
        for (i in 1 until out.size) {
            val cur = out[i]
            var j = i - 1
            while (j >= 0 && precedes(cur, out[j])) {
                out[j + 1] = out[j]
                j--
            }
            out[j + 1] = cur
        }
        return out
    }

    private fun precedes(a: LanCandidate, b: LanCandidate): Boolean {
        val pa = candidateEffectivePriority(a)
        val pb = candidateEffectivePriority(b)
        if (pa != pb) return pa > pb
        val aRelay = a.type == CANDIDATE_TYPE_RELAY
        val bRelay = b.type == CANDIDATE_TYPE_RELAY
        if (aRelay != bRelay) return !aRelay
        return false
    }

    // ------------------------------------------------------------------ 状态机 / 终态

    fun isKnownTransportState(state: String): Boolean =
        state == STATE_DIRECT_LAN || state == STATE_DIRECT_REMOTE || state == STATE_RELAY

    fun nextTransportStateOnProbeFail(state: String, consecutiveFailures: Int): String =
        if (consecutiveFailures >= PROBE_FAIL_LIMIT) STATE_RELAY else state

    /**
     * 探测成功的迟滞迁移：目标态由候选类型决定（host→direct-lan，srflx→direct-remote）。
     * 已在其它直连态保持（跨态不直切）；RELAY 态需连续 2 次成功。
     */
    fun nextTransportStateOnProbeOk(state: String, consecutiveOk: Int, candidateType: String? = null): String {
        val type = if (candidateType.isNullOrEmpty()) CANDIDATE_TYPE_HOST else candidateType
        val target = if (type == CANDIDATE_TYPE_SRFLX) STATE_DIRECT_REMOTE else STATE_DIRECT_LAN
        if (state == target) return state
        if (state == STATE_DIRECT_LAN || state == STATE_DIRECT_REMOTE) return state
        return if (consecutiveOk >= PROBE_RECOVERY_OK_LIMIT) target else state
    }

    fun isDirectTransport(state: String): Boolean =
        state == STATE_DIRECT_LAN || state == STATE_DIRECT_REMOTE

    /** 终态关闭码/错误码与 [RelayLogic] 同表（单测锁定逐值相等）。 */
    fun isTerminalDirectCloseCode(code: Int): Boolean = code == 1008 || code == 4000 || code == 4001

    fun isTerminalDirectErrorCode(code: String): Boolean =
        code == "unauthenticated" || code == "forbidden" || code == "conflict"

    /** 非终态关闭才允许回退 relay；终态停止一切自动重连/迁移。 */
    fun shouldFallbackToRelayOnClose(code: Int, lastErrorCode: String): Boolean {
        if (isTerminalDirectCloseCode(code) || isTerminalDirectErrorCode(lastErrorCode)) return false
        return true
    }

    // ------------------------------------------------------------------ 状态标签 / 本机地址 / 开关

    const val TRANSPORT_KIND_LAN = "lan"
    const val TRANSPORT_KIND_REMOTE = "remote"
    const val TRANSPORT_KIND_RELAY = "relay"

    /**
     * 状态行传输标签：仅 green + directEstablished + direct-lan/direct-remote 显示直连；
     * 其余（relay 态、直连未建、直连刚断）→ relay（中继连接）。
     */
    fun transportKind(connectionStatus: String, lanDirectEstablished: Boolean, transport: String): String {
        if (connectionStatus == "green" && lanDirectEstablished) {
            if (transport == STATE_DIRECT_LAN) return TRANSPORT_KIND_LAN
            if (transport == STATE_DIRECT_REMOTE) return TRANSPORT_KIND_REMOTE
        }
        return TRANSPORT_KIND_RELAY
    }

    /** 未配对/未连接（disconnected/connecting/offline/error）不显示传输标签。 */
    fun shouldShowTransportTag(paired: Boolean, connection: String): Boolean =
        paired && (connection == "authenticated" || connection == "open" || connection == "reconnecting")

    /** 0.2.5 徽标口径：只有 green + directEstablished 才点亮直连。 */
    fun lanDirectBadgeVisible(connectionStatus: String, lanDirectEstablished: Boolean): Boolean =
        connectionStatus == "green" && lanDirectEstablished

    /** 开关归一：仅显式 false 关闭；缺省/非布尔默认开。 */
    fun normalizeLanDirectEnabled(value: Boolean?): Boolean = value != false
    fun normalizeSrflxEnabled(value: Boolean?): Boolean = value != false

    /**
     * 本机地址挑选：排除回环/链路本地/空串/畸形；IPv4 优先，取最后一个 IPv4；
     * IPv6 取第一个非临时地址（非 fe80/::1）；全不可用返回 ""。
     */
    fun pickLanLocalAddr(addresses: List<String>?): String {
        if (addresses == null) return ""
        var bestV4 = ""
        var bestV6 = ""
        for (raw in addresses) {
            if (raw.isEmpty()) continue
            val a = raw.substringBefore('%')
            val v4 = parseIpv4(a)
            if (v4 != null) {
                if (isUnspecifiedAddress(a) || isLoopbackAddress(a) || isLinkLocalAddress(a)) continue
                bestV4 = a
                continue
            }
            val v6 = expandIpv6(a)
            if (v6 != null) {
                if (isUnspecifiedAddress(a) || isLoopbackAddress(a) || isLinkLocalAddress(a) || isIpv4MappedIpv6(a)) continue
                if (bestV6.isEmpty()) bestV6 = a
            }
        }
        return if (bestV4.isNotEmpty()) bestV4 else bestV6
    }

    // ------------------------------------------------------------------ RTT（决策 7 常量；M2 使用）

    /** EWMA 更新：首个样本直接作为初值；后续 prev*(1-α)+sample*α。 */
    fun nextRttEwma(prevMs: Double?, sampleMs: Double, alpha: Double = RTT_EWMA_ALPHA): Double? {
        if (sampleMs < 0 || sampleMs.isNaN() || sampleMs.isInfinite()) return prevMs
        if (prevMs == null || prevMs.isNaN() || prevMs.isInfinite()) return sampleMs
        val a = alpha.coerceIn(0.0, 1.0)
        return prevMs * (1.0 - a) + sampleMs * a
    }
}
