# @dsh-mobile/relay —— DshMobile 中继骨架

本地可运行的 gz 中继骨架（**未部署、未连接公网**）。Node 24 / ESM / TypeScript strict；运行期依赖仅 `ws`，持久化使用 Node 24 内置 `node:sqlite`（已实测 `DatabaseSync` 可用，WAL 模式）。

- 方案依据：`docs/dsh-手机配套APP方案-20261218-v2.md` §3、§4、§5.1、§5.2、§5.5、§8.2、§9.1、§9.2
- 定位：只做传输准入、配对转发、按不透明路由转发、限流和最小审计；**不解析内层业务、不持 E2E 密钥、不做离线消息队列**。

## 1. 文件清单

```text
DshMobile/packages/relay/
  package.json / package-lock.json
  tsconfig.json / tsconfig.build.json / tsconfig.test.json
  .gitignore
  README.md
  src/
    types.ts       线上帧与日志类型
    config.ts      JSON/环境配置解析与默认限额
    crypto.ts      bridge/relay token 哈希、连接 ID、短路由哈希
    logger.ts      只输出白名单字段的结构化日志
    rate-limit.ts  TokenBucket / 每 IP 连接桶 / 配对滑动窗口
    store.ts       SQLite(WAL)：bridges/devices 表（仅哈希、路由、元数据）
    relay.ts       HTTP /healthz、三个 WSS 角色、路由/配对/心跳/限流
    server.ts      CLI 入口
    index.ts       导出
  test/
    helpers.ts     真实 ws 客户端 + 临时 DB 夹具
    auth.test.ts   健康检查、认证失败、首帧超时、配对尝试限流
    routing.test.ts 正常路由、跨设备/未知 to、跨桥接、peer_offline、无排队、轮换/吊销
    pair.test.ts   pair.offer 配对通道、pair.hello、TTL、冲突
    limits.test.ts 设备/连接/IP 限流、帧上限、空闲、心跳、日志脱敏
    store.test.ts  WAL/表结构/仅哈希/重启持久化/配对 ID 不落库
  deploy/
    nginx.conf.example        443 反代草案（占位符）
    dsh-mobile-relay.service  systemd 草案（占位符）
    config.example.json       配置示例（占位符）
    relay.env.example         环境变量示例（占位符）
  scripts/
    build.ps1 / start.ps1     构建/启动脚本（占位符配置传入）
  dist/ test-dist/ node_modules/  构建与依赖产物（已 gitignore）
```

## 2. 线上协议（本骨架固化）

### 2.1 HTTP 与 WSS

- `GET /healthz`：`200 {"alive":true,"version":"0.1.0"}`；不含实例、设备、业务信息。非 GET 返回 405，其它路径 404；非 Upgrade 访问 `/v1/ws/*` 返回 426。
- `GET /v1/ws/bridge`、`/v1/ws/device`、`/v1/ws/pair`：WebSocket Upgrade，首帧必须完成认证；10s 内无首帧关闭 1008。

### 2.2 首帧认证

| 路由 | 首帧 | 说明 |
|---|---|---|
| bridge | `{"v":1,"t":"bridge.hello","bridgeId":"...","token":"..."}` | 查 `bridges.token_hash`，常量时间比较 SHA-256(token) |
| device | `{"v":1,"t":"device.hello","deviceId":"...","token":"..."}` | 查 `devices`，比较 relay token 哈希 |
| pair | `{"v":1,"t":"pair.hello","pairingId":"..."}` 或首个 `t:"pair"` / `t:"e2e", to:"pair:<pairingId>"` 帧 | 仅 `pairingId`；查内存 offer 与桥接在线状态。`pair.hello` 被中继消费，其余首帧原样转交桥接 |

- 认证成功后桥接收 `bridge.welcome`，设备收 `device.welcome`。
- 失败帧：`{"v":1,"t":"error","code":"...","message":"...","retryable":false,"ref"?...}`；认证失败后发错误帧并关闭 1008。
- bridge token 哈希：`base64url(SHA-256(UTF-8 token))`。
- device relay token 哈希：按协议包 README §3.8 约定 `base64url(SHA-256("dsh-mobile/v1|relay-token|" || rawToken32B))`；`device.register` 的 `tokenHash` 必须为 43 字符无填充 base64url。

### 2.3 控制帧（bridge → relay）

