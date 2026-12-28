# DshMobile Android（M0 骨架 → M1a PAKE → M1b 基础设施）

> 状态：**M0 工程骨架 + M1a 协议 v2 PAKE（:core）+ M1b M2 前置基础设施（2026-12-19）**。
> 依据：`DshMobile/docs/Android版准备方案-20261219.md`（§8A D1–D12）、`DshMobile/docs/Android版里程碑计划-20261219.md`。
> 实施说明与实测证据：`DshMobile/docs/Android-M0实施说明-20261219.md`、`DshMobile/docs/Android-M1a-PAKE实现说明-20261219.md`、`DshMobile/docs/Android-M1b实施说明-20261219.md`（最新）。

## 模块

| 模块 | 类型 | 说明 |
|---|---|---|
| `:app` | Android Application（Kotlin + Jetpack Compose） | 最小壳：`MainActivity` + 占位主题 + “DSH手控” 文案。`applicationId=com.dshmobile.app`，`versionName=0.1.0`，`versionCode=1`，`minSdk=28`，`targetSdk=compileSdk=35`。M0 仅声明 `INTERNET` 权限；`CAMERA`/`RECORD_AUDIO` 等待 M1/M2 随功能加入（D3/D4）。 |
| `:core` | 纯 Kotlin/JVM library | `com.dshmobile.core`：协议 v1 加密基础（X25519 / HKDF-SHA256 / HMAC / AES-256-GCM / AAD / 信封 / nonce 序列 / 连接与配对密钥调度 / transcript+proof）与 v1 向量测试 harness。不依赖 Android SDK / Android Keystore。 |

## 版本锁定（全部在 `gradle/libs.versions.toml`）

- Gradle **8.10.2**（wrapper；`gradle-wrapper.jar` 由本地缓存 distribution 生成）
- AGP **8.7.3**、Kotlin **2.0.21**（Android/JVM/Compose 插件同版本）
- Compose BOM **2024.10.01**（material3 1.3.1、ui 1.7.5）
- activity-compose **1.9.3**、core-ktx **1.13.1**、lifecycle-runtime-ktx **2.8.7**
- BouncyCastle **1.80.2**（`bcprov-jdk18on`，仅 `:core` 使用）
- JUnit **4.13.2**（`:core` 单测）
- M0 **不引入**：CameraX、ZXing、OkHttp、kotlinx.serialization、DataStore、ML Kit、sherpa-onnx（M1/M2 按 D3/D5/D11 接入；catalog 中仅注释登记）。
- 未配置 release signingConfig，不生成 release keystore（D10）；测试期只用 debug 签名。

## 构建 / 测试（Windows）

> 本机 PATH 上的 `java` 是 1.8，**构建必须显式指定 JDK 17**（或 JDK 21）：

```powershell
cd DshMobile\apps\android
$env:JAVA_HOME = 'C:\Program Files\Java\jdk-17.0.17+10'   # 或 C:\Program Files\Java\jdk-21.0.9+10
.\gradlew.bat :core:test --console=plain --no-daemon        # 协议 v1 向量测试
.\gradlew.bat :app:assembleDebug --console=plain --no-daemon # debug APK（非发布物）
```

- `:core:test` 通过 system property `dshmobile.vectors.dir` 读取
  `DshMobile/packages/protocol/vectors/v1.json`（默认 `../../../packages/protocol/vectors`，可用
  `-Pdshmobile.vectorsDir=<dir>` 覆盖）；**不复制向量文件**，向量文件变更后测试中的 SHA-256 锚定会显式失败，需复核后更新。
- 测试报告：`core/build/reports/tests/test/index.html`；XML：`core/build/test-results/test/*.xml`。
- debug APK 输出：`app/build/outputs/apk/debug/app-debug.apk`（仅测试用，不代表发布物）。

## 目录要点

```
apps/android/
  settings.gradle.kts / build.gradle.kts / gradle.properties / .gitignore
  gradle/libs.versions.toml
  gradle/wrapper/*, gradlew, gradlew.bat
  app/    Android 最小壳（Compose）
  core/   com.dshmobile.core
          crypto/   Encoding(hex/b64url strict) X25519 Kdf(HKDF/HMAC/SHA256) AesGcm
          protocol/ V1Constants Keys ConnectionKeys/PairingKeySchedule Transcript
                    NonceSequence Envelope InnerJson SessionChannel
          json/     MiniJson（零依赖保序 JSON AST/解析/紧凑序列化；M1 评估换 kotlinx.serialization）
  evidence/  M0 构建/测试日志（build-m0-core-test.log / build-m0-app-debug.log / build-m0-offline-verify.log）
```

## M1b 追加（M2 前置基础设施，2026-12-19）

> 详见 `DshMobile/docs/Android-M1b实施说明-20261219.md`（设计/行号/测试计数/APK 哈希/未验项/许可证）。

