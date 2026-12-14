<!-- arch-grower：本文件由 .arch/records.json 生成，请勿手改；用 arch verify / open / rescope / legacy 等命令维护 -->
# 已验证现实事实与硬约束 (Ground Truth)

## 作用域 · global

- [GT-01] pa-mobile 是主 PA 的配对客户端，默认打开单一对话线。 -> 架构约束：主机拥有会话、消息语义、业务记录、审核与策略。手机负责交互、系统权限和已同步状态，既有画板按 2026-12-10 主稿验收。
  - 来源：docs/ux/mobile-contracts.md · 日期：2026-12-10

## 作用域 · entry_input

- [GT-02] 现有 Android 流程用系统安全存储保存配对凭据，经序号和 ack 恢复同步。 -> 架构约束：手机新增的浏览器和记忆接口继承同一配对身份和加密通道。断线期间渲染最后确认状态，解绑后清理该身份的缓存。
  - 来源：docs/ux/mobile-contracts.md#配对与同步 · 日期：2026-12-10
- [GT-09] pa-mobile 全面切至 pa-remote 远程传输，彻底移除 Tailscale VPN 依赖，采用冷控制面常驻保活与热媒体面按需建连分离架构。 -> 架构约束：扫码配对承载主机静态公钥指纹、一次性码与零知识引导地址（默认 Cloudflare Workers 自定义域名，可切自建中继）；lib/net/ws_channel.dart 与 host_api.dart 抽象为可插拔 RemoteTransport（Noise IK 加密控制面 + SDP-over-Noise + 按需 WebRTC Opus/H.264 媒体轨）；客户端界面资源全本地打包，不托管于云端 Worker。
  - 来源：../pa-remote/.arch/graph.json · 日期：2026-12-10

## 作用域 · core_transform

- [GT-03] 对话线、锁屏、看板与详情可呈现同一事项。 -> 架构约束：按服务端对象 ID 路由和去重。审批和效果回执以主机结果为准。首屏和看板不得使用设计示例填充真实状态。
  - 来源：docs/ux/mobile-contracts.md#触达与审批 · 日期：2026-12-10

## 作用域 · user_intent

- [GT-04] 浏览器观看和接管在界面上是两个权限状态。 -> 架构约束：只有工具步骤停稳且服务端确认当前设备、任务和窗口的租约后才放行输入。断线或交还撤销写权，交还回执在原任务确认继续后生成。验证码只送到当前授权窗口。
  - 来源：docs/ux/mobile-contracts.md#浏览器观看与接管 · 日期：2026-12-10
- [GT-06] 声音、外观和扩展呈现实机系统能力。 -> 架构约束：材质包只含数据和素材。OpenRayneo 用独立配对凭据，能力与权限以扩展的真实响应为准，已排队和眼镜已显示分别呈现。
  - 来源：docs/ux/mobile-contracts.md#OpenRayneo 扩展 · 日期：2026-12-10
- [GT-11] 多媒体页面（浏览器观看/接管与实时音视频通话）采用纯原生 Flutter 承载，与底层媒体传输解耦。 -> 架构约束：1) BrowserTakeoverScreen 在单一 Widget 树内合并 WebWatch（只读）与 WebYou（接管），共用视频渲染表面与 InteractiveViewer 双指缩放 + CustomPainter 小地图，仅在服务端租约确认 takenOver 时挂载归一化坐标点击/滚动手势与底部文本/验证码输入，断线瞬间回退只读并清验证码缓存（对齐 GT-04）；2) NativeCallScreen 替代 AndroidVoiceCall 与 voice_runtime.js，音频/视频会话归独立 CallSessionController 管理（收起悬浮胶囊不断流），语音光球用 CustomPainter 零离屏 blur 驱动，同一视图树预留远端全屏+本地画中画视频轨；3) 两类页面均通过纯 Dart 媒体端口契约（BrowserMediaPort / CallMediaPort）接入，方便无缝对接 pa-remote WebRTC 并支持离线 Mock 验收。
  - 来源：docs/ux/mobile-contracts.md#浏览器观看与接管 · 日期：2026-12-10
