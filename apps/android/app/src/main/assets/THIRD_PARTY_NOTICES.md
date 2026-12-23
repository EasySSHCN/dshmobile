# DshMobile Android — 第三方依赖与许可证清单

> 本清单只列实际进入应用的运行时依赖（及仅测试使用的依赖）；版本在
> `gradle/libs.versions.toml` 全部固定。
> 说明：正式发布前应按最终 lockfile 生成完整 SBOM/许可证文本并复核。

## 运行时依赖（进入 APK）

| 组件 | 版本 | 许可证 | 用途 |
|---|---|---|---|
| org.bouncycastle:bcprov-jdk18on | 1.80.2 | Bouncy Castle Licence（MIT 风格） | X25519 / HKDF-SHA256 / HMAC / SHA-256 / P-256 / scrypt（PAKE） |
| com.squareup.okhttp3:okhttp (+ okio) | 4.12.0 | Apache-2.0 | WSS 中继客户端（设备/配对通道） |
| androidx.camera:camera-core / camera-camera2 / camera-lifecycle / camera-view | 1.4.0 | Apache-2.0 | 扫码预览与帧分析（无 GMS） |
| com.google.zxing:core | 3.5.3 | Apache-2.0 | QR 解码（core，无 ML Kit） |
| androidx.datastore:datastore-preferences | 1.1.1 | Apache-2.0 | 非敏感设置 / 本机隐藏集合（Preferences DataStore） |
| org.jetbrains.kotlin:kotlin-stdlib | 2.0.21 | Apache-2.0 | Kotlin 运行时 |
| org.jetbrains.kotlinx:kotlinx-coroutines-core / -android | 随依赖解析（1.7.x/1.9.x） | Apache-2.0 | 协程（DataStore/生命周期依赖传递） |
| androidx.core:core-ktx / androidx.lifecycle:lifecycle-runtime-ktx / androidx.activity:activity-compose | 1.13.1 / 2.8.7 / 1.9.3 | Apache-2.0 | AndroidX 基础 |
| androidx.compose（BOM 2024.10.01：ui / material3 / foundation 等） | BOM 2024.10.01 | Apache-2.0 | 界面渲染 |

## 仅测试 / 仪器测试（不进入 release APK）

| 组件 | 版本 | 许可证 | 用途 |
|---|---|---|---|
| junit:junit | 4.13.2 | Eclipse Public License 1.0 | JVM 单测 |
| com.squareup.okhttp3:mockwebserver / okhttp-tls | 4.12.0 | Apache-2.0 | RelayClient 本地 TLS WebSocket mock 测试 |
| androidx.test.ext:junit / androidx.test:runner / androidx.test:core | 1.2.1 / 1.6.2 / 1.6.1 | Apache-2.0 | 仪器测试 |

## 已批准但未使用 / 明确不引入

- `kotlinx.serialization`：当前使用零依赖 `MiniJson`（保序、数字原文保留），**未引入该依赖**；如后续引入须更新本清单与版本目录。
- **ML Kit：明确不引入**（扫码只用 CameraX + ZXing core）。
- sherpa-onnx / onnxruntime / 端侧语音模型：不引入。
- 任何在线 TTS 引擎/在线音色下载：不引入（只用系统 TextToSpeech，无中文音色时降级为仅显示文字）。
