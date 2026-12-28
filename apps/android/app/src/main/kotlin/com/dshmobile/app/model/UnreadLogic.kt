package com.dshmobile.app.model

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.MiniJson
import com.dshmobile.core.json.jsonObject

/**
 * UnreadLogic：Android 端「会话列表未读标记」+「新消息提示音」的纯逻辑
 * （对齐 Harmony 0.2.4 UnreadLogic.ets / SoundPlaybackLogic.ets / SessionListLogic.ets 差量挑选口径）。
 *
 * 口径：
 *  - 已读位点：DataStore 键 `readPositions`，JSON 数组 [{sessionId,lastReadSeq}]（不含正文）；
 *  - 最新位点：DataStore 键 `seqCursors`，JSON 数组 [{sessionId,lastSeq}]（不含正文）；
 *  - 未读：unreadDelta(latestSeq, lastReadSeq)；latestSeq<=0（本机不知最新 seq）如实返回 0，不猜；
 *  - 声音：`newMessageSoundEnabled` 默认开；开关开 + 确有新 assistant 回复即播
 *    （当前会话/非当前会话均生效；短提示音与 TTS 朗读分开，互不影响）；
 *  - 自动朗读 r4 双门控：详情页可见（visibleSessionId）+ 本批消息属于当前会话，两者同时成立；
 *  - 列表差量：session.list 成功后按 updatedAt 差量挑选需要重读历史（只读最新页）的会话。
 */

/** 已读位点（与 Harmony ReadCursor 同形状）。 */
data class ReadCursor(val sessionId: String, val lastReadSeq: Long)

/** 最新消息 seq 位点（与 Harmony SeqCursor 同形状）。 */
data class SeqCursor(val sessionId: String, val lastSeq: Long)

/** 列表差量快照（sessionId → updatedAt）。 */
data class SessionSeen(val sessionId: String, val updatedAt: Long)

data class ItemSyncSelection(val sids: List<String>, val nextSeen: List<SessionSeen>)

object UnreadLogic {
    /** 新消息提示音开关持久化键（与 Harmony 同名）。 */
    const val NEW_MESSAGE_SOUND_KEY = "newMessageSoundEnabled"
    /** 默认开启（仅显式 false 关闭）。 */
    const val NEW_MESSAGE_SOUND_DEFAULT = true
    /** 已读位点/最新位点集合上限（防持久化无限增长）。 */
    const val READ_POSITIONS_MAX = 500
    const val SEQ_CURSORS_MAX = 500
    /** 每轮 tick 最多入队的历史重拉会话数（超出丢弃最旧；下一轮差量会再挑）。 */
    const val ITEM_SYNC_QUEUE_MAX = 6
    /** 会话列表存活期自动刷新间隔（毫秒，与 Harmony SESSION_LIST_AUTO_REFRESH_MS 同值）。 */
    const val SESSION_LIST_AUTO_REFRESH_MS = 10_000L
    /** 设置页开关无障碍锚点（供 uiautomator dump 判据）。 */
    const val NEW_MESSAGE_SOUND_TOGGLE_ID = "newMessageSoundToggle"
    /** 未读圆点无障碍锚点。 */
    const val UNREAD_MARK_DESC = "未读"

    const val SOUND_TITLE = "新消息提示音"
    const val SOUND_DESC = "收到新回复时播放短提示音（当前会话与非当前会话均生效；短滴声与自动朗读分开，可并存）；仅前台播放，后台/息屏不保证发声。"

    /** 损坏值/缺省归一：缺省按默认开，仅显式 false 关闭。 */
    fun normalizeNewMessageSoundEnabled(v: Boolean?): Boolean = v ?: NEW_MESSAGE_SOUND_DEFAULT

    /** 未读增量（seq 差量口径；latestSeq<=0 或已读到最新返回 0，不猜）。 */
    fun unreadDelta(latestSeq: Long, lastReadSeq: Long): Long {
        if (latestSeq <= 0L) return 0L
        val read = if (lastReadSeq > 0L) lastReadSeq else 0L
        if (read >= latestSeq) return 0L
        return latestSeq - read
    }

    fun hasUnread(latestSeq: Long, lastReadSeq: Long): Boolean = unreadDelta(latestSeq, lastReadSeq) > 0L