- [GT-17] Android 35 模拟器在深色和 130% 系统字体下复验通知权限卡、钉住审批、主机地址的展开与收起和取消解绑。 -> 架构约束：首页卡片与确认弹窗使用 PaTokens。主机地址默认脱敏，用户展开后独占全宽并允许换行。
  - 来源：lib/ui/settings_screen.dart · 日期：2026-12-10
- [GT-19] Android 35 模拟器复现浏览器重连接管收到宿主 409，修复后仍保持只读并提示接管冲突。 -> 架构约束：接管失败提示覆盖横屏和竖屏共用的申请入口。主机接管状态与边缘写租约的同步由 OI-16 跟踪。
  - 来源：lib/ui/browser_takeover_screen.dart · 日期：2026-12-10

## 作用域 · service_dispatch

- [GT-05] 宿主 pa-mem 持有唯一可写记忆。 -> 架构约束：手机缓存用于离线查阅。修改要绑定记录版本，整理撤回绑定批次与历史版本。导出由用户发起。整库清空只在主机提供。
  - 来源：docs/ux/mobile-contracts.md#隐私与记忆 · 日期：2026-12-10
- [GT-16] Android 35 模拟器使用网络定位测试源，经真实 Noise IK 通道向合成主机上报一条取整的粗略位置。关闭应用内开关后位置同步立即禁用。 -> 架构约束：位置采集只读近期网络定位，并遵守 Android 粗略位置权限和逐源开关。正式 pa-sense 接收去重和真机逐源权限由 OI-14 验收。
  - 来源：docs/ux/mobile-contracts.md#跨页面交付合同 · 日期：2026-12-10
- [GT-20] 宿主用真实边缘写租约管理手机接管占用。隔离联调通过 sidecar 重启后同一设备立即重新接管、浏览器 WebRTC 关闭与冷 Noise 断线后重新接管、持有 16 秒后继续写入。 -> 架构约束：pa-ui 在处理新接管前和手机持有期间与 pa-remote 对账。只在设备 Noise 会话与浏览器 WebRTC 窗口匹配且写租约有效时开放输入。真实多任务窗口合同继续由 OI-15 验收。
  - 来源：待办项 OI-16 · 日期：2026-12-10
- [GT-21] 7800 XT 宿主已部署移动端拨号、回复状态和浏览器视频修复。隔离测试确认配对手机在无公网语音地址时可取得有效票据，pa-voice 接受票据并返回 hello.ok。生产 sidecar 已输出且在探针解码浏览器 H.264。 -> 架构约束：手机主动拨号由配对请求签发短时票据，通话占用返回 409，语音服务不可用返回 503。移动回复送达后停止续发本轮打字状态。音频设备和手机画面渲染继续真机验收。
  - 来源：docs/ux/mobile-contracts.md · 日期：2026-12-10

## 作用域 · final_output

- [GT-07] 移动端每次交付以一段可重复的真实流程验收。 -> 架构约束：产物注明对应画板、真实服务入口、成功和失效状态。系统权限与硬件项以设备验证为准。
  - 来源：docs/ux/mobile-contracts.md#开发与验收单元 · 日期：2026-12-10

## 作用域 · user_intent, service_dispatch

- [GT-08] 彻底放弃 Tailscale，改由服务端独立组件 pa-remote 承担远程传输与媒体边缘层：控制面与接管租约走统一配对身份的 Noise IK 加密通道，浏览器画面与音视频通话走按需建立的 P2P 优先 WebRTC 媒体轨（对称 NAT 降级至零知识 Cloudflare Workers/TURN 或自建中继）。 -> 架构约束：彻底移除 Tailscale 依赖；所有远程流量经 pa-remote 分级建连（LAN 直连 → WebRTC ICE P2P → 零知识中继兜底），浏览器观看/接管由 pa-remote 按设备+任务+窗口租约校验，断线即撤销写权，并由 RFB 逐步演进至 WebRTC H.264 视频流。
  - 来源：待办项 OI-09 · 日期：2026-12-10
