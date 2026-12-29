# Harmony P2 0.4.0 ClientSessionStream 集成说明（隔离树）

> 计划 `docs/0.4.0-正式产品集成计划-20261226.md` §2.5；契约
> `tmp/p2-realtime-20261225/CLIENT-SESSION-STREAM-CONTRACT.md` §1–§8；设计
> `docs/0.4.0-P2通道类与inner-schema设计-20261226.md`。本树为隔离集成树，**不触 live**
> `apps/harmony` / `apps/harmony-p1-merged-20261225` / `releases` / 签名材料。真机/CH-B/维护窗/生产全 NOT_RUN。

## 版本

- 仅本树：`AppScope/app.json5` `versionName = "0.4.0"`、`versionCode = 20`（`bundleName show.trae.dshmobile` 未改，签名材料未动）。

## 新增/调整文件

- `entry/src/main/ets/model/ClientSessionStream.ets`（新增）
  — `ClientSessionStream`（ArkTS，与 Android `:core` 同语义）：`applySnapshot/onSubscribed/onEvents/onAckResult/onGap/
  onDisconnect/onRevoke/setLocalUi/view` + `onCapability/onError/tick/keepalive/pollDue/setScopeFilter/
  resetForNewPairing/onBridgeDeliveryAcked`；真实通道 `sealSubscribe/sealAck/sealUnsubscribe/receiveEncrypted/receiveInner`；
  `E2eeChannelPort`；`SessionEventsFeature`（**默认关**）；`BoundedClientQueue`。
  — P2 接线追加（只增）：`session.unsubscribed` 入站（revoked → onRevoke / 其余 → onUnsubscribed）；`sealUnsubscribe`
    只发 `{v:1,t:'session.unsubscribe'}`；`onRevoke` 清 `pendingAckThrough=-1`；`session.events` 至少一个交付标识
    （canonical `deliveryId`，`batchId` 仅单独出现时作别名；同现必须相等）；`session.events` 明文超过有效字节上限 →
    `gap(overflow)` 不应用不 ack；`session.event.acked` 未知 status → `invalid_argument` 不推进；`onError` 的
    `retryAfterMs` 仅取 `1..86400000`；`SessionEventsFeature.shouldEnable` 严格 fail-closed（v==1、事件 1..64、
    字节 1024..65536）；`consumeLastAppliedEvents()`；`maxBatchBytes` 配置；`SessionEventsTransport` 接口。
- `entry/src/main/ets/model/P2InnerCodec.ets`（新增）— 出站三型最小形校验/固定字段序；入站
  `session.subscribed/session.events/session.event.acked/session.unsubscribed/session.events.gap(别名 session.gap)/
  session.events.error(别名 session.error)` 严格解码；批次事件数/明文字节按有效上限抛 `limit_exceeded`。
- `entry/src/main/ets/model/P2SessionChannel.ets`（新增）— 双 codec 通道：外层（kid/to/seq/nonce/AAD/AES-GCM/重放/
  重建年龄与帧数/12MiB·16MiB 限制）与旧 `SessionChannel` 同构；`encryptLegacy` 与旧类逐字节等价（发送侧沿用旧
  边界：只用 `serializeInnerMessage`，不加 `validateInnerMessage`）；`encryptP2` 先校验后加密（非法形状不消耗 seq）；
  `decryptEnvelope/decryptWire` 按判别字段分流（`kind∈req/res/evt` 与字符串 `t` 同现或都无 → schema_invalid，
  不提交 seq）；`openP2/sealP2/createP2DeviceChannel`。
- `entry/src/main/ets/model/P2Capability.ets`（新增）— `session.list` opt-in（`eventCursor:true`）响应字段严格解析：
  `eventEpoch/streamRevision/sessionEvents{v,maxBatchEvents,maxBatchBytes}` 缺失/非法一律 `unsupported`，不取默认值。
- `entry/src/main/ets/services/SessionEventsCoordinator.ets`（新增）— 协调器（开关 on 才存在）：连接级能力三态
  （默认 Unknown fail-closed）；每连接最多一次探测、`schema_invalid` 缓存 Unsupported 并通知重试；快照 → 订阅
  （最小形 + since）→ 事件 → ack（最小形）→ 退避/快照调度/回退；`onInner` 先按能力限额预校验（溢出 → `gap(overflow)`）
  再驱动状态机；只把实际应用的事件回调；异步封帧经 `SessionEventsTransport`。
- `entry/src/main/ets/services/E2EClient.ets` — 活跃通道含 P2（`getChannel/hasChannel/isReady/isP2Active`）；重连完成时
  仅当本地开关 on 才创建 `P2SessionChannel(result.material)`（一连接一通道，配对连接保持旧通道）；`seal` 走活跃通道
  legacy 分支；`openRaw` 返回 `legacy|p2` 家族；`sealP2`；`clearChannel` 清两类通道。
- `entry/src/main/ets/services/SessionService.ets` — e2e 入站改 `openRaw` 分流（legacy `kind=res` → `resolvePending`
  逐字不变；`p2` → 可选 `onSessionInner` 回调，永不进 legacy pending）；`eventTransportOrNull/sealSessionInner/
  sendOuterFrame`（仅在 P2 活跃连接就绪时非 null）；`request` 守卫含 P2 活跃通道；`session.list` 仅当 filters 带
  `eventCursor===true` 才发送该参数。
