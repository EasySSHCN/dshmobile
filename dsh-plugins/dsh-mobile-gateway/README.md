# @dsh-shot/dshmobile-gateway（P0 + P1 业务层 + P2 E2E 传输/配对）

DSH 手机配套 APP 的 Host 侧网关插件（独立 npm 包，**运行时零外部依赖**，只用 Node 内置 `node:crypto`）。
- **P0**：Cordis 装载、loopback HTTP 路由、`sessionController` 探针。
- **P1**：内层明文业务分派器（会话方法、投影、幂等、限流、审计、配置）。
- **P2**：E2E 会话层（X25519 + HKDF-SHA256 + AES-256-GCM）、QR 配对、设备持久化/吊销、桥接控制命令队列、`POST /dsh-mobile/v1/transport`、本机管理面。协议基准为配套的协议 v1 规范（对齐结论见 `PROTOCOL-ALIGNMENT.md`；E2E 代码按规范落在 `src/e2e/{keys,envelope,replay,pairing}.ts`，**运行时零外部依赖**）。

对齐清单逐项结论见 [`PROTOCOL-ALIGNMENT.md`](./PROTOCOL-ALIGNMENT.md)（已全部解决/定案）。

## 入口与导出

- 安装：`npm install @dsh-shot/dshmobile-gateway`（npm 公共 registry；包主页 <https://www.npmjs.com/package/@dsh-shot/dshmobile-gateway>）。
- Cordis：`name = '@dsh-shot/dshmobile-gateway'`（npm 包名/插件名；`cordis.patch.yml` 的 `name` 与新包名一致，`id` 保持 `dsh-mobile-gateway`）、`inject = ['webServer', 'sessionController']`、`apply(ctx, config)`。
- 路由前缀：`ctx.effect(() => ctx.webServer.register({ kind:'prefix', path:'/dsh-mobile/v1', handler }))`。
- `registerGateway()` 返回：`{instanceId, bridgeToken, instanceFile, adminToken, adminTokenFile, dispatcher, e2e, whenInstanceReady}`。
- 日志：`ctx.logger('@dsh-shot/dshmobile-gateway')`（即 `ctx.logger(name)`；用户数据目录仍沿用 `%LOCALAPPDATA%\dsh-mobile-gateway\` 既有路径，不随包名迁移）；只记状态/计数（`transport in=.. out=.. errors=..`、`pairing completed` 等），不记 token、配对秘密、正文、帧内容、sessionId/method。没有日志行包含配对 offer、relayToken、admin/bridge token。
- 包格式：ESM，`exports["."] = ./dist/index.js`，`dsh.bundle.patch = ./cordis.patch.yml`，`files` 含 `dist/ bridge/ cordis.patch.yml README.md PROTOCOL-ALIGNMENT.md LICENSE package.json`（**测试与 fixture 不进 npm 包**；`bridge/` 是随插件分发的本地 bridge 产物与 `node_modules/ws`）。

## 路由

鉴权统一先做 **socket 回环来源**（`127.0.0.0/8`、`::1`、IPv4-mapped loopback；忽略转发头）。错 token 401，非回环 403，方法不符 405+`Allow`。

| 方法 | 路径 | 鉴权 | 说明 |
|---|---|---|---|
| GET | `/health` | bridgeToken | `{version,instanceId,pid,capabilities:{probeSessionController:true,e2eTransport:true,pairing:'qr'}}` |
| POST | `/probe/session-controller` | bridgeToken | P0 探针，行为不变（list→create→prompt→events） |
| GET | `/bridge/commands` | bridgeToken | 桥接拉取未 ack 控制命令：`{v:1,commands:[...]}` |
| POST | `/bridge/ack` | bridgeToken | `{seqs:[...]}`/`{seq:n}` → `{v:1,acked:[...],unknown:[...]}` |
| POST | `/transport` | bridgeToken | 桥接转交 E2E/配对/握手帧：请求 `{frames:[...]}`，响应 `{v:1,frames:[...],errors:[...]}` |
| POST | `/manage/pairing/offer` | **adminToken** | body 可选 `{relay, requireLocalSasConfirm?: boolean=false}`（默认配置 `relayUrl`）；**`relay` 原样写入 QR**（网关不规范化路径；须 `wss:`、无 userinfo、≤512B）；返回 QR 载荷 `{v,relay,pid,offer,hostPub,hostFp,exp,requireLocalSasConfirm?}`（flag 仅在 true 时携带，旧客户端兼容缺省） |
| POST | `/manage/pairing/pin` | **adminToken** | v2 PAKE 邀请：body `{mode?: "pake", replace?: boolean=true, embedCode?: boolean, requireLocalSasConfirm?: boolean=false}`；200 返回 `{v:2,mode:"pake",qr,qrText,code,expiresAt,pairingId,embedCode}`（`Cache-Control: no-store`）；400 `pairing_pin_unavailable`（非 pake 模式或 `pairingPinEnabled:false`）/`invalid_argument`；409 `pairing_busy`（带 `expiresAt`）；429 `rate_limited`（创建冷却，默认 5s）。`relay` 不进请求体（取 `config.relayUrl`） |
| POST | `/manage/pairing/status` | **adminToken** | **A1/DSMP1-03 只读**：body `{pairingId}` → `{v:1,pairingId,state,expiresAt,requireLocalSasConfirm,localSasConfirmed,phoneConfirmed,peerOrderAgnostic,legacyPhoneBlocked,confirmDeadlineAtMs,cancelReason,sas}`；仅门启用且 `awaiting_device_confirm/awaiting_sas` 时返回 SAS（否则 `sas:null`）；未知 404，过期/完成/取消/替换/烧毁 410/409 |
| POST | `/manage/pairing/confirm-sas` | **adminToken** | **A1/DSMP1-03 本机确认**：body `{pairingId,sas}`；成功置 `localSasConfirmed=true`（不 `finish`、不发帧、不消耗 device_confirm 尝试）；手机已确认时推进 `sas_confirmed`；错 SAS 400 `sas_mismatch` 并使邀请失效（需重新生成）；未就绪 409 |
| POST | `/manage/pairing/display-ticket` | **adminToken** | **A1 一次性卡片**：body `{pairingId}` → `{v:1,ticket,expiresAt,cardPath,cardUrl?,confirmOrder:"any"}`；ticket 32B 随机、仅内存、TTL `min(120s, offer 剩余 TTL)`；仅门启用 offer 可创建（否则 409） |
| GET | `/pairing/card?ticket=...` | **一次性 ticket（页面）** | 回环静态 HTML 卡片（无外部资源、`Cache-Control: no-store`、`Referrer-Policy: no-referrer`、严格 CSP）；页面用 ticket 读取 SAS/hostFp/offerId，SAS 只写 DOM，不进 URL/localStorage/sessionStorage/cookie |
| POST | `/pairing/card/read` | **一次性 ticket** | body `{ticket}`；SAS 未就绪返回 `{v:1,ready:false,state,expiresAt}`（ticket 保留供轮询）；就绪则核销 ticket 并返回 `{v:1,ready:true,sas,hostFp,offerId,state,expiresAt,sessionToken,cardToken}`；无效/过期 410 |
| POST | `/pairing/card/confirm` | **短期 sessionToken** | body `{sessionToken,sas}`；常量时间比较并置 `localSasConfirmed=true`；sessionToken 一次性、仅内存；错 SAS 400 并使 offer 失效；过期 410 |
| POST | `/pairing/card/status` | **cardToken** | body `{cardToken}` → 展示状态 `{v:1,state,phoneConfirmed,localSasConfirmed,peerOrderAgnostic,legacyPhoneBlocked,expiresAtMs,confirmDeadlineAtMs,cancelReason,sas:null}`；只读，不确认、不 finish、不返回 SAS |
| POST | `/pairing/card/cancel` | **cardToken** | body `{cardToken}` → 取消并返回展示状态；仅非终态可用，取消后手机重试得到 canceled/failed |
| GET | `/manage/bridge` | **adminToken** | 只读 bridge 监督状态：`{v:1,state,owner,pid,port,entry,configPath,nodePath,lanListening,relaySession,restarts,lastExit,lastError,nextRetryAt,conflict,recentEvents,updatedAt}`；不含凭据/令牌/秘密文件内容 |
| GET | `/manage/devices` | **adminToken** | `{v:1,devices:[{deviceId,name,fingerprint,createdAt,revokedAt,status}]}`（不含 token/hash） |
| POST | `/manage/devices/revoke` | **adminToken** | `{deviceId}` → `{v:1,deviceId,revokedAt}`；未知设备 404 |

- **管理面鉴权**：回环 + 当前用户。实现为独立 `adminToken`（32 字节随机，每次启动轮换），只写当前用户数据目录下的 `adminTokenFile`（默认 `%LOCALAPPDATA%\dsh-mobile-gateway\admin\<profileId>.json`，临时文件+重命名、POSIX 0600；Windows 依赖用户目录继承 ACL）。与 `bridgeToken` 分离：桥接只持有 bridgeToken，无权调用管理接口生成配对 offer/吊销设备；手机只经中继/桥接访问 `/transport`，触达不到回环路由。插件卸载/销毁时删除自己的 admin token 文件。
- `/transport`：请求体上限 `maxTransportBodyBytes`（默认 17MiB），单次最多 `maxTransportFrames`（64）帧；`frames` 每项可为对象或 JSON 字符串。HTTP 200 代表插件已处理该批帧，逐帧失败在 `errors`；`code` 为 §5.5 错误码、`reason` 为固定协议失败码（不回显正文）。`pair`/`hs`/`ctrl` 帧非外层信封，不参与 E2E 外层可见面。`ctrl` 控制面帧严格校验 `{v:1,t:"ctrl",step:"device_connected"|"device_disconnected",deviceId}`（未知字段/错版本/错 step/非法 deviceId 拒绝）。
- 纯业务方法仍**不挂**明文 HTTP 路由（`POST /session.prompt` → 404）。

## E2E 会话层（`src/e2e/`）

- **密钥与派生**：与配套协议 v1 规范逐字节一致。主机静态 X25519 身份持久化于 `hostKeyFile`（默认 `%LOCALAPPDATA%\dsh-mobile-gateway\identities\<profileId>.json`，0600；缺失时生成，损坏时 fail-closed 加载失败，不静默换钥）。每条连接生成新临时 X25519；`mix = DH(e,e)||DH(s,e)||DH(e,s)`，HKDF-SHA256 按 `salt="dsh-mobile/v1|hkdf-salt"` 及协议 info 派生 `master/requestKey/responseKey/hostProofKey/deviceProofKey/kid`。
- **信封/AAD/编码**：外层严格 `{v:1,t:"e2e",to,seq,kid,n,ct}`（规范字段顺序），AAD 精确串 `dsh-mobile/v1|e2e|<to>|<seq>|<kid>|<n>`；12B nonce 无填充 base64url；AES-256-GCM `ct||tag`；外层帧 ≤16MiB；内层严格 schema（`req|res|evt`、方法/参数/结果/投影/固定错误目录、未知字段报错）。
- **seq/nonce/重放**：每方向 `seq` 从 1 开始，接收方严格 `seq > lastAccepted`，只在 AEAD+内层 schema 通过后提交（篡改/错 AAD/错 key 不推进窗口）；nonce = 4B 随机前缀 + 8B 大端计数器，每方向每密钥独立。发送侧 1 小时或 2^31 帧触发 `rekey_required`；传输层遇到时丢弃会话并返回 `unauthenticated`/`reason:"rekey_required"`，设备需重新握手。内层 `id` 按设备保留 10 分钟去重窗（重复返回加密的 `conflict` 错误）。
- **主机侧会话状态**：`sessions: Map<deviceId, SessionChannel>`，仅内存。设备身份只取自已认证的 `to="d:<deviceId>"` 会话，**不信任内层自报 deviceId**。吊销/断线/新握手会清理或替换会话。
- **重连握手**：**设备**在收到 `device.welcome` 后发送控制帧 `{v:1,t:"ctrl",step:"device_connected",deviceId}`（严格键集校验，见 protocol README §3.9），中继按已认证设备校验 `deviceId` 后原样转给该设备的桥接，桥接透明转发到 `/transport`；插件 `processControlFrame` 收到 `device_connected` 才 `startReconnect()` 并返回 `host_hello`（`src/e2e/service.ts:379-404`）。桥接不生成 `ctrl`/`hs`，只透明转发并对无路由主机帧做 `bridge.route` 包装（由桥接组件按协议实现）。设备回 `{v:1,t:"hs",step:"device_hello",...}`，插件校验注册表/设备静态公钥/设备名（改名默认 fail-closed `device_name_changed`）/HMAC 证明后返回 `finish` 并安装新通道。`{v:1,t:"ctrl",step:"device_disconnected",deviceId}` 清理会话与待握手（同样由设备发送）。握手消息明文（受信任中继通道内），业务帧全部 E2E。
- **无会话**：设备已配对但尚无当前会话（例如插件刚重启）时，业务帧返回 `gateway_restarted`（`retryable:true`，`reason:"session_absent"`），设备应重新握手。

## 配对（QR 路径）

- **Offer**：本机管理接口 `POST /manage/pairing/offer` → `PairingHost.createQrOffer`：一次性 16B `pairingId`、16B（128 位）`offer` 秘密、TTL 默认 5 分钟、尝试上限默认 5。返回仅 `{v,relay,pid,offer,hostPub,hostFp,exp}`；同时向桥接队列写入 `pair.offer`（`pairingId,relay,exp,hostPub,hostFp`，**不含 offer 秘密**）。`relay` 必须是 `wss:`、无 userinfo、≤512B；值取 `config.relayUrl` 或请求体 `relay`，**原样**写入 QR（不补/不剥路径）。本地全链路 e2e 的 gateway 实际产出为带部署路径前缀的基础地址 `wss://relay.placeholder.invalid/dsh-mobile/v1/ws`（本地全链路 e2e 联调实测）；客户端兼容规则见协议规范 §3.5。
- **状态机**：`POST /transport` 收 `{v:1,t:"pair",step:"device_hello"}` → 返回 `host_hello`（含 `hostProof`）；门启用 offer 追加 `confirm_policy {order:"any",pollMs:1000,confirmWindowMs:180000}`。新手机在 `device_confirm` 可选 `confirmOrder:"any"`：PC 未确认时网关只置 `phoneConfirmed` 并返回 `confirm_status` 等待态（不 finish）；手机用同一 proof 帧重试，PC 确认后 `confirmSas` → `finish`。旧式 offer（`requireLocalSasConfirm` 缺省/false）保持自动确认；门启用且未本机确认时，旧手机（无 `confirmOrder`）仍拒绝 `pairing_sas_not_confirmed`（不消耗尝试）。`pair.poll` 只读保活/状态/能力探测（重发 policy+status，不交付 finish/SAS/凭据）；`pair.cancel` 用 transcript 绑定 proof 取消。`finish` 只一次（外层 E2E，`to="pair:<pid>"`, `seq=1`, `kid="p_..."`）。
- **失败**：`pairing_unknown`/`pairing_expired`/`pairing_used`/`pairing_bad_proof`/`pairing_attempts_exhausted`/`pairing_state` 映射为对应 §5.5 线缆码；不降级、不重放秘密。
- **relayToken**：256 位随机、只出现于 finish 密文内一次；主机只持久化 `relayTokenHash = base64url(SHA-256("dsh-mobile/v1|relay-token|" || tokenRaw))`；设备入库后产出 `device.register` 桥接命令（`deviceId,relayTokenHash,deviceName`，无明文 token）。配对秘密/令牌不进日志。
- **8 位口令 PAKE（v2）**：`@cipherman/pake-js@0.1.1`（SPAKE2+ P-256，MIT、pre-1.0、无独立审计）+ 锁定 `@noble/curves@1.9.7`；网关为 verifier（只存 w0/L），手机为 prover；scrypt(N=16384,r=8,p=1,dkLen=80) 派生 w0/w1；成功确认后派生 16B `pairingSecret` 灌入现有 `offerSecret` 位置，SAS/E2E 流程不变。邀请 JSON/QR 默认内嵌 8 位 code（`embedCode`），relay/bridge 与日志/审计看不到 code。`pairingPinEnabled` 默认 true；`pairingPinTtlSec` 默认 300；`pairingPinCooldownMs` 默认 5000；尝试上限复用 `pairingMaxAttempts` 默认 5；同一时刻一个 v2 offer（默认 replace=true，旧 offer 立即 superseded）；PAKE 失败经 `pair.pake_error` 帧显式回传。详见 `DshMobile/docs/下一版-C-PAKE实现说明-20261219.md`。

