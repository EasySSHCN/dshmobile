# Android P2 0.4.0 ClientSessionStream 集成说明（隔离树）

> 计划 `docs/0.4.0-正式产品集成计划-20261226.md` §2.4；契约
> `tmp/p2-realtime-20261225/CLIENT-SESSION-STREAM-CONTRACT.md` §1–§8。本树为隔离集成树，**不触 live**
> `apps/android` / `apps/android-p1-merged-20261225` / `releases`。真机/设备窗/维护窗/生产全 NOT_RUN。

## 版本

- 仅本树：`app/build.gradle.kts` `versionName = "0.4.0"`、`versionCode = 14`（包名 `com.dshmobile.app`、签名配置未改）。

## 新增文件（源码）

- `core/src/main/kotlin/com/dshmobile/core/sessionstream/SessionStreamTypes.kt`
  — 共享类型（`StreamScope/Since/StreamSessionSummary/StreamSessionEvent/StreamSubscribed/StreamEventsFrame`、
  `StreamView/BatchResult/ActionHint/RealReceiveResult`、`E2eeChannelPort`、`BoundedClientQueue`）。
- `core/src/main/kotlin/com/dshmobile/core/sessionstream/ClientSessionStream.kt`
  — 状态机 + 真实通道接口：`applySnapshot` / `onSubscribed` / `onEvents` / `onAckResult` / `onGap` /
  `onDisconnect` / `onRevoke` / `setLocalUi` / `view` / `onCapability` / `onError` / `tick` / `keepalive` /
  `pollDue` / `setScopeFilter` / `resetForNewPairing` / `onBridgeDeliveryAcked`；
  `sealSubscribe` / `sealAck` / `sealUnsubscribe` / `receiveEncrypted` / `receiveInner`。
- `core/src/main/kotlin/com/dshmobile/core/sessionstream/SessionEventsFeature.kt`
  — capability 门控 + 开关，**`FLAG_DEFAULT_ENABLED = false`**（`open()` 默认返回 null，既有轮询行为不变）。
- `core/src/test/kotlin/com/dshmobile/core/sessionstream/ClientSessionStreamTest.kt`
  — 21 个 JUnit4 测试方法（契约移植/对齐）；离线 fake `E2eeChannelPort`。

## 语义对齐（contract §1–§8）

- identity=`sessionId`；`updatedAt` 仅内容/排序；本地 UI（`StreamLocalUiState`）不被事件/快照/gap/delete/revoke 覆盖。
- `streamRevision` 全局连续；整批先校验后应用（gap/invalid → 整批不应用）。
- scope 仅客户端过滤（`setScopeFilter` 不重置游标/订阅）。
- `replayPending=true` → 后续事件走 `session.events` 分批（`maxBatch=64`、`maxUnacked=128`、外层 64KB 硬限制）。
- 重复 eventId / 旧 streamRevision 幂等丢弃；`stale_session`：推进全局游标+seen+pendingAck，不应用内容、不 gap。
- canonical `deliveryId`；`batchId` 仅 0.4.x legacy 别名（同现必须相等，否则 `deliveryId_batchId_mismatch` invalid）。
- client ack 主水位（`ackedThrough`）；bridge ack 仅传输层，不推进 client ack。
- 普通断线保留 cursor/sessions/seen/localUI → 指数退避 1s→2s→…→60s（jitter，可配）；capability 缺失/`unsupported` → 轮询回退。
- epoch 变化/`onGap` → `needsSnapshot` + 显式 snapshot 后重订阅；旧 epoch 事件拒绝且不自动切 epoch。
- `onRevoke` 硬清 sessions/seen/订阅/ack 水位，`revoked=true`；保留本地 UI map；`resetForNewPairing` 全新开始。

## 测试（离线，主机）

```powershell
cd apps\android-p2-20261226
$env:JAVA_HOME = '<JDK 17 的安装目录>'
.\gradlew.bat :core:test :app:testDebugUnitTest --offline --no-daemon --console=plain
```

- 结果见 `evidence/p2-integration-20261226/clients/android-*.log`。

## 接口/接线说明与限制

- `E2eeChannelPort` 为真实加密通道端口（`seal(to, inner): JsonObject` / `open(frame, expectedTo): JsonObject?`）；
  外层帧 `{v:1,t:'e2e',to,seq,kid,n,ct}`，内层为 P2 `session.subscribe` / `session.event.ack` /
  `session.subscribed` / `session.events` / `session.event.acked` / `session.events.gap` / `session.events.error`。
  产品既有 `SessionChannel`（P1 inner `v,id,kind,method,params,ts`）面向另一套 inner schema，**未**直接接 P2 inner；
  P2 真实通道接入由 gateway/bridge 契约冻结后的适配器提供（本树只定义 port + fake 验证）。
- 真实通道适配（2026-12-26 接线）：新增 `core/.../p2channel/`（`BusinessChannel` / `LegacyBusinessChannel` /
  `P2SessionChannel` / `P2InnerCodec`）；`DeviceClient` 一连接一通道，reconnect 新密钥连接按本地开关选用双 codec 通道；
  配对连接保持旧通道。`DevicePort` / `DevicePortCallbacks` 新增默认方法；`P2EventsCoordinator` 与 `AppController` 接线，
  能力经 `session.list` 的 `eventCursor` opt-in 取得（严格 fail-closed），本地开关默认关且不暴露 UI。
- 开关关闭时既有 P0/P1 diff/U1/滚动/列表行为零改动；`session.list` 轮询保留作对账/回退；真机、设备窗、真实
  relay/gateway/host 双收联调、生产、正式签名、构建 APK/HAP 均 **NOT_RUN**（按批文不占设备/不发布）。
