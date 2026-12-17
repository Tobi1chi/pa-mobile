# Android Sense Runtime K1

一期接口契约。进度见 [主仓规格](https://github.com/Tobi1chi/DSH-OpenPA/blob/main/docs/design/mobile-edge.md) 和本仓 .arch 看板。Android 应用负责授予权限、监听硬件、启动调度器、配对通信和管理页面。模块无 Flutter 依赖，所有入口均在后台线程调用。

## Kotlin

```kotlin
import dev.paopen.sense.SenseHost
import dev.paopen.sense.SenseRuntime

val runtime = SenseRuntime(context, object : SenseHost {
    override fun allowed(permission: String): Boolean = grants.contains(permission)
    override fun call(method: String, args: JSONArray): Any? = dispatch(method, args)
})
```

一个进程为一个配对上下文保留一个实例。应用切换或撤销配对时先调用 `runtime.pause()` 停止运行，清理旧配对的数据，避免不同主机共享程序与历史。异常由调用方转成错误回执，切勿将异常堆栈或用户数据发到系统日志。

| 入口 | 行为 |
| --- | --- |
| `runtime.command(request: JSONObject): Any?` | 处理 script 与 watch，成功返回 JSON 值，失败抛异常。后台线程调用 |
| `runtime.update(entity: String, state: Any?, attributes: JSONObject = JSONObject())` | 更新状态并在变化时触发 state 与 numeric_state |
| `runtime.emit(name: String, data: JSONObject)` | 派发原生事件。通知带 app、title、text 等已授权字段 |
| `runtime.tick()` | 原生定时和恢复时扫描到期的 time、interval 和 for 条件。准点程度受系统限制 |
| `runtime.pause()` | 宿主撤权或暂停后立即取消在途任务。恢复时由宿主重新开启 runtime 授权并调用 tick |
| `runtime.close()` | 释放资源 |
| `runtime.states(): JSONArray`、`runtime.history(entity: String, limit: Int = 30): JSONArray` | 已授权实体，观测时间 at 为 UTC 毫秒 |

`SenseHost.allowed` 在每次调用时用应用开关与系统权限联合判定。权限名包括 runtime（总开关）、script（允许程序执行）、watch（允许自动化）、storage、files、sqlite、http、report、wake，读写硬件使用实体或服务全名，如 phone.battery、phone.notify。通知事件使用 phone.notifications，定位事件使用 phone.location。应用停用权限时调用 pause 后重启允许的事件源，禁用事件源时停止传入数据。只允许手机本地界面修改授权，不可将权限设置暴露给远端指令。

`SenseHost.call` 只接收下表列出的原生操作。参数顺序与 JS 一致，返回 JSONObject、JSONArray、字符串、数字、布尔或 null，不返回 Android 对象。宿主同样检查系统权限与前后台状态，超时或中断时停止等待。

| method | args |
| --- | --- |
| sense.list、service.list | []，限能力元数据 |
| sense.read | [entity] |
| sense.sample、sense.history | [entity, options] |
| service.call | [service, params] |
| agent.report | [data] |
| agent.wake | [reason, data] |

## 程序

```json
{"tool":"script","action":"deploy","id":"motion","entry":"main.js","files":{"main.js":"import {scale} from './lib.js'; export async function main(args) {const v=scale(args.x); await storage.set('last',v); return v}","lib.js":"export const scale=x=>x*2"},"permissions":["storage"],"enabled":true}
```

单文件可直接传 `code`。主入口为 ES 模块的 `export async function main(args)`。文件是程序内存中的源码表，导入仅限包内；复用其他启用程序的公开入口通过 `script.run(id,args)`，调用链权限取交集。JS 返回 JSON 兼容值。

```json
{"tool":"script","action":"run","id":"motion","args":{"x":5}}
```

script 和 watch 的管理动作均为 deploy、list、read、run、enable、disable、logs、rollback、remove。除 list 外都带 id。运行返回程序结果或自动化入队状态。版本由手机生成，更新保留上一版以便 rollback。删程序不会连带删除持久化业务文件。传入权限数组可缩小宿主授权范围，未声明的敏感能力默认拒绝。

JS 支持 `await`。除上表操作外，另有 storage.get(key)、set(key,value)、delete(key)、keys()，files.read(path)、write(path,text)、mkdir(path)、list(path)、delete(path)，sqlite.exec(name,sql,params)、query(name,sql,params)，http.request(url,{method,headers,body})，state.get(entity)、set(entity,value,attributes)，events.emit(name,data)，script.run(id,args)，console.log / console.error。程序只能写 derived.* 和发出 custom.*。HTTP 服从 Android 网络策略，默认使用 HTTPS。

## Watch

```json
{"tool":"watch","action":"deploy","id":"parcel","automation":{"trigger":{"type":"event","event":"notification.posted"},"condition":{"type":"js","code":"return /快递/.test(args.text)"},"actions":[{"type":"agent.wake","reason":"快递通知","data":{"watch":"parcel"}}],"mode":"single"},"permissions":["phone.notifications","wake","script"]}
```

trigger 支持 event、manual、startup、time（at 为 HH:mm）、interval（minutes 或 seconds）、state（entity、from、to、for）、numeric_state（entity、above、below）。for 接受如 30s、5m、1h。condition 可省略，支持 state、numeric_state、time（after/before）、and/or（conditions 数组）、not（condition）、js（code 为 async 函数体）。动作支持 service.call（service、params）、script.run（script、args）、sense.report（data）、agent.wake（reason、data）、event.emit（event、data）、state.set（entity、value、attributes）、delay（ms）。可用单个 action 或 actions 数组，mode 支持 single、restart、queued、parallel。脚本动作缺省 args 为触发数据。一次性订阅用 once，expires 为 UTC 毫秒。

### 通知事件与上报

手机默认不上传通知正文。用户需同时允许读取通知、执行规则和上报。下面的例子只处理目标应用的通知更新。条件和脚本仍用 `args.app`、`args.text` 等原有字段。

```json
{"action":"deploy","id":"demo-changes","automation":{"trigger":{"type":"event","event":"notification.updated"},"condition":{"type":"js","code":"return args.app === 'org.example.demo'"},"actions":[{"type":"sense.report"}],"mode":"queued"},"permissions":["phone.notifications","script","report"]}
```

需要接收新增或移除时，分别用独立规则订阅 `notification.posted` 或 `notification.removed`，保持相同的应用范围。省略 `sense.report` 的 `data` 时，通知标题和正文连同事件名、实例编号与修订号上报，详见[同步协议](edge-sync.md)。显式指定 `data` 时只发送该值。只需计数或摘要时，选用自定义上报，不要部署转发原文的动作。
