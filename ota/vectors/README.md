# DshMobile OTA M2 vectors

所有向量 JSON 带 `schema: "dshmobile-ota-vectors-v1"` 与 `kind`，供 Node 参考实现与后续 Kotlin/ArkTS 测试复用。测试入口：`DshMobile/ota/tests/*.test.mjs`。

| 文件 | 用途 |
|---|---|
| `version-compare.json` | 三段版本比较 + 非法版本列表 |
| `rollout.json` | `bucket = uint32_be(sha256(utf8(installId))[0..3]) % 100`；固定 installId 桶值与 `< rolloutPercent` 判定 |
| `manifest-negative.json` | 从 `fixtures/manifests/basic.json` 施加 mutate（set/delete/push），断言 schema 错误 code+path |
| `signature-negative.json` | 对 `fixtures/signed/` 的验签用例：合法、篡改一字节、错误公钥、截断签名（63B）、`.sig` 带换行 |
| `update-check.json` | `evaluateUpdate(manifest, device)`：更新/同版本/防降级/minVersion/渠道/灰度/ABI/API/SDK/appId |
| `verify-errors.json` | 下载包 size/SHA 校验、Android APK 包名/证书/版本、网络/Wi-Fi/HTTP 错误 |
| `auto-check.json` | 自动检查频率（launch/daily/weekly/off）、启动延迟、时钟回拨 |
| `state-machine.json` | 状态机场景（Android/鸿蒙阶段 A/预留市场分支/失败重试/非法转换） |
| `protocol-gate.json` | 版本/协议门矩阵 + 握手 `version_unsupported` 降级 |
| `copy.json` | 中文 UX 文案基线全集（双端逐字一致） |

关键算法/默认值：
- 包 URL：`https://gz.trae.show/dsh-mobile/ota/mobile/files/<platform>/<file>`；旧的无 `files/` 占位 URL 已判 `url_invalid`（`manifest-negative.json` 覆盖）。
- 版本基线：Harmony `0.2.2/vc4`、Android `0.2.2/vc2`；`minGatewayVersion=0.2.1`；`protocolRange` app/gateway `[1,2]`（闭区间）。
- 版本：严格 `MAJOR.MINOR.PATCH`（无前导零、无 prerelease/build）；按数字逐段比较。
- 灰度：只依赖 `installId`（不加版本/salt），同安装 ID 桶值稳定不抖动；`rolloutPercent=100` 时无需 installId；`0` 时谁都不选中；installId 缺失且 `<100` 时按未选中处理。
- `.sig`：64 字节 Ed25519 原始签名的标准 base64（88 字符，无空白/换行）；验签对象为 `manifest.json` 原始字节。
- 协议门：数据帧 0.2.x 仅 v1；pair 角色 v2=PAKE、v1=旧扫码；`version_unsupported` 时 pair v2 可降级 v1（若 common range 含 1），否则阻止。
