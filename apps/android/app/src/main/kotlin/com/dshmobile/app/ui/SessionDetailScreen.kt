package com.dshmobile.app.ui

import android.Manifest
import android.content.pm.PackageManager
import android.util.Base64
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.core.content.ContextCompat
import android.graphics.BitmapFactory
import com.dshmobile.app.image.ImageCompressor
import com.dshmobile.app.model.BottomPullRefreshMachine
import com.dshmobile.app.model.ChatAutoRefreshMachine
import com.dshmobile.app.model.ChatInitialBottomGate
import com.dshmobile.app.model.ChatMessage
import com.dshmobile.app.model.ChatMessageListTracker
import com.dshmobile.app.model.ComposerLogic
import com.dshmobile.app.model.DetailActionCopy
import com.dshmobile.app.model.ImageDraftLogic
import com.dshmobile.app.model.MessageListLogic
import com.dshmobile.app.model.MessageLogic
import com.dshmobile.app.model.MessageState
import com.dshmobile.app.model.PickedImage
import com.dshmobile.app.model.SessionHeaderLogic
import com.dshmobile.app.model.UiTexts
import com.dshmobile.app.model.VoiceModeCopy
import com.dshmobile.app.model.VoiceSend
import com.dshmobile.app.model.VoiceSendMachine
import com.dshmobile.app.model.WavEncoder
import com.dshmobile.app.state.AppViewModel
import com.dshmobile.app.state.ErrorCodes
import com.dshmobile.app.voice.AudioRecorder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.Locale

private const val OLDER_EDGE_KEY = "__chat_older_edge__"

private fun decodeImage(base64: String?): ImageBitmap? {
    if (base64.isNullOrEmpty()) return null
    return try {
        val bytes = Base64.decode(base64, Base64.DEFAULT)
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
    } catch (_: Exception) { null }
}

