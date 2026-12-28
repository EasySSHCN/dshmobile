# DSH手控 —— HarmonyOS NEXT APP（ArkTS / Stage 模型）

> **2026-12-20 21:20 CST 包名变更覆盖（p101）**：AGC AppID **6917624981131577259**，Harmony 最终包名 **`show.trae.dshmobile`**；源码/配置/测试已全量改名（主机测试 **1190/1190 PASS**：v1 734 + OTA 456，含 p99 OTA 公钥 active）；旧包名静态扫描 0 命中（源码/测试/配置）。旧候选 **`C6475A5F` 作废保留历史**（旧包名候选）；新签名 HAP 尚未产出（debug 被旧 debug Profile 阻断并已停止，构建交 p102 做 release；仅有无签名中间件 2,120,191 B / `BACB17E4…69991`，不可安装）。新包名 CH-B **NOT_RUN**、release 未构建/未发布。下文历史段保留旧候选/旧包名实测。详见 [改包名重建回执](../../docs/0.2.2-Harmony-改包名show.trae.dshmobile-重建回执-20261220.md)。
>
> 最新候选（2026-12-19 19:28，p33-final-hap）：Harmony APP A–F 全量合并后的下一版候选 signed HAP 已构建并冻结为 `releases/dshmobile-0.2.0-signed-1488C47B.hap`（**1,585,171 B / SHA-256 `1488C47B126C3966C5AA5F8C90DFF1AD81C1FCF4BB6DD9176E0B9EFAEAC0F5DB`**，`versionName=0.2.0` / `versionCode=2`，**候选待 协调方 定版**）。host 472/472，protocol 73/73，gateway 58/58，relay 26/26，bridge 22/22，pairing-tool 12/12（全部 exit 0）；`verify-app` exit 0、16 类敏感扫描 0 命中、图标核对 PASS、权限仅 INTERNET+MICROPHONE。默认构建为 **debug 签名且含 `ets/sourceMaps.map`**（与既有交付基线 E18A55B2 结构一致，未做 release）；未连 CH-B/真机、未发布。证据见 [`DshMobile/docs/下一版-AF最终HAP构建与验证-20261219.md`](../../docs/下一版-AF最终HAP构建与验证-20261219.md)。当前交付基线仍为 `E18A55B2…`，回滚副本未改。
> 状态（2026-12-19，CH-B 5 窗汇总 / p15-final-docs）：**CH-B 窗1–窗5 已执行完毕**（窗5 结论 `PASS_WITH_OBSERVATIONS`；逐项权威状态见 [`DshMobile/docs/MVP验收状态-20261219.md`](../../docs/MVP验收状态-20261219.md)）。真机已验证：HUKS/软路径 X25519（窗3）、SAS/配对/device 握手/E2E（窗4/窗5，含 SAS 等待 72.7s）、P-12 文字（MOCK）、P-05/P-13 图片上行（Host attachments=1，949×2048 JPEG 109,632 B 无 EXIF/GPS）、P-14 真实 SenseVoice 转写→可编辑→发送（6823ms/31 字）、P-04 核心（60s 墙钟自停/手动停→`voice_unavailable`；窗5 真实转写）、P-17 仅 idle 断连重连（0.64s）、P-18 吊销（窗4）、errorText 清理、键盘 RESIZE、窗2 桌面新图标。**未真机验**：P-02 设备侧固定向量（非阻塞 UNVERIFIED）、P-15 assistant 图片下行（MOCK 不产图）、P-16 自动朗读、P-04 未配对/权限拒绝路径、P-17 手机主动断网/切网、真实模型回合；`turn_end` 未单独渲染、`session.events` 未接。**观察项**：relay 120s idle vs offer TTL 300s、`session.list` 偶发 `rate_limited`、`bm clean` 是否清 Asset Store 未冷启复验；协调方 09:04 裁定观察项①②由 `p15-observations-fix` 修复并重建 signed HAP——**已完成（09:10）**：app 侧新增 `PairingLogic.ets`（110s 安全截止/倒计时/超时提示）与 `SessionListLogic.ets`（限流退避/保留旧列表/空态修正），主机测试 **340/340**，**当前 signed HAP** 重建为 `F22194EC…`（1,275,364 B，debug，verify-app/脱敏/图标 PASS；冻结副本 `releases/dshmobile-0.1.0-signed-F22194EC.hap`）；**未真机复验**（协调方裁定可随生产窗/末次真机顺带验；见 `DshMobile/docs/窗5观察项修复说明-20261219.md`）。**窗5 真机证据版本**为 `B35D2C8D…`（1,244,168 B，debug；**release 未做**）。P-03 离线 TTS 与 P-16 手动点读的**完整真机证据为窗3**；窗5 仅见「朗读」按钮节点，未单独复验朗读。**不表述为"全部验收通过"**。
> 上一轮状态（2026-12-19，p14-app-fixes）：**CH-B window-04 已过配对/E2E/P-12/P-18/P-04 核心；窗4遗留 4 项 app 缺陷已处理：① P-05 图片 `invalid_argument` 根因是隔离栈 MOCK 模型 `input:[text]`（真实 Host 合法拒绝），非 app/gateway/protocol 形状问题，headless 已证同一图片 content 改模型为 `[text,image]` 即 accepted；app 抽出 `buildImagePromptContent` 并加主机测试；② 配对通道禁客户端心跳/看门狗、忽略瞬态 relay error；③ `errorText` 在成功/切会话/再输入时清空；④ `KeyboardAvoidMode.RESIZE` 修键盘弹出空白。signed HAP 重建 **1,244,168B / SHA-256 `B35D2C8D…E0F4`**，verify-app exit 0、脱敏 0 命中、图标核对 PASS、主机测试 310/310；详见 `DshMobile/docs/窗4app缺陷修复说明-20261219.md`；其中键盘 RESIZE 已在窗5 真机 PASS**。
> 上一轮状态（2026-12-19，p13-pair-voice-fix）：**CH-B window-03 真机已证 HUKS X25519 静态协商/软路径/SAS/device.register PASS；配对收尾 FAIL 根因是应用层 `KeyStore.saveRelayToken` 把 43 字符 canonical base64url relayToken 按 UTF-8 32 字节校验（`relay_token_invalid`），已修为 canonical 校验 + 保存原串 + 失败时不删除已存 token；P-04 录音：窗 3 停止后实际已产出 PCM 并调用本机转写（UI 出现仅由 SessionDetailPage.onRecorded 写入的「电脑端离线（可继续用文字输入）」横幅），因未配对立即 `peer_offline` 而看不到「转写中」/结果；旧码另有 readData 共享缓冲未拷贝、无墙钟 60s 自动停、空数据静默回待录态、`Protocol.validateWav` 块大小误按大端读取等缺陷，均已修（`model/AudioFormat.ets` 纯逻辑 + 主机测试）。signed HAP 重建 1,240,951B / SHA-256 `F8FB612A…30AC`（新图标保持），verify-app exit 0、脱敏 0 命中、图标核对 PASS、主机测试 281/281**（`DshMobile/docs/relayToken与录音修复说明-20261219.md`）。
> 上一轮状态（2026-12-19，p12-huks-params-fix）：**CH-B window-02 真机证实软路径 convertKey 修复已生效（d2i_PUBKEY 0 命中）；P-01 失败点定位到 HUKS 静态协商 updateSession ret=-19（HKS_ERROR_INVALID_KEY_INFO）。根因：HUKS X25519 协商 inData 必须是 raw 32B，上一版误传 44B SPKI DER（GetHksPubKeyInnerFormat → TranslateToInnerCurve25519Format 对非 32B 返回 -19）。修复：update inData 改回 raw 32B；init/update 使用官方 X25519 样例完整 properties（ALG/PURPOSE/KEY_SIZE/DIGEST/PADDING/BLOCK_MODE + DERIVED=KEY_EXPORT_ALLOWED）；finish 传空 properties/inData（官方 DH 导出模式），期望 outData 32B。signed HAP 已重建（1,208,995B / SHA-256 `55CA6717…7E9E`，含新图标）、`verify-app` exit 0、14 ZIP 条目 / 16 类脱敏扫描 0 命中、HAP 内新图标核对 PASS；主机侧测试 238/238 通过（原 221 项不回归 + 17 项 HUKS 参数/输入/错误码用例）**（证据见 `DshMobile/docs/HUKS-X25519参数集修复-20261219.md`）。
> 真机运行时状态（2026-12-19 窗5 后）：X25519 软/HUKS 协商、离线 TTS（窗3）、录音/转写、PhotoViewPicker/ImagePacker 压缩、data URL 缩略图渲染、真实 relay/PC 联调均已真机验证/部分验证；API 21+ WS ping 选项在目标机未单独证实（窗4 的 >25s 失败与修复后窗5 72.7s 成功间接证明配对通道已不依赖客户端 ping）。未验项见上方最新状态行。
> 方案依据：`docs/dsh-手机配套APP方案-20261218-v2.md` §4、§5.3–§5.5、§6、§10（含 §10.5 离线 TTS 朗读定稿）
> 协议基准：`DshMobile/packages/protocol`（README + `src/**` + `vectors/v1.json`，SHA-256 `A4F8C2AB25F7BCD2C6800CF4985193E579D527F2DADEE056E7919A697036B9FF`，P2b 修订后未变）
> 本端对齐的只读契约：`DshMobile/packages/relay`（`src/relay.ts`、`src/crypto.ts`、`src/types.ts`）、`DshMobile/packages/bridge`（`src/bridge.ts`）、`dsh-plugins/dsh-mobile-gateway`（`PROTOCOL-ALIGNMENT.md`、`src/e2e/service.ts`）
> 标识：应用显示名 **`DSH手控`**、bundleName **`show.trae.dshmobile`**（2026-12-20 AGC AppID `6917624981131577259`；旧 `com.dshmobile.app` 仅 Android 与历史候选使用）。

---

## 1. 契约对齐结论（2026-12-18 核对真实 relay/bridge/gateway 源码）

### 1.1 中继传输（`DshMobile/packages/relay/src/relay.ts`）

