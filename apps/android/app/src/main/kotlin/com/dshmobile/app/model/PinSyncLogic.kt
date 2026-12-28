package com.dshmobile.app.model

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonBoolean
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject

/**
 * 置顶联动同步元数据（本机每端一份；DataStore 键 session_pin_sync_v1）。
 * 不变量：failedLocalPinIds 非空时 migrated 必为 false；列表均去重保序、合法 sessionId、≤1000。
 */
data class PinSyncMeta(
    val v: Int = 1,
    val hostCapable: Boolean = false,
    val migrated: Boolean = false,
    val failedLocalPinIds: List<String> = emptyList(),
    val pendingUnpin: List<String> = emptyList(),
)

/**
 * 置顶联动纯逻辑：元数据解析/序列化、Host 集镜像、迁移候选、失败∪Host 合并、pendingUnpin 与 prune 保 pinned。
 * 无 Android/网络/存储依赖，JVM 单测直接覆盖。
 */
object PinSyncLogic {
    const val FORMAT_VERSION = 1
    const val KEY_SESSION_PIN_SYNC_V1 = "session_pin_sync_v1"
    const val MAX_HOST_PINS = 1000
    private val SESSION_ID = Regex("^[A-Za-z0-9_.:-]{1,128}$")

    fun emptyMeta(): PinSyncMeta = PinSyncMeta()

    fun isValidSessionId(id: String): Boolean = SESSION_ID.matches(id)

    /** 去重保序、丢弃非法项、≤1000（存储/内部用；wire 解析另做严格拒绝）。 */
    fun sanitizeIds(raw: List<String>): List<String> {
        val out = LinkedHashSet<String>()
        for (id in raw) {
            if (!isValidSessionId(id)) continue
            out.add(id)
            if (out.size >= MAX_HOST_PINS) break
        }
        return out.toList()
    }

    /** 容错解析：非 JSON / v!=1 / 字段类型错误 → 对应字段回退；结果归一化并强制不变量。 */
    fun parseMeta(raw: String?): PinSyncMeta {
        if (raw.isNullOrBlank()) return emptyMeta()
        val root = try {
            MiniJson.parse(raw) as? JsonObject ?: return emptyMeta()
        } catch (_: Exception) {
            return emptyMeta()
        }
        val version = (root["v"] as? JsonNumber)?.raw?.toLongOrNull()
        if (version != FORMAT_VERSION.toLong()) return emptyMeta()
        val hostCapable = (root["hostCapable"] as? JsonBoolean)?.value ?: false
        val migratedRaw = (root["migrated"] as? JsonBoolean)?.value ?: false
        val failed = stringList(root["failedLocalPinIds"])
        val pending = stringList(root["pendingUnpin"])
        return normalizeMeta(
            PinSyncMeta(
                v = FORMAT_VERSION,
                hostCapable = hostCapable,
                migrated = migratedRaw,
                failedLocalPinIds = failed,
                pendingUnpin = pending,
            ),
        )
    }

    fun serializeMeta(meta: PinSyncMeta): String {
        val norm = normalizeMeta(meta)
        val obj = jsonObject {
            put("v", FORMAT_VERSION)
            put("hostCapable", norm.hostCapable)
            put("migrated", norm.migrated)
            put("failedLocalPinIds", JsonArray(norm.failedLocalPinIds.map { JsonString(it) }))
            put("pendingUnpin", JsonArray(norm.pendingUnpin.map { JsonString(it) }))
        }
        return MiniJson.stringify(obj)
    }

    fun normalizeMeta(meta: PinSyncMeta): PinSyncMeta {
        val failed = sanitizeIds(meta.failedLocalPinIds)
        val pending = sanitizeIds(meta.pendingUnpin)
        return PinSyncMeta(
            v = FORMAT_VERSION,
            hostCapable = meta.hostCapable,
            migrated = meta.migrated && failed.isEmpty(),
            failedLocalPinIds = failed,
            pendingUnpin = pending,
        )
    }

    /** 仅由 session.pinSet 探测结果决定：invalid_argument（不限 message）→ 能力不可用。 */
    fun isPinSetCapabilityUnavailable(code: String): Boolean = code == "invalid_argument"

    /** Host 模式下 pin/unpin 的 invalid_argument archived 是业务错误，不切模式。 */
    fun isArchivedBusinessError(code: String, message: String): Boolean =
        code == "invalid_argument" && message == "archived"

