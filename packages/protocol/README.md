# @dsh-mobile/protocol —— DshMobile 协议 v1 + E2E 密码层

内部包（`private: true`，不发布 npm）。Node 24 / ESM / TypeScript strict；运行期只用 Node 内置 `node:crypto`，无原生编译依赖、无外部 npm 依赖。

- 日期：2026-12-18
- 验证环境：Node **v24.22.2**，TypeScript **7.1.2**，`@types/node` **26.6.12**
- 方案依据：`docs/dsh-手机配套APP方案-20261218-v2.md` §4（4.1–4.5）、§5（5.2/5.3/5.4/5.5）、§9.1、§9.2、§10.3

## 1. 文件清单

```text
DshMobile/packages/protocol/
  package.json
  tsconfig.json / tsconfig.build.json / tsconfig.test.json
  .gitignore
  README.md
  src/
    constants.ts      协议常量 / 限额 / 错误码 / KDF 字符串 / 算法套件
    types.ts          外层信封、内层消息、参数/结果、握手/配对消息、QR/配对载荷类型
    errors.ts         ProtocolError（固定安全消息）与到 §5.5 错误码的映射
    encoding.ts       base64url/base64 严格编解码、UTF-8、JSON 严格解析、常量时间比较
    keys.ts           X25519、HKDF-SHA256、HMAC-SHA256、连接密钥派生、transcript、relay token 哈希
    schema.ts         严格 schema 校验（外层/内层/params/result/投影/QR/配对载荷）
    envelope.ts       AAD 精确串、外层规范序列化/解析、内层明文序列化/解析
    aead.ts           AES-256-GCM seal/open、NonceSequence、ReplayGuard、SessionChannel
    pairing.ts        身份、设备注册表、v1 QR 配对 + v2 SPAKE2+ 口令配对主机/设备状态机、重连握手
    index.ts          统一导出
  test/
    envelope.test.ts  常量/AAD/信封/内层/params/结果/错误/限额/WAV/图片/QR
    crypto.test.ts    X25519/HKDF/密钥派生/AEAD/nonce/replay/SessionChannel 失败路径
    pairing.test.ts   QR 配对 happy path + 过期/重复/错证明/错秘密/尝试上限
pake.test.ts      v2 邀请 schema、RFC 9383 向量、跨端交叉向量、SPAKE2+ 成功/错口令/锁定/过期/重放/替换
    reconnect.test.ts 重连 happy path + 吊销/未登记/错密钥/指纹/改名/证明/状态机
    vectors.test.ts   vectors/v1.json 逐项复算（含配对与重连固定向量）
  scripts/generate-vectors.mjs
  vectors/v1.json     固定测试向量（跨端可复算）
  dist/ test-dist/    构建/测试产物（.gitignore 忽略，不属发布物）
```

## 2. 已验证命令与结果

工作目录：`<workspace>`（工作区根）。

> 说明：本包未执行 `npm install`；类型检查/构建借用 P0 网关 `dsh-plugins/dsh-mobile-gateway/node_modules` 中已安装的 TypeScript 7.1.2 与 `@types/node`，通过 `--typeRoots` 显式指定。`package.json` 的 `devDependencies` 已声明同版本范围；未来 `pnpm install` 后可直接用本地 `tsc`。  
> 包名注：P0 网关发布包为 **`@dsh-shot/dshmobile-gateway@0.1.0`**；工作区目录仍为 `dsh-plugins/dsh-mobile-gateway`，Cordis 行 id 仍为 `dsh-mobile-gateway`。

```powershell
# 1) 类型检查（src + test，同一批）
& 'dsh-plugins\dsh-mobile-gateway\node_modules\.bin\tsc.cmd' -p 'DshMobile\packages\protocol\tsconfig.json' --noEmit --typeRoots 'dsh-plugins/dsh-mobile-gateway/node_modules/@types'
# exit code 0

# 2) 构建 dist（声明文件 + ESM）
& 'dsh-plugins\dsh-mobile-gateway\node_modules\.bin\tsc.cmd' -p 'DshMobile\packages\protocol\tsconfig.build.json' --typeRoots 'dsh-plugins/dsh-mobile-gateway/node_modules/@types'
# exit code 0

# 3) 重新生成固定向量（由 dist 计算；再生成前后哈希一致）
node 'DshMobile\packages\protocol\scripts\generate-vectors.mjs'
# exit code 0
# vectors/v1.json SHA-256（再生成前后相同）：
# A4F8C2AB25F7BCD2C6800CF4985193E579D527F2DADEE056E7919A697036B9FF

# 4) 构建测试代码
& 'dsh-plugins\dsh-mobile-gateway\node_modules\.bin\tsc.cmd' -p 'DshMobile\packages\protocol\tsconfig.test.json' --typeRoots 'dsh-plugins/dsh-mobile-gateway/node_modules/@types'
# exit code 0

# 5) 行为测试（node --test，59 项）
node --test 'DshMobile/packages/protocol/test-dist/test/*.test.js'
# exit code 0
# tests 59 / pass 59 / fail 0 / cancelled 0 / skipped 0 / duration_ms ~1188
```

> 2026-12-18 P2b 契约对齐修订（attachments.get sessionId、history 分页、await truncated、error retryAfterMs/conflict retryable、interrupted、空 prompt、控制帧）只影响 schema/类型/测试与文档，不影响密码学向量；重新生成 `vectors/v1.json` 前后 SHA-256 均为 `A4F8C2AB25F7BCD2C6800CF4985193E579D527F2DADEE056E7919A697036B9FF`。

附加检查（同批之外也已执行）：`tsc ... --noUnusedLocals --noUnusedParameters` → exit code 0。

测试与类型检查同批执行；没有使用任何伪造门面（本包不依赖 DSH/gateway 接口），测试对象全部是真实导出类型/真实 `node:crypto` 行为；固定向量是 golden 数据，测试逐项从库复算（X25519/HKDF/连接密钥/AEAD/信封/AAD/nonce/配对/重连）。

## 3. 规范补全点（设计稿未指定 → 本包固化）

