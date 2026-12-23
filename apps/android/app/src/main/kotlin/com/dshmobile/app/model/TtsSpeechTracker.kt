package com.dshmobile.app.model

/**
 * TTS 朗读回调代次守卫（纯逻辑，JVM 可测）：
 *  - begin(id)：记录当前朗读的 utteranceId（speak 提交前设置）；
 *  - onStart/onDone/onError(id) 仅当 id == 当前 active id 时返回 true（调用方据此刷新 speaking）；
 *    停止/过期/被新朗读顶替后的旧回调返回 false，必须忽略；
 *  - cancel()：stop()/提交失败/释放时清空 active id（返回此前是否有 active id）。
 * 目的：修“停止后旧 onStart 迟到把 speaking 重新置 true”/旧 onDone 干扰新朗读的状态竞态，
 * 与 UI 状态（不可变 TtsUiStatus / AppUiState.tts）配合保证停止后界面稳定刷新为未朗读。
 */
class TtsSpeechTracker {
    private var activeUtteranceId: String? = null

    @Synchronized
    fun begin(utteranceId: String) {
        activeUtteranceId = utteranceId
    }

    @Synchronized
    fun isCurrent(utteranceId: String?): Boolean =
        activeUtteranceId != null && activeUtteranceId == utteranceId

    /** 引擎 onStart 回调：仅当前朗读返回 true。 */
    @Synchronized
    fun onStart(utteranceId: String?): Boolean = isCurrent(utteranceId)

    /** 引擎 onDone 回调：仅当前朗读返回 true 并清空 active。 */
    @Synchronized
    fun onDone(utteranceId: String?): Boolean {
        if (!isCurrent(utteranceId)) return false
        activeUtteranceId = null
        return true
    }

    /** 引擎 onError 回调：仅当前朗读返回 true 并清空 active。 */
    @Synchronized
    fun onError(utteranceId: String?): Boolean = onDone(utteranceId)

    /** stop()/释放/提交失败：清空 active；返回此前是否有 active（供调用方决定是否刷新）。 */
    @Synchronized
    fun cancel(): Boolean {
        val had = activeUtteranceId != null
        activeUtteranceId = null
        return had
    }

    @Synchronized
    fun activeId(): String? = activeUtteranceId
}
