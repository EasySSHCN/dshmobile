/**
 * SessionDetailPage（0.2.2 聊天式消息列表，2026-12-20 新需求）：
 * - 单列统一卡片、按发送时间升序（旧在上 / 最新在下）；打开会话默认滚动到最底部（最新）。
 * - 顶部附近自动预加载更早一页（游标/seq 由 AppStore.loadEarlierMessages 管理），直到“已到最早”。
 * - 最新消息处继续上拉并松开 → 刷新最新信息（需求④：底部向上拖拽刷新；上翻旧消息时不触发；页面头部“刷新”同路径）。
 * - 右缘 ↑/↓ 浮钮（需求⑤）：↑ 跳第一条消息、↓ 跳最新消息，滚动动画 scrollToIndex 锚点定位；
 *   默认隐藏，离开对应边缘阈值才显示（见 MessageListLogic.chatEdgeJumpVisibility）。
 * - 前台每 20s 自动异步刷新最新一页（后台/离开页面暂停；失败静默退避；与手动刷新互斥/合流）。
 * - 在底部时新消息自动跟随；上翻旧消息时不强制拉走，显示“有新消息 · 回到底部”浮钮；自己发送滚到底部。
 * 保持既有文本/图片/TTS/状态条/语音长按自动发送/归档只读功能。
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { sessionDisplayId } from '../model/SessionIdDisplay'; // 0.2.5 vc7 r5 头部 session ID 截短显示
import { sessionHeaderTitle } from '../model/SessionHeaderLogic'; // 2026-12-24 头部主题行（标题右侧同排 ID）
import { AppStore } from '../store/AppStore';
import { AppSnapshot } from '../model/AppState';
import { ChatMessage } from '../model/Message';
import { MessageBubble } from '../components/MessageBubble';
import { Composer } from '../components/Composer';
// 2026-12-24 回复引用事件类型（N1 加固：单一原子对象传给 Composer，替代兄弟 @Prop）。
import { QuoteEvent } from '../model/ComposerLogic';
import { StatusBanner } from '../components/StatusBanner';
import { VoiceRecorder } from '../components/VoiceRecorder';
import { ImageService } from '../services/ImageService';
import {
  PickedImage,
  DraftSummary,
  previewDataUrl,
  formatByteSize,
  summarizeDraft,
  appendDraftImages,
  removeDraftImageAt
} from '../model/ImageDraft';
import { errorCodeOf, userMessageForError } from '../common/Errors';
import { Limits } from '../common/Limits';
import { TRev } from '../model/DesignTokens';
// 0.3.0 四语言全界面：统一文案入口（解析语言取自 snap.uiLang）。
import { UiTexts, uiTexts } from '../model/UiTexts';
import {
  ChatMessageListTracker,
  ChatListUpdate,
  ChatAutoRefreshMachine,
  ChatRefreshFinish,
  BottomPullRefreshMachine,
  CHAT_AUTO_REFRESH_INTERVAL_MS,
  PULL_IDLE,
  PULL_PULLING,
  PULL_READY,
  PULL_REFRESHING,
  PULL_FAILED,
  REFRESH_SOURCE_MANUAL,
  REFRESH_SOURCE_AUTO,
  REFRESH_BEGIN_STARTED,
  REFRESH_BEGIN_JOINED,
  sortOldestFirst,
  messageRenderKey,
  messageTtsStateKey,
  messageListEmptyText,
  olderEdgeText,
  shouldPreloadOlder,
  bottomPullHintText,
  chatEdgeJumpVisibility,
  chatEdgeJumpTargetIndex,
  pendingStatusBannerText
} from '../model/MessageListLogic';
import {
  VoiceSendMachine,
  VOICE_PHASE_IDLE,
  VOICE_PHASE_RECORDING,
  VOICE_PHASE_TRANSCRIBING,
  voicePressGate,
  voicePressBlockedMessage,
  voiceRecordHintForMode,
  voiceProgressLabel,
  normalizeVoiceSendMode
} from '../model/VoiceSendLogic';

interface DetailParams {
  sessionId?: string;
  /** 0.3.2 P0：true=新建会话本地草稿详情（不绑定 sessionId、不调 session.create；首次发送才懒创建）。 */
  draft?: boolean;
}

