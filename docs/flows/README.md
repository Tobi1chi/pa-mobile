# 业务流程

App 是网关的一个通道（ID `app`），不是另一个助理。所有流程都落在已有的边界上：网关负责配对、路由、重试和审批，主 PA 用 `im_send` 发话，pa-agentmsg 管主动出现的预算，pa-ui 提供看板和事件数据。

图中角色：

| 角色 | 说明 |
| --- | --- |
| 用户 | 手机前的人 |
| App | pa-mobile（Flutter） |
| 适配器 | 主机端 `pa-imgateway-app`，挂在 DSH 网页服务上 |
| 网关 | pa-imgateway 宿主：配对、绑定、出入站队列、审批 |
| 总线 | pa-agentmsg：消息、现状卡、通知预算 |
| 主 PA | DSH 会话 `pa-main` |

## F1 首次配对

用户在电脑网页里生成配对二维码，手机扫码完成。二维码里只有 tailnet 地址和一次性配对码，设备令牌由主机签发后只存在手机的安全存储里（iOS Keychain / Android Keystore）。

```mermaid
sequenceDiagram
  autonumber
  actor U as 用户
  participant W as 电脑网页 · 设置/通道
  participant A as 适配器
  participant G as 网关
  participant M as App
  U->>W: 通道 → 添加手机
  W->>A: 申请配对码
  A-->>W: 二维码（tailnet 地址 + 一次性码，5 分钟有效）
  U->>M: 打开 App → 扫码
  M->>M: 检查能否连到 tailnet 地址
  alt 连不上
    M-->>U: 提示打开 Tailscale，重试
  else 连上
    M->>A: 配对请求（一次性码 + 设备名 + 平台）
    A->>G: 绑定为主人设备
    A-->>M: 设备令牌（只此一次返回）
    M->>M: 令牌写入安全存储
    A-->>W: 显示「已配对：<设备名>」
    M-->>U: 进入首页，申请通知权限
  end
```

- 一次性码只能用一次，过期或用过后二维码作废。
- 网页「通道」页列出已配对设备，可随时吊销；吊销后 App 下次连接收到 401，回到配对页。
- 不走网关现有的「陌生人私聊 → 配对码 → `pa pair`」流程：App 没有平台账号，直接用二维码更简单，绑定结果写进同一张绑定表。

## F2 连接与在线状态

```mermaid
stateDiagram-v2
  [*] --> 未配对
  未配对 --> 连接中: 扫码成功
  连接中 --> 在线: WebSocket 握手 + 令牌有效
  连接中 --> 离线: 超时 / 网络不可达
  连接中 --> 未配对: 401 令牌失效
  在线 --> 离线: 断网 / 进入后台(iOS)
  离线 --> 连接中: 回前台 / 网络恢复 / 退避重连
  在线 --> 在线: 心跳
```

- 在线时适配器对网关报告 `connected`，出站优先发给 App。
- iOS 进入后台几十秒后系统会挂起连接，这时适配器把通道报告为不可达，网关改走其它通道（见 F4）。
- Android 前台服务保持连接，常驻通知显示「已连接 · <主机名>」。
- 重连后 App 带上「最后收到的消息序号」，适配器补发期间未确认的消息。

## F3 用户发消息给主 PA

```mermaid
sequenceDiagram
  autonumber
  actor U as 用户
  participant M as App
  participant A as 适配器
  participant G as 网关
  participant B as 总线
  participant P as 主 PA
  U->>M: 输入文字 / 图片 / 文件，发送
  M->>M: 本地先显示（发送中）
  M->>A: message（客户端 ID、正文、附件）
  A->>G: sink.message（稳定 ID，可去重）
  G-->>A: 已入队
  A-->>M: ack → 显示「已送达」
  G->>B: userMessage
  B->>P: 唤醒 / 插话
  P->>G: im_send（不填 to → 回复本轮来信的通道）
  G->>A: send（key）
  A->>M: 推送消息（key）
  M-->>A: ack(key)
  A-->>G: delivered
  M-->>U: 显示气泡
```

- 主 PA 的运行步骤（想了想、工具调用）作为可展开的过程行显示，和网页一致；对用户的话只来自 `im_send`。
- 客户端 ID 保证弱网重发不会让主 PA 收到两遍。
- 正在处理时显示「猫猫在想…」，有 `typing` 能力时由适配器推送。

## F4 主动出现与换通道

注意力中枢决定要说的事经总线预算后到主 PA，主 PA 用 `im_send` 发出。不填 `to` 且本轮没有来信时，网关按 `delivery` 优先级挑通道。App 排第一，但只有在线时才收。

```mermaid
flowchart TD
  S["主 PA · im_send（主动提醒 / 晨报 / 代办结果）"] --> Q{"网关按优先级选通道"}
  Q -->|App 在线| A["适配器 → App"]
  A --> K{"App 回 ack？"}
  K -->|是| D["已送达 · App 内气泡"]
  D --> N1{"App 在前台？"}
  N1 -->|是| V["对话页直接出现"]
  N1 -->|否 · Android| L["本地通知（可点开 / 可回复）"]
  K -->|超时| F
  Q -->|App 离线| F["换下一个通道"]
  F --> IM["飞书 / Telegram 推送"]
  IM --> R["用户在 IM 里回复，仍进同一主会话"]
  R -.->|下次打开 App| H["App 拉取历史，对话完整"]
```

