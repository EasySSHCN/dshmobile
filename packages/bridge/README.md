# @dsh-mobile/bridge —— DshMobile 本机桥接骨架（Windows 侧）

Node 24 / ESM / TypeScript strict；出站 WSS 连中继，**不开放本机入站端口**；只做实例发现校验、透明转发和控制命令同步。**不持 E2E 密钥、不解析内层业务**。

- 方案依据：`docs/dsh-手机配套APP方案-20261218-v2.md` §3.3、§4.2、§5.1、§8.1、§9.1、§9.2
- P0 事实来源（只读）：`dsh-plugins/dsh-mobile-gateway/src/**`、`DshMobile/probe/README.md`、实测实例文件 `DshMobile/probe/run/gateway-instance.json`

## 1. 文件清单

```text
DshMobile/packages/bridge/
  package.json / package-lock.json
  tsconfig.json / tsconfig.build.json / tsconfig.test.json
  .gitignore
  README.md
  config.example.json
  src/
    types.ts      实例文件/健康响应/命令/日志/SystemProbe 类型
    config.ts     JSON/环境配置、默认实例文件、默认限额
    logger.ts     白名单字段结构化日志
    http.ts       仅 loopback 的有界 HTTP 客户端（无重定向/无代理）
    system.ts     Windows 进程探测（wmic 优先，PowerShell 回退）+ netstat 端口；DSH Host 命令行匹配
    discovery.ts  读实例文件 + PID/端口/命令行/健康 instanceId 四重校验
    gateway.ts    本机插件 HTTP 客户端：bridge/commands、bridge/ack、transport
    queue.ts      有界内存 FIFO（256 帧 / 16MiB（或 maxFrameBytes）/ 10s，不落盘）
    bridge.ts     主循环：发现重试、出站 WSS、心跳/退避、命令重试、转发 worker
    server.ts     CLI 入口
    index.ts      导出
  scripts/
    build.ps1 / start.ps1
  test/
    helpers.ts     mock relay（真实 ws 服务）+ mock gateway HTTP + FakeProbe
    discovery.test.ts 四重校验、文件错误、命令行匹配、真实系统探针冒烟
    bridge.test.ts     透明字节转发、命令重试/ack、重连退避、实例变更重连、日志脱敏
    seq-reuse.test.ts  网关重启后 seq 复用清空去重状态；同实例 relay 重连不清空
    queue.test.ts      256 帧/16MiB/10s 边界
  dist/ test-dist/ node_modules/  构建与依赖产物（已 gitignore）
```

## 2. 发现与校验

- 默认实例路径：`%LOCALAPPDATA%\dsh-mobile-gateway\instances\<profileId>.json`；可用 `profileId`、`instanceFile` 覆盖。
- 实例文件字段与 P0 **`@dsh-shot/dshmobile-gateway`** 一致：`{v:1, instanceId, pid, host:"127.0.0.1", port, bridgeToken, profileId, startedAt}`。读取上限 16KiB，字段严格校验。
- 四重校验（顺序 fail-closed）：
  1. **PID 存在**：Windows 用 `wmic process where ProcessId=<pid> get CommandLine /value`（返回空即不存在）；`wmic` 不可用时回退 Windows PowerShell `Get-WmiObject`。
  2. **该 PID 监听端口包含文件端口**：`netstat -ano -p tcp` 过滤 `LISTENING` 行和该 PID。
  3. **命令行指向 DSH Host**：只匹配已知入口 `.../dsh-desktop-host/lib/index.js` 或 `.../@deepseek-ai/dsh/lib/bin.js`（或 `node_modules/dsh/lib/bin.js`），不匹配任意含 `dsh` 的脚本。
  4. **健康检查同一 instanceId**：`GET http://127.0.0.1:<port>/dsh-mobile/v1/health`，`Authorization: Bearer <本机 bridgeToken>`；要求 HTTP 200、`instanceId` 相等，若返回 `pid` 也要求相等。
