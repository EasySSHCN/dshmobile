package com.dshmobile.app.model

/**
 * P0 会话详情进入/返回的 Compose 导航过渡参数（纯逻辑；AppRoot.kt AnimatedContent 使用）。
 * forward（入栈/navigate）：新页右侧滑入 + 旧页向左退出；back（返回/pop）：旧页向右退出 + 新页从左滑入。
 * 时长 280ms（要求 260–300ms），叠加短淡入淡出；不接管/覆盖 Activity 过场（无 overridePendingTransition/ActivityOptions）。
 */
object NavigationTransitionLogic {
    const val DURATION_MS = 280
    /** G1 QA/debug t4 观测：仅 debug/QA 构建输出，release 不输出（BuildConfig.DEBUG=false 时分支不执行）。 */
    const val NAV_LOG_TAG = "DshNav"

    /** logcat 单行稳定格式（供 t4 采集：back_done route=SessionList；仅路由名，无用户/会话内容）。 */
    fun backDoneMessage(route: String): String = "back_done route=$route"

    /** debug/QA 且返回后目标为 SessionList 才记录；release 恒 false。 */
    fun shouldEmitBackDoneLog(debugBuild: Boolean, destinationIsSessionList: Boolean): Boolean =
        debugBuild && destinationIsSessionList

    /** 入栈/前进 → true；出栈/返回 → false。 */
    fun isForward(addedToStack: Boolean): Boolean = addedToStack

    /** 新页进入起始水平偏移（px）：forward 从右侧(+width)进入；back 从左侧(-width)进入。 */
    fun incomingOffsetPx(forward: Boolean, widthPx: Int): Int = if (forward) widthPx else -widthPx

    /** 旧页退出目标水平偏移（px）：forward 向左(-width)退出；back 向右(+width)退出。 */
    fun outgoingOffsetPx(forward: Boolean, widthPx: Int): Int = if (forward) -widthPx else widthPx
}