- `entry/src/main/ets/store/AppStore.ets` — 可选协调器（开关 on + 已配对才创建；off 无协调器/无计时器/无 P2 帧）；
  开关默认 false（不暴露 UI，仅内部 setter）；`session.list` 仅在协调器 `wantsEventCursor()` 为真时带 `eventCursor`；
  成功响应喂快照、`schema_invalid` 探测缓存并原参数重试；连接生命周期驱动 `onAuthenticated/onDisconnected`；
  `onSessionInner` 进协调器；应用事件复用现有列表合并续接（只合并当前过滤器内会话，保留本地置顶/未读/草稿/隐藏）；
  解绑/清数据/关开关释放并尽力最小退订。
- `entry/src/main/ets/services/KeyStore.ets` — Preferences 键 `p2SessionEventsEnabled`（默认 false，归一仅显式 true）。
- `entry/src/main/ets/model/Protocol.ets` — `session.list` 请求可选 `eventCursor`（旧形状不变）；响应可选
  `eventEpoch/streamRevision/sessionEvents` 透传（旧形状不变）。
- `test/host/run-client-session-stream-tests.ts`（新增，21 checks/536 assertions）— 契约测试（离线 fake 通道）。
- `test/run-client-session-stream-tests.mjs`（新增）— 临时目录 tsc 编译 `.ets`（按 `.ts`）+ 运行 + 清理；不碰 live 树。
- `test/host/run-p2-wire-tests.ts` + `test/run-p2-wire-host-tests.mjs`（新增，14 checks/302 assertions）— 通道字节等价/
  F5 发送边界/P2 三型最小形/入站分流与拒收/编解码/能力解析/流追加项（unsubscribed、最小退订、onRevoke 清
  pendingAck、F3、64KB 边界、retryAfterMs、严格门控）/协调器全流程/连接生命周期/E2EClient 活跃通道/接线锚点。
- `test/host/p2-stubs/DiagLog.ts`（新增）— host 编译用无操作诊断桩。
- `test/run-host-tests.mjs` — 末尾追加 `[P2/stream]` 与 `[P2/wire]` 套件；`test/run-session-i01-host-tests.mjs` 追加
  SessionService 类型依赖拷贝（ClientSessionStream/P2InnerCodec/P2SessionChannel）。
- `test/host/run-voice-mode-tests.ts` — 逐字段复制处计数随新增 setter 由 9/10 更新为 10/11（不变量 keep+setter=tts 保持）。

## 语义对齐（与 Android parity）

同 Android：identity=`sessionId`、本地 UI 保留、全局 `streamRevision` 连续、整批原子、scope 客户端过滤、
replayPending→`session.events` 分批（≤64/批、maxUnacked=128、64KB）、重复/旧 revision 幂等、`stale_session` no-op
消费游标、canonical `deliveryId` + legacy `batchId` 严格相等、client ack 主水位 / bridge ack 仅传输层、
普通断线保留 cursor + 指数退避、capability/`unsupported` 轮询回退、epoch/gap 需显式 snapshot+重订阅、revoke 硬清但保留本地 UI。

## 开关与启用时机

- **默认关**：`p2SessionEventsEnabled=false`。开关 off：不创建协调器、不注册新计时器、不使用 P2 通道、不发 P2 帧、
  `session.list` 不带 `eventCursor`，既有轮询/列表路径零变化。
- **通道选择**：仅当开关 on 且本次是 reconnect 新密钥握手时创建 `P2SessionChannel`（legacy 分支字节等价）；
  配对连接保持旧 `SessionChannel`；同一连接只有一个通道实例，开关变化不会中途切换（关开关后当前连接 legacy 分支
  继续承载旧 RPC，下一连接回旧通道）。
- **P2 帧/流启用**：开关 on ∧ 能力 Supported（严格）∧ 当前连接为 P2 通道 三者同时成立；能力 Unknown/Unsupported
  时 fail-closed 轮询，不发任何 P2 帧。
- **能力来源（U1-A）**：`session.list` 带 `eventCursor:true`（仅开关 on + P2 活跃连接）；旧主机对未知参数回
  `schema_invalid` 时每连接最多一次缓存 Unsupported 并原参数重试一次；`sessionEvents` 缺失/非法/超界一律 Unsupported
  （不取隐式默认值）。轮询保留为对账与回退。

## 测试（离线，主机）

```powershell
cd apps\harmony-p2-20261226
node test/run-client-session-stream-tests.mjs     # P2 契约套件（21 checks / 536 assertions）
node test/run-p2-wire-host-tests.mjs              # P2 通道/编解码/协调器/E2EClient/接线（14 checks / 302 assertions）
node test/run-host-tests.mjs                       # 既有 host suite + 追加 [P2/stream] + [P2/wire]
```

- 结果见 `evidence/p2-integration-20261226/harmony-wire-20261226/`（`host-tests-after.log`、`stream-tests-after.log`、
  `p2-wire-host-tests.log`）。
- 说明：host 套件把 `.ets` 原样复制为 `.ts` 由工作区 TypeScript 编译；**ArkTS/hvigor 编译 NOT_RUN**，
  不触碰 hvigor 构建位；未安装设备；未构建 HAP。

## 限制 / NOT_RUN

- 真实启用依赖上游：`eventCursor` 响应字段与 host 侧双收 codec（host-plugin）由上游提供；本树只保证 fail-closed
  与主机替身测试；真实 gateway/relay/host 联调 **NOT_RUN**。
- 开关不暴露 UI（仅设置键与内部 setter），灰度/回滚另批。
- `SessionEventsCoordinator` 在 Harmony 侧用 `buildSubscribeRequest/buildAckRequest` + 异步 `sealSessionInner` 组帧
  （鸿蒙密码原语为异步，`E2eeChannelPort.seal` 为同步端口；client stream 的 `sealSubscribe/sealAck` 保持原签名以
  兼容既有测试与 fake 端口）。
- hvigor 构建/HAP 候选、CH-B 真机、正式签名/发布、维护窗、生产均 **NOT_RUN**。
