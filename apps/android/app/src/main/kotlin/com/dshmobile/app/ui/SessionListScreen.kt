package com.dshmobile.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.dshmobile.app.model.SessionGroup
import com.dshmobile.app.model.SessionListLogic
import com.dshmobile.app.model.SessionTexts
import com.dshmobile.app.model.SessionView
import com.dshmobile.app.model.UiTexts
import com.dshmobile.app.model.UnreadLogic
import com.dshmobile.app.state.AppViewModel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

@Composable
fun SessionListScreen(
    vm: AppViewModel,
    onOpenSession: (String) -> Unit,
    onOpenSettings: () -> Unit,
    onOpenPairing: () -> Unit,
) {
    val state by vm.state.collectAsState()
    val controller = vm.controller
    val context = LocalContext.current
    var searchText by remember { mutableStateOf(state.sessionQuery) }
    var archiveTarget by remember { mutableStateOf<SessionView?>(null) }

    // 搜索防抖 250ms（与 Harmony SESSION_SEARCH_DEBOUNCE_MS 一致；只发一次 session.list）
    LaunchedEffect(searchText) {
        if (SessionListLogic.sessionListQueryText(searchText) != state.sessionQuery) {
            if (searchText.isNotEmpty()) delay(250)
            controller.setSessionQuery(searchText)
        }
    }

    // 列表页存活期自动刷新（与 Harmony SESSION_LIST_AUTO_REFRESH_MS=10s 对齐；页面不可见即停，不空转）：
    // session.list 成功 → updatedAt 差量 → 只读重拉最新历史 → 未读/提示音统一事件口。
    val lifecycleOwner = LocalLifecycleOwner.current
    var listForeground by remember {
        mutableStateOf(lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
    }
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> listForeground = true
                Lifecycle.Event.ON_PAUSE, Lifecycle.Event.ON_STOP -> listForeground = false
                else -> {}
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(listForeground) {
        if (!listForeground) return@LaunchedEffect
        while (isActive) {
            delay(UnreadLogic.SESSION_LIST_AUTO_REFRESH_MS)
            val st = controller.state.value
            if (st.paired && st.connection == "authenticated" && !st.sessionsLoading && st.archiveMode != "none") {
                controller.refreshSessions(true)
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        // 顶栏：DSH Mobile + 设置 + 配对（紧凑：上下内边距 8/4）
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(text = UiTexts.APP_TITLE, fontSize = 20.sp, fontWeight = FontWeight.Bold, color = UiColors.TEXT, modifier = Modifier.weight(1f))
            // vc6（项目组 2026-12-23）：设置按钮宽度走统一 token；顶行刷新按钮同宽（释放宽度归搜索框）。
            PillButton(
                text = UiTexts.SETTINGS, onClick = onOpenSettings, primary = false,
                modifier = Modifier.width(SessionListLogic.TOP_ACTION_BUTTON_WIDTH_DP.dp),
            )
            Box(modifier = Modifier.width(6.dp))
            PillButton(text = UiTexts.PAIR, onClick = onOpenPairing)
        }
        if (state.settings.demoMode) StatusBanner(UiTexts.DEMO_BANNER, "warn")
        if (state.paired) {
            // 0.3.0 四态状态点（绿点锚定 e2e 实证时间戳）+ 上次在线（息屏期不伪装在线）
            val nowMs = System.currentTimeMillis()
            val status = state.connectionStatus(nowMs)
            val dotColor = when (status) {
                "green" -> Color(0xFF16A34A)
                "yellow" -> Color(0xFFD97706)
                "red" -> Color(0xFFDC2626)
                else -> Color(0xFF9CA3AF)
            }
            val statusText = when (status) {
                "green" -> UiTexts.KEEPALIVE_STATUS_GREEN
                "red" -> UiTexts.KEEPALIVE_STATUS_RED
                "yellow" -> when (state.connection) {
                    "reconnecting" -> UiTexts.KEEPALIVE_STATUS_RECONNECTING
                    "open" -> UiTexts.KEEPALIVE_STATUS_HANDSHAKING
                    else -> UiTexts.KEEPALIVE_STATUS_CONNECTING
                }
                else -> if (state.lastEvidenceAtMs > 0L) UiTexts.KEEPALIVE_STATUS_DISCONNECTED else UiTexts.KEEPALIVE_STATUS_DISCONNECTED
            }
            val lastOnline = if (state.lastEvidenceAtMs > 0L)
                " · " + UiTexts.KEEPALIVE_LAST_ONLINE_PREFIX + com.dshmobile.app.model.KeepaliveLogic.formatLastOnline(state.lastEvidenceAtMs, nowMs)
            else ""
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Box(modifier = Modifier.size(9.dp).background(dotColor, androidx.compose.foundation.shape.CircleShape))
                Text(text = UiTexts.DEVICE_PREFIX + statusText + lastOnline, fontSize = 12.sp, color = UiColors.TEXT_SECONDARY)
            }
        }
        if (state.errorText.isNotEmpty()) StatusBanner(state.errorText, "error")

        when {
            !state.paired && !state.settings.demoMode -> Column(
                modifier = Modifier.fillMaxSize().padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(text = UiTexts.NOT_PAIRED_TITLE, fontSize = 18.sp, fontWeight = FontWeight.Medium, color = UiColors.TEXT)
                Text(text = UiTexts.NOT_PAIRED_BODY, fontSize = 13.sp, color = UiColors.TEXT_SECONDARY, textAlign = TextAlign.Center)
                PillButton(text = UiTexts.GO_PAIR, onClick = onOpenPairing)
            }
            state.paired && state.connection != "authenticated" && !state.settings.demoMode -> Column(
                modifier = Modifier.fillMaxSize().padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(text = if (state.connection == "offline") UiTexts.OFFLINE_TITLE else UiTexts.CONNECTING_TITLE, fontSize = 16.sp, color = UiColors.TEXT_SECONDARY)
                Text(text = UiTexts.OFFLINE_BODY, fontSize = 12.sp, color = UiColors.TEXT_TERTIARY, textAlign = TextAlign.Center)
                PillButton(text = UiTexts.RECONNECT, onClick = { controller.connectDevice() })
            }
            else -> {
                // 单行操作（项目组 追加③）：[搜索框][刷新][新建会话] 同一行不换行；原独立按钮行取消（高度少一行）。
                // 搜索框仍走 250ms 防抖 → 网关分页前过滤；清空搜索框即恢复默认折叠并保留用户手动展开。
                // 项目组 2026-12-23 追加：搜索框与相邻按钮同高（测试设备 实测搜索框 168px vs 按钮 144px）；
                // 高度 token = PillButton 文案行高（bodyLarge lineHeight 24sp）+ 其垂直 padding 6dp×2，
                // 随 fontScale 联动，三控件都显式用同一高度，保证逐像素一致。
                // vc6 追加（项目组 2026-12-23）：回车/输入法搜索键 onSearch 立即提交（跳过防抖）；
                // 清空改为搜索框内右侧 × 图标（48dp 触控目标，空输入不显示，contentDescription=清空）；
                // 刷新按钮宽度=设置按钮宽度 token（48dp），释放宽度由搜索框 weight(1f) 吃掉。
                val searchRowControlHeight = with(LocalDensity.current) { 24.sp.toDp() + 12.dp }
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Box(modifier = Modifier.weight(1f).height(SessionListLogic.SEARCH_CLEAR_TARGET_DP.dp), contentAlignment = Alignment.CenterStart) {
                        Box(modifier = Modifier.fillMaxWidth().height(searchRowControlHeight)) {
                            CompactTextField(
                                value = searchText, onValueChange = { searchText = it },
                                placeholder = UiTexts.SEARCH_PLACEHOLDER,
                                trailingReserve = if (searchText.isNotEmpty()) 40.dp else 0.dp,
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                                keyboardActions = KeyboardActions(onSearch = {
                                    // 回车/搜索键：立即应用 query 并重查（跳过 250ms 防抖；与 Harmony onSubmit 同口径）
                                    vm.launch { controller.submitSessionQuery(searchText) }
                                }),
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                        if (searchText.isNotEmpty()) {
                            Box(
                                modifier = Modifier.align(Alignment.CenterEnd).size(48.dp)
                                    .semantics { contentDescription = UiTexts.CLEAR }
                                    .clickable {
                                        searchText = ""
                                        vm.launch { controller.submitSessionQuery("") }
                                    },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(text = "×", fontSize = 20.sp, color = UiColors.TEXT_SECONDARY)
                            }
                        }
                    }
                    PillButton(
                        text = UiTexts.REFRESH, onClick = { vm.launch { controller.refreshSessions(true) } },
                        enabled = !state.sessionsLoading, primary = false,
                        modifier = Modifier.height(searchRowControlHeight)
                            .width(SessionListLogic.TOP_ACTION_BUTTON_WIDTH_DP.dp),
                    )
                    PillButton(
                        text = UiTexts.NEW_SESSION,
                        onClick = { vm.launch { val id = controller.newSession(); if (id.isNotEmpty()) onOpenSession(id) } },
                        enabled = state.connection == "authenticated" && !state.settings.demoMode,
                        modifier = Modifier.height(searchRowControlHeight),
                    )
                }
                if (state.sessionsError.isNotEmpty()) {
                    Text(
                        text = state.sessionsError, fontSize = 12.sp, color = UiColors.DANGER,
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 1.dp),
                    )
                }

                val mode = state.archiveMode
                val archiveHint = state.archiveHint()
                val legacyScope = SessionListLogic.shouldShowLegacyScopeHint(state.sessionsLegacy, state.scope)
                val emptyText = state.emptyText()

                if (mode == "none" && SessionListLogic.shouldShowSessionFiltersHiddenState(mode, state.sessionsLoading)) {
                    Column(
                        modifier = Modifier.fillMaxSize().padding(24.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(text = SessionListLogic.sessionFiltersHiddenText(), fontSize = 14.sp, color = UiColors.TEXT_SECONDARY, textAlign = TextAlign.Center)
                        PillButton(text = UiTexts.GO_SETTINGS, onClick = onOpenSettings, primary = false)
                    }
                } else {
                    if (archiveHint.isNotEmpty()) {
                        Text(text = archiveHint, fontSize = 12.sp, color = UiColors.WARN, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp))
                    }
                    if (legacyScope) {
                        Text(text = SessionListLogic.sessionLegacyScopeUnsupportedText(), fontSize = 12.sp, color = UiColors.WARN, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp))
                    }
                    if (emptyText.isNotEmpty()) {
                        Box(modifier = Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                            Text(text = emptyText, fontSize = 13.sp, color = UiColors.TEXT_TERTIARY, textAlign = TextAlign.Center)
                        }
                    } else {
                        val groups = state.visibleGroups()
                        LazyColumn(
                            modifier = Modifier.fillMaxSize().padding(horizontal = 14.dp),
                            contentPadding = PaddingValues(top = 4.dp, bottom = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            for (g in groups) {
                                item(key = "header_${g.key}") { GroupHeader(g, state.sessionQuery) }
                                items(g.visibleItems.size, key = { i -> "${g.key}_${g.visibleItems[i].sessionId}" }) { i ->
                                    val s = g.visibleItems[i]
                                    SwipeRevealRow(
                                        revealWidth = 140.dp,
                                        actions = {
                                            Row(
                                                modifier = Modifier.fillMaxHeight(),
                                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                            ) {
                                                Box(
                                                    modifier = Modifier.width(60.dp).fillMaxHeight().background(UiColors.DANGER, RoundedCornerShape(8.dp))
                                                        .clickable {
                                                            vm.launch { controller.hideSession(s.sessionId, s.title) }
                                                            context.toast(SessionTexts.SESSION_HIDE_TOAST_TEXT)
                                                        },
                                                    contentAlignment = Alignment.Center,
                                                ) { Text(UiTexts.SWIPE_DELETE, fontSize = 13.sp, color = Color.White) }
                                                val archiveEnabled = !s.archived && state.archiveInFlightId.isEmpty()
                                                Box(
                                                    modifier = Modifier.width(60.dp).fillMaxHeight()
                                                        .background(if (s.archived) Color(0xFF9CA3AF) else if (archiveEnabled) UiColors.WARN else Color(0xFFD1D5DB), RoundedCornerShape(8.dp))
                                                        .clickable(enabled = archiveEnabled) {
                                                            if (!s.archived && state.archiveInFlightId.isEmpty()) archiveTarget = s
                                                        },
                                                    contentAlignment = Alignment.Center,
                                                ) { Text(if (s.archived) UiTexts.SWIPE_ARCHIVED else UiTexts.SWIPE_ARCHIVE, fontSize = 13.sp, color = Color.White) }
                                            }
                                        },
                                    ) {
                                        SessionCard(s, state.settings.showActiveSessions, (state.unreadCounts[s.sessionId] ?: 0) > 0) { onOpenSession(s.sessionId) }
                                    }
                                }
                                val label = SessionListLogic.groupToggleLabel(g, state.sessionQuery)
                                if (label.isNotEmpty()) {
                                    item(key = "footer_${g.key}") {
                                        Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                            PillButton(text = label, onClick = { controller.toggleGroup(g.key) }, primary = false)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (!state.sessionsLoading && state.sessionsError.isNotEmpty() && state.sessions.isEmpty()) {
                        Text(
                            text = SessionTexts.SESSION_LOAD_FAILED_HINT, fontSize = 13.sp, color = UiColors.TEXT_TERTIARY,
                            modifier = Modifier.padding(12.dp),
                        )
                    }
                    if (state.nextCursor.isNotEmpty()) {
                        Box(modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp), contentAlignment = Alignment.Center) {
                            PillButton(
                                text = UiTexts.LOAD_MORE, onClick = { vm.launch { controller.loadMoreSessions() } },
                                enabled = !state.sessionsLoading, primary = false,
                            )
                        }
                    }
                }
            }
        }
    }

    // 归档确认框（确认后才发 session.archive；取消不产生任何请求）
    val target = archiveTarget
    if (target != null) {
        ConfirmDialog(
            title = SessionTexts.SESSION_ARCHIVE_CONFIRM_TITLE,
            message = SessionTexts.SESSION_ARCHIVE_CONFIRM_TEXT,
            confirmText = UiTexts.DIALOG_CONFIRM_ARCHIVE,
            onConfirm = {
                archiveTarget = null
                vm.launch { val res = controller.archiveSession(target.sessionId); context.toast(res.message) }
            },
            onDismiss = { archiveTarget = null },
        )
    }
}

@Composable
private fun GroupHeader(g: SessionGroup, query: String) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 1.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text = g.title, fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color(0xFF374151), maxLines = 1, overflow = TextOverflow.Ellipsis)
        Box(modifier = Modifier.width(8.dp))
        Text(text = "${g.totalCount} 条", fontSize = 11.sp, color = UiColors.TEXT_TERTIARY)
        Box(modifier = Modifier.weight(1f))
        if (g.isPhone) {
            Text(text = "手机端", fontSize = 10.sp, color = UiColors.PRIMARY, modifier = Modifier.background(Color(0xFFDBEAFE), RoundedCornerShape(4.dp)).padding(horizontal = 4.dp, vertical = 1.dp))
        } else if (g.foldable && query.isEmpty()) {
            Text(text = if (g.expanded) UiTexts.GROUP_EXPANDED_BADGE else UiTexts.GROUP_RECENT_BADGE_PREFIX + SessionTexts.PC_GROUP_PREVIEW_LIMIT + UiTexts.GROUP_RECENT_BADGE_SUFFIX, fontSize = 10.sp, color = UiColors.TEXT_SECONDARY)
        }
    }
}

@Composable
private fun SessionCard(s: SessionView, showActive: Boolean, unread: Boolean, onClick: () -> Unit) {
    // 项目组 追加①：紧凑卡片——上下内边距 8dp（原 14）、行距 2dp（原 6）、标题 14sp（原 15）、副标题 11sp（原 12）
    Column(
        modifier = Modifier.fillMaxWidth().background(UiColors.CARD, RoundedCornerShape(10.dp)).clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            // 0.2.4 同步（Harmony）：未读高亮圆点（#DC2626）+ 标题加粗
            if (unread) {
                Text(
                    text = "●",
                    fontSize = 12.sp,
                    color = UiColors.DANGER,
                    modifier = Modifier.padding(end = 3.dp).semantics { contentDescription = UiTexts.UNREAD_MARK },
                )
            }
            Text(
                text = s.title, fontSize = 14.sp,
                fontWeight = if (unread) FontWeight.Bold else FontWeight.Medium,
                color = UiColors.TEXT, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
            )
            if (s.archived && showActive) {
                Box(modifier = Modifier.width(5.dp))
                Text(text = UiTexts.ARCHIVED_BADGE, fontSize = 9.sp, color = Color(0xFFB45309), modifier = Modifier.background(Color(0xFFFEF3C7), RoundedCornerShape(4.dp)).padding(horizontal = 3.dp, vertical = 1.dp))
            }
            Box(modifier = Modifier.width(6.dp))
            Text(text = SessionListLogic.sessionStatusLabel(s.running), fontSize = 10.sp, color = if (s.running) UiColors.SUCCESS else UiColors.TEXT_SECONDARY)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(text = SessionTexts.LAST_ACTIVE_PREFIX + SessionListLogic.formatTime(s.updatedAt, System.currentTimeMillis()), fontSize = 11.sp, color = UiColors.TEXT_SECONDARY)
            Box(modifier = Modifier.weight(1f))
            if (s.running) Text(text = SessionTexts.RUNNING_BADGE, fontSize = 10.sp, color = UiColors.SUCCESS)
        }
    }
}
