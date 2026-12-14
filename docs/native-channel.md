# Flutter ↔ native runtime v1

MethodChannel `dev.paopen.pa_mobile/runtime` using StandardMethodCodec. All commands use maps, return null on success, errors via PlatformException. Only pa-remote pairings use native control. Flutter completes QR bootstrap and secure credential migration before bind. Native stores credentials in Keystore/Keychain. No secrets in logs or events.

- bind {scope:String, dbPath:String, token:String, device:{id,name,platform}, remote:{pk,fp?,lan?,relay?,room?,rtok?}, privateKey:String, publicKey:String, foreground:bool}. Keys are base64url unpadded. Idempotent. Emit current state (and welcome if available), even when already running. UI reloads shared SQLite snapshot after bind.
- unbind {} stop & forget persistent native binding before UI clears database. Also called on startup when unpaired or using legacy path.
- retry {scope} check connection / retry now.
- visibility {scope,foreground:bool}. UI detachment does not stop sync.
- enqueue {scope,frame:String,local:Map<String,String>} encoded message/action. Persist to existing pa_thread.db items and outbox transactionally before returning. Send if online. Keep local paths under _local only in items.
- dismiss {scope,key:String} resolve local approval dismissal in existing items.
- envelope {scope,data:String} JSON pa-remote http.req, rtc.* or auxiliary ws.* on current tunnel. Return error if offline. Native owns /pa-app/ws, Flutter must never open it.
- native invokes method event with maps {scope,kind,...}. state event {kind:'state',phase:'connecting'|'authenticating'|'online'|'waiting'|'stopped',path:'lan'|'relay',stopReason?:'unauthorized'|'replaced'|'version',lastError?:String,rttMs?:int,attempt?:int,retryAt?:epochMs}. frame event {kind:'frame',data:String} original JSON v1 welcome/status/badge/deliver/approval/approval-state/accepted after commit, add isNew:bool on seq frames. envelope event {kind:'envelope',data:String} decrypted http.res,rtc.*,aux ws.*. Native handles background notifications, Flutter handles foreground presentation. Ignore stale scopes on both sides.

Reuse v1 DB in lib/store/thread_store.dart, Flutter only writes UI metadata while bound. For idempotent host replay use seq and key, avoid double notifications. On welcome reset lastSeq backwards when host seq behind. Expired/resolved approval actions must be dropped before resend.

## 迁移和回退

第一次升级后打开应用一次，现有安全存储提供配对身份。Android Keystore 保护后台恢复记录，iOS 使用 Keychain。沿用现有配对的 `edge.scope` 和消息数据库路径。Dart 保留扫码、获取首个配对令牌、旧版直连和显式回退的实现。每次已配对启动先读取本地消息，再绑定原生运行时、重读快照。后续通过已提交的帧按业务 ID 增量读取。界面重建或恢复前台时重新读取快照。

- Android 由 PaSyncService 和 NativeSyncWorker 共用 NativeRuntime。WorkManager 周期为 15 分钟，实际启动时间取决于系统。运行时记录调度偏差、工作时长与整机电量计变化，后者包含其他应用的耗电。手动刷新感知数据走 `refreshEdge`。旧 Dart 轮询器在原生模式下不启动。
- Flutter 的 HTTP 和浏览器媒体信令通过同一加密通道。通话使用 `dev.paopen.pa_mobile/call`，按会话 ID 接收快照、接通、控制和挂断。相机仅在本机预览。浏览器渲染继续使用 flutter_webrtc，失去连接时清除编辑权限和未提交输入。
- 需要回退时构建 `flutter build apk --debug --dart-define=PA_NATIVE_RUNTIME=false`，用相同签名覆盖安装并打开。启动时 Android 调用 `handoff` 先停止原生通信和周期唤醒，保留授权与队列，iOS 清除原生后台绑定。Dart 随后读取同一数据库并接管。恢复默认构建后重新打开即可迁回。不要选择「解除配对」，它会清理本地数据。

## 后台验收

| 场景 | 检查点 |
| --- | --- |
| Android 进程重建 | 先记录已落库序号，后台终止进程，确认新进程未加载 Flutter。主机收到同一设备与旧游标，追加消息后核对本地游标、ACK 和通知。强行停止后的恢复须由用户重开。 |
| 重放与换绑 | 保留未确认消息并切网。重复投递同一 key 不重复通知。审批过期或已决后不再发送。更换配对后旧 scope 的命令和回执失效。 |
| 感知和来电 | 授权后关闭 UI，离线运行任务，再上线核对回执。撤权后确认停止采集。分别验证接通、页面恢复、快速重拨、挂断、音频焦点释放和浏览器断线。 |
| iOS | 使用完整 Xcode 和有效签名开启后台刷新、音频、远程通知、VoIP 与推送权限。在真实设备验证系统挂起、超时后补收、通知拒绝和 CallKit 接听。使用开发或分发签名时检查 aps-environment。 |

普通静默推送的接收端识别 `pa=sync`。PushKit 仅用于真实来电，载荷携带当前配对作用域、通话引用和过期时间，接听票据从加密通道获取。当前主机还未接入 Apple 的令牌登记与推送发送服务。Android 不依赖 FCM。定时任务和后台恢复都无法保证实时响铃。iOS 不向主机声明 Android 的通知监听和 QuickJS 自动化能力。

## 2026-12-14 本地验证记录

Android API 35 隔离模拟器配合本地 Go sidecar 和合成网关。进程终止后，服务在没有加载 Flutter 的新进程中按游标 1 重连并保存审批 2。离线发件后再次重建进程，模拟主机只收到一次，确认后待发数归零。界面恢复后提交拒绝一次。回退到 Dart 时接续游标 5，再切回原生时游标为 6，审批状态仍在。强制触发的 WorkManager 任务耗时约 2 秒，实际周期延迟和耗电尚待长时间真机观测。

两端的 Noise 实现分别与 Go 协议库完成握手和四轮双向加密。Swift 的消息库在 macOS 上验证了重放、审批、重开、去重和作用域隔离。仍需完整 Xcode 构建、手机实测通知和通话。模拟器未授权系统通知。