## 设备持久化与吊销

- 文件：`devicesFile`（默认 `%LOCALAPPDATA%\dsh-mobile-gateway\devices\<profileId>.json`），`{v:1,devices:[{deviceId,deviceStaticPub,deviceName,fingerprint,relayTokenHash,createdAt,revokedAt}]}`；原子写入（临时文件+rename，0600/POSIX）。`fingerprint = base64url(SHA-256(deviceStaticPub)[0..16])`。**不存明文 token**；日志不含 token。
- **吊销**：本机先拦截（立即从内存删除会话与待握手；`requireActive` 对已吊销设备抛 `device_revoked`，重连握手在 `device_hello` 阶段失败）；记录 `revokedAt` 并清除 `deviceStaticPub`（置 null）；持久化后向桥接队列写 `device.revoke`。桥接离线时命令留在内存队列，重连拉取时重发直至 ack（TTL 默认 10 分钟；队列不持久化）。
- 设备记录只含公开字段；`GET /manage/devices` 不返回 `relayTokenHash`。损坏的设备文件 fail-closed 加载失败（不静默丢设备）。

## 桥接控制队列

- 内存 `BridgeCommandQueue`：`seq` 单调递增；未 ack 命令可重复 `GET`；`POST /bridge/ack` 删除并返回 `acked/unknown`；TTL 默认 600000ms、上限 256 条，不落盘。`pair.offer` 过期后桥接/中继应丢弃并返回错误；`device.register`/`device.revoke` 可短时重试直至 ack。
- 桥接可见面只有命令公开字段：`pair.offer` 无 offer 秘密；`device.register` 无明文 token；`device.revoke` 只有 deviceId。

