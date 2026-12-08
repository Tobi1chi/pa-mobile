# pa-mobile

DSH-OpenPA 的手机端入口（Flutter · iOS + Android）。

和主 PA 在同一个主会话里对话，接收主动提醒、应答审批、把任意内容分享给 PA、扫一眼看板和事件，后续支持语音和视频通话。

> 当前阶段：**设计**。还没有 Flutter 工程，先确定业务流程、框图、UX 和设计稿。

## 和其它仓库的关系

| 部分 | 仓库 | 作用 |
| --- | --- | --- |
| 手机 App | `pa-mobile`（本仓库） | Flutter 客户端 |
| 主机端通道 | `pa-imgateway-app`（计划，放在 `pa-imgateway/` 下） | 通道 ID `app` 的 `ChannelAdapter`，复用网关的配对、路由、审批、重试和 `im_send` |
| 看板与事件数据 | [pa-ui](https://github.com/Tobi1chi/pa-ui) | 第一版用 WebView 打开 pa-ui 手机页面 |
| 语音 | [pa-voice](https://github.com/Tobi1chi/pa-voice) | App 作为 `transport-ws` 的客户端接入 |

网络：手机与常驻主机在同一 Tailscale tailnet，主机用 `tailscale serve` 把 DSH 网页端口（默认 8765）以 HTTPS 开放到 tailnet，不暴露公网。

## 文档

| 文档 | 内容 |
| --- | --- |
| [业务流程](docs/flows/README.md) | 配对、对话、主动出现与换通道、审批、分享、看板、通话 |
| [框图与 UX](docs/ux/README.md) | 系统框图、信息架构、页面清单、每条流程对应的页面与状态 |
| [设计稿](docs/design/README.md) | 关键页面的高保真稿 |

## 平台限制（已确认）

- iOS 使用免费签名：没有 APNs 推送、锁屏审批按钮和来电式呼入，每 7 天重签。App 不在线时由网关改走飞书 / Telegram 送达。
- Android 不依赖 FCM：前台服务经 Tailscale 与主机保持 WebSocket 长连接，通知与审批按钮可直接在通知栏操作。
- 语音通话依赖 pa-voice 接通真实厂商；视频通话放在最后一期。

## 许可

[MIT](LICENSE)
