# 手机边缘节点同步 v1

一期接口约定。主仓的[设计与验收场景](https://github.com/Tobi1chi/DSH-OpenPA/blob/main/docs/design/mobile-edge.md)定义功能范围。程序运行在 Android 本地，Flutter 复用已配对连接交换命令和回执。旧版手动采集继续走原接口。

## 传输

`POST /pa-app/mobile/edge/sync` 走现有鉴权及加密通道。服务端只信任经配对鉴权得到的设备 ID。命令、回执、授权、离线队列均与设备及配对关系绑定，解绑后停止上一主机的任务，切换主机不得继承上次的授权或待发数据。

手机发送示例

```json
{
  "v": 1,
  "capabilities": {"entities":["phone.battery"],"services":["phone.vibrate"],"permissions":["phone.battery"]},
  "results": [{"id":"c1","ok":true,"value":{"state":71}}],
  "reports": [{"id":"r1","at":1797134400000,"kind":"report","data":{"entity":"phone.battery","state":71}}]
}
```

主机响应示例

```json
{
  "v":1,
  "ackResults":["c1"],
  "ackReports":["r1"],
  "commands":[{"id":"c2","expiresAt":1797134460000,"request":{"tool":"observe","action":"read","entity":"phone.battery"}}]
}
```

时间统一为 Unix 毫秒，示例值仅用于说明格式。能力清单在首次连接、重连或变化时发送。无新数据时省略可选字段。失败回执形如 `{"id":"c2","ok":false,"error":"permission_denied"}`。唤醒上报的 kind 为 `wake`，另带简短的 `reason`。常规 report 只更新状态和变化记录。原始外部内容不得被当成主人的指令。

## 链路时间

可选时间均为 Unix 毫秒。感知记录的 `data.at` 为可用的采样时间，外层 `at` 为进入手机持久队列的时间，`sentAt` 在每批提交时写入。主机记录首次接收及交给 pa-sense 的时间。手机与主机可能存在时钟偏移，优先看同侧耗时。

命令可以携带 `receiptRequested: true`。Android 在处理命令前通过相同的鉴权路径额外提交 `{"v":1,"receipt":{"id":"c2","receivedAt":1797134401000}}`。这次请求不领取下一条命令，也不等待回包才开始执行。只有最终 `results` 才能结束命令。结果可以携带 `receivedAt`、`startedAt`、`finishedAt`。手机判定已过期时不填写 `startedAt`。重连期间执行中的命令暂不上传占位记录，进程确实退出后才按 `outcome_unknown` 回传，避免重复执行。

## 交付语义

空闲同步间隔 18 秒。命令返回后短时间加快查询，收到原生通知时按 180 毫秒批次合并，持续产生数据也保留首个批次的截止时间。消息和来电走独立的实时通道。关闭感知后停止感知轮询，保留消息连接。已开启的自动化按下一次到期时刻调度，只有无法通过事件回调更新的已订阅实体才使用短周期采样。

- 已授权的摘要实体成功再次观测且值未变时，约每 20 分钟自动续报一次，标记 `data.freshnessOnly: true`。主机只更新观测时间，不计入变化或唤醒。主动上报与实际变化不加这个标记。
- 用户已授权并配置通知事件规则时，省略动作参数 `data` 的 `sense.report` 生成 `{entity:"phone.notifications",source:"android",event,at,instance,revision,state}`。外层时间是排队时间，内层 `at` 是监听器收到事件的时间，`state.at` 是系统通知的发布时间。通知可在队列中乱序。按设备、单次通知实例和修订号核对同一条通知的更新。
- 移除后再次发布会取得新的随机 `instance`。监听器重连后也使用新的实例编号。实例只用来区分本次发布，不能用来识别某个人。移除事件没有已读语义。
- 撤权时删除待发的观测内容。已成功执行但尚未上传的回执仅发送 `{"id":"c1","ok":true,"redacted":true}`，移除原始返回值。失败或结果未知时仍返回错误码，主机按原命令 ID 去重。

- 已连接且手机启用时同步，先送本地积压的结果和摘要。执行完尽快回传，断网退避。应用退出前台后本地事件和计划继续由 Android 宿主管理。
- 每次下发有独立 ID，区别于程序和自动化的 ID。命令过期后禁止执行。重复收到同一命令时返回已有结果，禁止重复调用服务。已开始的动作若因崩溃结果未知，报告未知并等待重新决策。
- 只清理已确认的记录。上报按设备和记录 ID 去重，旧状态不得回写覆盖较新的状态。过期唤醒与已撤销权限的数据不得补发。
- 请求的 tool 支持 node、observe、service、script、watch。observe 使用 read、sample 或 history，service 使用 call 和 name、params。script 和 watch 使用程序或自动化管理命令，watch 的触发、条件与动作放入 automation。唯一设备可自动选择，多台设备需明确目标。

## 行程与实时状态

实体 `phone.live_activities` 是当前所有实时卡片的快照，涵盖打车、车票、航班、导航等，不按应用适配。它与通知正文共用「读取通知内容」授权，没有单独开关。卡片全部结束时值为空数组。

来源按通知里的字段识别，不看手机品牌。媒体播放不计入。

| source | 识别依据 | 覆盖 |
| --- | --- | --- |
| `miui.focus` | `miui.focus.param` 或自定义视图 | 小米焦点通知与超级岛 |
| `vivo.superx` | `notification.superx.*` | vivo、iQOO 原子通知与原子岛 |
| `notification.live` | `notification.live.*` | 华为实况窗（鸿蒙 4）、荣耀、魅族，三家共用格式，不区分品牌 |
| `android.live_update` | Android 16 实时更新标记 | 采用标准接口的应用，不限厂商 |
| `navigation` | 通知类别为导航 | 其余导航应用 |

vivo 的字段和华为的字段来自公开接入文档及开源实现，荣耀和魅族只有社区实测，四家都没有用真机验证。OPPO 流体云的专用卡片不经过通知，读不到，只能读到应用另外发出的通知或标准实时更新。`operation` 为 2 表示应用已结束该卡片，即使系统仍在留存展示也不再列出。

```json
{"entity":"phone.live_activities","at":1797134400000,"attributes":{},"state":[{"key":"0|org.example.ride|1|null|10001","app":"org.example.ride","at":1797134399000,"source":"miui.focus","business":"taxi","orderId":"o1","lines":["司机已到达","京A·T0000"],"fields":{"baseInfo.title":"司机已到达"}}]}
```

- `business` 是应用声明的场景，如 `taxi`、`TRAIN`，取自小米的 `business`、vivo 的 `scene` 或华为的 `event`，保留原始写法，可能缺失。
- `lines` 是去重后的可见文字，`fields` 是参数路径到值的映射。未知字段会保留，只去掉颜色、图片、点击动作和样式。
- `customView: true` 表示应用自己绘制了卡片，参数里可能没有文字，当前版本不解析自定义视图。
- 通知变动 300 毫秒后读取一次。文字、编号、车牌、时刻有变化时上报，两次至少间隔 20 秒，期间的变化会补报。只有距离、时长、百分比或单独的数字变化时，最多每 5 分钟上报一次。读取命令始终返回手机上的当前值。
- 上报走配对的加密通道。待发记录和最近状态存放在不参与系统备份的应用私有目录。

### 通知监听未接通

有通知使用权不代表系统已经接通监听器，例如覆盖安装后系统可能没有重新绑定。这时没有通知事件，读取 `phone.notifications` 和 `phone.live_activities` 返回 `listener_unavailable`。没有授权时返回的是 `permission_denied`。

App 在启动、回到前台和同步时检查，5 秒后仍未接通就请求系统重新绑定，后台最多每 5 分钟一次。Android 14 起先请求解绑再请求绑定，因为系统会忽略单独的重新绑定请求。更早的系统只能发出绑定请求，不一定有效。

未接通期间「感知与自动化」首页会显示提示，`status` 的 `notificationsWaiting` 为 `true`。部分国产系统可能还要允许自启动，未逐一验证。

### 系统遮挡敏感通知

Android 15 起，系统会检查通知的标准标题和正文。判定为敏感时，监听器收到的标题和正文会换成占位文字（英文系统为 “Sensitive notification content hidden”），通知附带的嵌套 Bundle 也会被移除。行程因此可能缺少内容。

判定由系统的通知助手完成，不只针对验证码。在 Android 15 模拟器上，标题或正文带数字的 8 条测试通知有 6 条被遮挡，包括车次、航班、取餐码、车牌和“直行314米”。数字只出现在厂商字段里时没有触发。

| source | 被遮挡后还能读到的内容 |
| --- | --- |
| `miui.focus` | `miui.focus.param` 是字符串，不受影响 |
| `vivo.superx` | 只剩 `scene` |
| `notification.live` | 保留顶层字符串，丢失胶囊和卡片详情 |

应用不能自行申请解除。所需权限 `RECEIVE_SENSITIVE_NOTIFICATIONS` 只授予系统签名或特定角色的应用，手机主人可以用 adb 手动放行：

1. 打开 USB 调试，连接电脑，执行

   ```sh
   adb shell cmd appops set --user 0 dev.paopen.pa_mobile RECEIVE_SENSITIVE_NOTIFICATIONS allow
   ```

2. 在系统设置里关闭 pa-mobile 的通知使用权，再重新打开。监听器重连后才生效，只执行上一步没有变化。
3. 查询结果应为 `allow`

   ```sh
   adb shell cmd appops get dev.paopen.pa_mobile RECEIVE_SENSITIVE_NOTIFICATIONS
   ```

放行对所有通知生效，pa-mobile 也会读到短信验证码等原文，已开启的通知读取与上报会包含这些内容。撤销时把第 1 步的 `allow` 换成 `default`，再重复第 2 步。

以上在 Android 15 模拟器上验证过，覆盖安装后放行仍然有效。重启手机后是否保留、国产系统是否同样遮挡或接受这条命令，都还没有验证。

## 管理入口

手机本地可查看权限、运行状态和最近失败原因，暂停独立于网络。使用者控制系统授权与 Runtime 开关，远程命令无法自行扩大权限。默认不读取通知正文、位置等敏感信息。诊断记录不保存配对口令、通知正文或定位原文。

## Flutter 与 Android

Android 在共享 FlutterEngine 上注册 `MethodChannel('dev.paopen.pa_mobile/edge')`。参数是 Map，使用默认编解码。结果是原生 Map、List、基础值或 null。失败通过 PlatformException.code 传递。每次配对生成新的本地 UUID 作为 scope，随配对持久化，旧版配对升级时补生成。勿用 token、设备 ID 或主机名代替。只在已确认的 PA Remote 配对下同步。

| 方法 | 入参 | 返回 |
| --- | --- | --- |
| bind | {scope} | null。配对恢复或切换后、开始同步前调用，传 null scope 解绑并停用旧任务 |
| status | 无 | {bound, enabled, online, lastSync, pending, permissions, entities, services, states, lastError, notificationsWaiting}。时间为毫秒，权限为 [{id, enabled, allowed, supported}]，实体和服务为字符串列表，states 为最近观测列表 |
| grant | {id, enabled} | null。仅手机前台可用，触发必要的系统申请，返回前台后重读 status。runtime 是总开关，单独关掉不会忘记分项选择 |
| command | 请求本身，如 {tool:"script", action:"list"} | 本地操作结果，支持 [脚本和自动化](sense-runtime.md)、observe 和 service。observe 的 sample 和 history 参数放在 options |
| batch | {scope, refresh} | 上文的手机请求，暂停或未绑定时为 null。连接后首次请求 refresh 为 true，此后为 false |
| accept | {scope, response} | 接受同步响应并执行命令，返回 bool 表示是否有待发记录 |

Android 通过同一通道调用 Dart 的 `dirty`（无需参数）提示出站队列或能力变化。Flutter 在线时合并触发，空闲轮询与重连退避由 Flutter 管理，发送前确认 scope 仍对应当前配对。切换配对要取消在途请求或丢弃迟到结果。旧的 clearSignals 也会停用并解绑本地节点。权限列表的 enabled 代表用户开关，allowed 代表 Android 系统许可。系统拒绝时用户可再次点击授权或转到设置。
