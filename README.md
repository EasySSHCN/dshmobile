# DshMobile 项目总览与交付状态

> **2026-12-23 A1 实施快照（PC 端 SAS 显示 / 本机确认门；未部署/未发布）**：按 既定裁定 A1 完成源码、单测与文档；网关源码与 vendor 升至 **0.2.4**（`DshMobile/vendor/dshmobile-gateway-0.2.4/`，未安装到生产 profile）；配对工具 **0.2.1**（生成时显式 `requireLocalSasConfirm:true`，输出一次性本机卡片 URL，不在对话/工具结果输出 SAS）；Android/Harmony 源码支持邀请可选布尔字段 `requireLocalSasConfirm`，门启用时禁用快速配对 1200ms 自动确认并显示“请先在电脑端卡片确认”提示（Android vc9 / Harmony vc14 debug 验证件，未发布）；协议包类型/schema 接受该可选字段（线缆/向量不变）。**配对步骤**：①助手说“我要连接手机”生成二维码与一次性本机核对卡片链接；②手机扫码后先不要点确认；③电脑浏览器打开卡片，核对卡片上的 6 位 SAS、PC 指纹、配对 ID 与手机一致后，在卡片点“一致，确认配对”；④回到手机点“一致，确认配对”。SAS 仅存网关内存与卡片页面 DOM（不落盘/不落日志/不进会话历史）；`finish`/过期/替换即清。卡片过期时对助手说“打开本机核对卡片”（工具 `action:"card"` + `pairingId`）。详见 [A1 实施报告](docs/PC端SAS显示-A1实施报告-20261223.md)、[DSHPlug 指南同步说明](docs/PC端SAS显示-DSHPlug指南同步说明-20261223.md)。旧版手机 APP 严格校验邀请字段，部署时需双端同步升级。

> **开源许可：MIT**（Copyright (c) 2026 DshMobile contributors；全文见仓库根 `LICENSE` 与 `DshMobile/LICENSE`）。发布渠道（官网 dshplug.cn / npm / GitHub Releases / Gitee Releases）统一按 MIT 许可发布。

> **2026-12-20 21:40 CST 正式 release 构建覆盖（p102）**：**0.2.2 正式 release 候选已在本地产出并验证（未上传/未发布/未部署；生产仍 0.2.1；无 CH active）**：Harmony `apps/harmony/releases/dshmobile-0.2.2-release-FB36AA6E.hap`（**976,599 B** / **`FB36AA6EB61DADC0D87E3C794284C2D6179399AF853A1A1689B62D73C0A99DF5`**，0.2.2/vc4，bundle `show.trae.dshmobile`，Profile type **release**，`app.debug=false`，14 entries 无 sourceMaps，verify-app / 脱敏 0 命中 / 图标 / 内容绑定 PASS，host **1190/1190**）；Android `apps/android/releases/dshmobile-0.2.2-release-ABAA7D14.apk`（**31,070,620 B** / **`ABAA7D140929C7F040BFBCF613698E0BCC2910D345BFCB8C4509AB705CCE3705`**，0.2.2/vc2，v2 签名，apksigner cert SHA-256 **`E2946AAE…FF25`**，`debuggable=false`，测试 core 79/79 + appDebug 317/317 + appRelease 317/317，APK 全条目 0 敏感路径 / 0 sourceMaps）；OTA 本地 staging `ota/out-0.2.2-release/`（双平台合并 `manifest.json` 2,250 B / `013EACB9…489C` + `.sig` 88 B / `4F10E07C…2424`，appId android `com.dshmobile.app` / harmony `show.trae.dshmobile`，verify-manifest ok=true / errorCount=0 / checkedPackages=2）；**未上传/未发布/未部署/未连 CH**；旧 debug HAP `C6475A5F` 与 debug APK `473d2e9a` **仅历史**（不可作 release 回滚包）。详见 [正式 release 构建与验证回执](docs/0.2.2-正式release构建与验证回执-20261220.md)。下文 §0 及旧块为 p101/p98 快照，当前候选以本块与回执为准。
>
> **2026-12-20 21:20 CST 包名变更覆盖（p101）**：AGC AppID **6917624981131577259**，Harmony 最终包名 **`show.trae.dshmobile`**；源码/配置/测试已全量改名，主机测试 **1190/1190 PASS**（v1 734 + OTA 456，含 p99 OTA 公钥 active），旧包名静态扫描 0 命中。旧候选 **`C6475A5F` 作废保留历史**（旧包名候选）；新签名 HAP 尚未产出（debug 被旧 debug Profile 阻断并已停止，构建交 p102 做 release；仅有无签名中间件 2,120,191 B / `BACB17E4…69991`，不可安装）。新包名 CH-B **NOT_RUN**、release 未构建/未发布；Android 未改。下文 `C6475A5F`/旧包名/1179 等为历史记录，保留不改。详见 [改包名重建回执](docs/0.2.2-Harmony-改包名show.trae.dshmobile-重建回执-20261220.md)。
>
> **交付收尾文档索引（2026-12-20 18:25–18:40 CST，0.2.2 最终内部候选（定版候选）/ 未发布 / 未部署；CH-A r11 PASS_WITH_TOLERANCE（分页 02 raw 3001ms）、CH-B PASS（含 PARTIAL/NOT_RUN）；待决策人 正式发布材料；生产仍为 0.2.1）**：[最终候选交付报告](docs/0.2.2-最终候选交付报告-20261220.md)｜[PROGRESS.md](PROGRESS.md)｜[DELIVERY.md](DELIVERY.md)｜[HANDOFF.md](HANDOFF.md)｜[0.2.2 定版前状态](docs/0.2.2-定版前状态-20261220.md)｜[0.2.2 内部候选交付准备](docs/0.2.2-内部候选交付准备-20261220.md)｜[0.2.2 决策人 待确认材料清单](docs/0.2.2-待确认材料清单-20261220.md)。  
> **当前状态（2026-12-20 18:25–18:40 快照）**：生产 **仍为 0.2.1**（Host PID **18208** / `127.0.0.1:51501`、gateway **0.2.1**、bridge PID **17780** Running、relay **0.2.0**、OTA manifest/`.sig`/下载页 404、devices 10/9/1 沿用 r11 回执）；**0.2.2 为最终内部候选（定版候选），未发布、未部署、未对外交付，无 0.2.2 生产维护窗/回滚资产**。Harmony 最终候选 **`dshmobile-0.2.2-signed-C6475A5F.hap`（2,167,676 B / SHA-256 `C6475A5F51AF61246817CFE42697CC46721EA221E570335098522F47819991E3`，0.2.2/vc4，debug 含 sourceMaps，p81 host 1179/1179；CH-B 最终有效窗 `req-mxvdpsaf-39z5p5` PASS（含 PARTIAL/NOT_RUN））**；Android 最终候选 **`app-debug.apk`（39,895,717 B / SHA-256 `473d2e9aa6696dff9e62f55c44ead3f15c4845f6ca0e7ab2093d95df995cdbc0`，0.2.2/vc2，debug，label DSH Mobile/图标 27 项，p91 测试 core 79/79 + appDebug 316/316 + appRelease 316/316；CH-A r11 `req-mxvnxfsc-t0u9yi`：分页 02 raw 3001ms 经 协调方裁定 PASS_WITH_TOLERANCE，PC 注入 A/B、快速配对 ON（SAS 2825ms、0 点击）、归档只读/分组/E2E、收尾/生产 PASS；分页 01 search fallback 非门禁）**。旧候选 Harmony `D2401C49`/`3C5B1F20`/`46F1181F`/`266BA2A5`、Android `ccbefb42`/`d2123495`/`e39dc22f`/`93a3e1a9`/`efbf585a` 全部作废保留历史。OTA 参考实现 tests 49/49，公钥 `pending-lb-confirmation`、线上 manifest/`.sig`/下载页 404；**正式 release/去 sourceMaps、Android release keystore、OTA 公钥/私钥 决策人确认、npm/git 发布均未做**。**协调方裁定 0.2.2 可进入定版准备；当前无 CH active，不新占窗；待决策人 正式发布材料。** 0.2.1（HAP `69DD8408`、Host 18208/51501、CH-B 窗12 PASS_WITH_LIMITATIONS）为历史内部交付；旧 0.2.0（06EECF4B）、0.1.0（E18A55B2）等保留。  
> 快照：2026-12-20 18:25–18:40（Asia/Shanghai，基于最终候选文档、CH-A r11/CH-B 回执与生产只读复核）｜项目：DSH Mobile（Harmony + Android；无 iOS 端）  
> 方案基准：[方案 v2](../docs/dsh-手机配套APP方案-20261218-v2.md)（已同步 协调方裁定）｜偏差登记：[B-01–B-19](docs/方案偏差与待决策-20261218.md)  
> **0.2.2 真机状态**：CH-A 最终有效窗见 [r11 重验回执](docs/CH-A-Android-0.2.2定版前修复重验回执-r11-20261220.md)（最终候选 `473d2e9a`：分页 02 raw 3001ms 经 协调方裁定 PASS_WITH_TOLERANCE；PC 注入 A/B、快速配对 ON（SAS 2825ms）、归档只读/分组/E2E、收尾/生产 PASS；分页 01 search fallback 非门禁；TTS 0/手机 0/offers 2/PC 注入 2）；历史修程见 [r7](docs/CH-A-Android-0.2.2定版前修复重验回执-r7-20261220.md)/[r9](docs/CH-A-Android-0.2.2定版前修复重验回执-r9-20261220.md)/[r10](docs/CH-A-Android-0.2.2定版前修复重验回执-r10-20261220.md)，旧候选回执见 [最新在底与图标](docs/CH-A-Android-最新在底与图标回执-20261220.md)、[消息列表复验](docs/CH-A-Android-M2复验回执-消息列表-20261220.md)、[OTA M4](docs/CH-A-Android-OTA-M4窗口回执-20261220.md)。CH-B 最终有效窗见 [快速配对与 TTS 回归回执](docs/CH-B-Harmony-快速配对与TTS回归回执-20261220.md)（`C6475A5F`：PASS 含 PARTIAL/NOT_RUN）；历史见 [最新在底部](docs/CH-B-Harmony-最新在底部回执-20261220.md)、[0.2.2 窗口](docs/CH-B-Harmony-0.2.2窗口回执-20261220.md)、[重试](docs/CH-B-Harmony-0.2.2重试回执-20261220.md)、[复检](docs/CH-B-Harmony-0.2.2复检回执-20261220.md)。0.2.1 历史真机证据见 [窗12 回执](docs/CH-B-真机窗口回执-20261219-窗12.md)；本页早期变更记录中的旧端口/旧 HAP/旧测试数为历史口径。  
> 口径：本页汇总已有证据，不重跑测试；状态结论附路径/命令/结果或明确标注 UNVERIFIED/NOT_RUN。MOCK 与真实模型、debug 内部候选与正式 release 包严格区分；**0.2.2 不写成已定版/已交付/已发布/已部署**。

## 0. 0.2.2 最终候选速览（2026-12-20 18:25–18:40）