- 发现失败只给出原因码等待重试（`instance_file_missing/invalid`、`profile_mismatch`、`pid_not_found`、`port_not_listening`、`command_not_dsh_host`、`health_unreachable`、`health_mismatch`）；**不扫端口、不猜 token、不连接非 127.0.0.1**。
- 会话在线期间按 `discoveryWatchIntervalMs` 重新执行完整校验；实例变成另一个 `instanceId`/`port`/`pid`/`bridgeToken` 或出现非暂时性校验失败（实例文件缺失/非法、profile 不符、PID 不存在、端口未监听、命令行不符、`health_mismatch`）立即作废当前 WSS 会话并重连。**唯一例外是 `health_unreachable`**：单次健康探测失败可能只是 Host 事件循环停顿（实测首次加载 provider 约 4.8s），因此连续 `gatewayUnhealthyLimit`（默认 2）次健康失败才判 `gateway_invalid`；期间会话与在途请求保持不变，任一次探测成功即清零计数。

## 3. 中继连接与传输

### 3.1 出站 WSS

- 连接配置 `relayUrl`（默认 `ws://127.0.0.1:8787`，只允许 `ws:`/`wss:`，禁止 URL 内凭据与 query/fragment）并拼固定路径 `/v1/ws/bridge`。
- 首帧：`{"v":1,"t":"bridge.hello","bridgeId":"...","token":"<中继 bridge token>"}`；收到 `bridge.welcome` 后才开始转发/控制。
- `perMessageDeflate: false`；`maxPayload = maxFrameBytes + 1MiB`，应用层再按 `maxFrameBytes`（默认 16MiB）检查。

### 3.2 转发到本机插件（`POST /dsh-mobile/v1/transport`）

- 中继下发的 `t:"e2e"` / `t:"pair"` / `t:"hs"` / `t:"ctrl"` 外层帧进入内存有界队列；worker 逐帧 POST 到 `http://127.0.0.1:<port>/dsh-mobile/v1/transport`。其中 `t:"ctrl"`/`t:"hs"` 是**设备**经中继转来的重连控制/握手帧（无 `to`，帧内 `deviceId` 由中继绑定校验），桥接只做透明转发，不自行生成。
- 请求体按当前网关 `routes.ts` 的形状为 JSON：`{"frames":["<外层帧原文>"]}`（不接受额外键）。`frames[0]` 字符串与中继收到的帧**逐字符一致**（单测用非规范空白 + 中文密文断言），由网关自己解析；网关返回的 `frames` 中若为对象，桥接按 `JSON.stringify` 序列化后发回中继（协议 AAD 不依赖 JSON 空白，外层字段顺序由网关对象保持）。
- 请求头：`Authorization: Bearer <本机 bridgeToken>`、`Content-Type: application/json`、`X-Dsh-Mobile-Connection-Id: <连接 ID>`。
- 桥接只读取外层 `v/t/to/deviceId/pairingId` 用于路由包装与脱敏日志，**不读 `ct`、不读内层明文**。
- 网关响应（与当前 **`@dsh-shot/dshmobile-gateway`** 源码一致）：
  - `200` + `{"v":1,"frames":[对象或字符串...],"errors":[...]}`；桥接把每个对象序列化为 JSON 字符串、字符串原样，经中继回发。
  - `204` 或空：无回包。
  - `401/403`：立即作废当前发现会话并重连（DSH 可能重启换 token）。
  - `404/405`：记为 `unavailable` 并丢弃当前帧；`413` 按 HTTP 错误重试直至过期；`invalid_response` 丢弃当前帧。
  - 网络错误/5xx：帧按原 `enqueuedAt` 放回队首重试，直至 10s TTL 过期。超时时间由 `transportTimeoutMs`（默认 30s）控制，与 `httpTimeoutMs` 独立；`/transport` 超时不会作废会话。
