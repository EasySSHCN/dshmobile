# DSH 手机配套协议 v1 ↔ 网关对接对齐说明（P2 / P2b 已解决）

日期：2026-12-18（P2b 定案）。权威基准：配套协议包（README + `src/**` + `vectors/v1.json`）与真实 DSH `0.2.2-rc.5` `sessionController` 类型。**状态：对齐清单 11 项已全部定案并在两端落地；protocol 包已按本清单修订（schema/类型/测试/文档），网关已同步适配；跨包契约测试 `test/contract.test.mjs` 与隔离真实 Host 探针均通过。**

## 1. 网关↔协议方法/形状（现状，两端一致）

| 项 | 协议 v1 契约（现网关实发） |
|---|---|
| 方法白名单 | `session.list/create/history/prompt/await/archive`、`voice.transcribe`、`attachments.get`（`session.attachments.read` 已移除；`session.archive` 为 0.2.1 新增） |
| `session.list` | 参数 `{cursor?,archived?,query?,workspaceScope?}`；结果 `{items:[{...,archived?,workspaceId?,workspaceTitle?,workspacePath?}],nextCursor,archiveSupported?}`；`cursor` ≤512 安全字符；标题截断到 256 UTF-8 字节；`archived` 缺省 `all`，`query` ≤128 UTF-8 字节，`workspaceScope` ∈ `all`/`phone`/`pc` 缺省 `all`；`archived`/`archiveSupported` 仅当请求带 `archived` 时下发；`workspace*` 仅当请求带 `workspaceScope` 且会话有 workspace 归属时下发（旧客户端形状不变）；网关先剔除 `origin:"subagent"`/无 `cwd` 的不可读会话，再做 workspace scope、归档与标题过滤、排序、分页；游标绑定归档模式、规范化 query 哈希与 scope（`s` 仅非 `all` 时出现） |
| `session.create` | 参数 `{requestId}`（16B 无填充 base64url，22 字符）；结果 `{sessionId,agentPreset?}`；`(deviceId,requestId)` 5 分钟幂等；0.2.1 起网关先确保手机端 Workspace（title=`手机端`，path=`<config.cwd>/DshMobile/phone-sessions`），再 `create({workspaceId})`（不传 `cwd`） |
| `session.archive` | 参数 `{sessionId,archived?}`（`archived` 缺省 `true`）；结果 `{sessionId,archived:boolean}`；网关校验会话可见性（不存在/无 cwd → `not_found`，`subagent` → `forbidden`），调用 `workspaceRegistry.archiveSession(sessionId)`（不传 `stopActivity`，活跃会话写入前抛 `WorkspaceActiveSessionError` → `conflict`，无副作用）/`unarchiveSession(sessionId)`，并返回 `archivedSessionIds` 中的最新状态；`WorkspaceUnknownSessionError` → `not_found`，registry 缺失/异常 → `internal`；审计只含哈希 id 与结果码 |
| `session.history` | 参数 `{sessionId,beforeSeq?,limit?,includeSource?}`（limit 1..50，缺省 50；0.3.0 新增 `includeSource`，见 §3.1）；结果 `{items,hasMore,nextCursor?}`：按 seq 升序、≤limit 项、不传图片字节；`nextCursor` 为下一页 `beforeSeq`（最旧返回项 seq），无更多为 `null` |
| `session.prompt` | 参数 `{sessionId,requestId,mode:"queue",content:[...]}`；**至少一段非空白文本或一张图片**；文本 ≤32KiB，图片 ≤4 张/单张 ≤4MiB/合计 ≤8MiB；结果 `{accepted:true,requestId,sessionId}` |
| `session.await` | 参数 `{sessionId,afterSeq?,timeoutMs?}`（1..60000）；结果 `{status:"idle"\|"input-required"\|"timeout",state,items,truncated?}`；`state` 为不透明安全字符串；`truncated` 取 Host `output.truncated`（或条目裁剪） |
| `voice.transcribe` | 参数 `{mediaType:"audio/wav",data,durationMs?}`；校验 RIFF/WAVE、PCM(1)、单声道、16kHz、16-bit、≤60s；结果 `{text,language?}` |
| `attachments.get` | 参数 `{sessionId,attachmentRef,maxBytes?}`（**sessionId 必填**）；结果 `{attachmentRef,mediaType,data,size}`；网关仅在该 sessionId 内扫描助手消息引用（`attachmentScanMaxPages` 默认 40 页上限）后调用 `attachment({sessionId,attachment})`；`size`=base64 解码字节数，magic 必须匹配 |
| 投影项 | message `{type,seq,role,time,text,requestId?,source?,truncated?,interrupted?,attachments?,images?}`；`requestId` 仅在 Host rpcId 为 16B base64url 时保留；`source` 仅用户消息、仅当请求带 `includeSource` 时下发（见 §3.1）；`interrupted` 取 assistant `data.interrupted === true` 直通；attachments/images 上限 4；单图 size >4MiB 时省略 size；turn_end reason 仅 `completed/failed/cancelled/interrupted` |
| 错误对象 | `{code,message,retryable,retryAfterMs?}`；`message` 取协议固定目录；`retryable` 除 `conflict` 外取目录默认；`conflict` 允许按实例为 true（`session/agent-busy`/`writer-held`/在途 prompt）；`retryAfterMs` 为合法正整数（1..24h）时透传 |
| 响应封装 | E2E 传输层包装为协议内层 `{v:1,id,kind:"res",ok,result\|error,ts}`；错误 `message` 强制取协议固定目录 |