    /**
     * Host 完整集镜像：pinned/pinnedOrder = Host 顺序；保留既有 pinnedAt，新项按 Host 顺序递减生成；
     * normalOrders 原样保留。
     */
    fun hostMirror(order: SessionOrderState, hostIds: List<String>, nowMs: Long): SessionOrderState {
        val ids = sanitizeIds(hostIds)
        val existing = order.pinned.associate { it.sessionId to it.pinnedAt }
        val pinned = ids.mapIndexed { i, id ->
            SessionPin(id, existing[id] ?: (nowMs - i))
        }
        return order.copy(pinned = pinned, pinnedOrder = ids)
    }

    /** 迁移/部分失败缓存：失败项按本地顺序优先在前，Host 中其余按 Host 顺序在后。 */
    fun mergeFailedAndHost(
        order: SessionOrderState,
        failedIds: List<String>,
        hostIds: List<String>,
        nowMs: Long,
    ): SessionOrderState {
        val failed = sanitizeIds(failedIds)
        val host = sanitizeIds(hostIds)
        val failedSet = failed.toHashSet()
        val localOrder = SessionOrderLogic.effectivePinnedIds(order)
        val orderedFailed = LinkedHashSet<String>()
        for (id in localOrder) if (id in failedSet) orderedFailed.add(id)
        for (id in failed) orderedFailed.add(id)
        val ids = LinkedHashSet<String>()
        for (id in orderedFailed) ids.add(id)
        for (id in host) if (id !in failedSet) ids.add(id)
        return hostMirror(order, ids.toList(), nowMs)
    }

    /**
     * 迁移候选（保持本地顺序，最近钉住在前）：
     * 本地 pinnedOrder 中 Host 未含项 ∪ failedLocalPinIds；后续按逆序（从底到顶）逐项 pin。
     */
    fun migrationCandidates(localOrder: List<String>, hostIds: List<String>, failedIds: List<String>): List<String> {
        val host = hostIds.toHashSet()
        val failed = sanitizeIds(failedIds).toHashSet()
        val out = LinkedHashSet<String>()
        for (id in localOrder) {
            if (!isValidSessionId(id)) continue
            if (id !in host || id in failed) out.add(id)
            if (out.size >= MAX_HOST_PINS) break
        }
        for (id in failed) {
            if (out.size >= MAX_HOST_PINS) break
            if (id !in host || id in failed) out.add(id)
        }
        return out.toList()
    }

    fun addPendingUnpin(meta: PinSyncMeta, sessionId: String): PinSyncMeta {
        if (!isValidSessionId(sessionId) || meta.pendingUnpin.contains(sessionId)) return normalizeMeta(meta)
        val next = (meta.pendingUnpin + sessionId).take(MAX_HOST_PINS)
        return normalizeMeta(meta.copy(pendingUnpin = next))
    }

    fun removePendingUnpin(meta: PinSyncMeta, sessionId: String): PinSyncMeta {
        if (!meta.pendingUnpin.contains(sessionId)) return normalizeMeta(meta)
        return normalizeMeta(meta.copy(pendingUnpin = meta.pendingUnpin.filter { it != sessionId }))
    }

    /** Host 模式 prune：只清理 normalOrders，绝不按当前已知会话 id 删除 pinned 镜像。 */
    fun pruneNormalOrdersKeepingPinned(state: SessionOrderState, knownIds: Set<String>): SessionOrderState {
        val known = knownIds.filter { it.isNotEmpty() }.toHashSet()
        val normals = LinkedHashMap<String, List<String>>()
        for ((key, ids) in state.normalOrders) {
            val filtered = ids.filter { it in known }.distinct()
            if (filtered.isNotEmpty()) normals[key] = filtered
        }
        return state.copy(normalOrders = normals)
    }

    /** 仅清理普通顺序（Host 隐藏/显式 unpin 失败时保留 pinned 镜像）。 */
    fun removeFromNormalOrders(state: SessionOrderState, sessionId: String): SessionOrderState {
        if (sessionId.isEmpty()) return state
        val normals = LinkedHashMap<String, List<String>>()
        for ((key, ids) in state.normalOrders) {
            val filtered = ids.filter { it != sessionId }
            if (filtered.isNotEmpty()) normals[key] = filtered
        }
        return state.copy(normalOrders = normals)
    }

    private fun stringList(value: Any?): List<String> {
        val arr = value as? JsonArray ?: return emptyList()
        return arr.items.mapNotNull { (it as? JsonString)?.value }
    }
}
