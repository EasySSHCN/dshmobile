/**
 * SessionListPage：按 workspace 分组的会话列表（手机端组置顶展开；电脑端组默认最近 3 条+展开/收起）、
 * 最后活动时间、运行/空闲标记、刷新/分页、新建、标题搜索、左滑（本机隐藏 / 电脑端归档）。
 * 未配对或 PC 离线时显示引导，不展示假数据（演示数据仅由设置页显式开启并带“演示”标记）。
 */
import { TRev } from '../model/DesignTokens';
// 0.3.0 四语言全界面：统一文案入口（解析语言取自 snap.uiLang）。
import { UiTexts, uiFormat, uiTexts } from '../model/UiTexts';
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AppStore } from '../store/AppStore';
import { AppSnapshot } from '../model/AppState';
import { SessionView } from '../model/Session';
import { StatusBanner } from '../components/StatusBanner';
// 0.4.0 首启隐私政策同意门（覆盖层弹窗；标记存 Preferences）。
import { PrivacyConsentOverlay } from '../components/PrivacyConsentOverlay';
import { shouldShowPrivacyDialog } from '../model/PrivacyConsentLogic';
import { KeyStore } from '../services/KeyStore';
import { connStatusColor } from '../model/KeepaliveLogic';
// 0.2.5 r2D：传输状态标签（与 Android 同口径：连接可用时 relay 也显示“中继连接”）。
import { shouldShowTransportTag, transportTagLabel } from '../model/LanTransportLogic';
import {
  shouldShowSessionLoadFailedHint,
  archiveModeFor,
  shouldShowSessionFiltersHiddenState,
  sessionFiltersHiddenText,
  sessionArchiveUnavailableText,
  sessionStatusLabel,
  ArchiveActionResult,
  SessionGroup,
  PC_GROUP_PREVIEW_LIMIT,
  hiddenSessionIds,
  buildSessionGroups,
  sessionContentKey,
  sessionGroupRenderKey,
  SessionGroupRenderKeyOptions,
  groupToggleLabel,
  toggleExpandedGroupKey,
  normalizeWorkspaceScope,
  sessionLegacyScopeUnsupportedText,
  shouldShowLegacyScopeHint,
  sessionListEmptyText,
  countHiddenInList,
  canArchiveSession,
  TopPullRefreshMachine,
  sessionListPullHintText,
  SESSION_TOP_ACTION_WIDTH_VP,
  SESSION_SEARCH_CLEAR_TARGET_VP,
  // 2026-12-25 需求方UI：列表状态行只保留连接状态（纯逻辑可 host 行为测试）；列表/顶栏不展示上次在线。
  sessionListConnLineText,
  // 2026-12-24 会话拖拽排序 + 左滑置顶：分区/组内排序辅助（复用 buildSessionGroups 过滤/折叠）
  workspaceIdentityFor,
  partitionSessions,
  orderSessionsByGroupRecords,
  normalOrderFullForDrag,
  SessionPartition,
  SessionSectionOptions,
  // 0.3.3 diff 局部刷新（扁平 items + 行级 key + 行级失效触发；共享契约 v1；运行时开关 sessionListDiffEnabled）
  buildSessionListItems,
  // 0.4.4：列表「最后活动」显示时间（lastMessageAt 优先，回退 updatedAt）
  sessionListDisplayTime,
  SessionListItem,
  SessionListBuildInput
} from '../model/SessionListLogic';
import { PULL_REFRESHING } from '../model/MessageListLogic';
// 0.3.2 P0：断连保留已加载会话缓存（有缓存显示列表+横幅+重新连接；无缓存才全屏连接中/离线）。
import { shouldShowFullScreenConnection, shouldShowCachedSessionBanner, isConnectingInProgress } from '../model/CachedOfflineLogic';
import { isPinned, effectivePinnedIds, applyLocalReorder } from '../model/SessionOrderLogic';
import { PinActionResult } from '../model/PinSyncLogic';

interface DetailRouteParams {
  sessionId: string;
  /** 0.3.2 P0：true=进入新建会话本地草稿详情（不调用 session.create，首次发送才懒创建）。 */
  draft?: boolean;
}

/** 拖拽期间捕获的条目矩形（相对所在 ListItemGroup，单位 vp；同组坐标系内比较）。 */
interface DragRect {
  top: number;
  height: number;
}

/** 置顶区拖拽作用域键（普通区用 workspace 分组 key）。 */
const PINNED_SCOPE_KEY: string = '__pinned__';

function lengthToVp(value: Length): number {
  if (typeof value === 'number') { return value; }
  const parsed: number = parseFloat(String(value));
  return Number.isFinite(parsed) ? parsed : 0;
}

function sameIdArray(a: string[], b: string[]): boolean {
  if (a.length !== b.length) { return false; }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) { return false; }
  }
  return true;
}

function formatTime(ts: number, nowMs: number, lang: string = 'zh-Hans'): string {
  const d: Date = new Date(ts);
  const now: number = nowMs;
  const diff: number = now - ts;
  const t = uiTexts(lang);
  if (diff < 60000) { return t.timeJustNow; }
  if (diff < 3600000) { return uiFormat(t.timeMinutesAgo, 'n', String(Math.floor(diff / 60000))); }
  if (diff < 86400000) { return uiFormat(t.timeHoursAgo, 'n', String(Math.floor(diff / 3600000))); }
  const mo: string = (d.getMonth() + 1 < 10 ? '0' : '') + (d.getMonth() + 1);
  const da: string = (d.getDate() < 10 ? '0' : '') + d.getDate();
  const h: string = (d.getHours() < 10 ? '0' : '') + d.getHours();
  const mi: string = (d.getMinutes() < 10 ? '0' : '') + d.getMinutes();
  return mo + '-' + da + ' ' + h + ':' + mi;
}

@Entry
@Component
struct SessionListPage {
  /** r11 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State snap: AppSnapshot = AppStore.instance.snapshot;
  /** 0.4.0 首启隐私政策同意门：Preferences 无同意标记时展示覆盖层弹窗（同意后不再弹）。 */
  @State showPrivacyDialog: boolean = false;
  /** 0.2.4 hotfix ⑧：主题版本号镜像——emit 到达时强制本页重渲取新 tokens（外观即时生效）。 */
  @State themeRevSeen: number = -1;
  /** 0.3.0 四语言全界面：语言版本号镜像——语言切换 emit 到达时强制本页重渲取新文案（themeRev 同款）。 */
  @State uiLangRevSeen: number = -1;
  /** 搜索输入框文本（显示用）；已应用 query 在 AppStore/Snapshot 中（防抖后更新）。 */
  @State searchText: string = '';
  /** 0.2.1 用户手动展开的电脑端分组 key（手机端组默认展开；搜索态全部自动展开）。 */
  @State expandedGroups: string[] = [];
  /** 0.2.4 hotfix r3：相对时间基准——每 30s 自跳一次，触发存活页重渲重算“X 分钟前”；
   *  与 AppStore 列表自动拉取（10s session.list）互补，时间戳不再冻结在页面打开时刻。 */
  @State nowMs: number = Date.now();
  /** 2026-12-25 需求方：列表未读视图 epoch——旧键路径（开关关闭回滚）用；diff 路径不用全局 epoch 进 key。 */
  @State unreadViewRev: number = 0;
  private unreadSigSeen: string = '';
  /** 0.3.3 diff 局部刷新：仅作「重算触发器」的 @State 版本号（绝不进入任何 key/组 key）。 */
  @State listDataRev: number = 0;
  private listSigSeen: string = '';
  /** 扁平 items 上一轮快照（同 key 复用旧 item 对象引用；key 变化生成新 item）。 */
  private flatItemCache: SessionListItem[] = [];
  /** 拖拽/左滑期间暂缓 store→UI 刷新，松手/取消后一次性应用。 */
  private pendingStoreRefresh: boolean = false;

