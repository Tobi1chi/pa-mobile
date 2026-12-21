# 手机 Hub 与扩展 SDK

## Iroh 构建

手机与主机共用 pa-remote 的 `iroh/`。默认查找相邻仓库 `../DSH-OpenPA/modules/pa-remote/iroh`，独立检出时设置 `PA_IROH_SOURCE` 到同版本目录的绝对路径。需要 rustup、Android NDK 或 Xcode。从该目录用 `rustup target add aarch64-linux-android x86_64-linux-android armv7-linux-androideabi` 安装 Android 目标。Gradle 自动构建并打包 .so，默认覆盖三个 ABI，可用 `PA_IROH_ABIS=arm64-v8a` 缩短本机调试构建。iOS 的目标为 `aarch64-apple-ios`，模拟器按 CPU 选择 `aarch64-apple-ios-sim` 或 `x86_64-apple-ios`，Runner 在链接前执行 `tool/build_iroh_ios.sh`。本机传输通过私有 socketpair 与 Rust 交互。两端的 HubPeer 只传入配对配置、应用消息、文件任务和音频样本。配对后的 Noise、WebSocket、Iroh、重连、确认重放、文件读写和断点规则由共享库处理。原生保管密钥、审批、设备权限和任务进度。

## 日常使用

配对 pa-remote 后，进「设置 → 文件传输」。点「发送文件到电脑」会放在电脑收件箱，PA 不会收到对话。聊天里添加附件会在文件上传后另发一条消息。Android 的系统分享页也能选择只存电脑。接收时点聊天里的文件卡片，下载完成后可打开、保存或分享。Android 10 及以上保存到 Downloads，旧系统走系统分享。上传和下载都可暂停、继续、取消，失败后在同一条记录重试。取消不会删除已提交到电脑的文件。

页面列出数据路径、手机发收计数、语音与浏览器的实际媒体路径和当前会话的业务字节。Iroh 接管后手机退出 Worker 房间。Iroh 直连与 Iroh 官方中继分别显示，中继授权和文件流量开关同时约束 Worker 与 Iroh 中继。Opus 数据报复用 Hub 主连接，H.264 经同端点的独立 MoQ 连接传输。暂无路径数据时无法判断该媒体是否直连。回退可关「统一通信 Hub」，媒体暂停使用，待传记录等待重新开启。切换前先结束通话。重新配对会改变权限和队列归属。

| 功能 | Android | iOS |
|---|---|---|
| 原生会话与队列 | Kotlin，前台服务与 Worker 共用 | Swift，前台和系统准许运行的时段处理 |
| 第三方分享 | ACTION_SEND 和 ACTION_SEND_MULTIPLE | HubShare 每次一个文件，打开 PA 后导入 |
| 扩展调用 | 显式绑定本机 Messenger 服务 | 系统分享入口 |
| 文件网络策略 | 设置页可限制中继、计费网络，叠加调用方权限 | 当前按可用路径恢复传输 |
| 验证范围 | API 35 模拟器和本机主机 | 工程文件校验、Swift 解析、含 Iroh 桥接的核心类型检查，待 Xcode 构建与真机 |

iOS 的 Runner 和 HubShare 需要在签名团队下启用同一个 App Group `group.dev.paopen.paMobile`。共享目录仅放当前配对范围和临时文件。分享扩展不会读取主机令牌，也不会直接拨号。

## Android SDK v1

在 `android` 执行 `./gradlew :hub-sdk:assembleRelease :hub-example:assembleDebug`，接入 `build/hub-sdk/outputs/aar/hub-sdk-release.aar`（相对手机仓库根目录）。完整示例见 [Example.java](../android/hub-example/src/main/java/dev/paopen/example/Example.java)。本机客户端为 [HubClient](../android/hub-sdk/src/main/java/dev/paopen/hub/HubClient.java)。创建后调用 connect，收到 ready(true) 后再发请求。监听器在主线程运行，收到的只读描述符用完要关闭，结束时调用 close。

```java
hub.request("requestGrant", new JSONObject()
    .put("purpose", "把眼镜视频放到配对的电脑")
    .put("permissions", new JSONArray().put("file.send").put("videoOnly").put("background")));
hub.sendFile(uri, "capture.mp4", "video/mp4"); // 在用户确认授权后执行
```

首次返回 pending，用户到 PA 文件传输页确认。可授权单次文件、一个小时或长期授权。Android 依据 Binder 调用 UID、唯一包名、安装记录、签名、配对范围和授权代次决定权限。重签名或重装需重新申请。修改已授予的权限应先撤销。`relay` 允许中继，`cellular` 允许计费网络，`background` 允许 PA 退到后台后继续。`videoOnly` 限制提交的 MIME 类别，应用仍应正确标注内容。文件单次上限 1 GiB，扩展按授权统计最近 24 小时最多 2 GiB 上传。收件箱不会主动执行或打开文件。

| 操作 | 权限和回执 |
|---|---|
| requestGrant、capabilities | 用途、权限数组，查询当前授权 |
| file.send | file.send，SDK 传只读文件描述符。staged 表示手机已暂存，committed 表示对端已保存 |
| file.accept、file.read | file.receive，并用 serve:file.offer 登记收件服务。主机透过 file.offer 提供 fileId、size、name、mime，按 request 接受。完成后以 task 读取描述符 |
| status、subscribe、cancel | file.send 或 file.receive，仅返回当前主体任务。取消传 task，订阅约每 3 秒推送 |
| event.publish | event:方法名，传 method、data 和稳定 id，事件走手机感知入口 |
| service.call、service.status、service.cancel | call:方法名。查询、取消传原 request。deadline 为截止毫秒时间戳，主机最长执行 10 秒。取消信号交给处理器，已执行的操作无法撤回 |
| service.register、reply | serve:方法名。收到 call 后以 request 作为回复 id，按 expires 截止。调用方进程需要保持绑定 |
| stream.open、stream.write、stream.close | stream:方法名。传 stream、method，单帧最多 16 KiB。open 返回速率和可靠性，默认每秒 10 帧，最高 30 帧。write 的 seq 从 1 递增，30 秒无写入则失效 |

请求的 `id` 默认由 SDK 生成，可显式指定。回调附相同 id。调用方应区分 `not_paired`、`denied`、`revoked`、`consumed`、`foreground_required`、`offline_or_restricted`、`quota`、`staging_failed`、`unregistered`、`schema`、`busy`、`out-of-order`、`expired`、`timeout` 和 `outcome_unknown`。不确定是否执行时优先查询原请求。SDK 提供有序短数据流，音视频仍使用专用媒体入口。

OpenRayneo 已配对后可单独打开「允许电脑调用眼镜通知」。主机方法名为 notify，返回 queued。手机没有收到眼镜显示确认时只记录应用已排队。