真实 DSH API 侧事实不变：`wait({sessionId,timeoutMs?,afterSeq?,maxMessages?})`、`events(request,signal)`（返回 `{cursor,records,hasMore}`；`hasMore` 表示更早事件存在；不用弃用的 `page`）、`list` 忽略 cursor 由插件分页、标题取 `projections.values.title`、`attachment({sessionId,attachment})` 不校验归属由插件扫描助手消息。

## 2. 对齐清单逐项结论（11 项）

| # | 项 | 结论 | 依据/落点 |
|---|---|---|---|
| 1 | `attachments.get` 缺 `sessionId` | **已改（protocol）＋已改（gateway）** | 真实 `attachment({sessionId,attachment})` 必需 `sessionId`。protocol `AttachmentsGetParams`/schema 要求 `sessionId` 必填；网关删除跨会话 `list()` 扫描与 `attachmentScanMaxSessions`，仅在指定会话内按 `attachmentScanMaxPages`（默认 40，可配）分页扫描助手消息 ref，再以 `{sessionId,attachment}` 调用 Host。 |
| 2 | `ProjectedMessage` 缺 `interrupted` | **已改（protocol）＋已改（gateway）** | 方案 §5.4 要求保留 assistant `interrupted`。protocol 增加 `interrupted?: boolean`（schema 校验）；网关 `projectAssistant` 直通 Host `assistant/message.data.interrupted === true`。 |
| 3 | `turn_end.reason` 枚举 | **不改枚举（保持四类）＋规范化映射与测试** | 方案 §5.4 只要求归一化四类。映射规则写入 protocol README：`completed→completed`、`aborted→cancelled`、`interrupted/forked→interrupted`、`error/blocked/max-tokens/unknown（及其它）→failed`；网关 `project.ts` 已实现，测试覆盖各原因（含 `error/blocked/max-tokens/unknown` → `failed`）。 |
| 4 | `session.history` 无分页 | **已改（protocol）＋已改（gateway）** | 请求改为 `{sessionId,beforeSeq?,limit?}`（limit 1..50，移除 `throughSeq/maxMessages/cursor`）；响应改为 `{items,hasMore,nextCursor?}`。网关用真实 `events` 的 `beforeSeq/maxMessages` 与返回 `hasMore` 实现：记录按 seq 升序、投影后最多 `limit` 项、超出保留最新（`hasMore=true`）；`nextCursor` 为下一页 `beforeSeq`（当前最旧返回项 seq，无更多为 `null`）；不传图片字节。 |
| 5 | `session.await` 的 `state` 语义与 `truncated` | **不改结构（state 保持不透明字符串）＋protocol 文档化＋补 `truncated`** | protocol README 明确 `state` 为不透明安全字符串（`[A-Za-z0-9_.:-]{1,128}`），客户端不得解析；网关当前编码 `c:<cursor>.a:<0\|1>.r:<0\|1>.p:<pendingCount>` 仅作实现注记。结果增加 `truncated?: boolean`；网关返回 Host `output.truncated`（或条目裁剪）值，schema/测试同步。 |
| 6 | 错误对象缺 `retryAfterMs`、`retryable` 被固定 | **已改（protocol）＋已改（gateway）** | protocol `WireError`/schema 增加可选 `retryAfterMs`（正整数，1..24h）；`conflict` 默认 `retryable:false` 但允许实例覆写（`WIRE_ERROR_RETRYABLE_OVERRIDABLE = ["conflict"]`），其它错误码仍强制目录值。网关线缆层仅在 `retryAfterMs` 存在且合法时透传；`session/agent-busy`/`writer-held`（及在途 prompt）映射为 `conflict,retryable:true`，并有单测/契约测试覆盖；`rate_limited` 带 `retryAfterMs` 有契约测试覆盖。 |
| 7 | 空 prompt 语义 | **已改（protocol）** | protocol schema `validatePromptContent` 要求至少一段非空白文本（`trim().length>0`）或一张图片，否则 `schema_invalid`（线缆 `invalid_argument`），与网关一致；测试覆盖空串/全空白/仅脚本空白/仅图片/空白+图片。 |
| 8 | `session.list` 标题上限 | **不改协议（保留 ≤256 UTF-8 字节）** | 网关按协议上限对 Host 标题做 UTF-8 安全截断（`truncateUtf8`，不拆码点）；标题缺失仍回退短 ID。截断为契约限制，写入网关 README。 |
| 9 | 重连触发（设备上下线控制帧） | **已定义（protocol 文档/校验）＋网关严格对齐** | protocol 新增类型/校验 `validateControlFrame` 与 README §3.9「桥接→网关控制面帧」：`{v:1,t:"ctrl",step:"device_connected"\|"device_disconnected",deviceId}`（deviceId 16B base64url，严格键集）。`device_connected` 触发主机 `host_hello`，`device_disconnected` 清理会话/待握手；网关 `processControlFrame` 用同一规则校验并补测试。 |
| 10 | `PairingHost.confirmSas` | **协议线缆兼容；默认自动确认 + 可选本机确认门（0.2.4）+ 无序确认（0.2.5）** | 门启用 offer 在 `host_hello` 后追加可选 `confirm_policy`；手机可在 `device_confirm` 带 `confirmOrder:"any"` 先确认，网关返回 `confirm_status` 等待态，双方确认后才 `finish`；`pair.poll` 只读保活/状态（重发 policy），`pair.cancel` 用 deviceProof 取消；旧手机（无 flag）仍按旧门禁先 PC 后手机；`finish` 仍只由 proof 绑定确认交付。协议密码学/向量不变。SAS 仅存内存并在终态清除。 |
| 11 | `requestId` 形状 | **不改协议；规范写明** | protocol README §3.2 写明 Host `user/message.source.rpcId` 仅在符合 16B 无填充 base64url（22 字符）时才投影为 `requestId`，其它形状（如 UUID）省略；网关 `project.ts` 现状保留并已有测试。 |