| 项 | 中继真实行为 | 旧 APP | 本轮处理 |
|---|---|---|---|
| `/v1/ws/device` 首帧 | `handleHello`：`{v:1,t:"device.hello",deviceId,token}`；成功**回 `device.welcome {v:1,t:"device.welcome",deviceId}`**；失败发 `{t:"error",code,...}` 后 1008 关闭（10s 无首帧也 1008） | 发完 hello 立刻标 `authenticated` | 等 `device.welcome` 且校验 deviceId 一致才 authenticated、才触发握手 |
| relay token | `hashRelayToken`：要求 token 为 canonical 32B 无填充 base64url（43 字符），比较 `base64url(SHA-256("dsh-mobile/v1|relay-token|" || rawToken))`（`src/crypto.ts:18-27`） | 直接发 finish 的 token | **两端一致**：手机把配对 finish 返回的 `relayToken` 原样发送；`Protocol.hashRelayToken` 同一公式；`RelayLogic` 发送前校验 canonical 43 字符；主机测试用 Node crypto 独立复算一致 |
| `/v1/ws/pair` 首帧 | 可用 `{v:1,t:"pair.hello",pairingId}`（被中继消费，不转交桥接）或直接 `t:"pair"`/`e2e to:pair:<pid>`（转发）；之后设备只能发 `t:"pair"`（pairingId 必须匹配）或 `e2e to:"pair:<pid>"` | 未发 pair.hello；直接把 `qr.relay` 当 ws URL | 新增 `pair.hello`；`pairEndpointFromRelay()` 由 QR.relay 推导 `/v1/ws/pair`（兼容完整 pair 地址与基础地址两种写法） |
| 认证后设备帧 | 只允许 `t:"e2e"`（`to` 必须 = `d:<self>`）、`t:"ctrl"`/`t:"hs"`（**无 `to`，帧内 `deviceId` 必须等于已认证设备**）；其它 t → `invalid_argument`（并消耗连接/设备限流桶） | 每 25s 发 `{"v":1,"t":"ping"}` | **删除 JSON ping**（它违反中继帧白名单，会被拒并耗限流令牌） |
| 心跳 | **WebSocket 协议层 ping/pong**：服务端 25s ping，连续 2 次无 pong `terminate`；ping/pong 不续期空闲计时 | 应用层 JSON ping | 用 ArkTS `WebSocketRequestOptions.pingInterval=25/pongTimeout=10`（API 21+）作为客户端 WS 心跳；运行时若系统忽略该选项，则由服务端 25s ping + 系统自动 pong + 空闲关闭兜底 |
| 空闲 | 认证后 120s 无**任何应用帧** → `close(1001,'idle timeout')` | 无兜底 | 1001 视为可恢复：按退避自动重连；另加客户端僵死兜底：>135s 无任何入站帧主动断开重连（`CLIENT_STALE_GUARD_MS`） |
| 断线/退避 | 桥接：`min(30s, 1s*2^attempt)` ±20% 抖动，认证成功后归零（bridge README §3.4） | 最多 5 次，抖动 +0..250ms | `nextBackoffDelay()`：1s→2s→…→30s（±20% 抖动，封顶 30s，不限次数）；`device.welcome` 后归零 |
| 终态关闭/错误 | 1008 认证失败；4000 同设备被新连接顶替；4001 设备记录已删除；错误码 `unauthenticated`/`forbidden`/`conflict` | 一律重连（会与顶替连接互踢） | 终态码/错误码停止自动重连并置 `offline`，其余按退避重连 |
| `bridge.route` | 仅桥接↔中继之间：`{"v":1,t:"bridge.route","to":"d:<id>","frame":"<host 帧原文>"}`；中继解包后把 `frame` 原样发给设备（`relay.ts` handleBridgeFrame） | 假定 hs 帧透传，但没有发起流程 | 手机只收发原始 `hs`/`e2e` 帧，不处理、不发送 `bridge.route`；主机 `host_hello`/`finish` 无 `to`，由桥接包装 |
| 重连握手起点 | 网关 `processControlFrame` 收 `ctrl device_connected` 才 `startReconnect` 并回 `hs host_hello`；中继从**设备**接收 ctrl 时校验 `deviceId` 后转交桥接（`relay.ts:995-1022`） | **未发 ctrl**（主机永远不会开始握手） | `SessionService.startHandshake()`：每次 `device.welcome` 后发 `{v:1,t:"ctrl",step:"device_connected",deviceId}`（无 `to`）；随后 `hs host_hello` → 回 `hs device_hello`（带 deviceId、无 to）→ `hs finish` → E2E 就绪 |
| 配对 finish | 网关 `device_confirm` 通过后自动 `confirmSas + finish`，返回 `t:"e2e"` 信封 `to:"pair:<pid>"`，内层 `res.result={deviceId,relayToken,hostFingerprint,deviceName}` | 手工校验字段 | 新增 `validatePairingPayload` 严格键集/格式校验，随后存入 Asset Store（token 不进 Preferences/日志） |

**契约备注（仅文档/产品口径，无阻塞性代码 bug；2026-12-18 核对真实源码）**：

1. **文档口径已修正（2026-12-18 p4-docs-fix）**：`DshMobile/packages/bridge/README.md` §3.2 与 `dsh-plugins/dsh-mobile-gateway/README.md` 已按真实代码改正——重连由**设备**在 `device.welcome` 后发 `ctrl device_connected` 发起；桥接不生成 ctrl，只透明转发并对无路由主机帧做 `bridge.route` 包装；若产品要求桥接自动发 ctrl 属后续改动（需 bridge 新增设备连接感知），不属现状。
2. **中继空闲 120s 强制断开（已写入 relay README §2.5，改法待决策）**：`relay/src/relay.ts` 认证后 120s 无应用帧即 1001 关闭，WS ping/pong 不续期；客户端需按 1001 重连（APP 已按 1001→退避重连处理），是否改为 WS pong 续期待产品决策（本任务未改代码）。
3. **QR 的 `relay` 语义已固化（protocol README §3.5）**：gateway `/manage/pairing/offer` 将配置/请求体的 `relay` 原样写入 QR（不规范化）；当前 e2e 实际产出为带部署路径前缀的基础地址 `wss://relay.placeholder.invalid/dsh-mobile/v1/ws`（`DshMobile/e2e/run-e2e.mjs:55,325,676-681`），配对向量为完整端点 `wss://relay.example.test/v1/ws/pair`。客户端须同时兼容两种写法；APP 实现见 `Protocol.ets:1610-1628`（`relayBaseUrl`/`pairEndpointFromRelay`/`deviceEndpointFromPairing`）与 `RelayClient.ets:111-116`（仅接受 `wss://`）。
4. **兼容性备注**：中继会消费 `pair.hello`，网关 `e2e/service.ts:315-324` 只接受 `pair`/`hs`/`ctrl`/`e2e`；若后续中继改为不消费 pair.hello，网关需同步接受 `t:"pair.hello"`（当前不需要改）。

### 1.2 协议 v1（`DshMobile/packages/protocol`，P2b）

- 方法白名单 7 个：`session.list/create/history/prompt/await/voice.transcribe/attachments.get`；`session.events` 仅预留（不收发）。
- `session.history`：请求 `{sessionId,beforeSeq?,limit?}`；结果 `{items,hasMore,nextCursor?:number|null}`；APP 校验并按升序展示，详情页「加载更早消息」用 `nextCursor` 作为下一页 `beforeSeq`。
- `attachments.get`：请求 `{sessionId,attachmentRef,maxBytes?}`（`sessionId` 必填、引用字符集/无 `/` 无 `..`）；结果 `{attachmentRef,mediaType,data,size}`，APP 校验 `size` = 解码长度 + 图片 magic bytes。
- `session.await`：请求 `{sessionId,afterSeq?,timeoutMs?}`；结果 `{status,state,items,truncated?}`。`status` 只允许 `idle|input-required|timeout`；`state` 仅按**不透明安全串**（1..128B）校验形状，**APP 不解析其内部结构**（测试断言了形状与不解析）；`truncated` 严格布尔。
- 错误对象：`{code,message,retryable,retryAfterMs?}`；14 个错误码 + 固定 message 目录（与 `protocol/src/constants.ts` 逐字一致）；`retryable` 仅 `conflict` 可覆写；`retryAfterMs` 1..24h；未知字段拦截。
- 投影：`ProjectedMessage` 含 `text/requestId?/truncated?/interrupted?/attachments?/images?`；`images` 仅 assistant 可带；`requestId` 必须 16B base64url（22 字符），否则拦截；`turn_end.reason` 固定四枚举 `completed|failed|cancelled|interrupted`。`turn_end` 目前只校验/保留，不单独渲染 UI（缺口，见 §7）。
- 严格键集：外层信封、内层 req/res/evt、请求参数、prompt content 均拦截未知字段；`session.prompt` 至少一段非空白文本或一张图片；图片校验标准 base64 + magic + 大小/数量。
- 控制面帧：`{v:1,t:"ctrl",step:"device_connected"|"device_disconnected",deviceId}` 严格键集校验（`validateControlFrame/makeControlFrame`），重连握手由 APP 发 `device_connected`。

---

## 2. 目录结构

```text
DshMobile/apps/harmony/
  AppScope/app.json5 / build-profile.json5 / oh-package.json5 / hvigorfile.ts / hvigor/
  entry/src/main/module.json5                仅 INTERNET + MICROPHONE（含使用理由）
  entry/src/main/ets/
    entryability/EntryAbility.ets
    pages/PairPage.ets                       粘贴/手输二维码 JSON、PC 指纹+SAS 确认、重试（不显示 token）
    pages/SessionListPage.ets                全部会话/最后活动/运行或离线标记/刷新/分页/新建
    pages/SessionDetailPage.ets              按 seq 历史、加载更早、图片占位+数量、状态条、三入口、朗读
    pages/SettingsPage.ets                   语音三态、在线开关（默认关）、回复朗读 关/手动/自动、设备管理、脱敏日志开关
    components/{MessageBubble,Composer,VoiceRecorder,ImagePicker,StatusBanner}.ets
    services/RelayClient.ets                 真实 WSS/TLS：device.hello→device.welcome、pair.hello、WS 心跳选项、
                                             僵死兜底、1s→30s 抖动退避、终态关闭码判定（不记 token）
    services/RelayLogic.ets                  （纯逻辑）首帧 hello 构造、允许帧类型、退避、僵死判定、关闭码/错误码终态（主机可测）
    services/E2EClient.ets                   QR 配对设备侧 + 重连设备侧握手、会话信道封装
    services/SessionService.ets              只发 req、id↔res、requestId 幂等、await 状态机（不解析 state）、
                                             ctrl device_connected 发起、hs 处理、结果严格校验
    services/VoiceService.ets                上行 WAV+voice.transcribe；下行 Core Speech Kit 离线 TTS
    services/ImageService.ets                ≤2048px / JPEG 0.85 / 去 EXIF/GPS / 限额；PixelMap/ImagePacker 逐轮释放
    model/ImageDraft.ets                     （纯逻辑）上行草稿预览 data URL、字节文案、限额汇总、追加/移除（主机可测）
    model/AudioFormat.ets                    （纯逻辑）WAV 头/时长/60s 上限、PCM 累积器（深拷贝）、录音状态机（主机可测）
    services/KeyStore.ets                    HUKS X25519 静态密钥、Asset Store token、Preferences 非敏感设置+
                                             待确认元数据+seq 游标（无正文）
    services/DiagLog.ets                     脱敏诊断输出管线（hilog，白名单字段）
    model/Protocol.ets                       协议模型/严格校验/结果校验/信封/AAD/nonce/seq/重放/密钥派生/配对/重连/端点推导
    model/Session.ets                        会话视图、待确认元数据+seq 游标序列化、历史合并、乐观消息对账、重试规则
    model/Message.ets                        消息状态机与投影→本地消息
    model/AppState.ets                       页面状态快照
    store/AppStore.ets                       全局状态与服务编排：启动恢复、自动朗读、图片重试、诊断开关
    common/Errors.ets / Limits.ets           错误码目录/限额/KDF 字符串
    common/Diagnostics.ets                   （纯逻辑）诊断行构造与安全词白名单（拒 token/正文）
    crypto/HarmonyCrypto.ets                 鸿蒙密码原语适配器（X25519 不降级）
    crypto/HuksX25519Params.ets              （纯逻辑）HUKS X25519 协商参数集构造/raw32 输入校验/错误码映射（主机可测）
    crypto/X25519Codec.ets                   （纯逻辑）X25519 raw 32B ↔ X.509 SPKI DER 编解码（主机可测）
  test/
    run-host-tests.mjs                       复制纯逻辑 .ets→.ts → tsc → node（含 RelayLogic/Session/Diagnostics/ImageDraft/AudioFormat/X25519Codec/HuksX25519Params）
    host/adapter.ts                          Node crypto 适配器（仅测试）
    host/run-vectors.ts                      281 项：原 238 项 + 21 项 relayToken canonical/存储 + 22 项 WAV/PcmAccumulator/状态机
  entry/build/default/outputs/default/entry-default-signed.hap   # 当前 signed HAP
  entry/build/default/outputs/default/entry-default-unsigned.hap # 未签名中间件
  design/icon/                                                   图标源脚本/SVG/预览/证据
```

ArkTS 严格模式；`build-profile.json5` 的 product default 沿用既有 `signingConfig: "default"`，签名材料由本机管理且不入库（具体签名信息不写入 README）。APP 源码无 `Buffer`/`node:`/`require`（仅 `ArrayBuffer` 标准类型）；`test/host` 才用 `node:crypto`。