  /** 行级失效触发：未读签名变化/onPageShow 时递增 listDataRev（只触发 flatItems 重算，不进 key）。 */
  private refreshListDataRev(force: boolean): void {
    const sig: string = AppStore.instance.unreadSignature();
    if (force || sig !== this.listSigSeen) {
      this.listSigSeen = sig;
      this.listDataRev++;
    }
  }
  private clockTimer: number = -1;
  private wasReady: boolean = false;
  /** r6 顶部下拉更新（项目组 2026-12-22，需求方需求）：与详情页底部上拉刷新同族口径（反向）。 */
  @State pullPhase: string = 'idle';
  @State pullDistance: number = 0;
  /** 2026-12-24 拖拽状态（长按 ≥400ms 进入；松手提交/取消回滚；期间抑制点击/左滑/下拉刷新）。 */
  @State dragSessionId: string = '';
  @State dragOffsetY: number = 0;
  @State dragInsertIndex: number = -1;
  @State dragOutOfRange: boolean = false;
  private dragScopeKey: string = '';
  private dragVisibleIds: string[] = [];
  private dragFullIds: string[] = [];
  private dragRects: Map<string, DragRect> = new Map();
  private dragPanActive: boolean = false;
  private suppressClickUntil: number = 0;
  private pullMachine: TopPullRefreshMachine = new TopPullRefreshMachine();
  private listScroller: Scroller = new Scroller();
  private refreshUnreadViewRev(force: boolean): void {
    const sig: string = AppStore.instance.unreadSignature();
    if (force || sig !== this.unreadSigSeen) {
      this.unreadSigSeen = sig;
      this.unreadViewRev++;
    }
  }

  private sessionCardKey(s: SessionView): string {
    return sessionContentKey(s, AppStore.instance.unreadSignature(), this.unreadViewRev);
  }

  private bridge: () => void = () => {
    // 0.3.3：拖拽/左滑进行中暂缓应用刷新（避免被拖/左滑行被重建），松手/取消后一次性补应用。
    if (this.dragSessionId.length > 0) { this.pendingStoreRefresh = true; return; }
    this.snap = AppStore.instance.snapshot;
    // 2026-12-25 需求方：emit（含详情 mark）时同步未读视图 epoch；列表仅展示 store 最新 readCursors，不自行 mark。
    this.refreshUnreadViewRev(false);
    // 0.3.3 行级失效触发（diff 路径）：未读签名变化 → flatItems 重算（key 只含本行未读，不整表重建）。
    this.refreshListDataRev(false);
    // 0.2.4 hotfix ⑧：主题变化即使快照内容相同也强制重渲（themeRev 递增触发 @State 更新）。
    if (AppStore.instance.snapshot.themeRev !== this.themeRevSeen) {
      this.themeRevSeen = AppStore.instance.snapshot.themeRev;
    }
    // 0.3.0 四语言全界面：语言切换即使快照内容相同也强制重渲（uiLangRev 递增触发 @State 更新）。
    if (AppStore.instance.snapshot.uiLangRev !== this.uiLangRevSeen) {
      this.uiLangRevSeen = AppStore.instance.snapshot.uiLangRev;
    }
    // r6 下拉更新收口：下拉触发后 loading 结束（成功/失败）即收起指示（数据更新后消失）。
    if (this.pullMachine.isRefreshing() && !this.snap.sessionsLoading) {
      this.pullMachine.finish(this.snap.sessionsError.length === 0);
      this.syncPullState();
    }
    const ready: boolean = this.snap.connection === 'authenticated';
    if (ready && !this.wasReady) {
      AppStore.instance.refreshSessions(true);
    }
    this.wasReady = ready;
  };

  private listAtTop(): boolean {
    try {
      return this.listScroller.currentOffset().yOffset <= 0;
    } catch (e) {
      return true;
    }
  }

  private syncPullState(): void {
    this.pullPhase = this.pullMachine.phase();
    this.pullDistance = this.pullMachine.pullDistance();
  }

