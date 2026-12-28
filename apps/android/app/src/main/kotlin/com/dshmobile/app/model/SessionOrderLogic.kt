package com.dshmobile.app.model

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject

/**
 * 会话列表排序/置顶纯逻辑（2026-12-24 设计记录 §3；无 UI/存储/网络依赖，JVM 可测）。
 * 持久化格式 v1（DataStore 字符串键 session_pin_order_v1；与 Harmony sessionPinOrderV1 同格式）：
 * {"v":1,"pinned":[{"sessionId":"s1","pinnedAt":1766500000000}],"pinnedOrder":["s1"],"normalOrders":{"id:ws-1":["s3"]}}
 */
data class SessionPin(val sessionId: String, val pinnedAt: Long)

data class SessionOrderState(
    val v: Int = 1,
    val pinned: List<SessionPin> = emptyList(),
    val pinnedOrder: List<String> = emptyList(),
    val normalOrders: Map<String, List<String>> = emptyMap(),
)

object SessionOrderLogic {
    const val FORMAT_VERSION = 1
    const val KEY_SESSION_PIN_ORDER_V1 = "session_pin_order_v1"
    const val MAX_ID_LENGTH = 256
    /** 与 Host session.pinSet 上限一致（≤1000）；Host 模式本地置顶为完整镜像。 */
    const val MAX_PINNED = 1000
    const val MAX_ORDER_LIST = 2000
    /** 完整容纳 1000 个 ≤128 字符的 Host sessionId（pinned + pinnedOrder），并保留普通顺序余量。 */
    const val MAX_JSON_BYTES = 512 * 1024

    fun emptyOrderState(): SessionOrderState = SessionOrderState()

    fun isPinned(state: SessionOrderState, sessionId: String): Boolean =
        sessionId.isNotEmpty() && state.pinned.any { it.sessionId == sessionId }

    /** 置顶：未置顶 → pinned 头插（pinnedAt=nowMs）、pinnedOrder 头插；已置顶 → 原样返回（不更新时间/顺序）。 */
    fun pinSession(state: SessionOrderState, sessionId: String, nowMs: Long): SessionOrderState {
        val id = cleanId(sessionId) ?: return state
        if (isPinned(state, id)) return state
        val pinned = (listOf(SessionPin(id, nowMs)) + state.pinned).take(MAX_PINNED)
        val retained = pinned.map { it.sessionId }.toHashSet()
        val pinnedOrder = (listOf(id) + state.pinnedOrder)
            .filter { it in retained }
            .distinct()
            .take(MAX_ORDER_LIST)
        return state.copy(pinned = pinned, pinnedOrder = pinnedOrder)
    }

    /**
     * 取消置顶：移出 pinned/pinnedOrder；回到 groupKey 组普通顺序：
     * 记录中已有该 id → 保持原位；否则头插该组（组内顶部）。未置顶调用 → 原样返回。
     */
    fun unpinSession(state: SessionOrderState, sessionId: String, groupKey: String): SessionOrderState {
        val id = cleanId(sessionId) ?: return state
        if (!isPinned(state, id)) return state
        val pinned = state.pinned.filter { it.sessionId != id }
        val pinnedOrder = state.pinnedOrder.filter { it != id }
        var normals = state.normalOrders
        if (groupKey.isNotBlank()) {
            val cur = normals[groupKey].orEmpty()
            if (id !in cur) {
                val next = (listOf(id) + cur).distinct().take(MAX_ORDER_LIST)
                normals = LinkedHashMap(normals).apply { put(groupKey, next) }
            }
        }
        return state.copy(pinned = pinned, pinnedOrder = pinnedOrder, normalOrders = normals)
    }

    /** 置顶区重排：orderedIds 必须为当前 pinned 集合的完整合法排列；非法（未知 id/重复/缺项）→ 原样返回。 */
    fun reorderPinned(state: SessionOrderState, orderedIds: List<String>): SessionOrderState {
        val current = state.pinned.map { it.sessionId }.toSet()
        if (!isCompletePermutation(orderedIds, current)) return state
        return state.copy(pinnedOrder = orderedIds.toList())
    }

    /** 普通组重排：orderedIds 必须为 normalOrders[groupKey] 的完整合法排列；非法 → 原样返回。 */
    fun reorderNormal(state: SessionOrderState, groupKey: String, orderedIds: List<String>): SessionOrderState {
        val current = state.normalOrders[groupKey] ?: return state
        if (!isCompletePermutation(orderedIds, current.toSet())) return state
        return state.copy(
            normalOrders = LinkedHashMap(state.normalOrders).apply { put(groupKey, orderedIds.toList()) },
        )
    }