| 项 | 0.2.2 当前值 | 状态 |
|---|---|---|
| 生产 | Host PID **18208** / `127.0.0.1:51501`、gateway **0.2.1**、bridge PID **17780** Running、relay **0.2.0**；OTA manifest/`.sig`/下载页 404；devices 10/9/1 沿用 r11 回执 | **仍为 0.2.1；0.2.2 未部署** |
| Harmony HAP | `DshMobile/apps/harmony/releases/dshmobile-0.2.2-signed-C6475A5F.hap`；**2,167,676 B**；SHA-256 **`C6475A5F51AF61246817CFE42697CC46721EA221E570335098522F47819991E3`**；**0.2.2/vc4**；debug 含 sourceMaps；p81 host **1179/1179**（v1 732 + OTA 447）；验签/脱敏 15 entries/16 classes/0/图标/内容绑定/版本/权限 PASS；含 p81 快速配对 + p73 最新在底 + p77 TTS 停止刷新修复 + OTA M3；旧 `D2401C49`/`3C5B1F20`/`46F1181F`/`266BA2A5` 作废保留历史 | **最终内部候选（定版候选）；CH-B 有效窗 PASS（含 PARTIAL/NOT_RUN）；未发布/未部署** |
| Android APK | `DshMobile/apps/android/app/build/outputs/apk/debug/app-debug.apk`；**39,895,717 B**；SHA-256 **`473d2e9aa6696dff9e62f55c44ead3f15c4845f6ca0e7ab2093d95df995cdbc0`**；**0.2.2/vc2**；debug 非发布物；label DSH Mobile/图标 27 项；p91 测试 core 79/79 + appDebug 316/316 + appRelease 316/316；含 p91 快速配对 ON UI 修复 + p82 快速配对 + p74 最新在底 + p75 图标 + p76 ANR/分页/TTS 竞态 + OTA M4；旧 `ccbefb42`/`d2123495`/`e39dc22f`/`93a3e1a9`/`efbf585a` 作废仅历史记录 | **最终内部候选（定版候选）；CH-A r11 PASS_WITH_TOLERANCE（分页 02 raw 3001ms）；未发布/未部署** |
| 0.2.2 功能 | 消息列表聊天式最新在底部（双端）；双端快速配对（自动确认 SAS）开关（Android p91 ON UI 修复）；Harmony TTS 停止刷新修复 + OTA M3；Android M1b/M2 + OTA M4 + 品牌图标 + ANR/分页/TTS 竞态修复 | 已实现，进入定版准备；待决策人 正式发布材料 |
| CH-A | 最终有效窗 r11 `req-mxvnxfsc-t0u9yi` released（`473d2e9a`）：harness 277/277；硬前置 PASS；**分页 02 raw 3001ms → 协调方裁定 PASS_WITH_TOLERANCE**（名义 gate 3000ms 不变）；分页 01 search fallback raw 2465ms 非门禁；PC 注入 A/B 全闭环 PASS（A 10,433ms；B 浮钮 21,699ms、点击 2,697ms 回底清除）；快速配对 ON PASS（SAS **2825ms**、0 点击、done→E2E 4,884ms）；归档只读/分组/E2E PASS；图标 `CAPTURED_MANUAL_REVIEW`（沿用前窗人工复核 PASS）；TTS 0/手机 0/offers 2/PC 注入 2；收尾/生产 PASS。历史 r7/r9/r10 SAS 2539/2614/2583ms 保留 | 最终有效；见 [r11 回执](docs/CH-A-Android-0.2.2定版前修复重验回执-r11-20261220.md) |
| CH-B | 最终有效窗 `req-mxvdpsaf-39z5p5` released（`C6475A5F`）：**PASS**（含 PARTIAL/NOT_RUN）。OFF 手点/ON 自动确认无人工点击→成功/E2E（SAS 1.2s 截图 `NOT_CAPTURED`）/ON 持久化/冷启/重连不触发；TTS 停止刷新读 2 停 2（a1 2842ms/a2 1908ms）；手机 0/PC 注入 0/新 prompt 0；回归部分（首页 E2E/分组/历史默认底 31 条/归档只读/版本）；清理手工补完/生产未动。自动 live 新回复/全量升序/图标/声学 NOT_RUN；设备 tmp 3 个非本窗文件 | 最终有效；见 [CH-B 回执](docs/CH-B-Harmony-快速配对与TTS回归回执-20261220.md) |
| OTA/密钥 | `ota/` tests 49/49；公钥 `status=pending-lb-confirmation`；私钥 `secrets/ota-manifest-ed25519.key`（119 B，ACL）未打印内容；线上 manifest/`.sig`/下载页 404 | **待 决策人确认/离线领取** |
| 残余/对齐差异 | Android「正在加载更早消息…」vs Harmony「正在加载更早…」；手势 dy vs overscroll；`hadConfirmedBaseline`/`optimisticOnlyBaseline` 尚未对齐；CH-A 列表滚动低效（非门禁观察）；CH-B 自动 live 新回复/全量升序/图标/声学 NOT_RUN；其他历史残余保留 | 按既有记录保留，正式发布记录中明确 |
| 下一步 | **待决策人 正式发布材料**（OTA 公钥/私钥、Harmony release 证书/Profile/密钥库/口令组/AGC、Android release keystore+证书 pin、gz 路由/上传批准、可选 npm 账号/2FA）；正式 release 签名/去 sourceMaps/验签/回归；OTA 路由/清单上线；若批准部署另建 0.2.2 维护窗/回滚资产。**当前无 CH active，不新占窗；不自行发布。** | 详见 [最终候选交付报告](docs/0.2.2-最终候选交付报告-20261220.md)、[定版前状态](docs/0.2.2-定版前状态-20261220.md)、[待确认清单](docs/0.2.2-待确认材料清单-20261220.md) |

## 1. 目标与总体拓扑

**一句话目标**：在手机移动网络下安全使用 DSH 现有会话——查看全部会话、新建会话、发送文字/语音/图片、读取最终回复，业务载荷端到端加密。

```text
手机 APP（ArkTS / Stage 模型，com.dshmobile.app）
  │  QR 配对；设备业务经 WSS /v1/ws/device
  ▼
中继 relay（gz.trae.show:443，生产前缀 `/dsh-mobile`；隔离测试前缀 `/dsh-mobile-test` 保留不对外用；OTA/STUN 同为 gz.trae.show；准入/配对转发/不透明路由/限流/最小审计）
  │  出站 WSS /v1/ws/bridge
  ▼
本机 bridge（Windows，实例发现/透明转发/控制命令同步/内存队列）
  │  仅 127.0.0.1 HTTP：/dsh-mobile/v1/transport 等
  ▼
DSH 网关插件 @dsh-shot/dshmobile-gateway（E2E 解密终点、业务分派、设备管理；0.2.1 生产）
  │  sessionController / Agent
  ▼
DSH 会话（手机端会话归入 Workspace「手机端」）
```

- **E2E 终点在网关插件**：X25519 + HKDF-SHA256 + AES-256-GCM 的会话层在手机与插件之间；relay/bridge 只读取外层路由元数据、转发不透明帧，**不持 E2E 密钥、不解析内层业务、不持久化业务队列**（bridge 仅有 10s 内存队列）。
- 配对：v1 一次性 QR offer（`wss:` 地址、主机指纹、6 位 SAS）继续兼容；v2 SPAKE2+ PAKE（8 位一次性口令，可内嵌邀请自动填入或 `embedCode=false` 手动输入；A 工具 `dsh_mobile_pairing` 由真实模型生成邀请）；ScanKit 扫码 UI 与 PasteButton 粘贴已实现，测试机摄像头实扫受物理朝向 BLOCKED（见 DELIVERY §3.4）。
- 0.2.1 新增：左滑隐藏/归档（PC 同步）、按 workspace 分组、会话范围三档、手机端 workspace 与旧会话离线迁移、投影缓存 identity rebase、语音长按自动转写发送、Android 设计对齐。

## 2. 目录地图

| 目录（相对本 README） | 职责与入口 | 现状要点 |
|---|---|---|
| [`apps/harmony/`](apps/harmony/README.md) | HarmonyOS NEXT ArkTS APP：页面/组件、RelayClient、E2E/Session 服务、语音/图片/存储、OTA、主宿测试与 signed HAP | 主宿测试 **1179/1179**（v1 732 + OTA 447）；**0.2.2 当前内部候选 HAP `dshmobile-0.2.2-signed-C6475A5F.hap`（2,167,676 B / `C6475A5F…991E3`，0.2.2/4，debug 含 sourceMaps；CH-B 回归 PASS 含 PARTIAL/NOT_RUN）**；旧 `D2401C49`/`3C5B1F20`/`46F1181F`/`266BA2A5` 作废保留历史；0.2.1 已内部交付 `69DD8408`（1,737,327 B / `69DD8408…A2C9`，窗12 PASS_WITH_LIMITATIONS）与 `B7B800E7`、0.2.0 `06EECF4B`/`1488C47B`、0.1.0 `E18A55B2`/`F22194EC` 保留；正式 release 未做 |
| [`apps/android/`](apps/android/README.md) | Android APP：M1b（Keystore/Relay/扫码/剪贴板/设置/TTS/AppContainer）+ M2 UI + p64/p66 配对修复 + p70 OTA M4 + p74 最新在底 + p75 图标 + p76 ANR/分页/TTS 竞态修复 + p82 快速配对 + p91 快速配对 ON UI 状态修复 | **0.2.2/vc2 最终内部 debug 候选（定版候选）APK `app-debug.apk`（39,895,717 B / `473d2e9a…fcdbc0`）**；label `DSH Mobile`、图标 27 项；测试 **core 79 + appDebug 316 + appRelease 316**；CH-A r11 最终有效窗 PASS_WITH_TOLERANCE（分页 02 raw 3001ms；PC 注入 A/B、快速配对 ON（SAS 2825ms）、归档只读/分组/E2E、收尾/生产 PASS）；非发布物；正式 release 签名未做；**未发布/未部署** |
| [`packages/protocol/`](packages/protocol/README.md) | 协议 v1/v2 类型/schema/错误目录/限额、E2E 原语、PAKE 向量、配对/重连状态机、固定向量与 Node 测试 | **75/75 PASS**；新增 `session.archive`、`session.list` workspaceScope/workspace 字段；包版本保持 0.1.0（无独立生产物） |
| [`packages/relay/`](packages/relay/README.md) | 中继骨架：`/healthz`、`/v1/ws/{bridge,device,pair}`、SQLite(WAL) 仅存哈希、限流/心跳/日志脱敏 | 26/26 PASS；relay 域名为 `gz.trae.show`（生产前缀 `/dsh-mobile`）；测试前缀 `/dsh-mobile-test` 保留不对外用 |
| [`packages/bridge/`](packages/bridge/README.md) | 本机桥接：实例四重发现、出站 WSS、`/transport` 透明转发、`/bridge/commands`+ack、有界内存队列 | 22/22 PASS（历史基线）；**0.2.1 未改**；无本机入站端口；生产任务 `DSH-MobileBridge` Running、1 进程；最新 `bridge-20261219-233122.out.log` |
| [`deploy/relay-gz/`](deploy/relay-gz/README.md) | 中继部署包与脚本：安装/回滚/冒烟、`init-bridge`、`probe-wss`、nginx/systemd/logrotate 模板、离线制品 | 0.2.0 候选 `candidates/0.2.0/dsh-mobile-relay-0.2.0.tgz`（53,065 B / `a936d5e4…`）已部署；0.1.0 包保留兜底；0.2.1 不升级；模板已切新 relay 域名 |
| [`e2e/`](e2e/README.md) | 本地全链路 harness：隔离真实 Host + 网关 + relay + bridge + Node 手机模拟器；另有 loopback/真实 WSS headless 成功回合 | 14 步 PASS（runId `20261218134156-57f2f3`）；headless MOCK 9/9（`20261218134312-66d9c1`）；真实 WSS headless 10/10（`20261218134355-c817a6`，MOCK 模型）；历史基线 |
| [`ota/`](ota/README.md) | 0.2.2 OTA 参考实现：schema `dshmobile-ota-v1`、Ed25519 manifest 签名/验签/公钥文档、发布器、客户端规则/文案/状态机/协议门、向量与 fixtures | **tests 49/49**；生产公钥 `manifest-pubkey.json` status **`pending-lb-confirmation`**；生产私钥 `secrets/ota-manifest-ed25519.key`（119 B，未打印内容）待决策人；线上 manifest/`.sig`/下载页 **404** |
| [`probe/`](probe/README.md) | 隔离 DSH Host 探针与生产/真机运行证据 | 0.2.2 证据：`chb-20261220-022`、`chb-20261220-022-retry`、`chb-20261220-022-retry2`、`chb-20261220-harmony-bottom`、`cha-20261220-android-bottom-icon`、`harmony-isolated-stack-20261220`、`android-m2-cha-stack-20261220`、CH-A `android-m2-cha-window-20261220-*`、`android-ota-m4-cha-window-20261220`；0.2.1 证据：`021-maintenance-20261219-2210`、`021-projcache-window-20261219-233000`、`021-webui-postcache-20261219`、`chb-20261219-window-12` |
| [`docs/`](docs/) | 偏差/决策表、各窗回执与修复说明、部署回执、HAP 签名、gz 部署、npm 预演、SenseVoice 适配、0.2.1 历史文档与 0.2.2 实现/验证/材料文档 | **当前权威**：四份收尾文档 + [0.2.2 内部候选交付准备](docs/0.2.2-内部候选交付准备-20261220.md) + [0.2.2 待确认清单](docs/0.2.2-待确认材料清单-20261220.md) + CH-A/CH-B 0.2.2 回执；0.2.1 历史：[生产部署与缓存修复回执](docs/0.2.1-生产部署与缓存修复回执-20261219.md)、[窗12 回执](docs/CH-B-真机窗口回执-20261219-窗12.md)、[p54 复核](docs/0.2.1-PC-WebUI-缓存修复后复核-20261219.md) |
| [`../dsh-plugins/dsh-mobile-gateway/`](../dsh-plugins/dsh-mobile-gateway/README.md) | Host 侧网关插件（位于工作区 `dsh-plugins/` 根下，不在 DshMobile 内）：Cordis 装载、loopback 路由、E2E/配对/设备管理、业务分派、语音适配器、0.2.1 archive/workspace scope/phone workspace | **`@dsh-shot/dshmobile-gateway@0.2.1`**（本地 canonical vendor 部署，生产已加载）；**67/67 PASS**；npm 仍为 0.1.0（0.2.1/0.2.0 未发布） |
| [`../dsh-plugins/dsh-mobile-pairing-tool/`](../dsh-plugins/dsh-mobile-pairing-tool/) | A 工具插件：`dsh_mobile_pairing`（生成 v2 配对邀请、二维码 PNG、8 位口令与手机步骤；自带 skill） | **`dsh-mobile-pairing-tool@0.2.0`**（private，未改、未发布 npm）；12/12 PASS；profile 已加 dependency + bundle + junction；A 真实模型 5/5 PASS 为 0.2.0 历史验证 |

