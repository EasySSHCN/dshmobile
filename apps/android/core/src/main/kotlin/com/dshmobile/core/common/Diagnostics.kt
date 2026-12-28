package com.dshmobile.core.common

/**
 * 脱敏诊断的纯逻辑（Android 直连 P0 · M3，2026-12-25）。
 *
 * 口径与 Harmony `entry/src/main/ets/common/Diagnostics.ets` 对齐：
 *  - 一行诊断只含固定五字段 `{ts,event,result,bytes,durationMs}`（字段顺序固定，便于日志解析）；
 *  - 不接收也不输出 token、配对秘密、证书/指纹原值、设备标识、会话正文、转写原文、完整 IP/端口；
 *  - event/result 只接受短安全词（1..32 字符 `[A-Za-z0-9_.:-]`），其余统一替换为 `invalid`，
 *    防止调用方误把任意文本（例如 relay token / 错误响应体）当 event/result 传入；
 *  - 事件名另受 [ALLOWED_EVENTS] 白名单限制：sink 侧未知事件直接丢弃（不落盘/不进环）。
 *
 * 与 Harmony 的附加（Android 侧更严）：
 *  - `DeviceClient` 的 前期裁定 重放诊断以 `sent=N skipped=M` 给出 → [normalizeDiagResult] 归一为 `sent_N_skipped_M`；
 *  - RTT 分桶 `<50ms` / `>500ms` → `lt50ms` / `gt500ms`（结果词只收小写安全字符，不含 `<`/`>`）；
 *  - sink 结果词不允许 `.`/`:`/大写混合串（IPv4/IPv6、URL、base64url 设备标识、relay token 等误传一律 `invalid`）；
 *  - `safeDiagToken` 仍与 Harmony 同语义（字符集含大写与 `.:`），仅用于通用词校验；诊断行实际走 [normalizeDiagResult]。
 */
object Diagnostics {
    /** 单个安全词最大长度（与 Harmony DIAG_SAFE_TOKEN_MAX 一致）。 */
    const val SAFE_TOKEN_MAX: Int = 32

    /** 诊断事件环/文件的默认容量（条）。 */
    const val RING_CAPACITY: Int = 200

    /** 诊断行最大字符数（防异常长行；固定字段的最坏情况远小于此值）。 */
    const val LINE_MAX_CHARS: Int = 256

    private val SAFE_TOKEN_REGEX = Regex("^[A-Za-z0-9_.:-]{1,$SAFE_TOKEN_MAX}$")

    /**
     * sink 结果词的更严规则（Android 侧加固）：仅小写字母/数字/下划线/连字符，
     * 外加既有代码里的 `lanCertFp_*` 结果码（含大写 C/F）。不允许 `.`/`:`/大写混合串/长串，
     * 因此 IPv4/IPv6、URL、base64url 设备标识（混合大小写）、43 字符 relay token、64 hex 证书指纹
     * 即使被调用方误传为 result，也只会得到 `invalid`。
     */
    private val SAFE_RESULT_REGEX = Regex("^(?:[a-z0-9_-]{1,$SAFE_TOKEN_MAX}|lanCertFp_[a-z0-9_]{1,24})$")

    /** 前期裁定 重放结果 `sent=<n> skipped=<m>`（仅计数）。 */
    private val REPLAY_RESULT_REGEX = Regex("^sent=(\\d{1,6}) skipped=(\\d{1,6})$")

    /**
     * 允许写入诊断 sink 的固定事件名（DeviceClient / RelayClient / LanTransportManager / LanDirectClient）。
     * 新增事件必须先在此登记（同时补测试），否则 sink 丢弃。
     */
    val ALLOWED_EVENTS: Set<String> = setOf(
        // relay / device / handshake / rpc（DeviceClient 统一前缀 relay_）
        "relay_auth_send",
        "relay_pair_send",
        "relay_ws_error",
        "relay_ws_close",
        "relay_auth_recv",
        "relay_relay_error",
        "relay_send",
        "relay_link",
        "relay_reconnect",
        "frame",
        "handshake",
        "rpc",
        // LAN / 跨网直连（M1/M2 发出的固定锚点）
        "lan_send",
        "lan_transport",
        "lan_terminal",
        "lan_replay",
        "lan_reject",
        "lan_cert",
        "lan_offer",
        "lan_probe",
        "lan_direct",
        "lan_rtt",
        "lan_switch",
        "lan_fallback",
    )

    /** 安全词归一：非法/空/超长/含非白名单字符 → `invalid`（与 Harmony safeDiagToken 同语义）。 */
    fun safeDiagToken(value: String?): String {
        if (value.isNullOrEmpty() || value.length > SAFE_TOKEN_MAX) return "invalid"
        return if (SAFE_TOKEN_REGEX.matches(value)) value else "invalid"
    }

    /** 事件名是否在固定白名单内（sink 用；不在白名单的事件直接丢弃）。 */
    fun isAllowedEvent(event: String?): Boolean = event != null && event in ALLOWED_EVENTS

    /**
     * 结果词归一（sink 落盘/入环口径）：
     *  - `sent=N skipped=M`（前期裁定 重放计数）→ `sent_N_skipped_M`；
     *  - RTT 分桶 `<50ms` / `>500ms` → 安全 token `lt50ms` / `gt500ms`（`50-150ms`/`150-500ms` 原样）；
     *  - 其余必须匹配 [SAFE_RESULT_REGEX]（小写安全词或既有 `lanCertFp_*` 结果码），否则 `invalid`。
     */
    fun normalizeDiagResult(raw: String?): String {
        val value = raw ?: return "invalid"
        if (value.isEmpty() || value.length > SAFE_TOKEN_MAX) return "invalid"
        val m = REPLAY_RESULT_REGEX.matchEntire(value)
        if (m != null) return "sent_${m.groupValues[1]}_skipped_${m.groupValues[2]}"
        if (value == "<50ms") return "lt50ms"
        if (value == ">500ms") return "gt500ms"
        return if (SAFE_RESULT_REGEX.matches(value)) value else "invalid"
    }

    private fun clampBytes(bytes: Int): Int = if (bytes > 0) bytes else 0

    private fun clampDuration(durationMs: Long): Long = if (durationMs > 0L) durationMs else 0L

    private fun safeTs(nowMs: Long): Long = if (nowMs > 0L) nowMs else 0L

    /**
     * 构造一行脱敏诊断 JSON（字段顺序固定 `ts,event,result,bytes,durationMs`；与 Harmony buildDiagLine 同形）。
     * 注意：本函数按 Harmony 语义对非法 event/result 替换为 `invalid`；sink 落盘前用 [encodeLine] 先做事件白名单。
     */
    fun buildDiagLine(event: String?, result: String?, bytes: Int, durationMs: Long, nowMs: Long): String =
        "{\"ts\":${safeTs(nowMs)},\"event\":\"${safeDiagToken(event)}\"," +
            "\"result\":\"${normalizeDiagResult(result)}\",\"bytes\":${clampBytes(bytes)}," +
            "\"durationMs\":${clampDuration(durationMs)}}"

    /**
     * sink 落盘/入环用：事件不在 [ALLOWED_EVENTS] 时返回 null（丢弃）；否则返回固定字段的安全行。
     * 行内只含白名单字符与数字，无需 JSON 转义，也不会含换行/控制字符。
     */
    fun encodeLine(event: String?, result: String?, bytes: Int, durationMs: Long, nowMs: Long): String? {
        if (!isAllowedEvent(event)) return null
        return buildDiagLine(event, result, bytes, durationMs, nowMs)
    }
}