---

## 3. 构建与验证（命令原文 + exit code + 产物）

工作目录：`<workspace>\DshMobile\apps\harmony`

### 3.0-cand 2026-12-19 19:28 下一版 A–F 候选 signed HAP（0.2.0 / versionCode 2，待 协调方 定版）

依据：`DshMobile/docs/下一版-AF最终HAP构建与验证-20261219.md`（全量 A–F 合并：p27 D/E/F、p30 B 扫码/剪贴板/8 位口令 UI、p31 C ArkTS PAKE、p23 残余修复等）。

```powershell
# cwd: DshMobile/apps/harmony
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon -p product=default
# exit code 0（2026-12-19 19:28:21 +08:00）
# > hvigor BUILD SUCCESSFUL in 27 s 643 ms
# 33 tasks in total: 27 executed, 6 up-to-date
```

| 项 | 值 |
|---|---|
| 候选 signed HAP | `entry/build/default/outputs/default/entry-default-signed.hap` |
| 大小 / SHA-256 | **1,585,171 bytes** / **`1488C47B126C3966C5AA5F8C90DFF1AD81C1FCF4BB6DD9176E0B9EFAEAC0F5DB`** |
| 冻结副本 | `releases/dshmobile-0.2.0-signed-1488C47B.hap`（大小/SHA-256 一致） |
| 版本 | `versionName=0.2.0` / `versionCode=2`（HAP `module.json`、`pack.info`、`ets/modules.abc` 均核对） |
| 验签 | `hap-sign-tool verify-app` exit 0：`profile type is: debug`、`verify codesign success`、`Digest verify result: true`、`verify permission sign success`、`verify: Verify success`、`verify-app success` |
| 敏感扫描 | `scan_hap_sensitive.py` exit 0：15 个 ZIP 条目 / 16 类模式 / `total_hits 0` |
| 图标核对 | `verify_hap_icons.py` exit 0：`result: PASS`、`errors: []` |
| 权限 | 仅 `INTERNET` + `MICROPHONE`（无 CAMERA、无 READ_PASTEBOARD） |
| 主机测试 | host **472/472**；protocol **73/73**；gateway **58/58**；relay **26/26**；bridge **22/22**；pairing-tool **12/12**（全部 exit 0） |
| 构建属性 | debug 签名，含 `ets/sourceMaps.map`（465,713 B）；与基线 E18A55B2 一样含 sourceMaps，**release 未做** |
| 当前状态 | **候选待 协调方 定版；未连 CH-B/真机；未发布**；可进入维护窗/CH-B 验证（按审批流程）；当前交付基线 E18A55B2 与回滚副本未改 |

### 3.0 2026-12-19 13:17 窗8残余修复后的 signed HAP（当前交付）

依据：`DshMobile/docs/窗8残余问题修复-20261219.md`（`p23-app-reconnect-residuals`：① 配对后首连等 800ms + 1008/unauthenticated 按 500/1500ms 最多 2 次重试（4001 不重试），② `SessionChannel.encryptInner` 发送帧 Promise 队列串行化修复 seq 并发复用 + `session.list` 超时自动重试 1 次保留旧列表）。**未真机复验**。

```powershell
# cwd: DshMobile/apps/harmony
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon -p product=default
# exit code 0（2026-12-19 13:17 +08:00）
# > hvigor BUILD SUCCESSFUL in 1 min 1 s 104 ms
# 33 tasks in total: 17 executed, 16 up-to-date
```

| 项 | 值 |
|---|---|
| 当前 signed HAP | `entry/build/default/outputs/default/entry-default-signed.hap` |
| 大小 | **1,294,366 bytes** |
| SHA-256 | **`E18A55B2F579CFE5E10C4C29B8617DD923CA1DB26DDB60D07066C76BDDA1C5F1`** |
| 未签名中间件 | `entry/build/default/outputs/default/entry-default-unsigned.hap`，1,246,518 bytes，SHA-256 `20A4E1F74B190D75256608AD7D16C4C8802D0B25FF98E014D837BFDF501E2D89`（非发布物） |
| 验签 | `hap-sign-tool verify-app` exit 0：`verify codesign success`；`Digest verify result: true, DigestAlgorithm: SHA-256`；`verify permission sign success.`；`verify: Verify success`；`verify-app success` |
| 脱敏复扫 | 14 个 ZIP 条目、16 类模式：`total_hits 0` |
| HAP 内图标核对 | `result: PASS`、`errors: []` |
| 冻结副本 | `releases/dshmobile-0.1.0-signed-E18A55B2.hap`，1,294,366 bytes，SHA-256 与构建输出一致 `E18A55B2F579CFE5E10C4C29B8617DD923CA1DB26DDB60D07066C76BDDA1C5F1` |
| 主机侧测试 | `node DshMobile\apps\harmony\test\run-host-tests.mjs` exit 0：`total 358 / passed 358 / failed 0`（原 340 项不回归 + 18 项新增：首连恢复 11、SessionChannel 并发 3、列表超时 4） |
| 修复内容 | ① `model/ReconnectLogic.ets` + `store/AppStore.ets`：配对成功后等 800ms 首连；瞬时 `terminal 1008 unauthenticated` 自动退避 500ms→1500ms 最多 2 次，重试期 UI「正在连接…」不写红字，重试耗尽/4001 才最终报错；`connectInFlight`/live 状态防并发重复 connect。② `model/Protocol.ets` `SessionChannel.sendQueue` 串行化加密发送；`model/SessionListLogic.ets` + `AppStore.refreshSessions`：timeout 自动重试 1 次（600ms，保留旧列表），原 `rate_limited` 逻辑不变 |
| 当前状态 | **当前交付版（debug 签名；release 未做）**；**未真机复验**；窗8 真机装机/证据版为 `F22194EC…`（下一节，窗5观察项修复版） |

### 3.0a 2026-12-19 09:10 窗5观察项修复后的 signed HAP（窗8 真机装机/证据版，历史留档）

依据：`DshMobile/docs/窗5观察项修复说明-20261219.md`（`p15-observations-fix`：① 配对确认安全截止/倒计时/超时提示；② `session.list` 限流退避/保留旧列表/空态修正）。**未真机复验**（协调方裁定可随生产窗/末次真机顺带验）。

```powershell
# cwd: DshMobile/apps/harmony
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon -p product=default
# exit code 0（2026-12-19 09:10:15 +08:00）
# > hvigor BUILD SUCCESSFUL in 30 s 550 ms
# 33 tasks in total: 17 executed, 16 up-to-date
```

| 项 | 值 |
|---|---|
| 当前 signed HAP | `entry/build/default/outputs/default/entry-default-signed.hap` |
| 大小 | **1,275,364 bytes** |
| SHA-256 | **`F22194EC4BA6844F0400DE5FAC650F425D50493AFC05E947A259321844D73AD3`** |
| 未签名中间件 | `entry/build/default/outputs/default/entry-default-unsigned.hap`，1,229,208 bytes，SHA-256 `0A45B267F141973DB55305017F31B04E858D792288EC827EE78F64DBF6A89271`（非发布物） |
| 验签 | `hap-sign-tool verify-app` exit 0：`Digest verify result: true, DigestAlgorithm: SHA-256`；`verify permission sign success.`；`verify: Verify success`；`verify-app success` |
| 脱敏复扫 | 14 个 ZIP 条目、16 类模式：`total_hits 0` |
| HAP 内图标核对 | `result: PASS`、`errors: []` |
| 冻结副本 | `releases/dshmobile-0.1.0-signed-F22194EC.hap`，1,275,364 bytes，SHA-256 与构建输出一致 `F22194EC4BA6844F0400DE5FAC650F425D50493AFC05E947A259321844D73AD3` |
| 主机侧测试 | `node DshMobile\apps\harmony\test\run-host-tests.mjs` exit 0：`total 340 / passed 340 / failed 0`（原 310 项不回归 + 30 项新增：配对确认窗口 17、会话列表限流/空态 13） |
| 修复内容 | ① `model/PairingLogic.ets`：确认安全截止 `min(pair 连接建立+110s, QR exp)`、1s 倒计时、relay 1001/idle timeout 映射为超时文案；② `model/SessionListLogic.ets`：`rate_limited` 优先 `retryAfterMs`，否则 1s→2s→4s、最多 3 次、上限 8s；失败保留旧列表；空态仅在"无列表+未加载+无错误"时显示 |
| 当前状态 | **当前交付版（debug 签名；release 未做）**；**未真机复验**（协调方裁定可随生产窗/末次真机顺带验）；窗5 真机装机/证据版为下一节 `B35D2C8D…`（历史留档） |

### 3.0b 2026-12-19 窗4 app 缺陷修复后的 signed HAP（窗5 真机装机/证据版，历史留档）

依据：`DshMobile/docs/CH-B-真机窗口回执-20261219-窗4.md`（缺陷 ①–④）。详见 `DshMobile/docs/窗4app缺陷修复说明-20261219.md`。

```powershell
# cwd: DshMobile/apps/harmony
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon -p product=default
# exit code 0（2026-12-19 08:36:07 +08:00）
# > hvigor BUILD SUCCESSFUL in 23 s 495 ms
# 33 tasks in total: 17 executed, 16 up-to-date
```

| 项 | 值 |
|---|---|
| 窗5 证据版 signed HAP | `entry/build/default/outputs/default/entry-default-signed.hap`（窗5 装机） |
| 大小 | **1,244,168 bytes** |
| SHA-256 | **`B35D2C8DC9CAD95B2491028BEC6B327FF9B0F1F87AB1DEFDFE0379941464E0F4`** |
| 未签名中间件 | `entry/build/default/outputs/default/entry-default-unsigned.hap`，1,198,420 bytes，SHA-256 `C13D2EFF9AE4DA7B8D14F58B869B837685C4F9420AE60D6EFB78B55C67824A04` |
| 验签 | `java -jar "C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\lib\hap-sign-tool.jar" verify-app -inFile <signed.hap> -outCertChain <tmp>/chain.cer -outProfile <tmp>/profile.p7b` exit 0：`Digest verify result: true, DigestAlgorithm: SHA-256`；`verify permission sign success.`；`verify: Verify success`；`verify-app success` |
| 脱敏复扫 | `python DshMobile\apps\harmony\design\icon\scan_hap_sensitive.py <signed.hap>` exit 0：`hap_bytes 1244168 / zip_entries_scanned 14 / pattern_classes 16 / total_hits 0` |
| HAP 内图标核对 | `python DshMobile\apps\harmony\design\icon\verify_hap_icons.py <signed.hap>` exit 0：`result: PASS`、`errors: []` |
| 冻结副本 | `releases/dshmobile-0.1.0-signed-B35D2C8D.hap`，1,244,168 bytes，SHA-256 与构建输出一致 `B35D2C8DC9CAD95B2491028BEC6B327FF9B0F1F87AB1DEFDFE0379941464E0F4` |
| 主机侧测试 | `node DshMobile\apps\harmony\test\run-host-tests.mjs` exit 0：`total 310 / passed 310 / failed 0`（原 281 项不回归 + 29 项新增：图片 content 形状/schema 13、配对静默/错误容忍 8、errorText 清理 8） |
| 修复①（P-05/P-13） | **根因非 app/gateway/protocol**：window-04 隔离栈 MOCK 模型 `input:[text]`（无图像输入能力），真实 Host 以 `MODEL_DOES_NOT_SUPPORT_IMAGES` 拒绝（网关映射 `invalid_argument`，内层 payload 74B 与窗4一致）。headless 同一图片 content：`input:[text]` → `invalid_argument(bytes 74)`；`input:[text, image]` → `accepted` + history user `attachments=1`。app 抽出 `ImageDraft.buildImagePromptContent` 纯函数并接入 `AppStore.sendImages`；**window-05 隔离栈需把 MOCK 模型改为 `input: [text, image]`**（窗脚本不在本轮写权限内） |
| 修复②（配对 >25s） | `RelayLogic.shouldEnableClientHeartbeat('pair')=false`：`RelayClient` 配对通道 `pingInterval/pongTimeout=0`（仅 device 通道启用）；配对通道不启用 135s 看门狗；`AppStore.onRelayError` 配对阶段忽略瞬态 `invalid_argument/rate_limited/peer_offline/internal`，致命错误仍 failed |
| 修复③（errorText 粘滞） | 新增 `model/UiLogic.ets`：消息状态推进到 submitted/replied/input-required、刷新/新建/历史/附件成功、切换会话、用户再次输入时清空；`Composer.onTextChange` → `AppStore.noteUserEditing` |
| 修复④（键盘空白） | `EntryAbility` 设 `KeyboardAvoidMode.RESIZE`（取代默认 OFFSET 整页上推）；**真机 PASS（窗5：header/消息列表/输入栏/键盘同屏，`p12-keyboard-open-redacted.jpeg`）** |
| 窗5 真机结果（历史） | 本版 signed HAP（`B35D2C8D…`，1,244,168 B，debug）为**窗5 装机/证据版**：配对 SAS 等待 72.7s → 配对成功；P-05/P-13 图片上行 PASS；P-14 真实 SenseVoice 转写 PASS；P-12 文字（MOCK）PASS；P-17 idle 重连 PASS；errorText/键盘 PASS。**未验**：P-15 assistant 图片下行（MOCK 不产图）、P-16 自动朗读、P-04 未配对/权限拒绝路径、P-17 手机主动断网/切网、真实模型回合；**观察项①②已修复并重建当前 signed HAP `F22194EC…`（未真机复验）**；**release 未做**。完整状态见 [`MVP验收状态-20261219.md`](../../docs/MVP验收状态-20261219.md) 与 [`窗5观察项修复说明-20261219.md`](../../docs/窗5观察项修复说明-20261219.md) |