以下细节手机端（ArkTS）与网关必须逐字节对齐；全部以 `src/constants.ts` 与 `src/pairing.ts` 为准。

### 3.1 外层信封、编码与 AAD（§5.2）

- 外层字段固定 `{v:1,t:"e2e",to,seq,kid,n,ct}`；**规范序列化字段顺序固定为 `v,t,to,seq,kid,n,ct`**，`JSON.stringify` 无空白，UTF-8，总字节 ≤ 16MiB。
- `to` 只能是 `d:<deviceId>` 或 `pair:<pairingId>`；后缀固定为 16 字节随机 ID 的无填充 base64url（22 字符）。`to`/`kid` 禁止 `|`，避免 AAD 串歧义。
- `kid` 字符集 `[A-Za-z0-9_-]{1,64}`；本包生成的连接 `kid = "k_" + base64url(9 字节)`，配对 `kid = "p_" + base64url(9 字节)`。
- `n` = 12 字节 nonce 的**无填充 base64url**（22 字符）；`ct` = AES-256-GCM 的 `ciphertext || tag(16B)` 的无填充 base64url。
- **AAD 精确串**（UTF-8）：`dsh-mobile/v1|e2e|<to>|<seq>|<kid>|<n>`（`seq` 十进制无前导零，`n` 为上述 base64url 字符串）。
- 每个方向 `seq` 从 **1** 开始，每发一帧 +1；接收方严格 `seq > lastAccepted`（不是连续号检查；丢帧后仍可接受更大号，但仍拦截重放/乱序旧号）。`seq` 安全整数上限 `2^53-1`。

### 3.2 内层消息与业务形状（§5.2–§5.4 + §10.3）

- 内层：`{v:1,id,kind:"req"|"res"|"evt",... ,ts}`；`id` = 128 位随机数的无填充 base64url（22 字符）；`ts` = Unix 毫秒整数。
- `req`：`{v,id,kind:"req",method,params,ts}`。`method` 仅白名单：
  `session.list`、`session.create`、`session.history`、`session.prompt`、`session.await`、`voice.transcribe`、`attachments.get`、`session.archive`（§10.3「attachments 读取」的协议方法名由本包定为 `attachments.get`；`session.archive` 为 0.2.1 新增）。
- `res`：`{v,id,kind:"res",ok,result|error,ts}`；`ok:true` 时必须有 `result` 且无 `error`，`ok:false` 时必须有 `error` 且无 `result`。`error` 严格 `{code,message,retryable,retryAfterMs?}`：
  - `code` 必须在 §5.5 全表 + `version_unsupported` 内；`message` 必须逐字等于固定目录 `WIRE_ERROR_MESSAGES[code]`。
  - `retryable` 默认必须等于 `WIRE_ERROR_RETRYABLE[code]`；**只有 `conflict` 允许按错误实例覆写**：Host `session/agent-busy` / `session/writer-held` 映射为 `conflict, retryable:true`，参数/幂等冲突为 `conflict, retryable:false`。其它错误码覆写 `retryable` 由 schema 拒绝。
  - `retryAfterMs?` 为可选正整数（1..24h，`LIMITS.MAX_RETRY_AFTER_MS`），`rate_limited` 等用于提示最小等待时间；存在即参与 schema 校验。
  - **错误消息回显正文由 schema 直接拦截**。
- `evt`：`{v,id,kind:"evt",method:"session.events",params:{item},ts}`（§5.3 预留，MVP 不开放推送）；`item` 走同一投影校验器。
- 参数（全部严格、未知字段报错）：
  - `session.list` `{cursor?,archived?,query?,workspaceScope?}`（cursor 1..512B 安全字符；`archived` ∈ `all`/`active`/`archived`/`none`，缺省 `all`；`query` UTF-8 ≤128B、不含 NUL，trim 后为空视为无标题过滤；`workspaceScope` ∈ `all`/`phone`/`pc`，缺省 `all`，0.2.1 新增）
  - `session.create` `{requestId}`（不接收 `cwd/workspaceId/sessionId/agentPreset`）
  - `session.archive` `{sessionId,archived?}`（0.2.1 新增：`sessionId` 1..128 安全字符；`archived` boolean，缺省 `true` 归档，`false` 取消归档）
  - `session.history` `{sessionId,beforeSeq?,limit?}`（`limit` 1..50，缺省 50；**无 throughSeq/maxMessages/cursor**）
  - `session.prompt` `{sessionId,requestId,mode:"queue",content:[...]}`；`content` 1..16 项，`{type:"text",text}` 或 `{type:"image",mediaType,data,name?}`；**至少一段非空白文本或一张图片**（全空白/空串且无图片 → `invalid_argument`）；`mediaType ∈ {image/png,image/jpeg,image/webp,image/gif}`；`data` 为**标准 base64（带 `=` 填充）**，解码后校验 magic bytes 与大小上限；`name` ≤128B
  - `session.await` `{sessionId,afterSeq?,timeoutMs?}`（`timeoutMs` 1..60000）
  - `voice.transcribe` `{mediaType:"audio/wav",data,durationMs?}`；`data` 为标准 base64 WAV，必须是 RIFF/WAVE、PCM(1)、单声道、16kHz、16bit、≤60s（数据块 ≤1,920,000B）
  - `attachments.get` `{sessionId,attachmentRef,maxBytes?}`；**`sessionId` 必填**（真实 DSH `attachment({sessionId,attachment})` 必需）；`attachmentRef` 为不透明安全字符（禁止 `/`、`..` 路径），`maxBytes` 1..4MiB
