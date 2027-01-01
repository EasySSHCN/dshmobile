# dsh-source-indicator — 对话消息来源图标（DSH 客户端插件）

在对话消息旁显示来源图标：**📱 = 从手机端发送**、**💻 = 从桌面网页端发送**；消息没有来源信息时**什么都不显示**（旧数据/合成注入消息静默兼容）。

- 数据口径：消息的 `source` 字段。当前数据由插件 host 半区组装：会话日志中每条真实用户消息携带的请求 id（`user/message` → `data.source.rpcId`）× 网关的来源映射查询接口求交，得到"手机端发送"的消息集；网页端消息不进映射集，默认不带图标（与合成消息在客户端侧不可区分，避免误标）。
- 注入方式：DOM 级注入（与既有会话类插件同一模式：`__ModuleLoader__` 注册 + 结构锚点 + 插件自有只读数据路由），不改动宿主界面数据流；图标仅追加、可整体卸载（teardown 移除全部注入节点）。
- 升级脆弱性口径：依赖的结构锚点（`[data-conversation-scroll]` / `[data-conversation-content]` / `[data-chat-turn]`）与在役同类插件一致；锚点漂移时图标消失、不影响功能。当前宿主 DOM 是否存在更细的 per-message 锚点**未实测（NOT_RUN）**，首版以 turn 号为对齐键。

npm 包名：`dsh-source-indicator`（client bundle 的 `id` 与之完全相同）。

## 接口约定（与网关联调前先用本地 mock）

### 1) 网关查询接口（gateway 0.2.7 实装为权威；本插件按此形状联调）

```
GET {gateway-base}/dsh-mobile/v1/manage/source-map?sessionId=<id>
→ 200 application/json
{
  v: 1,                   // 协议版本
  sessionId?: string,     // 回显（可选）
  entries: [              // 该会话"手机端发出"的条目全集（可为空数组）
    { requestId: string, deviceId: string, ts: number }
  ]
}
```

- 该路由在网关管理面，**鉴权已实装（0.1.1）**：插件请求携带 `Authorization: Bearer <token>`；token 读取自 gateway 管理凭据文件 `%LOCALAPPDATA%\dsh-mobile-gateway\admin\desktop.json`（顶层 `token` 字段；路径经 `LOCALAPPDATA` 环境变量解析，插件配置 `adminTokenFile` 可覆盖）。**token 值零打印、零落盘**：不进日志、不进错误信息、不进任何输出与持久化。token 读不到（文件缺失/解析失败/字段缺失）→ 不发请求，直接按 `gateway:'unavailable'` 静默降级；非 2xx（含 401）/非 JSON / `v !== 1` / `entries` 缺失 / 不可达 → 同样降级为空集，UI 静默无图标。
- `source` 按可选数据处理：旧端无字段 = 无图标，永不报错。
- 本地 mock：`mock/gateway-source-map.mjs`（`MockGateway` 类 + `fetchImpl` 适配，测试即用它；数据为 MOCK 标注）。网关实装为权威；形状一致则插件零改动，形状变化只需改 host 半区 `queryGatewaySourceMap` 一处。

### 2) 插件 host 数据路由（本插件提供）

```
GET /dsh-source-indicator/source-map?sessionId=<id>
→ 200 application/json
{
  ok: true,
  sessionId: string,
  log: 'ok' | 'session-log-not-found' | 'too-large' | 'read-failed',
  gateway: 'ok' | 'unavailable' | 'disabled',
  mobile: [{ seq: number, turn: number | null }],
  mobileTurns: number[]   // client 渲染直接使用（去重后的 turn 集）
}
```

`?probe=1` 返回路由/路径诊断信息。缺 `sessionId` → 400；非 GET → 405。

## 结构

```
dsh-source-indicator/
├─ package.json               # dsh.bundle.patch + dsh.client + exports（独立插件，MIT）
├─ cordis.patch.yml           # Host 行 insert 样例（仅文件随包提供，接入 profile 由装配流程负责）
├─ index.js                   # Host 半区：只读数据路由 + 日志/网关求交（数据级注入）
├─ client.js                  # Client 半区：消息行旁图标渲染（DOM 注入，jump 同口径锚点）
├─ mock/gateway-source-map.mjs# 网关接口本地 mock（联调前自测用，MOCK 数据）
├─ test/source-indicator.test.mjs  # node --test 全量自测
├─ README.md
└─ LICENSE                    # MIT
```

## 安装（样例，不随本仓库自动接线）

`cordis.patch.yml` 的 insert 块样例（与包内文件一致）：

```yaml
- insert:
    - id: dsh-source-indicator
      name: 'dsh-source-indicator'
      config:
        enabled: true
        # adminTokenFile: '<PATH>/desktop.json'  # 可选覆盖（<PATH> 为占位，任意绝对路径）；默认取 %LOCALAPPDATA%\dsh-mobile-gateway\admin\desktop.json（顶层 token 字段）
```

装配三处：包目录 junction 进 profile 的 `node_modules`、profile `package.json` 的 `dependencies` 登记、profile `cordis.patch.yml` 追加上述 insert 块；重启后生效。写入 profile 的 JSON/YAML 一律 UTF-8 无 BOM（用脚本原子写，禁止 PowerShell `Set-Content -Encoding UTF8` 直写）。

## 测试

```powershell
node --test dsh-plugins/dsh-source-indicator/test/source-indicator.test.mjs   # 23 条断言组
node --check dsh-plugins/dsh-source-indicator/index.js
node --check dsh-plugins/dsh-source-indicator/client.js
node --check dsh-plugins/dsh-source-indicator/mock/gateway-source-map.mjs
```

覆盖：图标规则（mobile/web/无字段）、注入计划（命中/未命中/不重复/非法值）、日志解析（合成消息排除）、求交、mock 接口形状、网关 disabled/unavailable/ok:false/非 2xx 降级、端到端 resolve、管理面 Bearer 鉴权（有 token→带 Bearer 头、token 读不到→不发请求降级、mock 401/200 两分支、token 零泄漏断言——数据层/401 降级层/HTTP 路由层输出均不含 token 值）。

## 联调依赖项

1. 网关 0.2.7 的 `GET /dsh-mobile/v1/manage/source-map` 只读查询接口（管理面，形状见上，gateway 实装为权威，**需 Bearer token**——token 文件路径与字段见接口约定）；就绪/可达前插件以 mock 自测、路由返回 `gateway:'disabled'/'unavailable'`、UI 静默。
2. 宿主 DOM per-message 锚点实测（NOT_RUN）：当前以 `[data-chat-turn]`（turn 号）对齐；若实测出更细锚点（如 per-message seq），host 路由的 `mobile` 已带 seq，client 只需切换对齐键。
3. 接线 profile 与重启由装配流程/会话按流程执行，本仓库仅提供可装文件与样例。

## 兼容性红线

- 无 source 数据 → 无图标、无报错、无日志噪音（旧数据静默）。
- 网关不可用 → 全部消息无图标（静默），插件路由仍 200 可查。
- 卸载插件 → 全部注入节点随 teardown 移除，界面回到原生状态。