    /** 播放判定：开关开 + 确有新 assistant 回复即播（当前会话/非当前会话均生效）。 */
    fun shouldPlayNewMessageSound(enabled: Boolean, hasNewAssistant: Boolean): Boolean =
        normalizeNewMessageSoundEnabled(enabled) && hasNewAssistant

    /**
     * r4 自动朗读双门控：数据面 allowAutoRead + 用户模式 auto + 本批消息属于当前会话 +
     * 详情页可见且登记的就是本会话（列表页/其他页 visibleSessionId 恒为空）。
     */
    fun ttsAutoReadAllowed(
        sessionId: String,
        currentSessionId: String,
        visibleSessionId: String,
        readMode: String,
        allowAutoRead: Boolean,
    ): Boolean {
        if (!allowAutoRead) return false
        if (readMode != "auto") return false
        if (visibleSessionId.isEmpty() || currentSessionId.isEmpty() || sessionId.isEmpty()) return false
        return sessionId == currentSessionId && sessionId == visibleSessionId
    }

    /** 序列化已读位点：只保留 sessionId/lastReadSeq 两个字段（不含任何正文）。 */
    fun serializeReadPositions(list: List<ReadCursor>): String {
        val items = ArrayList<com.dshmobile.core.json.JsonValue>()
        for (i in list.indices) {
            if (items.size >= READ_POSITIONS_MAX) break
            items.add(jsonObject {
                put("sessionId", list[i].sessionId)
                put("lastReadSeq", list[i].lastReadSeq)
            })
        }
        return MiniJson.stringify(JsonArray(items))
    }

    /** 容错解析已读位点：非数组/坏 JSON→空；忽略非法项；按 sessionId 去重；上限裁剪。 */
    fun parseReadPositions(raw: String): List<ReadCursor> {
        val result = ArrayList<ReadCursor>()
        if (raw.isEmpty()) return result
        val arr = try {
            MiniJson.parse(raw) as? JsonArray
        } catch (_: Exception) {
            null
        } ?: return result
        for (v in arr.items) {
            if (result.size >= READ_POSITIONS_MAX) break
            val o = v as? JsonObject ?: continue
            val sid = (o["sessionId"] as? JsonString)?.value?.trim() ?: continue
            if (sid.isEmpty() || sid.length > 128) continue
            val seqRaw = o["lastReadSeq"] as? JsonNumber ?: continue
            val seqNum = seqRaw.raw.toDoubleOrNull() ?: continue
            if (!seqNum.isFinite() || seqNum <= 0.0) continue
            val seq = seqNum.toLong()
            if (seq <= 0L) continue
            if (result.any { it.sessionId == sid }) continue
            result.add(ReadCursor(sid, seq))
        }
        return result
    }

    /** 推进已读位点：已有项原位取更大 seq（防旧响应回退）；新项插头部；超上限丢尾部。 */
    fun markReadAt(list: List<ReadCursor>, sessionId: String, seq: Long): List<ReadCursor> {
        val sid = sessionId.trim()
        if (sid.isEmpty() || seq <= 0L) return list.map { ReadCursor(it.sessionId, it.lastReadSeq) }
        val out = ArrayList<ReadCursor>()
        var replaced = false
        for (c in list) {
            if (c.sessionId == sid) {
                out.add(ReadCursor(sid, if (seq > c.lastReadSeq) seq else c.lastReadSeq))
                replaced = true
            } else {
                out.add(ReadCursor(c.sessionId, c.lastReadSeq))
            }
        }
        if (!replaced) out.add(0, ReadCursor(sid, seq))
        return if (out.size > READ_POSITIONS_MAX) out.subList(0, READ_POSITIONS_MAX).toList() else out
    }

    fun readSeqFor(list: List<ReadCursor>, sessionId: String): Long =
        list.firstOrNull { it.sessionId == sessionId }?.lastReadSeq ?: 0L

    fun serializeSeqCursors(list: List<SeqCursor>): String {
        val items = ArrayList<com.dshmobile.core.json.JsonValue>()
        for (i in list.indices) {
            if (items.size >= SEQ_CURSORS_MAX) break
            items.add(jsonObject {
                put("sessionId", list[i].sessionId)
                put("lastSeq", list[i].lastSeq)
            })
        }
        return MiniJson.stringify(JsonArray(items))
    }