- `{"v":1,"t":"pair.offer","pairingId":"...","ttlSeconds"?:300}` → 回 `{"v":1,"t":"pair.offered","pairingId":"...","expiresAt":...}`。offer 仅存内存，默认 TTL 300s、上限 `maxPairOffers`。
- `{"v":1,"t":"device.register","deviceId":"...","tokenHash":"...","metadata"?:{...},"pairingId"?: "..."}` → 回 `device.registered`。同一 device 不允许被另一个 bridge 抢注（`conflict`）；`metadata` 仅存小体积非敏感 JSON（≤4096B），不得放正文/密文/token。
- `{"v":1,"t":"device.revoke","deviceId":"..."}` → 删除设备行、关闭在线设备连接并回 `device.revoked`。
- `pair.offer` 的 `ttlSeconds` 被限制在 `[1s, limits.pairOfferTtlMs]`（配置可降低上限）。
- **v2 PAKE 帧透传（2026-12-19）**：配对连接的首帧可以是 `v:2,t:"pair",step:"pake_start"`（配对连接握手版本门已放宽为 `v∈{1,2}`；桥接/设备 hello 仍只收 `v:1`）。`t:"pair"` 的 `pake_start/pake_verify/pake_confirm/pake_error` 与 v1 pair 帧一样只按 `pairingId` 双向原字节转发；`pair.offer` 仍只含 `pairingId/ttlSeconds`，中继看不到 code/PAKE 参数/密钥。单测见 `test/pair.test.ts`（v2 透传）。

### 2.4 数据帧路由

- 接受 UTF-8 JSON 文本帧，按外层类型分派；**桥接/设备业务密文原字节转发，不改写**。单帧 ≤ `maxFrameBytes`（默认 16MiB），超限回 `too_large` 并关闭 1009。
- 设备→桥接：
  - `t:"e2e"`：`to` 必须等于 `d:<该设备>`，否则 `not_found`；桥接不在线回 `peer_offline`，**不排队、不落盘、重连后不补发**。
  - `t:"ctrl"` / `t:"hs"`（重连控制/握手外层，无 `to`）：帧内 `deviceId` 必须等于当前认证设备，否则 `not_found`；原样转交该设备的桥接。重连由**设备**在 `device.welcome` 后发 `ctrl device_connected` 发起（中继只校验归属并转发，不生成 ctrl）；桥接透明转发到网关，网关 `processControlFrame` 才 `startReconnect`。
- 桥接→设备：
  - `t:"e2e"`：`to` 为 `d:<deviceId>` 时校验设备归属该桥接且在线，在线则原样转发；否则 `not_found`/`peer_offline`。
  - `t:"pair"` 或 `to:"pair:<pairingId>"`：路由到已 attach 的配对临时连接（`e2e` 的配对完成帧亦走此路）。
  - `t:"bridge.route"`：**路由包装帧**（本骨架新增，仅桥接↔中继之间使用）：`{"v":1,"t":"bridge.route","to":"d:<deviceId>"|"pair:<pairingId>","frame":"<原始外层帧>"}`。用于网关返回的 `hs`/`ctrl` 等无 `to` 字段的主机帧：桥接按请求来源填 `to`，中继校验归属/在线后把 `frame` 字符串按原字节发给目标连接，**包装帧本身不会到达设备**。
- 关闭连接立即清理内存路由；桥接连接关闭时清理其 offer、配对绑定并关闭关联配对连接。

### 2.5 限流、超时与心跳

| 层 | 默认 | 实现 |
|---|---|---|
| IP 配对尝试 | 5 次 / 5 分钟 / IP | 滑动窗口；在 Upgrade 前以 HTTP 429 + `Retry-After` 拒绝 |
| IP 连接 | 300 次/分钟，突发 60 | 每 IP TokenBucket；Upgrade 拒绝 429 |
| 连接 | 120 帧/分钟，突发 20 | 每连接 TokenBucket（认证后所有帧） |
| 设备 | 60 请求/分钟，突发 10 | 按 `deviceId` 的 TokenBucket（重连不重置；轮换/吊销时删除） |
| 帧大小 | 16MiB | ws `maxPayload = maxFrameBytes + 1MiB` 兜底；超出应用上限先回 `too_large` 再关 1009 |
| 空闲 | 120s | **认证后 120s 无应用帧 close 1001**（`relay.ts:475-505`，`close(1001,'idle timeout')`）；**WS ping/pong 不续期**（`lastActivityAt` 仅在 `onMessage` 收到应用帧时更新，`relay.ts:507-511`；pong 处理 `relay.ts:436-439` 不更新计时）；**客户端需按 1001 重连**；是否改为 pong 续期待产品决策 |
| 心跳 | 25s ping | 连续 2 次无 pong 结束连接；服务端与客户端都可发起 |

> 空闲策略备注（2026-12-18 只读复核 `src/relay.ts`）：认证后 120s 无应用帧 `close 1001`，WS ping/pong 不续期；客户端需按 1001 重连；是否改为 pong 续期**待决策**（本任务不改代码，如产品要求改动另行立项）。