方案正文位于工作区 `docs/`，不在 `DshMobile/`；插件位于 `dsh-plugins/`，两者均通过相对路径引用。

## 3. 状态矩阵

| 组件 | 状态 | 关键验证证据（路径 + 命令 + 结果） | 缺口 / 下一步 |
|---|---|---|---|
| **协议 / E2E 契约** | 已完成（本地） | [`packages/protocol/README.md`](packages/protocol/README.md)：**75/75 PASS**（0.2.1 +2）；`vectors/v1.json` SHA-256 `A4F8C2AB25F7BCD2C6800CF4985193E579D527F2DADEE056E7919A697036B9FF`；`vectors/v2-pake.json` `8e4b16f0…`；包版本保持 0.1.0 | 仅 X25519（PAKE 用 SPAKE2+ P-256）；P-02 UNVERIFIED（非阻塞）；`session.events` 仅预留 |
| **短口令 PAKE** | **已实现并真机 PASS（0.2.0/0.2.1 保留）** | 网关 `/manage/pairing/pin` 生成 v2 邀请（`embedCode=true/false`，8 位口令 4+4，TTL 300s）；APP `PakeClient`；窗10/11 PASS；0.2.1 配对语义未改、窗12 旧配对保留直接 E2E 就绪 | 网关早到 `device_hello` 回 `pake_error` 为 backlog；摄像头实扫物理 BLOCKED |
| **网关插件** | **0.2.1 生产已加载；npm 仍为 0.1.0** | [`../dsh-plugins/dsh-mobile-gateway/README.md`](../dsh-plugins/dsh-mobile-gateway/README.md)：**67/67 PASS**；typecheck/build exit 0；canonical vendor `DshMobile\vendor\dshmobile-gateway-0.2.1\`（544 files / 4,500,845 B / manifest `c953e435…b7c7`；含清单本体 545 files / 4,598,555 B）；生产 health 200 / version 0.2.1；新增 `session.archive`、`session.list` workspaceScope/workspace 三字段、手机端 workspace ensure + `session.create workspaceId`；npm 未发布 | 早到 hello 防御性加固 backlog；npm 0.2.0/0.2.1/git 未发布（待后续定）；控制命令队列内存态 |
| **A 工具插件** | **0.2.0 未改；生产已加载；A 真实模型 5/5（0.2.0 历史）** | `dsh-plugins/dsh-mobile-pairing-tool`：**12/12 PASS**；profile 依赖 + bundle（12）+ junction；A 测试 5 关键词自动触发 `skill`→`dsh_mobile_pairing`（[A 测试](docs/A真实模型5关键词测试-20261219.md)） | private 插件（npm 未发布）；每次调用生成真实 offer（非验收窗口不要调用）；QR PNG 用后清理 |
| **relay** | **0.2.0 已部署 gz 生产前缀；0.2.1 不升级** | [`packages/relay/README.md`](packages/relay/README.md)：**26/26 PASS**；候选 `candidates/0.2.0/dsh-mobile-relay-0.2.0.tgz` 53,065 B / `a936d5e4…`；healthz **200 `{"alive":true,"version":"0.2.0"}`** | 旧 release 0.1.0 保留；回滚资产 `previous`/`install-<ts>/` 历史回读缺口（见 DELIVERY §3.4）；测试前缀保留不对外用 |
| **bridge** | **22/22 PASS；生产 Running** | [`packages/bridge/README.md`](packages/bridge/README.md)：**22/22 PASS**；`dist/server.js` 1,410 B / `948bc680…`；任务 `DSH-MobileBridge` Running、1 进程；最新 `bridge-20261219-233122.out.log`；0.2.1 未改 | p22 身份变化清空去重逻辑保留；同 Host 仅重载 gateway 的低概率边界仍在（backlog） |
| **鸿蒙 APP** | **0.2.2 最终内部候选（定版候选）C6475A5F；CH-B 有效窗 PASS（含 PARTIAL/NOT_RUN）；未发布/未部署；0.2.1 历史内部交付 69DD8408** | [`apps/harmony/README.md`](apps/harmony/README.md)、[DELIVERY.md](DELIVERY.md)、[最终候选交付报告](docs/0.2.2-最终候选交付报告-20261220.md)、[0.2.2 HAP 构建与验证](docs/0.2.2-HAP构建与验证-20261220.md)、[快速配对开关 Harmony](docs/0.2.2-快速配对开关-Harmony实现说明-20261220.md)：**0.2.2 最终候选** `dshmobile-0.2.2-signed-C6475A5F.hap` **2,167,676 B / `C6475A5F51AF61246817CFE42697CC46721EA221E570335098522F47819991E3`**（0.2.2/4；debug 含 sourceMaps；verify-app/脱敏 15 entries 16 classes 0/图标/内容绑定/版本/权限 PASS；host **1179/1179**；p81 快速配对 + p73 最新在底 + p77 TTS 停止刷新修复 + OTA M3 阶段A）。旧 `D2401C49`/`3C5B1F20`/`46F1181F`/`266BA2A5` 作废保留历史。0.2.1 历史交付 `69DD8408`（1,737,327 B / `69DD8408…A2C9`，窗12 PASS_WITH_LIMITATIONS）保留 | CH-B 遗留 PARTIAL/NOT_RUN（ON SAS 1.2s 截图未捕获、自动 live 新回复/全量升序/图标/声学等）按既有记录保留；正式 release 签名 + 去 sourceMaps 未做；待决策人 正式发布材料；不得把旧候选结果写成 `C6475A5F` 验证 |
| **Android APP** | **0.2.2/vc2 最终内部候选（定版候选）473d2e9a；非发布物；未发布/未部署** | [`apps/android/README.md`](apps/android/README.md)、[Android ON UI 修复](docs/Android-快速配对ON-UI状态修复-20261220.md)、[CH-A r11 重验回执](docs/CH-A-Android-0.2.2定版前修复重验回执-r11-20261220.md)、[最终候选交付报告](docs/0.2.2-最终候选交付报告-20261220.md)：debug APK **39,895,717 B / `473d2e9aa6696dff9e62f55c44ead3f15c4845f6ca0e7ab2093d95df995cdbc0`**；label DSH Mobile/图标 27 项；单测 core 79/79 + appDebug 316/316 + appRelease 316/316；M1b/M2 + p64/p66 + p70 OTA M4 + p74 最新在底 + p75 图标 + p76 ANR/分页首开滚底/TTS 竞态 + p82 快速配对 + p91 快速配对 ON UI 修复；**CH-A r11 最终有效窗：分页 02 raw 3001ms 经 协调方裁定 PASS_WITH_TOLERANCE；PC 注入 A/B、快速配对 ON（SAS 2825ms、0 点击）、归档只读/分组/E2E、收尾/生产 PASS；分页 01 search fallback 非门禁** | 可进入定版准备；待决策人 正式发布材料；对齐差异/历史残余保留（非空语音、前期裁定/前期裁定、S-09/S-11、物理扫码/剪贴板等）；运行时 `PUBKEY_PENDING`/`ANDROID_SIGNING_CERT_PENDING` NOT_RUN；Android release 签名/证书 pin 未做 |
| **本地全链路 E2E** | 已完成（本地回环，历史基线） | [`e2e/evidence/last-run.json`](e2e/evidence/last-run.json)：**14/14 步 PASS（143 checks）**，runId `20261218134156-57f2f3`；headless MOCK 9/9、66 checks（`20261218134312-66d9c1`） | MOCK ≠ 真实模型；未覆盖真实手机/ArkTS/HUKS/真实模型鉴权流式/工具调用 |
| **真实 WSS headless** | PASS（2026-12-18，历史基线） | [`headless-wss-success-last-run.json`](e2e/evidence/headless-wss-success-last-run.json)：**10/10 步、89 checks、约 34.0s**，runId `20261218134355-c817a6`；TLS 默认校验、无 `ws://` 降级 | MOCK 模型；真实模型已由窗10–12 与 A 测试覆盖 |
| **本机 SenseVoice（B-14）** | **生产已启用**（`sensevoice-local`）；窗12 真实链路 PASS | [`SenseVoice 说明`](docs/SenseVoice适配说明.md) §8；生产模型三件（239,233,841 / 315,894 / 1,807,522 B）；窗12 语音长按→真实 SenseVoice→自动发送 PASS（手机 TTS 作声源；PC 扬声器入麦为空已记录） | 清晰近场准确率未评；`api-speech-to-text`/`ui-voice-input` 已禁用（`disabled`）；转写原文/音频不落盘 |
| **gz 部署包 / relay 生产** | 0.2.0 已部署生产前缀；0.2.1 不升级 | [`deploy/relay-gz/README.md`](deploy/relay-gz/README.md)：候选 53,065 B / `a936d5e4…`；healthz 200 `{"alive":true,"version":"0.2.0"}`；旧 0.1.0 包 52,976 B / `36df501d…` 本地保留；证书 notAfter **2027-02-23** | 测试前缀保留不对外用；历史回读缺口；2027-01 下旬复核 ACME 续期 |
| **npm 发布** | **npm 仍为 0.1.0；0.2.0/0.2.1/0.2.2 未发布** | npm 已发布 **`@dsh-shot/dshmobile-gateway@0.1.0`**（2026-12-18 21:31 +08:00；tarball 27 项、68,919 B / `f3698f4b…`）；0.2.1 以本地 canonical vendor 部署，未 npm publish、未 git 打标；0.2.2 候选未发 npm | 后续发布策略由 协调方/决策人 定；当前交付以本地 vendor 与冻结候选为准；可选 npm 账号/2FA 见 待确认清单 |
| **0.2.1 投影缓存修复** | **PASS（23:31:27）** | `021-projcache-window-20261219-233000`：DryRun 4/1→rebased 4→post/final 0/5；Host 18208/51501；invariants PASS；nonTargetCount=1（协调方会话只记录）；p53 回归 26/26；p54 PC Web UI PASS（4 标题恢复、e5612 按 B） | 备份 `021-projcache-remediation-backup-20261219-233000`；失败备份 `…-230500` 保留取证；删除缓存不恢复标题（已证伪） |
| **0.2.2 OTA / Android 基础** | **最终内部候选（定版候选）；未发布/未部署；CH-B PASS（含 PARTIAL/NOT_RUN）、CH-A r11 PASS_WITH_TOLERANCE（分页 02 raw 3001ms）；可进入定版准备，待决策人 材料** | [最终候选交付报告](docs/0.2.2-最终候选交付报告-20261220.md)、[0.2.2 定版前状态](docs/0.2.2-定版前状态-20261220.md)、[0.2.2 内部候选交付准备](docs/0.2.2-内部候选交付准备-20261220.md)：OTA 参考实现 `DshMobile/ota/` tests **49/49**；Harmony OTA M3 阶段A；Android M1b/M2 + OTA M4；公钥 `pending-lb-confirmation`、线上 manifest/`.sig`/下载页 **404**；私钥 `secrets/ota-manifest-ed25519.key`（119 B）待决策人；0.2.2 无生产维护窗/回滚资产 | 决策人 公钥/私钥 + release 签名/Android keystore + gz 路由/上传 + 正式构建/去 sourceMaps/回归；CH-A r11 3001ms 已裁定容差通过、不再要求占窗；对齐差异/历史 NOT_RUN 保留；见 [待确认清单](docs/0.2.2-待确认材料清单-20261220.md) |

