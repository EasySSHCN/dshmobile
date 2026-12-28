# OTA samples (NOT for release)

- `mobile/manifest.json` + `manifest.json.sig`：由 `test-fixtures` 的**测试密钥**签名，公钥为 `mobile/manifest-pubkey.test.json`；仅用于演示/测试，绝不能当生产清单或上传。
- `placeholders/files/<平台>/<文件>`：纯文本占位，**不是真实安装包**；只用于验证 release gate 的 size/SHA 回读。目录结构与包 URL `https://gz.trae.show/dsh-mobile/ota/mobile/files/<平台>/<文件>` 对齐。
- 生产公钥是 `../mobile/manifest-pubkey.json`（`status=pending-lb-confirmation`，决策人确认前不内置 0.2.2 HAP/APK）；生产私钥仅在 `DshMobile/secrets/ota-manifest-ed25519.key`（由 离线保管（内部记录），样例从未读取）。
- 生产形态样例（4 variants：android/harmony × stable/beta）见 `../production-samples/`，同样为测试密钥签名、非发布物。
