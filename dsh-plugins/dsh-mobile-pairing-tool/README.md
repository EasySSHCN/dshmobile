# dsh-mobile-pairing-tool

DSH Host 插件：注册工具 `dsh_mobile_pairing`。当用户在 DSH 会话里说“我要连接手机”“让手机连接我”“手机连电脑”“手机连过来”“连手机”等时，由模型调用本工具，在本机生成一次性的 DSH Mobile 配对邀请二维码 PNG，并返回绝对路径 Markdown（`qrMarkdown`）、8 位口令（网关支持 v2 时）、一次性本机核对卡片链接（`cardUrl`）和手机操作说明。

## 组成

- `index.js`：Cordis 插件入口。`inject = ['tools']`；在 `skills` / `systemPrompt` 服务可用时通过子注入作用域注册运行时 skill（`dsh-mobile-pairing`）与 system prompt 提示段。
- `lib/pairing-core.js`：配置解析、网关实例/管理凭据读取与校验、loopback 管理 API 调用、v1/v2 响应规范化、QR PNG 生成/原子写盘/旧文件清理、结果渲染。
- `skill/dsh-mobile-pairing/SKILL.md`：关键词触发与“原样展示 `qrMarkdown`”说明（运行时 skill 读取同一文件；也可手工安装到技能目录）。
- `cordis.patch.yml`：DSH bundle patch（`id`/`name` = `dsh-mobile-pairing-tool`）。

## 行为

- 工具名：`dsh_mobile_pairing`
- 参数（不开放 relay/路径/token/端口）：
  - `action`: `"generate"`（默认，生成配对邀请与一次性本机核对卡片）或 `"card"`（为指定 `pairingId` 重新获取一次性本机核对卡片链接）。
  - `mode`: `action=generate` 时生效；`"auto"`（默认，先请求 v2 8 位口令邀请 `/manage/pairing/pin`，网关返回不支持时自动回退 v1 `/manage/pairing/offer`）或 `"qr"`（仅 v1 二维码）。
  - `pairingId`: `action=card` 时必填（邀请结果中的 `pairingId`）。
- **本机确认门**：生成请求显式带 `requireLocalSasConfirm:true`（旧网关拒绝未知字段时自动降级为旧流程并告警）。生成后调用 `/manage/pairing/display-ticket` 返回一次性 `cardUrl`（URL 只含一次性 ticket，不含 SAS）。SAS 只在卡片页面显示（卡片同时显示 SAS、`hostFp`、`offerId`），工具结果与 DSH 对话输出不含 SAS；卡片过期/刷新时模型调用 `action:"card"` 重新获取链接。
- **v1 回退保留门标记**：v1 邀请经 `normalizeV1` 按固定白名单字段重建时，仅当网关返回值为布尔 `true` 时保留 `requireLocalSasConfirm`；`false`、缺省或其他类型不写入，未知多余字段丢弃。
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

## 本机确认门流程（配对工具 + 手机 + 电脑卡片）

1. `action:"generate"` 生成二维码与一次性 `cardUrl`（卡片约 60 秒有效，可先打开等待手机扫码；过期后 `action:"card"` 重新获取）。
2. 手机扫码后先不要点手机确认；在电脑浏览器打开卡片，页面显示 6 位 SAS、PC 指纹与配对 ID。
3. 核对卡片 SAS 与手机 SAS 一致后，在卡片页面点“一致，确认配对”（主机置 `localSasConfirmed=true`）。
4. 回到手机点“一致，确认配对”；主机验证 `deviceProof` 并检查本机确认标记后 `finish`。
5. 手机端邀请含 `requireLocalSasConfirm:true` 时禁用快速配对（1200ms 自动确认），必须手动确认；旧网关/旧邀请保持原快速配对。
6. SAS 仅存主机内存与卡片页面 DOM，不写日志/审计/磁盘/会话历史。旧版手机 APP 严格校验邀请字段，部署时需双端同步升级。

## 已知限制

- 旧网关不支持 `requireLocalSasConfirm` 字段时，本工具自动降级为旧版自动确认流程（并给出 warning）；如需本机核对卡片，请将 DSH Mobile 网关升级至 0.2.4 及以上。
- 二维码 PNG 含一次性配对秘密（v1 `offer` / v2 `code`），按 TTL 300s 限时；不要提交到 git/证据/日志。

## 许可证

MIT License，Copyright (c) 2026 DshMobile contributors。完整文本见 `LICENSE`。