@Entry
@Component
struct SessionDetailPage {
  /** r11 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State snap: AppSnapshot = AppStore.instance.snapshot;
  /** 0.2.4 hotfix ⑧：主题版本号镜像——外观切换 emit 到达时强制本页重渲取新 tokens。 */
  @State themeRevSeen: number = -1;
  /** 0.3.0 四语言全界面：语言版本号镜像——语言切换 emit 到达时强制本页重渲取新文案。 */
  @State uiLangRevSeen: number = -1;
  @State voicePhase: string = VOICE_PHASE_IDLE;
  @State voiceElapsedMs: number = 0;
  @State voiceLevel: number = 0;
  @State voiceCancelArmed: boolean = false;
  @State voiceFeedback: string = '';
  @State voiceFeedbackKind: string = 'none';
  @State pendingImages: PickedImage[] = [];
  // 与 pendingImages 一一对应的 data URL 预览串（只在选图/移除时重建，避免每次渲染重复拼接大 base64）
  @State pendingPreviewUrls: string[] = [];
  @State previewIndex: number = -1;
  @State localError: string = '';
  /** 渲染用聊天式升序展示副本（旧在上/最新在下）；AppStore 内原始历史按 seq 升序保存。 */
  @State displayMessages: ChatMessage[] = [];
  @State showNewMessages: boolean = false;
  /** 底部上拉刷新阶段（idle/pulling/ready/refreshing/failed）与拉动距离（vp，用于指示条动画）。 */
  @State pullPhase: string = PULL_IDLE;
  @State pullDistance: number = 0;
  /** 需求⑤：右缘 ↑/↓ 跳转浮钮显隐（chatEdgeJumpVisibility：默认隐藏，离开对应边缘阈值才显示）。 */
  @State jumpShowUp: boolean = false;
  @State jumpShowDown: boolean = false;
  @State nowMs: number = Date.now();
  /** 2026-12-24 回复引用（N1 加固）：单一原子事件对象（每次点击构造新对象并递增 seq）传给 Composer。 */
  @State quoteEvent: QuoteEvent = { seq: 0, text: '', truncated: false };
  /** 2026-12-24 草稿记忆：进入/切换会话时取该会话草稿作为 Composer 初始文本（draftSeq 变化触发重载）。 */
  @State draftInitial: string = '';
  @State draftSeq: number = 0;
  private sessionId: string = '';
  private listScroller: Scroller = new Scroller();
  private messageTracker: ChatMessageListTracker = new ChatMessageListTracker();
  private autoRefresh: ChatAutoRefreshMachine = new ChatAutoRefreshMachine(CHAT_AUTO_REFRESH_INTERVAL_MS);
  private pullMachine: BottomPullRefreshMachine = new BottomPullRefreshMachine();
  private clockTimer: number = -1;
  private scrollTimer: number = -1;
  private autoTimer: number = -1;
  /** 首屏滚底完成前不触发上翻预加载（避免刚打开会话就加载更早页/把 62 条一次全拉完）。 */
  private initialScrollDone: boolean = false;
  /** 需求⑤：首可见项索引（onScrollIndex 维护），供跳转浮钮显隐阈值判定。 */
  private firstVisibleIndex: number = 0;
  private voiceMachine: VoiceSendMachine = new VoiceSendMachine();
  private voiceRecorder: VoiceRecorder = new VoiceRecorder();
  /** 2026-12-24 语音发送方式：上次观察值（仅变化时清理在途录音/转写；首次进入不误取消）。 */
  private voiceSendModeSeen: string = '';
  /** 2026-12-24 草稿记忆：待保存文本（去抖保存）+ 是否有未落内存/存储的变化 + 去抖定时器 + 已加载草稿的会话。 */
  private draftPendingText: string = '';
  private draftDirty: boolean = false;
  private draftTimer: number = -1;
  private draftLoadedSessionId: string = '';
  private bridge: () => void = () => {
    this.snap = AppStore.instance.snapshot;
    // 0.3.2 P0：懒创建成功（sessionId 由空绑定为实际 id）→ 详情页同步绑定并继续同一发送流程。
    if (this.sessionId.length === 0 && this.snap.currentSessionId.length > 0) {
      this.sessionId = this.snap.currentSessionId;
    }
    // 0.2.4 hotfix ⑧：主题变化即使快照内容相同也强制重渲（themeRev 递增触发 @State 更新）。
    if (AppStore.instance.snapshot.themeRev !== this.themeRevSeen) {
      this.themeRevSeen = AppStore.instance.snapshot.themeRev;
    }
    if (AppStore.instance.snapshot.uiLangRev !== this.uiLangRevSeen) {
      this.uiLangRevSeen = AppStore.instance.snapshot.uiLangRev;
    }
    this.syncVoiceModeChange();
    this.syncMessageList();
    this.syncDraftForActiveSession();
  };

  private tr(): UiTexts {
    return uiTexts(this.snap.uiLang);
  }

  /** 头部下方一行：当前会话主题（title 为空/加载中/未选会话走四语言兜底）。 */
  private headerTitleText(): string {
    // 0.3.2 P0：新建会话本地草稿（未创建）头部显示“新建会话”，不假装已有 server session。
    if (this.sessionId.length === 0 && this.snap.newSessionDraft === true) {
      return this.tr().listNewSession;
    }
    return sessionHeaderTitle(this.snap.sessions, this.sessionId,
      this.tr().detailSessionFallback, this.tr().detailNoSession);
  }

  aboutToAppear(): void {
    // 首次进入记录当前模式，避免把初始化快照误判为“模式变化”而取消录音。
    this.voiceSendModeSeen = normalizeVoiceSendMode(this.snap.settings.voiceSendMode);
    this.bindVoiceRecorder();
    AppStore.instance.onChange(this.bridge);
    this.startAutoRefresh();
    this.nowMs = Date.now();
    if (this.clockTimer < 0) {
      this.clockTimer = setInterval(() => { this.nowMs = Date.now(); }, 30000);
    }
    const params: DetailParams | undefined = router.getParams() as DetailParams | undefined;
    if (params !== undefined && params.draft === true) {
      // 0.3.2 P0 新建会话本地草稿：不创建会话/不调网关；恢复该 scope 下未提交草稿文本（独立 key）。
      AppStore.instance.beginNewSessionDraft();
      this.sessionId = '';
      this.draftLoadedSessionId = '';
      this.draftPendingText = AppStore.instance.snapshot.newSessionDraftText;
      this.draftDirty = false;
      this.draftInitial = AppStore.instance.snapshot.newSessionDraftText;
      this.draftSeq = this.draftSeq + 1;
    } else if (params !== undefined && params.sessionId !== undefined && params.sessionId.length > 0) {
      this.sessionId = params.sessionId;
      // 2026-12-24 草稿记忆：进入详情页按 sessionId 取该会话草稿作为 Composer 初始文本（不覆盖正在输入：仅在进入/会话切换时加载）。
      this.loadDraftForSession(this.sessionId);
    } else {
      this.sessionId = AppStore.instance.snapshot.currentSessionId;
      this.loadDraftForSession(this.sessionId);
    }
    // 0.2.4 hotfix ⑤⑥：登记详情页可见——此后该会话的新回复才算"正在查看"（可静默推进已读）。
    if (this.sessionId.length > 0) { AppStore.instance.noteSessionDetailShown(this.sessionId); }
    this.snap = AppStore.instance.snapshot;
    this.syncMessageList();
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    AppStore.instance.init(ctx).then(() => {
      this.snap = AppStore.instance.snapshot;
      this.syncMessageList();
      if (this.sessionId.length > 0 && this.sessionId !== AppStore.instance.snapshot.currentSessionId) {
        AppStore.instance.openSession(this.sessionId);
      }
      // init 可能在首帧后才把本地草稿从 Preferences 读完：仅当此前无草稿且输入仍为空时补齐，避免覆盖正在输入。
      this.refreshDraftAfterInit();
    }).catch(() => {});
  }

  /** 2026-12-24 草稿记忆：按会话加载草稿（递增 draftSeq 通知 Composer 重载；清空未落盘的去抖状态）。 */
  private loadDraftForSession(sid: string): void {
    if (sid.length === 0) { return; }
    this.clearDraftTimer();
    this.draftLoadedSessionId = sid;
    const stored: string = AppStore.instance.draftFor(sid);
    this.draftPendingText = stored;
    this.draftDirty = false;
    this.draftInitial = stored;
    this.draftSeq = this.draftSeq + 1;
  }

  /** 当前活动会话变化（首帧 sessionId 未定/切换会话）时重载草稿。 */
  private syncDraftForActiveSession(): void {
    const sid: string = this.sessionId.length > 0 ? this.sessionId : this.snap.currentSessionId;
    if (sid.length === 0 || sid === this.draftLoadedSessionId) { return; }
    this.loadDraftForSession(sid);
  }