- 结果形状（本包协议契约；网关实现时须对齐）：
  - `session.list` `{items:[{sessionId,title?,updatedAt,running,agentAvailable,archived?,workspaceId?,workspaceTitle?,workspacePath?}],nextCursor:string|null,archiveSupported?:boolean}`（items ≤100；`archived`/`archiveSupported` 仅在请求带 `archived` 时下发，缺省请求形状不变；`workspaceId` ≤128 安全字符、`workspaceTitle` ≤256 UTF-8B、`workspacePath` ≤1024 UTF-8B 且不含 NUL，仅当请求带 `workspaceScope` 且会话归属某 workspace 时下发，0.2.1 新增）
    - 向后兼容扩展（D/E/F）：`archived` 缺省 `all`（旧客户端行为不变）；`query` 为标题子串（NFKC + 小写，中文原样）。网关先剔除不可读会话（`origin:"subagent"` 或无 `cwd`），再按归档模式与标题过滤，最后排序分页；游标绑定归档模式与规范化 query，切换过滤条件后旧游标返回 `invalid_argument`。Host 无归档能力时 `archiveSupported:false`、各项 `archived:false`；`archived` 模式除 `all`/`active` 外返回空集；`none` 始终返回空集。旧字段、旧请求与旧结果形状继续通过校验。
    - 0.2.1 工作区扩展：请求显式带 `workspaceScope` 时才可能下发 `workspace*` 字段（0.2.0 客户端严格键集保持兼容）。网关按 `workspaceRegistry.list()` 的 `sessionIds` 归属判定；`phone` 仅返回手机端 workspace 会话，`pc` 返回非手机端（含无归属），过滤在分页前；游标额外绑定 scope（编码 `s` 仅非 `all` 时出现），旧游标（无 `s`）等价 `all`。Host 无 workspace 归属时省略字段。
  - `session.create` `{sessionId,agentPreset?}`
  - `session.archive` `{sessionId,archived:boolean}`（返回操作后的最新状态；`archived` 缺省按 `true` 处理）
  - `session.history` `{items:[ProjectedItem],hasMore:boolean,nextCursor?:number|null}`：`items` 按 `seq` 升序、≤`limit` 项，不含图片字节；`hasMore=true` 时 `nextCursor` 为下一页应传的 `beforeSeq`（当前最旧返回项的 seq），无更多时为 `null` 或省略
  - `session.prompt` `{accepted:true,requestId,sessionId}`
  - `session.await` `{status:"idle"|"input-required"|"timeout",state:string,items:[ProjectedItem],truncated?:boolean}`（≤50 项）；`state` 为**不透明安全字符串**（`[A-Za-z0-9_.:-]{1,128}`），客户端不得解析其内部结构；`truncated` 表示 Host wait 输出因 `maxMessages`（或插件条目上限）省略了更早助手消息
  - `voice.transcribe` `{text,language?}`
  - `attachments.get` `{attachmentRef,mediaType,data,size}`（`size` 必须等于 base64 解码长度，magic 匹配；仅允许返回该 sessionId 内助手消息引用的图片）
  - `ProjectedItem`：消息 `{type:"message",seq,role,time,text,requestId?,truncated?,interrupted?,attachments?,images?}`（`text` ≤16KiB；`interrupted?` 为 assistant 消息的 Host `data.interrupted` 直通；`images` 仅允许 `role:"assistant"`，每项 `{attachmentRef,mediaType,width?,height?,size?}`）；`{type:"turn_end",seq,turn,reason:"completed"|"failed"|"cancelled"|"interrupted"}`
- `turn_end.reason` 归一化（协议枚举固定四类，网关按此映射 Host `TurnEndReason`）：
  - `completed` → `completed`
  - `aborted` → `cancelled`
  - `interrupted` / `forked` → `interrupted`
  - `error` / `blocked` / `max-tokens` / `unknown`（及其它未知）→ `failed`
- `requestId` 投影规则：Host `user/message.source.rpcId` 仅在符合协议 16 字节无填充 base64url（22 字符）形状时才投影为 `requestId`，其它形状（如 UUID）省略该字段。
- 限额（§4.5/§5.4/§10.3）：文字单条与单 prompt 文本合计 ≤32KiB UTF-8；图片 ≤4 张、单张解码 ≤4MiB、合计 ≤8MiB；明文 JSON ≤12MiB；WSS 帧 ≤16MiB；音频 ≤60s；产物/结果中文字片 ≤16KiB。
- `requestId`、消息 `id`、`deviceId`、`pairingId`、`connId`、`clientNonce`/`serverNonce` 统一为 16 字节随机数的无填充 base64url；`relayToken` 为 32 字节随机数的无填充 base64url。

### 3.3 连接密钥派生（§4.2）

算法套件固定声明为 `x25519-hkdf-sha256-aes256gcm-v1`（握手中携带 `suite` 字段；不匹配抛 `suite_unsupported`，不静默降级）。

- 角色与混合结构：`ikm = DH(e,e) || DH(s,e) || DH(e,s)`（96 字节）
  - host：`ee = DH(hostEphPriv, deviceEphPub)`；`se = DH(hostStaticPriv, deviceEphPub)`；`es = DH(hostEphPriv, deviceStaticPub)`
  - device：`ee = DH(deviceEphPriv, hostEphPub)`；`se = DH(deviceEphPriv, hostStaticPub)`；`es = DH(deviceStaticPriv, hostEphPub)`
  - 两端得到相同顺序的 `ee/se/es`，对全零共享秘密抛错。
- HKDF-SHA256（所有字符串 UTF-8；`salt = "dsh-mobile/v1|hkdf-salt"`）：

| 输出 | ikm | salt | info | 长度 |
|---|---|---|---|---|
| `master` | 96B `mix` | `dsh-mobile/v1|hkdf-salt` | `dsh-mobile/v1|e2e|handshake` | 32 |
| `requestKey`（device→host） | `master` | 同上 | `dsh-mobile/v1|e2e|key|request` | 32 |
| `responseKey`（host→device） | `master` | 同上 | `dsh-mobile/v1|e2e|key|response` | 32 |
| `hostProofKey` | `master` | 同上 | `dsh-mobile/v1|e2e|auth|host` | 32 |
| `deviceProofKey` | `master` | 同上 | `dsh-mobile/v1|e2e|auth|device` | 32 |
| `kid` | `master` | 同上 | `dsh-mobile/v1|e2e|kid` | 9B → `"k_" + base64url` |