### 3.1 2026-12-19 P-13 relayToken + 录音修复后的 signed HAP（历史留档）

```powershell
# cwd: DshMobile/apps/harmony
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon -p product=default
# exit code 0（2026-12-19 08:00:53，增量；CompileArkTS 执行、PackageHap/SignHap 重新执行）
# > hvigor BUILD SUCCESSFUL in 39 s 325 ms
# 33 tasks in total: 17 executed, 16 up-to-date
```

产物：

| 项 | 值 |
|---|---|
| 当前 signed HAP | `entry/build/default/outputs/default/entry-default-signed.hap` |
| 大小 | **1,240,951 bytes** |
| SHA-256 | **`F8FB612AEECBEC4A389A19658E9EAC69457D944823EABCCE0B4B79E5CADE30AC`** |
| 构建时刻 | 2026-12-19 08:00:53 +08:00 |
| 验签 | `java -jar "C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\lib\hap-sign-tool.jar" verify-app -inFile <signed.hap> -outCertChain <tmp>/chain.cer -outProfile <tmp>/profile.p7b` exit 0：`Digest verify result: true, DigestAlgorithm: SHA-256`；`verify permission sign success.`；`verify: Verify success`；`verify-app success`（临时证书链/profile 已删除，未落盘） |
| 脱敏复扫 | `python DshMobile\apps\harmony\design\icon\scan_hap_sensitive.py <signed.hap>` exit 0：`hap_bytes 1240951 / zip_entries_scanned 14 / pattern_classes 16 / total_hits 0` |
| HAP 内图标核对 | `python DshMobile\apps\harmony\design\icon\verify_hap_icons.py <signed.hap>` exit 0：`result: PASS`、`errors: []`（新图标保持） |
| 未签名中间件 | `entry/build/default/outputs/default/entry-default-unsigned.hap`，1,189,668 bytes（本轮中间件） |
| 冻结副本 | `releases/dshmobile-0.1.0-signed-F8FB612A.hap`，1,240,951 bytes，SHA-256 与构建输出一致 `F8FB612AEECBEC4A389A19658E9EAC69457D944823EABCCE0B4B79E5CADE30AC` |
| 修复 | relayToken：`KeyStore.saveRelayToken/loadRelayToken` 改按 canonical 32B 无填充 base64url（43 字符）校验并保存原串；`RelayLogic.decodeCanonicalRelayToken/isCanonicalRelayToken/encodeRelayTokenStorage/decodeRelayTokenStorage`；`Protocol.isValidBase64UrlId/hashRelayToken` 补 canonical 重编码校验；`Protocol.validateWav` 块大小/采样参数改按小端（对齐 protocol 包 `readUInt32LE`）并补 blockAlign/数据对齐校验。录音：`VoiceRecorder` 深拷贝 readData 数据块、不回调内 stop/release、墙钟 60s + 1,920,000B 双上限、空数据明确报错、状态机；`SessionDetailPage.onRecorded` 先构 WAV 再判未配对/离线并明确提示；`VoiceService.buildWav` 复用 `model/AudioFormat.ets` |
| 主机侧测试 | `node 'DshMobile\apps\harmony\test\run-host-tests.mjs'` exit 0：`total 281 / passed 281 / failed 0`（原 238 项不回归 + 21 项 relayToken + 22 项 WAV/PcmAccumulator/状态机） |
| 当时状态（历史，已被后续版本取代） | signed HAP 已就绪（沿用 product=default，内置 `buildMode=debug` / profile type=debug）；未安装、未连接设备；**P-04 录音真机行为（权限→采集→60s 自动停/手动停→WAV→转写中/错误可重试）与 relayToken 配对收尾/P-01→P-11 全链路待下一 CH-B 窗口复验** |

**根因/证据/改动/测试/新 HAP/待验项**：见 `DshMobile/docs/relayToken与录音修复说明-20261219.md`。

### 3.1b 上一版：2026-12-19 HUKS X25519 参数集/输入修复后的 signed HAP（历史留档）

```powershell
# cwd: DshMobile/apps/harmony
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon -p product=default
# exit code 0（2026-12-19 07:37:22，增量；CompileArkTS 执行、PackageHap/SignHap 重新执行）
# > hvigor BUILD SUCCESSFUL in 20 s 724 ms
# 33 tasks in total: 17 executed, 16 up-to-date
```

产物：

| 项 | 值 |
|---|---|
| 当前 signed HAP | `entry/build/default/outputs/default/entry-default-signed.hap` |
| 大小 | **1,208,995 bytes** |
| SHA-256 | **`55CA67171CED9ECD815BA97F6F575860CC490125FED2FE795B4CC15D8D0C7E9E`** |
| 构建时刻 | 2026-12-19 07:37:22 +08:00 |
| 验签 | `java -jar hap-sign-tool.jar verify-app -inFile … -outCertChain <tmp> -outProfile <tmp>` exit 0：`Digest verify result: true, DigestAlgorithm: SHA-256`；`verify permission sign success.`；`verify: Verify success`；`verify-app success`（临时证书链/profile 已删除，未落盘） |
| HAP 内 `module.json` | `bundleName=com.dshmobile.app`；`app.icon=$media:layered_image`；`ability.icon=$media:layered_image`；`startWindowIcon=$media:startWindowIcon`；权限仍为 INTERNET + MICROPHONE |
| 脱敏复扫 | `python DshMobile\apps\harmony\design\icon\scan_hap_sensitive.py <signed.hap>` exit 0：14 个 ZIP 条目 / 16 类模式 / **0 命中**（文本全文 UTF-8/UTF-16LE/Latin-1 解码 + 二进制 ASCII/UTF-16LE 可打印串提取） |
| HAP 内图标核对 | `python DshMobile\apps\harmony\design\icon\verify_hap_icons.py <signed.hap>` exit 0：`PASS`；6 个 media 条目；新图标已入包；`old_jmail_icon_hash_hits=[]`；app_icon/icon/startWindowIcon 与源 hash 精确一致；分层图由工具链重编码为 512×512 |
| 未签名中间件 | `entry/build/default/outputs/default/entry-default-unsigned.hap`，1,166,318 bytes，SHA-256 `8CC45EC87744D86643E0C8EED5E1567F0A5249C3A035E5E6D53C8F1F3D9EE6BB` |
| 上一版（仅留档，不再作当前装包） | p11 X25519 编码修复轮 signed HAP：1,192,934 bytes，SHA-256 `D69A038CFB24F7BC37F40653FCE6D9A8F0DB9FCBAC07B93749EACFACA3C0688C`（window-02 真机已装，P-01 失败于 HUKS updateSession -19） |
| 冻结旧签名副本 | `releases/dshmobile-0.1.0-signed-795ED2C0.hap`，887,380 bytes，SHA-256 `795ED2C09F2094F0DE0C96F9B421AD4AF8679BCF4671B56B64CD4BEC69E22556`（未改动，留档） |
| 当时状态（历史，已被后续版本取代） | signed HAP 已就绪（沿用 product=default，内置 `buildMode=debug` / profile type=debug）；未安装、未连接设备；真机 P-01 复验待下一 CH-B 窗口（需重新 coord_apply） |

**图标设计、完整命令与逐项证据**：见 `DshMobile/docs/应用图标设计说明.md`；生成脚本与预览在 `design/icon/`。
**本轮 HUKS X25519 参数集/输入修复根因/依据/测试/新 HAP**：见 `DshMobile/docs/HUKS-X25519参数集修复-20261219.md`；上一轮软路径编码修复见 `DshMobile/docs/X25519编码修复说明-20261219.md`。

> 签名与装包路径见 `DshMobile/docs/HAP签名与装包路径.md`（其中 2026-12-18 的“未签名/无 signingConfigs”为历史状态；当前状态以本节与图标设计说明为准）。

主机侧契约/向量校验（工作目录工作区根）：

```powershell
node 'DshMobile\apps\harmony\test\run-host-tests.mjs'
# exit code 0
# tsc compile (ArkTS 纯逻辑原样复制为 .ts，含 crypto/X25519Codec.ets、crypto/HuksX25519Params.ets、model/AudioFormat.ets) → PASS
# { "suite": "x25519-hkdf-sha256-aes256gcm-v1", "total": 281, "passed": 281, "failed": 0 }
```

用例构成：原 76 项向量/状态机 + 110 项契约用例 + 16 项 B-15 ImageDraft + 19 项 X25519 公钥编码 + 17 项 HUKS 参数集/输入格式/错误码映射 + **21 项 relayToken canonical/存储编解码（P-10 修复）** + **22 项 WAV/PcmAccumulator/录音状态机（P-04 修复）** = 281，全部通过；原 238 项无回归。HUKS 用例（纯函数，不伪造真机调用）：init/update 共用完整属性集（键序 `algorithm,purpose,keySize,digest,padding,blockMode,derivedAgreedKeyStorageFlag`，值 `101,256,256,0,0,2,3`）；d.ts tag 数值（`0x20000001..0x20000006/0x2000001d`）；HUKS update inData 仅接受 raw 32B（44B SPKI DER 被拒为 `key_invalid`，反证 window-02 失败根因）；错误码 `-19` → `invalid_key_info`（以及 -17/-18/-13/-30/12000018/12000012/未知码）映射。X25519 编码用例：SPKI 长度 44 / 固定前缀 `302a300506032b656e032100` / 尾 32B 等于 protocol 向量 raw 公钥；包装结果可被 Node `crypto.createPublicKey({key:der,format:'der',type:'spki'})` 解析，JWK `x` 导出 raw 与向量一致，且用向量对端私钥 `diffieHellman` 得到的共享秘密等于向量；反向提取与 raw/SPKI 两种输入归一一致；raw 32B 直接当 DER/SPKI 被 OpenSSL 拒绝（反证原缺陷）；错误长度（0/1/31/33/43/45/64）与错误前缀/错误 OID 均抛 `key_invalid`。契约用例（原 76 项全部保持通过）：

