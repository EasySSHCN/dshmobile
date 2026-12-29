# dsh-mobile-pairing-tool

DSH Host 插件：注册工具 `dsh_mobile_pairing`。当用户在 DSH 会话里说“我要连接手机”“让手机连接我”“手机连电脑”“手机连过来”“连手机”等时，由模型调用本工具，在本机生成一次性的 DSH Mobile 配对邀请二维码 PNG，并返回绝对路径 Markdown（`qrMarkdown`）、8 位口令（网关支持 v2 时）和手机操作说明；模型把 `qrMarkdown` 原样放进最终回复，DSH Web UI 通过 `/api/file?path=...` 显示二维码图片。

## 组成

- `index.js`：Cordis 插件入口。`inject = ['tools']`；在 `skills` / `systemPrompt` 服务可用时通过子注入作用域注册运行时 skill（`dsh-mobile-pairing`）与 system prompt 提示段。
- `lib/pairing-core.js`：配置解析、网关实例/管理凭据读取与校验、loopback 管理 API 调用、v1/v2 响应规范化、QR PNG 生成/原子写盘/旧文件清理、结果渲染。
- `skill/dsh-mobile-pairing/SKILL.md`：关键词触发与“原样展示 `qrMarkdown`”说明（运行时 skill 读取同一文件；也可手工安装到技能目录）。
- `cordis.patch.yml`：DSH bundle patch（`id`/`name` = `dsh-mobile-pairing-tool`）。
- `test/pairing.test.mjs`：Node 单元/集成测试（mock loopback 管理 API、jsQR 解码、错误路径、一次一 offer 清理、无 token 泄漏、插件注册）。

## 行为

- 工具名：`dsh_mobile_pairing`
- 参数（不开放 relay/路径/token/端口）：
  - `action`: `"generate"`（默认，生成配对邀请与一次性本机核对卡片）或 `"card"`（为指定 `pairingId` 重新获取一次性本机核对卡片链接）。
  - `mode`: `action=generate` 时生效；`"auto"`（默认，先请求 v2 8 位口令邀请 `/manage/pairing/pin`，网关返回不支持时自动回退 v1 `/manage/pairing/offer`）或 `"qr"`（仅 v1 二维码）。
  - `pairingId`: `action=card` 时必填（邀请结果中的 `pairingId`）。
- **A1 本机确认门 / 0.2.5 无序确认**：生成请求显式带 `requireLocalSasConfirm:true`（旧网关拒绝未知字段时自动降级为旧流程并告警）。生成后调用 `/manage/pairing/display-ticket` 返回一次性 `cardUrl`（URL 只含一次性 ticket，不含 SAS）与 `confirmOrder:"any"`（旧网关无此字段时使用页面提示文案）；SAS 只在卡片页面显示，工具结果与 DSH 对话输出不含 SAS；卡片过期/刷新时模型调用 `action:"card"` 重新获取链接。电脑端本机核对卡片与手机端任一先确认均可；两端都核对 SAS 一致后各点“一致，确认配对”，先确认的一端等待另一端；旧版手机/网关按页面提示操作或升级。
- 每次调用生成新的邀请：`replace: true`（v2 API）；新二维码写入后删除同目录旧的本插件二维码 PNG（`dsh-mobile-pairing-*.png`）与临时文件。v1 网关侧旧 offer 由网关按 TTL/使用失效，v2 由 `replace:true` 替代旧 offer。
- 输出（白名单字段）：`ok`、`action`、`mode`、`apiVersion`、`qrImagePath`、`qrMarkdown`、`expiresAt`、`expiresInSec`、`code`（`1234 5678` 或 `null`）、`pin`（8 位数字或 `null`）、`pairingId`、`cardUrl`（一次性本机卡片，可能是空串）、`cardExpiresAt`、`cardExpiresInSec`、`instructions`、`warnings`、`error`。**SAS 不在输出字段中**。
- 失败返回 `ok:false` 与中文 `error.{code,message}`，不抛未捕获异常；错误文本与结果不含 admin token、bridge token、私钥或完整邀请原始 JSON。

## 配置（仅 profile/cordis 配置或环境变量，不来自模型）

