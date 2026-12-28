package com.dshmobile.app.model

/**
 * 会话图片引用合并/自动拉取判定（纯函数，便于 JVM 单测）。
 *
 * 契约：session.attachments.list 返回 user+assistant 的图片引用元数据（按 seq）；
 * 历史投影中的 user 消息仍只有 attachments 计数、没有 images，因此由这里按 seq 把引用补进当前消息：
 * - 去重 attachmentRef；不删已有 images；保留已有 data/width/height/size；
 * - 本地乐观图片（attachmentRef 为空、仅带 data）按顺序与新 ref 对齐，避免重复显示/闪没；
 * - 无匹配 seq 的条目直接忽略。
 */
object ImageRefsLogic {
    fun mergeImageRefs(messages: List<ChatMessage>, entries: List<SessionImageEntry>): List<ChatMessage> {
        if (entries.isEmpty()) return messages
        val bySeq = entries.groupBy { it.seq }
        return messages.map { msg ->
            val forSeq = bySeq[msg.seq]
            if (forSeq == null || msg.optimistic) return@map msg
            val existing = msg.images
            // 已拉取/已对齐的非空 ref 原样保留（去重）
            val result = ArrayList<ChatImageRef>()
            val seen = HashSet<String>()
            for (img in existing) {
                if (img.attachmentRef.isNotEmpty() && seen.add(img.attachmentRef)) result.add(img)
            }
            // 本地乐观图片（无 ref、带 data）：作为数据池按顺序对齐到新 ref
            val localPool = ArrayDeque(existing.filter { it.attachmentRef.isEmpty() && it.data != null })
            for (entry in forSeq) {
                if (!seen.add(entry.attachmentRef)) continue
                val local = if (localPool.isNotEmpty()) localPool.removeFirst() else null
                result.add(
                    ChatImageRef(
                        attachmentRef = entry.attachmentRef,
                        mediaType = entry.mediaType,
                        width = entry.width,
                        height = entry.height,
                        size = entry.size,
                        data = local?.data,
                    ),
                )
            }
            // 未被新 ref 消耗的本地图片保留，避免图片消失
            while (localPool.isNotEmpty()) result.add(localPool.removeFirst())
            if (result == existing) msg else msg.copy(images = result)
        }
    }

    /**
     * history 合并时保留本地图片：确认前后的 user 投影没有 images，直接替换会让刚发的图片闪没；
     * 这里把旧消息的 images（含本地 data 与已拉取数据）按 attachmentRef 对齐保留，后续由 list/自动拉取回填。
     */
    fun preserveImagesOnMerge(old: ChatMessage?, incoming: ChatMessage): ChatMessage {
        if (old == null || old.images.isEmpty()) return incoming
        if (incoming.images.isEmpty()) return incoming.copy(images = old.images)
        val merged = incoming.images.map { img ->
            if (img.data != null || img.attachmentRef.isEmpty()) {
                img
            } else {
                val oldImg = old.images.firstOrNull { it.attachmentRef == img.attachmentRef }
                if (oldImg?.data != null) img.copy(data = oldImg.data) else img
            }
        }
        val incomingRefs = merged.map { it.attachmentRef }.filter { it.isNotEmpty() }.toSet()
        val extras = old.images.filter { it.attachmentRef.isEmpty() || it.attachmentRef !in incomingRefs }
        return if (merged == incoming.images && extras.isEmpty()) incoming else incoming.copy(images = merged + extras)
    }

    /** 需要自动拉取附件字节的 ref（去重、按消息顺序）：有 attachmentRef、无本地 data、无缓存、未失败记录。 */
    fun missingAttachmentRefs(
        messages: List<ChatMessage>,
        imageData: Map<String, String>,
        failedRefs: Set<String>,
    ): List<String> {
        val out = LinkedHashSet<String>()
        for (m in messages) {
            for (ref in m.images) {
                val id = ref.attachmentRef
                if (id.isEmpty() || ref.data != null) continue
                if (imageData.containsKey(id) || failedRefs.contains(id)) continue
                out.add(id)
            }
        }
        return out.toList()
    }
}
