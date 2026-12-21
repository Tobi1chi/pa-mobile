# App ↔ 主机协议 v1

[Hub v2](hub.md) 承载原业务帧。文件分块落盘后，pa.chat 以同一附件 ID 走已有消息回执。

pa-mobile（Flutter）和 pa-imgateway-app（主机上的通道适配器）之间的约定。两边都按这份实现；改协议先改这里。

## 连接

- 主机地址是一个 https 基址，例如 `https://pa-host.example.ts.net`（Tailscale serve 转到 DSH 网页服务）。下文路径都相对它。
- WebSocket：`GET /pa-app/ws` 升级。文本帧，每帧一个 JSON 对象，`t` 字段是帧类型。
- 连上后 App 默认必须在 10 秒内发送 `hello`。握手超时或主机暂时读不到助手信息时以 `1013` 关闭，保留配对并退避重试。旧网关会把这两类错误当成令牌失效，升级时请先更新主机。
- 心跳：任一方 25 秒没收到对方任何帧就发 `ping`；60 秒没收到任何帧就视为断开。App 断开后按 1s、2s、4s…最长 30s 退避重连。
- 关闭码：4400 帧格式错误，4401 未鉴权或令牌失效（App 回到配对页），4409 同一设备新连接顶掉旧连接，4426 协议版本不支持。

可选 `hello.client` 携带 `runtime`（kotlin、swift 或 dart）、`version`、`build` 和路径 `path`。旧版缺失字段按未知处理。Android 原生连接可附加最近 64 项诊断事件，详见[原生连接诊断](native-channel.md#连接诊断)。这些字段在令牌验证后仅供排障。

## 帧

业务帧时间用 ISO 8601 字符串（`at`）。`hello.client.events` 内的时间用 Unix 毫秒。`seq` 是主机给每个出站帧分配的单调递增整数，每台设备一条序列。

### App → 主机

| 帧 | 字段 | 说明 |
| --- | --- | --- |
| `hello` | `v: 1`, `token`, `device: { id, name, platform: "android" \| "ios" }`, `lastSeq`, `client?` | 鉴权。`lastSeq` 是 App 已落库的最大 `seq`，首次为 0 |
| `message` | `clientId`, `text`, `attachments?: [{ id, kind, mime, name? }]`, `replyTo?`, `topic?` | 用户来信。`clientId` 是 App 生成的 UUID，重发用同一个；附件先走 `POST /pa-app/files` 拿 `id` |
| `action` | `clientId`, `key`, `buttonId` | 点了某条 `deliver` / `approval` 上的按钮 |
| `ack` | `seq` | 累计确认：`seq` 及以前的帧都已落库 |
| `ping` / `pong` | `ts` | 心跳 |

### 主机 → App

| 帧 | 字段 | 说明 |
| --- | --- | --- |
| `welcome` | `v: 1`, `agent: { name, avatarUrl }`, `seq` | 鉴权通过。`seq` 是主机当前最大序号；随后补发 `lastSeq` 之后的帧 |
| `error` | `code: "unauthorized" \| "bad-frame" \| "version"`, `detail` | 随后按上面的关闭码关闭 |
| `accepted` | `clientId`, `duplicate` | `message` 或 `action` 已进网关入站队列；`duplicate` 表示之前收过 |
| `deliver` | `seq`, `key`, `text`, `kind`, `tier`, `buttons?`, `attachments?`, `replyTo?`, `topic?`, `at` | 她说的话。见下 |
| `approval` | `seq`, `key`, `title`, `body`, `buttons`, `expiresAt?`, `at` | 审批卡（网关 `presentation.kind = "approval"`）。决定通过 `action` 回 |
| `approval-state` | `seq`, `key`, `state: "approved" \| "rejected" \| "handled-elsewhere" \| "expired"` | 审批结束，App 撤掉钉住的卡片 |
| `status` | `activity?`, `typing` | 顶部那一行「她在干嘛」；`typing` 为真时显示正在输入 |
| `badge` | `waiting` | 「等你」的数量 |
| `ping` / `pong` | `ts` | 心跳 |

`deliver` 的字段：

- `kind`：`"reply"` 回你的话，`"notice"` 她主动说的，`"briefing"` 见面时她先开口的那段（v1 主机暂不产生，App 要能显示）。
- `tier`：她用的档位 0–4（见 [用户旅程](ux/journeys.md)）。v1 主机按下面的规则填；App 用它决定本地通知的形式：2 静默通知，3 响铃通知带按钮，4 全屏来电（v1 不产生）。
  - `presentation.kind = "approval"` → 走 `approval` 帧，档位 3
  - `presentation.tone = "danger" \| "warning"` → 3
  - 其他主动消息 → 2；回复你的话 → 不发系统通知（App 在前台直接显示，后台按 2）
- `buttons`：`[{ id, label, style?: "primary" | "danger" | "default" }]`。
- `attachments`：`[{ id, kind: "image" | "voice" | "file", mime, name?, size? }]`，用 `GET /pa-app/files/:id` 取。

### 补发与确认

- 主机把每个出站帧带着 `seq` 持久化。App 用 `hello.lastSeq` 重连时，主机按顺序补发所有 `seq > lastSeq` 且未撤回的帧。
- App 收到帧、写进本地库后发 `ack`。主机可以删掉 `seq ≤ 已确认` 的帧。
- App 按 `key` 去重：同一个 `key` 再来只更新不新增。

### 和网关的对应

- `adapter.send()`：没有在线连接时立刻返回 `{ ok: false, reason: "network" }`，让网关改走备选通道（飞书等），这条帧记为撤回、以后不补发。有在线连接时写帧，10 秒内收到覆盖它的 `ack` 返回 `{ ok: true, messageIds: [key] }`，超时同样返回 `network` 并撤回。
- 入站 `message` → `sink.message()`；`action` → `sink.action()`，`messageId` 用帧里的 `key`。
- `capabilities`：`buttons: true`，`markdown: true`，`typing: true`，`edit: false`，`threads: false`，`proactive: { mode: "always" }`，`idempotentSend: true`，入站出站 `text`、`image`、`file`。

## HTTP

除配对外都要带 `Authorization: Bearer <token>`。

| 方法 | 路径 | 请求 | 响应 |
| --- | --- | --- | --- |
| POST | `/pa-app/pair` | `{ code, device: { id, name, platform } }` | 200 `{ token, agent: { name, avatarUrl } }`；404 `not-found`；410 `expired` |
| POST | `/pa-app/files` | 原始字节；`Content-Type`、`X-File-Name` | 200 `{ id }` |
| GET | `/pa-app/files/:id` | — | 文件字节 |
| GET | `/pa-app/avatar` | — | 头像图片 |

## 配对

1. 主机生成一次性配对码（6 位以上，5 分钟有效，只能用一次），并给出二维码内容：`pa-app://pair?host=<https 基址>&code=<配对码>`。v1 由适配器自带的命令行 `pa-app-pair` 打印码和终端二维码；以后放进电脑网页「设置 → 通道 → 添加手机」。
2. App 扫码（或手动输入基址和码），`POST /pa-app/pair` 换设备令牌，存进系统安全存储（Keychain / Keystore）。
3. 主机只存令牌的哈希，并把这台设备绑定成网关里的用户身份，之后这台设备发来的消息就是「你」说的。
4. 解除配对：主机删掉令牌，在线连接以 4401 关闭。

令牌、tailnet 主机名、真实对话内容不进仓库、日志和截图。