## 本地 bridge 生命周期（BridgeSupervisor，0.2.3）

- `apply()` 在 `registerGateway()` 之后注册一个 `ctx.effect`：启动 `BridgeSupervisor`，插件卸载/DSH 退出时先停自己拉起的 bridge 再撤网关路由。`enabled` 默认 `'auto'`（有凭据/资源就拉起），`conflictPolicy` 默认 `'block'`，`adoptExternal` 默认 `true`。
- 配置节 `bridge`（均可选）：`enabled`、`entry`（默认插件包 `bridge/server.js`）、`configFile`（显式文件须与网关 `profileId`+`instanceFile` 一致且不得含凭据字段；缺省生成 `%LOCALAPPDATA%\dsh-mobile-gateway\bridge\<profileId>.json`）、`secretsFile`（默认 `%LOCALAPPDATA%\dsh-mobile-bridge\secrets.json`；宿主 env 三件完整时优先）、`node`（默认 `DSH_PRIMARY_RUNTIME` 的 bundled node ≥24 → 当前 Node/Electron-as-Node → PATH）、`logDir`、`lanEnable`/`lanPort`（默认 `true`/`62308`）、`stunHost`/`stunPort`/`portMappingEnable`、`autoStart`、`conflictPolicy`、`adoptExternal`、`healthIntervalMs`、`startTimeoutMs`、`backoffBaseMs`/`backoffMaxMs`/`backoffJitter`、`stableResetMs`、`stopGraceMs`、`allowInsecureLocalRelay`。
- 环境变量覆盖：`DSH_MOBILE_BRIDGE_ENABLED`、`DSH_MOBILE_BRIDGE_ENTRY`、`DSH_MOBILE_BRIDGE_CONFIG`、`DSH_MOBILE_BRIDGE_SECRETS_FILE`、`DSH_MOBILE_BRIDGE_NODE`、`DSH_MOBILE_BRIDGE_LOG_DIR`。
- 凭据只经子进程 env（`DSH_MOBILE_RELAY_URL` / `DSH_MOBILE_BRIDGE_ID` / `DSH_MOBILE_BRIDGE_TOKEN` / `DSH_MOBILE_BRIDGE_MANAGED=1`）注入；不进 argv、不进 bridge config、不进日志/状态/错误输出。spawn 前清理宿主 `DSH_MOBILE_*` 残留。
- 单实例：按命令行 token 化匹配「entry + config 完全一致」；同 entry 不同 config 或另一 `bridge/server.js`（或同 `profileId`+`instanceFile` 配置）判为外来 bridge，默认 `block`（状态 `conflict`，不启动）。spawn 前持 `%LOCALAPPDATA%\dsh-mobile-gateway\bridge\supervisor-<profileId>.lock` 并在锁内复核。进程枚举失败保守不启动（`probe_failed`）。
- 健康与重启：`started` 事件超时判启动失败；周期 LAN TCP 探测 + stdout `session online` 跟踪；连续 3 次 LAN 失败且 ≥60s 无事件且 relay 不在线 → `unhealthy` 终止重启；意外退出按指数退避（`base*2^(n-1)`，带 jitter，封顶 `backoffMaxMs`）重启，稳定存活 `stableResetMs` 后重置失败计数。`dispose` 只清自己 spawn 的子进程（先 IPC shutdown，超 `stopGraceMs` 再 kill）；接管的外部 bridge 只监控不杀。
- bridge 端（`DshMobile/packages/bridge/src/server.ts`）：检测到 IPC 通道即进入托管父模式——收到 `{type:'shutdown'}` 或 `disconnect` 事件优雅退出，避免宿主强杀留下孤儿。vendor 在插件包 `bridge/` 内（`node` 使用 DSH 自带运行时）。
- 状态查询：`GET /dsh-mobile/v1/manage/bridge`（adminToken，回环只读）；日志 JSON Lines 落 `%LOCALAPPDATA%\dsh-mobile-bridge\logs\bridge-<stamp>-<pid>.{out,err}.log`（保留最近 10 组）。
- 测试：`npm --prefix dsh-plugins/dsh-mobile-gateway test`（含 `test/bridge-unit.test.ts`、`test/bridge-supervisor.test.ts`、`test/fixtures/fake-bridge.mjs`）；bridge 侧 `npm --prefix DshMobile/packages/bridge test`。