错误码映射固定消息：`invalid_argument`、`unauthenticated`、`forbidden`、`not_found`、`conflict`、`too_large`、`rate_limited`、`peer_offline`、`internal`、`version_unsupported`。

### 2.6 存储表与在线状态

```sql
bridges(bridge_id TEXT PK, token_hash TEXT, created_at INTEGER, updated_at INTEGER)
devices(device_id TEXT PK, bridge_id TEXT FK, token_hash TEXT, metadata TEXT, created_at INTEGER, updated_at INTEGER)
```

- `PRAGMA journal_mode=WAL`；不建消息/正文/配对表。
- 在线桥接/设备、每 IP 连接桶、设备桶、配对 offer、配对绑定都只在内存（Map）；重启即清空。
- 数据库文件/WAL 不出现明文 bridge token、relay token；单测通过直接读文件字节断言。

## 3. 配置

支持 JSON（`--config <path>`）与环境变量覆盖：

| 环境变量 | 覆盖 |
|---|---|
| `RELAY_HOST` / `RELAY_PORT` | 监听地址/端口（默认 `127.0.0.1:8787`；本地测试用 `port:0`） |
| `RELAY_DB_PATH` | SQLite 路径（默认 `./data/relay.db`，部署示例 `/var/lib/dsh-mobile-relay/relay.db`） |
| `RELAY_BRIDGE_ID` / `RELAY_BRIDGE_TOKEN` | 单个桥接凭据（设置后替换 JSON 的 `bridges`） |
| `RELAY_TRUST_PROXY` | 仅在可信 nginx 后置 `true`，才采信 `X-Forwarded-For` 第一跳 |
| `RELAY_TLS_KEY_FILE` / `RELAY_TLS_CERT_FILE` | 可选直连 TLS（生产草案默认由 nginx 终止，不配置此项） |

`config.example.json`、`deploy/*` 全为占位符；**未部署、未连接 gz、未写真实域名/证书/凭据**。

## 4. 验证

工作目录：`DshMobile/packages/relay`。

```powershell
npm run typecheck
npm run build
npm test
```

`npm test` 内含 `tsc -p tsconfig.json --noEmit`、`tsc -p tsconfig.test.json` 与 `node --test "test-dist/test/*.test.js"`；当前 25 项行为测试（真实 ws + 真实 SQLite 临时文件）。最终交付报告记录命令原文与 exit code。

## 5. 排除项与已知缺口

- **未做真实 E2E 加密/解密**：中继只校验外壳与路由，不解析 `ct`；协议包 `PairingHost`/`SessionChannel` 的握手与密文端到端联调属后续集成。
- **`t:"hs"`/`t:"ctrl"` 与 `t:"bridge.route"`**：`ctrl`/`hs` 已在协议包 README §3.9 定义（设备在 `device.welcome` 后发 `ctrl device_connected`，经中继校验 `deviceId` 后转桥接）；`bridge.route` 包装由桥接生成、中继解包，全链路 e2e 已实测确认（见 `DshMobile/e2e/evidence/last-run.json`，含 `relay forwarded wrapped host hs frames to device` 等断言），包装帧本身不到达设备。
- **未做配对身份密码学校验**：配对首帧只验证 `pairingId` 存在且桥接在线；二维码秘密/PAKE/SAS 与设备身份认证由插件与协议层完成。
- **配对 offer 仅内存**：中继重启会丢失未消费 offer；桥接需按网关命令重新 `pair.offer`（当前桥接在网关 ack 后不再重发，属于集成阶段需补的边界，见风险）。
- **未做多实例/集群/共享在线状态**：MVP 单进程单内存路由表。
- **未部署/未验证 nginx、systemd、TLS 证书**：`deploy/` 只是占位草案；本地测试只用明文 ws/loopback。
- **IP 层限流的代理信任边界**：`trustProxy=false` 时所有请求按 socket 源地址计；只有明确部署在 nginx 后并设置 `trustProxy=true` 才使用 XFF；XFF 解析只做字符级校验，示例 nginx 以 `$remote_addr` 覆盖该头（不追加客户端输入），relay 端口只监听回环，禁止客户端直连。
- **未把 `pairingId` 入日志**：日志只记录 `pair:<12位哈希>`；设备路由 `d:<deviceId>` 属于方案允许的脱敏路由元数据。
- **配对连接被新连接替换**：同一 `pairingId` 的新 pair 连接会关闭旧连接（`conflict`）；未做尝试次数按 pairingId 的独立燃烧计数（IP 层限流在）。