- 方向通道：设备侧 `sendKey=requestKey, recvKey=responseKey`；主机侧相反。同一连接两方向共用 `kid` 值，但密钥、nonce 序列、seq、重放窗口各自独立。
- 握手 transcript 编码：`encodeTranscript(domain, fields)` = 对 `[domain, ...fields]` 每项做 **4 字节大端长度 + UTF-8 字节** 后拼接。跨语言可复算，不依赖 JSON 键顺序。
- 重连 transcript：`encodeTranscript("dsh-mobile/v1|reconnect", [suite, connId, hostStaticPub, hostEphPub, deviceId, deviceStaticPub, deviceEphPub, deviceName])`；证明 = `base64url(HMAC-SHA256(proofKey, transcript))`（32 字节）。

### 3.4 Nonce、seq、重放与轮换（§4.2/§4.4）

- Nonce 96 位 = **4 字节随机前缀 + 8 字节大端计数器**；每方向每密钥独立。计数器从 0 开始，`next()` 返回 `prefix || counter` 后 +1。
- 每密钥最多 `2^31` 帧（`MAX_FRAMES_PER_KEY`），或会话创建后 1 小时（`REKEY_MAX_AGE_MS`）→ 发送方抛 `rekey_required`，必须重新握手。接收方不检查年龄/帧数（难以知道对端时钟），由重连流程保证；重连即生成全新临时密钥与新 `kid`。
- 接收方：先校验 `kid` 与可选 `expectedTo`，再检查 `seq > lastAccepted`，AEAD 解密并校验内层 schema 通过后才提交 `seq`；认证失败不推进窗口，防止伪造大序号造成 DoS。
- 解密统一失败码 `aead_auth_failed`（对外 `unauthenticated`）；重放 `seq_replayed`；`kid` 不符 `kid_mismatch`；收件人不符 `recipient_mismatch`。

### 3.5 配对（§4.3/§4.4）——二维码路径

- 二维码内容 `{v:1,relay,pid,offer,hostPub,hostFp,exp}`：
  - `pid` = `pairingId`（16B 随机 base64url，22 字符）；
  - `offer` = **128 位配对秘密**（16B 随机 base64url，22 字符；只出现在二维码里，不经过中继）；
  - `hostPub` = 主机静态 X25519 公钥（32B base64url）；
  - `hostFp` = `base64url(SHA-256(hostPub)[0..16])`（16B，22 字符），作为用户带外信任锚；
  - `exp` = Unix 秒（`floor((创建时刻+TTL)/1000)`），TTL 默认 300 秒；`relay` 必须是以 `wss:` 开头、无 userinfo 的 URL（≤512B）。
- **`relay` 语义与 canonical**：`schema.ts:890-933` 与网关 `validateQrPayload` 只校验 `wss:`/无 userinfo/≤512B，**不限定路径形态**；网关 `/manage/pairing/offer` 把 `config.relayUrl` 或请求体 `relay` **原样**写入 QR（不补路径、不剥路径；`dsh-plugins/dsh-mobile-gateway/src/e2e/service.ts:238-253`、`src/e2e/pairing.ts:629-671`）。**canonical（以 gateway 实际产出为准）= 基础地址（可含部署路径前缀）**：`wss://<host>[:port][/<prefix>]`；当前全链路 e2e 的实际产出即 `wss://relay.placeholder.invalid/dsh-mobile/v1/ws`（`DshMobile/e2e/run-e2e.mjs:55,325,676-681` 断言 `qr.relay === relayPlaceholder`）。协议测试向量/test fixture 另用完整配对端点 `wss://relay.example.test/v1/ws/pair`（`vectors/v1.json:122`），同样合法。
- **客户端兼容要求（两种写法都必须接受）**：取 `relay` 后先去掉末尾 `/`；若以 `/v1/ws/pair` 或 `/v1/ws/device` 结尾则剥掉该后缀（保留部署路径前缀）；再推导：配对通道 = `base + "/v1/ws/pair"`，设备业务通道 = `base + "/v1/ws/device"`。鸿蒙端实现：`DshMobile/apps/harmony/entry/src/main/ets/model/Protocol.ets:1610-1628`（`relayBaseUrl`/`pairEndpointFromRelay`/`deviceEndpointFromPairing`），`AppStore.ets:260`（配对连接）与 `SessionService.ets:126`（设备连接）分别调用；`services/RelayClient.ets:111-116` 只接受 `wss://`；固定路径常量见 `services/RelayLogic.ets:20-21`（`RELAY_WS_PATH_DEVICE`/`RELAY_WS_PATH_PAIR`）。注意端点推导逻辑在 `Protocol.ets`，`RelayLogic.ets` 只固化常量与帧白名单。
- 一次性：`pairingId` 仅一次；完成 → `pairing_used`；TTL 到期 → `pairing_expired`；尝试次数默认 5（`device_hello` 计 1 次，失败 `device_confirm` 再计 1 次），超出 → 永久 `burned`（`pairing_attempts_exhausted`）。
- 消息顺序与字段：
  1. 设备 → 主机 `PairDeviceHello`：`{v:1,t:"pair",step:"device_hello",suite,pairingId,deviceStaticPub,deviceEphPub,deviceName,clientNonce}`
  2. 主机 → 设备 `PairHostHello`：`{v:1,t:"pair",step:"host_hello",suite,pairingId,hostStaticPub,hostEphPub,hostFp,serverNonce,exp,hostProof}`（设备校验与 QR 的 `pid/hostPub/hostFp/exp` 绑定）
  3. 设备 → 主机 `PairDeviceConfirm`：`{v:1,t:"pair",step:"device_confirm",suite,pairingId,deviceProof}`；收到 `pair.confirm_policy` 后可附可选 `confirmOrder:"any"`（不进入 proof/transcript）
  4. 主机 → 设备 `PairFinish`：外层 E2E 信封，`to = "pair:<pairingId>"`，`seq = 1`，`kid = "p_..."`，明文为内层 `res`：`{v:1,id,kind:"res",ok:true,result:{deviceId,relayToken,hostFingerprint,deviceName},ts}`。
