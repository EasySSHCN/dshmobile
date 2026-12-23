# @dsh-shot/dshmobile-gateway

DSH Mobile 的 Host 侧网关插件。它在本机回环地址提供路由，将手机端经中继/桥接转交的端到端加密请求分派到 DSH 会话，并管理设备配对、本机 SAS 核对、设备吊销与本机 bridge 进程。

## 功能

- **Cordis 插件**：注入 `webServer` 与 `sessionController`，注册 `/dsh-mobile/v1` 前缀路由。
- **端到端加密**：X25519 + HKDF-SHA256 + AES-256-GCM；外层只暴露路由元数据。
- **配对**：一次性二维码邀请与 8 位短口令 PAKE（SPAKE2+ P-256）；邀请有时效与尝试次数上限。邀请可选携带 `requireLocalSasConfirm`（仅 `true` 时写入）。
- **本机 SAS 确认门**：配对邀请可要求本机核对 SAS。网关在 `device_confirm` 阶段要求先完成本机确认，否则拒绝并保持 offer 处于 `awaiting_device_confirm`。提供只读配对状态、SAS 本机确认、一次性核对卡片签发与回环卡片页面。SAS 仅保存在网关内存与卡片页面 DOM 中，不写入磁盘、日志或审计。
- **业务分派**：会话列表/创建/历史/提问/等待/归档、附件读取、语音转写（`voice.transcribe`）。
- **设备管理**：设备公钥与令牌哈希持久化、设备吊销、桥接命令队列。
- **本机 bridge 监督**：按需拉起并监控随包分发的 bridge 进程，支持冲突检测与退避重启。
- **最小权限与审计**：管理面只允许本机当前用户访问；日志与审计不记录令牌、配对秘密、消息正文或音频。

## 安装

```powershell
npm install @dsh-shot/dshmobile-gateway
```

要求 Node.js 24 或更高版本。包以 ESM 发布，入口为 `./dist/index.js`，随包提供 `cordis.patch.yml`、`bridge/` 与 `LICENSE`。

## Cordis 配置

```yaml
- insert:
    - id: dsh-mobile-gateway
      name: '@dsh-shot/dshmobile-gateway'
      config:
        profileId: default
        relayUrl: 'wss://gz.trae.show/dsh-mobile'
```

`relayUrl` 必须使用 `wss://`，且不得包含 userinfo。客户端实际使用的 relay 地址由配对邀请的 `relay` 字段传递，默认值为配置中的 `relayUrl`。

## 常用路由

路由前缀为 `/dsh-mobile/v1`，鉴权使用本机实例令牌；非回环来源返回 403。

| 方法 | 路径 | 说明 |
|---|---|---|
| GET | `/health` | 实例健康状态与能力 |
| POST | `/probe/session-controller` | 会话控制器探针 |
| GET | `/bridge/commands` | bridge 拉取未确认控制命令 |
| POST | `/bridge/ack` | bridge 确认命令 |
| POST | `/transport` | 桥接转交的配对/握手/加密帧 |
| POST | `/manage/pairing/offer` | 创建一次性二维码配对邀请（管理令牌） |
| POST | `/manage/pairing/pin` | 创建 8 位口令 PAKE 邀请（管理令牌） |
| POST | `/manage/pairing/status` | 只读配对状态，SAS 仅在门启用且等待确认时返回（管理令牌） |
| POST | `/manage/pairing/confirm-sas` | 本机确认 SAS，置本机确认标记（管理令牌） |
| POST | `/manage/pairing/display-ticket` | 签发一次性本机核对卡片链接（管理令牌） |
| GET | `/pairing/card?ticket=...` | 回环一次性核对卡片页面（无外部资源） |
| POST | `/pairing/card/read` | 卡片读取 SAS 与 PC 指纹（一次性 ticket） |
| POST | `/pairing/card/confirm` | 卡片确认 SAS（一次性 sessionToken） |
| GET | `/manage/bridge` | bridge 监督状态（管理令牌） |
| GET | `/manage/devices` | 已配对设备列表（管理令牌） |
| POST | `/manage/devices/revoke` | 吊销设备（管理令牌） |

## 安全

- 业务载荷在手机端与网关之间使用 E2E 加密，中继和 bridge 只转发不透明帧。
- 网关不信任内层自报的设备身份，只使用已认证会话的发送方身份。
- 会话正文、图片、音频与令牌不进入日志或审计正文。
- 本机核对卡片为静态内联页面，不加载外部资源；ticket 与 sessionToken 仅存内存、一次性、短时有效；SAS 不落盘、不落日志。
- 正式发布前请使用配套源码仓库的发布脱敏门禁扫描包内容。

## 许可证

MIT License，Copyright (c) 2026 DSH Mobile Gateway contributors。完整文本见 `LICENSE`。