## P1 业务分派器（新契约，`src/dispatcher.ts`）

输入为 E2E 解密后的协议内层 `req` + `{deviceId}`（由传输层注入）；输出 `{id,ok:true,result}` 或 `{id,ok:false,error}`（传输层再包装为协议 `res` 并使用固定错误目录）。错误消息不回显 Host 原始 message/正文。

| 方法 | 参数（白名单） | 真实 Host 调用 | 返回（协议形状） |
|---|---|---|---|
| `session.list` | `{cursor?,archived?,query?,workspaceScope?}`（不透明游标 `base64url({v:1,t:"list",o,a?,q?,s?})`，≤512 安全字符；`archived` ∈ `all`/`active`/`archived`/`none`，缺省 `all`；`query` ≤128 UTF-8 字节、不含 NUL；`workspaceScope` ∈ `all`/`phone`/`pc`，缺省 `all`） | `list({},signal)`；先剔除不可读会话（`origin==="subagent"` 或 `cwd===undefined`），再按 `workspaceScope`（`workspaceRegistry.list()` 的 `sessionIds` 归属；`phone` = 手机端 workspace，`pc` = 非 phone，含无归属）、归档模式（`ctx.get('workspaceRegistry').archivedSessionIds`）与标题多关键词 AND（NFKC + 小写，空白分隔，标题需同时包含全部关键词，分页前）过滤，排序+分页（`listPageSize` 默认 20） | `{items:[{sessionId,title,updatedAt,running,agentAvailable,archived?,workspaceId?,workspaceTitle?,workspacePath?}],nextCursor,archiveSupported?}`；`archived`/`archiveSupported` 仅在请求带 `archived` 时下发；`workspaceId/workspaceTitle/workspacePath` 仅在请求带 `workspaceScope` 且会话归属某个 workspace 时下发（旧 0.2.0 客户端严格键集不受影响）；`archiveSupported` 在无 `workspaceRegistry` 时为 `false`（归档项全 `false`，`archived` 模式返回空集）；`workspaceRegistry` 缺失/异常时无 workspace 字段、`phone` 返回空集、`pc` 保留全部可读会话；`archived:"none"` 返回空集且不调用 Host；游标绑定归档模式、query 哈希与 scope（`s` 仅非 `all` 时出现） |
| `session.create` | `{requestId}`（16B b64url；其他字段报错） | 懒 ensure 手机端 Workspace（title=`手机端`，path=`<config.cwd>/DshMobile/phone-sessions`，目录不存在则创建；同 canonical path 或同 title 复用；`workspaceRegistry` 缺失/创建失败 → `internal` 且不创建会话）→ `create({workspaceId})`（不传 `cwd`，二者互斥） | `{sessionId,agentPreset?}`；`(deviceId,requestId)` 5 分钟幂等；ensure 结果按网关实例缓存（并发共享一个 Promise，失败不缓存可重试） |
| `session.archive` | `{sessionId,archived?}`（`sessionId` 1..128 安全字符；`archived` boolean，缺省 `true` 归档 / `false` 取消归档；未知字段报错） | `list({},signal)` 校验可见性（不存在 → `not_found`；`origin==="subagent"` → `forbidden`；`cwd===undefined` → `not_found`）→ `workspaceRegistry.archiveSession(sessionId)`（**不传 `stopActivity`**，活跃会话在写入前抛 `WorkspaceActiveSessionError`，无副作用）/ `unarchiveSession(sessionId)` → 读取 `archivedSessionIds` 返回最新状态 | `{sessionId,archived:boolean}`；错误映射：`WorkspaceUnknownSessionError`→`not_found`、`WorkspaceActiveSessionError`→`conflict`（`retryable:false`）、`workspaceRegistry` 缺失/异常→`internal`；审计 action=`session.archive`，只记 `sessionId` 哈希/结果码/耗时，不含正文 |
| `session.history` | `{sessionId,beforeSeq?,limit?}`（limit 1..50，缺省 50；无 throughSeq/maxMessages/cursor） | `events({address:{kind:"session",sessionId},beforeSeq?,maxMessages:limit},signal)` | `{items,hasMore,nextCursor}`：按 seq 升序投影、最多 limit 项、不传图片字节；`hasMore` 取自 Host `hasMore` 或裁剪；`nextCursor` 为下一页 `beforeSeq`（当前最旧返回项 seq），无更多为 `null` |
| `session.prompt` | `{sessionId,requestId,mode:"queue",content:[{type:"text",text}\|{type:"image",mediaType,data,name?}]}`（至少一段非空白文本或一张图片） | `prompt({requestId,sessionId,mode:"queue",content:[...]},signal)` | `{accepted:true,requestId,sessionId}`；文本 ≤32KiB、图片 ≤4 张/≤4MiB 每张/≤8MiB 合计（并用配置上限收紧）；`(deviceId,requestId)` 24h 幂等；单会话单在途 prompt |
| `session.await` | `{sessionId,afterSeq?,timeoutMs?}`（timeoutMs 1..60000） | `wait({sessionId,afterSeq?,timeoutMs,maxMessages},signal)` | `{status:"idle"\|"input-required"\|"timeout",state,items,truncated}`；`state` 为不透明字符串（当前编码 `c:<cursor>.a:<0\|1>.r:<0\|1>.p:<n>`，客户端不得解析）；`truncated` 取 Host `output.truncated` 或条目裁剪；newest-first 反转为升序后走统一投影；`input-required` 为 ok:true 独立状态 |
| `attachments.get` | `{sessionId,attachmentRef,maxBytes?}`（sessionId 必填） | 仅在该 `sessionId` 内 `events` 分页（≤`attachmentScanMaxPages` 默认 40 页×50）找助手消息引用 → `attachment({sessionId,attachment})` | `{attachmentRef,mediaType,data,size}`；仅助手引用、解码后 ≤ min(`maxImageBytes`,`maxBytes`,4MiB)，magic 必须匹配；跨会话扫描已移除 |
| `voice.transcribe` | `{mediaType:"audio/wav",data,durationMs?}` | 注入端口 `VoiceAdapter.transcribe(Uint8Array)` | `{text,language?}`；无适配器 `voice_unavailable`；WAV PCM16/单声道/16kHz/≤60s 校验；音频仅内存流转、不落盘/日志/审计 |