- 路由补齐：网关对重连控制帧（设备发 `t:"ctrl"`/`t:"hs"`）返回的主机帧（如 `HsHostHello`/`HsHostFinish`，`t:"hs"`）没有 `to`/`deviceId`。桥接用**产生该响应的请求来源**（`item.routeId` 或 `item.pairingId`）生成中继路由包装帧 `{"v":1,"t":"bridge.route","to":"d:<deviceId>"|"pair:<pairingId>","frame":"<序列化后的主机帧>"}`；中继校验归属后把 `frame` 原样发给设备。带显式 `to`/`pairingId` 的普通 `e2e`/`pair` 响应不包装、直接发送。
- **重连发起方是设备**：设备在收到 `device.welcome` 后自行发送 `{"v":1,"t":"ctrl","step":"device_connected","deviceId":"<自己的 deviceId>"}`（无 `to`），中继校验 `deviceId` 与已认证设备一致后原样转给该设备的桥接（`DshMobile/packages/relay/src/relay.ts:979-1023`），桥接再原样 POST 到网关 `/transport`（`src/bridge.ts:490-511`）；网关 `processControlFrame` 收到该 ctrl 才 `startReconnect()` 并回 `hs host_hello`（`dsh-plugins/dsh-mobile-gateway/src/e2e/service.ts:379-404`）。**桥接不生成 `ctrl`/`hs` 帧**，只做透明转发并对网关返回的无路由主机帧做 `bridge.route` 包装（`src/bridge.ts:801-838`）；若产品要求桥接自动发 `ctrl device_connected`，需为桥接新增设备连接感知，属后续改动，不属现状。
- 队列默认 256 帧 / 16MiB（默认 `maxFrameBytes`，需能容纳协议允许的最大外层帧；可用 `queue.maxBytes` 显式收紧）/ 10s（`BoundedFrameQueue`，纯内存，无任何文件写入）；满或过期丢弃并记 `queue full_or_expired`。

### 3.3 控制命令（本机插件 → 桥接 → 中继）

- 轮询：`GET /dsh-mobile/v1/bridge/commands`，期望 `{"v":1,"commands":[...]}`；命令为当前网关 `BridgeCommandQueue` 形状 `{seq,type,...,createdAt,expiresAt}`，按数字 `seq` 去重（内存 `completedCommands`，最多 2048 条）。网关 `seq` 是**进程内**计数、重启后从 1 重新开始；桥接按发现的网关实例身份 `(instanceId,pid,port,bridgeToken)` 归属去重状态：实例身份变化时在创建新会话前清空 `completedCommands` 与 `pendingControls`（日志 `{"event":"control","result":"gateway_changed_reset"}`），同一实例的 relay 重连不清空（已 ack 不重放，未 ack pending 继续重试）。
- 支持命令与映射：

| 网关命令字段 | 中继帧 | 中继 ack 后桥接回调 `/bridge/ack` |
|---|---|---|
| `pair.offer`：`pairingId`,`relay`,`exp`,`hostPub`,`hostFp`,`expiresAt` | `{"v":1,"t":"pair.offer","pairingId":"...","ttlSeconds":<剩余秒数>}`（不转发 `relay/hostPub/hostFp`，它们已在二维码中） | `{"seqs":[<seq>]}` |

- **v2 PAKE 帧透传（2026-12-19）**：`t:"pair"` 的 `pake_start/pake_verify/pake_confirm/pake_error` 与 v1 pair 帧一样原字节双向转发（`routeInfoFromObject` 已按 `pairingId` 路由，无需改代码）；`pair.offer` 不携带 code/PAKE 参数/密钥；单测 `test/bridge.test.ts` 已覆盖 v2 帧双向透传与日志脱敏。
| `device.register`：`deviceId`,`relayTokenHash`,`deviceName`,`expiresAt` | `{"v":1,"t":"device.register","deviceId":"...","tokenHash":"<relayTokenHash>","metadata":{"deviceName":"..."}}` | 同上 |
| `device.revoke`：`deviceId`,`expiresAt` | `{"v":1,"t":"device.revoke","deviceId":"..."}` | 同上 |

