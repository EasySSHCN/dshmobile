package com.dshmobile.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.dshmobile.app.state.AppViewModel
import com.dshmobile.app.ui.DshMobileRoot
import com.dshmobile.app.ui.portraitLockOrientation
import com.dshmobile.app.ui.theme.DshMobileTheme
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/**
 * Android 阶段/阶段 入口：Compose 应用壳（配对/会话列表/会话详情/设置）+ AppViewModel（AppContainer 基础设施 → AppController + OtaManager）。
 * 启动分流：未配对 → 配对页；已配对 → 会话列表并自动连接 E2E。
 * onResume 转交 OtaManager：安装未知应用授权页 / 系统安装器返回后继续或判定结果。
 */
class MainActivity : ComponentActivity() {
    private val vm: AppViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 0.3.0 vc11 锁定竖屏：启动读取+开关切换均即时应用（默认开=PORTRAIT；关闭=UNSPECIFIED 跟随系统可旋转）。
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                vm.state.map { it.settings.portraitLockEnabled }.distinctUntilChanged().collect { locked ->
                    requestedOrientation = portraitLockOrientation(locked)
                }
            }
        }
        setContent {
            DshMobileTheme {
                DshMobileRoot(vm)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        vm.onHostResume()
    }
}