    /** 删除（本机隐藏）清理：从 pinned/pinnedOrder/所有 normalOrders 中移除该 id；空列表键一并移除。 */
    fun removeSessionFromOrder(state: SessionOrderState, sessionId: String): SessionOrderState {
        if (sessionId.isEmpty()) return state
        val pinned = state.pinned.filter { it.sessionId != sessionId }
        val pinnedOrder = state.pinnedOrder.filter { it != sessionId }
        val normals = LinkedHashMap<String, List<String>>()
        for ((key, ids) in state.normalOrders) {
            val filtered = ids.filter { it != sessionId }
            if (filtered.isNotEmpty()) normals[key] = filtered
        }
        return state.copy(pinned = pinned, pinnedOrder = pinnedOrder, normalOrders = normals)
    }

    /** 完整列表加载后的清理：仅保留 knownIds 中存在的记录（pinned/pinnedOrder/normalOrders 同步过滤）。 */
    fun pruneOrderState(state: SessionOrderState, knownIds: Set<String>): SessionOrderState {
        val known = knownIds.filter { cleanId(it) != null }.toHashSet()
        val pinned = state.pinned.filter { it.sessionId in known }
        val pinnedSet = pinned.map { it.sessionId }.toHashSet()
        val pinnedOrder = state.pinnedOrder.filter { it in pinnedSet }.distinct()
        val normals = LinkedHashMap<String, List<String>>()
        for ((key, ids) in state.normalOrders) {
            val filtered = ids.filter { it in known }.distinct()
            if (filtered.isNotEmpty()) normals[key] = filtered
        }
        return state.copy(pinned = pinned, pinnedOrder = pinnedOrder, normalOrders = normals)
    }

    /** 渲染顺序：pinnedOrder 中仍置顶的 id（保序）→ 其余置顶 id 按 pinnedAt 降序（稳定）。 */
    fun effectivePinnedIds(state: SessionOrderState): List<String> {
        val pinnedIds = state.pinned.map { it.sessionId }.toHashSet()
        val out = LinkedHashSet<String>()
        for (id in state.pinnedOrder) if (id in pinnedIds) out.add(id)
        val rest = state.pinned.filter { it.sessionId !in out }.sortedByDescending { it.pinnedAt }
        for (p in rest) out.add(p.sessionId)
        return out.toList()
    }

    /**
     * 组内渲染顺序：normalOrders[groupKey] 中存在于该组的 id（保序）→ 其余按 gateway/默认顺序。
     * gatewayOrderIds 为该组当前网关顺序的 id 列表（去重后返回完整排列）。
     */
    fun effectiveGroupIds(state: SessionOrderState, groupKey: String, gatewayOrderIds: List<String>): List<String> {
        val gatewaySet = gatewayOrderIds.toHashSet()
        val out = LinkedHashSet<String>()
        for (id in state.normalOrders[groupKey].orEmpty()) if (id in gatewaySet) out.add(id)
        for (id in gatewayOrderIds) out.add(id)
        return out.toList()
    }

    /**
     * 可见子集重排（搜索/折叠/分页）：把 newVisibleOrder 依次填回 currentFullOrder 中 visibleIds 所占的位置（升序一一对应）；
     * currentFullOrder 中不存在的 newVisibleOrder 项按新顺序追加到尾部；不在 visibleIds 中的条目位置不动。
     * 校验 newVisibleOrder 是 visibleIds 的排列，否则返回原序。
     */
    fun applyLocalReorder(currentFullOrder: List<String>, visibleIds: List<String>, newVisibleOrder: List<String>): List<String> {
        val visibleSet = visibleIds.toHashSet()
        val validPermutation = visibleIds.size == visibleSet.size &&
            newVisibleOrder.size == visibleIds.size &&
            newVisibleOrder.toHashSet() == visibleSet
        if (!validPermutation) return currentFullOrder.toList()
        val currentSet = currentFullOrder.toHashSet()
        val replacements = newVisibleOrder.filter { it in currentSet }
        val missing = newVisibleOrder.filter { it !in currentSet }
        val result = currentFullOrder.toMutableList()
        val positions = currentFullOrder.indices.filter { currentFullOrder[it] in visibleSet }
        val count = minOf(positions.size, replacements.size)
        for (i in 0 until count) result[positions[i]] = replacements[i]
        val out = result.toMutableList()
        out.addAll(missing)
        if (replacements.size > count) out.addAll(replacements.subList(count, replacements.size))
        return out
    }

    /** 序列化（归一化 + 上限；超限丢弃尾部项，保证结果 ≤MAX_JSON_BYTES）。 */
    fun serializeOrderState(state: SessionOrderState): String {
        var norm = normalize(state)
        var json = toJson(norm)
        while (json.toByteArray(Charsets.UTF_8).size > MAX_JSON_BYTES) {
            norm = dropTail(norm) ?: break
            json = toJson(norm)
        }
        return json
    }

