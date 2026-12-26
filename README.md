# pa-mobile

DSH-OpenPA 的手机端入口（Flutter · iOS + Android）。

和主 PA 在同一个主会话里对话，接收主动提醒、应答审批、分享文件、查看看板和发起语音通话。Android 端同时承载本地感知与自动化。

[统一通信 Hub、文件传输与 Android 扩展 SDK](docs/hub.md)

## 连接主机

1. 在 [OpenPA 主机](https://github.com/Tobi1chi/DSH-OpenPA) 网页打开「设置 → 通道 → 手机配对」，点击「添加手机」。
2. 用手机扫描一次性配对码。配对码包含连接凭据，避免截图分享。
3. 在同一局域网确认对话可用。主机配置好[外网中继](https://github.com/Tobi1chi/pa-remote#跨网连接)后，关闭 Wi-Fi，发送一条消息验证跨网收发。首次启用中继或轮换凭据后，之前仅有局域网参数的手机需要重新扫码。

**重新扫码前，先等离线消息发完并保存本地草稿。** 换配对会清理手机本地会话缓存和待发队列，旧节点权限不会自动转给新配对。主机历史仍然保留。

PA Remote 通过 Iroh 传输消息、文件、设备命令和媒体。语音采用 Opus 数据报，浏览器采用 H.264 over MoQ。跨网时由 Worker 引导，直连失败后使用官方 Iroh Relay。通话异常请核对 Hub 状态、手机麦克风、音频输出与主机 FFmpeg。

## 原生后台同步

通过 PA Remote 配对后，Android 使用 Kotlin 前台服务和 WorkManager，iOS 使用 Swift 和系统提供的后台执行窗口。升级后打开一次应用即可沿用原有配对、消息和待发队列。在「连接与配对」中可以查看已收到的序号及等待主机确认的条数。系统强行停止应用后需要重新打开。iOS 的远程推送和来电还需要配置 Apple 推送发送端与签名。

详见[原生接口、验收与回退](docs/native-channel.md)。

## 材质包

进入「设置 → 外观 → 材质包」，可以离线试用内置的[像素猫 · 奶油汽水](assets/packs/pixel-cat.zip)，或导入自己的 ZIP。支持浅深色、组件九宫格、图标、字体、状态动画和提示音。详见[制作与导入指南](docs/resource-packs.md)。

## 开始使用手机感知

安卓手机配对后，在「感知与自动化」中先开启节点，只授权读取电量。让 PA 查询一次当前电量，再按需开放脚本、定时、上报和设备动作。通知正文、位置和联网是独立能力。允许程序同时读取敏感信息和联网后，程序可能把数据发送到外部服务。

暂停节点可以在离线时操作。暂停、解除配对和删除历史数据有不同效果，已经上传到主机或写入会话的记录不会随手机暂停而删除。

## 和其它仓库的关系

| 部分 | 仓库 | 作用 |
| --- | --- | --- |
| 手机 App | `pa-mobile`（本仓库） | Flutter 客户端 |
| 手机通道 | [pa-imgateway/app](https://github.com/Tobi1chi/pa-imgateway/tree/main/app) | 路由、审批、重试和通话邀请 |
| 设备接入 | [pa-remote](https://github.com/Tobi1chi/pa-remote) | 配对、直连和加密中继 |
| 感知与唤醒 | [OpenPA](https://github.com/Tobi1chi/DSH-OpenPA/tree/main/modules) | 状态摘要、历史与订阅 |
| 语音 | [pa-voice](https://github.com/Tobi1chi/pa-voice) | 语音识别、合成与会话 |

## 文档

| 文档 | 内容 |
| --- | --- |
| [业务流程](docs/flows/README.md) | 配对、对话、主动出现与换通道、审批、分享、看板、通话 |
| [框图与 UX](docs/ux/README.md) | 系统框图、信息架构、页面清单、每条流程对应的页面与状态 |
| [设计稿](docs/design/README.md) | 关键页面的高保真稿 |
| [协议 v1](docs/protocol.md) | App ↔ 主机的帧和 HTTP 接口 |
| [协议落地说明](docs/protocol-notes-app.md) | App 端对协议空白处的取舍 |
| [脚本与自动化](docs/sense-runtime.md) | JavaScript、存储、设备接口和 watch |
| [节点同步协议](docs/edge-sync.md) | 命令与回执、离线补传、权限与配对边界 |

## 工程结构

```
lib/
  protocol/   帧编解码、配对链接与地址（纯 Dart，主机模拟器也用）
  net/        WebSocket 连接（hello / 心跳 / 退避 / 关闭码 / ack / 重发）、HTTP（配对、文件、头像）
  store/      sqflite 本地库：按 key 去重、lastSeq、发件箱
  state/      PaController：把连接、本地库、通知、分享接到界面；令牌存系统安全存储
  notify/     档位 → 本地通知的规则（tier_policy）和 flutter_local_notifications 实现
  share/      Android 分享入口的 Dart 侧（原生侧在 MainActivity.kt）
  ui/         对话线、审批弹层、分享弹层、菜单、设置、配对、急事来电
tool/
  mock_host.dart      本地主机模拟器（协议 v1 全套，合成数据）
test/                 协议、连接、本地库、档位规则、界面冒烟、对着模拟器的端到端
docs/protocol.md            App ↔ 主机协议 v1
docs/protocol-notes-app.md  App 端对协议没写清之处的取舍
```

## 开发

需要 Flutter 3.50+、Android SDK、JDK 21（用 JDK 17 只能编调试包，正式包会在 AGP 9.3.1 的 Lint 步骤崩溃：`List.removeLast()` 不存在）。compileSdk 是 37（flutter_local_notifications 23 要求），第一次构建时 Gradle 会自动下载 platform 37、NDK 和 CMake，约 3 GB，先确认磁盘空间。

```sh
flutter pub get
flutter analyze
flutter test                      # 含对着进程内模拟主机的端到端测试
flutter build apk --debug
```

### 正式包签名

发布用你自己的密钥。先生成一次，妥善备份，丢了就无法给已安装的用户升级：

```sh
keytool -genkeypair -v -keystore ~/pa-mobile-release.jks -alias pa-mobile -keyalg RSA -keysize 4096 -validity 10000
```

再新建 `android/key.properties`（已被 git 忽略）：

```properties
storeFile=/绝对路径/pa-mobile-release.jks
storePassword=…
keyAlias=pa-mobile
keyPassword=…
```

```sh
PA_IROH_ABIS=arm64-v8a flutter build apk --release --target-platform android-arm64
```

没有 `key.properties` 时正式包仍用调试密钥签名，只适合自己试装。换签名后要先卸载旧包再装，本机的对话缓存会清空，需要重新配对。

### 用模拟主机跑

模拟主机实现了协议 v1 的全部帧和 HTTP 接口，并照真实适配器（`pa-imgateway/app`）的行为来：8 位配对码（不分大小写）、相对路径的 `avatarUrl`、审批没有 `expiresAt`、按钮 ID 带前缀、`status` 只有 `typing`、长正文拆成 `key#2`…、未知帧 4400、4409 不先发 `error`。内容全是合成的。

```sh
dart run tool/mock_host.dart          # 监听 127.0.0.1:8787，打印配对码和配对链接
```

Android 模拟器里本机是 `10.0.2.2`：

1. 启动模拟器（例如 `flutter emulators --launch <名字>`），`flutter run`。
2. App 打开是配对页，点「扫不了？手动输入地址和配对码」，地址填 `http://10.0.2.2:8787`，配对码填终端里打印的那串。
3. 配对后她先开口：一段见面话、一张钉住的审批卡、一条 2 档通知。

真机：`adb reverse tcp:8787 tcp:8787`，地址填 `http://127.0.0.1:8787`。debug 包只对 `10.0.2.2`、`127.0.0.1`、`localhost` 放开明文 HTTP；release 包只走 HTTPS。

模拟主机运行时在终端里输入命令（前面加秒数可延时，例如 `10 4` 是 10 秒后来一个 4 档，方便把 App 切到后台看通知）：

| 命令 | 作用 |
| --- | --- |
| `r` | 一条回复 |
| `2` / `3` / `4` | 2 档通知 / 3 档带按钮 / 4 档急事 |
| `a` | 一张审批卡（3 档），点按钮后发 `approval-state` |
| `b` | 见面时的那段话（briefing） |
| `l` | 很长的消息，拆成几条 `deliver` |
| `t` | 正在输入 开 / 关 |
| `s` | 状态行文字（真实主机暂时不发） |
| `e` / `x` / `w` | 审批在网页上处理了 / 过期了 / 在别的通道用文字回了（不发状态，要在 App 里手动收起） |
| `o` | 重放开场 |
| `p` | 新的配对码 |
| `u` | 解除所有设备（4401，App 回到配对页） |
| `q` | 退出 |

选项：`--port`、`--bind`（默认 127.0.0.1）、`--public`（写进配对链接的地址，默认 `http://10.0.2.2:<port>`）、`--name`、`--code`、`--split-at`、`--no-scenario`。模拟主机的配对状态只在内存里，重启后要重新配对。

## 平台限制

- 模拟主机使用 v1 通道。验证 PA Remote 的看板、跨网媒体和设备命令，需要使用配套主机。
- Android 后台连接使用前台服务。系统省电、强制停止应用和权限变化会影响定时与事件送达。离线时能否通过其他通道收到提醒，取决于主机的通道绑定和送达情况。
- 手机边缘运行时仅面向 Android。iOS 的系统通知、后台运行及来电能力需单独验证。

## 许可

[MIT](LICENSE)