@Composable
fun SessionDetailScreen(vm: AppViewModel, sessionId: String, onBack: () -> Unit, onOpenSettings: () -> Unit) {
    val state by vm.state.collectAsState()
    val controller = vm.controller
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val recorder = vm.recorder

    // ---- 聊天式消息列表：升序（旧顶/最新底）、到底跟随、上翻预加载、底部下拉/定时刷新 ----
    val tracker = remember { ChatMessageListTracker() }
    val autoRefresh = remember { ChatAutoRefreshMachine(MessageListLogic.CHAT_AUTO_REFRESH_INTERVAL_MS) }
    val pullMachine = remember { BottomPullRefreshMachine() }
    val initialBottomGate = remember { ChatInitialBottomGate() }
    val listState = rememberLazyListState()
    var showNewMessages by remember { mutableStateOf(false) }
    var unseenCount by remember { mutableIntStateOf(0) }
    var initialScrollDone by remember { mutableStateOf(false) }
    /** 滚底请求序号：每次请求（首开/跟随/自己发送/回底）递增，由独立 LaunchedEffect 等待布局就绪后滚底。 */
    var bottomScrollRequest by remember { mutableIntStateOf(0) }
    var anchorKey by remember { mutableStateOf<Any?>(null) }
    var anchorOffset by remember { mutableIntStateOf(0) }
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    var pullPhase by remember { mutableStateOf(MessageListLogic.PULL_IDLE) }
    var pullDistance by remember { mutableFloatStateOf(0f) }
    val bottomThresholdPx = with(density) { MessageListLogic.BOTTOM_THRESHOLD_DP.dp.roundToPx() }
    val displayMessages = remember(state.messages) { MessageListLogic.sortOldestFirst(state.messages) }
    val activeSessionId = state.currentSessionId.ifEmpty { sessionId }
    val lifecycleOwner = LocalLifecycleOwner.current
    var foreground by remember {
        mutableStateOf(lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
    }

    /** 是否已在最新消息底部（最后一项可见，且距底部不超过 4dp；空列表视为在底部）。 */
    fun isAtBottomNow(): Boolean {
        val info = listState.layoutInfo
        if (info.totalItemsCount == 0) return true
        val last = info.visibleItemsInfo.lastOrNull() ?: return false
        val viewportEnd = info.viewportEndOffset - info.afterContentPadding
        return last.index == info.totalItemsCount - 1 &&
            last.offset + last.size <= viewportEnd + bottomThresholdPx
    }

    fun syncPullState() {
        pullPhase = pullMachine.phase()
        pullDistance = pullMachine.pullDistance()
    }

    /**
     * 滚到最新（底部）：先等 LazyColumn 用当前消息完成布局（项数 == 消息数 + 顶部更早边界项），
     * 再定位最后一项，最后把最后一项底边对齐视口底边（兼容超长最后一条）。
     * 返回 true 表示已完成末项定位（调用方据此标记首滚完成/允许上翻预加载）。
     * 不能直接读旧 layoutInfo：历史刚到达当帧布局可能仍是 0 项/上一会话，直接返回会停在页首
     * （CH-A 分页测试-02 首次打开停在已加载页首的根因）。
     */
    suspend fun scrollToLatest(): Boolean {
        val lastIndex = withTimeoutOrNull(2000L) {
            snapshotFlow {
                val info = listState.layoutInfo
                val s = controller.state.value
                val count = s.messages.size
                if (count <= 0) return@snapshotFlow null
                val hasOlderEdge = MessageListLogic.olderEdgeText(s.historyHasMore, s.historyLoading, count).isNotEmpty()
                MessageListLogic.chatBottomReadyLastIndex(info.totalItemsCount, count, hasOlderEdge)
            }.filterNotNull().first()
        } ?: return false
        listState.scrollToItem(lastIndex)
        // 等布局给出最后一项几何信息后再对齐底边（scrollToItem 后首次读取 layoutInfo 可能仍是旧布局）。
        val last = withTimeoutOrNull(1000L) {
            snapshotFlow {
                val info = listState.layoutInfo
                info.visibleItemsInfo.lastOrNull { it.index == lastIndex && info.totalItemsCount == lastIndex + 1 }
            }.filterNotNull().first()
        }
        if (last != null) {
            val info = listState.layoutInfo
            val viewportEnd = info.viewportEndOffset - info.afterContentPadding
            val delta = last.offset + last.size - viewportEnd
            if (delta > 0) listState.scrollBy(delta.toFloat())
        }
        return true
    }

    /**
     * 手动（底部下拉/头部刷新）与定时自动刷新的统一入口：
     * 同一时刻只发一个 controller.refreshLatestMessages 请求；手动在自动在途时合流等待同一结果。
     */
    fun launchRefresh(source: String) {
        val action = autoRefresh.begin(source, System.currentTimeMillis())
        if (action == MessageListLogic.REFRESH_BEGIN_IGNORED) return
        if (source == MessageListLogic.REFRESH_SOURCE_MANUAL) {
            pullMachine.beginRefreshing()
            syncPullState()
        }
        if (action == MessageListLogic.REFRESH_BEGIN_JOINED) return
        scope.launch {
            val sid = controller.state.value.currentSessionId
            var ok = false
            try {
                ok = controller.refreshLatestMessages()
            } catch (_: Exception) {
                ok = false
            }
            if (controller.state.value.currentSessionId != sid) ok = false
            val finish = autoRefresh.finish(ok, System.currentTimeMillis())
            val wasManual = finish.source == MessageListLogic.REFRESH_SOURCE_MANUAL || finish.manualJoined
            if (wasManual) {
                if (pullMachine.isRefreshing()) pullMachine.finish(ok)
                syncPullState()
            }
        }
    }

    /** 自己发送（文字/图片/语音自动发送）：立即滚到底部并清除“有新消息”。 */
    fun noteOwnSendAndReveal() {
        tracker.noteOwnSend()
        showNewMessages = false
        unseenCount = 0
        anchorKey = null
        bottomScrollRequest++
    }

    /** 点击“有新消息 · 回到底部”：清提示并滚到最新。 */
    fun jumpToBottomAndClear() {
        tracker.jumpToBottom()
        showNewMessages = false
        unseenCount = 0
        anchorKey = null
        anchorOffset = 0
        bottomScrollRequest++
    }

    /** 头部“刷新”：与底部下拉共用同一手动刷新入口（不重置已加载历史）。 */
    fun refreshDetail() {
        launchRefresh(MessageListLogic.REFRESH_SOURCE_MANUAL)
    }

    // ---- 语音状态机 + UI 态 ----
    val machine = remember { VoiceSendMachine() }
    // 语音发送方式（设置→语音：hold 按住说话 默认 / tap 按一下说话）
    val voiceMode = VoiceSend.normalizeVoiceSendMode(state.settings.voiceSendMode)
    val voiceCopy = remember { VoiceModeCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    var lastVoiceMode by remember { mutableStateOf<String?>(null) }
    var phase by remember { mutableStateOf(VoiceSend.PHASE_IDLE) }
    var cancelArmed by remember { mutableStateOf(false) }
    var feedback by remember { mutableStateOf("") }
    var feedbackKind by remember { mutableStateOf("none") }
    var elapsedMs by remember { mutableLongStateOf(0L) }
    var level by remember { mutableStateOf(0f) }
    var downAt by remember { mutableLongStateOf(0L) }
    var pendingPermission by remember { mutableStateOf(false) }

    // ---- 输入/图片/弹层 ----
    val detailCopy = remember { DetailActionCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    var inputText by remember { mutableStateOf(TextFieldValue("")) }
    /** 草稿已按当前会话加载完成（避免切换会话瞬间把旧文本写到新会话）。 */
    var draftSessionId by remember { mutableStateOf("") }
    /** 发送点击清空 UI（草稿保留到 accepted compare-and-clear）：空文本变化不自动删草稿。 */
    var clearedBySend by remember { mutableStateOf(false) }
    val inputFocusRequester = remember { FocusRequester() }
    var localError by remember { mutableStateOf("") }
    val pendingImages = remember { mutableStateListOf<PickedImage>() }
    var previewIndex by remember { mutableStateOf(-1) }

    fun syncVoice() {
        phase = machine.current()
        cancelArmed = machine.isCancelArmed()
        feedback = machine.feedbackText()
        feedbackKind = machine.feedbackKindText()
    }

    fun resetMeter() { elapsedMs = 0L; level = 0f }

    val permissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        pendingPermission = false
        if (granted) {
            if (machine.current() == VoiceSend.PHASE_RECORDING) recorder.start()
            else if (machine.isTranscribing()) {
                recorder.cancel()
                machine.recorderFailed(VoiceSend.EMPTY_CAPTURE_TEXT)
                resetMeter(); syncVoice()
            }
        } else {
            recorder.cancel()
            if (machine.current() != VoiceSend.PHASE_IDLE) machine.permissionDenied()
            resetMeter(); syncVoice()
        }
    }

    fun onVoiceDown() {
        val st = controller.state.value
        val usable = (sessionId.isNotEmpty() || st.currentSessionId.isNotEmpty() || st.draftSession) && !st.currentSessionArchived
        val gate = VoiceSend.voicePressGate(usable, st.currentSessionArchived, machine.current())
        if (gate != "start") {
            val blocked = VoiceSend.voicePressBlockedMessage(gate)
            if (blocked.isNotEmpty()) localError = blocked
            return
        }
        localError = ""
        resetMeter()
        if (!machine.pressStart()) return
        downAt = System.currentTimeMillis()
        syncVoice()
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            recorder.start()
        } else {
            pendingPermission = true
            permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    fun onVoiceMove(dyDp: Float) {
        if (machine.current() != VoiceSend.PHASE_RECORDING) return
        machine.move(dyDp.toDouble())
        cancelArmed = machine.isCancelArmed()
    }

    fun onVoiceUp() {
        val action = machine.release()
        when (action) {
            "cancel" -> { recorder.cancel(); resetMeter(); syncVoice() }
            "transcribe" -> { resetMeter(); syncVoice(); recorder.stop() }
            else -> syncVoice()
        }
    }

    fun onVoiceCancel() {
        recorder.cancel()
        machine.cancelByGesture()
        pendingPermission = false
        resetMeter()
        syncVoice()
    }

    fun onVoiceAutoStop() {
        val action = machine.autoStop()
        if (action == "transcribe") {
            resetMeter(); syncVoice(); recorder.stop()
        } else {
            recorder.cancel(); resetMeter(); syncVoice()
        }
    }

    /** tap 模式单次点击：idle→开始录音；recording→停止并走既有转写→自动发送；transcribing/其它→忽略。 */
    fun onVoiceTap() {
        // 读状态机实时状态（不依赖文案重组帧的 phase 快照），确保一次点击只产生一个动作。
        when (VoiceSend.tapVoiceAction(machine.current())) {
            "start" -> onVoiceDown()
            "stop" -> onVoiceUp()
            else -> {}
        }
    }

    // 切换语音发送方式：仅当模式实际变化且当前有进行中的录音/转写时取消并复位（不残留半录音/不发送半截音频）；
    // 首次进入 lastVoiceMode=null 不触发取消。切回 idle 后下一次交互按新模式工作。
    LaunchedEffect(voiceMode) {
        val prev = lastVoiceMode
        lastVoiceMode = voiceMode
        if (prev != null && prev != voiceMode && machine.current() != VoiceSend.PHASE_IDLE) {
            onVoiceCancel()
        }
    }

    // 图片选择（Photo Picker / 系统选择器；缩放到 ≤2048px 并重编码 JPEG 去 EXIF/GPS）
    val imagePicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(ImageDraftLogic.MAX_COUNT)) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val picked = withContext(Dispatchers.IO) { uris.mapNotNull { uri -> ImageCompressor.compress(context, uri) } }
            if (picked.isEmpty()) { localError = "取图失败"; return@launch }
            val before = pendingImages.size
            val merged = ImageDraftLogic.appendDraftImages(pendingImages.toList(), picked)
            pendingImages.clear(); pendingImages.addAll(merged)
            if (merged.size == before) {
                localError = ImageDraftLogic.TOO_MANY_TEXT
            } else {
                localError = ""
                if (previewIndex >= merged.size) previewIndex = -1
            }
        }
    }

    fun sendWithImages(text: String) {
        if (pendingImages.isEmpty()) return
        if (!ComposerLogic.canSendText(text)) return
        val summary = ImageDraftLogic.summarizeDraft(pendingImages.toList())
        if (!summary.canSend) { localError = ImageDraftLogic.OVER_LIMIT_TEXT; return }
        localError = ""
        val imgs = pendingImages.toList()
        pendingImages.clear(); previewIndex = -1
        noteOwnSendAndReveal()
        vm.launch { controller.sendText(text, imgs) }
    }

    fun sendPlainText(text: String) {
        if (text.trim().isEmpty()) return
        if (!ComposerLogic.canSendText(text)) return
        noteOwnSendAndReveal()
        vm.launch { controller.sendText(text) }
    }

    // 详情页可见登记（0.2.4 同步）：已读推进（打开即清未读）+ 自动朗读 r4 页面门。
    // 页面可见期间登记；退出组合/切后台即解除（回到列表页后新回复计未读）。
    DisposableEffect(sessionId, foreground) {
        if (foreground) controller.noteSessionDetailShown(sessionId) else controller.noteSessionDetailHidden(sessionId)
        onDispose { controller.noteSessionDetailHidden(sessionId) }
    }

    // 打开会话：每次进入/切换会话重置首开滚底闸门；非当前会话时加载历史；并从控制器取该会话草稿初始化输入框
    LaunchedEffect(sessionId) {
        initialBottomGate.enter(sessionId)
        initialScrollDone = false
        val draft: String
        if (sessionId.isEmpty()) {
            // P0 懒创建：本地草稿详情（不调用 session.create/openSession/history；首次发送时才创建）；
            // 再次点击“新建会话”自动载入未提交的新会话草稿（独立 key；无草稿空白）
            if (!controller.state.value.draftSession || controller.state.value.currentSessionId.isNotEmpty()) controller.openDraftSession()
            draft = controller.state.value.newSessionDraft
        } else {
            draft = controller.draftFor(sessionId)
            if (controller.state.value.currentSessionId != sessionId) controller.openSession(sessionId)
        }
        inputText = TextFieldValue(draft, selection = TextRange(draft.length))
        clearedBySend = false
        draftSessionId = sessionId
    }

    // P0 新会话草稿发送成功（accepted 后 controller 清空 newSessionDraft）→ 清 UI 输入；失败时草稿保留不为空，输入不清
    LaunchedEffect(sessionId, state.newSessionDraft, state.currentSessionId) {
        if (sessionId.isEmpty() && state.currentSessionId.isNotEmpty() &&
            state.newSessionDraft.isEmpty() && inputText.text.isNotBlank()) {
            inputText = TextFieldValue("")
            clearedBySend = true
        }
    }

    // 草稿自动保存：输入变化 350ms 去抖后写入控制器/DataStore；
    // 发送点击清空 UI 后的空文本不在此删除草稿（由 accepted compare-and-clear 负责，失败/超时保留）。
    LaunchedEffect(sessionId, draftSessionId, inputText.text) {
        if (draftSessionId != sessionId) return@LaunchedEffect
        val text = inputText.text
        if (sessionId.isEmpty()) {
            // P0 新会话草稿：独立 key 持久化（不与已有 server sessionId 绑定）；空/仅空白不留草稿
            if (text.isEmpty() && clearedBySend) return@LaunchedEffect
            if (text == controller.state.value.newSessionDraft) return@LaunchedEffect
            delay(350L)
            controller.saveNewSessionDraft(text)
            return@LaunchedEffect
        }
        if (text.isEmpty() && clearedBySend) return@LaunchedEffect
        if (text == controller.draftFor(sessionId)) return@LaunchedEffect
        delay(350L)
        val clamped = controller.saveDraft(sessionId, text)
        if (clamped) context.toast(detailCopy.draftTooLongHint)
    }

    // 草稿 flush：切换会话/返回/页面销毁前把当前输入写入控制器并持久化（不丢最后一次去抖窗口内编辑）
    DisposableEffect(sessionId) {
        onDispose {
            val sid = sessionId
            val text = inputText.text
            if (sid.isEmpty()) {
                // P0 新会话草稿：未提交输入返回时 flush 到独立 key（空/仅空白不留草稿）
                if (!(text.isEmpty() && clearedBySend)) {
                    vm.launch { controller.saveNewSessionDraft(text) }
                }
            } else if (draftSessionId == sid) {
                if (!(text.isEmpty() && clearedBySend)) {
                    vm.launch { controller.saveDraft(sid, text) }
                }
            }
        }
    }

    // 相对时间页级时钟：每 30s 刷新一次（对齐 Harmony nowMs），组合销毁即取消。
    LaunchedEffect(Unit) {
        while (true) {
            delay(30_000L)
            nowMs = System.currentTimeMillis()
        }
    }

    // 页面可见性：ON_RESUME 启动定时异步刷新，ON_PAUSE/ON_STOP 停止 timer；退出组合由 LaunchedEffect 取消失效。
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> foreground = true
                Lifecycle.Event.ON_PAUSE, Lifecycle.Event.ON_STOP -> foreground = false
                else -> {}
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // 消息快照 → tracker：首载/切会话默认回到底部；底部新消息跟随；上翻旧消息不拉走并显示浮钮；
    // 自己发送强制滚底；加载更旧/状态更新/乐观确认不误报；刷新/旧历史不重置已加载内容。
    LaunchedEffect(activeSessionId, displayMessages) {
        val update = tracker.onMessages(activeSessionId, displayMessages)
        if (update.sessionChanged) initialScrollDone = false
        showNewMessages = update.showNewMessages
        unseenCount = update.unseenCount
        if (update.shouldScrollToBottom) {
            anchorKey = null
            // 仅登记滚底请求：实际滚动在独立 LaunchedEffect 中等待 LazyColumn 布局就绪后再执行
            // （历史刚到达当帧 layoutInfo 可能仍是旧值/上一会话，见 scrollToLatest 注释）。
            if (displayMessages.isNotEmpty()) bottomScrollRequest++
        } else if (!update.sessionChanged) {
            // 上翻历史加载更旧（前插）时按稳定内容 key 恢复原首项及其偏移；Compose key 锚定 + 此处双保险。
            val key = anchorKey
            if (key != null) {
                val newIndex = if (key == OLDER_EDGE_KEY) {
                    0
                } else {
                    val messageIndex = displayMessages.indexOfFirst { MessageListLogic.messageRenderKey(it) == key }
                    if (messageIndex >= 0) messageIndex + 1 else -1
                }
                if (newIndex >= 0 && listState.firstVisibleItemIndex != newIndex) {
                    listState.scrollToItem(newIndex, anchorOffset.coerceAtLeast(0))
                }
            }
        }
    }

    // 滚底执行：等布局项数与当前消息一致 → scrollToItem(末项) → 对齐末项底边；
    // 真正完成后才标记首滚完成（允许上翻预加载）。请求/会话变化会取消旧等待并重跑。
    LaunchedEffect(activeSessionId, bottomScrollRequest) {
        if (bottomScrollRequest <= 0) return@LaunchedEffect
        if (initialBottomGate.currentSessionId() != activeSessionId) return@LaunchedEffect
        val ok = scrollToLatest()
        if (ok) {
            initialBottomGate.markDone(activeSessionId)
            initialScrollDone = true
        }
    }

    // 仅在用户实际滚动时更新“是否在底部”、浮钮与上翻锚点；数据插入引起的 index 变化不当作滚动。
    LaunchedEffect(listState, activeSessionId) {
        snapshotFlow {
            Triple(
                listState.firstVisibleItemIndex,
                listState.firstVisibleItemScrollOffset,
                listState.isScrollInProgress,
            )
        }.collect { (index, offset, scrolling) ->
            if (!scrolling) return@collect
            val atBottom = isAtBottomNow()
            if (tracker.currentSessionId() == activeSessionId) {
                tracker.noteAtBottom(atBottom)
                showNewMessages = tracker.shouldShowNewMessages()
                unseenCount = tracker.unseen()
            }
            val key = listState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }?.key
            if (key != null) {
                anchorKey = key
                anchorOffset = offset
            }
        }
    }

    // 上翻预加载更旧一屏：仅用户滚动到顶部附近（首可见项 0/1，含顶部提示项）且不在底部时触发；
    // controller.loadEarlierMessages 内部按 cursor/historyLoading 防重入，加载中/无更早不重复请求。
    LaunchedEffect(listState, activeSessionId, initialScrollDone) {
        snapshotFlow { listState.firstVisibleItemIndex to listState.isScrollInProgress }
            .collect { (firstVisible, scrolling) ->
                if (!scrolling) return@collect
                val st = controller.state.value
                if (tracker.currentSessionId() == activeSessionId &&
                    MessageListLogic.shouldPreloadOlder(
                        st.historyHasMore,
                        st.historyLoading,
                        st.messages.size,
                        firstVisible,
                        isAtBottomNow(),
                        initialScrollDone,
                    )
                ) {
                    vm.launch { controller.loadEarlierMessages() }
                }
            }
    }

    // 底部 overscroll 真越界（需求④：底部向上拽刷新）：Compose 向上拖拽（向列表末端继续滚动）为负 y；
    // 仅 LazyColumn 无法继续向下滚动时 onPostScroll 的剩余负 y 取反后进入状态机（正=加深）。
    // 非底部/未 armed（触摸按下时不在底部）不累计；向下拖拽（回向旧消息）自动抵消取消。
    val bottomPullConnection = remember(listState, pullMachine, density) {
        object : NestedScrollConnection {
            // 反向（向旧消息方向、向下拖拽）滚动时即使 LazyColumn 消费了全部位移，也取消已累计的越界拉动，避免松手误触。
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.UserInput && available.y > 0f && pullMachine.pullDistance() > 0f) {
                    pullMachine.onOverscroll(-MessageListLogic.BOTTOM_PULL_MAX_DP.toFloat())
                    syncPullState()
                }
                return Offset.Zero
            }

            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.UserInput) {
                    pullMachine.onOverscroll(-available.y / density.density)
                    syncPullState()
                }
                return Offset.Zero
            }
        }
    }

    // 定时异步刷新：仅前台页面运行；到点且连接已认证、无历史分页在途时触发；失败静默退避；
    // 手动刷新在途时 auto begin 返回 ignored，自动在途时手动 begin 合流，不并发重复请求。
    LaunchedEffect(activeSessionId, foreground) {
        if (!foreground || activeSessionId.isEmpty()) {
            autoRefresh.stop()
            return@LaunchedEffect
        }
        autoRefresh.start(System.currentTimeMillis())
        try {
            while (isActive) {
                val now = System.currentTimeMillis()
                val remain = autoRefresh.msUntilDue(now)
                if (remain < 0L) {
                    delay(250L)
                    continue
                }
                if (remain > 0L) {
                    delay(remain.coerceAtMost(1000L) + 10L)
                    continue
                }
                val st = controller.state.value
                if (st.currentSessionId != activeSessionId) {
                    autoRefresh.deferBy(now, 3000L)
                    continue
                }
                if (st.connection != "authenticated") {
                    autoRefresh.finish(false, now)
                    continue
                }
                if (st.historyLoading) {
                    autoRefresh.deferBy(now, 3000L)
                    continue
                }
                launchRefresh(MessageListLogic.REFRESH_SOURCE_AUTO)
                delay(100L)
            }
        } finally {
            autoRefresh.stop()
        }
    }

    // 录音回调绑定（主线程回调）；页面退出立即取消并丢弃音频
    DisposableEffect(Unit) {
        recorder.setCallbacks(object : AudioRecorder.Callbacks {
            override fun onElapsed(elapsedMsCb: Long) {}
            override fun onLevel(levelCb: Float) { if (machine.current() == VoiceSend.PHASE_RECORDING) level = levelCb }
            override fun onAutoStop() { onVoiceAutoStop() }
            override fun onRecorded(pcm: ByteArray, durationMs: Long) {
                if (!machine.isTranscribing()) return
                val token = machine.activeToken()
                scope.launch {
                    try {
                        val text = controller.transcribe(pcm, durationMs)
                        val decision = machine.transcribeSucceeded(text, token)
                        if (decision == "send") {
                            localError = ""
                            syncVoice()
                            noteOwnSendAndReveal()
                            controller.sendText(text.trim())
                        } else {
                            syncVoice()
                        }
                    } catch (e: Exception) {
                        machine.transcribeFailed(ErrorCodes.of(e), token)
                        syncVoice()
                    } finally {
                        pcm.fill(0)
                    }
                }
            }
            override fun onFailed(kind: String, message: String) {
                if (machine.current() == VoiceSend.PHASE_IDLE) return
                when (kind) {
                    "permission_denied" -> machine.permissionDenied()
                    "too_short" -> machine.tooShort()
                    else -> machine.recorderFailed(message)
                }
                resetMeter(); syncVoice()
            }
        })
        onDispose {
            tracker.reset()
            showNewMessages = false
            recorder.cancel()
            machine.cancel()
            recorder.setCallbacks(null)
        }
    }

    // 录音计时（按住态每 80ms 刷新，60s 封顶）
    LaunchedEffect(phase) {
        if (phase == VoiceSend.PHASE_RECORDING) {
            while (machine.current() == VoiceSend.PHASE_RECORDING) {
                val e = System.currentTimeMillis() - downAt
                elapsedMs = e.coerceIn(0L, VoiceSend.MAX_RECORD_MS)
                delay(80)
            }
        } else {
            elapsedMs = 0L
        }
    }

    val archived = state.currentSessionArchived
    // P0 懒创建：草稿详情（未创建/已懒创建绑定 currentSessionId）均允许发送
    val usable = (sessionId.isNotEmpty() || state.currentSessionId.isNotEmpty() || state.draftSession) && !archived

    /**
     * 引用某条消息到输入框：追加到既有草稿后（保留原草稿原样），光标置末尾并请求焦点；
     * 同步保存草稿；按「消息截断 → 截断提示；否则原有草稿非空 → 追加提示；否则 → 引用成功提示」toast。
     * 归档只读（usable=false）或空正文不执行。
     */
    fun replyTo(message: ChatMessage) {
        if (!usable || message.text.isEmpty()) return
        val existing = inputText.text
        val newText = ComposerLogic.appendQuote(existing, message.text)
        inputText = TextFieldValue(newText, selection = TextRange(newText.length))
        clearedBySend = false
        vm.launch {
            val clamped = controller.saveDraft(sessionId, newText)
            if (clamped) context.toast(detailCopy.draftTooLongHint)
        }
        val hint = when {
            message.truncated -> detailCopy.quoteTruncatedHint
            existing.isNotEmpty() -> detailCopy.quoteAppendedHint
            else -> detailCopy.quoteDoneHint
        }
        context.toast(hint)
        runCatching { inputFocusRequester.requestFocus() }
    }

    val statusText = MessageLogic.statusText(state.messages)
    // 2026-12-24：头部 session ID 取路由会话（空则回落当前会话）；下方一行显示当前会话主题（空/加载中兜底）。
    val headerSessionId = sessionId.ifEmpty { state.currentSessionId }
    val headerTitle = SessionHeaderLogic.sessionTitle(
        state.sessions, headerSessionId, UiTexts.DETAIL_SESSION_FALLBACK, UiTexts.NO_SESSION_SELECTED
    )

    Column(modifier = Modifier.fillMaxSize().imePadding()) {
        // 顶栏
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PillButton(text = UiTexts.BACK, onClick = onBack, primary = false)
            Column(modifier = Modifier.weight(1f).padding(horizontal = 10.dp), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                // 2026-12-24：标题 17→16sp；session ID 移到标题右侧同一行（长 ID 单行省略，不挤压标题）。
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        text = UiTexts.DETAIL_TITLE, fontSize = 16.sp, fontWeight = FontWeight.Bold,
                        color = UiColors.TEXT, maxLines = 1,
                    )
                    Text(
                        text = if (headerSessionId.isNotEmpty()) SessionHeaderLogic.sessionDisplayId(headerSessionId) else "",
                        fontSize = 11.sp, color = UiColors.TEXT_TERTIARY, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
                    )
                }
                // 下方一行：当前会话主题（title 为空/加载中 → 「会话」兜底；未选会话 → 「未选择会话」）。
                Text(
                    text = headerTitle, fontSize = 12.sp, color = UiColors.TEXT_SECONDARY,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.fillMaxWidth(),
                )
            }
            PillButton(text = UiTexts.REFRESH, onClick = { refreshDetail() }, enabled = sessionId.isNotEmpty(), primary = false)
        }

        if (archived) StatusBanner(UiTexts.READONLY_ARCHIVED, "warn")
        if (statusText.isNotEmpty()) StatusBanner(statusText, MessageLogic.statusLevel(statusText))
        if (state.tts.speaking) {
            StatusBanner(UiTexts.TTS_SPEAKING_BANNER, "info")
            Row(modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 2.dp)) {
                PillButton(text = UiTexts.STOP_TTS, onClick = { controller.stopTts() }, primary = false)
            }
        }
        if (state.tts.error.isNotEmpty()) StatusBanner(state.tts.error, "warn")
        if (localError.isNotEmpty()) StatusBanner(localError, "error")
        if (feedback.isNotEmpty()) StatusBanner(feedback, if (feedbackKind == "error") "error" else "info")
        if (state.errorText.isNotEmpty()) StatusBanner(state.errorText, "error")

        // 消息列表：单一列表、升序（旧在上 / 最新在下）；稳定内容 key；默认滚到底部。
        Box(
            modifier = Modifier.fillMaxWidth().weight(1f)
                .nestedScroll(bottomPullConnection)
                .pointerInput(activeSessionId) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                        // 只有触摸按下时已在底部才 armed；中部/顶部不产生刷新手势（需求④：底部向上拽刷新）。
                        pullMachine.onTouchDown(down.position.y / density.density, isAtBottomNow())
                        syncPullState()
                        var finished = false
                        try {
                            while (true) {
                                val event = awaitPointerEvent(PointerEventPass.Final)
                                val change = event.changes.firstOrNull { it.id == down.id }
                                if (change == null) break
                                if (!change.pressed) {
                                    val action = pullMachine.onTouchUp()
                                    syncPullState()
                                    finished = true
                                    if (action == "refresh") launchRefresh(MessageListLogic.REFRESH_SOURCE_MANUAL)
                                    break
                                }
                            }
                        } finally {
                            if (!finished) {
                                pullMachine.onTouchCancel()
                                syncPullState()
                            }
                        }
                    }
                },
        ) {
            LazyColumn(
                state = listState,
                modifier = Modifier.fillMaxSize().padding(horizontal = 12.dp),
                contentPadding = PaddingValues(top = 4.dp, bottom = 4.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                // 顶部“更早”边界：上滑加载更早消息 / 正在加载更早消息… / 已到最早
                val olderEdgeText = MessageListLogic.olderEdgeText(
                    state.historyHasMore, state.historyLoading, displayMessages.size,
                )
                if (olderEdgeText.isNotEmpty()) {
                    item(key = OLDER_EDGE_KEY) {
                        val canLoadOlder = state.historyHasMore && !state.historyLoading
                        Text(
                            text = olderEdgeText, fontSize = 12.sp, color = UiColors.TEXT_SECONDARY,
                            modifier = Modifier.fillMaxWidth()
                                .then(
                                    if (canLoadOlder) {
                                        Modifier.clickable { vm.launch { controller.loadEarlierMessages() } }
                                    } else {
                                        Modifier
                                    },
                                )
                                .padding(top = 6.dp, bottom = 6.dp),
                            textAlign = TextAlign.Center,
                        )
                    }
                }
                items(displayMessages, key = { m -> MessageListLogic.messageRenderKey(m) }) { m ->
                    MessageBubble(
                        message = m,
                        nowMs = nowMs,
                        imageData = state.imageData,
                        readAloudEnabled = state.settings.ttsReadMode != "off",
                        onLoadImage = { ref -> vm.launch { controller.loadAttachment(sessionId, ref) } },
                        onReadAloud = { controller.readAloud(m.text) },
                        onRetry = { vm.launch { controller.retryMessage(m.localId) } },
                        replyEnabled = usable,
                        onReply = { replyTo(m) },
                    )
                }
            }

            // 首次加载/空态：加载中或无消息时在列表区域居中提示；有错误不显示空态。
            if (state.historyLoading && displayMessages.isEmpty()) {
                Text(
                    text = UiTexts.LOADING_HISTORY, fontSize = 13.sp, color = UiColors.TEXT_SECONDARY,
                    modifier = Modifier.align(Alignment.Center),
                )
            } else {
                val emptyText = MessageListLogic.messageListEmptyText(state.historyLoading, state.errorText, displayMessages.size)
                if (emptyText.isNotEmpty()) {
                    Text(
                        text = emptyText, fontSize = 13.sp, color = UiColors.TEXT_SECONDARY,
                        modifier = Modifier.align(Alignment.Center),
                    )
                }
            }

            // 底部悬浮“有新消息 · 回到底部”：仅上翻阅读且有新消息时显示；点击回到底部并清除。
            if (showNewMessages) {
                PillButton(
                    text = MessageListLogic.newMessagesButtonText(unseenCount),
                    onClick = { jumpToBottomAndClear() },
                    primary = true,
                    modifier = Modifier.align(Alignment.BottomCenter)
                        .padding(bottom = if (pullPhase != MessageListLogic.PULL_IDLE) 44.dp else 12.dp),
                )
            }

            // 需求⑤：右缘 ↑/↓ 边缘跳转浮钮（默认隐藏；离开顶部/底部阈值才显示对应按钮；
            // 贴右边缘避开滚动条与输入区；跳转用 animateScrollToItem 滚动动画锚点定位，禁瞬移长滚动）。
            val edgeJump = MessageListLogic.chatEdgeJumpVisibility(
                listState.firstVisibleItemIndex,
                isAtBottomNow(),
                displayMessages.size,
            )
            if (edgeJump.showUp || edgeJump.showDown) {
                val hasOlderEdge = MessageListLogic.olderEdgeText(
                    state.historyHasMore, state.historyLoading, displayMessages.size,
                ).isNotEmpty()
                fun jumpToEdge(direction: String) {
                    val target = MessageListLogic.chatEdgeJumpTargetIndex(direction, displayMessages.size, hasOlderEdge)
                    if (target >= 0) scope.launch { listState.animateScrollToItem(target) }
                }
                Column(
                    modifier = Modifier.align(Alignment.BottomEnd).padding(end = 6.dp, bottom = 54.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    horizontalAlignment = Alignment.End,
                ) {
                    if (edgeJump.showUp) {
                        Box(
                            modifier = Modifier.size(32.dp)
                                .background(Color(0xFFE5E7EB), CircleShape)
                                .clickable { jumpToEdge("up") },
                            contentAlignment = Alignment.Center,
                        ) { Text("↑", fontSize = 14.sp, color = Color(0xFF1F2937)) }
                    }
                    if (edgeJump.showDown) {
                        Box(
                            modifier = Modifier.size(32.dp)
                                .background(Color(0xFFE5E7EB), CircleShape)
                                .clickable { jumpToEdge("down") },
                            contentAlignment = Alignment.Center,
                        ) { Text("↓", fontSize = 14.sp, color = Color(0xFF1F2937)) }
                    }
                }
            }

            // 底部上拉刷新指示（需求④，叠加在列表底部，不压缩列表高度，避免出现指示器时破坏底部 overscroll）：
            // 再继续向上越界超过 56dp 显示“松开刷新”，刷新中/失败提示；仅刷新状态显示。
            if (pullPhase != MessageListLogic.PULL_IDLE) {
                val indicatorHeight = (22f + pullDistance * 0.4f).coerceIn(22f, 60f).dp
                Row(
                    modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 6.dp).height(indicatorHeight),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = MessageListLogic.bottomPullHintText(pullPhase),
                        fontSize = 12.sp,
                        color = if (pullPhase == MessageListLogic.PULL_FAILED) UiColors.DANGER else UiColors.PRIMARY,
                    )
                }
            }
        }

        // 录音面板（按住态）
        if (phase == VoiceSend.PHASE_RECORDING) {
            Column(
                modifier = Modifier.fillMaxWidth().background(if (cancelArmed) Color(0xFFFEF2F2) else Color(0xFFFFF7ED)).padding(horizontal = 12.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = if (voiceMode == VoiceSend.MODE_TAP) voiceCopy.voiceTapRecordHint else VoiceSend.voiceRecordHint(cancelArmed),
                        fontSize = 13.sp, fontWeight = FontWeight.Medium,
                        color = if (cancelArmed) UiColors.DANGER else UiColors.PRIMARY, modifier = Modifier.weight(1f),
                    )
                    Text(text = VoiceSend.voiceProgressLabel(elapsedMs), fontSize = 13.sp, color = Color(0xFF374151))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(3.dp), verticalAlignment = Alignment.CenterVertically) {
                    for (i in 0 until 12) {
                        val h = (4 + level * (if (i % 3 == 0) 26 else 16)).toInt()
                        Box(
                            modifier = Modifier.width(5.dp).height((h.coerceAtLeast(4)).dp)
                                .background(if (cancelArmed) Color(0xFF9CA3AF) else Color(0xFFEF4444), RoundedCornerShape(2.dp)),
                        )
                    }
                }
                HintText(VoiceSend.AUTO_SEND_HINT_TEXT, UiColors.TEXT_SECONDARY, 11)
                HintText(VoiceSend.RECORD_PERMISSION_NOTE_TEXT, UiColors.TEXT_TERTIARY, 11)
            }
        }
        // 转写中
        if (phase == VoiceSend.PHASE_TRANSCRIBING) {
            Text(
                text = VoiceSend.TRANSCRIBING_DETAIL_TEXT, fontSize = 12.sp, color = UiColors.PRIMARY,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
            )
        }

        // 待发送图片
        if (pendingImages.isNotEmpty()) {
            val summary = ImageDraftLogic.summarizeDraft(pendingImages.toList())
            Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(text = ImageDraftLogic.summaryText(summary), fontSize = 12.sp, color = Color(0xFF374151))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    pendingImages.forEachIndexed { index, img ->
                        val bmp = remember(img.base64) { decodeImage(img.base64) }
                        Box(modifier = Modifier.size(72.dp)) {
                            if (bmp != null) {
                                Image(bitmap = bmp, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.size(72.dp).clip(RoundedCornerShape(8.dp)).clickable { previewIndex = if (previewIndex == index) -1 else index })
                            }
                            Box(
                                modifier = Modifier.align(Alignment.TopEnd).size(22.dp).background(UiColors.DANGER, RoundedCornerShape(11.dp)).clickable {
                                    pendingImages.removeAt(index)
                                    if (previewIndex == index) previewIndex = -1 else if (previewIndex > index) previewIndex -= 1
                                },
                                contentAlignment = Alignment.Center,
                            ) { Text("×", fontSize = 12.sp, color = Color.White) }
                        }
                    }
                }
                if (previewIndex in pendingImages.indices) {
                    val bmp = remember(pendingImages[previewIndex].base64) { decodeImage(pendingImages[previewIndex].base64) }
                    Column(
                        modifier = Modifier.fillMaxWidth().background(Color(0xFFF3F4F6), RoundedCornerShape(8.dp)).clickable { previewIndex = -1 }.padding(6.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        if (bmp != null) Image(bitmap = bmp, contentDescription = null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxWidth().height(220.dp))
                        HintText(ImageDraftLogic.LARGE_PREVIEW_TEXT, UiColors.TEXT_SECONDARY, 11)
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PillButton(text = UiTexts.SEND_IMAGES, onClick = { sendWithImages("") }, enabled = summary.canSend)
                    PillButton(text = UiTexts.CLEAR, onClick = { pendingImages.clear(); previewIndex = -1 }, primary = false)
                }
            }
        }

        // 发送上限（协议 MAX_TEXT_BYTES=32 KiB UTF-8）派生状态：超限可见红色提示 + 禁用发送（不清空输入）
        val composerTooLong = !ComposerLogic.canSendText(inputText.text)
        if (composerTooLong) {
            Text(
                text = detailCopy.composerTooLong,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = UiColors.DANGER,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 2.dp),
            )
        }

        // 输入栏：多行输入框 + 按住说话 + 图片 + 发送（多行时按钮底部对齐）
        Row(
            modifier = Modifier.fillMaxWidth().background(UiColors.CARD).padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            AppTextField(
                value = inputText,
                onValueChange = {
                    inputText = it
                    clearedBySend = false
                    if (localError.isNotEmpty()) localError = ""
                },
                placeholder = UiTexts.INPUT_PLACEHOLDER,
                enabled = usable,
                singleLine = false,
                minLines = 1,
                maxLines = 6,
                modifier = Modifier.weight(1f).focusRequester(inputFocusRequester),
            )
            // 语音按钮：按下立即触发（awaitEachGesture 无长按超时）；上滑 ≥60dp 进入取消态；转写中不禁用（状态机忽略重复事件）
            val voiceBg = when {
                phase == VoiceSend.PHASE_RECORDING -> if (cancelArmed) UiColors.DANGER_SOFT else UiColors.DANGER
                phase == VoiceSend.PHASE_TRANSCRIBING -> Color(0xFFDBEAFE)
                else -> UiColors.PRIMARY_SOFT
            }
            val voiceFg = when {
                phase == VoiceSend.PHASE_RECORDING -> if (cancelArmed) UiColors.DANGER else Color.White
                phase == VoiceSend.PHASE_TRANSCRIBING -> UiColors.PRIMARY
                usable -> UiColors.TEXT
                else -> UiColors.TEXT_TERTIARY
            }
            val voiceLabel = VoiceSend.voiceButtonLabelForMode(
                phase = phase,
                cancelArmed = if (voiceMode == VoiceSend.MODE_TAP) false else cancelArmed,
                mode = voiceMode,
                tapStopLabel = voiceCopy.voiceTapStopLabel,
            )
            // 防双触发：tap 模式只挂 clickable（不挂 pointerInput/onTouch）；hold 模式保留原 pointerInput 手势不变。
            val voiceInteraction = if (voiceMode == VoiceSend.MODE_TAP) {
                Modifier.clickable(enabled = usable) { onVoiceTap() }
            } else {
                Modifier.pointerInput(usable) {
                    if (!usable) return@pointerInput
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        val downY = down.position.y
                        var completed = false
                        try {
                            onVoiceDown()
                            while (true) {
                                val event = awaitPointerEvent()
                                val change = event.changes.firstOrNull { it.id == down.id }
                                if (change == null) break
                                if (!change.pressed) {
                                    completed = true
                                    onVoiceUp()
                                    change.consume()
                                    break
                                }
                                onVoiceMove((change.position.y - downY) / density.density)
                                change.consume()
                            }
                        } finally {
                            if (!completed) onVoiceCancel()
                        }
                    }
                }
            }
            Box(
                modifier = Modifier
                    .height(40.dp)
                    .semantics { contentDescription = if (voiceMode == VoiceSend.MODE_TAP) voiceCopy.voiceSendModeTap else "按住说话" }
                    .background(voiceBg, RoundedCornerShape(8.dp))
                    .then(voiceInteraction)
                    .padding(horizontal = 10.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(text = voiceLabel, fontSize = 13.sp, color = voiceFg)
            }
            PillButton(text = UiTexts.BUTTON_IMAGE, onClick = {
                imagePicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
            }, enabled = usable, primary = false)
            PillButton(text = UiTexts.BUTTON_SEND, onClick = {
                val t = inputText.text
                if (usable && t.trim().isNotEmpty() && ComposerLogic.canSendText(t)) {
                    // 已有会话：清空 UI 输入，草稿保留到 accepted 后 compare-and-clear（失败/超时保留）；
                    // P0 新会话（sessionId=""）：输入保留到发送成功（accepted 清空草稿后由效果清空 UI），失败不丢输入可重试
                    if (sessionId.isNotEmpty()) {
                        clearedBySend = true
                        inputText = TextFieldValue("")
                    }
                    if (pendingImages.isNotEmpty()) sendWithImages(t) else sendPlainText(t)
                }
            }, enabled = usable && inputText.text.trim().isNotEmpty() && !composerTooLong)
        }
    }
}