- **投影**（`src/project.ts`）：白名单 `user/message`（仅 `source.kind==="user"`）、`assistant/message`、`turn/end`；其余丢弃。message 项 `{type:"message",seq,role,time,text,requestId?,truncated?,interrupted?,attachments?,images?}`（`requestId` 仅在 16B b64url 时保留；`interrupted` 取 assistant `data.interrupted === true` 直通；图片只给 ref/meta 不含 base64；**user/assistant 文本均按协议投影上限 16KiB 做 UTF-8 安全截断并置 `truncated:true`**，因为 `session.prompt` 允许 32KiB 用户文本而投影 schema 上限为 16KiB）；turn_end 项 `{type:"turn_end",seq,turn,reason}`，reason 仅 `completed|failed|cancelled|interrupted`（Host `completed→completed`、`aborted→cancelled`、`interrupted/forked→interrupted`、`error/blocked/max-tokens/unknown→failed`）。
- **0.2.1 兼容策略**：0.2.0 APP 的结果校验为严格键集（`SessionSummary` 仅允许 `sessionId,title,updatedAt,running,agentAvailable,archived`），因此 `workspace*` 字段只在请求显式带 `workspaceScope` 时下发；旧 APP 不传该参数，请求/结果形状完全不变。旧游标（无 `s`）等价于 `scope=all`；切换 scope 后复用游标返回 `invalid_argument`。手机端 Workspace 归属以 `workspaceRegistry.list()` 的 `sessionIds` 为准（无归属则不下发 workspace 字段）；`isPhoneWorkspace` 以 `<cwd>/DshMobile/phone-sessions` 的 canonical path 为主，并把 title 恰为 `手机端` 的既有记录也视为手机端（与 ensure 的“同名复用”一致）。`session.create` 在无 `workspaceRegistry`/ensure 失败时返回 `internal`（不影响 PC 自建会话），成功时只传 `workspaceId`。
- **错误码**：分派器保留 `invalid_argument/not_found/conflict/too_large/rate_limited/timeout/voice_unavailable/version_unsupported/internal` 等；线缆层 `message` 强制取协议目录，`retryable` 除 `conflict` 外强制取目录默认（`conflict` 允许按实例为 true：Host `session/agent-busy`/`session/writer-held` 与单会话在途 prompt）；`retryAfterMs` 在存在且为合法正整数（1..24h）时透传到线缆 error 对象。Host RemoteError 映射同 P1（`session/not-found`→`not_found`、`session/agent-busy`/`session/writer-held`→`conflict, retryable:true`、`session/wait-timeout`→`timeout` 等）。
- **幂等/限流/审计/配置**：内存 `Map<(deviceId,requestId)>`（create 300s、prompt 24h，共享 namespace，失败删除，上限 10000）；设备令牌桶默认 60/min、突发 10（`retryAfterMs`）；审计 JSONL 字段固定 `ts,event,deviceId(哈希),sessionId(哈希),requestId,action,result,bytes,durationMs`，不记正文/图片/音频/token，轮转 `<file>.1`。配置：`devicesFile/hostKeyFile/adminTokenFile/pairingMaxAttempts/bridgeCommandTtlMs/maxTransportFrames/maxTransportBodyBytes/attachmentScanMaxPages/voice`（`attachmentScanMaxSessions` 已随跨会话扫描移除；默认见 `src/config.ts`）。

