package com.dshmobile.app.ui

import androidx.activity.compose.BackHandler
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
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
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

    fun navigate(route: Route) {
        if (stack.lastOrNull() != route) stack.add(route)
    }
    fun back() {
        if (stack.size > 1) stack.removeAt(stack.lastIndex)
    }
    fun resetTo(route: Route) {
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
        when (current) {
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
                sessionId = current.sessionId,
                onBack = { back() },
                onOpenSettings = { navigate(Route.Settings) },
            )
        }
    }
}

@Composable
private fun SplashScreen() {
    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(text = "DSH Mobile", style = MaterialTheme.typography.headlineMedium, color = UiColors.TEXT)
            Text(text = "正在启动…", fontSize = 13.sp, color = UiColors.TEXT_TERTIARY, modifier = Modifier.padding(4.dp))
        }
    }
}
