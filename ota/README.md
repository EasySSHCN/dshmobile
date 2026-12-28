# DshMobile OTA M1/M2 reference implementation

> Node >= 24，零第三方依赖；仅供 DshMobile 0.2.2 OTA 的 M1（清单/签名/发布工具）与 M2（客户端规则/状态机/协议门参考实现 + 向量）使用，不发布 npm、不执行上传。

## 目录

| 路径 | 说明 |
|---|---|
| `lib/constants.mjs` | schema/URL/渠道/ABI/签名编码/自动检查默认值；版本基线与协议门默认值 |
| `lib/version.mjs` | 严格三段版本号比较、versionCode 校验 |
| `lib/manifest.mjs` | unified mobile manifest 校验（字段/URL/channel/rollout/protocolRange/单调性） |
| `lib/signing.mjs` | Ed25519 对 manifest 原始字节签名/验签；`.sig` 为 64B 原始签名的严格 base64（88 ASCII 字符，无换行） |
| `lib/publisher.mjs` | 包哈希/大小 → manifest → 签名 → 自验 → 回读包 → 原子写入；发布门禁；notes 提取；`verifyArtifacts` |
| `lib/client-rules.mjs` | M2 客户端规则参考实现（验签→schema→平台/appId/ABI/SDK→版本/minVersion→渠道→灰度→下载/校验/安装策略/自动检查/Wi-Fi） |
| `lib/copy.mjs` | 双端一致中文 UX 文案基线（`vectors/copy.json` 锁定） |
| `lib/state-machine.mjs` | 更新流程状态机 reducer（`transition(state,event)`） |
| `lib/protocol-gate.mjs` | PC↔手机版本/协议门（health `version` + frame `v`/`version_unsupported`；最小门，不要求 gateway 新字段） |
| `tools/gen-key.mjs` | 生成 Ed25519 密钥对；私钥只写文件不打印；公钥写 JSON 文档（新生成默认 `pending-lb-confirmation`） |
| `tools/gen-manifest.mjs` | 发布器 CLI（`--check` 只校验不写；默认输出 `ota/out/`；不上传） |
| `tools/verify-manifest.mjs` | 验签/验 schema/可选校验本地包文件 |
| `tools/gen-samples.mjs` | 用**测试密钥**重建 `samples/` 与 `production-samples/`（绝不使用生产私钥） |
| `tools/eval-update.mjs` / `eval-protocol-gate.mjs` | 参考 CLI，便于移植对照（`eval-protocol-gate --platform harmony|android`） |
| `mobile/manifest.schema.json` | JSON Schema（draft 2020-12，文档/外部校验用） |
| `mobile/manifest-pubkey.json` | **正式公钥文档**（keyId/raw/SPKI 已定；协调方 2026-12-20 20:52 批准采用，`status=active`，已由 Android/Harmony `OtaTrustConfig` 内置；私钥不在本文件） |
| `samples/` | 测试密钥签名的示例清单（2 variants）+ 占位包（**非发布物**） |
| `production-samples/` | 生产形态样例（android/harmony × stable/beta 共 4 variants）+ 占位包 + 测试密钥签名（**非发布物/待上传**） |
| `test-fixtures/` | **仅测试**密钥/公钥（绝不用于生产/发布） |
| `vectors/` | M2 向量 JSON + signed/manifest fixtures，供 Kotlin/ArkTS 复用 |
| `tests/` | `node --test` 测试（49 项） |

## 默认端点与版本基线（协调方裁定 2026-12-20）

- 清单：`https://gz.trae.show/dsh-mobile/ota/mobile/manifest.json` + `.sig`
- 包目录：`https://gz.trae.show/dsh-mobile/ota/mobile/files/<平台>/<文件>`（旧的无 `files/` 占位 URL 会被拒绝）
- 手动下载页：`https://gz.trae.show/dsh-mobile/download/`（当前 404，不宣称可用）
- Harmony `0.2.2 / vc4`；Android `0.2.2 / vc2`；`minGatewayVersion=0.2.1`；`protocolRange` app `[1,2]`、gateway `[1,2]`（闭区间）；data 仅 v1，pair v2=PAKE。
- **平台 appId（2026-12-20，协调方）**：Android `com.dshmobile.app`；Harmony `show.trae.dshmobile`（AGC AppID 6917624981131577259）。`lib/constants.mjs` 的 `APP_ID_BY_PLATFORM` 为唯一默认；`gen-manifest.mjs` 未传 `--appId` 时按平台默认生成（`--appId` 可显式覆盖）；`verify-manifest.mjs` 未传 `--appId` 时强制校验该双平台 appId 映射；`samples/`、`production-samples/`、`vectors/fixtures/` 与测试向量均已同步（测试夹具仍用 TEST-ONLY 测试密钥签名，非发布物）。
- **双平台合并清单（本地 staging 示例，不上传）**：先 `--platform harmony ... --out <dir>` 生成，再 `--platform android ... --base-manifest <dir>/manifest.json --base-sig <dir>/manifest.json.sig --out <dir>` 合并；目录对应 URL 前缀 `/dsh-mobile/ota/mobile/`（`manifest.json` + `.sig` + `files/<platform>/<file>`）。正式 0.2.2 本地 staging 见 `out-0.2.2-release/`（`evidence/p102-release/` 为自验证据，不随 staging 上传）。

## 常用命令

```powershell
cd DshMobile\ota
node --test                      # 全部测试
node tools\gen-samples.mjs       # 仅测试密钥：重建 samples/ 与 production-samples/
node tools\gen-key.mjs           # 生成生产密钥（已执行；默认写 secrets，勿重复覆盖）
# 工具链示例（仅测试密钥；不读取生产私钥）
node tools\gen-manifest.mjs --platform harmony `
  --package samples\placeholders\files\harmony\dshmobile-0.2.2-harmony-arm64.hap `
  --abi arm64 --api 12 --channel stable --min-version 0.2.1 --rollout-percent 100 `
  --notes "toolchain sample" --key test-fixtures\TEST-ONLY-ed25519.key `
  --pubkey test-fixtures\test-pubkey.json --check
node tools\verify-manifest.mjs --manifest samples\mobile\manifest.json `
  --pubkey samples\mobile\manifest-pubkey.test.json --package-root samples\placeholders `
  --require-platforms android,harmony
node tools\verify-manifest.mjs --manifest production-samples\mobile\manifest.json `
  --pubkey production-samples\mobile\manifest-pubkey.test.json `
  --package-root production-samples\placeholders --require-platforms android,harmony
```

## 关键约定

- 清单签名对象：`manifest.json` 的**原始字节**（不做 canonical JSON，不重排字段、不添加/删除空白）；验签用同一份字节。
- `.sig`：Ed25519 64 字节原始签名的**标准 base64**，恰好 88 个 ASCII 字符（一个结尾 `=`），**无空白/无换行**。工具写入无换行；客户端严格校验。
- 生产私钥路径：`DshMobile/secrets/ota-manifest-ed25519.key`（PKCS#8 PEM，目录 ACL 仅当前用户+SYSTEM；**不入库、不进文档/日志/证据/聊天**，由 离线保管（内部记录））。测试/样例只用 `test-fixtures/` 密钥。
- 发布顺序：先上传包并回读 SHA/大小 → 再上传 `manifest.json` + `manifest.json.sig`；清单响应 `Cache-Control: no-cache`；本工具只生成到本地输出目录，**不执行上传**。