## 4. 如何运行（命令原文 + 工作目录）

> 下列命令来自组件 README/预演记录；E2E 依赖四个包的 `dist`，直接运行前需已构建；`run-e2e.ps1`/`run-headless-success.ps1` 会先构建。

### 4.1 协议包

工作目录：工作区根 `<workspace>`

```powershell
# 类型检查、构建、构建测试（借用网关 node_modules 的 TypeScript）
& 'dsh-plugins\dsh-mobile-gateway\node_modules\.bin\tsc.cmd' -p 'DshMobile\packages\protocol\tsconfig.json' --noEmit --typeRoots 'dsh-plugins/dsh-mobile-gateway/node_modules/@types'
& 'dsh-plugins\dsh-mobile-gateway\node_modules\.bin\tsc.cmd' -p 'DshMobile\packages\protocol\tsconfig.build.json' --typeRoots 'dsh-plugins/dsh-mobile-gateway/node_modules/@types'
& 'dsh-plugins\dsh-mobile-gateway\node_modules\.bin\tsc.cmd' -p 'DshMobile\packages\protocol\tsconfig.test.json' --typeRoots 'dsh-plugins/dsh-mobile-gateway/node_modules/@types'
# 行为测试（75/75）
node --test "DshMobile\packages\protocol\test-dist\test\*.test.js"
```

### 4.2 relay / bridge / gateway 包测试

```powershell
# 工作目录：DshMobile\packages\relay
npm test                 # exit 0（26/26）

# 工作目录：DshMobile\packages\bridge
npm test                 # exit 0（22/22）

# 工作目录：dsh-plugins\dsh-mobile-gateway
npm run typecheck        # exit 0
npm test                 # exit 0（67/67：0.2.1 archive/workspace scope/phone workspace）
npm run build            # exit 0

# 工作目录：dsh-plugins\dsh-mobile-pairing-tool
node --test test/*.test.mjs   # exit 0（12/12）
```

### 4.3 本地全链路 E2E 与 headless 成功回合（历史基线）

```powershell
node DshMobile\e2e\run-e2e.mjs
node DshMobile\e2e\headless-success.mjs
powershell -NoProfile -ExecutionPolicy Bypass -File DshMobile\e2e\run-e2e.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File DshMobile\e2e\run-headless-success.ps1
```

### 4.4 鸿蒙 APP 构建与主宿测试

```powershell
# 工作目录：DshMobile\apps\harmony
& 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat' assembleHap --no-daemon -p product=default
# 工作目录：工作区根
node DshMobile\apps\harmony\test\run-host-tests.mjs
```

当前 0.2.2 内部候选 signed HAP 为 `dshmobile-0.2.2-signed-C6475A5F.hap`（**2,167,676 B / SHA-256 `C6475A5F51AF61246817CFE42697CC46721EA221E570335098522F47819991E3`，0.2.2/4**，debug 签名 + 含 `ets/sourceMaps.map`；verify/脱敏 15 entries/16 classes/0 命中/图标/内容绑定 PASS；**CH-B 回归 PASS（含 PARTIAL/NOT_RUN）**）；主宿测试 **1179/1179**（`v1 732 + OTA 447`）。旧 `D2401C49`/`3C5B1F20`/`46F1181F`/`266BA2A5` 作废保留历史；0.2.1 已内部交付 `69DD8408`（1,737,327 B / `69DD8408…A2C9`，窗12 PASS_WITH_LIMITATIONS）与 `B7B800E7`、0.2.0 `06EECF4B`/`1488C47B`、0.1.0 `E18A55B2`/`F22194EC` 保留。**正式 release 构建/去 sourceMaps/对外发布未做**。

### 4.5 0.2.1 生产/回滚只读校验命令（不打印凭据）

```powershell
# 只读健康（预期 version 0.2.1；无 token 401）
$inst = Get-Content -Raw "$env:LOCALAPPDATA\dsh-mobile-gateway\instances\desktop.json" | ConvertFrom-Json
$r = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/dsh-mobile/v1/health" -f $inst.port) -Headers @{ Authorization = 'Bearer ' + $inst.bridgeToken }
$r | ConvertTo-Json -Depth 6

# 只读缓存 DryRun（当前预期 needsRebase=0 / alreadyRebased=5；不在 Host 树内可直接读）
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File DshMobile\scripts\prod-021-remediate-projcache.ps1 -DryRun

# 只读缓存窗 DryCheck（写结果目录，须用新 ResultDir；不改生产）
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File DshMobile\scripts\prod-021-cache-remediation-window.ps1 -DryCheck -ResultDir DshMobile\probe\run\<新结果目录>
```

- 0.2.1 维护窗/缓存窗的正式 Apply 均由 协调方 经 WMI/VBS 在 Host 树外执行；旧 `prod-021-preflight.ps1`/`prod-021-maintenance.ps1 -DryCheck` 对已迁移生产按设计为 NO_GO，勿重复运行迁移维护窗。详见 [HANDOFF](HANDOFF.md) §2。

## 5. 安全与红线摘要

- **E2E 终点与密钥**：业务密文在手机 APP 与网关插件之间加解密；relay/bridge 不持 E2E 密钥、不解析内层、不持久化业务帧；relay 只持久化 bridge/设备 token 哈希与设备元数据；bridge 不开放本机入站端口。
- **生产变更受控**：0.2.1 维护窗（22:07）只改 profile gateway 依赖/junction 与迁移数据（只处理 5 个审计确认目标）；缓存窗（23:31）只改 4 个归档目标的投影缓存 identity；`cordis.patch.yml`/`cordis.yml` 哈希未变；先备份、失败自动回滚、结果 JSON 可复核。详情见 [0.2.1 生产部署与缓存修复回执](docs/0.2.1-生产部署与缓存修复回执-20261219.md)。
- **日志与发布物脱敏**：relay/bridge/网关日志只输出白名单状态/计数/路由元数据，不记 token、配对秘密、正文、密文、sessionId/method；审计仅元数据（sessionId 为 SHA-256）。**0.2.2 最终候选 HAP `C6475A5F` 15 entries / 16 classes 扫描 0 命中；0.2.1 历史 HAP `69DD8408` 同样 0 命中**；0.2.2 候选 APK 静态扫描无生产/测试私钥；窗12 证据 151 文本 0 命中；p54 证据无敏感数据；A 测试截图二维码遮盖/口令占位；r11 证据 24 文件敏感扫描 0。
- **音频不落盘**：`voice.transcribe` 音频仅在内存流转，不进日志/审计/证据；转写原文/音频不入证据。
- **默认离线与最小权限**：语音默认本机 SenseVoice，在线开关默认关；**Harmony 0.2.2 候选**权限仅 `INTERNET + MICROPHONE`（无 CAMERA）；**Android 0.2.2 候选**权限为 `INTERNET`、`CAMERA`、`RECORD_AUDIO`、`REQUEST_INSTALL_PACKAGES`（+androidx 自动合并权限），用于扫码/语音/OTA 安装引导，无存储/位置/通讯录/通知等新增危险权限。
- **WSS 与证书**：APP 只接受 `wss://`，无自定义 CA、无跳过校验；relay 域名 `gz.trae.show` 已在 gz 侧建 nginx vhost + Let's Encrypt 证书（实测 `https://gz.trae.show/dsh-mobile/healthz` = 200）；OTA/STUN 证书仍为 `gz.trae.show`。
- **证据口径**：MOCK ≠ 真实模型；未签名 HAP 不作安装/发布物；主宿测试不是 ArkTS 真机运行；CH-B 真机结论以 [DELIVERY.md](DELIVERY.md) 与各窗回执为准；未验项不记通过；**0.2.2 最终候选 HAP `C6475A5F` 为 debug 含 sourceMaps 最终内部候选（定版候选），CH-B 有效窗 PASS（含 PARTIAL/NOT_RUN），未发布/未部署/未对外交付**；0.2.1 历史交付 `69DD8408` 亦为 debug + sourceMaps 内部交付。

## 6. 0.2.1 历史未关闭项（2026-12-19；0.2.2 当前见 §0 与 待确认清单）

> 以下为 0.2.1 已内部交付时的未关闭/待批复清单，作为历史保留；**0.2.2 当前未关闭项与下一步见 §0、[0.2.2 内部候选交付准备](docs/0.2.2-内部候选交付准备-20261220.md)、[0.2.2 待确认清单](docs/0.2.2-待确认材料清单-20261220.md)**。

1. **0.2.1 已部署并验证**：生产 Host 18208/51501、gateway 0.2.1、relay 0.2.0、bridge Running、profile bundles 12/deps 10、workspace 手机端 9 / archived 766 / default 753、缓存 DryRun 0/5；CH-B 窗12 PASS_WITH_LIMITATIONS；Host 维护窗/缓存修复窗/PC Web UI 复核均 PASS；4 归档标题恢复、e5612 按 协调方 口径 B 原生 blank 隐藏；测试会话/active 设备保留；决策人 既有会话未动。
2. **当前交付候选 HAP**：`dshmobile-0.2.1-signed-69DD8408.hap`（1,737,327 B / SHA-256 `69DD8408…A2C9`，0.2.1/3，debug + sourceMaps，窗12 PASS_WITH_LIMITATIONS）；`B7B800E7`、`06EECF4B`、`1488C47B`、`E18A55B2` 等历史保留。
3. **残余 / 未验**：语音 60s 自动停止、首次麦克风权限拒绝、断线/未配对/超时/`voice_unavailable`；范围空态「当前范围内暂无会话」；摄像头实扫 BLOCKED（扫码回调写剪贴板路径未覆盖）；观察② `errorText` 未重触发；P-02/P-15/P-16/P-17 主动切网/P-04 未配对·权限拒路径、`apiRemoteAbsent` UNVERIFIED；p54 未重探 gateway/bridge/relay、未验取消归档、e5612 作为当前会话显示性按 B 未验；窗12 外部并发 `2dcae25a`/`f4d0ea46` 与 `41bbac14` 一次语音 prompt 已记录；历史 relay previous/备份回读记录缺口。
4. **backlog**：网关早到 `device_hello` 回 `pake_error` 防御性加固（协调方裁定本版不做）；APP/网关手机端判定一致性；隐藏集合异步落盘无串行；迁移无单实例锁；旧 `prod-af-*` 默认 0.2.0；`preflight/maintenance DryCheck` 对已迁移生产 NO_GO，缓存窗以新包装 DryCheck 为准。
5. **发布**：**内部交付**；正式对外需 release 签名 + 去 sourceMaps；gateway/pairing-tool 0.2.0/0.2.1 暂不上 npm（npm 仍 0.1.0）；relay 0.2.0 已部署；未 git 打标。
6. **0.2.2 OTA / Android 基础（2026-12-19 当时计划；当前为最终内部候选/定版候选）**：截至 2026-12-20 18:25–18:40，OTA 参考实现、Harmony M3、Android M1b/M2/OTA M4、双端最新在底与 Android 图标/定版前修复、双端快速配对（Harmony p81 / Android p91 ON UI 修复）、Harmony TTS 停止刷新修复已闭环为最终候选（HAP `C6475A5F` / APK `473d2e9a`）；**CH-B PASS（含 PARTIAL/NOT_RUN）、CH-A r11 PASS_WITH_TOLERANCE（分页 02 raw 3001ms）；可进入定版准备**；残余/对齐差异按既有记录保留；决策人 材料未齐；正式 release/去 sourceMaps/OTA 上线/0.2.2 部署未做；当前状态见 §0 与[最终候选交付报告](docs/0.2.2-最终候选交付报告-20261220.md)。原计划：10–16 人日；独立 OTA 路径（`gz.trae.show`）；Ed25519 清单私钥项目生成后交 离线保管（内部记录）、公钥内置；Android M1b/M2 提前到 0.2.2 前；Harmony release 签名+去 sourceMaps 前置；OTA 不发 npm；XDownload 延后；排期 Jmail → EasySSH → DshMobile。
7. **已关闭**：0.2.1 维护窗首败（p49 修复重试 PASS）；缓存窗首败（p53 修复重试 PASS）；F-01（p48 修复 + p47 复验 PASS + 窗12 实机）；e5612 验收口径 B；0.2.0 A–F/帧序/窗10/11/E18A55B2 历史；Host 脱离控制台；p22/p23 历史修复。