- 配对 transcript：`encodeTranscript("dsh-mobile/v1|pairing", [suite, pairingId, hostStaticPub, hostEphPub, hostFp, deviceStaticPub, deviceEphPub, deviceName, clientNonce, serverNonce, String(exp)])`。
- 配对密钥调度：
  - `pairingMaster = HKDF-SHA256(mix, "dsh-mobile/v1|pairing-salt", "dsh-mobile/v1|pairing|master", 32)`
  - `pairingMasterKey = HMAC-SHA256(key=offerSecret(16B), data="dsh-mobile/v1|pairing|master-key" || pairingMaster)`（配对主密钥）
  - `hostProofKey = HKDF-SHA256(pairingMasterKey, "dsh-mobile/v1|pairing-salt", "dsh-mobile/v1|pairing|proof|host", 32)`
  - `deviceProofKey = HKDF-SHA256(pairingMasterKey, "dsh-mobile/v1|pairing-salt", "dsh-mobile/v1|pairing|proof|device", 32)`
  - `sasBytes = HKDF-SHA256(pairingMasterKey, "dsh-mobile/v1|pairing-salt", "dsh-mobile/v1|pairing|sas", 4)`；SAS = `sasBytes` 大端 uint32 `% 1_000_000`，左侧补零到 6 位数字。
  - `pairingRequestKey = HKDF(..., "dsh-mobile/v1|pairing|key|request", 32)`（device→host）；`pairingResponseKey = HKDF(..., "dsh-mobile/v1|pairing|key|response", 32)`（host→device）；`pairingKid = "p_" + base64url(HKDF(..., "dsh-mobile/v1|pairing|kid", 9))`。
  - `hostProof = base64url(HMAC-SHA256(hostProofKey, transcript))`；`deviceProof = base64url(HMAC-SHA256(deviceProofKey, transcript))`。双方各自核对对方证明后，再各自确认显示给用户的 SAS 一致（主机 `confirmSas(pid)`，设备 `confirmSas()`）。
- 配对成功：主机生成 `deviceId`（16B base64url）与 256 位 `relayToken`；**主机注册表只存 `relayTokenHash = base64url(SHA-256("dsh-mobile/v1|relay-token|" || tokenRaw))`**，不存明文；手机侧返回的 `PairedDeviceRecord` 含明文 `relayToken`（调用方须存 HUKS/Asset Store，未写入 Preferences），配对主密钥本地返回不随载荷下发。
- 主机侧 SAS 确认（宿主适配层约定，不改协议流程）：手机端仍须先调用 `PairingDevice.confirmSas()` 发送 `device_confirm`；宿主适配层（网关）默认在 `device_confirm` 校验通过后自动调用 `PairingHost.confirmSas(pid)`（配对 offer 由本机回环管理面显式发起，QR 已通过带外 `hostPub/hostFp` 绑定主机身份，无本机二次 UI 交互）。**0.2.4 起支持按 offer opt-in 的本机确认门**：配对工具创建 offer 时传 `requireLocalSasConfirm:true`，该标记作为可选布尔字段出现在 v1 QR / v2 PAKE 邀请 JSON 中（缺省/false = 旧自动确认流程，协议线缆与密码学向量不变）；手机端读到该标记时必须禁用快速配对自动确认、由用户手动核对 SAS 并确认；主机在 PC 一次性本机卡片/管理面确认 SAS 前拒绝 `device_confirm`（`pairing_sas_not_confirmed`），确认后才 `confirmSas`/`finish`。SAS 仅存主机内存（`device_hello` 后产生，完成/过期/替换即清），不落日志/磁盘。注意：旧版 APP 严格校验邀请字段，升级网关+配对工具时需同步升级双端 APP。**0.1.1 / 网关 0.2.5 确认顺序兼容**：协议包 `PairingHost` 已与网关 `e2e/pairing.ts` 同步（`requireLocalSasConfirm`、phoneConfirmed/取消/180s 窗口、gate=false 保留、旧手机门禁、SAS 不一致失效、幂等重试；120s 卡片 TTL 作为跨层常量导出）；新增网关/protocol host 交叉测试。门启用 offer 在 `host_hello` 后追加 `PairConfirmPolicy`（`pair.confirm_policy`，`order:"any"`、`pollMs`、`confirmWindowMs`）；新设备可先发送带 `confirmOrder:"any"` 的 `device_confirm`，主机返回 `PairConfirmStatus`（`pair.confirm_status`）等待电脑确认，双方确认后设备用同一 proof 帧重试获取 finish；`PairPoll`（`pair.poll`）仅只读保活/状态/能力探测，不交付 finish/SAS/凭据；`PairCancel`（`pair.cancel`，deviceProof）用于取消。单边不 finish；SAS 不一致/取消/超时使 offer 失效；重放不重发凭据。旧设备不识别这些可选帧/字段时仍按旧顺序工作。

### 3.6 8 位口令 + SPAKE2+（v2，2026-12-19 实现）