- [GT-15] 原生设置包含记忆与采集入口。Android 短信授权结果只返回当前浏览器租约，交还后的迟到结果由组件测试拒绝。 -> 架构约束：宿主是记忆唯一写入方。采集按开关和系统授权由用户发起同步。真机短信、浏览器多窗口及通话设备链路待验证。
  - 来源：docs/ux/mobile-contracts.md · 日期：2026-12-10
- [GT-18] Android 35 模拟器使用有效租约接管合成浏览器任务，触发 SMS User Consent 系统弹窗。授权后须主动点击填入，CDP 仅收到当前窗口的一次输入。拒绝授权和在填入前交还均不发送输入，再次接管没有旧验证码。 -> 架构约束：短信只用于有效租约的当前窗口。真实站点、多窗口任务合同及真机仍由 OI-07 和 OI-15 验收。
  - 来源：docs/ux/mobile-contracts.md#浏览器观看与接管 · 日期：2026-12-10

## 作用域 · user_intent, core_transform

- [GT-10] 路线 B：UI 渲染全面收口为纯原生 Flutter（Android/iOS 统一），淘汰临时 WebView HTML 画板、CSS zoom 缩放与 filter:invert 假深色模式。 -> 架构约束：视觉色板、圆角、阴影与浅/深色/主题色/材质包全部收口为 ThemeExtension<PaTokens>；高频状态（RTT、输入中、在线态、通话音量）与消息列表拆分为细粒度局部刷新（ValueListenableBuilder/AnimatedBuilder），长列表一律 ListView.builder 虚拟化并用 RepaintBoundary 隔离；按阶段替换：1) 浏览器观看/接管与音视频通话直接纯原生实现；2) 核心对话首屏切回对齐 12/10 视觉的原生 ThreadScreen；3) 其余辅助/设置页按功能迭代逐批迁离 WebView 直至卸载 webview_flutter。
  - 来源：docs/ux/mobile-contracts.md · 日期：2026-12-10
- [GT-23] Android 35 模拟器在有审批卡且输入多行时挤掉聊天区，窄屏发送行溢出；未确认飞书绑定时离线文案仍承诺该通道可处理审批。 -> 架构约束：小屏和键盘场景保留消息和输入路径，待处理项可恢复。主机名称、离线通道与看板空状态依据实际可用数据呈现。
  - 来源：docs/ux/mobile-contracts.md · 日期：2026-12-13
- [GT-29] 已选定材质包 v2 方案 B，当前 v1 仅覆盖对话背景纹理。 -> 架构约束：v2 只接收声明式配置和本地素材，兼容 v1。允许覆盖现有组件视觉、声音和动效，页面结构、交互、权限和审批语义由应用控制。先交付资源解析、主题与九宫格组件。
  - 来源：.arch/resource-pack.md · 日期：2026-12-14

## 作用域 · core_transform, user_intent

- [GT-14] Android 35 模拟器经真实 Go Noise IK 边缘与合成主机走通划掉任务、进程回收恢复、锁屏档位 2/3/4 和审批回传。 -> 架构约束：真机厂商省电策略和真实来电、录音与眼镜继续由 OI-11 验收。
  - 来源：docs/ux/mobile-contracts.md#触达与审批 · 日期：2026-12-10

## 作用域 · sense_runtime, service_dispatch

- [GT-22] 用户确认 PA 自主编写和管理手机端程序，可联网且可在 Runtime 专属空间创建文件和数据库。 -> 架构约束：保留旧版手动采集，另提供按用户授权的本地 JS、自动化、实体与执行服务。采样和上报解耦。手机提供查看、撤销与暂停。
  - 来源：DSH-OpenPA/docs/design/mobile-edge.md · 日期：2026-12-13

## 作用域 · sense_runtime