### 密码学向量

本轮仅改 schema/类型/测试/文档，不改 X25519/HKDF/AES-GCM/配对/重连密码学规范。重新生成协议包 `vectors/v1.json` 前后 SHA-256 一致：`A4F8C2AB25F7BCD2C6800CF4985193E579D527F2DADEE056E7919A697036B9FF`。

## 3. 跨包一致性测试与回归

- 契约测试：`test/contract.test.mjs`（`npm test` 一并运行；网关运行时仍不 import protocol 包）。通过 HTTP `/transport` 走真实配对→重连，再用 protocol 包真实 schema/校验函数校验网关实际产出的：错误对象（`conflict retryable:true`、`rate_limited retryAfterMs`）、history 分页结果、await 结果（`truncated`）、投影项（`interrupted`）、`attachments.get` 参数/结果、控制帧；并断言 `dispatcher.methods` 与 protocol `BUSINESS_METHODS` 完全一致。
- 网关命令（工作目录：网关包根目录）：`npm run typecheck`、`npm test`（67/67）、`npm run build` 均 exit 0（0.2.1 增量）。
- protocol 命令（工作目录：协议包目录，借用网关 devDependencies 与 `--typeRoots`）：typecheck/build/test（75/75）exit 0；vectors 未改（新增可选字段不涉及密码学向量）。
- 隔离真实 Host 探针：`node <probe-dir>\scripts\run-gateway-probe.mjs` exit 0，`passed:true`、`failedChecks:[]`、`leftoverProbeHosts:[]`、生产 Host（PID）前后一致；证据为探针输出的 JSON（不随 npm 包发布）。