- **库**：`@cipherman/pake-js@0.1.1`（MIT，pre-1.0，**无独立审计**；依赖 `@noble/curves`，本包精确锁定 `1.9.7`，其依赖 `@noble/hashes@1.8.0`）。仅使用 `@cipherman/pake-js/spake2plus` 的 `p256` 套件（`SPAKE2PLUS-P256-SHA256-HKDF-SHA256-HMAC-SHA256`）；生产路径不使用 `__*WithScalar` 测试辅助。
- **角色**：手机 = prover（重算 w0/w1，`shareP = xG + w0·M`，`confirmP = HMAC(K_confirmP, shareV)`）；网关 = verifier（注册时算 `L = w1·G`，只保存 `(w0, L)`，丢弃 w1；`shareV = yG + w0·N`，不发送/不保存口令）。
- **8 位 code**：`crypto.randomInt(0, 10^8)` 均匀生成、左侧补零 8 位 ASCII 数字；展示 `XXXX XXXX`；解析允许空格/连字符并归一化；熵约 **26.57 bit**（仅用于 PAKE，不用于寻址/哈希回退）。
- **MHF**：`scrypt(P, salt, N=16384, r=8, p=1, dkLen=80)`；`P = "dsh-mobile/v2|pake-pw|" || u32be(len(code)) || code || u32be(len(idP)) || idP || u32be(len(idV)) || idV`；`salt` 每 offer 16B 随机；`mhfOutput` 前 40B/后 40B 大端模 n 得 w0/w1（库 `deriveScalars`）。
- **邀请（v2 QR/粘贴 JSON）**：`{v:2,mode:"pake",relay,pid,hostPub,hostFp,exp,pake:{suite,salt,idP,idV,mhf:{name:"scrypt",N:16384,r:8,p:1,dkLen:80}},code?}`；`idP="dsh-mobile/v2|device|<pid>"`、`idV="dsh-mobile/v2|host|<pid>"`；`code` 仅在 `embedCode=true` 时内嵌（**不进 relay/bridge/日志/审计**）。v2 邀请无 `offer` 字段。
- **context**：`encodeTranscript("dsh-mobile/v2|pake", [suite,relay,pid,hostPub,hostFp,String(exp),salt,idP,idV,"scrypt:N=16384,r=8,p=1,dkLen=80"])`（4 字节大端长度前缀 + UTF-8），传入库 `deriveKeys({context,...})`。
- **PAKE 帧（v2）**：`{v:2,t:"pair",step:"pake_start",pairingId,suite,shareP}`（shareP 65B 未压缩点 b64url）→ `{v:2,t:"pair",step:"pake_verify",pairingId,suite,shareV,confirmV}`（shareV 65B, confirmV 32B）→ `{v:2,t:"pair",step:"pake_confirm",pairingId,suite,confirmP}`（32B）；错误 `{v:2,t:"pair",step:"pake_error",pairingId,reason,attemptsRemaining?}`，`reason ∈ {pake_confirm_failed,pake_failed,pairing_attempts_exhausted,pairing_expired,pairing_superseded,pairing_not_found,pairing_used,pairing_state,suite_unsupported,schema_invalid,pake_unavailable}`。
- **成功后**：`pairingSecret = HKDF-SHA256(K_shared, salt=SHA-256(context), info="dsh-mobile/v2|pairing-secret", len=16)` 灌入现有 v1 `offerSecret` 位置；随后 `pair.device_hello → host_hello → device_confirm → finish` 与 v1 完全相同；SAS 6 位/device.register/E2E 均不变。
- **状态机/限额**：每个合法 `pake_start` 计 1 次尝试（默认上限 5）；confirm 失败清 pending 回到 `pake_offered`（若已用满则 `burned`）；pending 30s 未收到 confirm 允许新 `pake_start`（仍计尝试）；`replace`（默认 true）将旧 v2 offer 置 `superseded`；v1 QR offer 与 v2 offer 互不影响；完成后一次性。
- **测试/向量**：`vectors/v2-pake.json` = RFC 9383 Appendix C P-256/SHA-256 向量 + 确定性交叉向量（固定 code/salt/pid/x/y，含 MHF 输入/输出、w0/w1/L/shareP/shareV/Z/V/K_*/confirmP/confirmV/context/pairingSecret）；`test/pake.test.ts` 覆盖向量、v2 邀请、完整握手、错口令、锁定、过期、重放、替换、embedCode=false、pake_error。当前 protocol 全量 **73/73**。
- **ArkTS 端**：协议编排/P-256 群运算参考本包 `pairing.ts`（`derivePakeMhf`, `buildPakeContext`, `PairingDeviceV2`）与网关 `src/e2e/pake.ts`；详见 `DshMobile/docs/下一版-C-PAKE实现说明-20261219.md`。

### 3.7 重连握手（§4.3 第 6 点 / §4.4）

- 静态身份：主机 `HostIdentity`（X25519 静态密钥对 + `hostStaticPub` + `hostFingerprint`）；设备 `DeviceIdentity`（X25519 静态密钥对 + `deviceName` + `deviceStaticPub`，配对时生成）；每条连接各自生成新的临时 X25519 密钥对。
- 消息顺序与字段：
  1. 主机 `start()` → `HsHostHello`：`{v:1,t:"hs",step:"host_hello",suite,connId,hostStaticPub,hostEphPub,hostFp}`
  2. 设备 `onHostHello()` → 校验 pin 的 `hostStaticPub/hostFingerprint`（不符 `host_fingerprint_mismatch`），生成新临时密钥，返回 `HsDeviceHello`：`{v:1,t:"hs",step:"device_hello",suite,connId,deviceId,deviceStaticPub,deviceEphPub,deviceName,deviceProof}`（HMAC 证明基于设备静态密钥参与派生的 `deviceProofKey`）
  3. 主机 `onDeviceHello()` → 查注册表（未知 `device_unknown`；吊销 `device_revoked` 握手失败）、比对已登记 `deviceStaticPub`（不符 `device_key_mismatch`）、设备名比对（变化默认 `device_name_changed`；仅当构造时提供 `allowDeviceNameChange(deviceId,newName)` 返回 true 才接受并更新注册表）、校验 `deviceProof`（不符 `device_proof_invalid`），返回 `{message: HsHostFinish, channel, material, device, nameChanged}`，其中 `HsHostFinish = {v:1,t:"hs",step:"finish",suite,connId,kid,hostProof}`。
  4. 设备 `onHostFinish()` → 校验 `connId`、`kid`（必须等于自己派生的 `kid`，否则 `kid_mismatch`）、`hostProof`（否则 `host_proof_invalid`），成功返回新的 `SessionChannel`（`requestKey/responseKey/kid` 均为本连接新派生）。
- 重连 transcript：`encodeTranscript("dsh-mobile/v1|reconnect", [suite, connId, hostStaticPub, hostEphPub, deviceId, deviceStaticPub, deviceEphPub, deviceName])`；`hostProof = HMAC(hostProofKey, transcript)`，`deviceProof = HMAC(deviceProofKey, transcript)`。
- 指纹/设备名校验：设备 pin 主机 `hostFingerprint + hostStaticPub`（主机换密钥 → 设备拦截，须重新配对）；主机 pin 设备已登记 `deviceStaticPub` 与设备名（变化须显式确认）。吊销 = `DeviceRegistry.revoke(deviceId)`，之后任何重连在该设备 `device_hello` 阶段失败。

### 3.8 relay token 工具