## 本机语音转写（B-14 / SenseVoice 适配器）

- **实现**：`src/voice/sensevoice.ts` 的 `SpeechServiceVoiceAdapter` 实现 `VoiceAdapter`。网关在 `registerGateway()` 中按配置构造它并作为 `voice` 注入 dispatcher；每次请求通过 `ctx.get('speechToText')` 懒取 DSH 语音 Bundle 的 Cordis 服务（无需把语音包加入 `inject`，插件加载顺序无关）。服务/Provider 未就绪时返回 `voice_unavailable`。
- **只走本机**：只接受精确 `providerId`（默认 `sensevoice-local`）且 `info.location === 'host-local'` 的 Provider；`resolve({audio, providerId, language})` 显式钉死 provider，不落到组合默认 Provider（默认 Provider 可能是云端），不调用 `prepare()`、不触发模型下载、不调用任何在线识别。
- **配置**（`GatewayConfig.voice`，均可选）：`enabled`（默认 `true`；`false` 强制 `voice_unavailable`）、`providerId`（默认 `sensevoice-local`）、`language`（默认 `auto`，SenseVoice 支持 `auto|zh|en|yue|ja|ko`）、`timeoutMs`（默认 `120000`，上限 `300000`）。显式注入的 `config.voiceAdapter` / `DispatcherDeps.voice` 仍优先。模型路径不归网关配置：由语音 Bundle 的 `speech-to-text-sensevoice` 条目 `dataRoot/modelDirectory/vadModelPath` 管理（默认 `dshHomePath('speech-to-text','sensevoice')`，int8 模型 `models/sensevoice-onnx/model.int8.onnx`、`tokens.txt` 与 `models/silero/silero_vad.onnx`）。
- **错误语义**：Bundle 未启用/未加载、服务缺失、Provider 缺失或非 `host-local`、模型未准备、Provider 抛错 → `voice_unavailable`（`retryable:false`，消息固定不含原始错误）；单次转写超过 `voice.timeoutMs` → `timeout`（`retryable:true`），同时 `AbortSignal` 传给适配器中断 Provider 请求并清理；客户端超时/取消后迟到的结果/异常被忽略，不产生未处理拒绝。返回文本 >32KiB 仍为 `too_large`。
- **内存流转**：音频仅以调用方传入的 `Uint8Array` 在内存中传递，不写盘、不落日志、不写审计正文；转写文本只存在于业务响应。适配器内部不记录任何音频/文本。
- **测试**：`test/p5-voice.test.ts` 用与真实 `speechToText` 服务同形的 `SpeechToTextService`/`SpeechProvider` fake（`satisfies`）覆盖：启用成功返回 `{text}`、可选 `language` 透传、服务缺失/Provider 缺失/云 Provider/抛错 → `voice_unavailable`、超时中止信号并返回 `timeout`、取消前后拒绝、配置默认/非法回退、审计不含音频与转写文本。
- **真实隔离 Host 实测（2026-12-18）**：隔离 `DSH_HOME`/profile 启用安装包内语音 Bundle，`speechToText.listProviders()` 出现 `sensevoice-local`（`host-local`），`prepare()` 未由网关调用；模型三件校验后置于隔离目录（`model.int8.onnx`/`tokens.txt` 来自 XiaoJingYuVoice 且哈希一致；`silero_vad.onnx` 固定 commit 下载并 hash 对齐 DSH pin）。4.695s 中文 WAV 识别为 **「今天天气很好，我们一起去公园散步。」**，与 ground truth 逐字一致；隔离日志/审计/目录无音频/文本。**生产启用（语音 Bundle+网关+模型+重启）仍待人工批准**；详见 `DshMobile/docs/SenseVoice适配说明.md` §8 与 `DshMobile/probe/run/p6-voice-real/evidence/last-run.json`。

## 本机语音能力事实（只读安装包，2026-12-18）