### 下一版 D/E/F 增量（2026-12-19，向后兼容）

- `session.list` 请求：`archived?: "all"|"active"|"archived"|"none"`（缺省 `all`，旧客户端行为不变）、`query?: string`（UTF-8 ≤128B、不含 NUL，trim + NFKC + 小写后标题子串；中文原样）。
- `session.list` 结果：仅当请求带 `archived` 时下发每项 `archived: boolean` 与顶层 `archiveSupported: boolean`；`workspaceRegistry` 缺失/异常时 `archiveSupported:false`、各项 `archived:false`、`archived:"archived"` 返回空集、`archived:"none"` 返回空集且不调用 Host。
- 可读性过滤：`origin !== "subagent" && cwd !== undefined`，在排序/分页/搜索/归档过滤之前；`session.history` 不做归档门控（归档会话历史可读）。
- 游标：`base64url({v:1,t:"list",o,a?,q?})`；`a` 仅非 `all` 时出现，`q` 为规范化 query 的 SHA-256（无 query 省略）；解码时校验与当前请求一致，不一致返回 `invalid_argument`。旧游标（无 `a/q`）在默认过滤下继续有效。
- 取消归档能力：注册时从 `ctx.get('workspaceRegistry').archivedSessionIds` 读取（可选服务，懒读取，不扩展 `inject`）。
- 本轮验证（2026-12-19）：网关 `npm run typecheck` exit 0、`npm test` **50/50**；protocol test **61/61**、build exit 0（借用网关 devDependencies 与 `--typeRoots`）；APP host tests **384/384**（`node DshMobile\apps\harmony\test\run-host-tests.mjs`）。本轮未重启/未发布。

### 0.2.1 增量（2026-12-19，向后兼容）

