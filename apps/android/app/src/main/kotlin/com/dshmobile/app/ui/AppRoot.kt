package com.dshmobile.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.*
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import android.util.Log
import androidx.compose.ui.unit.sp
import com.dshmobile.app.BuildConfig
import com.dshmobile.app.model.NavigationTransitionLogic
import com.dshmobile.app.state.AppViewModel

/** 导航路由（应用壳）：Splash → 未配对=配对页 / 已配对=会话列表；列表 ⇄ 详情/设置/配对。 */
sealed interface Route {
    data object Splash : Route
    data object SessionList : Route
    data object Pairing : Route
    data object Settings : Route
    data object Feedback : Route
    data class Detail(val sessionId: String) : Route
}

@Composable
fun DshMobileRoot(vm: AppViewModel) {
    val state by vm.state.collectAsState()
    val stack = remember { mutableStateListOf<Route>(Route.Splash) }
    val current = stack.lastOrNull() ?: Route.Splash
    // P0：导航方向（前进/返回）驱动 AnimatedContent 过渡方向；不改变路由栈/BackHandler/状态恢复逻辑
    var forwardTransition by remember { mutableStateOf(true) }

    fun navigate(route: Route) {
        if (stack.lastOrNull() != route) {
            forwardTransition = NavigationTransitionLogic.isForward(true)
            stack.add(route)
        }
    }
    fun back() {
        if (stack.size > 1) {
            // P0 懒创建：从本地草稿详情返回 → 丢弃草稿（0 次 create/0 个新会话/列表无空行）
            val top = stack.lastOrNull()
            if (top is Route.Detail && top.sessionId.isEmpty()) vm.controller.discardDraftSession()
            forwardTransition = NavigationTransitionLogic.isForward(false)
            stack.removeAt(stack.lastIndex)
            // G1 QA-only t4 观测（CH-A S1）：返回栈完成且目标为 SessionList 时输出一行；仅 debug/QA 构建可观测，release 不执行（无行为变化）
            if (NavigationTransitionLogic.shouldEmitBackDoneLog(
                    BuildConfig.DEBUG, stack.lastOrNull() == Route.SessionList,
                )
            ) {
                Log.i(
                    NavigationTransitionLogic.NAV_LOG_TAG,
                    NavigationTransitionLogic.backDoneMessage("SessionList"),
                )
            }
        }
    }
    fun resetTo(route: Route) {
        val top = stack.lastOrNull()
        if (top is Route.Detail && top.sessionId.isEmpty()) vm.controller.discardDraftSession()
        forwardTransition = NavigationTransitionLogic.isForward(true)
        stack.clear()
        stack.add(route)
    }

    // 启动分流：初始化完成 → 已配对进列表，未配对进配对页
    LaunchedEffect(state.ready, state.paired) {
        if (current == Route.Splash && state.ready) {
            resetTo(if (state.paired) Route.SessionList else Route.Pairing)
        }
        if (!state.paired && current != Route.Splash && current != Route.Pairing) {
            resetTo(Route.Pairing)
        }
    }

    BackHandler(enabled = stack.size > 1) { back() }

    Box(modifier = Modifier.fillMaxSize().background(UiColors.BG)) {
        // P0：整树导航过渡（仅 Compose 内；不接管 Activity 过场，避免双动画/闪烁）：
        // forward：新页右侧滑入 + 旧页向左退出；back：旧页向右退出 + 新页从左滑入；叠加淡入淡出，280ms（260–300ms 区间）。
        AnimatedContent(
            targetState = current,
            transitionSpec = {
                val slideSpec = tween<IntOffset>(NavigationTransitionLogic.DURATION_MS)
                val fadeSpec = tween<Float>(NavigationTransitionLogic.DURATION_MS)
                if (forwardTransition) {
                    (slideInHorizontally(slideSpec) { width -> width } + fadeIn(fadeSpec)) togetherWith
                        (slideOutHorizontally(slideSpec) { width -> -width } + fadeOut(fadeSpec))
                } else {
                    (slideInHorizontally(slideSpec) { width -> -width } + fadeIn(fadeSpec)) togetherWith
                        (slideOutHorizontally(slideSpec) { width -> width } + fadeOut(fadeSpec))
                }
            },
            label = "dsh_nav_transition",
        ) { targetRoute ->
            when (targetRoute) {
                Route.Splash -> SplashScreen()
                Route.Pairing -> PairingScreen(vm, onBack = {
                    if (stack.size > 1 && state.paired) back() else resetTo(Route.SessionList)
                })
                Route.SessionList -> SessionListScreen(
                    vm = vm,
                    onOpenSession = { id -> navigate(Route.Detail(id)) },
                    onOpenSettings = { navigate(Route.Settings) },
                    onOpenPairing = { navigate(Route.Pairing) },
                )
                Route.Settings -> SettingsScreen(vm, onBack = { back() }, onOpenFeedback = { navigate(Route.Feedback) })
                Route.Feedback -> FeedbackScreen(vm, onBack = { back() })
                is Route.Detail -> SessionDetailScreen(
                    vm = vm,
                    sessionId = targetRoute.sessionId,
                    onBack = { back() },
                    onOpenSettings = { navigate(Route.Settings) },
                )
            }
        }
        // 0.4.0 首启隐私政策同意门：未同意（含首次启动）覆盖弹窗；同意后写标记不再弹；不同意退出应用。
        if (state.ready && com.dshmobile.app.model.PrivacyConsentLogic.shouldShowDialog(state.settings.privacyPolicyAccepted)) {
            PrivacyConsentDialog(vm)
        }
    }
}

@Composable
private fun SplashScreen() {
    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(text = "DSH手控", style = MaterialTheme.typography.headlineMedium, color = UiColors.TEXT)
            Text(text = "正在启动…", fontSize = 13.sp, color = UiColors.TEXT_TERTIARY, modifier = Modifier.padding(4.dp))
        }
    }
}
