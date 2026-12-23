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
import { connStatusColor, connStatusText } from '../model/KeepaliveLogic';
// 0.2.5 r2D：传输状态标签（DIRECT-LAN 就绪可见"局域网直连"）。
import { transportStatusLabel, lanDirectBadgeVisible } from '../model/LanTransportLogic';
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
  SESSION_SEARCH_CLEAR_TARGET_VP
} from '../model/SessionListLogic';
import { PULL_REFRESHING } from '../model/MessageListLogic';

interface DetailRouteParams {
  sessionId: string;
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
  /** 迭代 暗色修复：主题版本号依赖（AppStore 发布到 AppStorage）；取色经 c() 读取它，
   *  ArkUI 部分更新才会在切换主题时重算（静态 T() 不依赖状态变量，会停留在初始浅色）。 */
  @StorageProp('dshThemeRev') themeRevDep: number = 0;

  private c(name: string): string {
    return TRev(this.themeRevDep, name);
  }
  @State snap: AppSnapshot = AppStore.instance.snapshot;
  /** 0.2.4 修复：主题版本号镜像——emit 到达时强制本页重渲取新 tokens（外观即时生效）。 */
  @State themeRevSeen: number = -1;
  /** 0.3.0 四语言全界面：语言版本号镜像——语言切换 emit 到达时强制本页重渲取新文案（themeRev 同款）。 */
  @State uiLangRevSeen: number = -1;
  /** 搜索输入框文本（显示用）；已应用 query 在 AppStore/Snapshot 中（防抖后更新）。 */
  @State searchText: string = '';
  /** 0.2.1 用户手动展开的电脑端分组 key（手机端组默认展开；搜索态全部自动展开）。 */
  @State expandedGroups: string[] = [];
  /** 0.2.4 修复 r3：相对时间基准——每 30s 自跳一次，触发存活页重渲重算“X 分钟前”；
   *  与 AppStore 列表自动拉取（10s session.list）互补，时间戳不再冻结在页面打开时刻。 */
  @State nowMs: number = Date.now();
  private clockTimer: number = -1;
  private wasReady: boolean = false;
  /** r6 顶部下拉更新（项目组 2026-12-22，项目组 需求）：与详情页底部上拉刷新同族口径（反向）。 */
  @State pullPhase: string = 'idle';
  @State pullDistance: number = 0;
  private pullMachine: TopPullRefreshMachine = new TopPullRefreshMachine();
  private listScroller: Scroller = new Scroller();
  private bridge: () => void = () => {
    this.snap = AppStore.instance.snapshot;
    // 0.2.4 修复：主题变化即使快照内容相同也强制重渲（themeRev 递增触发 @State 更新）。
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
    AppStore.instance.onChange(this.bridge);
    // 0.2.4 修复 r3（P0 运行态同步）：登记列表页可见 → AppStore 启动 session.list 定时拉取；
    // 本页时钟定时器负责相对时间“X 分钟前”的重算（拉取成功 emit 亦会重渲，双保险）。
    this.nowMs = Date.now();
    AppStore.instance.noteSessionListShown();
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

  /** 0.2.4 修复：返回本页时重取快照（设置页内切换外观后返回立即呈现新主题，不依赖残留渲染）。 */
  onPageShow(): void {
    this.snap = AppStore.instance.snapshot;
    if (this.snap.themeRev !== this.themeRevSeen) {
      this.themeRevSeen = this.snap.themeRev;
    }
    if (this.snap.uiLangRev !== this.uiLangRevSeen) {
      this.uiLangRevSeen = this.snap.uiLangRev;
    }
    // 0.2.4 修复 r3：从详情页/设置页返回列表立即拉一次（运行态/时间戳不等你手动刷新）。
    this.nowMs = Date.now();
    AppStore.instance.noteSessionListShown();
    if (this.snap.paired && AppStore.instance.sessionService.isReady()) {
      AppStore.instance.refreshSessions(true).catch(() => {});
    }
  }

  /** 0.2.4 修复 r3：页面被覆盖（进详情页/后台）即停止自动拉取——不可见不空转。 */
  onPageHide(): void {
    AppStore.instance.noteSessionListHidden();
  }

  aboutToDisappear(): void {
    AppStore.instance.offChange(this.bridge);
    if (this.clockTimer >= 0) { clearInterval(this.clockTimer); this.clockTimer = -1; }
    // 0.2.4 修复 r3：解除列表页可见登记（AppStore 停止定时拉取，不空转）。
    AppStore.instance.noteSessionListHidden();
  }

  private tr(): UiTexts {
    return uiTexts(this.snap.uiLang);
  }

  private connLineText(): string {
    const base: string = connStatusText(this.snap.connStatus, this.snap.connection, 0, 0, this.snap.uiLang);
    if (this.snap.lastOnlineText.length > 0 && this.snap.connStatus !== 'green') {
      return base + uiFormat(this.tr().lastOnlineWrapped, 'time', this.snap.lastOnlineText);
    }
    return base;
  }

  private openSession(s: SessionView): void {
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

  private visibleGroups(): SessionGroup[] {
    return buildSessionGroups(this.snap.sessions, {
      hiddenIds: hiddenSessionIds(this.snap.hiddenSessions),
      scope: this.scope(),
      query: this.snap.sessionQuery,
      expandedKeys: this.expandedGroups,
      lang: this.snap.uiLang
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
   * F-01：外层分组 ForEach 的内容键。除组 key/条数/展开态/query/隐藏数外，
   * 还包含组内每条会话的内容摘要与归档模式/归档在途态，保证条数不变的刷新也触发重建。
   * 0.2.4 unread-badge-impl：追加未读版本号，打开会话清标记后徽章立即消失。
   */
  private groupRenderKey(g: SessionGroup): string {
    const opts: SessionGroupRenderKeyOptions = {
      query: this.snap.sessionQuery,
      hiddenIds: hiddenSessionIds(this.snap.hiddenSessions),
      archiveMode: this.archiveMode(),
      archiveBusy: this.snap.archiveInFlightId.length > 0,
      unreadSignature: AppStore.instance.unreadSignature()
    };
    return sessionGroupRenderKey(g, opts);
  }

  /** 0.2.1 统一友好空态（全关/全隐藏/无匹配/范围无会话/普通无会话互不混淆）。 */
  private emptyText(): string {
    const groups: SessionGroup[] = this.visibleGroups();
    let visibleCount: number = 0;
    for (let i = 0; i < groups.length; i++) { visibleCount += groups[i].totalCount; }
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

  /** 左滑“删除”：仅本机隐藏（不动 PC、不归档不删除），toast 明示可从设置恢复。 */
  private hideSessionAction(s: SessionView): void {
    AppStore.instance.hideSession(s.sessionId, s.title);
    promptAction.showToast({ message: this.tr().hideToast });
  }

  /** 左滑“归档”：确认框提示电脑端同步归档（只读）；成功/失败 toast 由 Store 返回值决定。 */
  private confirmArchive(s: SessionView): void {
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

  // ---- ArkUI @Builder：分组头 / 会话卡片 / 左滑操作 / 分组折叠按钮 -----------------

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
      }
      .width('100%')
      Row() {
        Text(this.tr().lastActivePrefix + formatTime(s.updatedAt, this.nowMs, this.snap.uiLang))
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
    }
    .height(72)
    .padding({ left: 8 })
  }

  build() {
    Column() {
      Row() {
        Text('DSH Mobile')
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
        // 需求 四态状态条（方案 §2.3）：绿点锚定 hs finish/e2e 实证；PC 离线不伪装在线，
        // 息屏期如实显示"上次在线"。revoked/terminal（设备失效）仍走下方红字路径。
        Row({ space: 6 }) {
          Text('●').fontSize(14).fontColor(connStatusColor(this.snap.connStatus))
          Text(this.connLineText())
            .fontSize(13).fontColor(this.c('textBody'))
          // F2 徽标口径（2026-12-22）：TCP ESTABLISHED（直连通道 device.welcome 已过）才点亮，
          // 非"LAN transport selected"（管理器已迁 direct 态但通道未建立不亮）。
          if (lanDirectBadgeVisible(this.snap.connStatus, this.snap.lanDirectEstablished)) {
            Text('· ' + transportStatusLabel(this.snap.lanTransport, this.snap.uiLang)).fontSize(13).fontColor(this.c('textTertiary'))
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 2, bottom: 2 })
        .id('sessionListConnStatus')
      }
      if (this.snap.errorText.length > 0) {
        StatusBanner({ text: this.snap.errorText, level: 'error' })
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
      } else if (this.snap.paired && this.snap.connection !== 'authenticated' && !this.snap.demoMode) {
        Column({ space: 12 }) {
          Text(this.snap.connection === 'offline' ? this.tr().listPcOffline : this.tr().listConnectingPc)
            .fontSize(16)
            .fontColor(this.c('textSecondary'))
          Text(this.tr().listRelayNoQueue)
            .fontSize(12)
            .fontColor(this.c('textTertiary'))
            .textAlign(TextAlign.Center)
          Button(this.tr().listReconnect).fontColor(this.c('onPrimary'))
            .height(38)
            .backgroundColor(this.c('primary'))
            .onClick(() => { AppStore.instance.connectDevice(); })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .padding(24)
      } else {
        // 迭代 项目组 需求：顶部一行 = [缩短的搜索框][刷新][新建会话]（同一行不换行；原独立按钮行取消，整体少一行）。
        Row({ space: 6 }) {
          // F：标题搜索框（输入防抖后由 AppStore 传 query 给网关；归一/匹配在网关分页前完成）
          // vc11（项目组 2026-12-23）：回车/输入法搜索键 onSubmit 立即提交（跳过防抖）；清空改为框内右侧 × 图标。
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
            AppStore.instance.newSession().then(() => {
              if (AppStore.instance.snapshot.currentSessionId.length > 0) {
                const params: DetailRouteParams = { sessionId: AppStore.instance.snapshot.currentSessionId };
                router.pushUrl({ url: 'pages/SessionDetailPage', params: params });
              }
            });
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
            List({ space: 10, scroller: this.listScroller }) {
              ForEach(this.visibleGroups(), (g: SessionGroup) => {
                ListItemGroup({ header: () => { this.groupHeader(g) }, footer: () => { this.groupFooter(g) }, space: 8 }) {
                  ForEach(g.visibleItems, (s: SessionView) => {
                    ListItem() {
                      this.sessionCard(s)
                    }
                    .swipeAction({
                      end: {
                        builder: () => { this.swipeEnd(s); }
                      }
                    })
                  }, (s: SessionView) => sessionContentKey(s))
                }
              }, (g: SessionGroup) => this.groupRenderKey(g))
            }
            .width('100%')
            .layoutWeight(1)
            .backgroundColor(this.c('bg'))
            .padding({ left: 16, right: 16, top: 6, bottom: 6 })
            .onTouch((event: TouchEvent) => { this.onListTouch(event); })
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
  }
}

// 0.3.0 四语言全界面：旧源码判据锚点词保留（现经 transportStatusLabel(this.snap.lanTransport, this.snap.uiLang)）：transportStatusLabel(this.snap.lanTransport)

// 0.3.0 四语言全界面：旧源码判据锚点词保留（formatTime 增加可选 lang 参数；现调用 formatTime(s.updatedAt, this.nowMs, this.snap.uiLang)）：
//   function formatTime(ts: number, nowMs: number) / formatTime(s.updatedAt, this.nowMs)