- `session.list` 请求新增 `workspaceScope?: "all"|"phone"|"pc"`（缺省 `all`）；`phone` = 手机端 workspace（title `手机端` / canonical path `<config.cwd>/DshMobile/phone-sessions`，按 `workspaceRegistry.list()` 的 `sessionIds` 归属），`pc` = 非 phone（含无归属）。过滤在分页前；游标 `base64url({v:1,t:"list",o,a?,q?,s?})`，`s` 仅非 `all` 时出现，与当前 scope 不一致返回 `invalid_argument`；旧游标（无 `s`）等价 `all`。
- `session.list` 结果在请求显式带 `workspaceScope` 时，对有归属的会话追加 `workspaceId`（≤128 安全字符）、`workspaceTitle`（≤256 UTF-8B，截断）、`workspacePath`（≤1024 UTF-8B、不含 NUL）；无归属/registry 不可用/超限则省略。0.2.0 APP 严格键集只在无 `workspaceScope` 的旧请求下保持旧形状。
- `session.create`：首次调用懒 ensure 手机端 Workspace（目录 `mkdir -p`；优先复用同 canonical path，其次复用 title=`手机端`，否则 `create(path, title)`；每网关实例缓存一个 Promise，失败不缓存）；成功后 `sessionController.create({workspaceId})`，不传 `cwd`。`workspaceRegistry` 缺失/ensure 失败返回 `internal`，不影响 PC 会话。
- `session.archive`：新业务方法。`{sessionId,archived?}` → `{sessionId,archived}`；调用 `workspaceRegistry.archiveSession/unarchiveSession`，不传 `stopActivity`（不停止会话，活跃时 DSH 写入前拒绝）；错误映射见上表；审计沿用固定字段（`action:"session.archive"`，`sessionId` 哈希，result=ok/错误码）。
- 本轮验证（2026-12-19）：网关 `npm run typecheck` exit 0、`npm test` **67/67**（基线 58，+9）、`npm run build` exit 0；protocol test **75/75**（基线 73，+2）、typecheck/build exit 0（借用网关 devDependencies 与 `--typeRoots`）。本轮未重启/未发布。

## 3.1 消息来源标记增量（0.3.0，2027-01-01，向后兼容）

- `session.history` 请求新增可选 `includeSource?: true \| "1"`（workspaceScope 先例的 opt-in 口径）：接受布尔 `true` 或字符串 `"1"`（线缆层统一归一化为 `true`），其余任何值（含 `false` 在线缆层、数字/其它字符串）fail-closed 拒绝（E2E 层 `schema_invalid` → 线缆 `invalid_argument`；dispatcher 直连层同规则）。
- **仅当请求显式带 `includeSource` 时**，投影的用户消息项追加 `source: "phone" \| "pc"`；不带参的请求（旧 0.4.3 APP 严格键集）响应形状逐字节不变——用户/助手/turn_end 项都绝不含 `source`。
- `source` 判定规则：该用户消息的 Host `data.source.rpcId` 投影为 `requestId`（16B base64url 形状）后命中 sourceMap（requestId→deviceId，仅由手机链路 dispatcher.handlePrompt 写入并持久化）→ `phone`；未命中、无 rpcId 或 rpcId 非 16B 形状（合成注入/外部客户端）→ `pc`。**不做 DeviceStore 反查**：sourceMap 命中即手机来源（构造性证明），标签只是粗粒度 phone\|pc。
- `source` 只出现在 `role:"user"` 的 message 项上；assistant/turn_end 项永远不带（线缆层校验 `source_user_only`/enum fail-closed）。`session.await`/`session.events` 推送路径不解析该参数，其条目不受影响（旧形状）。
- 兼容性矩阵：旧 APP + 新网关（不带参）= 旧形状 ✓；0.4.4 APP + 新网关（带参）= 用户项带 `source` ✓；旧网关 + 0.4.4 APP = 网关 `assertAllowedKeys`/E2E 白名单拒收 `includeSource`（`invalid_argument`/`schema_invalid`），APP 需按版本探测降级为不带参（APP 侧职责，0.4.4 批次处理）。

## 3.2 workspace v3 path 解析恢复（0.3.0 内增量，2027-01-01，向后兼容）