- relay token：Node 独立复算 `base64url(SHA-256("dsh-mobile/v1|relay-token|"||raw32B))` 与 `Protocol.hashRelayToken`、向量一致；43 字符 canonical；短 token 拦截。
- 首帧 hello：`device.hello` 精确键集 `v,t,deviceId,token` 与序列化字节；`pair.hello` 精确键集；deviceId 符合中继 safeId；token 符合中继 safeTokenString。
- 心跳/帧形状：设备允许帧类型只 `e2e/ctrl/hs`、`ping` 被拒；WS 心跳 25s/pong 10s（≤ ping）；中继空闲 120s + 客户端 135s 僵死判定；退避 1s/2s/…/30s 封顶与 ±20% 抖动（固定随机源验证 800/1000/1200ms）；终态关闭码 1008/4000/4001 与错误码 unauthenticated/conflict 判定。
- 重连握手：`ctrl device_connected` 精确键集（无 `to`）、`disabled/extra/错误 step/短 deviceId/错误 v` 拦截；`hs device_hello` 带 deviceId（中继绑定）且无 `to`；`hs host_hello` 无 deviceId/to；配对 `pair device_hello` 形状。
- 协议结果：`session.history` `hasMore` 必填、`nextCursor` number/null/省略、字符串/负数/超 50 项拦截；`attachments.get` 缺 sessionId 拦截、路径引用拦截、结果 size 不匹配/错 magic 拦截；`session.await` truncated 严格布尔、state 不透明形状（空格/超长拦截）、三态 status；`projection` interrupted/images/requestId 22 字符；turn_end 四枚举；`retryAfterMs` 0/超 24h 拦截、非 conflict 覆写 retryable 拦截；未知字段拦截；空 prompt 拦截、仅图片接受、图片 magic 拦截。
- 端点推导：完整 pair URL / 基础地址（带或不带尾斜杠）→ `/v1/ws/pair` 与 `/v1/ws/device`。
- 本地状态：待确认元数据 upsert/去重/移除、元数据+游标序列化不含正文/token、游标替换、乐观消息按 requestId 去重、历史确认/助手后置判断、重试规则（replied/input_required 不可重试）。
- 脱敏诊断：白名单字段 `ts,event,result,bytes,durationMs`；含空格/43 字符 token 样文本被替换为 `invalid` 且不落行；负数钳到 0。
- B-15 ImageDraft（16 项）：`previewDataUrl` 输出 `data:<mediaType>;base64,<b64>`、空 mediaType 回退 `image/jpeg`；`formatByteSize` 的 B/KB/MB 文案；`summarizeDraft` 张数/总大小/`canSend`（空、超 4 张、单张超 4MiB、合计超 8MiB 均 false）；`appendDraftImages` 不修改入参、封顶 4 张、跳过单张/合计超限项；`removeDraftImageAt` 按索引移除且越界安全；Limits 与 §6.5 常量一致（4 张/4MiB/8MiB/2048px/q85）。

**未在测试中执行（诚实标注）**：不是 ArkTS 运行时；密码原语用 Node 适配器；HAP 内 `HarmonyCrypto`/`KeyStore`/`RelayClient`/`VoiceService`/`ImageService` 只过编译期类型/syscap 检查；ImageDraft 只验纯逻辑，ArkUI `Image` 渲染与 `PhotoViewPicker`/`ImagePacker` 压缩未在真机运行；未连真机/模拟器/真实 relay。

---

## 4. SDK / 工具链（沿用并复核）

| 项 | 值 |
|---|---|
| DevEco Studio | `C:\Program Files\Huawei\DevEco Studio`（26.0.1.450） |
| SDK | `DEVECO_SDK_HOME = …\sdk`，OpenHarmony ETS API 26（platform 26.0.1） |
| hvigor | 6.26.22；ohpm 26.0.1.220；bundled node v24.14.1 |
| 编译基线 | compatibleSdkVersion 5.0.0(12)，targetSdkVersion 26.0.0，runtimeOS HarmonyOS |
| WS 心跳选项 | `WebSocketRequestOptions.pingInterval/pongTimeout` 为 API 21+（d.ts 声明）；API 12–20 运行时是否忽略需真机确认（见 §8） |

X25519 结论（2026-12-19 p12-huks-params-fix 更新）：CryptoArchitectureKit `createAsyKeyGenerator('X25519')` / `createKeyAgreement('X25519')` 与 HUKS `HUKS_ALG_X25519` + `HUKS_KEY_PURPOSE_AGREE` 均被 ArkTS 编译接受（HAP 构建 exit 0，仅既有 deprecated/syscap 告警）。CH-B window-01 真机已证 HUKS gen/export ret=0；软路径对 raw 32B 调 `convertKey` 被 HCF `d2i_PUBKEY` 拒绝 → p11 包装为 44B X.509 SPKI DER 后导入。CH-B window-02 真机证实 **软路径 SPKI 包装已生效（`d2i_PUBKEY`/`ConvertAlg25519` 0 命中）**，失败点是 HUKS 静态协商 `updateSession` 返回 **-19（HKS_ERROR_INVALID_KEY_INFO）**：HUKS X25519 协商的 inData 与导出公钥都必须是 **raw 32B**（`GetHksPubKeyInnerFormat → TranslateToInnerCurve25519Format` 对非 32B 返回 -19；`Curve25519ToX509PublicKey` 直接复制 32B），p11 在 HUKS update 传 44B SPKI DER 正是触发点。p12 修复：update inData 回 raw 32B；init/update 用官方 X25519 样例完整 properties（增补 DIGEST=NONE/PADDING=NONE/BLOCK_MODE=CBC，DERIVED=KEY_EXPORT_ALLOWED）；finish 按官方 DH 导出模式传空 properties/inData，`outData` 校验 32B。主机侧 238/238 通过。**修复后的运行时 API 行为仍待真机 P-01 复验**；失败仍报 `key_invalid`/`huks_error`/`x25519_unsupported`，不降级 P-256。详见 `DshMobile/docs/HUKS-X25519参数集修复-20261219.md`。

---

## 5. 变更清单（2026-12-18 p5 / 2026-12-19 p11-app-icon / p11-x25519-fix / p12-huks-params-fix / p13-pair-voice-fix）

| 文件 | 改动 |
|---|---|
| `model/Protocol.ets` | + 严格键集/枚举校验；`validateRequestParams`、`validatePromptContent`、`validateProjectedItem/Image`、`validateResult`（7 方法）、`validateControlFrame/makeControlFrame`、`validateRelayErrorFrame`、`validatePairingPayload`、`TURN_END_REASONS/AWAIT_STATUSES/CONTROL_STEPS`；端点推导 `relayBaseUrl/pairEndpointFromRelay/deviceEndpointFromPairing`（兼容完整端点/基础地址）；`awaitStateIsOpaque` 验收辅助 |
| `model/Session.ets` | + `SeqCursor/PendingState`、`upsertPendingMeta/removePendingMeta`、`parsePendingState/serializePendingState`、`setSeqCursor`、`historyConfirmsRequest/historyHasAssistantAfter`、`canRetryState`；`mergeHistory` 按 requestId 去重乐观消息 |
| `model/AppState.ets` | + `historyHasMore/historyNextCursor` |
| `services/RelayLogic.ets`（新） | 纯逻辑：hello 构造、允许帧类型、退避、僵死判定、终态关闭/错误码、中继常量（主机可测） |
| `services/RelayClient.ets` | 重写：等 `device.welcome` 才认证；`pair.hello`；去 JSON ping；WS ping/pong 选项 + 135s 僵死兜底；1s→30s ±20% 退避（成功归零）；终态不重连；中继错误帧回调；配对通道不自动重连；诊断回调（仅事件/结果/字节） |
| `services/SessionService.ets` | `device.welcome` 后发 `ctrl device_connected`；hs host_hello/finish 处理与 `deviceId` 绑定；中继层 `authenticated` 对外映射为 `open`（E2E 就绪才 `authenticated`）；relay 错误帧拦截在途请求 + 握手重试；`unwrap` 调用 `validateResult`；`await.state` 不解析；`sendContent/retryContent` 支持图片重试；`replied` 不重发；`onMessageState` 带 requestId；诊断时长记录 |
| `services/DiagLog.ets`（新） | 开关 + hilog 输出白名单 JSON 行 |
| `common/Diagnostics.ets`（新） | `buildDiagLine/safeDiagToken`（event/result ≤32 安全词，非安全词→`invalid`；仅 `ts,event,result,bytes,durationMs`） |
| `services/KeyStore.ets` | `StoredSettings.autoReadEnabled` → `ttsReadMode`（off/manual/auto，默认 manual；旧布尔迁移 true→auto）；`savePendingState/loadPendingState`（元数据+游标；兼容旧 pendingRequests）；解除配对清 pendingState |
| `store/AppStore.ets` | 启动恢复（待确认元数据 + seq 游标 → `session.history` 重取 50 条 → 未确认再 `await(afterSeq=cursor)`；无正文缓存）；`onItems` 自动朗读（仅 auto 且新 assistant 回复）；图片消息按同一 requestId 重试（内存中 base64 重建 content）；`loadEarlierMessages`；`historyHasMore/Next`；`reconcilePending`；诊断开关接入；`updateLocalState` 按 requestId 兜底 |
| `pages/SettingsPage.ets` | 回复朗读三态按钮「关 / 手动点读（默认）/ 自动」；其余说明文案更新 |
| `pages/SessionDetailPage.ets` | 「加载更早消息」按钮（`historyHasMore`）；**B-15**：待发送区横向缩略图（`Image` data URL，72vp `sourceSize`）、点缩略图展开/收起大图预览（720vp `sourceSize`）、单张「×」移除、显示 `张数/4 · 总大小`、超限禁用发送；选图改为追加合并（受 4 张/8MiB 约束）；发送/清除/退出页面释放 base64 与 data URL 引用 |
| `model/ImageDraft.ets`（新） | B-15 纯逻辑：`PickedImage` 接口迁此；`previewDataUrl/formatByteSize/summarizeDraft/appendDraftImages/removeDraftImageAt`（无系统 Kit 依赖，主机测试直接复制） |
| `services/ImageService.ets` | `PickedImage` 改由 `model/ImageDraft` 导入；每轮压缩后 `await packer.release()` + `pixelMap.release()`（避免多轮重编码内存堆积）；返回的 `width/height` 改为实际编码尺寸（与质量/尺寸降级后的最终 `desiredSize` 一致） |
| `store/AppStore.ets` | 发送/重试入口先清 `errorText`（避免上次超时/失败提示残留）；`PickedImage` 导入路径调整；其余图片重试仍用消息对象的 `images[].data` 内存 base64 重建 `prompt.content`，不落盘 |
| `services/SessionService.ets` | `sendContent` 连接/超时错误细分：`timeout` → `TIMEOUT`（等待超时，可按同一 requestId 重试），其余 → `FAILED`；`awaitReply` 在已 accepted 后的等待阶段断线/网关重启 → 保持 `SUBMITTED`（待确认，由 history/await 恢复），不误报发送失败 |
| `pages/SettingsPage.ets` | 版本文案去掉旧占位 bundleName，改为「DSH手控 0.1.0（bundleName com.dshmobile.app）」 |
| `components/ImagePicker.ets` | `PickedImage` 导入路径调整（该组件当前未被页面引用） |
| `test/run-host-tests.mjs` | 增加复制 `model/ImageDraft.ets` |
| `test/host/run-vectors.ts` | +16 项 ImageDraft 用例（186 → 202） |
| `components/MessageBubble.ets` | 朗读按钮受 `ttsReadMode` 控制（off 隐藏；auto 显示“自动朗读已开启”）；失败重试按钮覆盖图片消息 |
| `test/run-host-tests.mjs` | 复制新增纯逻辑：`Diagnostics/Session/RelayLogic` |
| `test/host/run-vectors.ts` | 186 项（+110 契约用例） |
| `README.md` | 本文件 |

