# DSH Mobile

DSH Mobile 是 DeepSeek Harness（DSH）的手机配套应用与配套组件，支持 HarmonyOS NEXT 和 Android。手机端可通过一次性二维码 / 配对码与本机桥接连接，经端到端加密通道查看会话、发送消息、语音与图片，并接收本机助手回复。

本仓库包含手机端源码、协议、桥接、中继、OTA 参考实现、Host 侧网关与配对工具源码，以及发布脱敏工具。仓库只包含可公开的源码与配置；签名证书、私钥、真实配对信息、测试证据和部署元数据不在仓库中。

## 版本

- 当前发布版本：**0.3.0**
- HarmonyOS 应用：`show.trae.dshmobile`，versionName `0.3.0`，versionCode `17`（关闭竖屏锁后跟随传感器自动横屏，vc17 修复）
- Android 应用：`com.dshmobile.app`，versionName `0.3.0`，versionCode `11`
- Host 侧网关插件：`@dsh-shot/dshmobile-gateway` `0.2.4`
- Host 侧配对工具：`dsh-mobile-pairing-tool` `0.2.1`
- 中继服务默认地址：`wss://gz.trae.show/dsh-mobile`（由配对邀请携带；客户端只允许 `wss://`）
- 许可证：**MIT**，详见 [`LICENSE`](LICENSE)

## 组件

| 目录 | 说明 |
|---|---|
| `apps/harmony/` | HarmonyOS NEXT ArkTS 客户端：配对、会话、消息、图片、语音、OTA、设置与多语言界面 |
| `apps/android/` | Android Kotlin / Jetpack Compose 客户端：Keystore、中继、扫码与配对、会话与消息、语音、OTA、保活与统计反馈 |
| `packages/protocol/` | 协议 v1/v2 类型、校验、E2E 加密原语、PAKE 状态机与测试向量 |
| `packages/bridge/` | 本机桥接：实例发现、出站 WSS、透明转发、LAN 直连与 NAT 打洞辅助 |
| `packages/relay/` | 中继骨架：WebSocket 路由、设备注册、速率限制、最小审计与公网地址观测 |
| `ota/` | OTA 清单签名/验签、发布工具、客户端规则与公开样例/向量 |
| `dsh-plugins/dsh-mobile-gateway/` | Host 侧网关插件：回环路由、E2E 解密终点、设备配对、会话分派与 bridge 监督 |
| `dsh-plugins/dsh-mobile-pairing-tool/` | Host 侧配对工具插件：生成配对二维码、8 位口令与一次性本机核对卡片链接 |
| `tools/` | 发布物脱敏扫描门禁（离线、fail-closed） |

## 构建环境

- Node.js **24+**
- Android：JDK 17、Android SDK / Gradle Wrapper
- HarmonyOS：DevEco Studio / hvigor 工具链

仓库不包含任何签名密钥。正式发布所需证书、Profile、密钥库与口令由构建环境通过环境变量或受控文件提供。

## 构建与测试

### 协议 / 桥接 / 中继

```powershell
cd packages/protocol
npm ci
npm run build

cd ../bridge
npm ci
npm run build

cd ../relay
npm ci
npm run build
```

> 本公开导出不包含内部测试夹具与测试证据；`package.json` 中的 `test` 脚本需要完整的测试目录才能运行。

### Host 侧网关与配对工具

```powershell
cd dsh-plugins/dsh-mobile-gateway
npm ci
npm run build

cd ../dsh-mobile-pairing-tool
npm ci
```

网关源码位于 `src/`，随 npm 包分发的 `dist/` 由 `npm run build` 生成；独立 bridge 进程位于 `bridge/`。配对工具为纯 ESM 源码，无需构建。

### HarmonyOS

构建 release HAP 需要先提供 release 证书、Profile 与签名环境变量，入口脚本为 `apps/harmony/scripts/build-release.mjs`：

```powershell
node apps/harmony/scripts/build-release.mjs
```

脚本从环境变量读取证书链、Provision Profile、密钥库及口令文件路径；缺失时按 fail-closed 方式终止。构建完成后会恢复临时签名配置。

### Android

```powershell
cd apps/android
.\gradlew.bat :core:test :app:testDebugUnitTest :app:testReleaseUnitTest --offline --console=plain
.\gradlew.bat :app:assembleRelease --offline --console=plain
```

Release 签名由 `DSHMOBILE_RELEASE_STORE_FILE`、`DSHMOBILE_RELEASE_STORE_PASSWORD`、`DSHMOBILE_RELEASE_KEY_ALIAS`、`DSHMOBILE_RELEASE_KEY_PASSWORD` 提供；缺失时 release 构建失败。

### OTA 工具

`ota/tools/` 提供清单生成、验签与示例脚本；生产签名材料不随源码分发。各脚本的用法见文件头注释。

## 配对流程（本机 SAS 核对）

0.3.0 的网关与配对工具支持“本机确认门”：控制器生成邀请时显式要求本机核对 SAS。手机扫码后先不要点手机确认；在电脑浏览器打开一次性核对卡片，核对卡片显示的 6 位 SAS、PC 指纹与配对 ID，确认后再回手机确认。SAS 只保存在网关内存与卡片页面 DOM 中，不写入磁盘、日志或会话历史。邀请未要求本机确认时，保持原有快速配对流程。

## 安全模型

- 业务载荷在手机端与 DSH 网关之间使用 E2E 加密；中继与桥接只转发不透明帧，不解析业务内容，不持久化业务队列。
- 配对邀请一次性有效；客户端严格校验 TLS，禁止降级到明文 `ws://`。
- 正式包采用 release 构建，不包含调试 source map；发布前使用 `tools/release_sanitize_gate.py` 对源码、安装包和 npm 包做逐条目扫描。
- 日志与审计不记录配对秘密、消息正文、语音转写文本或令牌明文。
- 应用权限保持最小化：HarmonyOS 仅使用网络、网络信息与麦克风；Android 使用网络、相机、录音与安装更新所需权限。

## 许可证与第三方组件

项目以 **MIT License** 发布，Copyright (c) 2026 DshMobile contributors。第三方依赖及其许可证见各源码目录中的 `THIRD_PARTY_NOTICES.md` 与 npm 依赖元数据。