- 适配器声明 `idempotentSend: true`：App 按 key 去重，重发安全。
- 离线时 `send` 立即返回明确失败（不是 `unknown`），网关才能放心换通道而不是挂起等人核对。
- App 打开时拉一次主会话最近的消息，在 IM 里发生过的对话也能在 App 里看到。

## F5 审批

DSH 发起工具审批（外发邮件、表单提交、网页登录等）时，网关把审批卡发到所有能到达的通道，先到的有效决定生效。

```mermaid
sequenceDiagram
  autonumber
  participant P as 主 PA / 子助理
  participant D as DSH 审批
  participant G as 网关
  participant A as 适配器
  participant M as App
  actor U as 用户
  P->>D: 调用需审批的工具
  D->>G: requestApproval
  G->>A: 审批卡（标题、收件人/目标、正文摘要、同意 / 不同意）
  A->>M: 推送审批卡
  alt App 前台
    M-->>U: 对话里出现审批卡，顶部「等你」条
  else Android 后台
    M-->>U: 高优先级通知 + 两个动作按钮
  else iOS 后台
    G-->>U: 同一张卡经飞书 / Telegram 送达
  end
  U->>M: 点「同意」（必要时先看完整正文）
  M->>A: action（审批 ID、决定）
  A->>G: sink.action
  G->>D: 第一个有效决定
  D-->>P: 继续 / 拒绝
  G-->>A: 结果
  A-->>M: 卡片改为「已同意 · 来自手机」或「已在网页处理」
```

- 审批卡要能展开看完整原文（邮件正文、表单字段），按钮在原文之后，避免没看就点。
- 超时（默认 30 分钟）、取消或重启后卡片变为「已失效」，按钮不可点。
- 付款不进审批，永远交给用户在浏览器里接管。
- 网页接管浏览器：App 只给「去网页接管」入口（第一版不在手机上接管 noVNC）。

## F6 分享到 PA

```mermaid
flowchart LR
  X["任意 App · 系统分享"] --> SH["分享面板 · 猫猫"]
  SH --> C["预览内容 + 一句话（可选）<br/>快捷：记住 · 稍后提醒 · 帮我处理"]
  C -->|发送| Q["App 本地队列"]
  Q -->|在线| A["适配器 → 网关 sink.message（带附件）"]
  Q -->|离线| W["等连上后补发 · 显示「待发送」"]
  A --> P["主 PA 按那句话处理"]
  P --> R["im_send 回复 · 出现在对话里"]
```

- 内容类型：链接、纯文本、图片（截图）、文件。
- 快捷动作只是预填的那句话（例如「记住这个」），不是新的工具；主 PA 照常理解。
- iOS 的分享扩展进程内存很小，只负责写入共享容器队列，由主 App 或下次启动时上传。

## F7 看板与事件

```mermaid
flowchart LR
  T["底部标签 · 看板"] --> WV["WebView：pa-ui 手机首页"]
  WV --> E["点卡片 → 事件详情"]
  E --> S2["对这件事说一句 → 带 topic 的消息"]
  T2["底部标签 · 事件"] --> WV2["WebView：pa-ui 事件页"]
  WV2 --> E
  E --> SRC["相关原文：邮件 / 网页 / 日程"]
```

- 第一版用 WebView 加载 pa-ui 现有手机页，登录态由 App 注入（设备令牌换取网页会话），不再输入网页口令。
- 「等你」的事在 App 原生层也显示一个数字角标，来自适配器推送，不依赖 WebView 是否打开。

## F8 语音 / 视频通话（后续）

```mermaid
sequenceDiagram
  autonumber
  actor U as 用户
  participant M as App
  participant V as pa-voice（transport-ws）
  participant R as 实时语音厂商
  participant P as 主 PA
  U->>M: 对话页 · 点电话
  M->>V: WebSocket 接入（令牌）
  V->>R: 建立实时会话
  loop 通话中
    M->>V: 麦克风音频帧
    V->>R: 音频
    R-->>V: 音频 / 转写 / 发言时机
    V-->>M: 播放；用户抢话时停止
  end
  opt 需要查询或长任务
    V->>P: 委派（userMessage · 语音渠道）
    P-->>V: 结果
    V-->>M: 在空档插话说结果
  end
  U->>M: 挂断
  V->>P: 通话摘要
  V-->>M: 对话里出现「通话 4 分 12 秒」+ 摘要
```

- 前提：pa-voice 接通一家真实厂商；目前只有假厂商。
- 视频：在通话里加摄像头帧，需要支持视频输入的实时模型和 pa-voice 的厂商接口扩展，放在最后一期。
- 免费签名的 iOS 没有 PushKit，PA 不能「打电话给你」，只能你打给 PA。