- `generateRelayToken()` → 32 字节 CSPRNG 的 base64url；`decodeRelayToken()` 严格校验 32 字节；`hashRelayToken(token)` → `base64url(SHA-256("dsh-mobile/v1|relay-token|" || tokenRaw))`；`verifyRelayToken(token, expectedHash)` 常量时间比较。中继/主机注册表只存哈希。

### 3.9 设备→中继→桥接→网关控制面帧（设备上下线，非内层业务消息）

- 帧形状（严格键集、`v:1`、`t:"ctrl"`）：`{v:1,t:"ctrl",step:"device_connected"|"device_disconnected",deviceId}`。
- `deviceId` 为 16 字节无填充 base64url（22 字符）。`validateControlFrame()` 在 protocol 包内提供并测试；网关 `/transport` 的 `processControlFrame` 用同一规则校验（未知字段/错误版本/错误 step/非法 deviceId 拒绝）。
- `device_connected`：**由设备在 `device.welcome` 后发送**；中继按已认证设备校验 `deviceId` 后原样转给该设备的桥接，桥接原样 POST 到网关 `/transport`（桥接不生成 ctrl）。网关收到后开始主机侧重连握手并返回 `HsHostHello`（`{v:1,t:"hs",step:"host_hello",...}`），随后设备回 `device_hello`、网关回 `finish`；配对完成后的首次连接与断线重连都走该握手。
- `device_disconnected`：网关清理该设备的当前会话与待握手状态，返回空帧列表。
- 该帧由设备发出，经中继校验 `deviceId` 归属后转交该设备桥接，再由桥接原样 POST 到网关 `/transport`；属明文控制面（非 E2E），不进入 E2E 外层信封；业务帧仍全部为 E2E 外层 `{v:1,t:"e2e",...}`。
- 同步：网关↔桥接的 HTTP 契约（`POST /dsh-mobile/v1/transport` 请求 `{frames:[...]}`、响应 `{v:1,frames,errors}`）见网关 README。

## 4. 方案条款映射

| 条款 | 落点 | 说明 |
|---|---|---|
| §4.1 信任边界 | 设计约束 | 密码层只做 E2E 原语；中继/桥接不持密钥（不在本包实现） |
| §4.2 密钥与存储 | `keys.ts`、`pairing.ts`、`types.ts` | X25519 静态身份 + 每连接临时密钥；`DH(e,e)||DH(s,e)||DH(e,s)` + HKDF-SHA256；方向密钥；relay token 256 位与哈希；静态/临时密钥模型 |
| §4.3 配对与密钥交换 | `pairing.ts`（QR + v2 PAKE，见 §3.6） | 一次性 `pairingId`+TTL 5 分钟+尝试上限；QR 128 位秘密 HMAC 证明+SAS；v2 SPAKE2+ P-256 8 位口令（`@cipherman/pake-js`，派生 16B pairingSecret 灌入 offerSecret）；配对主密钥+`{deviceId,relayToken,hostFingerprint,deviceName}` E2E 下发；重连静态身份+临时 ECDH 双向认证 |
| §4.4 重放/轮换/吊销 | `aead.ts`、`pairing.ts`、`constants.ts` | seq 每方向严格递增、重放窗口、kid 校验、nonce 前缀+计数器、每 2^31 帧/1 小时 rekey 策略、设备吊销后握手失败、改名/指纹变化确认；`msgId` 10 分钟去重与 24 小时幂等仅常量（网关实现） |
| §4.5 输入与频率边界 | `constants.ts`、`schema.ts` | 32KiB 文本、4 张/4MiB/8MiB 图片、12MiB 明文、16MiB 帧、60s WAV；未知字段报错、图片 magic bytes、WAV 格式/时长校验、错误固定消息不回显正文；限流常量供网关使用（本包不执行限流） |
| §5.2 统一信封 | `types.ts`、`envelope.ts`、`schema.ts` | 外层/内层类型；AAD 精确串；规范序列化；只接受 v:1（`version_unsupported`）；外部元数据不含业务信息 |
| §5.3 业务方法 | `constants.ts`、`schema.ts`、`types.ts` | 方法白名单与 params/result 校验（含 `session.create` 的 `requestId` 幂等键字段、`session.history` 分页、`attachments.get` 必填 `sessionId`）；`attachments.get` 由 §10.3 补入 |
| §5.4 事件投影 | `schema.ts`、`types.ts` | `ProjectedItem` 白名单形状与 50 项/16KiB 限制，`interrupted?` 直通，`turn_end.reason` 四类归一化映射；`session.events` 预留 evt 校验；MVP 不实现推送 |
| §5.5 错误码/幂等/重试 | `constants.ts`、`errors.ts`、`schema.ts` | §5.5 全部错误码 + `version_unsupported`；固定 message/retryable 目录（`conflict` 允许按实例覆写 retryable）、可选 `retryAfterMs`；`toWireError` 不泄露原始异常；幂等/重试 TTL 常量与网关待实现项 |
| §9.1 仓库与工具链 | 整个包 | 内部包 `@dsh-mobile/protocol`，Node 24 LTS + ESM + TS strict；运行时依赖仅 `@cipherman/pake-js@0.1.1`（MIT，pre-1.0，无独立审计）与锁定的 `@noble/curves@1.9.7`（MIT）；固定向量先于两端实现；代码标识符英文、注释中文 |
| §9.2 测试策略 | `test/*.test.ts`、`vectors/v1.json` | 单测覆盖协议/信封/AAD/nonce/seq/配对/失败路径；固定向量覆盖 X25519/HKDF/AES-GCM/信封/配对/重连；未做真实 Host/Relay 集成（另包） |
| §10.3 双向能力补充 | `schema.ts`、`types.ts`、`constants.ts` | `attachments.get` 读取助手图片附件（仅 ref、仅图片、大小/ magic 校验）；`images?` 投影项；图片限额与上行一致 |
| §7 网关契约（参考） | 类型/校验器 | `session.list/create/history/prompt/await/voice.transcribe/attachments.get` 的请求参数与结果形状为协议侧契约，待网关按同形实现与契约回归（本包未修改 `dsh-plugins/`） |

## 5. 我排除了什么 / 依据