## 7. 变更历史（2026-12-18 / 2026-12-19，历史记录）

- **12-18 19:05–21:39** 开工；protocol/gateway/relay/bridge 骨架、本地 E2E 14/14、headless MOCK 9/9、SenseVoice 隔离、npm 0.1.0 发布、gz relay 测试前缀、真实 WSS headless 10/10（MOCK 模型）。
- **12-19 06:43–09:00** 决策人 自动签名；CH-B 窗1–窗5：窗1 P-01 FAIL→HUKS/SPKI 修复；窗3 加密/TTS PASS；窗4 P-10/11/12/18+录音核心 PASS；窗5 PASS_WITH_OBSERVATIONS；HAP F22194EC。
- **12-19 12:03–13:40** 0.1.0 生产启用三次尝试（第三次 SUCCESS）；12:40 黑窗事故→p21；窗7 FAIL→p22（22/22）；窗8 PASS_WITH_OBSERVATIONS→p23（358/358）；窗9 PASS_WITH_OBSERVATIONS；E18A55B2 为 0.1.0 历史交付。
- **12-19 18:15–19:31** 0.2.0 A–F 实现与定版：A 工具/B 扫码+口令/C v2 PAKE/D/E/F；HAP `1488C47B`；host 478/478；gateway 58/58；relay/bridge/pairing-tool 测试；A 测试 5/5。
- **12-19 19:40–20:40** 0.2.0 生产部署（Host 14260/60786、gateway/relay 0.2.0、bridge 21464）；A 真实模型 5/5；窗10（1488C47B）暴露 PAKE 帧序竞态；p36 修复（`SerialSendQueue`，host 478/478）→ HAP `06EECF4B`；窗11 PASS；0.2.0 final 收尾文档。
- **12-19 20:57–21:55** 0.2.1 实现（gateway/protocol 75/75、67/67；APP 列表 host 510→545；语音改版 545；Android 设计对齐）；p47 独立复审 F-01 blocking → p48 `sessionContentKey`/`sessionGroupRenderKey` 修复 → host **553/553** → HAP **`69DD8408`**（1,737,327 B / `69DD8408…A2C9`，0.2.1/3，debug+sourceMaps，verify/脱敏 0 命中/图标 PASS）→ p47 F-01 复验 PASS 无新 blocking。
- **12-19 21:56–22:07** 0.2.1 Host 维护窗首次 `FAIL_ROLLED_BACK`（判据误读 `targets[].archived`，自动回滚成功）→ p49 修复（回归 9/9）→ 重试 `021-maintenance-20261219-2210` **PASS**（22:07:47；迁移 5/5、gateway 0.2.1、workspaceVerify PASS、Host 3160/53212、relay 0.2.0、bridge online）。
- **12-19 22:11–22:44** CH-B 窗12（HAP 69DD8408）：**PASS_WITH_LIMITATIONS**——左滑隐藏/恢复、归档 PC 同步 765→766（ok 1449ms）、运行中冲突无副作用（conflict 2807ms）、分组/三档范围/归档开关/搜索、旧会话只读、语音长按自动转写发送（真实 SenseVoice）、文字 OK12/图片回归；devices 10/9/1；生产未动；request released；受限项入残余。
- **12-19 22:16–22:49** PC Web UI 手机端分组核验（首次 5/5 可见，随后 e5612 因原生 blank 隐藏 + 4 归档标题「未命名」）；p51 定位投影缓存 identity 不匹配（删除缓存无效，需 rebase）；协调方 22:49 裁定 e5612 口径 B。
- **12-19 23:00–23:10** 缓存修复小窗首次失败：remediation 写入 4/4 正确、自动回滚成功，但 `cacheDiff`/回滚不变量计入非目标 协调方会话，终局误标 `FAIL_ROLLBACK_FAILED`；p53 目标感知判据修复（回归 26/26；p51 17/17+38/38）；DryCheck READY。
- **12-19 23:30–23:31** 缓存修复小窗重试 **PASS**（23:31:27）：DryRun 4/1→rebased 4→post/final 0/5；Host 19156/63636 → **18208/51501**；bridge 重启在线（`bridge-20261219-233122.out.log`）；relay 0.2.0；invariants PASS；nonTargetCount=1；workspace phone 9/archived 766 未变。
- **12-19 23:33–23:36** p54 PC Web UI 缓存修复后只读复核 **PASS**：4 归档目标标题全部恢复（`DshMobile prod test ping`、`DshMobile 窗9 复验`、`DshMobile 窗10 回归 OK10`、`DshMobile 窗11 回归确认`）；e5612 按 B 不出现/搜索 0；手机端 5/5；A 测试 5 个在 default 且标题正常；全程只读哈希未变。
- **12-19 23:37** 0.2.1 final 文档收尾：PROGRESS/DELIVERY/HANDOFF/README 更新；新建 [0.2.1 生产部署与缓存修复回执](docs/0.2.1-生产部署与缓存修复回执-20261219.md)；0.2.2 OTA/Android 基础计划入档。
- **12-19 晚–12-20** 0.2.2 内部候选推进：p56 Android M1b、p57/p61 OTA 参考实现（49/49）、p58 release 材料、p59 Harmony OTA M3、p60 Android M2；p62/p63 CH-A 隔离栈/本地传输、p64 配对时序修复、p65 Harmony 消息列表、p66 Android 配对 UX、p67 Harmony OTA URL 校验、p68 Android 消息列表、p69 HAP 0.2.2/vc4 `266BA2A5`（host 1038/1038）、p70 Android OTA M4（core 79 + app 200/200，APK `efbf585a`）；CH-A M2/OTA M4 已验有残余；CH-B 两窗 `ABORT:DEVICE_LOCKED`（行为全部 NOT_RUN）；生产仍 0.2.1、0.2.2 未交付/未发布/未部署；07:35 收尾文档与两份 0.2.2 材料清单落盘。
- **12-20 08:40–11:00** 定版前修复与文档同步：p72 Harmony 隔离栈准备（`46F1181F`，host 1046）；p73 Harmony 聊天式最新在底；p74 Android 最新在底（`93a3e1a9`，app 235）；p75 Android 图标（`e39dc22f`）；p76 Android ANR/分页首开滚底/TTS 竞态/隔离栈 inject-message（`d2123495`，core 79 + app 271/271）；p77 Harmony TTS 停止刷新（`D2401C49`，host 1153/1153）；CH-A 对 `e39dc22f` 图标+最新在底核心 PASS；CH-B 对 `3C5B1F20` 核心 PASS+部分 NOT_RUN；旧候选全部作废保留历史；p78 只读复核生产仍 0.2.1、更新四份收尾文档/内部候选/HAP 文档/待确认清单并新建[定版前状态](docs/0.2.2-定版前状态-20261220.md)。
- **12-20 12:22–18:40** p81/p82 快速配对候选（Harmony `C6475A5F` host 1179/1179；Android `ccbefb42` 79/309/309）→ CH-B 快速配对与 TTS 回归 **PASS**（含 PARTIAL/NOT_RUN；`req-mxvdpsaf-39z5p5` released）→ p91 Android 快速配对 ON UI 状态修复（`473d2e9a`，79/316/316）→ CH-A r7/r9/r10 历史修程（SAS 2539/2614/2583ms）→ CH-A r11 最终有效窗：分页 02 raw **3001ms**、PC 注入 A/B 全闭环、快速配对 ON SAS **2825ms**/0 点击、归档只读/分组/E2E、收尾/生产 PASS；分页 01 search fallback 非门禁；**协调方 r11 裁定分页 02 3001ms PASS_WITH_TOLERANCE；0.2.2 可进入定版准备；不自行发布；不再占窗** → p98 最终候选文档同步（生产仍 0.2.1；0.2.2 未发布/未部署/未对外交付；待决策人 正式发布材料）。

## 8. 文档状态备注

- **CH-B 真机状态**：0.2.2 最终有效窗为 [快速配对与 TTS 回归回执](docs/CH-B-Harmony-快速配对与TTS回归回执-20261220.md)（`C6475A5F`：**PASS** 含 PARTIAL/NOT_RUN——OFF 手点/ON 自动确认无人工点击→成功/E2E（SAS 1.2s 截图 NOT_CAPTURED）/ON 持久化/冷启/重连不触发；TTS 停止刷新读 2 停 2；手机 0/PC 注入 0/新 prompt 0；自动 live 新回复/全量升序/图标/声学 NOT_RUN）；历史为 [最新在底部回执](docs/CH-B-Harmony-最新在底部回执-20261220.md)（旧候选 `3C5B1F20`）、[窗口回执](docs/CH-B-Harmony-0.2.2窗口回执-20261220.md)、[重试回执](docs/CH-B-Harmony-0.2.2重试回执-20261220.md)、[复检回执](docs/CH-B-Harmony-0.2.2复检回执-20261220.md)（两窗 `ABORT:DEVICE_LOCKED`，第三窗 `ABORTED_PARTIAL` 已整改）；CH-B 其余 NOT_RUN 按既有记录保留。0.2.1 历史以 [窗12 回执](docs/CH-B-真机窗口回执-20261219-窗12.md) 与 [p54 复核](docs/0.2.1-PC-WebUI-缓存修复后复核-20261219.md) 为准；[MVP验收状态-20261219.md](docs/MVP验收状态-20261219.md) 为窗1–窗5/窗8 历史汇总。
- **E2E 历史 runId**：保持为证据文件值（`20261218134156-57f2f3` / `20261218134312-66d9c1` / `20261218134355-c817a6`，WSS 约 34.0s）；旧记录为更早运行，历史回执保持原样。
- **HAP 状态**：**0.2.2 当前内部候选** `dshmobile-0.2.2-signed-C6475A5F.hap`（2,167,676 B / `C6475A5F…991E3`，0.2.2/4，debug + 含 sourceMaps，p81 host 1179/1179；CH-B 回归 PASS 含 PARTIAL/NOT_RUN，**未定版/未交付/未发布**）；旧 `D2401C49`/`3C5B1F20`/`46F1181F`/`266BA2A5` 作废保留历史；0.2.1 已内部交付 `69DD8408`（1,737,327 B / `69DD8408…A2C9`，0.2.1/3，窗12 PASS_WITH_LIMITATIONS）与 `B7B800E7`、`06EECF4B`/`1488C47B`、`E18A55B2`/`F22194EC`/`B35D2C8D` 保留；正式 release 签名/去 sourceMaps 未做。HAP 签名历史章节保留在 [`apps/harmony/README.md`](apps/harmony/README.md) §3。
- **npm 发布**：[`npm发布预演-20261218.md`](docs/npm发布预演-20261218.md) 为历史记录；npm 事实以本页 §3 为准（0.1.0 已发布；0.2.0/0.2.1/0.2.2 未发布，生产使用本地 vendor）。
- **其它文档时间差**：历史回执/说明中的旧版本/旧端口/旧 HAP/旧设备数为历史口径（如 0.2.0 Host 14260/60786、gateway 0.2.0、HAP 06EECF4B、0.2.1 维护窗中间值 3160/53212、缓存失败回滚值 19156/63636）；当前 0.2.2 以本页 §0、[内部候选交付准备](docs/0.2.2-内部候选交付准备-20261220.md)、[待确认清单](docs/0.2.2-待确认材料清单-20261220.md) 与 CH-A/CH-B 回执为准。
- **缺口提示**：relay `previous`/`install-<ts>/` 回读记录、正式预检独立日志（0.2.0 历史）；0.2.1 首败窗口备份/失败备份均保留；p54 未重探 gateway/bridge/relay（只当场核 Host/HTTP）；缓存文件数随活跃会话变化（窗末 2336；23:35 只读 2338），不影响 DryRun 0/5。