- 安装包内 `@deepseek-ai/dsh-experimental-voice-input-bundle`（0.2.2-rc.5）的 `cordis.patch.yml` 插入四个条目：`speech-to-text`（默认 Provider `sensevoice-local`）、`speech-to-text-sensevoice`（`dataRoot: dshHomePath('speech-to-text','sensevoice')`）、`api-speech-to-text`、`ui-voice-input`；该 Bundle 默认禁用，生产 profile（`%DSH_HOME%\\profiles\\desktop\\package.json` 的 `dsh.profile.bundles` 无此包，`cordis.patch.yml` 无语音条目）未启用。
- 可复用面：`@deepseek-ai/dsh-experimental-speech-to-text/src/index.ts` 导出的 Cordis 服务 `speechToText`（`register/listProviders/snapshot/resolve/transcribe`）；Provider `sensevoice-local` 在 `dsh-experimental-speech-to-text-sensevoice/src/index.ts` 注册，支持语言 `auto/zh/en/yue/ja/ko`。`sherpa-onnx-node@1.13.8` 及 Windows 原生运行库（`sherpa-onnx-win-x64/*.node|*.dll`）随安装包存在，Node v24.22.2 下 `require('sherpa-onnx-node')` 加载成功。模型缓存默认路径 `%DSH_HOME%\\speech-to-text\\sensevoice` 不存在。

## 验证（命令原文 + exit code）

工作目录：网关包根目录。

```powershell
npm run typecheck   # tsc -p tsconfig.json --noEmit                  exit 0
npm test            # tsc -p tsconfig.test.json && node --test ...  exit 0（67/67，含 0.2.1 增量 9 项、P5 语音 6 项与跨包契约测试）
npm run build       # tsc -p tsconfig.build.json                     exit 0
```

> 前置：`test/contract.test.mjs` 会导入配套协议包的构建产物（`dist/index.js`），运行网关 `npm test` 前须先构建协议包（`tsc -p <protocol-package>/tsconfig.build.json`）；网关运行时仍不 import 该包。

测试覆盖（67 项，含 0.2.1 增量：workspaceScope/workspace 字段与游标绑定、手机端 Workspace ensure/复用/并发/失败、`session.archive` 可见性/错误映射/无副作用/审计；另含 D/E/F：不可读过滤、归档模式与能力降级、标题 query、分页/游标绑定）：P0 路由/鉴权/探针 6 项；P1 分派器新契约 15 项（原 20 项内 14 项按新契约更新，另 6 项 P0 保持不变；P3 联调新增 1 项：>16KiB 用户消息投影截断后 history 仍可读）；P5 语音适配器 6 项（`test/p5-voice.test.ts`：同形 `speechToText` fake、成功/不可用/云 Provider/超时/取消/配置回退）；E2E 单元 14 项（`vectors/v1.json` 逐项复算、信封/信道往返、篡改/重放/错 kid/错 key/错收件人、1 小时 rekey、消息 ID 去重、配对过期/重复/尝试上限/未知/PIN 不可用、吊销/错设备名/错公钥握手失败、设备/主机身份持久化、桥接队列）；集成 1 项（protocol 包客户端 → HTTP `/transport`：QR 配对→device.register→重连握手→加密 `session.list/create/prompt/await/history/attachments.get`，含重放/篡改/错 kid/未知设备/吊销/`gateway_restarted`/非法 ctrl 与“外层信封不含 sessionId/method/正文/token”断言）；**跨包契约测试 1 项**（`test/contract.test.mjs`：用 protocol 包真实 schema/校验函数校验网关实际线缆输出——错误对象（conflict retryable:true、rate_limited retryAfterMs）、history/await 结果、投影项（interrupted）、attachments.get 参数/结果、控制帧，并断言 method 白名单两侧一致）。

- 固定向量：测试优先加载协议包固定向量 `vectors/v1.json`（SHA-256 `A4F8C2AB25F7BCD2C6800CF4985193E579D527F2DADEE056E7919A697036B9FF`，P2b 修订后重新生成仍一致），并与 `test/fixtures/v1.json` 比对；fixture 不进入 npm `files`。
- 真实 Host 隔离回归（探针脚本位于宿主仓库探针目录，隔离 profile 名 `mobile-gateway-test-p2b`，新增隔离 state 下的 `devicesFile/hostKeyFile/adminTokenFile/auditFile`，未改原探针脚本）：

```powershell
# 工作目录：宿主仓库根目录
node <probe-dir>\scripts\run-gateway-probe.mjs   # exit 0
```

结果：`passed:true`，`failedChecks:[]`；P0 检查（health 401/200、probe list/create/prompt/events）全绿；P2 实测 `p2Pairing/p2DeviceRegister/p2SessionList/p2OuterOpaque` 全 true（经隔离 Host 的真实 `sessionController.list` 返回加密 `session.list` 结果）；`leftoverProbeHosts:[]`；生产 Host（PID）前后快照一致；证据为探针输出的 JSON（不随 npm 包发布）。

## 本地全链路联调（P3，2026-12-18）

- 工作目录（宿主仓库根目录）：`node <e2e-dir>\run-e2e.mjs`（先按 e2e 目录说明构建 protocol/relay/bridge/gateway）；全部走 `127.0.0.1` 回环的隔离 DSH Host + 真实 relay(SQLite) + 真实 bridge + protocol 客户端手机模拟器。
- 结果：PASS（14 步、无失败项）；证据由 e2e harness 输出到宿主仓库（不随 npm 包发布）。本轮联调修复：`projectUser` 对 >16KiB 用户文本按投影 schema 上限截断并置 `truncated:true`（修复前 32KiB 合法 prompt 会让后续 `session.history` 返回 `internal`）；bridge 队列默认预算 8MiB→16MiB（见 bridge README）。

## 排除了什么 / 依据