| 字段 | 默认 | 说明 |
|---|---|---|
| `enabled` | `true` | `false` 时不注册 |
| `dataDir` | `%LOCALAPPDATA%\dsh-mobile-gateway`（或 `DSH_MOBILE_GATEWAY_DATA_DIR`） | 网关数据目录（实例/管理凭据） |
| `profileId` | `desktop` | 实例/管理文件名 |
| `instanceFile` / `adminTokenFile` | `<dataDir>/instances/<profileId>.json`、`<dataDir>/admin/<profileId>.json` | 只读 |
| `qrDir` | `<dataDir>/pairing-qr` | QR PNG 与 `state.json` 输出目录 |
| `stateFile` | `<qrDir>/state.json` | 仅记录 `qrFile`/`expiresAt`/`updatedAt`，不含秘密 |
| `relay` | `wss://gz.trae.show/dsh-mobile` | v1 `/offer` 请求体 `{relay}` 使用 |
| `requestTimeoutMs` | `5000` | 管理 API 超时（500–30000） |

## 安装（生产 profile 需维护窗，见项目文档）

1. 将本目录放到工作区 `dsh-plugins/dsh-mobile-pairing-tool`（依赖已随包 `node_modules` 安装；`qrcode@1.5.4`，MIT）。
2. profile 的 `package.json`：`dependencies` 加 `"dsh-mobile-pairing-tool": "file:<绝对路径>/dsh-plugins/dsh-mobile-pairing-tool"`，`dsh.profile.bundles` 加 `"dsh-mobile-pairing-tool"`；`node_modules/dsh-mobile-pairing-tool` 建 junction 指向插件目录。
3. 重启 DSH Host（本机操作），确认工具列表出现 `dsh_mobile_pairing`。
4. 无需修改 profile `cordis.patch.yml`（默认路径/relay 适用）；无需修改 AGENTS/MEMORY。

## 测试

```powershell
cd dsh-plugins\dsh-mobile-pairing-tool
npm test        # = node --test test/*.test.mjs
```

隔离 DSH Host + MOCK 模型 + 假网关的完整显示测试见 `DshMobile/docs/evidence/下一版-A工具实现-20261219/` 与 `DshMobile/docs/下一版-A工具实现说明-20261219.md`。

## A1 本机确认门流程（配对工具 + 手机 + 电脑卡片）

1. `action:"generate"` 生成二维码与一次性 `cardUrl`（卡片约 120 秒有效，可先打开等待手机扫码；过期后 `action:"card"` 重新获取）。
2. 电脑端本机核对卡片与手机端任一先确认均可；两端都核对 SAS、PC 指纹与配对 ID 一致后各点“一致，确认配对”，先确认的一端等待另一端（旧版设备按页面提示操作或升级）。
3. 电脑端与手机端各自确认后，主机累计双方确认（`localSasConfirmed` 与 `phoneConfirmed` 均置真）。
4. 主机验证 `deviceProof` 并检查双方确认后 `finish`；单边确认不会完成配对。
5. 快速配对 ON 时即使邀请带本机确认门（`requireLocalSasConfirm:true`），手机仍自动确认 SAS（手机端无需手工核对/点击）；电脑端一次性卡片门（新网关 gate=true）仍需确认；未开启快速配对时手机端需手工核对 SAS 并点“一致，确认配对”；旧版/旧网关按页面提示操作或升级。
6. SAS 仅存主机内存与卡片页面 DOM，不写日志/审计/磁盘/会话历史。旧版手机 APP 严格校验邀请字段，部署时需双端同步升级。
7. **快速配对（自动确认 SAS）说明**：手机设置里若已开启「快速配对（自动确认 SAS）」：手机端会自动确认 SAS（无需手工核对/点击）——即使邀请带本机确认门也如此；电脑端一次性卡片门（新网关 gate=true）仍需确认。未开启：需在手机端手工核对 SAS 并点“一致，确认配对”。电脑端是否仍需确认（本机确认卡门）按当前版本行为说明；快速配对开启时应免手机手工 SAS。旧版/旧网关按页面提示操作或升级，不承诺快速配对或任一顺序。

## 已知限制

- 旧网关不支持 `requireLocalSasConfirm` 字段时，本工具自动降级为旧版自动确认流程（并给出 warning）；如需本机核对卡片，请升级 DSH Mobile 网关至 0.2.4+。
- 当前生产 HAP（窗9）配对页只有粘贴 JSON、无扫码；PC 侧二维码显示链路已验证（隔离 MOCK 模型），真实模型触发/复述稳定性属 M2 维护窗验证项；必要时回退 client toolview。
- 二维码 PNG 含一次性配对秘密（v1 `offer` / v2 `code`），按 TTL 300s 限时；不要提交到 git/证据/日志。