## 9. 2026-12-20 追加：CH-A Android r4 harness（r3 真机失败修复；p88；不连设备）

> 性质：子代理 `p88-cha-harness-fix` 只改 CH-A 测试 harness/执行单/新文档/本地自检证据与本节；未改产品/APK/HAP/gateway/protocol/relay/bridge/OTA 参考库/生产/隔离栈 fixture；未连 CH-A/CH-B/真机、未跑 adb/hdc 设备命令；未发布/npm/git/coord/inbox/协调方。上文 §1–§8 为历史记录，未改。

- **r4 harness 已备，待重申请 CH-A 窗（无设备）**：`probe/run/cha-20261220-android-fixes-r4/{scripts/ui-xml.mjs,scripts/cha-pair-regression.mjs,README.md}`；APK 仍 `ccbefb42…`（39,892,129 B / 0.2.2 vc2）。修复 r3 真机窗（`req-mxvdaora-xhyk8o`，ABORT）暴露的测试脚本问题：
  - `UNPAIR_BUTTON_NOT_VISIBLE`：产品入口存在（`SettingsScreen.kt` L174-187「服务器与设备」卡片 `PillButton(UNPAIR)`、L232-239 确认框；历史 dump 显示在 `ScrollView [0,324][1152,2256]` 内）——根因为 harness 单向 8 次 220ms/55% 快滑（fling 越过目标）+ 仅按屏幕判可见 + 无 settle；r4 改为慢速短距手势 + settle dump + 按滚动容器 clip/面积判可点击 + 有界双向搜索（bounds 引导方向、无进展翻转、两端耗尽停止），解除配对记录 `unpairSearch` 依据。
  - 分页 02/01 `PAGINATION_BOTTOM_NOT_SEEN`：只读检查隔离栈投影缓存确认 r3 前 `分页测试-01/02` 已被历史窗口追加 turn（`列表测试消息 52` 之后有新消息，mtime 04:02/10:24 < r3 12:52），旧锚点判据必然失败；r4 增加“首开视口签名 vs 已验证底部签名”等价底部判据（保留 anchor52 首见 ms），不改 fixture；`SESSION_LIST_NOT_VISIBLE`/`LIST_GROUPS_NOT_SEEN` 由 `recoverToList`/`classifyScreen`/慢速 settle 扫描修复；分页失败分 `FAIL_TIMING`/`FAIL_NOT_AT_BOTTOM`/`FAIL_NAVIGATION`。
  - 注入判据：`notRun=true` → `NOT_RUN`（不再误记 FAIL）。
  - serial/mode：无写死 USB serial；`--serial` > `CHA_SERIAL` > `adb devices -l` 唯一在线设备（execute）；`channel.mode` 按 serial（`:`/mDNS/`.local` → wifi，否则 usb）。
  - 顺序保持：OFF 硬前置 → 回归（分组/分页/注入/归档/图标）→ 快速配对 OFF 默认 → ON 阶段（开关/重启/解除配对/ON 配对/恢复 OFF）；预算 40–50 分钟。
- **主机自检**：`--selftest`/`--check` **176/176 PASS**（r3 136 全保留 + r4 40 项：clip/可点击/解除配对、双向滚动状态机、底部视口签名（含被追加消息 fixture）、页面分类/恢复、serial 策略、注入 verdict）；`--check` exit 0 / `hostOk=true` / APK `ccbefb42…` 一致 / 栈 stopped 未变 / `hdcInvoked=0` `adbInvoked=0` `deviceActions=0`；`evidence/host-selftest.json`、`evidence/host-check.json`。
- 执行单：[CH-A-Android-0.2.2定版前修复重验执行单-r4-20261220.md](docs/CH-A-Android-0.2.2定版前修复重验执行单-r4-20261220.md)（r3 执行单保留）。**r3 真机结果（ABORT：UNPAIR_BUTTON_NOT_VISIBLE）不因本轮改动；0.2.2 仍内部候选，未定版/未交付/未发布/未部署，生产仍 0.2.1。**

## 10. 2026-12-20 追加：CH-A Android r4 真机失败诊断与 r5 harness（p89；不连设备，结论保持）

> 性质：子代理 `p89-cha-r4-diagnose` 只改 CH-A 测试 harness/执行单/诊断文档/本地自检证据与本节；未改产品/APK/HAP/gateway/protocol/relay/bridge/OTA 参考库/生产/隔离栈 fixture；未连 CH-A/CH-B/真机、未跑 adb/hdc 设备命令；未发布/npm/git/coord/inbox/协调方。上文 §1–§9 为历史记录，未改。

- **r4 真机窗 `req-mxvefg58-ycj575` 结果保持 ABORT（保持）**：硬前置 PASS；OFF 文案 `desc=false` 假阴性中止；分页 5020/5536ms `FAIL_TIMING`；PC 注入 #1 画面未观察；归档 `PC-归档-01` 未找到；列表分组 1 次滑动即停；ON 全部 NOT_RUN；收尾/生产未动 PASS。
- **r5 诊断（详见[诊断文档](docs/CH-A-r4真机失败诊断与r5-harness修复-20261220.md)）**：
  - 快速配对 OFF 说明：r4 只查可见节点 + 滚动未含说明；`switch=false` 实为 `switchChecked=false` 正常 OFF（`switchFound=true`）；源码/APK 文案绑定通过 → r5 从整份 dump 读文案并存 `switchState`/可见性。
  - 分页 5s：首次详情观察已完整匹配底部签名；r4 多一次 `waitDetailPage` dump + uiautomator dump/轮询开销，raw 不是首帧；r5 去重复并记录 tap/dump/poll/签名/重开阶段，raw 与 ≤3000ms 阈值不变。
  - PC 注入：产品 20s 自动刷新，r4 只等 8s/9s；服务端 seq 489/493 已回复；r5 用唯一文案并把观察窗扩到 38s/点击后 26s。
  - 归档：`PC-归档-01` 实际存在且 archived；PC 组折叠只显示前 3 条，r4 未展开 → r5 展开/`PC` 搜索 fallback。
  - 分组：r4 1 次指纹不变即停；r5 连续 2 次无进展才停，最多 24 滑 + `PC` 搜索 fallback。
- **r5 harness 已备，待重申请 CH-A 窗（无设备）**：`probe/run/cha-20261220-android-fixes-r5/{scripts/ui-xml.mjs,scripts/cha-pair-regression.mjs,README.md,evidence/r4-diagnosis.json}`；APK 仍 `ccbefb42…`（39,892,129 B / 0.2.2 vc2）。ON 阶段流程/阈值保持不变。
- **主机自检**：`node DshMobile\probe\run\cha-20261220-android-fixes-r5\scripts\cha-pair-regression.mjs --selftest` / `--check` **186/186 PASS**（r4 基线 176 全保留 + r5 新增 10：ui-xml 8 + harness 2）；`--check` exit 0 / `hostOk=true` / APK `ccbefb42…` 一致 / 栈 stopped 未变 / `hdcInvoked=0` `adbInvoked=0` `deviceActions=0`；`evidence/host-selftest.json`、`evidence/host-check.json`。
- **执行单/决定项**：[CH-A-Android-0.2.2定版前修复重验执行单-r5-20261220.md](docs/CH-A-Android-0.2.2定版前修复重验执行单-r5-20261220.md)。需 协调方：重申请 CH-A 窗（40–50 分钟）；分页若 r5 仍 >3s，先按观察时延≠首帧补 `screenrecord` 帧级取证再决定产品性能/阈值（阈值调整单独裁定）；确认归档/分组 UI fallback 与 `--allow-replace-once`（默认 0）。0.2.2 仍内部候选，未定版/未交付/未发布/未部署，生产仍 0.2.1。

## 11. 2026-12-20 追加：CH-A Android r5 真机失败诊断与 r6 harness（p90；不连设备，结论保持）

> 性质：子代理 `p90-cha-r5-diagnose` 只改 CH-A 测试 harness/执行单/新文档/本地自检证据与本节；未改产品/APK/HAP/gateway/protocol/relay/bridge/OTA 参考库/生产/隔离栈 fixture；未连 CH-A/CH-B/真机、未跑 adb/hdc 设备命令；未发布/npm/git/coord/inbox/协调方；未打印敏感数据。上文 §1–§10 为历史记录，未改。

- **r5 真机窗 `req-mxvf8uq7-skor08` 结果保持 ABORT（保持）**：硬前置/OFF 默认与文案/列表分组/E2E/归档只读/图标复核/收尾/生产未动 PASS；分页 02/01 `FAIL_NAVIGATION`（`SESSION_NOT_FOUND: 分页测试-02/01 steps=4 stop=stop-exhausted`）；PC 注入 0/2 `NOT_RUN`；快速配对 ON 新邀请提交后 `FAST_PAIR_ON_AUTO_CONFIRM_TIMEOUT: elapsed=81278ms class=idle`（`sasWindowObservedMs=null`、脚本确认点击 0、`restoredOff=false`）；r4 的 5020/5536ms 仍是最近分页计时证据。
- **r5 诊断（详见[诊断文档](docs/CH-A-r5真机失败诊断与r6-harness修复-20261220.md)）**：
  - 分页导航：`PC` 搜索 fallback 清空搜索后只 sleep 500ms 未等 `refreshSessions(true)` 重绘，`openSessionFromList` 从 PC 组/底部位置扫描，双向各端 2 次无进展 4 步耗尽；另 `AppController.refreshSessions` 在 `sessionsLoading=true` 时跳过新查询。属 harness 导航，不是 fixture/产品列表/性能证据 → r6 清空并等刷新落地、回顶部、全列表扫描、ASCII 安全标题搜索 fallback（`02`/`01`，精确标题节点）、详情 `detail` + `detailSessionId`、回列表清 fallback 查询。
  - ON 超时：隔离栈审计（只读）显示 ON 提交 `05:56:51.903Z` 后 `pake_start ok`（52.259）、`pake_ok ok`（52.305）、`session.list ok`（54.606）→ 协议层自动确认/配对/认证已成功，排除 ON 未生效/未触发/未提交/邀请过期/脚本点击。r5 等待只接受 `classifyPairing==='done'` 且失败即丢 `on.pairing` 与轮询；`class=idle` 仅表示最后一次成功 dump 是配对页 idle。主假设 H1 harness 观测/等待；H2 产品 UI 状态异常（协议已配对但界面回到/停在 idle 或进程重启）未排除 → r6 在 `fastPairing.on.onAttempt` 保留逐 poll trace、超时字段、审计白名单 tail、过滤 logcat 投影（无正文/token）、仅会话列表截图（配对页/SAS/邀请 JSON 不截图），并接受 `done` 或已配对会话列表为终止成功信号；PASS 仍需 `sasObserved=true`、阈值不变。