- `/bridge/ack` 响应为 `{"v":1,"acked":[...],"unknown":[...]}`；`seq` 出现在 `acked` 或 `unknown` 均视为完成。当前网关 ack **没有 ok/error 字段**，因此桥接只在获得中继 ack 后才 ack；中继返回不可重试错误时桥接本地停止重发、保留未 ack（让命令在网关 TTL 到期自然消失），不伪造成功 ack。
- `pair.offer` / `device.register` / `device.revoke` 在未获中继 ack 前每 `controlRetryMs` 重发；中继返回可重试 `error` 且 `ref` 匹配时按 `retryAfterMs`/`controlRetryMs` 重试，不可重试错误按上条处理；中继 ack 后重试 `POST /dsh-mobile/v1/bridge/ack` 直至网关成功或命令过期。
- 桥接在 `pair.offer` 的网关 `expiresAt` 内计算并下发剩余 `ttlSeconds`；`device.register/revoke` 使用网关 `expiresAt`（缺省用 `commandTtlMs`）。
- 命令 pending 与完成去重都在内存；桥接重启/停止后不保留。桥接进程跨网关（DSH Host）重启持续运行时，以网关实例身份变化为界清空上述状态，避免新网关从 1 重用的 `seq` 被旧 `completedCommands` 误判为已完成而静默跳过。

### 3.4 心跳与退避

- 认证后每 `heartbeatIntervalMs`（默认 25s）发 WebSocket ping；连续 `heartbeatMissLimit`（默认 2）次未收 pong 则 `terminate` 并重连。
- 断线/认证失败后指数退避：`min(30s, 1s * 2^attempt)` 加 ±20% 抖动（`computeBackoffDelay`）；认证成功后的下一次断线从 1s 重新开始。测试用缩短的 `backoffBaseMs/backoffMaxMs` 验证 30/60/90ms 与上限。
- `tsc --noEmit` 与行为测试在 `npm test` 同一批执行。

## 4. 日志与脱敏

- 只输出 JSON Lines，字段白名单：`ts, component, event, result, bytes, connectionId, routeId`。
- 不打印：token（中继 bridge token、本机 gateway bridgeToken）、请求/密文字节、pairingId 明文、method、sessionId、完整路径、配置对象。
- 配对路由日志用 `pair:<SHA-256(pairingId) 前12位hex>`；设备路由用 `d:<deviceId>`（方案允许的脱敏路由元数据）。
- HTTP 错误只记状态码/原因分类（`unauthorized`、`unavailable`、`network_error` 等），不记响应体。

## 5. 配置与脚本

- `config.example.json` 为占位符示例（无真实凭据/域名/证书）。环境变量覆盖：`DSH_MOBILE_PROFILE_ID`、`DSH_MOBILE_INSTANCE_FILE`、`DSH_MOBILE_RELAY_URL`、`DSH_MOBILE_BRIDGE_ID`、`DSH_MOBILE_BRIDGE_TOKEN`。
- **两个 token 名称不同、用途不同**：配置文件/`DSH_MOBILE_BRIDGE_TOKEN` 的 `bridgeToken` 是**中继侧 bridge token**（用于 `bridge.hello`）；实例文件里的 `bridgeToken` 是**本机网关 token**（用于 loopback HTTP 的 `Authorization`）。两者不要混用；中继只存前者哈希，网关只存后者明文于本机实例文件。
- 关键默认：`maxFrameBytes=16MiB`、队列 `256/16MiB(随 maxFrameBytes)/10s`、`heartbeatIntervalMs=25000`、`heartbeatMissLimit=2`、`discoveryRetryMs=1000`、`discoveryWatchIntervalMs=5000`、`commandPollMs=1000`、`controlRetryMs=1000`、`httpTimeoutMs=20000`（`/health`、`/bridge/commands`、`/bridge/ack`）、`transportTimeoutMs=30000`（`/transport`）、`gatewayUnhealthyLimit=2`、退避 `1000..30000`（±20% 抖动）、连接/认证超时 10s。
- 构建/启动脚本：
  ```powershell
  .\scripts\build.ps1
  .\scripts\start.ps1 -Config .\config.example.json
  ```
  启动要求配置中提供有效 `bridgeId` 与 `bridgeToken`（中继侧对应值）；占位符配置会因未配置真实凭据而无法认证。

## 5.1 P3 联调修复（2026-12-18）