### 5.1 方案 §6.4 / §6.5 / §10 已补齐项

- **启动恢复**：Preferences `pendingState` 仅存 `{v:1,requests:[{requestId,sessionId,createdAt}],cursors:[{sessionId,lastSeq}]}`（无正文/图片/音频/token）；重连/启动认证后对有 pending 的会话 `session.history(limit=50)` 重取，历史确认 requestId 即已提交，其后有 assistant 即已回复并清 pending；未确认则 `session.await(afterSeq=游标)` 补拉。打开会话总是重取最新 50 条 + 分页加载更早。
- **状态机**：`replied` 不再重发（`sendContent` 拦截、`canRetryState` 仅 timeout/failed 可重试）；`input_required` 独立显示（状态条/气泡文案），不混入失败，不自动重试；`timeout/failed` 按原 `requestId` 重试；图片消息失败重试用同一 requestId + 内存 base64 重建 `prompt.content`（重启后图片不持久化，提示重新选图）。
- **自动朗读**：设置项为「关 / 手动点读 / 自动」，**默认 manual（手动点读）**（方案 §10.2 定义三态但未指定默认；选 manual 以保留“消息旁朗读按钮”的显式用户动作且不自动出声；旧 `autoReadEnabled=true` 迁移为 auto）。自动模式仅对 `session.await` 新到达的 assistant 文本（seq 未见过、非空）触发一次，不朗读 history 旧回复；`ensureTts`（offline=1）失败或 `speakText` 抛错时 `tts.error` 置“仅显示文字”类提示，UI 以 StatusBanner 展示，不自动切在线。
- **脱敏诊断日志**：设置开关 → `setDiagnosticsEnabled`；`DiagLog.diagRecord` 仅在开启时经 hilog 输出 `buildDiagLine` 结果（白名单 5 字段）；RelayClient/SessionService/AppStore 只传事件词、结果码、字节数、时长；不记 token、配对秘密、正文、图片/音频、密钥、sessionId/requestId。
- **权限**：仍仅 `ohos.permission.INTERNET` + `ohos.permission.MICROPHONE`；未申请相机。2026-12-18 裁定：MVP 仅粘贴/注入 QR JSON；扫码与 8 位口令 PAKE 列为后续增强。
- **B-15 上行缩略图预览（p5）**：`PhotoViewPicker` 选图 → `ImageService.pickAndCompress`（≤2048px / JPEG q0.85 / 重编码去 EXIF-GPS / ≤4 张 / 单张 ≤4MiB / 合计 ≤8MiB）→ 待发送区 `Image(data:image/jpeg;base64,…)` 缩略图（72vp，`sourceSize` 限解码）+ 点按展开大图（220vp 高，`sourceSize` 720vp）；单张「×」移除、显示 `张数/4 · 总大小`（`formatByteSize`）、超限禁用发送；可继续选图追加（超限项跳过）；发送后清空待发送引用，发送中/失败重试由消息对象 `images[].data`（内存 base64，不落盘）重建 `prompt.content`；退出页面释放待发送 base64 与预览 data URL 引用。
- **B-06 状态/错误一致性（p5 核对）**：`sendContent` 未收到 accepted 时 `timeout → TIMEOUT`（等待超时，可按同一 requestId 重试）、其余 → `FAILED`；`awaitReply` 已 accepted 后等待阶段断线/网关重启 → 保持 `SUBMITTED`（待确认，由重连后 history/await 恢复）；`onError` 仅用既有 `userMessageFor(code)` 文案（如「请求超时」「电脑端离线」），全仓无「网络故障」字样（grep 0 命中），未新增手机侧错误反馈通道；发送/重试入口先清 `errorText`，避免旧错误残留。

### 5.2 2026-12-19 应用图标重塑（p11-app-icon）

| 文件/目录 | 改动 |
|---|---|
| `AppScope/app.json5` | `icon` 从 `$media:app_icon` 改为 `$media:layered_image` |
| `entry/src/main/module.json5` | EntryAbility `icon` 改为 `$media:layered_image`；`startWindowIcon` 改为 `$media:startWindowIcon` |
| `AppScope/resources/base/media/` | 新 `app_icon.png`（216）、`foreground.png`/`background.png`（1024 源）、`layered_image.json` |
| `entry/src/main/resources/base/media/` | 新 `icon.png`（96）、`startWindowIcon.png`（288）、`foreground.png`/`background.png`（1024 源）、`layered_image.json` |
| `design/icon/` | 生成脚本 `generate_icons.py`、SVG 源、预览、`manifest.json`、构建/验签/扫描/HAP 图标核对证据 |
| `DshMobile/docs/应用图标设计说明.md` | 设计理念、色值、分层规范、复算命令、资源 hash、验签/脱敏/真机待确认说明 |

图标为原创「鲸尾对话泡 × 终端提示符」：深海军蓝→青绿渐变背景、白色/青色鲸身线稿与尾鳍、内部 `>`（白）+ `_`（青），不含 Jmail 红色 J/信封元素。通知小图标引用核查：`module.json5`、`AppScope/app.json5`、`entry/src/main/ets/**` 中 `notification|Notification|通知|smallIcon|slotType` 0 命中，当前无通知小图标需要替换。

### 5.3 2026-12-19 X25519 公钥编码修复（p11-x25519-fix）

| 文件 | 改动 |
|---|---|
| `entry/src/main/ets/crypto/X25519Codec.ets`（新） | 纯函数：`x25519RawPubToSpkiDer`（raw 32B → 44B X.509 SPKI DER，前缀 `302a300506032b656e032100`）、`x25519SpkiDerToRawPub`（严格 44B + 前缀校验后取尾 32B）、`x25519RawPubFromEncoded`（接受 raw32 或 X25519 SPKI44，否则 `key_invalid`）；无平台依赖，供 host 测试原样复制复算 |
| `entry/src/main/ets/crypto/HarmonyCrypto.ets` | `generateX25519` 用 `x25519RawPubFromEncoded` 归一导出公钥；软路径 `x25519` 在 `convertKey` 前把对端 raw 32B 包装为 SPKI DER；`huksX25519` 按 HUKS X25519 官方样例改为 `initSession → updateSession(inData=SPKI DER) → finishSession(DERIVED_AGREED_KEY_STORAGE_FLAG=KEY_EXPORT_ALLOWED)`，不再在 init 属性里传 raw `HUKS_TAG_AGREE_PUBLIC_KEY`；错误码与不降级策略不变 |
| `entry/src/main/ets/services/KeyStore.ets` | HUKS `exportKeyItem` 公钥改用 `x25519RawPubFromEncoded`（X.509 DER 或 raw32 → raw32；异常编码抛 `key_invalid`），不再“长度 ≥32 取末尾 32B”宽松截断；设备静态公钥上线缆仍为 raw 32B |
| `test/run-host-tests.mjs` | 复制新增纯模块 `crypto/X25519Codec.ets` 进入 host 编译 |
| `test/host/run-vectors.ts` | +19 项 X25519 编码用例（202 → 221），含 Node/OpenSSL 独立解析与共享秘密复算、错误长度/前缀/OID 拒绝、raw32 直接当 SPKI 被拒的反证 |
| `DshMobile/docs/X25519编码修复说明-20261219.md`（新） | 根因、SDK/官方样例/内核源码依据、修复、测试、新 HAP 哈希、排除项、真机待验项与 P-256 回退衔接点 |
| 未改 | protocol 包/向量、relay/gateway、线缆格式（raw 32B base64url）、图标资源、`.sign`/签名配置、`probe/run/chb-20261219-window-01` 历史证据 |

### 5.4 2026-12-19 HUKS X25519 参数集/输入格式修复（p12-huks-params-fix）

| 文件 | 改动 |
|---|---|
| `entry/src/main/ets/crypto/HuksX25519Params.ets`（新，纯函数） | `huksX25519AgreeProperties(true)`：官方 X25519 样例完整属性集（ALGORITHM=101、PURPOSE=256、KEY_SIZE=256、DIGEST=0、PADDING=0、BLOCK_MODE=2）+ `DERIVED_AGREED_KEY_STORAGE_FLAG=KEY_EXPORT_ALLOWED(3)`；`huksX25519PeerPublicKeyBytes`：HUKS update inData 只收 raw 32B（44B SPKI DER / 其它长度抛 `key_invalid`，不携带密钥字节）；`classifyHuksAgreeError`：-19→`invalid_key_info` 等安全诊断标签；d.ts tag 数值常量。 |
| `entry/src/main/ets/crypto/HarmonyCrypto.ets` | `huksX25519`：删除 update 的 SPKI 包装，`inData = peerRaw`（raw 32B）；init/update 共用完整 properties；finish 改为 `{properties: [], inData: []}`（官方 DH 导出模式样例），仍校验 `outData.length === 32`；catch 中把 BusinessError.code 经 `classifyHuksAgreeError` 映射为安全原因串（`huks_agree_invalid_key_info` 等），不带密钥/敏感值；soft 路径 `convertKey` 的 SPKI 包装保持不变。 |
| `entry/src/main/ets/crypto/X25519Codec.ets` | 仅修正注释：HUKS X25519/Ed25519 导出与协商均为 raw 32B；SPKI 包装只用于 CryptoArchitectureKit `convertKey`。 |
| `entry/src/main/ets/services/KeyStore.ets` | 仅修正注释（HUKS exportKeyItem 对 X25519 实际返回 raw 32B；`x25519RawPubFromEncoded` 仍兼容 raw32/SPKI44 并归一 raw）；生成 props 未改（避免破坏已成功的 gen/export），按文档表格“生成未设 DERIVED flag + 协商设 KEY_EXPORT_ALLOWED”合法。 |
| `test/run-host-tests.mjs` | 复制新增纯模块 `crypto/HuksX25519Params.ets` 进入 host 编译 |
| `test/host/run-vectors.ts` | +17 项 HUKS 用例（221 → 238）：属性键序/值、tag 数值、raw32 接受且为副本、44B SPKI 拒绝、错误长度拒绝、-19 等错误码映射 |
| `DshMobile/docs/HUKS-X25519参数集修复-20261219.md`（新） | -19 含义/源码依据、根因（输入格式而非参数缺 tag）、官方样例对照、改动、测试/构建/验签/脱敏/图标、新 HAP 哈希、排除项与真机待验项 |
| 未改 | protocol 包/向量、relay/gateway、线缆格式（raw 32B base64url）、图标资源/UI、`.sign`/签名配置、`probe/run/chb-20261219-window-02` 及更早历史证据、创建/导出 HUKS 密钥的算法与参数 |

### 5.5 2026-12-19 relayToken 校验 + P-04 录音修复（p13-pair-voice-fix）