1. **不用 `crypto.createECDH('x25519')`**：Node v24.22.2 实测抛 `ERR_CRYPTO_INVALID_CURVE`；改用 `generateKeyPairSync('x25519')` + DER 原始 32B 导出/导入 + `crypto.diffieHellman({privateKey,publicKey})`（`keys.ts` 实现，测试与向量已验证）。
2. **v2 短口令 PAKE 已实现（SPAKE2+ P-256，见 §3.6）**：依赖 `@cipherman/pake-js@0.1.1` + 锁定的 `@noble/curves@1.9.7`；无独立第三方审计、单维护者、pre-1.0 为已接受风险；未实现 CPace P-256 / Ed25519 套件，也不支持“仅 8 位口令无邀请 JSON”的寻址弱模式。
3. **不做 P-256 回退 / 算法协商**：§4.2 允许 X25519 或 P-256 探测后二选一；本轮固定 X25519 套件并在握手中声明、对不匹配套件抛错；P-256 套件与 HUKS/Node 探测待 M0/后续轮次（见缺口）。
4. **不引入外部 npm/原生加密库**：只用 `node:crypto`；`@types/node`/`typescript` 仅开发期类型/编译工具（借用 P0 网关已安装版本验证）。
5. **不实现中继/桥接/WSS/HTTP/真实 DSH 集成**：超出 `protocol` 包范围；未启动隔离 Host 或生产 Host；未修改 `dsh-plugins/`、`DshMobile/probe/`、profile、工作区其它目录。
6. **不做图片完整解码/方向纠正/压缩**：协议层只校验 base64、大小与 magic bytes（PNG/JPEG/GIF/WebP）；完整解码/压缩在 APP/网关按方案执行。
7. **不做限流/幂等/消息去重执行**：仅固化常量（`RATE_AND_DEDUPE`）供网关/中继使用；本包不存消息 ID、不持久化设备记录、不审计。
8. **不接受 JSON 重复键**：使用标准 `JSON.parse`（重复键后者覆盖前者）作为协议解析；schema 拦截未知字段/类型/长度，但不检测同一 JSON 对象内重复键（见缺口）。
9. **未提供设备名自动改名**：默认 fail-closed（`device_name_changed`）；仅显式 `allowDeviceNameChange` 回调返回 true 才更新注册表。
10. **未做真实手机/ArkTS/HUKS 运行**：本包只提供可复算向量与 Node 侧参考实现；ArkTS 端尚未按本规范实现与跑通。
11. **P2b 对齐修订未改动密码学规范/向量**：`attachments.get` 加 `sessionId`、`session.history` 分页、`session.await.truncated`、error `retryAfterMs`/`conflict.retryable`、`interrupted`、空 prompt、控制面帧均属 schema/类型/测试/文档层；`vectors/v1.json` 重新生成前后 SHA-256 一致（`A4F8C2AB...`）。`PairingHost.confirmSas` 与 `requestId` 形状规则不改协议流程，仅写入文档。
12. **`session.history.nextCursor` 采用数字（下一页 `beforeSeq`）而非 session.list 的字符串 cursor**：请求参数是 `beforeSeq`（数字），直接复用可避免客户端二次解码；类型为可选 `number | null`。

## 6. 已知缺口与风险（诚实标注）

- **v2 PAKE 已实现（Node 侧协议/网关）**：手机 ArkTS 端的 SPAKE2+ P-256 实现与扫码/口令 UI 为后续子代理任务；跨端测试向量见 `vectors/v2-pake.json`；在 APP 支持 v2 前，v2 邀请只能由新 APP 使用（旧 APP 仍用 v1 二维码/粘贴路径）。
- **【契约已与网关对齐（P2b）】**：`session.*` 的 params/result 形状已与 `dsh-plugins/dsh-mobile-gateway` 对齐（`attachments.get` 带 `sessionId`、`session.history` 分页 `{beforeSeq?,limit?}`/`{items,hasMore,nextCursor?}`、`session.await.truncated`、error `retryAfterMs` 与 `conflict.retryable` 可变、投影 `interrupted`、空 prompt 拒绝、控制面帧）；跨包契约测试 `dsh-plugins/dsh-mobile-gateway/test/contract.test.mjs` 用本包真实 schema/校验函数校验网关实际线缆输出，并在隔离真实 Host 探针（`DshMobile/probe/run/p2b-contract-align`）上跑通。
- **【算法套件】**：仅 X25519；P-256 与 HUKS Crypto Framework 兼容性未探测；若 HUKS 不支持 X25519，需要按 §4.2 增加 P-256 套件并重跑向量。
- **【接收端轮换年龄】**：`SessionChannel` 只在发送时检查 1 小时/2^31 帧；接收端不检查对端年龄（无对端时钟），依赖双方在超时前重连。
- **【无乱序缓冲/窗口】**：seq 校验是严格大于，不是滑动窗口；依赖 WSS/TCP 有序。若未来需要乱序容忍，需扩展窗口逻辑。
- **【内存清零】**：JS `Buffer` 难以保证内存清零；`PairingHost.finish` 完成后置空引用，但进程内 GC 前仍可能残留；手机端/HUKS 与主机端持久化存储由上层负责。
- **【JSON 重复键】**：`JSON.parse` 未检测重复键；若网关/手机 JSON 序列化器允许重复键，需在解析前增加校验（或改用严格解析器）。
- **【限流/审计/持久化】**：未实现；常量已给出，需中继与网关落地（尤其是配对 5 次/5 分钟/IP、设备 60 请求/分钟、单会话单在途 prompt、幂等 24h、msgId 10min）。
- **【测试环境】**：只在 Node v24.22.2 上跑通；未跑 ArkTS/真机；固定向量跨端复算需手机端后续用同样向量验证。
- **【PairingHost offers Map 生命周期】**：过期/完成 offer 保留在内存 Map 中（无清理 API）；长时间运行多配对请求可能累积少量状态；网关集成时应加清理/上限。
- **【evt 预留】**：`session.events` 仅 schema 预留，未实现流式推送。
- **【音频/图片仅协议校验】**：WAV 头部解析与图片 magic 校验在协议层完成；完整 PCM/图片解码、安全性扫描（如解压炸弹）由网关/APP 负责。