@Composable
private fun MessageBubble(
    message: com.dshmobile.app.model.ChatMessage,
    nowMs: Long,
    imageData: Map<String, String>,
    readAloudEnabled: Boolean,
    onLoadImage: (String) -> Unit,
    onReadAloud: () -> Unit,
    onRetry: () -> Unit,
    replyEnabled: Boolean,
    onReply: () -> Unit,
) {
    val copy = remember { DetailActionCopy.forLocale(Locale.getDefault().toLanguageTag()) }
    val isUser = message.role == "user"
    val senderLabel = MessageListLogic.messageSenderLabel(message.role)
    val senderBg = when (message.role) {
        "user" -> Color(0xFFDBEAFE)
        "assistant" -> Color(0xFFCCFBF1)
        else -> Color(0xFFE5E7EB)
    }
    val senderFg = when (message.role) {
        "user" -> Color(0xFF1D4ED8)
        "assistant" -> Color(0xFF0F766E)
        else -> Color(0xFF4B5563)
    }
    val timeLabel = MessageListLogic.formatMessageTime(message.time, nowMs)
    val assistantState = if (!isUser) MessageListLogic.messageStateLabel(message.state) else ""

    // 单一列表卡片：不按 user/assistant 分左右或分底色；角色只通过发送者胶囊区分。
    Column(
        modifier = Modifier.fillMaxWidth()
            .background(UiColors.CARD, RoundedCornerShape(12.dp))
            .border(1.dp, UiColors.BORDER, RoundedCornerShape(12.dp))
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                modifier = Modifier.background(senderBg, RoundedCornerShape(10.dp)).padding(horizontal = 8.dp, vertical = 2.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(text = senderLabel, fontSize = 11.sp, fontWeight = FontWeight.Medium, color = senderFg)
            }
            // 0.4.4 消息来源标记：用户消息气泡旁来源小图标。
            // 判据（与 MessageListLogic.messageSourceIcon 单测同源）：用户消息且 source=phone → 手机图标；
            // source=pc → 电脑图标；source 缺失（旧网关降级/合成注入/系统消息）或非 user 角色 → 无图标。
            // 样式对齐 PC Web UI dsh-source-indicator client.js（16dp 盒 / 12sp 字号 / 0.55 透明度）。
            if (isUser) {
                val sourceIcon = MessageListLogic.messageSourceIcon(message.role, message.source)
                if (sourceIcon.isNotEmpty()) {
                    Text(
                        text = sourceIcon,
                        fontSize = 12.sp,
                        color = UiColors.TEXT_TERTIARY,
                        modifier = Modifier.size(width = 16.dp, height = 16.dp).alpha(0.55f),
                        textAlign = TextAlign.Center,
                    )
                }
            }
            if (timeLabel.isNotEmpty()) {
                Text(text = timeLabel, fontSize = 11.sp, color = UiColors.TEXT_TERTIARY)
            }
            if (assistantState.isNotEmpty()) {
                Text(
                    text = assistantState, fontSize = 11.sp, color = UiColors.TEXT_TERTIARY,
                    modifier = Modifier.weight(1f), textAlign = TextAlign.End,
                )
            }
        }
        if (message.text.isNotEmpty()) {
            // 只把消息正文包进系统文本选择容器（长按拖拽选择 + 全选/复制）；其它控件不放入。
            SelectionContainer {
                Text(text = message.text, fontSize = 14.sp, color = UiColors.TEXT)
            }
        }
        if (message.images.isNotEmpty()) {
            for (ref in message.images) {
                val data = imageData[ref.attachmentRef] ?: ref.data
                val bmp = decodeImage(data)
                if (bmp != null) {
                    Image(bitmap = bmp, contentDescription = null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxWidth().height(180.dp).clip(RoundedCornerShape(8.dp)))
                } else {
                    PillButton(text = "图片（点按加载）", onClick = { if (ref.attachmentRef.isNotEmpty()) onLoadImage(ref.attachmentRef) }, primary = false)
                }
            }
        }
        if (message.attachmentCount > message.images.size && message.images.isEmpty()) {
            HintText("图片 ×${message.attachmentCount}", UiColors.TEXT_SECONDARY, 11)
        }
        if (message.truncated) HintText("（消息过长已截断）", UiColors.TEXT_TERTIARY, 11)
        if (message.interrupted) HintText("该回复被中断", UiColors.WARN, 11)
        // 用户消息状态与重试（沿用既有文字消息状态机；replied 不显示）
        if (isUser && message.state != MessageState.REPLIED) {
            val stateText = when (message.state) {
                MessageState.DRAFT, MessageState.SENDING -> "发送中…"
                MessageState.SUBMITTED -> "已提交，等待回复…"
                MessageState.PROCESSING -> "处理中…"
                MessageState.FAILED -> "发送失败：可重试（同一 requestId 幂等）"
                MessageState.TIMEOUT -> "等待超时：可重试或刷新历史，不会自动重复提交"
                MessageState.INPUT_REQUIRED -> "需回电脑处理（智能体在等待 PC 端输入，手机不代答）"
                else -> ""
            }
            if (stateText.isNotEmpty()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    HintText(stateText, if (message.state == MessageState.FAILED || message.state == MessageState.TIMEOUT) UiColors.DANGER else UiColors.TEXT_SECONDARY, 11, modifier = Modifier.weight(1f))
                    if (MessageLogic.canRetryState(message.state)) {
                        PillButton(text = UiTexts.RETRY, onClick = onRetry, primary = false)
                    }
                }
            }
        }
        val showReadAloudRow = !isUser && message.text.isNotBlank() && readAloudEnabled
        if (showReadAloudRow) {
            // 朗读行与「回复」按钮同一行（整体保持气泡右下；回复排末尾；不换行/不截断）。
            // 标签单行省略、weight(1f) 占剩余宽度且不挤压按钮；按钮复用 PillButton（maxLines=1）风格。
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = "助手回复", fontSize = 11.sp, color = UiColors.TEXT_TERTIARY,
                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
                )
                PillButton(text = UiTexts.READ_ALOUD, onClick = onReadAloud, primary = false)
                PillButton(
                    text = copy.msgReply,
                    onClick = onReply,
                    enabled = message.text.isNotEmpty() && replyEnabled,
                    primary = false,
                )
            }
        } else {
            // 无朗读行（user 消息 / 朗读关闭 / 空正文等）：保持气泡末尾右下角单独回复行。
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                PillButton(
                    text = copy.msgReply,
                    onClick = onReply,
                    enabled = message.text.isNotEmpty() && replyEnabled,
                    primary = false,
                )
            }
        }
    }
}