| 文件 | 改动 |
|---|---|
| `entry/src/main/ets/services/RelayLogic.ets` | 导出 `RELAY_TOKEN_CHARS=43`、`decodeCanonicalRelayToken`（43 字符/合法字符/无填充/解码 32B/重编码逐字一致，否则 `relay_token_invalid`）、`isCanonicalRelayToken`、`encodeRelayTokenStorage`（保存 43 个 ASCII 字节）、`decodeRelayTokenStorage`（形状不符返回 `''`，不抛错、不删除资产）；`buildDeviceHelloFrame` 复用同一校验 |
| `entry/src/main/ets/services/KeyStore.ets` | `saveRelayToken`：校验 canonical 后保存原串 43 个 ASCII 字节（不再是 32 字节 UTF-8 长度检查）；`asset.update` → 失败再 `asset.add` → 再 `asset.update`，**不再先 remove 再 add**，失败时保留已存 token；`loadRelayToken` 经 `decodeRelayTokenStorage` 还原/校验，形状不符返回 `''` |
| `entry/src/main/ets/model/Protocol.ets` | `isValidBase64UrlId` 与 `hashRelayToken` 补 canonical 重编码校验（拒绝非规范尾比特）；`validateWav` 修正 RIFF 块大小/采样参数为小端（原 `readU32BE` 与 WAV 规范及 protocol 包 `readUInt32LE` 相反），并补 `blockAlign=2`、data 块偶数/累计大小校验 |
| `entry/src/main/ets/store/AppStore.ets` | `connectDevice` 读不到/读出形状不符的 token 时给出「已保存的配对凭证缺失或无效，请重新配对」并置未配对（不改动存储） |
| `entry/src/main/ets/model/AudioFormat.ets`（新，纯逻辑） | `PCM_BYTES_PER_MS=32`、`pcmDurationMs`、`maxPcmBytes`、`shouldAutoStop(elapsedMs,pcmBytes)`（墙钟 ≥60000 或字节 ≥1,920,000）、`PcmAccumulator`（readData 每块深拷贝、60s 上限截断、偶数对齐、累计/丢弃/时长）、`buildWav`（44B RIFF/WAVE 头：PCM/1ch/16000/32000B/s/blockAlign2/16bit）、`VoicePhaseMachine`（idle→recording→finishing→idle，非法迁移拒绝） |
| `entry/src/main/ets/components/VoiceRecorder.ets` | 重写：`phase` 状态机 + `PcmAccumulator` 深拷贝累积；readData 回调内只读数据，到限用 `setTimeout(0)` 脱离回调后 stop/release；墙钟 60s + 字节上限双触发；停止后 pcm 为空显示「未采集到音频数据…请重试」（不再静默）；`off('readData')`+stop+release；启动/停止/取消竞态保护；计时/波形保留 |
| `entry/src/main/ets/services/VoiceService.ets` | `buildWav` 委托 `model/AudioFormat.ets`；`transcribePcm` 对 durationMs 做 1..60000 夹取（≤60s） |
| `entry/src/main/ets/pages/SessionDetailPage.ets` | `onRecorded`：先构 WAV 校验；未配对/电脑端未就绪时显示明确错误「尚未配对电脑端（或电脑端离线），录音已结束但无法转写；请先完成配对后重试」，不在无结果时静默；`peer_offline` 单独文案；`transcribing` 用 try/finally 复位 |
| `test/run-host-tests.mjs` | 复制新增 `model/AudioFormat.ets` 进入 host 编译 |
| `test/host/run-vectors.ts` | +43 项（238 → 281）：21 项 relayToken（43 字符合法/32 字符 UTF-8 拒/带填充拒/长度 42/44 拒/非法字符拒/非规范尾比特拒/存储 roundtrip/device.hello 原样/协议 canonical）+ 22 项音频（WAV 头字段与 payload/协议 `validateWav` 通过/奇数字节/错误采样率/超限/60s 整段合法/时长/自动停止规则/累积器深拷贝与 60s 截断/状态机迁移） |
| `DshMobile/docs/relayToken与录音修复说明-20261219.md`（新） | 根因与证据、改动、排除项、测试/构建/验签/脱敏/图标、新 HAP 哈希、真机待验项 |
| `README.md` | 本节与 §3.1、§1/§6/§7/§8 更新 |
| 未改 | X25519/HUKS 密码代码（`crypto/**`）、protocol 包/向量、relay/gateway、图标资源、`.sign`/生产 profile、Host、`probe/run/chb-20261219-window-03` 历史证据 |

---

## 6. 排除项与依据（我排除了什么）

