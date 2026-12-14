# 框图与 UX

[感知与自动化同步合同](../edge-sync.md)覆盖 Android 边缘节点、设备授权和离线回执。

2026-12-10 的 26 屏以[手机端实现合同](mobile-contracts.md)和[架构看板](../../.arch/dashboard.html)为入口。下文保留早期信息架构和协议草案供回查。

> 产品形态和用户旅程见 [用户旅程](journeys.md)：它找你分五档，App 只有一条对话线。下面第 2、3 节的信息架构与页面清单要按它更新。

[业务流程](../flows/README.md)里的每一步都在这里落到「哪个模块做」和「用户在哪个页面看到什么」。

## 1. 系统框图

```mermaid
flowchart LR
  subgraph Phone["手机 · pa-mobile（Flutter）"]
    direction TB
    UI["界面层<br/>对话 · 看板 · 事件 · 设置 · 通话"]
    ST["状态层<br/>会话消息 · 待审批 · 在线状态 · 等你角标"]
    CN["连接服务<br/>WebSocket · 心跳 · 退避重连 · 序号补发"]
    LQ["本地库（SQLite）<br/>消息缓存 · 发件队列"]
    SS["安全存储<br/>设备令牌"]
    NT["通知服务<br/>Android 前台服务 · 本地通知 · 动作按钮"]
    SE["分享扩展<br/>iOS Share Extension · Android intent"]
    WV["WebView<br/>pa-ui 手机页"]
    UI --> ST --> CN
    CN <--> LQ
    CN --> SS
    CN --> NT
    SE --> LQ
    UI --> WV
  end

  TS(["Tailscale tailnet<br/>tailscale serve → 127.0.0.1:8765"])

  subgraph Host["常驻主机 · DSH"]
    direction TB
    WS["DSH 网页服务"]
    AD["pa-imgateway-app<br/>ChannelAdapter · id=app<br/>/pa-app/ws · /pa-app/pair"]
    GW["pa-imgateway 网关<br/>绑定 · 出入站队列 · 审批"]
    BUS["pa-agentmsg<br/>userMessage · 通知预算"]
    PA["主 PA · pa-main"]
    PUI["pa-ui<br/>/pa-ui/* 看板事件接口"]
    PV["pa-voice<br/>transport-ws（后续）"]
    IM["飞书 / Telegram 适配器"]
    WS --> AD
    WS --> PUI
    AD <--> GW
    GW <--> BUS <--> PA
    GW <--> IM
  end

  CN <-->|"wss"| TS
  WV -->|"https"| TS
  TS --> WS
  TS -.->|"后续"| PV
```

### App ↔ 适配器接口（草案）

一条 WebSocket（`wss://<tailnet 主机>/pa-app/ws`），JSON 帧。HTTP 只用于配对和附件上传下载。

| 方向 | 帧 | 用途 | 对应流程 |
| --- | --- | --- | --- |
| App → | `hello { token, device, lastSeq }` | 鉴权，告诉主机最后收到的序号 | F2 |
| ← 主机 | `welcome { agent, seq }` / `401` | 身份（名字、头像版本）、当前序号；令牌失效回配对 | F2 |
| App → | `message { clientId, text, attachments[], topic? }` | 用户来信 | F3 · F6 |
| ← 主机 | `accepted { clientId }` | 已进网关入站队列 | F3 |
| ← 主机 | `deliver { seq, key, text, options[], files[], topic? }` | `im_send` 发来的话 | F3 · F4 |
| App → | `ack { seq }` | 已收到并落库 | F3 · F4 |
| ← 主机 | `approval { id, title, target, body, expiresAt }` | 审批卡 | F5 |
| ← 主机 | `approval-state { id, state, by }` | 已同意 / 已拒绝 / 别处已处理 / 已失效 | F5 |
| App → | `action { id, value }` | 审批决定或消息按钮 | F5 |
| ← 主机 | `typing { on }` · `badge { waiting }` | 正在处理、「等你」数量 | F3 · F7 |
| 双向 | `ping` / `pong` | 心跳（25 秒） | F2 |
| HTTP | `POST /pa-app/pair` | 一次性码换设备令牌 | F1 |
| HTTP | `POST /pa-app/files` · `GET /pa-app/files/:id` | 附件上传下载 | F3 · F6 |
| HTTP | `POST /pa-app/web-session` | 设备令牌换 WebView 会话 | F7 |

## 2. 信息架构

沿用 pa-ui 手机端的三个标签，名字跟随用户给 PA 起的名字（默认「猫猫」）。设置从顶栏头像进入。

