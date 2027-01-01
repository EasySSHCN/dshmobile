package com.dshmobile.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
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
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.dshmobile.app.model.DragRowBounds
import com.dshmobile.app.model.E2eStatusCopy
import com.dshmobile.app.model.ReconnectCopy
import com.dshmobile.app.model.SessionDragLogic
import com.dshmobile.app.model.SessionGroup
import com.dshmobile.app.model.SessionListDiffLogic
import com.dshmobile.app.model.SessionListLogic
import com.dshmobile.app.model.SessionOrderCopy
import com.dshmobile.app.model.SessionOrderStrings
import com.dshmobile.app.model.SessionTexts
import com.dshmobile.app.model.SessionView
import com.dshmobile.app.model.UiTexts
import com.dshmobile.app.model.UnreadLogic
import com.dshmobile.app.state.AppViewModel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import java.util.Locale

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
    // 长按拖拽状态（横向左滑由 SwipeRevealRow 负责；拖拽期间禁用左滑/点击，拖出允许范围松手=取消）
    val dragController = remember { SessionDragController() }
    val activeDrag = dragController.active
    // 本轮新增用户可见文案走四语言最小层（按系统 locale 解析；Android 暂无 UI 语言设置，见 SessionOrderCopy 注释）
    val orderCopy = remember { SessionOrderCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    // 0.3.3：滚动状态提升到屏幕级（自动刷新/重连重建列表分支后仍保留首可见位置；配合稳定行 key s_<id>）
    val listState = rememberLazyListState()
    // P0：状态行正常态仅“已连接 + 传输标签”（不含加密就绪字样）；端到端加密就绪状态在设置保活卡显示，列表仅异常时追加警告
    val e2eCopy = remember { E2eStatusCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    // P0 重连态精确文案四语言层：“正在连接电脑端”（无省略号）/“电脑端离线”
    val reconnectCopy = remember { ReconnectCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    // 连接状态点/传输标签共用同一时刻快照；上次在线不在会话列表显示（已移至设置“连接保活”卡片）。
    val nowMs = System.currentTimeMillis()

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
            // 0.3.3：长按拖拽进行中暂缓自动刷新（避免刷新合并与拖拽事务交错；松手后下个周期再刷）
            if (st.paired && st.connection == "authenticated" && !st.sessionsLoading && st.archiveMode != "none" && dragController.active == null) {
                controller.refreshSessions(true)
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        // 顶栏：DSH手控 + 设置 + 配对（紧凑：上下内边距 8/4）；会话列表不显示上次在线。
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(text = UiTexts.APP_TITLE, fontSize = 20.sp, fontWeight = FontWeight.Bold, color = UiColors.TEXT, modifier = Modifier.weight(1f))
            // vc6（需求方 2026-12-23）：设置按钮宽度走统一 token；顶行刷新按钮同宽（释放宽度归搜索框）。
            PillButton(
                text = UiTexts.SETTINGS, onClick = onOpenSettings, primary = false,
                modifier = Modifier.width(SessionListLogic.TOP_ACTION_BUTTON_WIDTH_DP.dp),
            )
            Box(modifier = Modifier.width(6.dp))
            PillButton(text = UiTexts.PAIR, onClick = onOpenPairing)
        }
        if (state.settings.demoMode) StatusBanner(UiTexts.DEMO_BANNER, "warn")
        if (state.paired) {
            // 0.3.0 四态状态点（绿点锚定 e2e 实证时间戳）；上次在线已移至顶栏标题行，本行只留连接状态/传输标签。
            val status = state.connectionStatus(nowMs)
            val dotColor = when (status) {
                "green" -> Color(0xFF16A34A)
                "yellow" -> Color(0xFFD97706)
                "red" -> Color(0xFFDC2626)
                else -> Color(0xFF9CA3AF)
            }
            val statusText = when {
                // authenticated = 已连接（含加密已就绪/未就绪两态；就绪状态见设置保活卡，列表不显示正常加密就绪字样）
                state.connection == "authenticated" -> e2eCopy.connGreen
                status == "red" -> UiTexts.KEEPALIVE_STATUS_RED
                status == "yellow" -> when (state.connection) {
                    "reconnecting" -> UiTexts.KEEPALIVE_STATUS_RECONNECTING
                    "open" -> UiTexts.KEEPALIVE_STATUS_HANDSHAKING
                    else -> UiTexts.KEEPALIVE_STATUS_CONNECTING
                }
                else -> if (state.lastEvidenceAtMs > 0L) UiTexts.KEEPALIVE_STATUS_DISCONNECTED else UiTexts.KEEPALIVE_STATUS_DISCONNECTED
            }
            // M1 传输标签：只有 green + 直连已认证建立才显示“局域网直连/跨网直连”，其余如实显示“中继连接”；
            // 未连接/未配对不显示（不虚报直连；直连刚断立即回“中继连接”）。
            val transportSuffix = if (state.showTransportLabel()) " · " + state.transportLabel(nowMs) else ""
            // P0：仅 authenticated 但绿色未成立（加密实证缺失/过期）时追加“端到端加密未就绪”；连接中/重连中不重复刷警告
            val e2eWarning = if (SessionListLogic.shouldShowE2eWarning(state.connection, status)) e2eCopy.e2eNotReady else ""
            val statusLine = SessionListLogic.statusLineWithE2eWarning(
                SessionListLogic.connectionStatusLine(statusText, transportSuffix), e2eWarning,
            )
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Box(modifier = Modifier.size(9.dp).background(dotColor, androidx.compose.foundation.shape.CircleShape))
                Text(
                    text = statusLine,
                    fontSize = 12.sp, color = if (e2eWarning.isEmpty()) UiColors.TEXT_SECONDARY else UiColors.WARN,
                )
            }
        }
        if (state.errorText.isNotEmpty()) StatusBanner(state.errorText, "error")

        // P0 断连保留缓存：已配对未认证但本地会话缓存非空 → 保留顶部连接状态行，并显示“重新连接”（普通断连不走配对入口）；
        // 下方列表继续显示缓存并保持可读/可滚动；新建/发送等需连接操作在未认证时禁用/拒绝。
        if (SessionListLogic.shouldShowCachedDisconnectedList(
                state.paired, state.connection, state.sessions.size, state.settings.demoMode,
            )
        ) {
            if (state.connection == "offline") {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = reconnectCopy.offline,
                        fontSize = 12.sp, color = UiColors.WARN, modifier = Modifier.weight(1f),
                    )
                    PillButton(text = UiTexts.RECONNECT, onClick = { controller.connectDevice() }, primary = false)
                }
            } else {
                // 重连中：居中精确文案“正在连接电脑端” + 重新连接按钮（可再次触发）；列表继续显示缓存，不清空
                Column(
                    modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(text = reconnectCopy.connecting, fontSize = 14.sp, color = UiColors.TEXT_SECONDARY)
                    PillButton(text = UiTexts.RECONNECT, onClick = { controller.connectDevice() }, primary = false)
                }
            }
        }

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
            // P0 断连保留缓存：仅当本地已加载会话缓存为空（首次/无历史）时才整屏显示离线/连接中；
            // 有缓存时走下方列表分支（继续显示缓存列表 + 顶部状态 + 重新连接按钮），不整页替换、不清空。
            SessionListLogic.shouldShowFullScreenDisconnected(
                state.paired, state.connection, state.sessions.size, state.settings.demoMode,
            ) -> Column(
                modifier = Modifier.fillMaxSize().padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                // 无缓存首次/全屏：重连中居中精确文案“正在连接电脑端”（离线显示离线文案）+ 重新连接按钮
                Text(text = if (state.connection == "offline") reconnectCopy.offline else reconnectCopy.connecting, fontSize = 16.sp, color = UiColors.TEXT_SECONDARY)
                Text(text = UiTexts.OFFLINE_BODY, fontSize = 12.sp, color = UiColors.TEXT_TERTIARY, textAlign = TextAlign.Center)
                PillButton(text = UiTexts.RECONNECT, onClick = { controller.connectDevice() })
            }
            else -> {
                // 单行操作（需求方 追加③）：[搜索框][刷新][新建会话] 同一行不换行；原独立按钮行取消（高度少一行）。
                // 搜索框仍走 250ms 防抖 → 网关分页前过滤；清空搜索框即恢复默认折叠并保留用户手动展开。
                // 需求方2026-12-23 追加：搜索框与相邻按钮同高（CH-A 实测搜索框 168px vs 按钮 144px）；
                // 高度 token = PillButton 文案行高（bodyLarge lineHeight 24sp）+ 其垂直 padding 6dp×2，
                // 随 fontScale 联动，三控件都显式用同一高度，保证逐像素一致。
                // vc6 追加（需求方 2026-12-23）：回车/输入法搜索键 onSearch 立即提交（跳过防抖）；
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
                        // P0 懒创建：只打开本地草稿详情页（sessionId=""），不调用 session.create/网关、不产生服务端会话/列表空行
                        onClick = { onOpenSession("") },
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
                    if (state.pinLocalOnlyHint.isNotEmpty()) {
                        Text(text = state.pinLocalOnlyHint, fontSize = 12.sp, color = UiColors.WARN, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 3.dp))
                    }
                    if (emptyText.isNotEmpty()) {
                        Box(modifier = Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
                            Text(text = emptyText, fontSize = 13.sp, color = UiColors.TEXT_TERTIARY, textAlign = TextAlign.Center)
                        }
                    } else {
                        // 0.3.3：分区只依赖会话/排序/过滤/展开输入；未读、连接、loading 等变化不重算分区（连接状态不进 key）。
                        val partition = remember(
                            state.sessions, state.sessionOrder, state.hiddenSessions, state.sessionQuery, state.scope, state.expandedGroups,
                        ) { state.visiblePartition() }
                        val dragActive = activeDrag != null
                        val pinnedScopeKey = PINNED_SCOPE_KEY
                        val onPinToggle: (SessionView, Boolean) -> Unit = { s, pinned ->
                            vm.launch {
                                val changed = if (pinned) controller.unpinSession(s.sessionId) else controller.pinSession(s.sessionId)
                                if (changed) {
                                    context.toast(if (pinned) orderCopy.sessionUnpinnedToast else orderCopy.sessionPinnedToast)
                                }
                            }
                        }
                        val onDelete: (SessionView) -> Unit = { s ->
                            vm.launch { controller.hideSession(s.sessionId, s.title) }
                            context.toast(SessionTexts.SESSION_HIDE_TOAST_TEXT)
                        }
                        LazyColumn(
                            state = listState,
                            modifier = Modifier.fillMaxSize().padding(horizontal = 14.dp),
                            contentPadding = PaddingValues(top = 4.dp, bottom = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            // 置顶区：扁平列表（effectivePinnedIds 排序），始终在普通区之上；组头「置顶」。
                            // 0.3.3：行 key 统一 s_<sessionId>（与普通区同一 key，置顶/取消置顶只移动不重建；不含 updatedAt/未读/连接）。
                            if (partition.pinned.isNotEmpty()) {
                                item(key = SessionListDiffLogic.PINNED_HEADER_KEY) { PinnedHeader(partition.pinned.size, orderCopy) }
                                items(
                                    partition.pinned.size,
                                    key = { i -> SessionListDiffLogic.rowKey(partition.pinned[i].sessionId) },
                                    contentType = { "session" },
                                ) { i ->
                                    val s = partition.pinned[i]
                                    val pinnedIds = remember(partition.pinned) { partition.pinned.map { it.sessionId } }
                                    SortableSessionRow(
                                        s = s,
                                        scopeKey = pinnedScopeKey,
                                        scopeIds = pinnedIds,
                                        drag = dragController,
                                        active = activeDrag,
                                        copy = orderCopy,
                                        isPinned = true,
                                        showActive = state.settings.showActiveSessions,
                                        unread = (state.unreadCounts[s.sessionId] ?: 0) > 0,
                                        archiveBusy = state.archiveInFlightId.isNotEmpty(),
                                        onDrop = { scopeKey, visibleIds, newOrder ->
                                            if (scopeKey == PINNED_SCOPE_KEY) {
                                                vm.launch { controller.commitPinnedDrag(visibleIds, newOrder) }
                                            }
                                        },
                                        onClick = { onOpenSession(s.sessionId) },
                                        onDelete = { onDelete(s) },
                                        onArchive = { archiveTarget = s },
                                        onPinToggle = { onPinToggle(s, true) },
                                    )
                                }
                            }
                            for (g in partition.groups) {
                                item(key = SessionListDiffLogic.groupHeaderKey(g.key)) { GroupHeader(g, state.sessionQuery) }
                                items(
                                    g.visibleItems.size,
                                    key = { i -> SessionListDiffLogic.rowKey(g.visibleItems[i].sessionId) },
                                    contentType = { "session" },
                                ) { i ->
                                    val s = g.visibleItems[i]
                                    val groupKey = g.key
                                    val groupVisibleIds = remember(g.key, g.visibleItems) { g.visibleItems.map { it.sessionId } }
                                    SortableSessionRow(
                                        s = s,
                                        scopeKey = groupKey,
                                        scopeIds = groupVisibleIds,
                                        drag = dragController,
                                        active = activeDrag,
                                        copy = orderCopy,
                                        isPinned = false,
                                        showActive = state.settings.showActiveSessions,
                                        unread = (state.unreadCounts[s.sessionId] ?: 0) > 0,
                                        archiveBusy = state.archiveInFlightId.isNotEmpty(),
                                        onDrop = { scopeKey, visibleIds, newOrder ->
                                            if (scopeKey == groupKey) {
                                                vm.launch { controller.commitNormalDrag(scopeKey, visibleIds, newOrder) }
                                            }
                                        },
                                        onClick = { onOpenSession(s.sessionId) },
                                        onDelete = { onDelete(s) },
                                        onArchive = { archiveTarget = s },
                                        onPinToggle = { onPinToggle(s, false) },
                                    )
                                }
                                val label = SessionListLogic.groupToggleLabel(g, state.sessionQuery)
                                if (label.isNotEmpty()) {
                                    item(key = SessionListDiffLogic.groupFooterKey(g.key)) {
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

/** 置顶区拖拽 scope 标识（与 workspace 分组键 id:/title:/path:/ungrouped 不冲突）。 */
private const val PINNED_SCOPE_KEY = "__pinned__"

/** 进行中的长按拖拽（不可变快照；坐标均为根坐标）。 */
private data class ActiveDrag(
    val sessionId: String,
    val scopeKey: String,
    /** 该 scope 内已测量（onGloballyPositioned 已回报）的可见行 id，按显示顺序。 */
    val dragIds: List<String>,
    val bounds: Map<String, DragRowBounds>,
    val startPointerY: Float,
    val dy: Float = 0f,
) {
    val pointerY: Float get() = startPointerY + dy
    val others: List<String> get() = dragIds.filter { it != sessionId }
    val outOfRange: Boolean get() = SessionDragLogic.isOutOfRange(pointerY, dragIds, bounds)
    val insertIndex: Int get() = SessionDragLogic.insertionIndex(pointerY, others, bounds)
    fun dropOrder(): List<String> = SessionDragLogic.reorderForDrop(dragIds, sessionId, insertIndex)
}

/**
 * 拖拽控制器：记录各行几何（拖拽期间冻结，避免被 translationY 的视觉位移污染）；
 * 手势回调只改状态，松手时由行回调把「可见子集新顺序」交给 AppController 持久化。
 */
@Stable
private class SessionDragController {
    var active by mutableStateOf<ActiveDrag?>(null)
        private set

    private val rowBounds = HashMap<String, DragRowBounds>()

    fun recordBounds(sessionId: String, top: Float, bottom: Float) {
        if (active == null) rowBounds[sessionId] = DragRowBounds(top, bottom)
    }

    fun start(sessionId: String, scopeKey: String, scopeIds: List<String>, localTouchY: Float) {
        if (active != null) return
        val snapshot = LinkedHashMap<String, DragRowBounds>()
        val ids = ArrayList<String>()
        for (id in scopeIds) {
            val b = rowBounds[id] ?: continue
            snapshot[id] = b
            ids.add(id)
        }
        val own = snapshot[sessionId] ?: return
        if (ids.size < 2) return
        active = ActiveDrag(
            sessionId = sessionId, scopeKey = scopeKey, dragIds = ids, bounds = snapshot,
            startPointerY = own.top + localTouchY,
        )
    }

    fun onDrag(deltaY: Float) {
        val cur = active ?: return
        active = cur.copy(dy = cur.dy + deltaY)
    }

    fun end(): ActiveDrag? {
        val cur = active
        active = null
        return cur
    }
}

/**
 * 可拖拽会话行：外层 Box 负责长按拖拽（detectDragGesturesAfterLongPress，平台长按阈值 ≥400ms）与浮起/插入指示，
 * 内层 SwipeRevealRow 负责横向左滑三键（删除/归档/置顶·取消置顶）。
 * 冲突处理：拖拽进行中（active != null）移除 SwipeRevealRow 的横向 draggable 并禁用卡片点击；
 * 水平移动会先被横向 draggable 消费、纵向滚动会被 LazyColumn 消费，长按检测随之取消。
 */
@Composable
private fun SortableSessionRow(
    s: SessionView,
    scopeKey: String,
    scopeIds: List<String>,
    drag: SessionDragController,
    active: ActiveDrag?,
    copy: SessionOrderStrings,
    isPinned: Boolean,
    showActive: Boolean,
    unread: Boolean,
    archiveBusy: Boolean,
    onDrop: (scopeKey: String, visibleIds: List<String>, newVisibleOrder: List<String>) -> Unit,
    onClick: () -> Unit,
    onDelete: () -> Unit,
    onArchive: () -> Unit,
    onPinToggle: () -> Unit,
) {
    val isDragged = active?.sessionId == s.sessionId
    val dragActive = active != null
    val canDrag = scopeIds.size >= 2
    val scopeIdsState = rememberUpdatedState(scopeIds)
    val onDropState = rememberUpdatedState(onDrop)
    val activeInScope = active != null && active.scopeKey == scopeKey && !active.outOfRange
    val others = if (activeInScope) active!!.others else emptyList()
    val showTopLine = activeInScope && !isDragged && others.getOrNull(active!!.insertIndex) == s.sessionId
    val showBottomLine = activeInScope && !isDragged && others.isNotEmpty() &&
        active!!.insertIndex == others.size && others.last() == s.sessionId
    val linePx = with(LocalDensity.current) { 3.dp.toPx() }
    val indicatorColor = UiColors.PRIMARY
    val archiveEnabled = !s.archived && !archiveBusy && !dragActive

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .onGloballyPositioned { coords ->
                val b = coords.boundsInRoot()
                drag.recordBounds(s.sessionId, b.top, b.bottom)
            }
            .zIndex(if (isDragged) 1f else 0f)
            .graphicsLayer {
                if (isDragged) {
                    translationY = active?.dy ?: 0f
                    shadowElevation = 16f
                    shape = RoundedCornerShape(10.dp)
                    scaleX = 1.02f
                    scaleY = 1.02f
                }
            }
            .drawBehind {
                if (showTopLine) drawRect(indicatorColor, topLeft = Offset(0f, 0f), size = Size(size.width, linePx))
                if (showBottomLine) drawRect(indicatorColor, topLeft = Offset(0f, size.height - linePx), size = Size(size.width, linePx))
            }
            .semantics { if (isDragged) stateDescription = copy.sessionDragging }
            .pointerInput(s.sessionId, scopeKey, canDrag) {
                if (!canDrag) return@pointerInput
                detectDragGesturesAfterLongPress(
                    onDragStart = { offset -> drag.start(s.sessionId, scopeKey, scopeIdsState.value, offset.y) },
                    onDrag = { change, dragAmount ->
                        val cur = drag.active
                        if (cur != null && cur.sessionId == s.sessionId) {
                            change.consume()
                            drag.onDrag(dragAmount.y)
                        }
                    },
                    onDragEnd = {
                        val cur = drag.active
                        if (cur != null && cur.sessionId == s.sessionId) {
                            val finished = drag.end()
                            if (finished != null && !finished.outOfRange) {
                                val order = finished.dropOrder()
                                if (order != finished.dragIds) {
                                    onDropState.value(finished.scopeKey, finished.dragIds, order)
                                }
                            }
                        }
                    },
                    onDragCancel = {
                        if (drag.active?.sessionId == s.sessionId) drag.end()
                    },
                )
            },
    ) {
        SwipeRevealRow(
            revealWidth = SessionListLogic.SWIPE_REVEAL_WIDTH_DP.dp,
            enabled = !dragActive,
            // 0.3.3：行 key 跨置顶/普通区稳定后，scope 变化时显式收起左滑操作区（取代旧的分区前缀 key 重建重置）
            resetKey = scopeKey,
            actions = {
                Row(
                    modifier = Modifier.fillMaxHeight(),
                    horizontalArrangement = Arrangement.spacedBy(SessionListLogic.SWIPE_ACTION_GAP_DP.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        modifier = Modifier.width(SessionListLogic.SWIPE_ACTION_WIDTH_DP.dp).fillMaxHeight().background(UiColors.DANGER, RoundedCornerShape(8.dp))
                            .clickable(enabled = !dragActive, onClick = onDelete),
                        contentAlignment = Alignment.Center,
                    ) { Text(UiTexts.SWIPE_DELETE, fontSize = 13.sp, color = Color.White) }
                    Box(
                        modifier = Modifier.width(SessionListLogic.SWIPE_ACTION_WIDTH_DP.dp).fillMaxHeight()
                            .background(
                                if (s.archived) Color(0xFF9CA3AF) else if (archiveEnabled) UiColors.WARN else Color(0xFFD1D5DB),
                                RoundedCornerShape(8.dp),
                            )
                            .clickable(enabled = archiveEnabled) { if (!s.archived && !archiveBusy) onArchive() },
                        contentAlignment = Alignment.Center,
                    ) { Text(if (s.archived) UiTexts.SWIPE_ARCHIVED else UiTexts.SWIPE_ARCHIVE, fontSize = 13.sp, color = Color.White) }
                    Box(
                        modifier = Modifier.width(SessionListLogic.SWIPE_PIN_ACTION_WIDTH_DP.dp).fillMaxHeight()
                            .background(if (isPinned) Color(0xFF0F766E) else UiColors.PRIMARY, RoundedCornerShape(8.dp))
                            .clickable(enabled = !dragActive, onClick = onPinToggle),
                        contentAlignment = Alignment.Center,
                    ) { Text(if (isPinned) copy.appUnpin else copy.appPin, fontSize = 13.sp, color = Color.White, maxLines = 1) }
                }
            },
        ) {
            SessionCard(s, showActive, unread, clickEnabled = !dragActive, onClick = onClick)
        }
    }
}

@Composable
private fun PinnedHeader(count: Int, copy: SessionOrderStrings) {
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 1.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(text = copy.pinnedSection, fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color(0xFF374151), maxLines = 1, overflow = TextOverflow.Ellipsis)
        Box(modifier = Modifier.width(8.dp))
        Text(text = copy.countLabel(count), fontSize = 11.sp, color = UiColors.TEXT_TERTIARY)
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
private fun SessionCard(s: SessionView, showActive: Boolean, unread: Boolean, clickEnabled: Boolean = true, onClick: () -> Unit) {
    // 需求方追加①：紧凑卡片——上下内边距 8dp（原 14）、行距 2dp（原 6）、标题 14sp（原 15）、副标题 11sp（原 12）
    Column(
        modifier = Modifier.fillMaxWidth().background(UiColors.CARD, RoundedCornerShape(10.dp)).clickable(enabled = clickEnabled, onClick = onClick)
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
            // 0.4.4：显示时间 = 最新消息时间（lastMessageAt 优先），回退 updatedAt（与详情最新消息一致）。
            Text(text = SessionTexts.LAST_ACTIVE_PREFIX + SessionListLogic.formatTime(SessionListLogic.sessionListDisplayTime(s), System.currentTimeMillis()), fontSize = 11.sp, color = UiColors.TEXT_SECONDARY)
            Box(modifier = Modifier.weight(1f))
            if (s.running) Text(text = SessionTexts.RUNNING_BADGE, fontSize = 10.sp, color = UiColors.SUCCESS)
        }
    }
}