- **背景**：Host `dsh-workspace` 0.4.0-rc.2 工作区记录 v3 删除 `path` 字段，主目录改由 `defaultEnvironmentId → environments.mainDirectory()` 派生（权威注册表 `registry.environments`，dsh-workspace `lib/index.js:386` → `mainDirectoryOf` `lib/index.js:303`；PC Web UI feed 的 `workspaceView` 同源投影，dsh-api-workspace-controller `lib/index.js:20-30`）。0.2.9 rev3 只做了 title-only 降级，导致 `session.list` wire 行 **从不携带 workspaceId/Title/Path**（旧下发条件要求非空 `workspace.path`）→ 手机 APP 会话全部落「未分组」。
- **修复口径**（会话→workspace 归属照旧以 `workspaceRegistry.list()` 各项 `sessionIds` 为准；v3 实体 `sessionIds` getter 只依赖 header 索引，不依赖 path，手机 `create({workspaceId})` 即 attach，映射不受 v3 影响）：
  1. 网关在构建 workspace 快照时经 `registry.environments.mainDirectory(defaultEnvironmentId)` 解析真实主目录（同步读取；字段缺失/store 不可达/抛错/非字符串一律降级为空，**不伪造路径**）；0.2.x 直接带 `path` 的视图仍优先使用原字段。
  2. `isPhoneWorkspace` 与 `ensurePhoneWorkspace` 的路径复用恢复精确判定：优先 canonical path 比较（解析值），title=`手机端` 规则保持不变（与 ensure 同名复用一致）。
  3. wire 下发规则放宽：请求显式带 `workspaceScope` 且会话有 workspace 归属时，**只要 workspaceId 合法即下发 `workspaceId` + `workspaceTitle`**（title 照旧 ≤256 UTF-8B 截断）；`workspacePath` 仅在解析出真实路径时下发（≤1024 UTF-8B、不含 NUL）。无归属/registry 不可用/超限仍整体省略。
- **兼容性**：三个 workspace* 字段在 protocol schema（`packages/protocol` `validateSessionSummary`）与两端 APP（Harmony `Protocol.ets`、Android 同构）中各自独立可选，`workspaceId+Title` 无 `Path` 形状合法；旧 APP（不带 `workspaceScope`）形状逐字节不变；未带路径时 APP 分组退化为 id/title key（与 0.2.1 语义一致）。
- **验证**：单测覆盖 v3 无 path（id+Title 下发、Path 省略）、v3 经 environments 解析（Path 恢复 + 改名手机端组按 path 判定）、environments 抛错降级、reader 提取/解析 helper 边界、ensure 路径复用（无 reader 回退 title/create）。

## 3.3 会话列表最后活动时间增量（0.3.0，2027-01-01，向后兼容）

- **背景/口径裁定（基线缺陷：列表「最后活动」与详情最新消息时间不一致）**：Host `updatedAt = max(header.createdAt, sessionListMetadata.lastPromptAt)`（dsh-api-session-controller `src/list.ts:279-281`），而 `lastPromptAt` 只折叠人工 `user/message`（dsh-session-query `src/list-metadata.ts:19-21`），**不含 assistant 消息时间**；详情页消息时间取消息事件 `event.time`。当会话最新一条是助手回复（时间晚于触发它的 prompt）时列表显示偏早。裁定：列表时间以「该会话最新消息」为准。
- **修复形状**：`session.list` 请求新增可选 `lastMessageAt?: true \| "1"`（`includeSource` 同款 fail-closed opt-in 口径：布尔 `true` 或字符串 `"1"`，其余值一律 `invalid_argument`）。**仅当请求显式带参时**，行对象可追加 `lastMessageAt?: number`（epoch ms）= 该会话最新可投影消息（人工 user/message 或非空 assistant/message）的 `event.time`，取值经网关同源投影 `projectEvents` 计算（与 `session.history` 详情口径逐字段一致，空文本助手消息/合成注入不计入）。
- **取值实现**：按会话从日志尾读消息对齐窗口（Host `events` `maxMessages=4`，窗口内无投影消息且有更早事件时以窗口最旧 `seq` 为 `beforeSeq` 最多回翻 3 页），单页扫描有软时间预算（2.5s/页请求）；扫描未命中（空白会话/窗口内只有合成或空消息）或单行读失败（列表与扫描间会话被删）→ 该行省略字段（APP 回退 `updatedAt`），绝不使整个列表失败。排序/分页口径不变（仍按 `summary.updatedAt`）。
- **兼容性矩阵**：旧 APP + 新网关（不带参）= 行形状逐字节不变（`assertExactKeys` 通过）✓；0.4.4 APP + 新网关（带参）= 有消息的行带 `lastMessageAt`，APP 显示优先该字段、缺失回退 `updatedAt` ✓；旧网关 + 0.4.4 APP = 网关白名单拒收该参（`invalid_argument`），APP 单次降级去掉该参重试（其余参数保留），运行期记住不再发送 ✓。P2 通道行（`session.upsert`/StreamSessionSummary）本批不带该字段 → 回退 `updatedAt`（后续批次再对齐）。
- **验证**：网关单测（`test/list-lastmessage.test.ts`）覆盖带参/不带参行形状、assistant 晚于 prompt 时取 assistant 时间、空白/合成消息省略、fail-closed 参数校验、回翻窗口、单行 events 失败降级。