| 排除项 | 依据 |
|---|---|
| 运行时 import 配套协议包 | 网关是独立 npm 包、零运行时依赖；`src/e2e/keys.ts` 等按协议规范重新实现，测试仅用 protocol 包做向量/客户端对照 |
| 修改 protocol 包密码学规范/向量 | P2b 只修订 schema/类型/校验/文档/测试；`vectors/v1.json` 重新生成前后 SHA-256 一致，未改 X25519/HKDF/AES-GCM/配对/重连任何密码学规则 |
| 网关运行时 import protocol 包 | 仍为独立 npm 包、零运行时依赖；仅测试（`test/contract.test.mjs`、`integration.test.ts` 动态导入 dist）在测试期对照真实 protocol schema |
| 短口令 PAKE（SPAKE2+ P-256） | 已实现（v2）：`src/e2e/pake.ts` + `PairingHost` PAKE 状态机 + `/manage/pairing/pin`；无独立审计依赖风险与 ArkTS 端落地见 C 文档；无哈希回退 |
| P-256 / HUKS 探测 | 本轮固定 X25519 套件并在握手声明；P-256 与 HUKS 兼容性待真机探测（缺口） |
| 明文业务 HTTP 路由 / 绕过 E2E | 分派器只在 `/transport` 解密后调用；`POST /session.prompt` 仍 404 |
| 手机侧管理接口 | 管理路由要求 adminToken（仅本机当前用户文件可读）+ 回环，手机只经中继/桥接访问 `/transport` |
| 桥接控制命令持久化 | §8.1：内存队列、短时重试、不落盘；仅设备记录/主机身份持久化 |
| 中继/桥接 WSS、真实网络联调 | 属其他子代理并行范围；本轮只实现插件侧 HTTP 接口与隔离 Host 回归 |
| 完整图片像素解码/压缩 | 仅协议级 base64/magic/格式头尺寸校验（与 P1 一致，零外部依赖） |
| 真实手机/ArkTS/HUKS 运行 | 本轮用 protocol 包客户端在 Node 中模拟手机并跑隔离 Host；真机待后续 |
| 改动生产 profile/Host/安装包 | 未执行；探针使用隔离 `DSH_HOME`/随机端口/独立 profile，生产 Host pid 前后一致 |

## 缺口 / 风险 / 下一步（relay/bridge 联调）

1. **relay/bridge 接口约定**：`/transport` 请求 `{frames:[...]}`、响应 `{v:1,frames,errors}`；重连由**设备**在 `device.welcome` 后发 `ctrl device_connected` 触发 `host_hello`，断线由设备发 `ctrl device_disconnected`；桥接不生成 ctrl，只透明转发（并对无路由主机帧做 `bridge.route` 包装）；桥接拉取 `/bridge/commands` 后需按 `{seqs:[...]}` ack；`pair.offer` 只上报 `pairingId/relay/exp/hostPub/hostFp`，中继按 `pairingId` 接入 `/v1/ws/pair`；配对 finish 与业务响应均为外层 `t:"e2e"` 信封对象。需 relay/bridge 子代理按此实现并做真实联调。
2. **无真实中继联调**：本轮未连公网/gz 中继、未验 WSS 心跳/重连/队列，仅隔离 Host HTTP + 进程内手机。
3. **v2 短口令 PAKE 已在 Node 侧实现**：需要新 APP 支持 SPAKE2+ P-256 与扫码/口令输入；旧 APP 仍走 v1 二维码/粘贴邀请。
4. **P-256 / HUKS**：未探测；若 HUKS 不支持 X25519 需按方案 §4.2 增加 P-256 套件并重跑向量（需 protocol 包先扩展）。
5. **`attachments.get` 已带 `sessionId`**：P2b 后协议要求 `sessionId`，网关只在该会话内扫描助手消息（可配 `attachmentScanMaxPages`，默认 40 页）并调用 `attachment({sessionId,attachment})`；跨会话扫描与 `attachmentScanMaxSessions` 已移除。
6. **协议形状差异已解决**：`interrupted` 直通、turn_end 四类归一化映射写入规范并测试、history 分页 `{items,hasMore,nextCursor}`、await `state` 文档化为不透明并补 `truncated`、error 补 `retryAfterMs` 且 `conflict.retryable` 可实例覆写、空 prompt 两端一致拒绝、ctrl 控制帧协议化并严格校验。跨包契约测试持续校验。
7. **Windows ACL**：主机身份/设备/admin token 文件使用 POSIX 0600（Windows 仅继承用户目录 ACL），正式启用前建议用 `icacls` 收紧目录；`adminTokenFile` 是当前用户可读文件，拥有当前用户会话的本地进程即可调用管理接口（符合“回环+当前用户”模型，但不等同于 OS 级用户隔离）。
8. **主机侧本机确认与确认顺序（0.2.5 起支持无序确认）**：默认（`requireLocalSasConfirm` 缺省/false）保持无交互桥接流程；门启用 offer（配对工具默认启用）默认仍需 PC/手机双确认，但**先后不限**（手机先确认只置 `phoneConfirmed` 并等待；PC/手机双方确认后才 finish）；旧手机（无 `confirmOrder`）仍按 A1 旧门禁先 PC 后手机，新卡片/工具会提示；SAS 不一致使 offer 失效需重新生成；手机确认窗口 180s、卡片 ticket 120s（均不超过邀请 TTL 300s）。`pair.poll` 仅只读保活/状态/能力探测，finish 只由 proof 绑定的 `device_confirm` 重试交付，不挂长 HTTP。SAS 仅存内存，终态清除；ticket/sessionToken/cardToken 仅内存、一次性/短期有效。
9. **rekey 接收端不检查年龄**：与协议一致，1 小时/2^31 帧仅发送侧强制；超限时返回 `unauthenticated/rekey_required` 并删除会话，设备需重握手。
10. **命令队列为内存**：插件重启后未 ack 的 `pair.offer`/`device.register`/`device.revoke` 丢失；设备记录仍在磁盘，重启后不会自动重发 `device.register`（若中继丢失登记需重新配对或后续增加重同步）。
11. **重复内层 msgId**：10 分钟窗内重复返回加密 `conflict`（不缓存响应）；App 重试应使用新 msgId + 相同业务 `requestId` 以命中幂等。
12. **当前并发状态**：交付时本会话未派生子代理（并发 0/2）。