```mermaid
flowchart TB
  Start(["启动"]) --> Paired{"已配对？"}
  Paired -->|否| O1["O1 欢迎 · 检查 Tailscale"]
  O1 --> O2["O2 扫码配对"]
  O2 --> O3["O3 配对完成 · 通知权限"]
  O3 --> Tabs
  Paired -->|是| Tabs
  subgraph Tabs["底部标签"]
    T1["看板"]
    T2["猫猫（对话）· 默认"]
    T3["事件"]
  end
  T2 --> AP["审批详情（底部弹层）"]
  T2 --> CALL["通话（后续）"]
  T2 --> ATT["附件：相册 · 拍照 · 文件"]
  T1 --> ED["事件详情"]
  T3 --> ED
  Tabs --> SET["设置（顶栏头像）"]
  SET --> S1["连接"]
  SET --> S2["本机"]
  SET --> S3["通知"]
  SET --> S4["外观"]
  SHARE["系统分享"] --> SH["分享面板"]
```

默认打开「猫猫」对话页，而不是看板：手机上最常做的是「说一句」和「应一下审批」，扫看板是第二位。

## 3. 页面清单

| 编号 | 页面 | 主要内容 | 状态 |
| --- | --- | --- | --- |
| O1 | 欢迎 | 头像、一句话说明、「需要 Tailscale」检查、开始配对 | 已装 Tailscale / 未装 |
| O2 | 扫码配对 | 相机取景框、「在电脑网页 设置 → 通道 → 添加手机」提示、手动输入地址 | 扫描中 / 连接中 / 码已过期 / 连不上主机 |
| O3 | 配对完成 | 主机名、设备名、打开通知；Android 另有「允许后台运行」 | 权限已给 / 拒绝 |
| C1 | 对话 | 顶栏（头像、名字、在线点）、等你条、消息流、审批卡、过程行、输入区 | 在线 / 离线 / 重连中 / 正在想 |
| C2 | 审批详情 | 动作类型、目标（收件人 / 网址）、完整正文、同意 / 不同意 | 待处理 / 已同意 / 已拒绝 / 别处已处理 / 已失效 |
| B1 | 看板 | WebView：pa-ui 手机首页 | 加载中 / 离线（显示上次快照时间） |
| E1 | 事件 · 事件详情 | WebView：pa-ui 事件页与详情 | 同上 |
| SH | 分享面板 | 内容预览、备注、快捷：记住 / 稍后提醒 / 帮我处理、发送 | 发送中 / 已发 / 离线排队 |
| ST | 设置 | 连接（主机、延迟、重连）、本机（设备名、解除配对）、通知（Android 后台保活引导）、外观 | — |
| N | 系统通知 | Android：常驻连接通知、消息通知（可直接回复）、审批通知（同意 / 不同意） | — |
| V1 | 通话（后续） | 头像、波形、通话时长、静音 / 扬声器 / 挂断、任务进行中条 | 连接中 / 通话中 / PA 在说 / 后台任务中 |

## 4. 流程 × 页面

| 流程 | 起点 | 经过 | 终点 | 关键 UX 规则 |
| --- | --- | --- | --- | --- |
| F1 配对 | O1 | O2 | O3 → C1 | 二维码里不放令牌；连不上时只给一个动作「打开 Tailscale」 |
| F2 在线状态 | 任意页 | — | — | 顶栏名字下一行显示「在线 / 离线 · 提醒改走飞书 / 重连中」；离线不弹窗 |
| F3 对话 | C1 | — | C1 | 发出即显示，灰色「发送中」，ack 后去掉；失败气泡给「重发」 |
| F4 主动出现 | N 或 C1 | — | C1 | 主动消息上方一行小字写起因（「起因：主办方要求补资料」），和网页一致 |
| F5 审批 | C1 / N | C2 | C1 | 卡片在对话流里；按钮在正文之后；处理后卡片原地变灰并写来源 |
| F6 分享 | SH | — | C1 | 备注可空；快捷动作只是预填备注；离线照样能发，进队列 |
| F7 看板事件 | B1 / E1 | 事件详情 | C1 | 「对这件事说一句」带 topic 跳回对话 |
| F8 通话 | C1 顶栏电话 | V1 | C1 | 挂断后对话里留一条通话摘要 |

## 5. 跨页规则

- **视觉**：沿用 pa-ui token（`pa-ui/src/client/pa.css`）：浅色纸面 `#F6F6F4`、卡片白底细边、靛蓝 `#4655D4`、「等你」用琥珀色（`--pa-wait-*`），深色随系统。
- **文字**：副标题只写状态、时间或来源；按钮用短动词（同意、不同意、看原文、重发）。不写解释机制的句子。
- **名字与头像**：全部来自主机的 `welcome.agent`，用户在网页改了名字，App 下次连接就更新。
- **可信度**：外部内容（邮件、网页）在审批卡和事件里标来源；PA 自己的话不加标记。
- **离线优先**：消息缓存在本地，离线时可浏览历史、可写可发（排队）；只有审批按钮在离线时禁用，因为决定必须实时送达。
- **触达**：一切点击区域 ≥ 44pt；审批按钮不放在屏幕最底边缘，避免误触。
