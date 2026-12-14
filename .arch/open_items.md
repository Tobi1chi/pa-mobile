<!-- arch-grower：本文件由 .arch/records.json 生成，请勿手改；用 arch verify / open / rescope / legacy 等命令维护 -->
# 待办项 (Open Items)

## 未关闭

- [OI-01] 手机成为主入口以后，首次配对码在哪里展示？现有终端配对仍可走。
  - 作用域：entry_input · 待决策 · 用户处理 · 登记：2026-12-10
- [OI-06] 记忆分类列表、单条详情、整理页，以及浏览器等待、暂停、横屏和付款的后续画板待确认。
  - 作用域：user_intent, service_dispatch · 待决策 · 用户处理 · 登记：2026-12-10
- [OI-07] 按目标网站验证手机扫码登录替代路径和短信 API 可用性，并区分 Android 与 iOS。
  - 作用域：user_intent · 调研 · 代理处理 · 登记：2026-12-10
- [OI-10] 记忆页的单条删除采用保留历史的失效，还是物理删除并同步处理来源与导出？
  - 作用域：service_dispatch · 待决策 · 用户处理 · 登记：2026-12-10
- [OI-11] 在真机验证锁屏和 App 进程结束后的通知投递、来电和录音重连，以及眼镜电量与通知显示。
  - 作用域：core_transform, user_intent · 真机实测 · 用户处理 · 登记：2026-12-10
- [OI-14] 在 Android 真机逐源授予和撤销系统权限，验证通知计数、粗略位置、步数差值和屏幕使用，通过正式 pa-sense 核对接收及去重。
  - 作用域：service_dispatch · 真机实测 · 用户处理 · 登记：2026-12-10
- [OI-15] pa-browser 要通过宿主提供真实任务、会话、窗口和步骤边界的授权合同，才能开放移动端多窗口接管并验证短信与交还。
  - 作用域：user_intent, service_dispatch · 调研 · 代理处理 · 登记：2026-12-10
- [OI-17] 真机按需授权并验证连续空闲状态、通知过滤、位移阈值、断网振动和 TTS、虚拟传感器订阅及跨网消息。
  - 作用域：sense_runtime · 真机实测 · 用户处理 · 登记：2026-12-13
- [OI-18] 在 FlutterEngine 未启动的 Android 设备上验证原生连接恢复、入站落库和 ACK、离线补传与去重。已有 OI-11 和 OI-17 分别覆盖通知和感知真机体验。
  - 作用域：kotlin_runtime, native_api · 真机实测 · 代理处理 · 登记：2026-12-14
- [OI-19] 在具备签名与推送能力的 iOS 设备上复验配对与游标恢复、后台时间耗尽后续传、通知拒绝时前台补收，以及 PushKit 与 CallKit 的真实来电流程。
  - 作用域：swift_runtime, native_api · 真机实测 · 代理处理 · 登记：2026-12-14
- [OI-20] 按住说话、多张等你卡和附件加号菜单的手势，以及铃声裁剪待设计。承接 OI-05 中的独立事项。
  - 作用域：user_intent · 待决策 · 用户处理 · 登记：2026-12-14
- [OI-21] 按 .arch/resource-pack.md 用像素猫示例包验证 v1 升级、预览取消、明暗主题、九宫格拉伸与失败回退。P3 前核对 Android 和 iOS 可共用的音频、动效、图标格式与资源上限。
  - 作用域：user_intent, core_transform · 调研 · 代理处理 · 登记：2026-12-14

## 已解决

- [OI-02] 手机浏览器画面通过 PA 主服务转发，还是 Tailscale 私网直连到设备鉴权端点？两种路径都需按任务确认写权限。
  - 作用域：user_intent, service_dispatch · 解决：2026-12-10
  - 结论：将决策限定在画面传输接入，其他浏览器合同可独立实现。
- [OI-03] 记忆页删除采用保留历史的失效，还是物理删除并处理历史来源与导出？
  - 作用域：service_dispatch · 解决：2026-12-10
  - 结论：将决策限定在记忆删除，摘要、检索和离线查看可独立实现。
- [OI-04] 核对手机各类采集 API 的可用性、采样条件、事件字段以及默认授权状态。
  - 作用域：service_dispatch · 解决：2026-12-10
  - 结论：已核对 Android 与 iOS 的通知、位置、步数和屏幕使用 API。Android 使用逐源系统授权与主动同步，字段限制见移动端合同。
- [OI-05] 按住说话、多张等你卡和附件加号菜单的手势，铃声裁剪，以及材质包清单字段、列表和预览页待设计。
  - 作用域：user_intent · 解决：2026-12-14
  - 结论：材质包的清单、列表和预览规划见 .arch/resource-pack.md。手势与铃声裁剪转至 OI-20，材质包验收与跨平台格式调研转至 OI-21。
- [OI-08] 验证系统锁屏和接进程结束后的通知、真实来电与录音重连、眼镜电量和实际显示。
  - 作用域：core_transform, user_intent · 解决：2026-12-10
  - 结论：以按设备拆分的真机验证项替代原描述。
- [OI-09] 画面传输采用 PA 主服务鉴权转发，还是通过 Tailscale 私网直连具备设备鉴权的浏览器端点？
  - 作用域：user_intent, service_dispatch · 解决：2026-12-10
  - 结论：彻底放弃 Tailscale，改由服务端独立组件 pa-remote 承担远程传输与媒体边缘层：控制面与接管租约走统一配对身份的 Noise IK 加密通道，浏览器画面与音视频通话走按需建立的 P2P 优先 WebRTC 媒体轨（对称 NAT 降级至零知识 Cloudflare Workers/TURN 或自建中继）。
- [OI-12] pa-mobile 端接入 pa-remote 传输栈选型：Flutter 侧 Noise IK 实现（纯 Dart 还是 Rust/Go FFI）与 flutter_webrtc（Opus 通话 + H.264 浏览器画面渲染 + Android 前台服务保活兼容性）调研。
  - 作用域：entry_input, user_intent · 解决：2026-12-10
  - 结论：已落地纯 Dart Noise_IK_25519_ChaChaPoly_SHA256（含持久化 X25519 静态密钥绑定二维码配对）+ flutter_webrtc 1.7.0 真实浏览器 H.264 与通话 Opus 媒体适配器，并与 Go pa-remote-sidecar 跑通联调。
- [OI-13] P1 补全需要 pa-mem 对宿主暴露版本化写入、带历史的整理批次撤回、导出与读接口，并由 pa-ui 对宿主暴露个人资料写接口，供配对网关调用。
  - 作用域：service_dispatch · 解决：2026-12-10
  - 结论：已获准修改 pa-mem 和 pa-ui。记忆读写与导出由 pa-mem 处理，个人资料由 pa-ui 持有，两者通过配对网关访问。
- [OI-16] 联调浏览器断线后的主机状态恢复。Android 模拟器停止 sidecar 后立即撤销客户端输入并清除暂存验证码，Go 重启后无租约，pa-ui 仍报告 takenOver。接入真实多窗口合同（OI-15）时统一任务与写租约状态，并验证重连接管。
  - 作用域：service_dispatch · 解决：2026-12-10
  - 结论：宿主用真实边缘写租约管理手机接管占用。隔离联调通过 sidecar 重启后同一设备立即重新接管、浏览器 WebRTC 关闭与冷 Noise 断线后重新接管、持有 16 秒后继续写入。