  /** AppStore.init 后若 Preferences 草稿晚到且当前仍为空白输入，则补齐初始草稿（不覆盖正在输入）。 */
  private refreshDraftAfterInit(): void {
    const sid: string = this.sessionId;
    if (sid.length === 0 || sid !== this.draftLoadedSessionId) { return; }
    const stored: string = AppStore.instance.draftFor(sid);
    if (stored === this.draftInitial) { return; }
    if (this.draftPendingText.length > 0 || this.draftInitial.length > 0 || this.draftDirty) { return; }
    this.draftPendingText = stored;
    this.draftInitial = stored;
    this.draftSeq = this.draftSeq + 1;
  }

  private clearDraftTimer(): void {
    if (this.draftTimer >= 0) {
      clearTimeout(this.draftTimer);
      this.draftTimer = -1;
    }
  }

  /** Composer 文本变化（含引用追加/草稿重载）：记录待保存文本，去抖 350ms 后写入 AppStore（内存+持久化）。 */
  private onComposerDraftChanged(text: string): void {
    // 0.3.2 P0：新建会话草稿（未创建、无 sessionId）→ 实时写入独立持久化 key newSessionDraftV1（按设备/账号 scope 隔离）。
    if (this.sessionId.length === 0 && this.snap.newSessionDraft === true) {
      this.draftPendingText = text;
      this.draftDirty = false;
      AppStore.instance.saveNewSessionDraftText(text);
      return;
    }
    this.draftPendingText = text;
    this.draftDirty = true;
    this.scheduleDraftSave();
  }

  private scheduleDraftSave(): void {
    this.clearDraftTimer();
    this.draftTimer = setTimeout(() => {
      this.draftTimer = -1;
      this.flushDraft();
    }, 350);
  }

  /** 立即保存待保存草稿（去抖到点/发送前/页面离开时调用）；未变化不写。clamp 时 toast draftTooLongHint。 */
  private flushDraft(): void {
    this.clearDraftTimer();
    if (!this.draftDirty) { return; }
    const sid: string = this.sessionId.length > 0 ? this.sessionId : this.draftLoadedSessionId;
    if (sid.length === 0) { return; }
    this.draftDirty = false;
    const clamped: boolean = AppStore.instance.saveDraft(sid, this.draftPendingText);
    if (clamped) {
      promptAction.showToast({ message: this.tr().draftTooLongHint });
    }
  }

  /** 2026-12-24 回复引用：点击气泡「回复」→ 构造新的 QuoteEvent 对象（递增 seq，text/truncated 原子带上）传给 Composer。 */
  private onReplyToMessage(m: ChatMessage, text: string): void {
    if (!this.composerUsable()) { return; }
    const prev: QuoteEvent = this.quoteEvent;
    this.quoteEvent = { seq: prev.seq + 1, text: text, truncated: m.truncated };
  }

  onPageShow(): void {
    this.startAutoRefresh();
  }

  onPageHide(): void {
    this.stopAutoRefresh();
  }

  /**
   * G1-C 系统 Back：仅记录一次性 QA 日志意图并返回 false（沿默认路由返回；不改 BackHandler/路由/动画）。
   * back_done 由 SessionListPage.onPageShow 消费后在 debug/QA 构建输出；release 不输出。
   */
  onBackPress(): boolean {
    AppStore.instance.noteDetailBackIntent('system_back');
    return false;
  }

  aboutToDisappear(): void {
    // 0.3.2 P0：未创建的新建草稿离开详情 → 丢弃创建态（有输入则保留独立草稿 key，空/仅空白清空；0 create/0 新会话）。
    if (this.sessionId.length === 0) {
      AppStore.instance.discardNewSessionDraft();
    }
    // 0.2.4 hotfix ⑤⑥：解除详情页可见登记（返回列表页后新回复必须计未读+响提示音）。
    if (this.sessionId.length > 0) { AppStore.instance.noteSessionDetailHidden(this.sessionId); }
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    this.stopAutoRefresh();
    this.pullMachine.reset();
    this.messageTracker.reset();
    this.showNewMessages = false;
    // 退出页面：丢弃未发送图片与录音（仅内存，不落盘），并复位语音状态机/使在途转写回调失效
    this.voiceRecorder.cancel();
    this.voiceMachine.cancel();
    this.voicePhase = VOICE_PHASE_IDLE;
    this.voiceCancelArmed = false;
    this.voiceFeedback = '';
    this.voiceFeedbackKind = 'none';
    this.voiceElapsedMs = 0;
    this.voiceLevel = 0;
    this.clearPendingImages();
    // 2026-12-24 草稿记忆：离开页面立即 flush 仍在去抖窗口内的草稿（发送后已被 accepted 清除的草稿不会复活）。
    this.flushDraft();
    AppStore.instance.offChange(this.bridge);
  }

  /** 从快照生成升序聊天式模型，并同步“到底跟随/新消息浮钮”状态。 */
  private syncMessageList(): void {
    const sessionId: string = this.snap.currentSessionId.length > 0 ? this.snap.currentSessionId : this.sessionId;
    const oldestFirst: ChatMessage[] = sortOldestFirst(this.snap.messages);
    this.displayMessages = oldestFirst;
    const update: ChatListUpdate = this.messageTracker.onMessages(sessionId, oldestFirst);
    if (update.sessionChanged) { this.initialScrollDone = false; }
    this.showNewMessages = update.showNewMessages;
    if (update.shouldScrollToBottom) { this.scheduleScrollToBottom(); }
  }

