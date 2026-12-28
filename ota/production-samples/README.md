# OTA 生产样例清单（非发布物 / 待上传 / 公钥待 决策人确认）

> 本目录是**生产形态**的 OTA 样例，不是发布产物：占位包是纯文本文件（非真实 APK/HAP），清单由 **测试密钥**签名，**未上传** `gz.trae.show`/官网/对象存储。生产私钥（`DshMobile/secrets/ota-manifest-ed25519.key`）**从未用于本目录**，只读测试密钥签名。

## 内容

| 路径 | 说明 |
|---|---|
| `mobile/manifest.json` + `manifest.json.sig` | 4 个 variants（android/harmony × stable/beta），测试密钥签名，`.sig` 为 88 字符严格 base64 |
| `mobile/manifest-pubkey.test.json` | 测试公钥文档（keyId `dshmobile-ota-ed25519-0fe870853ceac8d1`），**不可内置发布构建** |
| `placeholders/files/<平台>/<文件>` | 占位包，URL 与清单 `url` 一一对应；仅用于 size/SHA-256 回读验证 |

## 默认值（协调方裁定 2026-12-20）

- 清单：`https://gz.trae.show/dsh-mobile/ota/mobile/manifest.json` / `.sig`
- 包目录：`https://gz.trae.show/dsh-mobile/ota/mobile/files/<平台>/<文件>`
- 手动下载页：`https://gz.trae.show/dsh-mobile/download/`（当前 404，不宣称可用）
- Harmony：`0.2.2 / versionCode 4`（abi `arm64`，api 12，minVersion `0.2.1`）
- Android：`0.2.2 / versionCode 2`（abi `arm64-v8a`，minSdk 28，minVersion `0.1.0`）
- 全 variants：`minGatewayVersion=0.2.1`；`protocolRange={ "app":[1,2], "gateway":[1,2] }`（闭区间）
- 渠道：`stable`、`beta` 各一条；`rolloutPercent=100`；`notes` 标注“非发布物/占位/待上传/公钥待 决策人确认”

## 公钥状态

- 正式公钥：keyId `dshmobile-ota-ed25519-90a9f0ec18d96bf4`，raw `AJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94=`，SPKI `MCowBQYDK2VwAyEAAJFlLECpM5ivuYH7nQHWe3F6Lf10eH+7O/NRF1Zxm94=`；文档 `../mobile/manifest-pubkey.json` 的 `status` 为 `active`（协调方 2026-12-20 20:52 批准采用）。
- Android/Harmony `OtaTrustConfig` 已内置该公钥为 active 信任根；生产私钥保持离线受控，不在本文档/仓库明文中。
- 因本目录使用测试密钥签名，用正式公钥验签会得到 `signature_invalid`；这是预期结果，不要用生产私钥重签样例。

## 校验命令

```powershell
cd DshMobile\ota
# 测试公钥验证：应 ok=true、errorCount=0、4 个占位包通过、exit 0
node tools\verify-manifest.mjs --manifest production-samples\mobile\manifest.json `
  --pubkey production-samples\mobile\manifest-pubkey.test.json `
  --package-root production-samples\placeholders --require-platforms android,harmony
# 正式公钥验证：应 exit 1（signature_invalid），证明样例未用生产密钥签名
node tools\verify-manifest.mjs --manifest production-samples\mobile\manifest.json `
  --pubkey mobile\manifest-pubkey.json --package-root production-samples\placeholders
```

## 残留/门禁

- 未上传、未发布、未做线上回读（清单/包/签名当前无线上可用性声明）。
- 生产公钥已 `active` 并由双端内置；生产私钥保持离线受控（不打印/不入库/不进发布物）。
- 真实包（Android release APK 构建、Harmony 待决策人 release 证书/Profile）、正式 manifest+sig、上传/发布与回读需后续批准与执行。