- **队列默认预算 8MiB → 16MiB（= 默认 `maxFrameBytes`，可用 `queue.maxBytes` 显式收紧）**：协议允许 16MiB 外层帧；合法的多图 `session.prompt` 外层可达约 8.6MiB（实测 8,646,695B）。原 8MiB 预算会把这类合法帧静默丢弃并记 `queue full_or_expired`，手机端超时。已修 `src/config.ts`/`src/queue.ts`/`config.example.json` 并同步 `queue.test.ts` 与本文档。
- 全链路联调脚本与证据：`DshMobile/e2e/README.md`、`DshMobile/e2e/evidence/last-run.json`（命令：工作区根 `node DshMobile\e2e\run-e2e.mjs`）。

## 5.2 Host 冷启误判 gateway 失效修复（2026-12-18）

- **事实**：真实 DSH Host 首次加载 provider 时事件循环停顿约 4.8s（`DshMobile/e2e/README.md` §9.6）；桥接的 health 探测在 `httpTimeoutMs` 过短时会超时 → `health_unreachable` → 看门狗立即 `gateway_invalid` 并作废 WSS 会话重连，导致在途 `/transport` 响应随旧会话丢失（客户端 25s 超时）。注意：`src/config.ts` 原默认是 **5000ms**（e2e harness 曾显式配 3000ms/20000ms），并非 3000ms。
- **修复**：
  1. `httpTimeoutMs` 默认 `5000 → 20000`（约 4.8s 实测停顿的 4 倍余量，覆盖 `/health`、`/bridge/commands`、`/bridge/ack`）；`transportTimeoutMs` 默认 `15000 → 30000`，保持 `/transport` 超时高于控制面超时，适配可能 await Host 分发的转发请求。
  2. 看门狗区分"单次健康探测失败"与"gateway 失效"：仅 `health_unreachable` 计入连续失败，连续 `gatewayUnhealthyLimit`（默认 2，可配置）次才 `gateway_invalid`；探测成功清零。PID/端口/命令行/实例变更/`health_mismatch` 等非暂时性失败仍首次即 `gateway_invalid`，真实 DSH 重启/端口变化仍按原逻辑立即发现并重连（方案 §8.1）。
  3. `/bridge/commands` 超时本就只记 `network_error`、`/bridge/ack` 超时按 `controlRetryMs` 重试、`/transport` 超时按 `gatewayRetryMs` 重排队，均不会作废会话；本次未改动这些语义。
- 与方案 §8.1 的偏差：方案写"发现失败则等待/重试，旧连接立即作废"，本次对 `health_unreachable` 改为连续 N 次才作废（其余发现失败仍立即作废）。属对 Host 事件循环停顿的可靠性修正，需主会话登记偏差表。

## 5.3 网关重启后命令 seq 复用导致新 pair.offer 被跳过修复（2026-12-19）

- **根因**：`dsh-mobile-gateway` 的 `BridgeCommandQueue` 的 `nextSeq` 是进程内状态，Host 重启后命令 `seq` 从 1 重新开始；bridge 进程跨 Host 重启持续运行，`completedCommands`/`pendingControls` 只按 `seq` 索引且只在 `stop()` 清空，于是新网关 `seq=1` 的 `pair.offer` 被 `pollCommands` 当作已完成而跳过（无日志），中继收不到 offer，手机配对 `not_found`。
- **修复**（本次仅改 bridge，未改网关语义）：`src/bridge.ts` 记录最近发现网关身份并在 `runLoop` 创建新 session 前调用 `applyGatewayIdentity()`；`instanceId`/`pid`/`port`/`bridgeToken` 任一变化即清空 `pendingControls` 与 `completedCommands`；同一实例 relay 重连不清空。`ackAndComplete()` 在等待 `/bridge/ack` 返回后检查 `session.ended`，防止旧 session 的迟到 ack 把旧 `seq` 写回新实例的去重集合。
- **测试**：`test/seq-reuse.test.ts`（2 项）——网关重启后新 `seq=1 pair.offer` 仍送达中继并 ack；同实例 relay 重连后已完成 `seq` 不重复执行。全套 22 项通过。
- **生效**：需主会话在窗口释放后重启 `DSH-MobileBridge` 任务加载新 `dist`（**不重启 Host**）；详见 `docs/CH-B窗7配对not_found根因-bridge命令seq复用修复-20261219.md`。