- **r6 harness 已备，待重申请 CH-A 窗（无设备）**：`probe/run/cha-20261220-android-fixes-r6/{scripts/ui-xml.mjs,scripts/cha-pair-regression.mjs,README.md,evidence/r5-diagnosis.json}`；APK 仍 `ccbefb42…`（39,892,129 B / 0.2.2 vc2）。
- **主机自检**：`node DshMobile\probe\run\cha-20261220-android-fixes-r6\scripts\cha-pair-regression.mjs --selftest` / `--check` **200/200 PASS**（r5 基线 186 全保留 + r6 新增 14：ui-xml 11 + harness 3）；`--check` exit 0 / `hostOk=true` / APK `ccbefb42…` 一致 / 栈 stopped 未变 / `hdcInvoked=0` `adbInvoked=0` `deviceActions=0`；`evidence/host-selftest.json`、`evidence/host-check.json`。
- **执行单/决定项**：[CH-A-Android-0.2.2定版前修复重验执行单-r6-20261220.md](docs/CH-A-Android-0.2.2定版前修复重验执行单-r6-20261220.md)。需 协调方：重申请 CH-A 窗（40–50 分钟）；`--allow-replace-once` 默认 0；ON 若 SAS 1.2s 窗口 `NOT_OBSERVED` 是否接受 JVM+CH-B+审计等价证据或加 `screenrecord`（阈值不改）；若证据指向 H2 则另立产品任务；分页阈值/性能口径沿用 r5 待决。**0.2.2 仍内部候选，未定版/未交付/未发布/未部署，生产仍 0.2.1；r5 结果不因 r6 修复改变。**

## 12. 2026-12-20 追加：CH-A Android r7 真机失败诊断与 r8 harness（p93；不连设备，结论保持）

> 性质：子代理 `p93-cha-r7-harness-fix` 只改 CH-A 测试 harness/执行单/诊断文档/本地自检证据/README/内部候选交付准备；未改产品/APK/HAP/gateway/protocol/relay/bridge/OTA 参考库/生产/隔离栈 fixture；未连 CH-A/CH-B/真机、未跑 adb/hdc 设备命令；未发布/npm/git/coord/inbox/协调方；未打印敏感数据。上文 §1–§11 为历史记录（r6/r7 回执与 PROGRESS §24 另见），未改。

- **r7 真机窗 `req-mxvhwx7u-qoeguk` 结果保持 FAIL（保持）**：硬前置 PASS；快速配对 ON PASS（SAS 2539ms≥1200、脚本 0 点击、done→E2E 5042ms）；持久化/冷启/重连不触发/解除本机隔离配对/restore UI OFF PASS；归档只读/列表分组/E2E/图标人工复核 PASS；手机消息 0/TTS 0/offers 2；收尾/生产 PASS。分页 01 经 list 2425ms PASS；02 主路径 3 次未命中→`search:02` 2631ms `SEARCH_FALLBACK_NOT_GATE`（`fullListCandidate=false`）。PC 注入 A PASS（15,764ms，seq 513/517）；B FAIL `CHAT_SCROLL_UP_FAILED`（8 次上翻仅第 1 次指纹变化，A 用户+回复仍在视口，第 2 次注入未发出，累计 1/2）。
- **r8 诊断（详见[诊断文档](docs/CH-A-r7真机失败诊断与r8-harness修复-20261220.md)）**：
  - 02：r7 `listPreparation.state` 为 `phoneGroupSeen=false, pcGroupSeen=true, clearPresent=false, searchQueryEmpty=true, expandAllVisible=true`（全列表已渲染、视口停在 PC 组）；审计 `07:08:40Z` 起每次刷新 `session.list ok bytes=6019`（全列表），排除刷新未完成/网关仍过滤。根因：`fullListCandidate` 要求手机端组头在视口（清空 PC 搜索后 LazyColumn 保持 PC 组锚定→永远 false）+ r4–r7 慢速短距手势在列表 `changedSwipes=0`（r3 快手势 220ms/55% 有位移）+ 清空后未收起 IME。r8：全列表判据改为“无清空+查询空+(手机端组可见 或 PC 折叠开关 展开全部/收起)+(折叠开关 或 ≥3 行最后活动)”，单条搜索残留判 false；清空后 hide IME；fast-first 手势变体（220ms/50%…650ms/32% 兜底）+ 安全中段/`pickScrollContainer`；`scrollListToTop` 提前停于手机端组可见并记录 `variantsUsed`；分组 fallback 清空后显式回顶；`navSteps/listAttempts/listPreparation` 记录详细字段；**只有 `openedVia=list` 计 ≤3000ms，搜索 fallback 仍单列且不判 FAIL_TIMING**。
  - PC 注入 B：`SessionDetailScreen.kt` 为升序 LazyColumn（旧在上/最新在下），看更旧=手指向下（y1<y2）；`scrollSwipeGesture('up')` 返回 y1=lo<y2=hi（手指向下），r7 方向语义正确、不是反了；根因是慢速 650ms/30% 手势未产生位移（与列表同源）。另 r7 `positionHeld` 依赖 `列表测试消息 N` 编号而 02 无该文本（`maxListNumber=null`）⇒ 上翻成功也会 false（r8 回退消息视口签名哈希锚点）；视口容器用 `pickScrollContainer` 防护。浮钮按产品源码 `!atBottom && unseenCount>0`：上翻无新消息不显示，注入 B 到达后才出现——r8 按此流程（上翻 A 离开视口→发 B→轮询浮钮→点击→回底清除），B 前若已有浮钮则记录并视为已离开底部。r8 方向 `up` fast-first 变体最多 10 次 + 逐次轨迹；预算/阈值不变。
- **r8 harness 已备，待重申请 CH-A 窗（无设备）**：`probe/run/cha-20261220-android-fixes-r8/{scripts/ui-xml.mjs,scripts/cha-pair-regression.mjs,README.md,evidence/{host-selftest.json,host-check.json,r8-diagnosis.json}}`；APK 仍 `473d2e9a…`（39,895,717 B / 0.2.2 vc2）。
- **主机自检**：`--selftest`/`--check` **226/226 PASS**（r7 211 基线 + 新增 15：ui-xml 8 + harness 7）；`--check` exit 0 / `hostOk=true` / APK `473d2e9a…` 一致 / 栈 `stopped` 未变 / `hdcInvoked=0` `adbInvoked=0` `deviceActions=0`；`--plan` exit 0（schema `cha-android-0.2.2-r8-plan/v1`）。
- **执行单/决定项**：[CH-A-Android-0.2.2定版前修复重验执行单-r8-20261220.md](docs/CH-A-Android-0.2.2定版前修复重验执行单-r8-20261220.md)。需 协调方/主会话：自检全绿后申请 CH-A r8 窗（40–50 分钟，上限 55）；产品 vs harness 目前无需产品决定，r8 一窗验证；仅当 fast 手势已有位移/全列表已识别但 02 仍打不开，或上翻已离开底部但浮钮/回底不工作时升级产品调查。**0.2.2 仍内部候选，未定版/未交付/未发布/未部署，生产仍 0.2.1；r7 结果不因 r8 修复改变。**

## 13. 2026-12-20 追加：CH-A Android r8 真机失败诊断与 r9 harness（p95；不连设备，结论保持）
> 性质：子代理 `p95-cha-r8-harness-fix` 只改 CH-A 测试 harness/执行单/诊断文档/本地自检证据/README/内部候选交付准备；未改产品/APK/HAP/gateway/protocol/relay/bridge/OTA 参考库/生产/隔离栈 fixture；未连 CH-A/CH-B/真机、未跑 adb/hdc 设备命令；未发布/npm/git/coord/inbox/协调方；未打印敏感数据。上文 §1–§12 为历史记录，未改。
- **r8 真机窗 `req-mxvjeuqa-9wt6uj`（APK `473d2e9a`）结果保持 ABORT（保持）**：硬前置 PASS（配对 2441ms / E2E 4832ms；ANR 0/80,630）；列表分组/E2E PASS（fast-first 3 滑 1 变）；快速配对 OFF 默认/文案 PASS；ON 启用/持久化/重连不触发 PASS；手机消息 0/TTS 0/收尾/生产 PASS。分页 02/01 `FAIL_NAVIGATION`（02 `listPreparation.state.searchQueryEmpty=false/clearPresent=false/无分组无行`、`scrollTop` 6 滑 2 变耗尽、`refreshRetry=refresh-button-not-visible`；01 `recoverToList exhausted`）；PC 注入 0/2、归档 NOT_RUN；ON 解除配对 `UNPAIR_BUTTON_NOT_VISIBLE`（6 滑 stop-exhausted）→ ON 自动确认 NOT_RUN；restore UI OFF FAIL（`FAST_PAIR_SWITCH_NOT_FOUND located=false`，最终 pm clear 复位）。
- **r8 失败根因（只读 dump 几何 + r8 字段 + 隔离栈审计 + 产品源码）**：(1) r8 `prepareListForMainPath` 新增无守卫 `hideKeyboardIfShown()`（dumpsys 报 shown 即发 BACK；r8 `steps.done.imeHidden=true`），产品 `AppRoot.kt:60 BackHandler(enabled = stack.size > 1)` 在根列表不拦截 → Activity finish → 桌面；随后 `scrollListToTop` 的手势容器是桌面 ScrollView `[0,0][1152,2256]`（y 564→1692 与 r8 `variantsUsed` 吻合；全部 CH-A dump 中唯一该 bounds 的可滚动容器是桌面），两次下滑打开桌面搜索页（EditText 占位文案）⇒ `searchFieldPresent=true/searchQueryEmpty=false/clearPresent=false/无分组无行`；`recoverToList` 的 pressBack 在桌面无效 → exhausted；审计 `07:47:43Z`→`07:50:04Z` 无任何 `session.list`（其后 4 次为 APP ~141s 周期轮询），02 阶段无刷新/清空点击到达 APP；图标阶段 `am start -W -n ACTIVITY` 拉回后快速配对 OFF 默认 PASS。(2) `pickScrollContainer` 35% 高度下限把 IME 弹起列表 `[48,804][1104,1541]`（737px=31%）判掉、回退带 `[0.36h..0.86h]` 落在键盘上。(3) 设置页用 fast-first 50% fling（966px）在单一长 `verticalScroll` 两端跳、跳过中间行（r7 同 APK 慢速 800ms/32% PASS）。
- **r9 harness 已备，待重申请 CH-A 窗（无设备）**：`probe/run/cha-20261220-android-fixes-r9/{scripts/ui-xml.mjs,scripts/cha-pair-regression.mjs,README.md,evidence/{host-selftest.json,host-check.json,r9-diagnosis.json}}`；APK 仍 `473d2e9a…`（39,895,717 B / 0.2.2 vc2）。修复：节点保留 package/focused + `pagePackage/isForeignPage/focusedEditable/imeBackDecision/pageRecoveryPlan/searchClearPlan/scrollGestureForMode`；BACK 仅当 dumpsys shown 且可见 focused EditText，发键后校验包名/页面，离开 APP 用 `am start -W -n ACTIVITY` 拉回；`recoverToList` 按页分类（foreign→foreground-app / detail·settings→页内返回 / pairing→已配对返回或进入会话列表，绝不系统 BACK）；`prepareListForMainPath` 收 IME 后重新 dump + `guardList()`；列表/扫描循环遇 foreign/非列表/无容器即停；`pickScrollContainer` 下限 **20%**、回退带 `[0.34h..0.64h]`；无 `清空` 按钮时聚焦输入框 `MOVE_END+DEL×16`（不用系统 BACK）；设置页（快速配对/解除配对/restore）回 r7 慢速 800ms/32% + 450ms settle，列表与注入 B 聊天保持 fast-first；门禁/阈值/注入 B 语义/预算/APK 期望未改。
- **主机自检**：`--selftest`/`--check` **247/247 PASS**（r8 226 基线 + 新增 21：ui-xml 13 + harness 8）；`--check` exit 0 / `hostOk=true` / APK `473d2e9a…` 一致 / 栈 `stopped` / `hdcInvoked=0` `adbInvoked=0` `deviceActions=0`；`--plan` exit 0（schema `cha-android-0.2.2-r9-plan/v1`）。
- **执行单/决定项**：[CH-A-Android-0.2.2定版前修复重验执行单-r9-20261220.md](docs/CH-A-Android-0.2.2定版前修复重验执行单-r9-20261220.md)、[诊断文档](docs/CH-A-r8真机失败诊断与r9-harness修复-20261220.md)。需 协调方/主会话：自检全绿后申请 CH-A r9 窗（40–50 分钟，上限 55）；产品 vs harness 目前无需产品决定（三组失败均有 dump 几何/字段/审计/源码级 harness 根因）；仅当 r9 `listPreparation.steps.page=list`（本 APP）仍打不开 02/01，或设置页慢速滚动仍找不到 解除配对/快速配对 时升级产品调查。**0.2.2 仍内部候选，未定版/未交付/未发布/未部署，生产仍 0.2.1。**