- **`:core` 新增**：`relay/RelayLogic`（URL 归一化、device/pair hello、error/control 帧、退避、串行发送队列 `SerialSendQueue`）；`pairing/PairingDevice`（v1 QR 配对状态机）、`ReconnectDevice`（v1 重连）、`HandshakeFrames`、`PairingScanLogic`（扫码/粘贴/8 位口令决策，与 Harmony 同文案）、`PairingLogic`（110s/exp 截止、1001 idle、失败/pake_error 文案）、`common/UserMessages`、`settings/HiddenSessions` + `SettingsContract`。
- **`:app` 新增**：`security/AndroidKeystoreVault` + `SecureStore`（Keystore AES-256-GCM，StrongBox 优先/回退；加密包裹设备 X25519 私钥 + relay token；擦除/轮换/损坏提示）；`net/RelayClient`（OkHttp 4.12.0 WSS 设备/配对通道，重连/心跳/看门狗/关闭码/串行发送）与 `net/DeviceClient`（ctrl device_connected → hs 握手 → SessionChannel → `session.*`/`voice.transcribe`/`attachments.get` API）；`pairing/PairingController`（v1/v2 + synthetic v1，`pake_confirm` 完成后再发 `device_hello`）与 `PairingScanHandoff`；`qr/*`（CameraX 1.4.0 Preview + ZXing core 3.5.3 扫码页/权限/契约）；`clipboard/PairingClipboard`；`settings/SettingsStore`（DataStore 1.1.1，key 与 Harmony 同名）；`tts/TtsService`（系统 TTS，无中文音色降级）；`AppContainer`（单例容器）。
- **Manifest**：新增 `CAMERA`（`uses-feature camera required=false`）、`QrScanActivity`（exported=false）、`<queries>` TTS_SERVICE、`usesCleartextTraffic=false`；仍仅 INTERNET+CAMERA（无存储/位置/RECORD_AUDIO/通知/前台服务）。
- **依赖**：`libs.versions.toml` 新增 CameraX 1.4.0、ZXing core 3.5.3、OkHttp 4.12.0、DataStore 1.1.1（均按 D11 已批准；无 ML Kit；kotlinx.serialization 批准但未使用，继续 `MiniJson`）；测试依赖 mockwebserver/okhttp-tls/androidx.test。许可证清单：`app/src/main/assets/THIRD_PARTY_NOTICES.md`。
- **测试/构建**：`:core:test` **72/72**、`:app:testDebugUnitTest` **23/23**、`:app:assembleDebug` 成功、离线 `--rerun-tasks` 复跑成功；仪器测试 `AndroidKeystoreVaultInstrumentedTest`（2 用例）**仅编译未运行**（需 CH-A 审批）。日志：`evidence/build-m1b-full.log`、`evidence/build-m1b-offline-verify.log`。
- **未接入 UI**：`MainActivity` 仍为 M0 壳；v2 口令入口未启用（门 2）；真实 Keystore/相机/剪贴板/TTS/中继/E2E 待 CH-A 与隔离栈验证。
- **版本**：`applicationId=com.dshmobile.app`、`versionName=0.1.0`、`versionCode=1`、minSdk 28 / target 35 未变；仅 debug 签名（未生成 release keystore）。

## M2 追加（会话/语音/设置/配对 UI 全量，2026-12-19）

> 详见 `DshMobile/docs/Android-M2实施说明-20261219.md`、`Android-M2页面对照表-20261219.md`、`Android-M2-CH-A验收方案-20261219.md`。

- **应用壳**：`MainActivity` → `ui/AppRoot`（Compose 导航：Splash → 未配对=配对页 / 已配对=会话列表；列表 ⇄ 详情 / 设置 / 配对）；`state/AppViewModel` + `state/AppController`（StateFlow 状态/网络/存储编排，纯 Kotlin，可 JVM 测试）。
- **页面**：`ui/PairingScreen`（v1/v2 扫码/粘贴/8 位口令满 8 位自动提交/SAS/倒计时/失败重试/清空剪贴板）、`ui/SessionListScreen`（分组/折叠/搜索/隐藏/归档/SwipeRevealRow 左滑/空态/分页）、`ui/SessionDetailScreen`（历史/文字/图片/按住说话语音改版/自动发送/TTS/只读）、`ui/SettingsScreen`（范围三档/归档两开关/隐藏管理/语音引擎/在线开关/TTS/设备/权限引导/版本诊断）。
- **纯逻辑**：`model/SessionListLogic`、`model/VoiceSendMachine`、`model/PairingScreenModel`、`model/MessageLogic`、`model/ImageDraftLogic`、`model/SessionModels`（网关结果解析）、`model/UiTexts`（0.2.1 文案冻结表）。
- **平台层**：`voice/AudioRecorder`（AudioRecord 16k/MONO/PCM16，60s 或 1,920,000B 自动停，内存缓冲）；`image/ImagePicker`（Photo Picker + ImageDecoder ≤2048px + JPEG 重编码去 EXIF/GPS，参数同 Harmony ImageService）；`state/AndroidPorts`（M1b 基础设施适配）。
- **Manifest**：新增 `RECORD_AUDIO`（运行时）、`uses-feature microphone required=false`、MainActivity `windowSoftInputMode=adjustResize`。
- **版本**：`versionName=0.2.2`、`versionCode=2`（仅 debug 签名）。
- **测试**：`:core:test` 72/72、`:app:testDebugUnitTest` **90/90**（M1b 23 + M2 新增 67：SessionListLogic 13、VoiceSendMachine 12、MessageAndMediaLogic 6、PairingScreenModel 14、AppController 22）、`:app:assembleDebug` 成功；证据 `evidence/build-m2-offline.log`、`evidence/test-m2-rerun.log`。真机项全部未验（CH-A 验收方案）。

## 边界

- 不连接 CH-A/CH-B/真机；不重启/不改生产；不发布、不 git commit/push；不生成 release keystore。
- 协议/gateway/relay/bridge/Harmony 不在本目录修改；`:core` 对齐只读 `DshMobile/packages/protocol` 与向量。