## 6. 验证、排除项与集成缺口

工作目录：`DshMobile/packages/bridge`。

```powershell
npm run typecheck
npm run build
npm test
```

当前 22 项行为测试（原 20 项不变 + 新增 2 项 seq 复用/同实例重连用例，`test/seq-reuse.test.ts`）：四重发现校验、缺失/非法实例文件、命令行匹配、真实系统探针冒烟（本机进程命令行 + 真实监听端口）、外层帧原文转发、`bridge.route` 路由包装、控制命令重发与 ack、令牌/密文/配对 ID 不落日志、心跳超时重连、受限退避重连、实例切换重连、队列 256 帧/16MiB/10s 边界；新增：默认值断言与旧 5000ms 默认在 5.2s 停顿下超时对照、默认超时下 5.2s 冷启停顿不触发 `gateway_invalid` 且帧送达、连续健康失败达上限才失效并在恢复后重连、PID/端口消失首次即失效并重连、`httpTimeoutMs`/`transportTimeoutMs` 的作用路由（`/health`、`commands`、`ack` vs `/transport`）、`/transport` 超时重排队重试不作废会话；本次新增：网关实例身份变化后清空去重状态使新 `seq=1` 命令送达并 ack、同实例 relay 重连保留 `completedCommands` 不重复执行。

已排除/未做：

- **未修改** `DshMobile/packages/protocol`、`dsh-plugins/dsh-mobile-gateway`、`DshMobile/probe`、生产 profile、DSH 安装包；未启动/杀生产 DSH 进程；本桥接任务未部署 gz（后续 p8 已部署隔离路径，见 gz 回执）；未连公网/证书；本桥接任务未发布 npm（后续 `@dsh-shot/dshmobile-gateway@0.1.0` 发布见 `DshMobile/README.md`）；未 git commit/push。
- **未与真实插件 `/transport`、`/bridge/commands`、`/bridge/ack` 跑活体联调**：本任务期间只读复核到的 `dsh-mobile-gateway/src/routes.ts` 已实现这三个路由，`e2e/service.ts` 的 `BridgeCommandQueue`/`processFrames` 形状已与上文字段对齐；本包用同形本地 HTTP 假服务验证（含 `{frames:[...]}`、`{seqs:[...]}`、`{v:1,frames:[...],errors:[...]}`）。**未启动真实 DSH Host/插件**（受边界限制，也不动生产 profile）。
- **`t:"bridge.route"` 是中继/桥接之间的补充包装**：当前协议包没有该类型；若网关后续改为在响应帧内带路由（或直接返回可路由的 `to`），可去掉包装层；需协议/网关负责人确认。真实重连握手（`ctrl`/`hs`）尚未在 DSH Host 上端到端跑过。
- **未实现短口令 PAKE/HUKS**：不是桥接职责。
- **未做系统级 Windows 服务安装**：只提供 Node 进程启动脚本；实际常驻方式（计划任务/NSSM/WinSW 等）待集成决策。
- **未做真实 TLS WSS 连接测试**：本地行为测试全在回环明文 `ws://`；`wss://` 由 `ws` 客户端支持并校验 URL 形状，未自签证书做端到端测试。
- **真实进程探针依赖 Windows 工具**：优先 `wmic.exe` + `netstat.exe`；WMIC 被移除时回退 PowerShell（较慢但可用）。非 Windows 的 `ps/ss` 探测为尽力而为，不是目标平台验收范围。
- **配对 offer 与中继重启**：桥接在网关 ack 后不再重发已确认的 `pair.offer`；若中继在配对 TTL 内重启，未消费 offer 会丢失。建议集成阶段让网关在收到未完成配对的可重试命令时重新下发，或桥接保留一个仅内存的 offer 短缓存（需与产品决定）。