- [GT-24] Android 35 模拟器验证了 QuickJS 异步程序、多文件、存储、越权拒绝与回滚。合成宿主使用实际 Kotlin 自动化字节码验证一次性唤醒、离线定时、数值持续条件和暂停取消。 -> 架构约束：模拟器和合成验证分开记录。真机 OS 权限、后台调度、实际振动与 TTS、蜂窝链路仍需 OI-17 验收。
  - 来源：docs/sense-runtime.md · 日期：2026-12-14

## 作用域 · user_intent, sense_runtime

- [GT-25] Android 35 模拟器启动最终调试 APK，离线首页和审批卡正常，窄屏组件测试覆盖多行输入、发送及返回焦点。 -> 架构约束：重配前保留本地草稿并等队列确认。换配对时手机清理本地缓存并重新授权；主机历史保留。
  - 来源：docs/ux/mobile-contracts.md · 日期：2026-12-14

## 作用域 · native_api, user_intent, service_dispatch, kotlin_runtime, swift_runtime

- [GT-26] 已确定 Flutter 统一界面，Kotlin 与 Swift 分别承载平台运行时。先迁移 Android，再按同一接口实现 iOS。 -> 架构约束：Flutter 发送用户意图并订阅快照与增量。原生端在系统允许的窗口独立处理连接、存储、通知、感知、设备和媒体。主机继续负责业务路由和审批。两端复用协议并按能力降级。
  - 来源：.arch/native-runtime.md#统一接口 · 日期：2026-12-14

## 作用域 · entry_input, native_api, kotlin_runtime, swift_runtime

- [GT-27] 现有 Android 使用 Dart Noise IK、flutter_webrtc 与共享 FlutterEngine 的前台服务。已验证的配对、消息恢复和媒体行为是迁移基线。 -> 架构约束：原生迁移保留钉扎、加密和配对身份，消息落库后才 ACK。新旧实现分阶段交接，避免两个连接或队列同时写入。Flutter 媒体页面通过端口控制原生会话。
  - 来源：docs/ux/mobile-contracts.md#触达与审批 · 日期：2026-12-14 · 取代：GT-12, GT-13

## 作用域 · kotlin_runtime, swift_runtime, sense_runtime

- [GT-28] 后台同步采用连接复用、事件驱动恢复和周期补传，消息与感知任务独立。 -> 架构约束：网络恢复、系统唤醒或本地任务到期时合并建连。Android 用 WorkManager 兜底，iOS 按系统窗口同步。推送只提供唤醒提示，数据走配对通道。验收分别记录同步延迟与实时来电。
  - 来源：.arch/native-runtime.md#后台连接与同步 · 日期：2026-12-14

## 已被取代（focus / export-task 默认不展示）

- [GT-12] 已落地纯 Dart Noise_IK_25519_ChaChaPoly_SHA256（含持久化 X25519 静态密钥绑定二维码配对）+ flutter_webrtc 1.7.0 真实浏览器 H.264 与通话 Opus 媒体适配器，并与 Go pa-remote-sidecar 跑通联调。 -> 架构约束：移动端加密控制面采用纯 Dart Noise IK（零原生加密 FFI 依赖，静态 X25519 私钥存系统安全存储并在 /pa-app/pair 200 时与主机双向钉扎），热媒体面采用 flutter_webrtc 1.7.0（PaRemoteBrowserMediaPort / PaRemoteCallMediaPort）经加密隧道获取 ICE/TURN 凭证并走 SDP-over-Noise。
  - 作用域：entry_input, user_intent · 由 GT-27 取代
- [GT-13] Android 调试构建已编译 PaSyncService，冷控制连接与通知状态由同一个 Dart 控制器推进。组件测试覆盖宿主连接状态、解绑、审批重放、重复点击和过期。 -> 架构约束：可见配对 Activity 启动 specialUse 服务，系统允许恢复时共用单引擎和安全存储。浏览器和通话媒体按需建连，锁屏审批解锁后走同一主机出站队列。OI-11 保留真机验收。
  - 作用域：core_transform, user_intent · 由 GT-27 取代