    /** 容错解析：非法 JSON / 版本不符 / 字段类型不对 → 逐字段安全回退为空，不崩溃；结果已归一化。 */
    fun parseOrderState(raw: String?): SessionOrderState {
        val empty = emptyOrderState()
        if (raw.isNullOrBlank()) return empty
        val root = try {
            MiniJson.parse(raw) as? JsonObject ?: return empty
        } catch (_: Exception) {
            return empty
        }
        val version = (root["v"] as? JsonNumber)?.raw?.toLongOrNull()
        if (version != FORMAT_VERSION.toLong()) return empty
        val pinned = ArrayList<SessionPin>()
        (root["pinned"] as? JsonArray)?.items?.forEach { item ->
            val o = item as? JsonObject ?: return@forEach
            val id = (o["sessionId"] as? JsonString)?.value
            val at = (o["pinnedAt"] as? JsonNumber)?.raw?.toLongOrNull()
            if (id != null && at != null) pinned.add(SessionPin(id, at))
        }
        val pinnedOrder = (root["pinnedOrder"] as? JsonArray)?.items
            ?.mapNotNull { (it as? JsonString)?.value } ?: emptyList()
        val normals = LinkedHashMap<String, List<String>>()
        (root["normalOrders"] as? JsonObject)?.fields?.forEach { (key, value) ->
            val arr = value as? JsonArray ?: return@forEach
            normals[key] = arr.items.mapNotNull { (it as? JsonString)?.value }
        }
        return normalize(SessionOrderState(FORMAT_VERSION, pinned, pinnedOrder, normals))
    }

    // ------------------------------------------------------------------ internal

    private fun cleanId(id: String?): String? {
        if (id == null) return null
        if (id.isBlank() || id.length > MAX_ID_LENGTH) return null
        return id
    }

    private fun cleanIds(ids: List<String>): List<String> {
        val out = LinkedHashSet<String>()
        for (id in ids) {
            val clean = cleanId(id) ?: continue
            out.add(clean)
            if (out.size >= MAX_ORDER_LIST) break
        }
        return out.toList()
    }

    private fun isCompletePermutation(ids: List<String>, expected: Set<String>): Boolean =
        ids.size == expected.size && ids.toSet() == expected

    private fun normalize(state: SessionOrderState): SessionOrderState {
        val seenPinned = HashSet<String>()
        val pinned = ArrayList<SessionPin>()
        for (p in state.pinned) {
            val id = cleanId(p.sessionId) ?: continue
            if (!seenPinned.add(id)) continue
            pinned.add(SessionPin(id, p.pinnedAt))
            if (pinned.size >= MAX_PINNED) break
        }
        val pinnedIds = pinned.map { it.sessionId }.toHashSet()
        val pinnedOrder = cleanIds(state.pinnedOrder).filter { it in pinnedIds }.take(MAX_ORDER_LIST).distinct()
        val normals = LinkedHashMap<String, List<String>>()
        for ((key, ids) in state.normalOrders) {
            if (key.isBlank()) continue
            val cleaned = cleanIds(ids)
            if (cleaned.isNotEmpty()) normals[key] = cleaned
        }
        return SessionOrderState(FORMAT_VERSION, pinned, pinnedOrder, normals)
    }

    /** 超上限时从「最长列表」尾部丢一项；无可丢 → null（空态本身不会超限）。 */
    private fun dropTail(state: SessionOrderState): SessionOrderState? {
        val normalKey = state.normalOrders.entries.maxByOrNull { it.value.size }?.takeIf { it.value.isNotEmpty() }?.key
        val normalSize = normalKey?.let { state.normalOrders[it]?.size ?: 0 } ?: 0
        val candidates = listOf(
            Triple("pinned", state.pinned.size, 0),
            Triple("pinnedOrder", state.pinnedOrder.size, 1),
            Triple("normal", normalSize, 2),
        )
        val best = candidates.maxByOrNull { it.second } ?: return null
        if (best.second == 0) return null
        return when (best.first) {
            "pinned" -> {
                val pinned = state.pinned.dropLast(1)
                val ids = pinned.map { it.sessionId }.toHashSet()
                state.copy(pinned = pinned, pinnedOrder = state.pinnedOrder.filter { it in ids })
            }
            "pinnedOrder" -> state.copy(pinnedOrder = state.pinnedOrder.dropLast(1))
            else -> {
                val key = normalKey ?: return null
                val list = state.normalOrders[key].orEmpty().dropLast(1)
                val normals = LinkedHashMap(state.normalOrders)
                if (list.isEmpty()) normals.remove(key) else normals[key] = list
                state.copy(normalOrders = normals)
            }
        }
    }

    private fun toJson(state: SessionOrderState): String {
        val normal = LinkedHashMap<String, JsonValue>()
        for ((key, ids) in state.normalOrders) normal[key] = JsonArray(ids.map { JsonString(it) })
        val obj = jsonObject {
            put("v", FORMAT_VERSION)
            put("pinned", JsonArray(state.pinned.map { p ->
                jsonObject {
                    put("sessionId", p.sessionId)
                    put("pinnedAt", p.pinnedAt)
                }
            }))
            put("pinnedOrder", JsonArray(state.pinnedOrder.map { JsonString(it) }))
            put("normalOrders", JsonObject(normal))
        }
        return MiniJson.stringify(obj)
    }
}