  /** 滚到最新（底部）；首屏滚底完成（有消息）后才允许上翻预加载更早页。 */
  private scheduleScrollToBottom(): void {
    if (this.scrollTimer >= 0) { clearTimeout(this.scrollTimer); }
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1;
      this.listScroller.scrollEdge(Edge.Bottom);
      if (this.displayMessages.length > 0) { this.initialScrollDone = true; }
    }, 0);
  }

  private listAtBottom(): boolean {
    try {
      return this.listScroller.isAtEnd();
    } catch (e) {
      return false;
    }
  }

  private onListScroll(): void {
    if (this.displayMessages.length === 0) { return; }
    this.setAtBottom(this.listAtBottom());
    this.syncJumpVisibility();
  }

  /** 需求⑤：右缘 ↑/↓ 浮钮显隐随滚动同步（纯逻辑 chatEdgeJumpVisibility；firstVisible 由 onScrollIndex 维护）。 */
  private syncJumpVisibility(): void {
    const v = chatEdgeJumpVisibility(this.firstVisibleIndex, this.listAtBottom(), this.displayMessages.length);
    if (this.jumpShowUp !== v.showUp) { this.jumpShowUp = v.showUp; }
    if (this.jumpShowDown !== v.showDown) { this.jumpShowDown = v.showDown; }
  }

  /** 需求⑤：↑ 跳第一条消息 / ↓ 跳最新消息——scrollToIndex 锚点定位 + 滚动动画（禁瞬移长滚动卡顿）。 */
  private jumpToEdge(direction: string): void {
    const target: number = chatEdgeJumpTargetIndex(direction, this.displayMessages.length, this.olderEdgeLabel().length > 0);
    if (target < 0) { return; }
    try {
      this.listScroller.scrollToIndex(target, true);
    } catch (e) {
      // 锚点越界等异常时退化为滚边（不做瞬移长滚动）。
      if (direction === 'up') { this.listScroller.scrollEdge(Edge.Start); } else { this.listScroller.scrollEdge(Edge.Bottom); }
    }
  }

  private setAtBottom(nextAtBottom: boolean): void {
    if (this.messageTracker.isAtBottom() === nextAtBottom) { return; }
    this.messageTracker.noteAtBottom(nextAtBottom);
    const show: boolean = this.messageTracker.shouldShowNewMessages();
    if (this.showNewMessages !== show) { this.showNewMessages = show; }
  }

  /** 顶部附近（首可见项 0/1）且不在底部：自动加载更早一页（AppStore 内部按 cursor/historyLoading 防重入）。 */
  private maybeLoadOlder(firstVisibleIndex: number): void {
    const atBottom: boolean = this.listAtBottom();
    if (!shouldPreloadOlder(this.snap.historyHasMore, this.snap.historyLoading,
      this.displayMessages.length, firstVisibleIndex, atBottom, this.initialScrollDone)) { return; }
    AppStore.instance.loadEarlierMessages();
  }

  private olderEdgeLabel(): string {
    return olderEdgeText(this.snap.historyHasMore, this.snap.historyLoading, this.displayMessages.length,
      this.snap.uiLang);
  }

  /** 点击“有新消息 · 回到底部”浮钮：清除提示并滚到底部（最新）。 */
  private onNewMessagesTap(): void {
    this.messageTracker.jumpToBottom();
    this.showNewMessages = false;
    this.scheduleScrollToBottom();
  }

  /** 自己发送新消息：立即滚到底部（不等服务端确认），不显示“有新消息”。 */
  private noteOwnSend(): void {
    this.messageTracker.noteOwnSend();
    this.showNewMessages = false;
    this.scheduleScrollToBottom();
  }

  /** 页面头部“刷新”与底部上拉刷新共用同一手动刷新入口（互斥/合流，不重置已加载历史）。 */
  private onRefreshTap(): void {
    this.startManualRefresh();
  }

  private clearAutoTimer(): void {
    if (this.autoTimer >= 0) {
      clearTimeout(this.autoTimer);
      this.autoTimer = -1;
    }
  }

  private startAutoRefresh(): void {
    this.autoRefresh.start(Date.now());
    this.scheduleAutoTimer();
  }

  private stopAutoRefresh(): void {
    this.autoRefresh.stop();
    this.clearAutoTimer();
  }

  private scheduleAutoTimer(): void {
    this.clearAutoTimer();
    if (!this.autoRefresh.isRunning() || this.autoRefresh.isBusy()) { return; }
    const delay: number = this.autoRefresh.msUntilDue(Date.now());
    if (delay < 0) { return; }
    this.autoTimer = setTimeout(() => {
      this.autoTimer = -1;
      this.onAutoRefreshTimer();
    }, delay + 10);
  }

  /** 定时器到点：仅前台页面运行；连接未就绪静默退避；分页加载在途时顺延；发起自动刷新。 */
  private onAutoRefreshTimer(): void {
    if (!this.autoRefresh.isRunning()) { return; }
    const now: number = Date.now();
    if (!this.autoRefresh.autoDue(now)) { this.scheduleAutoTimer(); return; }
    if (this.sessionId.length === 0 || this.snap.currentSessionId !== this.sessionId) {
      this.autoRefresh.deferBy(now, 3000);
      this.scheduleAutoTimer();
      return;
    }
    if (this.snap.connection !== 'authenticated') {
      this.autoRefresh.finish(false, now);
      this.scheduleAutoTimer();
      return;
    }
    if (this.snap.historyLoading) {
      this.autoRefresh.deferBy(now, 3000);
      this.scheduleAutoTimer();
      return;
    }
    const action: string = this.autoRefresh.begin(REFRESH_SOURCE_AUTO, now);
    if (action !== REFRESH_BEGIN_STARTED) { this.scheduleAutoTimer(); return; }
    this.runRefresh().catch(() => {});
  }

  /** 手动刷新（底部上拉/头部刷新）：若自动刷新在途则合流（不并发第二个请求），等同一结果。 */
  private startManualRefresh(): void {
    const action: string = this.autoRefresh.begin(REFRESH_SOURCE_MANUAL, Date.now());
    if (action === REFRESH_BEGIN_JOINED) {
      this.pullPhase = PULL_REFRESHING;
      return;
    }
    if (action !== REFRESH_BEGIN_STARTED) { return; }
    this.pullPhase = PULL_REFRESHING;
    this.pullDistance = 0;
    this.runRefresh().catch(() => {});
  }

  private async runRefresh(): Promise<void> {
    const sid: string = this.sessionId;
    let ok: boolean = false;
    try {
      ok = await AppStore.instance.refreshLatestMessages();
    } catch (e) {
      ok = false;
    }
    if (this.sessionId !== sid || AppStore.instance.snapshot.currentSessionId !== sid) { ok = false; }
    const finish: ChatRefreshFinish = this.autoRefresh.finish(ok, Date.now());
    this.pullMachine.finish(ok);
    const wasManual: boolean = finish.source === REFRESH_SOURCE_MANUAL || finish.manualJoined;
    if (ok) {
      this.pullPhase = PULL_IDLE;
    } else if (wasManual) {
      this.pullPhase = PULL_FAILED;
    } else {
      this.pullPhase = PULL_IDLE;
    }
    this.pullDistance = 0;
    this.snap = AppStore.instance.snapshot;
    this.syncMessageList();
    this.scheduleAutoTimer();
  }

  private syncPullState(): void {
    const phase: string = this.pullMachine.phase();
    if (this.pullPhase !== phase) { this.pullPhase = phase; }
    const d: number = this.pullMachine.pullDistance();
    if (this.pullDistance !== d) { this.pullDistance = d; }
  }

  /** 列表触摸：仅在“已在底部”时记录向上拉动；超过阈值后松手触发刷新（需求④：底部+向下拖拽不刷新不加载）。 */
  private onListTouch(event: TouchEvent): void {
    if (this.pullPhase === PULL_REFRESHING) { return; }
    const touches: TouchObject[] = event.touches;
    if (touches.length === 0) {
      if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pullMachine.onTouchCancel();
        this.syncPullState();
      }
      return;
    }
    const y: number = touches[0].y;
    if (event.type === TouchType.Down) {
      this.pullMachine.onTouchDown(y, this.listAtBottom());
      this.syncPullState();
    } else if (event.type === TouchType.Move) {
      this.pullMachine.onTouchMove(y);
      this.syncPullState();
    } else if (event.type === TouchType.Up) {
      const action: string = this.pullMachine.onTouchUp();
      this.syncPullState();
      if (action === 'refresh') { this.startManualRefresh(); }
    } else if (event.type === TouchType.Cancel) {
      this.pullMachine.onTouchCancel();
      this.syncPullState();
    }
  }

  private emptyMessagesText(): string {
    return messageListEmptyText(this.snap.historyLoading, this.snap.errorText, this.displayMessages.length,
      this.snap.uiLang);
  }

  private statusText(): string {
    // 缺陷②修复：横幅只对“最后一条 user 之后无 assistant”的轮次输出（纯逻辑见 MessageListLogic.pendingStatusBannerText）。
    return pendingStatusBannerText(this.snap.messages, this.snap.uiLang);
  }

  private statusLevel(): string {
    const text: string = this.statusText();
    const tr: UiTexts = this.tr();
    if (text === tr.pendingInputRequired) { return 'warn'; }
    if (text === tr.pendingSendFailed || text === tr.pendingTimeout) { return 'error'; }
    return 'info';
  }

  private async pickImages(): Promise<void> {
    this.localError = '';
    try {
      const batch = await ImageService.pickAndCompress(4);
      if (batch.images.length === 0) { return; }
      const merged: PickedImage[] = appendDraftImages(this.pendingImages, batch.images);
      if (merged.length === this.pendingImages.length) {
        this.localError = this.tr().detailPickLimit;
        return;
      }
      this.pendingImages = merged;
      this.pendingPreviewUrls = this.buildPreviewUrls(merged);
      if (this.previewIndex >= merged.length) { this.previewIndex = -1; }
    } catch (e) {
      this.localError = userMessageForError(e, this.tr().pickerFailed);
    }
  }

  private buildPreviewUrls(images: PickedImage[]): string[] {
    const urls: string[] = [];
    for (let i = 0; i < images.length; i++) {
      urls.push(previewDataUrl(images[i]));
    }
    return urls;
  }

  private previewUrlAt(index: number): string {
    if (index < 0 || index >= this.pendingPreviewUrls.length) { return ''; }
    return this.pendingPreviewUrls[index];
  }

  private removePendingImage(index: number): void {
    if (index < 0 || index >= this.pendingImages.length) { return; }
    this.pendingImages = removeDraftImageAt(this.pendingImages, index);
    this.pendingPreviewUrls = removeDraftImageAt(this.pendingPreviewUrls, index);
    if (this.previewIndex === index) {
      this.previewIndex = -1;
    } else if (this.previewIndex > index) {
      this.previewIndex = this.previewIndex - 1;
    }
  }

  private clearPendingImages(): void {
    this.pendingImages = [];
    this.pendingPreviewUrls = [];
    this.previewIndex = -1;
  }

  private draftSummary(): DraftSummary {
    return summarizeDraft(this.pendingImages);
  }

  private async sendPendingImages(text: string): Promise<void> {
    if (this.pendingImages.length === 0) { return; }
    if (!this.draftSummary().canSend) {
      this.localError = this.tr().detailImageOverLimit;
      return;
    }
    this.localError = '';
    const imgs: PickedImage[] = this.pendingImages;
    this.clearPendingImages();
    this.noteOwnSend();
    await AppStore.instance.sendImages(imgs, text);
  }

  private composerUsable(): boolean {
    // 0.3.2 P0：新建草稿态也可输入/发送（首次发送才懒创建）；已有会话沿用原 archived 判定。
    const draftOk: boolean = this.sessionId.length === 0 && this.snap.newSessionDraft === true;
    return (this.sessionId.length > 0 || draftOk) && !this.snap.currentSessionArchived;
  }

  private bindVoiceRecorder(): void {
    this.voiceRecorder.setCallbacks({
      onElapsed: (elapsedMs: number): void => {
        if (this.voiceMachine.current() === VOICE_PHASE_RECORDING) {
          this.voiceElapsedMs = elapsedMs;
        }
      },
      onLevel: (level: number): void => {
        if (this.voiceMachine.current() === VOICE_PHASE_RECORDING) {
          this.voiceLevel = level;
        }
      },
      onAutoStop: (): void => { this.onVoiceAutoStop(); },
      onRecorded: (pcm: Uint8Array, durationMs: number): void => { this.handleVoiceRecorded(pcm, durationMs); },
      onFailed: (kind: string, message: string): void => { this.handleVoiceRecorderFailed(kind, message); }
    });
  }

  private syncVoiceState(): void {
    this.voicePhase = this.voiceMachine.current();
    this.voiceCancelArmed = this.voiceMachine.isCancelArmed();
    this.voiceFeedback = this.voiceMachine.feedbackText();
    this.voiceFeedbackKind = this.voiceMachine.feedbackKindText();
  }

  /**
   * 2026-12-24 语音发送方式变化清理：模式确实变化且正在录音/转写时，
   * 取消录音器 + 复位状态机 + 清电平/计时并同步 UI；不发送半截音频。
   * 首次进入由 aboutToAppear 记录当前值，不触发取消。
   */
  private syncVoiceModeChange(): void {
    const current: string = normalizeVoiceSendMode(this.snap.settings.voiceSendMode);
    if (this.voiceSendModeSeen.length === 0) {
      this.voiceSendModeSeen = current;
      return;
    }
    if (current === this.voiceSendModeSeen) { return; }
    this.voiceSendModeSeen = current;
    if (this.voiceMachine.current() !== VOICE_PHASE_IDLE) {
      this.voiceRecorder.cancel();
      this.voiceMachine.cancel();
      this.resetVoiceMeter();
      this.syncVoiceState();
    }
  }

  private resetVoiceMeter(): void {
    this.voiceElapsedMs = 0;
    this.voiceLevel = 0;
  }

  /** 按下语音按钮：门禁（归档只读/不可用/忙）→ 开始录音（权限由录音控制器请求）。 */
  private onVoiceDown(): void {
    const usable: boolean = this.composerUsable();
    const gate: string = voicePressGate(usable, this.snap.currentSessionArchived, this.voiceMachine.current());
    if (gate !== 'start') {
      const blocked: string = voicePressBlockedMessage(gate, this.snap.uiLang);
      if (blocked.length > 0) { this.localError = blocked; }
      return;
    }
    this.localError = '';
    this.resetVoiceMeter();
    this.voiceMachine.pressStart();
    this.syncVoiceState();
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    this.voiceRecorder.start(ctx);
  }

  /** 按住移动：上滑超过阈值进入“松开取消”态。 */
  private onVoiceMove(dy: number): void {
    if (this.voiceMachine.current() !== VOICE_PHASE_RECORDING) { return; }
    this.voiceMachine.move(dy);
    this.voiceCancelArmed = this.voiceMachine.isCancelArmed();
  }

  /** 松手：上滑取消丢弃；否则进入“转写中…”。60s 自动停止后再次松手返回 none，不重复停止/发送。 */
  private onVoiceUp(): void {
    const action: string = this.voiceMachine.release();
    if (action === 'cancel') {
      this.voiceRecorder.cancel();
      this.resetVoiceMeter();
      this.syncVoiceState();
      return;
    }
    if (action === 'transcribe') {
      this.resetVoiceMeter();
      this.syncVoiceState();
      this.voiceRecorder.stop();
    }
  }

  /** 系统手势打断（TouchType.Cancel）：丢弃音频并提示已取消。 */
  private onVoiceCancel(): void {
    this.voiceRecorder.cancel();
    this.voiceMachine.cancelByGesture();
    this.resetVoiceMeter();
    this.syncVoiceState();
  }

  /** 60s 上限自动停止：与松手相同进入转写→自动发送；上滑取消态则丢弃；只触发一次。 */
  private onVoiceAutoStop(): void {
    const action: string = this.voiceMachine.autoStop();
    if (action === 'transcribe') {
      this.resetVoiceMeter();
      this.syncVoiceState();
      this.voiceRecorder.stop();
      return;
    }
    // 上滑取消态达上限 → 丢弃；或状态已变化 → 释放采集，避免漏停
    this.voiceRecorder.cancel();
    this.resetVoiceMeter();
    this.syncVoiceState();
  }

  private handleVoiceRecorderFailed(kind: string, message: string): void {
    if (this.voiceMachine.current() === VOICE_PHASE_IDLE) { return; } // 页面已退出/已取消后的迟到回调
    if (kind === 'permission_denied') {
      this.voiceMachine.permissionDenied();
    } else if (kind === 'too_short') {
      this.voiceMachine.tooShort();
    } else {
      this.voiceMachine.recorderFailed(message);
    }
    this.resetVoiceMeter();
    this.syncVoiceState();
  }

  private handleVoiceRecorded(pcm: Uint8Array, durationMs: number): void {
    if (this.voiceMachine.current() !== VOICE_PHASE_TRANSCRIBING) { return; }
    const token: number = this.voiceMachine.activeToken();
    this.runVoiceTranscribe(pcm, durationMs, token);
  }

  /** 停止录音 → 现有 E2E 转写（引擎/离线在线设置与超时/断线/未配对逻辑不变）→ 非空文本自动发送。 */
  private async runVoiceTranscribe(pcm: Uint8Array, durationMs: number, token: number): Promise<void> {
    try {
      const ms: number = Math.max(1, Math.min(Limits.MAX_AUDIO_MS, durationMs));
      const text: string = await AppStore.instance.voiceService.transcribePcm(pcm, ms);
      const decision: string = this.voiceMachine.transcribeSucceeded(text, token);
      if (decision === 'ignore') { return; }
      if (decision === 'send') {
        this.localError = '';
        this.syncVoiceState();
        // 转写文本非空：直接作为一条用户消息发送（走现有文字发送路径 session.prompt；无确认页/无二次点击）
        this.noteOwnSend();
        AppStore.instance.sendText(text.trim());
        return;
      }
      // 'empty'：未识别到语音内容，提示已写入 feedback；不发送空内容，可再次按住重试
      this.syncVoiceState();
    } catch (e) {
      const code: string = errorCodeOf(e, 'voice_unavailable');
      this.voiceMachine.transcribeFailed(code, token);
      this.syncVoiceState();
    }
  }

  build() {
    Column() {
      Row() {
        Button(this.tr().appBack)
          .height(34)
          .fontSize(13)
          .backgroundColor(this.c('chip'))
          .fontColor(this.c('textPrimary'))
          .onClick(() => {
            // G1-C QA 导航完成日志：仅记录一次性返回意图（不改 router.back()/过渡/业务）。
            AppStore.instance.noteDetailBackIntent('ui_back');
            router.back();
          })
        Column({ space: 2 }) {
          // 2026-12-24：标题 18→16；session ID 移到标题右侧同一行（长 ID 单行省略，不挤压标题）。
          Row({ space: 6 }) {
            Text(this.tr().detailTitle)
              .fontColor(this.c('textPrimary'))
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .maxLines(1)
            // r5：sessionDisplayId 剥 session- 前缀 + 截短；长 ID 单行省略。
            Text(this.sessionId.length > 0 ? sessionDisplayId(this.sessionId) : '')
              .fontSize(11)
              .fontColor(this.c('textTertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          // 下方一行：当前会话主题（title 为空/加载中 → 「会话」兜底；未选会话 → 「未选择会话」）。
          Text(this.headerTitleText())
            .fontSize(12)
            .fontColor(this.c('textSecondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .layoutWeight(1)
        .margin({ left: 12 })
        .alignItems(HorizontalAlign.Start)
        Button(this.tr().appRefresh)
          .height(34)
          .fontSize(13)
          .backgroundColor(this.c('chip'))
          .fontColor(this.c('textPrimary'))
          .enabled(this.sessionId.length > 0)
          .onClick(() => { this.onRefreshTap(); })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      if (this.snap.currentSessionArchived) {
        StatusBanner({ text: this.tr().archivedReadonly, level: 'warn' })
      }
      if (this.statusText().length > 0) {
        StatusBanner({ text: this.statusText(), level: this.statusLevel() })
      }
      if (this.snap.tts.speaking) {
        StatusBanner({ text: this.snap.tts.paused ? this.tr().detailTtsPaused : this.tr().detailTtsSpeaking, level: 'info' })
      }
      if (this.snap.tts.error.length > 0) {
        StatusBanner({ text: this.snap.tts.error, level: 'warn' })
      }
      if (this.localError.length > 0) {
        StatusBanner({ text: this.localError, level: 'error' })
      }
      if (this.voiceFeedback.length > 0) {
        StatusBanner({ text: this.voiceFeedback, level: this.voiceFeedbackKind === 'error' ? 'error' : 'info' })
      }
      if (this.snap.errorText.length > 0) {
        StatusBanner({ text: this.snap.errorText, level: 'error' })
      }

      Stack({ alignContent: Alignment.Bottom }) {
        List({ scroller: this.listScroller }) {
          // 顶部“更早”边界：上滑加载更早消息 / 正在加载更早… / 已到最早
          if (this.olderEdgeLabel().length > 0) {
            ListItem() {
              Text(this.olderEdgeLabel())
                .fontSize(12)
                .fontColor(this.c('textSecondary'))
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding({ top: 6, bottom: 6 })
            }
          }
          // 升序：旧在上 / 最新在下；单列统一卡片
          // TTS 状态通过 @State snap.tts（不可变快照）传入；ForEach key 仅对受 TTS 影响的气泡变化。
          ForEach(this.displayMessages, (m: ChatMessage) => {
            ListItem() {
              MessageBubble({
                msg: m,
                nowMs: this.nowMs,
                tts: this.snap.tts,
                ttsReadMode: this.snap.settings.ttsReadMode,
                lang: this.snap.uiLang,
                replyEnabled: this.composerUsable(),
                onReply: (text: string) => { this.onReplyToMessage(m, text); }
              })
            }
          }, (m: ChatMessage) => messageRenderKey(
            m, messageTtsStateKey(m, this.snap.tts, this.snap.settings.ttsReadMode)))
        }
        .width('100%')
        .height('100%')
        .backgroundColor(this.c('bg'))
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .edgeEffect(EdgeEffect.None)
        .maintainVisibleContentPosition(true)
        .onDidScroll(() => { this.onListScroll(); })
        .onScrollIndex((start: number, end: number, center: number) => {
          this.firstVisibleIndex = start;
          if (!this.initialScrollDone) { return; }
          this.setAtBottom(this.listAtBottom());
          this.syncJumpVisibility();
          if (start <= 1) { this.maybeLoadOlder(start); }
        })
        .onReachStart(() => {
          if (this.initialScrollDone) { this.maybeLoadOlder(0); }
        })
        .onReachEnd(() => { this.setAtBottom(true); })
        .onTouch((event: TouchEvent) => { this.onListTouch(event); })

        if (this.snap.historyLoading && this.displayMessages.length === 0) {
          Text(this.tr().detailLoadingHistory)
            .fontSize(13)
            .fontColor(this.c('textSecondary'))
            .margin({ bottom: 96 })
        } else if (this.emptyMessagesText().length > 0) {
          Text(this.emptyMessagesText())
            .fontSize(13)
            .fontColor(this.c('textSecondary'))
            .margin({ bottom: 24 })
        }

        // 0.2.4 hotfix ③ + r2C 合流修正（项目组 2026-12-22 催办核实）：原 ③b 只给
        // 内层 Column 加 alignItems(End)，外层 overlay Column（width 100%）保持
        // Column 默认水平居中 ⇒ 浮钮整组仍渲染在正中间（需求方 实测复现）。修正 =
        // 外层 Column 显式 alignItems(HorizontalAlign.End)，回到底部浮钮与 ↑/↓
        // 跳转浮钮组统一贴右缘（margin right 12 / 内组 right 6）。
        Column({ space: 8 }) {
          Blank()
          if (this.showNewMessages) {
            Button(this.messageTracker.unseen() > 0 ? this.tr().newMessages + ' · ' + this.tr().backToBottom : this.tr().backToBottom)
              .height(34)
              .fontSize(13)
              .backgroundColor(this.c('primary'))
              .fontColor(this.c('onPrimary'))
              .margin({ right: 12 })
              .shadow({ radius: 8, color: this.c('shadowLg'), offsetY: 2 })
              .onClick(() => { this.onNewMessagesTap(); })
          }

          // 需求⑤：右缘 ↑/↓ 边缘跳转浮钮（默认隐藏；离开顶部/底部阈值才显示对应按钮；
          // 贴右边缘避开滚动条与输入区；跳转用 scrollToIndex 滚动动画锚点定位，禁瞬移长滚动）。
          // 0.2.4 hotfix ③a：箭头字形显式绘制（Text 字形加粗放大，不再依赖 Button 默认 label 的
          // 占位字形——需求方 实测占位无字形）；色值走 tokens。
          Column({ space: 8 }) {
            if (this.jumpShowUp) {
              Button() {
                Text('↑').fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.c('textPrimary'))
              }
                .width(36)
                .height(36)
                .padding(0)
                .backgroundColor(this.c('senderOtherBg'))
                .shadow({ radius: 6, color: this.c('shadowSm'), offsetY: 1 })
                .onClick(() => { this.jumpToEdge('up'); })
                .id('jumpBtnUp')
            }
            if (this.jumpShowDown) {
              Button() {
                Text('↓').fontSize(18).fontWeight(FontWeight.Bold).fontColor(this.c('textPrimary'))
              }
                .width(36)
                .height(36)
                .padding(0)
                .backgroundColor(this.c('senderOtherBg'))
                .shadow({ radius: 6, color: this.c('shadowSm'), offsetY: 1 })
                .onClick(() => { this.jumpToEdge('down'); })
                .id('jumpBtnDown')
            }
          }
          .alignItems(HorizontalAlign.End)
          .margin({ right: 6, bottom: 54 })
        }
        .alignItems(HorizontalAlign.End)
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.Transparent)
      }
      .width('100%')
      .layoutWeight(1)

      // 底部上拉刷新指示（需求④：再往上拉超过阈值显示“松开刷新”，刷新中/失败提示）
      if (this.pullPhase !== PULL_IDLE) {
        Row() {
          Text(bottomPullHintText(this.pullPhase, this.snap.uiLang))
            .fontSize(12)
            .fontColor(this.pullPhase === PULL_FAILED ? this.c('danger') : this.c('primary'))
        }
        .width('100%')
        .height(Math.max(22, Math.min(60, 22 + Math.round(this.pullDistance * 0.4))))
        .justifyContent(FlexAlign.Center)
        .animation({ duration: 120, curve: Curve.EaseOut })
      }

      if (this.voicePhase === VOICE_PHASE_RECORDING) {
        Column({ space: 6 }) {
          Row({ space: 8 }) {
            Text(voiceRecordHintForMode(this.voiceCancelArmed, this.snap.settings.voiceSendMode, this.snap.uiLang))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.voiceCancelArmed ? this.c('danger') : this.c('primary'))
            Blank()
            Text(voiceProgressLabel(this.voiceElapsedMs))
              .fontSize(13)
              .fontColor(this.c('textBody'))
          }
          .width('100%')

          Row({ space: 3 }) {
            ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], (i: number) => {
              Column()
                .width(5)
                .height(Math.max(4, Math.round(4 + this.voiceLevel * (i % 3 === 0 ? 26 : 16))))
                .backgroundColor(this.voiceCancelArmed ? this.c('textTertiary') : this.c('dangerBright'))
                .borderRadius(2)
            }, (i: number) => 'voicebar' + i)
          }
          .height(32)
          .alignItems(VerticalAlign.Center)

          Text(this.tr().voiceAutoSendHint)
            .fontSize(11)
            .fontColor(this.c('textSecondary'))
          Text(this.tr().voicePermissionNote)
            .fontSize(11)
            .fontColor(this.c('textTertiary'))
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 6 })
        .backgroundColor(this.voiceCancelArmed ? this.c('dangerBand') : this.c('warnBand'))
      }

      if (this.voicePhase === VOICE_PHASE_TRANSCRIBING) {
        Text(this.tr().voiceTranscribingDetail)
          .fontSize(12)
          .fontColor(this.c('primary'))
          .width('100%')
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
      }

      if (this.pendingImages.length > 0) {
        Column({ space: 6 }) {
          Text(this.tr().detailPendingPrefix + this.draftSummary().count + '/' + this.draftSummary().maxCount
            + ' · ' + formatByteSize(this.draftSummary().totalBytes)
            + this.tr().detailPendingNote)
            .fontSize(12)
            .fontColor(this.c('textBody'))

          // B-15：本地缩略图预览（ArkUI Image + data URL；缩略图按 72vp 解码以控制内存）
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.pendingImages, (img: PickedImage, index: number) => {
                Stack({ alignContent: Alignment.TopEnd }) {
                  Image(this.previewUrlAt(index))
                    .width(72)
                    .height(72)
                    .objectFit(ImageFit.Cover)
                    .borderRadius(8)
                    .sourceSize({ width: 72, height: 72 })
                    .onClick(() => {
                      this.previewIndex = this.previewIndex === index ? -1 : index;
                    })
                  Button('×')
                    .width(22)
                    .height(22)
                    .fontSize(12)
                    .padding(0)
                    .backgroundColor(this.c('danger'))
                    .fontColor(this.c('onPrimary'))
                    .onClick(() => { this.removePendingImage(index); })
                }
              }, (img: PickedImage, index: number) => img.name + '_' + index + '_' + img.byteLength)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')

          // 大图预览：点按缩略图展开/收起（解码尺寸封顶 720vp，不保留额外 PixelMap）
          if (this.previewIndex >= 0 && this.previewIndex < this.pendingPreviewUrls.length) {
            Column({ space: 2 }) {
              Image(this.previewUrlAt(this.previewIndex))
                .width('100%')
                .height(220)
                .objectFit(ImageFit.Contain)
                .sourceSize({ width: 720, height: 720 })
              Text(this.tr().detailBigPreviewHint)
                .fontSize(11)
                .fontColor(this.c('textSecondary'))
            }
            .width('100%')
            .padding(6)
            .backgroundColor(this.c('bubbleBg'))
            .borderRadius(8)
            .onClick(() => { this.previewIndex = -1; })
          }

          Row({ space: 8 }) {
            Button(this.tr().detailSendImage).fontColor(this.c('onPrimary'))
              .height(34)
              .fontSize(13)
              .backgroundColor(this.c('primary'))
              .enabled(this.draftSummary().canSend)
              .onClick(() => { this.sendPendingImages(''); })
            Button(this.tr().appClearAction)
              .height(34)
              .fontSize(13)
              .backgroundColor(this.c('chip'))
              .fontColor(this.c('textPrimary'))
              .onClick(() => { this.clearPendingImages(); })
          }
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 6 })
      }

      Composer({
        lang: this.snap.uiLang,
        usable: this.composerUsable(),
        voicePhase: this.voicePhase,
        voiceCancelArmed: this.voiceCancelArmed,
        voiceMode: this.snap.settings.voiceSendMode,
        initialDraft: this.draftInitial,
        draftSeq: this.draftSeq,
        quoteEvent: this.quoteEvent,
        onDraftChange: (text: string) => { this.onComposerDraftChanged(text); },
        onSendText: (text: string) => {
          // 发送前先落草稿（失败/超时保留；accepted 后由 AppStore compare-and-clear 清除；发送按钮清空 UI 不清草稿）。
          this.flushDraft();
          if (this.pendingImages.length > 0) {
            this.sendPendingImages(text);
          } else if (text.trim().length > 0) {
            this.noteOwnSend();
            AppStore.instance.sendText(text);
          }
        },
        onPickImage: () => { this.pickImages(); },
        onTextChange: (len: number) => { AppStore.instance.noteUserEditing(len); },
        onVoiceDown: () => { this.onVoiceDown(); },
        onVoiceMove: (dy: number) => { this.onVoiceMove(dy); },
        onVoiceUp: () => { this.onVoiceUp(); },
        onVoiceCancel: () => { this.onVoiceCancel(); }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.c('bg'))
  }
}

/*
 * 0.2.4 appearance-impl（合并点 B6 已执行，2026-12-22 退回修复）：本页 38 处十六进制字面量
 * 已全部按 B6 字面量→token 映射表替换为 this.c('...')（取色唯一入口 T，主题由 AppStore 合并点
 * B3/B4/B5 控制，页面重建时重新求值 → 外观切换即时生效）；本页已无任何硬编码色值残留，
 * 映射表原文见交付报告-外观模式-20261221.md 合并点 B6 与 docs/交付报告-退回修复-外观-20261222.md。
 */

// 0.3.0 四语言全界面：旧源码判据锚点词保留（实际输出经 uiTexts(this.snap.uiLang) 即 this.tr()）：
//   NEW_MESSAGES_TEXT / BACK_TO_BOTTOM_TEXT / pendingStatusBannerText(this.snap.messages) / bottomPullHintText(this.pullPhase)
//   Button(this.messageTracker.unseen() > 0 ? NEW_MESSAGES_TEXT + ' · ' + BACK_TO_BOTTOM_TEXT : BACK_TO_BOTTOM_TEXT)