1. **应用层 JSON ping**：`relay/src/relay.ts` `handleDeviceFrame` 只接受 `e2e`/`ctrl`/`hs`，`t:"ping"` 落 `invalid_argument` 分支且先扣除连接/设备限流令牌 → 移除；以 WS ping/pong + 中继空闲关闭 + 客户端僵死兜底替代。中继无 JSON ping/pong 帧实现，未擅改 relay。
2. **改 relay/bridge/protocol/gateway/e2e/DSH 安装包/profile**：均未改（只读核对）；只写 `DshMobile/apps/harmony/**`。
3. **P-256/算法降级**：protocol 套件固定 X25519；HUKS 失败报 `huks_error`，不静默降级（未改 `HarmonyCrypto/KeyStore` 算法行为）。
4. **相机扫码**：方案 §6.3 不允许新增 CAMERA；`PairPage` 仅粘贴/手输。
5. **8 位口令 PAKE**：protocol `createPinOffer()` 抛 `pake_unavailable`，无回退实现。
6. **在线 STT / 在线 TTS**：按方案默认关闭、未配置置灰；无自动降级/自动切在线路径。
7. **中继自动重连配对通道**：配对 offer 一次性/TTL 有限且绑定在首次 `/v1/ws/pair` 连接上；自动重连会触发 1008/not_found 或与旧连接互斥，改为用户手动重试（RelayClient 仅 device 角色自动重连）。
8. **使用 `bridge.route` 包装/解析**：由 bridge 生成、relay 解包；手机只收发原始帧（bridge/relay 代码确认），未在 APP 造包装层。
9. **真机/模拟器/hdc**：CH-B 审批窗口由主会话安排，本轮未连接任何设备/模拟器；未做真机取证。
10. **签名/安装/发布/git**：2026-12-18 轮次未配置 signingConfig；2026-12-19 图标轮次沿用既有 `default` 签名配置重建 signed HAP 并验签，未安装/未发布/未 commit/push/未写 `coord/inbox`。
11. **消息正文/图片/音频持久化**：仅内存；启动恢复只靠元数据 + history 重取；图片重试依赖本次进程内存中的 base64（重启后需重选）。
12. **`session.events` 流式推送**：MVP 未接；模型/校验保留 evt 校验器。
13. **`turn_end` 渲染**：仅校验与保留，详情页未单独展示（不伪装完成）。
14. **Node 专用库进 APP**：无 `node:`/`require`/`Buffer`。
15. **新权限（CAMERA/相册读取/定位）**：未申请；选图只用系统 `PhotoViewPicker`，不写系统相册；新 HAP `module.json` 权限仍为 INTERNET + MICROPHONE。
16. **PixelMap 预览回退路线**：选用 ArkUI `Image` + data URL（与既有 `MessageBubble` 一致、编译通过），未实现 PixelMap 回退分支；未引入第三方图像库（去 EXIF 靠重新编码为 JPEG 天然剥离元数据，无 EXIF 读取/解析 API 依赖）。
17. **手机侧新增错误反馈通道/新错误码**：未新增；B-06 复用现有 `MessageState` 与 `Errors.userMessageFor` 文案。
18. **图片落盘/Preferences 缓存正文**：未写入；base64 只在内存（待发送状态、乐观消息对象、失败重试），重启后需重新选图；`pendingState` 仍只存 requestId/sessionId/createdAt + seq 游标（既有测试覆盖无正文/图片/data/token）。
19. **签名/装包/真机/模拟器**：2026-12-18 轮次未配置 signingConfigs、未签名、未安装、未连接任何设备或模拟器；2026-12-19 图标轮次沿用既有 `default` 签名配置重建 signed HAP 且 `verify-app` 通过，但未安装、未连接任何设备/模拟器（CH-B 由 `chb-window-01` 占用）。
20. **旧 bundleName 残留检查范围**：在 `DshMobile/apps/harmony` 下递归全部文本文件（排除 `build/`、`oh_modules/`、`node_modules/`、`.hvigor/`、`.test-cache/` 与二进制 `.hap/.har/.abc`）搜旧占位 bundleName（字面量 `com` + `.` + `example`）= 0 命中；仅 `SettingsPage.ets:260` 原有的旧占位文案本轮已改为 `com.dshmobile.app`（即本轮修复点）。
21. **P-10 不是 HUKS/Crypto/网络/协议问题**：window-03 已证 HUKS AGREE code 18/19/20 ret:0、SAS 显示、网关 register active；失败点仅在 `KeyStore.saveRelayToken` 的 UTF-8 长度 32 检查（`relay_token_invalid`），在 `savePairedMeta`/`paired=true`/`connectDevice()` 之前抛出；本轮不改 crypto/**。
22. **P-10 不是网关/中继 token 形状不一致**：protocol README §3.2/§3.5、relay `src/crypto.ts` 的 `hashRelayToken`（解码 32B 后 SHA-256）与网关 `PairFinish` 均以 43 字符 canonical base64url 为线缆/内存形状；修复后 `KeyStore` 保存/读出原串，`device.hello` 原样发送，中继哈希规则不变。
23. **P-04 不是「readData 从未交付 / pcm 为空」**：window-03 两次停止后 UI 都出现仅由 `SessionDetailPage.onRecorded` catch 写入的横幅「电脑端离线（可继续用文字输入）」（`after-recording-autostop`/`after-stop-transcribe`/`after-stop-30s` 三份 dump 均在 `[274,408][986,510]` 含该文本；录制中 dump 无此文本），说明 `finishRecording` 已被调用且 `pcm.length>0`、已构建 WAV 并调用 `voice.transcribe`，因未配对在 `SessionService.request` 立即抛 `peer_offline`，所以看不到「转写中」/结果——窗口回执中「无任何错误提示」与 dump 不符（错误横幅存在但文案是通用「电脑端离线」）。
24. **P-04 12.7s 停止的触发不能唯一归因（不伪造结论）**：`hilog-excerpt` 显示 app 主线程 07:46:14.857 调用 `Capturer::Stop` 后立即 `Release`（属 `cleanup()`），且停止后出现 `onRecorded` 横幅，故走的是 `finishRecording`（不是 `cancel`/`aboutToDisappear`——组件 Text 节点 303 跨 dump 保持且无 `onCancel` 路径的 voiceOpen 关闭）；旧码在 readData 内仅「字节 >1,920,000」或「按字节折算 elapsed≥60000」才自动停，按日志 640B/20ms（50 次/秒）在 12.7s 仅约 406,400B，不满足；原始 hilog（含 JS/ArkUI 生命周期行）已按窗规删除，无法进一步区分「运行时回调数据速率/块大小与日志不一致」或「窗内一次未留痕的停止点击」。本轮已消除回调内 stop、共享缓冲别名、补齐墙钟 60s 与空数据显式报错；下一窗用新 HAP + 状态日志（停止原因/字节数/时长）验证 60s 自动停与手动停。
25. **P-04 不是 TTS/权限弹窗问题**：权限弹窗正常、允许后 `StartAudioStream Start SUCCESS` 于 07:46:02.122；TTS 是 P-03 独立路径（已 PASS），与录音无关。
26. **P-04 不是本机 `validateWav` 导致的发送失败**：`SessionService.request` 出站不调用 `validateWav`；但审查发现 ArkTS `Protocol.validateWav` 用 `readU32BE` 读块大小（与标准 WAV 小端及 protocol 包相反），本轮一并修正并用 host 测试（`audio.wav.protocolValidate`、`audio.wav.max60sAccepted`）锁住，避免接收侧/测试侧误判。

---

## 7. 缺口 / 风险（不伪装完成）

- **真机运行时（2026-12-19 窗1–窗5 后）**：X25519 软路径（SPKI 修复后 `d2i_PUBKEY` 0 命中）与 HUKS 静态路径（AGREE code 18/19/20 ret:0）**窗3 PASS**；CryptoArchitectureKit/HKDF/GCM 与 Asset Store 在窗4/窗5 配对、握手与加密往返中实际使用；离线 TTS（窗3 PASS，瞬态横幅视觉未捕获）；AudioCapturer/录音/转写（窗4 核心修复生效、窗5 真实 SenseVoice 转写 PASS）；PhotoViewPicker/ImagePacker 压缩与去 EXIF（窗3/4/5 PASS，窗5 上传对象 949×2048 JPEG 109,632 B 无 EXIF/GPS）；data-URL `Image` 缩略图渲染（窗3/4/5 PASS；大图点开未单独确认）；`WebSocketRequestOptions.pingInterval/pongTimeout` API 21+ 未单独证实（窗4 >25s 失败、窗5 72.7s 成功与修复后配对通道关闭客户端心跳一致）。**未验**：P-02、P-15 下行图、P-16 自动朗读、P-04 未配对/权限拒绝路径、P-17 主动切网、真实模型、release。
- **B-14 已实现（隔离验证；真机 P-14 PASS（窗5）；生产启用待审批）**：本机 SenseVoice `VoiceAdapter` 已接线，隔离 4.695s 中文 WAV 逐字一致（见 `DshMobile/docs/SenseVoice适配说明.md` §8）；窗5 真机 `voice.transcribe ok` 6823ms → 31 字中文可编辑 → 发送 → `pong-from-stub`（仅证链路，清晰近场准确率未评）。B-15 上行缩略图预览真机 PASS（窗3/4/5），窗5 发送后 Host `attachments=1`。
- **HAP 签名/重建**：`bundleName` 已定稿 `com.dshmobile.app`；**窗5 真机证据版（p14-app-fixes）signed HAP** 1,244,168 bytes，SHA-256 `B35D2C8DC9CAD95B2491028BEC6B327FF9B0F1F87AB1DEFDFE0379941464E0F4`（冻结副本 `releases/dshmobile-0.1.0-signed-B35D2C8D.hap`），`verify-app` 通过、脱敏 0 命中、图标核对 PASS、主机测试 310/310；**当前构建（09:10 p15-observations-fix，观察项①②修复）** signed HAP 1,275,364 bytes，SHA-256 `F22194EC4BA6844F0400DE5FAC650F425D50493AFC05E947A259321844D73AD3`（冻结副本 `releases/dshmobile-0.1.0-signed-F22194EC.hap`，主机测试 340/340，verify-app/脱敏/图标 PASS，**未真机复验**，协调方裁定可随生产窗/末次真机顺带验）；历史版本：`F8FB612A…`（窗4，1,240,951 B）、`55CA6717…`（窗3，1,208,995 B）、`D69A038C…`（窗2，1,192,934 B）、`795ED2C0…`（窗1，887,380 B）均保留未改。`buildMode=debug`，正式分发前另按发布流程重建 release。
- **P-04 录音（窗4/5 已真机验证核心）**：权限弹窗/允许（窗3）、计时递增、墙钟 60s 自动停（窗4 帧 3,413,761 B=60s WAV base64+封套→`voice_unavailable`，非 `invalid_argument`）、手动「停止并转写」→「转写中…」→`voice_unavailable`/真实 SenseVoice 成功（窗5）→可编辑→发送、未配对/离线明确错误（窗3 证据与修复说明更正）；**未测**：未配对路径的专门复验、权限拒绝路径（窗3 已授权后沿用）、清晰近场准确率。
- **P-10/P-01→P-11 已真机验证（窗4/窗5）**：relayToken 修复后配对收尾（`配对成功`、`/v1/ws/device`、`device.hello`→`device.welcome`、`ctrl device_connected`、`hs` 握手、E2E 就绪）PASS；P-12（MOCK）、P-13、P-14、P-18（窗4）、P-17（idle，窗5）PASS；P-15 下行图/P-16 自动朗读未验；P-17 主动断网/切网未验。
- **真机桌面图标**：window-02 已确认桌面新图标 PASS（`DshMobile/docs/CH-B-真机窗口回执-20261219-窗2.md` §3）；后续 signed HAP 沿用同一套新图标；启动窗图标/系统应用信息页图标未单独截取。`buildMode=debug`，正式分发前另按发布流程重建 release。
- **B-15 内存/渲染**：缩略图/预览渲染窗3/4/5 真机 PASS；大图点开/关闭未单独确认；预览 data URL 会与 base64 各持一份字符串（压缩后 ≤4 张合计 8MiB → base64 ≈10.7MB，data URL 再加一份）；已用 `sourceSize` 限制解码尺寸、发送/移除/退出页面清空引用；长会话连续选大图的最大内存峰值仍未真机观察。
- **B-15 去 EXIF/方向**：窗5 上传对象复算 **EXIF keys=[]、无 GPS** PASS；EXIF 方向是否被解码阶段自动应用（竖拍照片是否旋转正确）未单独真机确认。
- **B-06 状态细化依赖 `MessageState` 既有枚举**：`SUBMITTED`（已提交/待确认）不提供重试按钮，需刷新历史或等待重连恢复；`TIMEOUT`/`FAILED` 才显示重试；`sendContent` 阶段 `peer_offline` 等传输失败仍标 `FAILED`（同一 requestId 重试幂等）。
- **真实链路前置（已就绪并真机验证）**：WSS 测试端点 `wss://gz.trae.show/dsh-mobile-test`（证书 notAfter 2027-02-23；bridge 认证探针 PASS）；loopback headless MOCK 与真实 WSS headless PASS；CH-B 窗1–窗5 已跑，窗4/窗5 完成配对、握手、文字/图片/语音、吊销/重连；生产启用待决策人+协调方 维护窗；APP 不得改 `ws://` 或跳过校验。
- **P-02 设备侧向量自检**：不作为窗口阻塞项；以真实 pairing/reconnect 互操作与 gateway 固定向量测试作为行为级证据，能加自检则加；当前无自检页 → UNVERIFIED。
- **真实 WSS/PC 链**：已打通（窗4/窗5 真机经 gz WSS + 隔离 DSH Host/gateway/bridge 完成；headless WSS runId `20261218134355-c817a6` PASS）；生产链未启用（待维护窗）。
- **host_hello 无响应恢复**：仅当 relay 错误帧为 `peer_offline/not_found` 时 5s 后重发 ctrl；若 ctrl 已送达但网关/桥接内部卡住无回包，依赖中继 120s 空闲关闭触发重连恢复（无独立握手超时）。
- **中继空闲 120s 周期性断开**：合法空闲设备每 ≤120s 断线重连（中继设计如此），见 §1.1 第 2 条。
- **turn_end UI 未渲染**；**session.events 推送未接**；**相机扫码/短口令 PAKE 为后续增强**（MVP 仅粘贴/注入 QR JSON）；**在线语音未配置**。
- **seq 游标只覆盖已见投影项**：`await` 仅带 `afterSeq` 拉增量；若多端/网关裁剪导致 `truncated=true`，APP 仅保存该标记（不解析，不影响状态）。
- **启动恢复范围**：仅对有 pending 请求的会话自动重取（最多 50 条 + await 补拉）；其余会话在打开时重取。

---

## 8. 真机探针清单（CH-B 窗口用，按优先级）

1. **HUKS / Crypto 原语**（阻塞一切 E2E，本轮已修 HUKS 协商输入/参数集待复验）：HUKS `isKeyItemExist → generateKeyItem(X25519,AGREE) → exportKeyItem` 公钥经 `x25519RawPubFromEncoded` 归一为 raw 32B；`HarmonyCrypto.x25519` 软路径 `convertKey(SPKI DER)` + `generateSecret`（window-02 已证无 `d2i_PUBKEY`）；`HarmonyCrypto.huksX25519` `initSession(完整 properties) → updateSession(inData=raw 32B, 同一 properties) → finishSession({properties:[], inData:[]})` 返回 32B 共享秘密（window-02 证实旧版 SPKI DER 输入返回 -19）；继续观察 HKDF `algName`/GCM `doFinal` 与 tag 处理；失败记录错误码（`huks_error`/`x25519_unsupported`/`key_invalid`）并回报主会话 + 若 P-01 仍败按 B-09 评估 P-256。设备侧固定向量自检为非阻塞项（能加则加），见 §7。
2. **中继设备链路**：`/v1/ws/device` 首帧 `device.hello` → 收到 `device.welcome`（deviceId 一致）→ 日志确认发出 `ctrl device_connected` → 收到 `hs host_hello` → 回 `hs device_hello`（带 deviceId）→ `hs finish` → UI “已连接（E2E 就绪）”。
3. **中继异常路径**：错误 token → error `unauthenticated` + close 1008，APP 不进重连死循环；同 deviceId 顶替 → close 4000，旧端停止重连；空闲 120s close 1001 → 退避重连（观察 1s/2s/4s…≤30s + 抖动）；弱网/杀网络看 135s 僵死兜底；确认目标机是否接受 `pingInterval/pongTimeout`（不生效时服务端 ping + 1001 关闭仍能恢复）。
4. **配对链路**：QR.relay 两种写法（完整 `/v1/ws/pair` 与基础地址）均可连 `/v1/ws/pair`；`pair.hello` → `pair device_hello` → `host_hello` → SAS 显示（手机人工确认；主机侧当前自动确认，MVP 已接受）→ `device_confirm` → 收到 `e2e` finish 信封并校验 `{deviceId,relayToken,hostFingerprint,deviceName}` → token 入 Asset Store（Preferences 无 token；本轮起按 43 字符 canonical base64url 原串保存/读出，不再误报 `relay_token_invalid`）→ 设置页显示设备 ID、「配对成功」→ 自动转 `/v1/ws/device` 握手成功。
5. **业务契约**：`session.list`（nextCursor 分页）、`session.create`、`session.history`（`hasMore/nextCursor` 数字 + 加载更早 + 升序）、`session.prompt`（文字/图片）、`session.await`（idle/input-required/timeout；`truncated` 展示不影响状态；state 不显示不解析）、`attachments.get`（带 sessionId，缩略图/大图，magic/size 校验）、`voice.transcribe`。
6. **状态机与恢复**：发送后杀 APP → 重启 → 依据 pendingState + history 重取，pending 正确清除/保留；`replied` 无重试按钮；`timeout/failed` 同 requestId 重试成功；`input-required` 独立提示；图片消息失败后重试发出（同一 requestId）。
7. **自动朗读**：设置三态切换持久化（默认 manual）；auto 下新 assistant 回复到达自动离线朗读；手动点读；off 隐藏按钮；TTS 不可用/失败显示“仅显示文字”提示，不切在线。
8. **诊断开关**：开启后 hilog 仅出现 `{ts,event,result,bytes,durationMs}` 行，确认无 token/正文/图片/音频；关闭后无诊断输出。
9. **权限与媒体**：首次录音权限弹窗/拦截路径（文字图片仍可用）、选图压缩/去 EXIF、data-URL 图片渲染；确认权限清单仍只有 INTERNET+MICROPHONE（无相机弹窗）。**P-04 专项（新 HAP）**：允许后开始录音，计时/波形变化（`readData` 640B/20ms，波形非全零）；**不操作至 60s 应自动停止**并保留 ≤60s 的 PCM；在 10s 左右手动「停止并转写」：未配对时应显示「尚未配对电脑端（或电脑端离线），录音已结束但无法转写；请先完成配对后重试」且回到可再录态；配对后应显示「转写中…」→ 可编辑确认文本 →「发送文字」；若 `voice.transcribe` 失败显示明确错误且可重试；期间不产生本地音频文件、hilog 不出现音频/token/正文；取消按钮回到待录态。**relayToken 专项**：配对成功横幅/设备 ID、杀 APP 重启后仍为已配对、`device.hello` 使用的 token 与 finish 原串一致（不打印 token，仅看网关 active 与握手成功）。**B-15 专项**：选 1 张/多张（含竖拍大图）→ 待发送区出现缩略图（`张数/4 · 大小`）→ 点缩略图展开大图 → 单张「×」移除 → 超 4 张追加被跳过并有提示 → 发送中气泡显示图片、断网发图失败后点「重试」用同一 requestId 重发（不重新选图）→ 设置页版本行显示 `bundleName com.dshmobile.app`。