## 14. 2026-12-20 追加：CH-A Android r9 真机失败诊断与 r10 harness（p96；不连设备，结论保持）
> 性质：子代理 `p96-cha-r9-harness-fix` 只改 CH-A 测试 harness/执行单/诊断文档/README/本地自检证据/内部候选交付准备；未改产品/APK/HAP/gateway/protocol/relay/bridge/OTA 参考库/生产/隔离栈 fixture；未连 CH-A/CH-B/真机、未跑 adb/hdc 设备命令；未发布/npm/git/coord/inbox/协调方；未打印敏感数据。上文 §1–§13 为历史记录，未改。
- **r9 真机窗 `req-mxvkmss6-q33pod`（APK `473d2e9a`）结果保持 FAIL（保持）**：硬前置 PASS；分页 01 主路径 list 2455ms PASS；分页 02 主路径未命中→`search:02` raw 2459ms `SEARCH_FALLBACK_NOT_GATE`（`page=list/fullListCandidate=true/fullListBasis=pc-fold-toggle/phoneGroupSeen=false`；`scrollTop` 6 滑仅 1 次指纹变化）；PC 注入 A PASS（seq 525/529，15,726ms，目标 `分页测试-02`）；**B FAIL `CHAT_SCROLL_UP_FAILED`**（10 次手指向下 0 指纹变化，A 仍在视口，B 未发送，注入 1/2）；快速配对 ON/restore/归档/分组/图标/收尾/生产 PASS。
- **r9 失败根因（只读审计+fixture 投影+截图）**：(1) 注入 B：`分页测试-02` 实为 122 条投影消息（62 turns），首开页 50 协议项≈32 条消息（响应 5,071 B 与主机重投影一致；`count=4` 是底部视口签名节点数）；审计在 B 上翻时段无任何额外 `session.history(beforeSeq)` 预加载（只有 20s 自动刷新）→ 聊天从未到 `firstVisible<=1`；Android 隔离栈**没有 `手机端-历史60+`**（只在 Harmony 栈），其 ≥60 条手机端会话为 `分页测试-01`（58+54=112 条）与 `分页测试-02`（122 条）。(2) 分页 02：02 是手机端组首行；r9 在 `checkListGroupsE2E`（已到 PC 组）后先跑 02，`scrollListToTop` 6 次快手指向下仅 1 次变化、手机端组头未回视口；扫描 `preferred:'down'` 先向 PC 方向 2 滑 → 3 轮 `stop-exhausted`；紧随其后的 01 是 `scrollTop swipes=0 stop=phone-group-visible`、经 list 2455ms PASS。
- **r10 harness 已备（无设备）**：`probe/run/cha-20261220-android-fixes-r10/{scripts/ui-xml.mjs,scripts/cha-pair-regression.mjs,README.md,evidence/{host-selftest.json,host-check.json,plan.json,r10-diagnosis.json}}`；APK 仍 `473d2e9a…`（39,895,717 B / 0.2.2 vc2）。修复：注入目标改 `分页测试-01`（`INJECTION_TARGET_TITLE`，112 条 ≥60）；`chatScrollUpVariants` 慢优先手指向下（650ms/30%→800/32%→1000/40%→220/50%→260/45%）+ 550ms settle + `dumpSettled(5,200)` + 逐滑 `scrollProbe`（标签 y/视口 hash/geoHash/firstVisibleY，无正文）；注入前只读历史探针 `probeLongHistoryForInjection`（≤3 滑，`scrollMoved`）+ `recoverToList` 重开目标回底（`historyProbe`）；分页顺序 `01→02`（`PAGINATION_ORDER`、`paginationOrder`、每条 `sequence/order`）；`scrollListToTop` 改 `listScrollTopVariants`（220/260/420/650+800/1000ms）+ 600ms settle + 逐滑 `trail`；门禁/阈值/预算/注入 B 语义/APK 期望未改。
- **主机自检**：`--selftest`/`--check` **261/261 PASS**（r9 247 基线 + 新增 14：ui-xml 4 + harness 10）；`--check` exit 0 / `hostOk=true` / APK `473d2e9a…` 一致 / 栈 `stopped` / `hdcInvoked=0` `adbInvoked=0` `deviceActions=0`；`--plan` exit 0（schema `cha-android-0.2.2-r10-plan/v1`）。
- **执行单/决定项**：[CH-A-Android-0.2.2定版前修复重验执行单-r10-20261220.md](docs/CH-A-Android-0.2.2定版前修复重验执行单-r10-20261220.md)、[诊断文档](docs/CH-A-r9真机失败诊断与r10-harness修复-20261220.md)。需 协调方/主会话：自检全绿后申请 CH-A r10 窗（45–55 分钟，上限 60）；产品 vs harness 暂无需产品修改；若 r10 注入前 `historyProbe.probeTarget.scrollMoved=false`（容器有效、无 beforeSeq `session.history`）或 B 上翻仍无位移，或 01→02 顺序下 02 仍 `page=list` 未命中，则带 judgement 升级 协调方 产品/调查。**0.2.2 仍内部候选，未定版/未交付/未发布/未部署，生产仍 0.2.1；r9 结果不因 r10 修复改变。**

## 15. 2026-12-20 追加：CH-A Android r10 真机失败诊断与 r11 harness（p97；不连设备，结论保持）
> 性质：子代理 `p97-cha-r10-harness-fix` 只改 CH-A 测试 harness/执行单/诊断文档/README/本地自检证据/内部候选交付准备；未改产品/APK/HAP/gateway/protocol/relay/bridge/OTA 参考库/生产/隔离栈 fixture；未连 CH-A/CH-B/真机、未跑 adb/hdc 设备命令；未发布/npm/git/coord/inbox/协调方；未打印敏感数据。上文 §1–§14 为历史记录，未改。
- **r10 真机窗 `req-mxvmeg1b-635un1`（APK `473d2e9a`）结果保持 FAIL（保持）**：硬前置 PASS；分页 01→02 均 list 2864/2437ms PASS；快速配对 ON PASS（SAS 2583ms/0 点击/done/E2E）；归档只读/分组/图标/restore/收尾/生产 PASS；手机消息 0/TTS 0/offers 2。**唯一失败门 PC 注入 A FAIL**（目标 `分页测试-01`；`USER_NOT_VISIBLE_WITHIN_REFRESH_BUDGET`，accepted/newUserSeq=493/newAssistantSeq=null）；B NOT_RUN。
- **根因（只读会话重放，非产品/非滚动）**：`分页测试-01` next-turn inbox 残留 pending：注入文案插到 `start=2` 排在旧项后，回合 59 消费旧队首 `[HOLD:0] queue-occupier` → MOCK 挂起 → 300s TIMEOUT；r10 后 01 残留 2 项（lastSeq=502/TIMEOUT），02 残留 0（lastSeq=531/completed；122 条 = 62 我+60 助手）。排除滚动：`historyProbe.scrollMoved=true`（1000ms/40% 第 3 滑有位移）、`returnedToBottom=true`，bScroll/CHAT_SCROLL_UP_FAILED 未触发。
- **r11 harness 已备（无设备）**：`probe/run/cha-20261220-android-fixes-r11/{scripts/ui-xml.mjs,scripts/cha-pair-regression.mjs,README.md,evidence/{host-selftest.json,host-check.json,plan.json,pending-queue-precheck.json,r11-diagnosis.json}}`；APK 仍 `473d2e9a…`（39,895,717 B / 0.2.2 vc2）。修复：注入目标改回 `分页测试-02`（122 条、r9 A PASS、队列干净；候选 `[02 primary, 01 clean fallback]`）；新增只读 pending 队列前置（`pendingQueueFromEvents` 重放 `agent/inbox/spliced`，仅计数/HOLD 标记数/末回合 reason；不干净/不可读跳过；都不干净 → 不运行 A 记 `PRECONDITION_PENDING_QUEUE`；A 前复核）；A 前置加 02 主路径 `openedVia=list` + 底部 + `historyProbe returnedToBottom`；B 前置要求 `historyProbe.scrollMoved=true`（否则 B 不发、留证）+ A 离开视口，浮钮/点击/回底清除不变；新增 `--queue-precheck`；阈值/预算/判据/APK 期望及 r10 已过项未改。
- **主机自检**：`--selftest`/`--check` **277/277 PASS**（r10 261 基线 + r11 新增 16：ui-xml 3 + harness 13）；`--check` exit 0 / `hostOk=true` / APK `473d2e9a…` 一致 / 栈 `stopped` / `hdcInvoked=0` `adbInvoked=0` `deviceActions=0`；`--plan` exit 0（schema `cha-android-0.2.2-r11-plan/v1`）；`--queue-precheck` exit 0（02 clean、01 residual 2、选择 02 `primary-clean`）。
- **执行单/决定项**：[CH-A-Android-0.2.2定版前修复重验执行单-r11-20261220.md](docs/CH-A-Android-0.2.2定版前修复重验执行单-r11-20261220.md)、[诊断文档](docs/CH-A-r10真机失败诊断与r11-harness修复-20261220.md)。需 协调方/主会话：自检全绿后申请 CH-A r11 窗（45–55 分钟，上限 60）；若 02 上翻/浮钮异常、02 主路径仍 `page=list` 未命中、或两候选均有残留，则带 judgement 升级 协调方裁定。**0.2.2 仍内部候选，未定版/未交付/未发布/未部署，生产仍 0.2.1；r10 结果不因 r11 修复改变。**

## 16. 2026-12-20 追加：0.2.2 gz OTA/下载站本地部署准备（B4 / p100；未上线）

> 性质：子代理 `p100-gz-deploy-prep` 仅新增 `deploy/gz-ota/` 本地发布包、nginx 增量方案、dry-run/只读回读脚本、README 与根 `docs/` 回执；未改产品源码/OTA 工具/生产/真机/CH/其它站点或证书；未网络/SSH/上传/nginx reload；未发布/npm/git/coord/inbox/协调方；未打印秘密。

- **本地 staging**：`deploy/gz-ota/`（11 文件，32,105,638 B）；`site/` 内 `manifest.json`（2,250 B）、`.sig`（88 B）、HAP `FB36AA6E…`（976,599 B）、APK `ABAA7D14…`（31,070,620 B）与 p102 staging/release 原件哈希一致；下载页 `index.html` 明确“本地 staging 生成 · 不构成上线声明”。
- **方案与脚本**：`nginx-dsh-mobile-ota-location.conf` 仅只读映射 `/dsh-mobile/ota/mobile/` 与 `/dsh-mobile/download/`（无 server_name/listen/证书）；`upload-dryrun.mjs` exit 0 / `DRY_RUN_RESULT=PASS`（不连接、不写）；`verify-public.mjs` 离线 fetch mock 全通过 exit 0、单文件 404 exit 1；真实线上回读 NOT_RUN。
- **状态与审批**：未上传、未改 nginx、未执行 `nginx -t`/reload、未切 symlink；当前仅本地准备，待 协调方/决策人 审批后由授权执行者按 README 执行。回执：[0.2.2-gz-OTA下载站部署准备-20261220.md](../docs/0.2.2-gz-OTA下载站部署准备-20261220.md)，步骤：[deploy/gz-ota/README.md](deploy/gz-ota/README.md)。