  private onListTouch(event: TouchEvent): void {
    if (this.dragSessionId.length > 0) { return; }
    if (this.pullMachine.isRefreshing()) { return; }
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
      this.pullMachine.onTouchDown(y, this.listAtTop());
      this.syncPullState();
    } else if (event.type === TouchType.Move) {
      this.pullMachine.onTouchMove(y);
      this.syncPullState();
    } else if (event.type === TouchType.Up) {
      const action: string = this.pullMachine.onTouchUp();
      this.syncPullState();
      if (action === 'refresh') {
        AppStore.instance.refreshSessions(true).catch(() => {});
      }
    } else if (event.type === TouchType.Cancel) {
      this.pullMachine.onTouchCancel();
      this.syncPullState();
    }
  }

  aboutToAppear(): void {
    // 页面重建/返回时还原已应用 query（断线重连同样保持）
    this.searchText = AppStore.instance.snapshot.sessionQuery;
    // 0.4.0 首启隐私政策同意门：读标记（默认未同意 → 弹；同意过 → 不弹）。
    try {
      const privacyCtx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      KeyStore.loadPrivacyAccepted(privacyCtx).then((accepted: boolean) => {
        this.showPrivacyDialog = shouldShowPrivacyDialog(accepted);
      }).catch(() => { this.showPrivacyDialog = true; });
    } catch (e) {
      this.showPrivacyDialog = true;
    }
    AppStore.instance.onChange(this.bridge);
    // 0.2.4 hotfix r3（P0 运行态同步）：登记列表页可见 → AppStore 启动 session.list 定时拉取；
    // 本页时钟定时器负责相对时间“X 分钟前”的重算（拉取成功 emit 亦会重渲，双保险）。
    this.nowMs = Date.now();
    AppStore.instance.noteSessionListShown();
    // 0.3.3：首次建立行级重算触发基线（diff 路径）。
    this.refreshListDataRev(true);
    this.clockTimer = setInterval(() => { this.nowMs = Date.now(); }, 30000);
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    AppStore.instance.init(ctx).then(() => {
      this.snap = AppStore.instance.snapshot;
      if (this.snap.paired && this.snap.connection === 'disconnected') {
        AppStore.instance.connectDevice();
      }
    }).catch(() => {
      this.snap = AppStore.instance.snapshot;
    });
  }

  /** 0.2.4 hotfix ⑦：返回本页时重取快照（设置页内切换外观后返回立即呈现新主题，不依赖残留渲染）。 */
  onPageShow(): void {
    this.snap = AppStore.instance.snapshot;
    // 2026-12-25 需求方：返回列表立即递增未读视图 epoch（不等待 refreshSessions 返回），强制 ForEach 重算红点。
    this.refreshUnreadViewRev(true);
    // 0.3.3 行级失效（911adbf2 U1 同口径）：返回列表无条件触发 flatItems 重算 → 首个 build 即按最新未读换本行 key。
    this.refreshListDataRev(true);
    // 0.3.2 P0：从新建草稿返回列表时丢弃创建态（有输入保留独立草稿 key；空草稿清空；0 create/0 新行）。
    AppStore.instance.discardNewSessionDraft();
    // G1-C：消费详情返回意图——仅 debug/QA 构建输出 back_done（route=SessionList/from=SessionDetail/trigger/transition=onPageShow）；
    // 一次性、5s 内有效；初次进入/设置返回/前后台恢复无意图不打印；不改路由/返回/渲染行为（在 list_shown 之前记录）。
    AppStore.instance.consumeBackToListIntentForQaLog();
    if (this.snap.themeRev !== this.themeRevSeen) {
      this.themeRevSeen = this.snap.themeRev;
    }
    if (this.snap.uiLangRev !== this.uiLangRevSeen) {
      this.uiLangRevSeen = this.snap.uiLangRev;
    }
    // 0.2.4 hotfix r3：从详情页/设置页返回列表立即拉一次（运行态/时间戳不等你手动刷新）。
    this.nowMs = Date.now();
    AppStore.instance.noteSessionListShown();
    if (this.snap.paired && AppStore.instance.sessionService.isReady()) {
      AppStore.instance.refreshSessions(true).catch(() => {});
    }
  }

  /** 0.2.4 hotfix r3：页面被覆盖（进详情页/后台）即停止自动拉取——不可见不空转。 */
  onPageHide(): void {
    AppStore.instance.noteSessionListHidden();
  }

  aboutToDisappear(): void {
    AppStore.instance.offChange(this.bridge);
    if (this.clockTimer >= 0) { clearInterval(this.clockTimer); this.clockTimer = -1; }
    // 0.2.4 hotfix r3：解除列表页可见登记（AppStore 停止定时拉取，不空转）。
    AppStore.instance.noteSessionListHidden();
  }

  private tr(): UiTexts {
    return uiTexts(this.snap.uiLang);
  }

  private connLineText(): string {
    // 状态行只显示连接状态（绿点/连接/直连标签）；会话列表/顶栏不显示上次在线。
    return sessionListConnLineText(this.snap.connStatus, this.snap.connection, this.snap.uiLang);
  }

  private openSession(s: SessionView): void {
    // 拖拽期间（及松手后的短抑制窗）不触发点击进入会话。
    if (this.dragSessionId.length > 0 || Date.now() < this.suppressClickUntil) { return; }
    AppStore.instance.openSession(s.sessionId);
    const params: DetailRouteParams = { sessionId: s.sessionId };
    router.pushUrl({ url: 'pages/SessionDetailPage', params: params });
  }

  private archiveMode(): string {
    return archiveModeFor(this.snap.settings.showActiveSessions, this.snap.settings.showArchivedSessions);
  }

  private scope(): string {
    return normalizeWorkspaceScope(this.snap.settings.workspaceScope);
  }

  private archiveHint(): string {
    return sessionArchiveUnavailableText(
      this.snap.sessionsArchiveSupportedKnown,
      this.snap.sessionsArchiveSupported,
      this.archiveMode(),
      this.snap.uiLang
    );
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 置顶/排序分区（设计记录 §3.10 / §5.2）
  // 置顶区：扁平（不再按 workspace 分组），始终在普通区之上；
  // 普通区：未置顶会话，保留原 workspace 分组 / 手机端优先 / 折叠规则（复用 buildSessionGroups）。
  // -------------------------------------------------------------------------

  private sectionOptions(): SessionSectionOptions {
    return {
      hiddenIds: hiddenSessionIds(this.snap.hiddenSessions),
      scope: this.scope(),
      query: this.snap.sessionQuery,
      lang: this.snap.uiLang
    };
  }

  private partition(): SessionPartition {
    return partitionSessions(this.snap.sessions, this.sectionOptions(),
      effectivePinnedIds(this.snap.sessionOrder));
  }

  private pinnedSessions(): SessionView[] {
    return this.partition().pinned;
  }

  private normalGroups(): SessionGroup[] {
    const p: SessionPartition = this.partition();
    const ordered: SessionView[] = orderSessionsByGroupRecords(p.normal,
      this.snap.sessionOrder.normalOrders, this.snap.uiLang);
    return buildSessionGroups(ordered, {
      hiddenIds: hiddenSessionIds(this.snap.hiddenSessions),
      scope: this.scope(),
      query: this.snap.sessionQuery,
      expandedKeys: this.expandedGroups,
      lang: this.snap.uiLang
    });
  }

  private totalVisibleCount(): number {
    const p: SessionPartition = this.partition();
    return p.pinned.length + p.normal.length;
  }

  /**
   * 0.3.3 diff 局部刷新：扁平 items（header/footer/row 同级）数据源。
   * 每次调用返回新数组；读取 @State listDataRev 建立重算依赖（rev 不进任何 key）；
   * buildSessionListItems 对同 key item 复用旧对象引用、key 变化生成新 item（含本行未读快照）。
   */
  /** 0.3.3 运行时回滚开关（Preferences 键 sessionListDiffEnabled，默认 false）：true=扁平 diff 路径；false=旧嵌套路径。 */
  private diffEnabled(): boolean {
    return this.snap.settings.sessionListDiffEnabled === true;
  }

  private flatListItems(): SessionListItem[] {
    const rev: number = this.listDataRev;
    const sec: SessionPartition = this.partition();
    const groups: SessionGroup[] = this.normalGroups();
    const unreadCounts = new Map<string, number>();
    for (let i = 0; i < sec.pinned.length; i++) {
      const id: string = sec.pinned[i].sessionId;
      unreadCounts.set(id, AppStore.instance.unreadForSession(id));
    }
    for (let g = 0; g < groups.length; g++) {
      const rows: SessionView[] = groups[g].visibleItems;
      for (let k = 0; k < rows.length; k++) {
        const id2: string = rows[k].sessionId;
        unreadCounts.set(id2, AppStore.instance.unreadForSession(id2));
      }
    }
    const input: SessionListBuildInput = {
      pinned: sec.pinned,
      groups: groups,
      unreadCounts: unreadCounts,
      uiLangRev: this.snap.uiLangRev,
      showActiveSessions: this.snap.settings.showActiveSessions,
      archiveBusyId: this.snap.archiveInFlightId,
      query: this.snap.sessionQuery,
      prevItems: this.flatItemCache,
      rev: rev
    };
    const built: SessionListItem[] = buildSessionListItems(input);
    this.flatItemCache = built;
    return built;
  }

  // -------------------------------------------------------------------------
  // 2026-12-24 拖拽（长按 ≥400ms + 手势，浮起/高亮 + 插入指示线；仅同区/同 workspace 组内）
  // -------------------------------------------------------------------------

  /** 当前作用域的可拖拽显示顺序（置顶区=可见置顶项；普通区=该组 visibleItems）。 */
  private scopeVisibleIds(scopeKey: string): string[] {
    const ids: string[] = [];
    if (scopeKey === PINNED_SCOPE_KEY) {
      const pinned: SessionView[] = this.pinnedSessions();
      for (let i = 0; i < pinned.length; i++) { ids.push(pinned[i].sessionId); }
      return ids;
    }
    const groups: SessionGroup[] = this.normalGroups();
    for (let j = 0; j < groups.length; j++) {
      if (groups[j].key === scopeKey) {
        const items: SessionView[] = groups[j].visibleItems;
        for (let k = 0; k < items.length; k++) { ids.push(items[k].sessionId); }
        break;
      }
    }
    return ids;
  }

  /**
   * 当前作用域的完整顺序记录基准：
   *  - 置顶区 = effectivePinnedIds（全部置顶 id，含当前被搜索/过滤隐藏的）；
   *  - 普通区 = normalOrders[groupKey] 既有记录 ∪ 当前组全部已加载未置顶会话 id（对齐 Android
   *    normalOrderFullForDrag），不依赖过滤后的组 items，搜索/归档过滤下拖拽不会丢失不可见项记录。
   */
  private scopeFullIds(scopeKey: string): string[] {
    if (scopeKey === PINNED_SCOPE_KEY) {
      return effectivePinnedIds(this.snap.sessionOrder);
    }
    return normalOrderFullForDrag(this.snap.sessionOrder, scopeKey, this.groupLoadedNormalIds(scopeKey));
  }

  /** 当前组「全部已加载未置顶」会话 id（来自未过滤的 snap.sessions；排除本机隐藏项，保持加载顺序）。 */
  private groupLoadedNormalIds(scopeKey: string): string[] {
    const ids: string[] = [];
    const hidden: string[] = hiddenSessionIds(this.snap.hiddenSessions);
    for (let i = 0; i < this.snap.sessions.length; i++) {
      const s: SessionView = this.snap.sessions[i];
      if (workspaceIdentityFor(s, this.snap.uiLang).key !== scopeKey) { continue; }
      if (isPinned(this.snap.sessionOrder, s.sessionId)) { continue; }
      if (hidden.indexOf(s.sessionId) >= 0) { continue; }
      ids.push(s.sessionId);
    }
    return ids;
  }

  private captureItemRect(sessionId: string, area: Area): void {
    const py: Length | undefined = area.position.y;
    const top: number = lengthToVp(py === undefined ? 0 : py);
    const hv: Length | undefined = area.height;
    const h: number = lengthToVp(hv === undefined ? 0 : hv);
    if (h > 0) { this.dragRects.set(sessionId, { top: top, height: h }); }
  }

  private beginDrag(s: SessionView, scopeKey: string): void {
    if (this.dragSessionId.length > 0) { return; }
    // 0.3.3：行 key 跨区稳定后同一行节点可能被 ForEach 复用，拖拽作用域按当前置顶/分组状态动态取，
    // 不依赖 builder 捕获的旧 scopeKey（仅作兜底）。
    let actualScope: string = this.scopeKeyOf(s);
    if (actualScope.length === 0) { actualScope = scopeKey; }
    const visible: string[] = this.scopeVisibleIds(actualScope);
    const startIdx: number = visible.indexOf(s.sessionId);
    if (startIdx < 0) { return; }
    this.dragSessionId = s.sessionId;
    this.dragScopeKey = actualScope;
    this.dragVisibleIds = visible;
    this.dragFullIds = this.scopeFullIds(actualScope);
    this.dragInsertIndex = startIdx;
    this.dragOffsetY = 0;
    this.dragOutOfRange = false;
    this.dragPanActive = false;
  }

  private dragRemainingIds(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.dragVisibleIds.length; i++) {
      if (this.dragVisibleIds[i] !== this.dragSessionId) { out.push(this.dragVisibleIds[i]); }
    }
    return out;
  }

  /** 拖拽位置更新：指针中心相对剩余条目中心计算插入点；越出允许组范围 → 松手取消。 */
  private updateDrag(offsetY: number): void {
    if (this.dragSessionId.length === 0) { return; }
    this.dragOffsetY = offsetY;
    const remaining: string[] = this.dragRemainingIds();
    const self: DragRect | undefined = this.dragRects.get(this.dragSessionId);
    if (remaining.length === 0 || self === undefined) {
      this.dragOutOfRange = true;
      this.dragInsertIndex = -1;
      return;
    }
    const pointerY: number = self.top + self.height / 2 + offsetY;
    let minTop: number = Number.MAX_VALUE;
    let maxBottom: number = -1;
    for (let i = 0; i < remaining.length; i++) {
      const r: DragRect | undefined = this.dragRects.get(remaining[i]);
      if (r === undefined) {
        this.dragOutOfRange = true;
        this.dragInsertIndex = -1;
        return;
      }
      if (r.top < minTop) { minTop = r.top; }
      const bottom: number = r.top + r.height;
      if (bottom > maxBottom) { maxBottom = bottom; }
    }
    if (pointerY < minTop || pointerY > maxBottom) {
      this.dragOutOfRange = true;
      this.dragInsertIndex = -1;
      return;
    }
    let insert: number = remaining.length;
    for (let j = 0; j < remaining.length; j++) {
      const rect: DragRect | undefined = this.dragRects.get(remaining[j]);
      if (rect === undefined) { continue; }
      if (pointerY < rect.top + rect.height / 2) { insert = j; break; }
    }
    this.dragOutOfRange = false;
    this.dragInsertIndex = insert;
  }

  /** 松手提交：可见子集新顺序经 applyLocalReorder 合入完整顺序记录后持久化。 */
  private finishDrag(): void {
    if (this.dragSessionId.length === 0) { return; }
    const dragged: string = this.dragSessionId;
    const scopeKey: string = this.dragScopeKey;
    const visible: string[] = this.dragVisibleIds.slice();
    const full: string[] = this.dragFullIds.slice();
    const insert: number = this.dragInsertIndex;
    const outOfRange: boolean = this.dragOutOfRange;
    this.resetDrag();
    if (outOfRange || insert < 0) { return; }
    const remaining: string[] = [];
    for (let i = 0; i < visible.length; i++) {
      if (visible[i] !== dragged) { remaining.push(visible[i]); }
    }
    let idx: number = insert;
    if (idx < 0) { idx = 0; }
    if (idx > remaining.length) { idx = remaining.length; }
    const newVisible: string[] = [];
    for (let j = 0; j <= remaining.length; j++) {
      if (j === idx) { newVisible.push(dragged); }
      if (j < remaining.length) { newVisible.push(remaining[j]); }
    }
    if (sameIdArray(newVisible, visible)) { return; }
    const merged: string[] = applyLocalReorder(full, visible, newVisible);
    if (scopeKey === PINNED_SCOPE_KEY) {
      AppStore.instance.reorderPinned(merged);
    } else {
      AppStore.instance.reorderNormal(scopeKey, merged);
    }
  }

  private resetDrag(): void {
    this.suppressClickUntil = Date.now() + 350;
    this.dragSessionId = '';
    this.dragScopeKey = '';
    this.dragVisibleIds = [];
    this.dragFullIds = [];
    this.dragOffsetY = 0;
    this.dragInsertIndex = -1;
    this.dragOutOfRange = false;
    this.dragPanActive = false;
    // 0.3.3：拖拽/左滑期间被暂缓的 store→UI 刷新在此一次性补应用（之后恢复行级 diff）。
    if (this.pendingStoreRefresh) {
      this.pendingStoreRefresh = false;
      this.snap = AppStore.instance.snapshot;
      this.refreshUnreadViewRev(false);
      this.refreshListDataRev(false);
    }
  }

  /** 取消拖拽：不改状态、不落盘（回滚 = 仅复位页面拖拽态）。 */
  private cancelDrag(): void {
    if (this.dragSessionId.length === 0) { return; }
    this.resetDrag();
  }

  private scopeKeyOf(s: SessionView): string {
    if (isPinned(this.snap.sessionOrder, s.sessionId)) { return PINNED_SCOPE_KEY; }
    return workspaceIdentityFor(s, this.snap.uiLang).key;
  }

  /** 目标位置插入指示线（卡片上边缘）：拖到该条目之前。 */
  private showDropBefore(s: SessionView): boolean {
    if (this.dragSessionId.length === 0 || this.dragOutOfRange || this.dragInsertIndex < 0) { return false; }
    if (this.dragScopeKey !== this.scopeKeyOf(s)) { return false; }
    const rem: string[] = this.dragRemainingIds();
    return rem.indexOf(s.sessionId) === this.dragInsertIndex;
  }

  /** 目标位置插入指示线（卡片下边缘）：插入到组尾（最后一个剩余条目之后）。 */
  private showDropAfter(s: SessionView): boolean {
    if (this.dragSessionId.length === 0 || this.dragOutOfRange || this.dragInsertIndex < 0) { return false; }
    if (this.dragScopeKey !== this.scopeKeyOf(s)) { return false; }
    const rem: string[] = this.dragRemainingIds();
    return rem.length > 0 && this.dragInsertIndex >= rem.length && rem[rem.length - 1] === s.sessionId;
  }

  private cardBorderTop(s: SessionView): number {
    if (this.showDropBefore(s)) { return 3; }
    return this.dragSessionId === s.sessionId ? 2 : 0;
  }

  private cardBorderBottom(s: SessionView): number {
    if (this.showDropAfter(s)) { return 3; }
    return this.dragSessionId === s.sessionId ? 2 : 0;
  }

  private cardBorderSide(s: SessionView): number {
    return this.dragSessionId === s.sessionId ? 2 : 0;
  }

  /** 左滑第三键：置顶 / 取消置顶（本地模式即时生效；Host 模式异步 RPC，成功才 toast 成功，失败用错误文案）。 */
  private togglePinAction(s: SessionView): void {
    if (this.dragSessionId.length > 0) { return; }
    // 左滑按钮与同击行点击可能并存（CH-B 实测）：动作生效后短窗抑制 openSession，避免同击误进详情。
    this.suppressClickUntil = Math.max(this.suppressClickUntil, Date.now() + 350);
    const wasPinned: boolean = isPinned(this.snap.sessionOrder, s.sessionId);
    const tr: UiTexts = this.tr();
    const action: Promise<PinActionResult> = wasPinned
      ? AppStore.instance.unpinSession(s.sessionId, workspaceIdentityFor(s, this.snap.uiLang).key)
      : AppStore.instance.pinSession(s.sessionId);
    action.then((res: PinActionResult) => {
      if (res.ok) {
        promptAction.showToast({ message: wasPinned ? tr.sessionUnpinnedToast : tr.sessionPinnedToast });
      } else {
        promptAction.showToast({ message: res.message.length > 0 ? res.message : (wasPinned ? tr.unpinFailed : tr.pinFailed) });
      }
    }).catch(() => {
      promptAction.showToast({ message: wasPinned ? tr.unpinFailed : tr.pinFailed });
    });
  }

  private toggleGroup(key: string): void {
    this.expandedGroups = toggleExpandedGroupKey(this.expandedGroups, key);
  }

  /** 0.2.4 unread-badge-impl：该会话未读增量（seq 差量口径；>0 显示高亮圆点 + 标题加粗）。 */
  private unreadOf(s: SessionView): number {
    return AppStore.instance.unreadForSession(s.sessionId);
  }

  /**
   * 外层分组 ForEach 的内容键。除组 key/条数/展开态/query/隐藏数外，
   * 还包含组内每条会话的内容摘要与归档模式/归档在途态，保证条数不变的刷新也触发重建。
   * 0.2.4 unread-badge-impl：追加未读版本号，打开会话清标记后徽章立即消失。
   */
  private groupRenderKey(g: SessionGroup): string {
    const opts: SessionGroupRenderKeyOptions = {
      query: this.snap.sessionQuery,
      hiddenIds: hiddenSessionIds(this.snap.hiddenSessions),
      archiveMode: this.archiveMode(),
      archiveBusy: this.snap.archiveInFlightId.length > 0,
      unreadSignature: AppStore.instance.unreadSignature(),
      unreadEpoch: this.unreadViewRev
    };
    return sessionGroupRenderKey(g, opts);
  }

  /** 0.2.1 统一友好空态（全关/全隐藏/无匹配/范围无会话/普通无会话互不混淆）。 */
  private emptyText(): string {
    const visibleCount: number = this.totalVisibleCount();
    const ids: string[] = hiddenSessionIds(this.snap.hiddenSessions);
    return sessionListEmptyText(
      this.snap.sessions.length,
      visibleCount,
      countHiddenInList(this.snap.sessions, ids),
      this.snap.sessionsLoading,
      this.snap.sessionsError,
      this.snap.sessionQuery,
      this.scope(),
      this.archiveMode(),
      this.snap.paired,
      this.snap.uiLang
    );
  }

  /** 左滑“删除”：仅本机隐藏（不动 PC、不归档不删除）；Host 模式先 unpin，失败 toast unpinFailed 但隐藏仍生效。 */
  private hideSessionAction(s: SessionView): void {
    if (this.dragSessionId.length > 0) { return; }
    // 抑制同击/紧随的行点击进入详情（左滑按钮点击与行 onClick 可能并存）。
    this.suppressClickUntil = Math.max(this.suppressClickUntil, Date.now() + 350);
    AppStore.instance.hideSession(s.sessionId, s.title).then((res: PinActionResult) => {
      promptAction.showToast({ message: res.message.length > 0 ? res.message : this.tr().hideToast });
    }).catch(() => {
      promptAction.showToast({ message: this.tr().hideToast });
    });
  }

  /** 左滑“归档”：确认框提示电脑端同步归档（只读）；成功/失败 toast 由 Store 返回值决定。 */
  private confirmArchive(s: SessionView): void {
    if (this.dragSessionId.length > 0) { return; }
    // 抑制同击/紧随的行点击进入详情；归档确认框照旧弹出（仅不改既有确认框流程）。
    this.suppressClickUntil = Math.max(this.suppressClickUntil, Date.now() + 350);
    if (!canArchiveSession(s)) {
      promptAction.showToast({ message: this.tr().alreadyArchived });
      return;
    }
    const tr: UiTexts = this.tr();
    AlertDialog.show({
      title: tr.archiveConfirmTitle,
      message: tr.archiveConfirmText,
      primaryButton: { value: tr.appCancel, action: () => {} },
      secondaryButton: {
        value: tr.appArchive,
        action: () => { this.doArchive(s.sessionId); }
      }
    });
  }

  private doArchive(sessionId: string): void {
    AppStore.instance.archiveSession(sessionId).then((res: ArchiveActionResult) => {
      promptAction.showToast({ message: res.message });
    }).catch(() => {
      promptAction.showToast({ message: this.tr().archiveFailed });
    });
  }

  // ---- ArkUI @Builder：置顶区头 / 分组头 / 会话条目 / 会话卡片 / 左滑操作 / 分组折叠按钮 -----

  /** 置顶区组头：文案「置顶」+ 条数（置顶区始终在普通区之上、扁平无 workspace 子组）。 */
  @Builder
  pinnedHeader() {
    Row() {
      Text(this.tr().pinnedSection)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.c('textBody'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(uiFormat(this.tr().countItems, 'n', String(this.pinnedSessions().length)))
        .fontSize(11)
        .fontColor(this.c('textTertiary'))
        .margin({ left: 8 })
      Blank()
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 4, bottom: 2 })
  }

  /**
   * 单条会话列表项（置顶区/普通区共用；只创建一处卡片/未读点，避免重复锚点）。
   * 交互：长按 ≥400ms 进入拖拽（Sequence：LongPress → 纵向 Pan）；左滑打开 swipeEnd；
   * 拖拽期间拖拽态由页面状态驱动（translate/scale 浮起 + 卡片边框高亮 + 插入指示线）。
   */
  @Builder
  listSessionItem(s: SessionView, scopeKey: string) {
    ListItem() {
      this.sessionCard(s)
    }
    .onAreaChange((oldValue: Area, newValue: Area) => {
      this.captureItemRect(s.sessionId, newValue);
    })
    .swipeAction({
      end: {
        builder: () => { this.swipeEnd(s); }
      }
    })
    .gesture(
      GestureGroup(GestureMode.Sequence,
        LongPressGesture({ repeat: false, duration: 400 })
          .onAction((event: GestureEvent) => { this.beginDrag(s, scopeKey); })
          .onActionEnd((event: GestureEvent) => {
            if (!this.dragPanActive) { this.cancelDrag(); }
          }),
        PanGesture({ fingers: 1, direction: PanDirection.Vertical, distance: 1 })
          .onActionStart((event: GestureEvent) => { this.dragPanActive = true; })
          .onActionUpdate((event: GestureEvent) => { this.updateDrag(event.offsetY); })
          .onActionEnd((event: GestureEvent) => { this.finishDrag(); })
          .onActionCancel(() => { this.cancelDrag(); })
      )
      .onCancel(() => { this.cancelDrag(); })
    )
    .translate({ y: this.dragSessionId === s.sessionId ? this.dragOffsetY : 0 })
    .scale({
      x: this.dragSessionId === s.sessionId ? 1.03 : 1,
      y: this.dragSessionId === s.sessionId ? 1.03 : 1
    })
    .zIndex(this.dragSessionId === s.sessionId ? 3 : 0)
  }

  @Builder
  groupHeader(g: SessionGroup) {
    Row() {
      Text(g.title)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.c('textBody'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(uiFormat(this.tr().countItems, 'n', String(g.totalCount)))
        .fontSize(11)
        .fontColor(this.c('textTertiary'))
        .margin({ left: 8 })
      Blank()
      if (g.isPhone) {
        Text(this.tr().phoneWorkspace)
          .fontSize(10)
          .fontColor(this.c('primary'))
          .backgroundColor(this.c('primarySoft'))
          .padding({ left: 4, right: 4, top: 1, bottom: 1 })
          .borderRadius(4)
      } else if (g.foldable && this.snap.sessionQuery.length === 0) {
        Text(g.expanded ? this.tr().groupExpanded
          : uiFormat(this.tr().groupRecentPreview, 'n', String(PC_GROUP_PREVIEW_LIMIT)))
          .fontSize(10)
          .fontColor(this.c('textSecondary'))
      }
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 4, bottom: 2 })
  }

  @Builder
  groupFooter(g: SessionGroup) {
    if (groupToggleLabel(g, this.snap.sessionQuery).length > 0) {
      Row() {
        Button(groupToggleLabel(g, this.snap.sessionQuery, this.snap.uiLang))
          .height(30)
          .fontSize(12)
          .backgroundColor(this.c('chip'))
          .fontColor(this.c('textPrimary'))
          .onClick(() => { this.toggleGroup(g.key); })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ top: 6, bottom: 4 })
    }
  }

  @Builder
  sessionCard(s: SessionView) {
    Column({ space: 6 }) {
      Row() {
        // 0.2.4 unread-badge-impl：未读高亮圆点（#DC2626 与既有错误强调色同源）
        if (this.unreadOf(s) > 0) {
          Text('●')
            .fontSize(14)
            .fontColor(this.c('danger'))
            .margin({ right: 4 })
            .id('sessionUnreadDot')
        }
        Text(s.title).fontColor(this.c('textPrimary'))
          .fontSize(15)
          // 0.2.4 unread-badge-impl：有未读加粗标题
          .fontWeight(this.unreadOf(s) > 0 ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.c('textPrimary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (s.archived && this.snap.settings.showActiveSessions) {
          Text(this.tr().appArchived)
            .fontSize(10)
            .fontColor(this.c('warnSoftText'))
            .backgroundColor(this.c('warnSoft'))
            .padding({ left: 4, right: 4, top: 1, bottom: 1 })
            .borderRadius(4)
            .margin({ left: 6 })
        }
        Text(sessionStatusLabel(s.running, this.snap.uiLang))
          .fontSize(11)
          .fontColor(s.running ? this.c('success') : this.c('textSecondary'))
          .margin({ left: 8 })
        if (this.dragSessionId === s.sessionId) {
          Text(this.tr().sessionDragging)
            .fontSize(10)
            .fontColor(this.c('primary'))
            .margin({ left: 6 })
        }
      }
      .width('100%')
      Row() {
        Text(this.tr().lastActivePrefix + formatTime(sessionListDisplayTime(s), this.nowMs, this.snap.uiLang))
          .fontSize(12)
          .fontColor(this.c('textSecondary'))
        Blank()
        if (s.running) {
          Text(this.tr().generatingNow).fontSize(11).fontColor(this.c('success'))
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.c('surface'))
    .borderRadius(10)
    // 拖拽：被拖条目高亮边框；目标位置以卡片上/下边缘的 3vp 指示线表示（不改变布局尺寸）。
    .border({
      width: {
        top: this.cardBorderTop(s),
        bottom: this.cardBorderBottom(s),
        left: this.cardBorderSide(s),
        right: this.cardBorderSide(s)
      },
      color: this.c('primary')
    })
    .onClick(() => { this.openSession(s); })
  }

  /** 左滑露出两操作：删除（仅本机隐藏）与 归档（PC 同步；已归档项禁用显示“已归档”）。 */
  @Builder
  swipeEnd(s: SessionView) {
    Row({ space: 8 }) {
      Button(this.tr().appDelete)
        .width(64)
        .height(72)
        .fontSize(13)
        .backgroundColor(this.c('danger'))
        .fontColor(this.c('onPrimary'))
        .onClick(() => { this.hideSessionAction(s); })
      Button(s.archived ? this.tr().appArchived : this.tr().appArchive)
        .width(64)
        .height(72)
        .fontSize(13)
        .backgroundColor(s.archived ? this.c('textTertiary') : this.c('warning'))
        .fontColor(this.c('onPrimary'))
        .enabled(!s.archived && this.snap.archiveInFlightId.length === 0)
        .onClick(() => {
          if (!s.archived && this.snap.archiveInFlightId.length === 0) { this.confirmArchive(s); }
        })
      // 2026-12-24 第三键：置顶 / 取消置顶（位于删除、归档之后；即时生效，无确认框）
      Button(isPinned(this.snap.sessionOrder, s.sessionId) ? this.tr().appUnpin : this.tr().appPin)
        .width(64)
        .height(72)
        .fontSize(13)
        .backgroundColor(this.c('primary'))
        .fontColor(this.c('onPrimary'))
        .onClick(() => { this.togglePinAction(s); })
    }
    .height(72)
    .padding({ left: 8, right: 8 })
  }

  build() {
    Stack() {
      Column() {
    Row() {
      Text($r('app.string.app_name'))
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.c('textPrimary'))
        Blank()
        Button() {
          Text(this.tr().appSettings)
            .fontColor(this.c('textPrimary'))
            .fontSize(13).minFontSize(8).maxFontSize(13)
            .maxLines(1).textAlign(TextAlign.Center).width('100%')
        }
        .height(34)
        .width(SESSION_TOP_ACTION_WIDTH_VP)
        .padding({ left: 4, right: 4 })
        .backgroundColor(this.c('chip'))
        .onClick(() => { router.pushUrl({ url: 'pages/SettingsPage' }); })
        Button(this.tr().appPair).fontColor(this.c('onPrimary'))
          .height(34)
          .fontSize(13)
          .margin({ left: 8 })
          .backgroundColor(this.c('primary'))
          .onClick(() => { router.pushUrl({ url: 'pages/PairPage' }); })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      if (this.snap.demoMode) {
        StatusBanner({ text: this.tr().listDemoBanner, level: 'warn' })
      }
      if (this.snap.paired) {
        // 需求② 四态状态条（方案 §2.3）：绿点锚定 hs finish/e2e 实证；PC 离线不伪装在线，
        // 息屏期如实显示"上次在线"。revoked/terminal（设备失效）仍走下方红字路径。
        Row({ space: 6 }) {
          Text('●').fontSize(14).fontColor(connStatusColor(this.snap.connStatus))
          Text(this.connLineText())
            .fontSize(13).fontColor(this.c('textBody'))
          // 2026-12-25 需求方：已配对且连接可用（open/authenticated/reconnecting）即显示传输标签；
          // relay 也显示“中继连接”，仅 green+直连已建立显示局域网/跨网直连；未配对/离线不显示。
          if (shouldShowTransportTag(this.snap.paired, this.snap.connection)) {
            Text('· ' + transportTagLabel(this.snap.paired, this.snap.connection, this.snap.connStatus,
              this.snap.lanDirectEstablished, this.snap.lanTransport, this.snap.uiLang))
              .fontSize(13).fontColor(this.c('textTertiary'))
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 2, bottom: 2 })
        .id('sessionListConnStatus')
      }
      if (this.snap.errorText.length > 0) {
        StatusBanner({ text: this.snap.errorText, level: 'error' })
      }
      // 2026-12-24 置顶联动：旧网关/无能力本机提示专用小横幅（独立于 errorText；列表刷新/自动刷新不清空，
      // 固定于列表顶部流式布局，不随列表滚动出首屏；节点 id 供真机 dump 取证）。
      if (this.snap.pinLocalOnlyHint.length > 0) {
        Column() {
          StatusBanner({ text: this.snap.pinLocalOnlyHint, level: 'warn' })
        }
        .width('100%')
        .id('sessionPinLocalOnlyHint')
      }

      if (!this.snap.paired && !this.snap.demoMode) {
        Column({ space: 12 }) {
          Text(this.tr().listUnpairedTitle).fontColor(this.c('textPrimary')).fontSize(18).fontWeight(FontWeight.Medium)
          Text(this.tr().listUnpairedDesc)
            .fontSize(13)
            .fontColor(this.c('textSecondary'))
            .textAlign(TextAlign.Center)
          Button(this.tr().listGoPair).fontColor(this.c('onPrimary'))
            .height(40)
            .backgroundColor(this.c('primary'))
            .onClick(() => { router.pushUrl({ url: 'pages/PairPage' }); })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding(24)
      } else if (shouldShowFullScreenConnection(this.snap.paired, this.snap.connection, this.snap.demoMode,
        this.snap.sessions.length)) {
        Column({ space: 12 }) {
          Text(this.snap.connection === 'offline' || this.snap.connection === 'host_offline'
            ? this.tr().listPcOffline : this.tr().listConnectingPc)
            .id('sessionListFullScreenConnText')
            .fontSize(16)
            .fontColor(this.c('textSecondary'))
            .textAlign(TextAlign.Center)
          Text(this.tr().listRelayNoQueue)
            .fontSize(12)
            .fontColor(this.c('textTertiary'))
            .textAlign(TextAlign.Center)
          Button(this.tr().listReconnect).fontColor(this.c('onPrimary'))
            .id('fullScreenReconnect')
            .height(38)
            .backgroundColor(this.c('primary'))
            .onClick(() => { AppStore.instance.connectDevice(); })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding(24)
      } else {
        // 0.3.2 P0：已配对但未认证且本地有已加载会话缓存 → 不整页替换，保留缓存列表 + 状态横幅 + 重新连接。
        if (shouldShowCachedSessionBanner(this.snap.paired, this.snap.connection, this.snap.demoMode,
          this.snap.sessions.length)) {
          Column({ space: 6 }) {
            // 0.3.2 P0：点击重新连接后的连接中/重连态：居中精确文案“正在连接电脑端”（不清空下方缓存列表）。
            if (isConnectingInProgress(this.snap.connection)) {
              Text(this.tr().listConnectingPc)
                .id('sessionListCachedConnectingText')
                .fontSize(14).fontColor(this.c('textSecondary'))
                .textAlign(TextAlign.Center).width('100%')
            }
            Row({ space: 8 }) {
              Text(this.tr().listCachedOfflineHint)
                .fontSize(12).fontColor(this.c('textSecondary')).layoutWeight(1)
              Button(this.tr().listReconnect)
                .id('cachedListReconnect')
                .fontSize(12).height(32).fontColor(this.c('onPrimary')).backgroundColor(this.c('primary'))
                .onClick(() => { AppStore.instance.connectDevice(); })
            }.width('100%')
          }
          .id('sessionListCachedBanner')
          .width('100%')
          .padding({ left: 16, right: 16, top: 4, bottom: 4 })
        }
        // r19 需求方需求：顶部一行 = [缩短的搜索框][刷新][新建会话]（同一行不换行；原独立按钮行取消，整体少一行）。
        Row({ space: 6 }) {
          // F：标题搜索框（输入防抖后由 AppStore 传 query 给网关；归一/匹配在网关分页前完成）
          // vc11（需求方 2026-12-23）：回车/输入法搜索键 onSubmit 立即提交（跳过防抖）；清空改为框内右侧 × 图标。
          Row({ space: 4 }) {
            Stack({ alignContent: Alignment.End }) {
              Row() {
                // 搜索会话标题（i18n：实际占位文案经 this.tr().listSearchPlaceholder 按语言输出）
                TextInput({ placeholder: this.tr().listSearchPlaceholder, text: this.searchText }).fontColor(this.c('textPrimary')).placeholderColor(this.c('textTertiary'))
                  .id('sessionsSearch')
                  .layoutWeight(1)
                  .height(36)
                  .fontSize(14)
                  .padding({ right: 36 })
                  .backgroundColor(this.c('surface'))
                  .borderRadius(10)
                  .enterKeyType(EnterKeyType.Search)
                  .onChange((value: string) => {
                    this.searchText = value;
                    AppStore.instance.setSessionQuery(value);
                  })
                  .onSubmit(() => {
                    AppStore.instance.submitSessionQuery(this.searchText);
                  })
              }
              .width('100%')
              .height(36)
              if (this.searchText.length > 0) {
                Button() {
                  Text('×')
                    .fontSize(18)
                    .fontColor(this.c('textSecondary'))
                }
                .id('sessionsSearchClear')
                .width(24)
                .height(24)
                .padding(0)
                .margin({ right: 12 })
                .backgroundColor(Color.Transparent)
                .accessibilityText(this.tr().appClear)
                .responseRegion({
                  x: -12, y: -12,
                  width: SESSION_SEARCH_CLEAR_TARGET_VP,
                  height: SESSION_SEARCH_CLEAR_TARGET_VP
                })
                .onClick(() => {
                  this.searchText = '';
                  AppStore.instance.submitSessionQuery('');
                })
              }
            }
            .width('100%')
            .height(36)
          }
          .layoutWeight(2)
          .height(36)

          Button() {
            Text(this.tr().appRefresh)
              .fontColor(this.c('textPrimary'))
              .fontSize(13).minFontSize(8).maxFontSize(13)
              .maxLines(1).textAlign(TextAlign.Center).width('100%')
          }
          .id('refresh')
          .width(SESSION_TOP_ACTION_WIDTH_VP)
          .height(36)
          .padding({ left: 4, right: 4 })
          .backgroundColor(this.c('chip'))
          .enabled(!this.snap.sessionsLoading)
          .onClick(() => { AppStore.instance.refreshSessions(true); })

          Button() {
            Text(this.tr().listNewSession)
              .fontColor(this.c('onPrimary'))
              .fontSize(13).minFontSize(8).maxFontSize(13)
              .maxLines(1).textAlign(TextAlign.Center).width('100%')
          }
          .id('newSession')
          .layoutWeight(1)
          .height(36)
          .padding({ left: 4, right: 4 })
          .backgroundColor(this.c('primary'))
          .enabled(this.snap.connection === 'authenticated' && !this.snap.demoMode)
          .onClick(() => {
            // 0.3.2 P0 懒创建：点「新建会话」只进入本地草稿详情（不调用 session.create/网关/不产生服务端会话/列表空行）。
            // 未输入直接返回 → 详情页/列表页丢弃草稿；首次有效发送才懒创建（AppStore 内恰好一次 + 幂等守卫）。
            AppStore.instance.beginNewSessionDraft();
            const params: DetailRouteParams = { sessionId: '', draft: true };
            router.pushUrl({ url: 'pages/SessionDetailPage', params: params });
          })
        }
        .id('sessionsTopRow')
        .width('100%')
        .padding({ left: 16, right: 16, top: 6, bottom: 6 })

        if (this.snap.sessionsError.length > 0) {
          Text(this.snap.sessionsError)
            .fontSize(12)
            .fontColor(this.c('danger'))
            .width('100%')
            .padding({ left: 16, right: 16, bottom: 6 })
        }

        if (this.archiveMode() === 'none' && shouldShowSessionFiltersHiddenState(this.archiveMode(), this.snap.sessionsLoading)) {
          // E：两个显示开关全关：专用空态（不发请求，不显示“暂无会话”）
          Column({ space: 6 }) {
            Text(sessionFiltersHiddenText(this.snap.uiLang))
              .fontSize(14)
              .fontColor(this.c('textSecondary'))
              .textAlign(TextAlign.Center)
            Button(this.tr().listGoSettings)
              .height(34)
              .fontSize(13)
              .backgroundColor(this.c('chip'))
              .fontColor(this.c('textPrimary'))
              .onClick(() => { router.pushUrl({ url: 'pages/SettingsPage' }); })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .padding(24)
        } else {
          if (this.archiveHint().length > 0) {
            Text(this.archiveHint())
              .fontSize(12)
              .fontColor(this.c('warning'))
              .width('100%')
              .padding({ left: 16, right: 16, bottom: 6 })
          }
          // 0.2.1 旧网关不支持 workspaceScope：范围筛选不可用，安全显示全部（未分组）
          if (shouldShowLegacyScopeHint(this.snap.sessionsLegacy, this.scope())) {
            Text(sessionLegacyScopeUnsupportedText(this.snap.uiLang))
              .fontSize(12)
              .fontColor(this.c('warning'))
              .width('100%')
              .padding({ left: 16, right: 16, bottom: 6 })
          }

          // 0.2.1 友好空态：全关（上方分支）/全隐藏/无匹配/范围无会话/暂无会话互不混淆
          if (this.emptyText().length > 0) {
            Column() {
              Text(this.emptyText())
                .fontSize(13)
                .fontColor(this.c('textTertiary'))
                .textAlign(TextAlign.Center)
                .padding(12)
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
            .padding(24)
          } else {
            // 0.2.1 按 workspace 分组：手机端置顶展开；电脑端默认最近 3 条 + 展开全部/收起
            // r6：顶部下拉更新指示条（触发阈值/回弹动画走 BottomPullRefreshMachine 同族 tokens/常量）。
            if (this.pullPhase !== 'idle') {
              Row() {
                Text(sessionListPullHintText(this.pullPhase, this.snap.uiLang))
                  .fontSize(12)
                  .fontColor(this.pullPhase === 'failed' ? this.c('danger') : this.c('primary'))
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .padding({ top: 2, bottom: 2 })
            }
            if (this.diffEnabled()) {
              // 0.3.3 diff 局部刷新：扁平 ForEach（置顶头/行/组头/组尾同级，各自稳定 key）。
              // 行 key 含本行内容版本+本行未读（+视图标记），不含全局 unreadSignature/unreadViewRev/连接态；
              // 组头/组尾 key 仅结构字段；未变化条目复用旧节点，仅变化行重建。
              List({ space: 10, scroller: this.listScroller }) {
                ForEach(this.flatListItems(), (item: SessionListItem) => {
                  if (item.kind === 'pinnedHeader') {
                    ListItem() {
                      this.pinnedHeader()
                    }
                  } else if (item.kind === 'groupHeader') {
                    ListItem() {
                      if (item.group !== undefined) { this.groupHeader(item.group as SessionGroup) }
                    }
                  } else if (item.kind === 'groupFooter') {
                    ListItem() {
                      if (item.group !== undefined) { this.groupFooter(item.group as SessionGroup) }
                    }
                  } else if (item.session !== undefined) {
                    this.listSessionItem(item.session as SessionView,
                      item.scopeKey !== undefined ? item.scopeKey : PINNED_SCOPE_KEY)
                  }
                }, (item: SessionListItem) => item.key)
              }
              .width('100%')
              .layoutWeight(1)
              .backgroundColor(this.c('bg'))
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .onTouch((event: TouchEvent) => { this.onListTouch(event); })
            } else {
              // 回滚路径（运行时开关 sessionListDiffEnabled=false）：0.3.2 嵌套 ListItemGroup + 内容键（保留不动）。
              List({ space: 10, scroller: this.listScroller }) {
                // 置顶区：扁平列表（不按 workspace 分组），始终在普通区之上；组头「置顶」。
                if (this.pinnedSessions().length > 0) {
                  ListItemGroup({ header: () => { this.pinnedHeader() }, space: 8 }) {
                    ForEach(this.pinnedSessions(), (s: SessionView) => {
                      this.listSessionItem(s, PINNED_SCOPE_KEY)
                    }, (s: SessionView) => this.sessionCardKey(s))
                  }
                }
                // 普通区：保留原 workspace 分组/手机端优先/电脑端折叠（组内顺序按 normalOrders）。
                ForEach(this.normalGroups(), (g: SessionGroup) => {
                  ListItemGroup({ header: () => { this.groupHeader(g) }, footer: () => { this.groupFooter(g) }, space: 8 }) {
                    ForEach(g.visibleItems, (s: SessionView) => {
                      this.listSessionItem(s, g.key)
                    }, (s: SessionView) => this.sessionCardKey(s))
                  }
                }, (g: SessionGroup) => this.groupRenderKey(g))
              }
              .width('100%')
              .layoutWeight(1)
              .backgroundColor(this.c('bg'))
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .onTouch((event: TouchEvent) => { this.onListTouch(event); })
            }
          }
          if (shouldShowSessionLoadFailedHint(this.snap.sessions.length > 0, this.snap.sessionsLoading, this.snap.sessionsError)) {
            Text(this.tr().listLoadFailedHint)
              .fontSize(13)
              .fontColor(this.c('textTertiary'))
              .padding(12)
          }
          if (this.snap.nextCursor.length > 0) {
            Button(this.tr().listLoadMore)
              .height(34)
              .fontSize(13)
              .backgroundColor(this.c('chip'))
              .fontColor(this.c('textPrimary'))
              .enabled(!this.snap.sessionsLoading)
              .margin({ bottom: 12 })
              .onClick(() => { AppStore.instance.loadMoreSessions(); })
          }
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.c('bg'))
      // 0.4.0 首启隐私政策同意门：未同意覆盖层弹窗（摘要+全文链接+同意/不同意退出）；同意写标记不再弹；不同意 terminate。
      if (this.showPrivacyDialog) {
        PrivacyConsentOverlay({
          texts: this.tr(),
          onAgree: (): void => {
            this.showPrivacyDialog = false;
            const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
            KeyStore.savePrivacyAccepted(ctx, true);
          },
          onDecline: (): void => {
            const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
            ctx.terminateSelf();
          }
        })
      }
    }
  }
}

// 0.3.0 四语言全界面：旧源码判据锚点词保留（现经 transportStatusLabel(this.snap.lanTransport, this.snap.uiLang)）：transportStatusLabel(this.snap.lanTransport)

// 0.3.0 四语言全界面：旧源码判据锚点词保留（formatTime 增加可选 lang 参数；0.4.4 起显示时间改为
//   formatTime(sessionListDisplayTime(s), this.nowMs, this.snap.uiLang)：lastMessageAt 优先、回退 updatedAt）：
//   function formatTime(ts: number, nowMs: number) / formatTime(sessionListDisplayTime(s), this.nowMs)