    fun parseSeqCursors(raw: String): List<SeqCursor> {
        val result = ArrayList<SeqCursor>()
        if (raw.isEmpty()) return result
        val arr = try {
            MiniJson.parse(raw) as? JsonArray
        } catch (_: Exception) {
            null
        } ?: return result
        for (v in arr.items) {
            if (result.size >= SEQ_CURSORS_MAX) break
            val o = v as? JsonObject ?: continue
            val sid = (o["sessionId"] as? JsonString)?.value?.trim() ?: continue
            if (sid.isEmpty() || sid.length > 128) continue
            val seqRaw = o["lastSeq"] as? JsonNumber ?: continue
            val seqNum = seqRaw.raw.toDoubleOrNull() ?: continue
            if (!seqNum.isFinite() || seqNum <= 0.0) continue
            val seq = seqNum.toLong()
            if (seq <= 0L) continue
            if (result.any { it.sessionId == sid }) continue
            result.add(SeqCursor(sid, seq))
        }
        return result
    }

    /** 设置某会话最新 seq：仅在更大时更新（原位）；新项插头部；超上限丢尾部。 */
    fun setSeqCursor(list: List<SeqCursor>, sessionId: String, maxSeq: Long): List<SeqCursor> {
        val sid = sessionId.trim()
        if (sid.isEmpty() || maxSeq <= 0L) return list.map { SeqCursor(it.sessionId, it.lastSeq) }
        val out = ArrayList<SeqCursor>()
        var replaced = false
        for (c in list) {
            if (c.sessionId == sid) {
                out.add(SeqCursor(sid, if (maxSeq > c.lastSeq) maxSeq else c.lastSeq))
                replaced = true
            } else {
                out.add(SeqCursor(c.sessionId, c.lastSeq))
            }
        }
        if (!replaced) out.add(0, SeqCursor(sid, maxSeq))
        return if (out.size > SEQ_CURSORS_MAX) out.subList(0, SEQ_CURSORS_MAX).toList() else out
    }

    fun seqCursorFor(list: List<SeqCursor>, sessionId: String): Long =
        list.firstOrNull { it.sessionId == sessionId }?.lastSeq ?: 0L

    /** 已应用投影项里的最大 seq（message 与 turn_end 都推进游标，对齐 Harmony updateCursorFromItems）。 */
    fun maxSeqOf(items: List<ProjectedItem>): Long {
        var max = 0L
        for (it in items) {
            val seq = when (it) {
                is ProjectedItem.Message -> it.message.seq
                is ProjectedItem.TurnEnd -> it.seq
            }
            if (seq > max) max = seq
        }
        return max
    }

    /** 本批投影中是否存在 seq>threshold 且正文非空的新 assistant 回复。 */
    fun hasNewAssistant(projected: List<ChatMessage>, threshold: Long): Boolean =
        projected.any { it.role == "assistant" && it.text.trim().isNotEmpty() && it.seq > threshold }

    /**
     * 按 updatedAt 差量挑选需要重拉消息条目的会话（纯函数，对齐 Harmony selectSessionsForItemSync）：
     *  - 不在 seen（首次看到）或 updatedAt 比上次快照大 ⇒ 需要重拉；
     *  - 已归档会话只读、不会到达新消息，跳过；
     *  - skipSessionId（详情页可见会话）由详情页自身刷新链覆盖，避免双拉；
     *  - nextSeen 用本次列表快照整体替换。
     */
    fun selectSessionsForItemSync(
        seen: List<SessionSeen>,
        incoming: List<SessionView>,
        cap: Int,
        skipSessionId: String,
    ): ItemSyncSelection {
        val seenMap = HashMap<String, Long>()
        for (s in seen) seenMap[s.sessionId] = s.updatedAt
        val sids = ArrayList<String>()
        for (s in incoming) {
            if (s.archived) continue
            if (s.sessionId == skipSessionId) continue
            val prev = seenMap[s.sessionId]
            if (prev == null || s.updatedAt > prev) sids.add(s.sessionId)
        }
        if (cap >= 0 && sids.size > cap) return ItemSyncSelection(sids.subList(0, cap).toList(), incoming.map { SessionSeen(it.sessionId, it.updatedAt) })
        return ItemSyncSelection(sids, incoming.map { SessionSeen(it.sessionId, it.updatedAt) })
    }
}