## 4. 网关侧新增的协议外接口（供 relay/bridge 联调）

- `POST /dsh-mobile/v1/transport`（`Authorization: Bearer <bridgeToken>`，仅回环）
  - 请求：`{frames:[Frame, ...]}`；`Frame` 可为对象或 JSON 字符串；单次最多 64 帧，请求体 ≤17MiB。
  - 响应：`{v:1,frames:[...],errors:[{index,code,message,retryable,reason?}]}`，HTTP 200；`code` 为 §5.5 错误码，`reason` 为固定协议失败码（如 `seq_replayed`/`aead_auth_failed`/`kid_mismatch`/`device_unknown`/`device_revoked`/`session_absent`/`rekey_required`）。重建会话前业务帧返回 `gateway_restarted`（`reason:"session_absent"`）。
  - 接受的帧：外层 E2E 信封 `{v:1,t:"e2e",to,seq,kid,n,ct}`（to 仅 `d:<deviceId>`）；配对帧 `{v:1,t:"pair",step:"device_hello"|"device_confirm"}`；握手帧 `{v:1,t:"hs",step:"device_hello"}`；桥接控制帧 `{v:1,t:"ctrl",step:"device_connected"|"device_disconnected",deviceId}`（严格键集）。配对 `finish` 与业务响应以 `t:"e2e"` 信封对象返回。
  - 业务错误对象位于 E2E 密文内层 `res.error`：`{code,message,retryable,retryAfterMs?}`（见 §1）。
- `GET /dsh-mobile/v1/bridge/commands`（bridgeToken）：`{v:1,commands:[{seq,type,...payload,createdAt,expiresAt}]}`；类型 `pair.offer`（`pairingId,relay,exp,hostPub,hostFp`，**不含 offer 秘密**）、`device.register`（`deviceId,relayTokenHash,deviceName`，**不含明文 token**）、`device.revoke`（`deviceId`）。未 ack 前可重复拉取；内存队列 TTL 默认 10 分钟、上限 256 条，不落盘。
- `POST /dsh-mobile/v1/bridge/ack`（bridgeToken）：`{seqs:[...]}` 或 `{seq:n}` → `{v:1,acked:[...],unknown:[...]}`。
- 本机管理（**admin token**，独立于 bridgeToken；仅回环）：`POST /manage/pairing/offer`（body 可 `{relay}`；返回 QR 载荷）、`POST /manage/pairing/pin`（v2 SPAKE2+ 8 位口令邀请：body `{mode?:"pake",replace?,embedCode?}`，返回 `{v:2,qr,qrText,code,expiresAt,pairingId,embedCode}`；非 pake/禁用→400 `pairing_pin_unavailable`；busy→409；冷却→429）、`GET /manage/devices`（不含 token/hash）、`POST /manage/devices/revoke`（`{deviceId}`）。
