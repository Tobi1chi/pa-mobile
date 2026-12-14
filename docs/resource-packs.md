# 制作 PA-mobile 材质包

在「设置 → 外观 → 材质包」中试用[像素猫 · 奶油汽水](../assets/packs/pixel-cat.zip)，或导入自己的 ZIP。预览中的消息、审批和任务都是示例。可切换浅色、深色、离线，试听声音。返回取消，确认后才保存并应用。已安装版本可离线切换、导出和删除。删除正在使用的版本会恢复默认。个人主题色和声音选择优先，在「外观」及「声音」中可选「跟随材质包」。

## 最小包

把下面两个 UTF-8 文件放在 ZIP 根目录。可以先只配置颜色和圆角。打包时选择目录里的文件，避免多包一层目录或带上系统隐藏文件。

**manifest.json**

```json
{"format":2,"id":"apricot","version":"1.0.0","name":"杏色","author":"Studio"}
```

**theme.json**

```json
{
  "colors": {"accent":"#aa4025","bg":"#fff1de"},
  "components": {"card":{"radius":10}},
  "dark": {"colors":{"accent":"#ffb58b","bg":"#241a19"}}
}
```

清单可增加 `"preview":"preview.png"`。同一作品重复安装将得到独立版本。文件路径从 ZIP 根目录开始，使用正斜线。明暗变体 `light` 和 `dark` 逐字段覆盖通用配置，省略的值沿用通用或内置样式。

## 主题字段

| 字段 | 可用值与单位 |
| --- | --- |
| colors | accent、ink、text2、muted、bg、card、fill、sheet、divider，使用 #RRGGBB |
| typography.family | 本地 TTF / OTF 文件，保留中文和系统字体回退。请确认字体许可允许分发。 |
| backgrounds | home、dashboard、settings、default。每项包含 image 和可选的 opacity，范围 0–1。 |
| components | card、bubble.agent、bubble.user、button.primary、input、avatar。可设置 texture、slice、radius 和 color。头像使用透明装饰层。 |
| icons | send、add、voice、board、settings 对应的静态 PNG。桌面启动图标仍由系统单独管理。 |
| sounds | message、call、gentle 对应的 WAV。message 用于有声提醒，静默通知不播放。系统权限、通道、静音和来电策略优先。iOS 的系统来电铃声由 CallKit 管理。 |
| animations.thinking | 动画 JSON 的相对路径。使用下面的帧列表，开启减少动态效果时停止轮播。 |

对话气泡的九宫格示例如下。

```json
{"bubble.agent":{"texture":"textures/bubble.png","slice":[9,9,9,9],"radius":10}}
```

将上面的对象放在 `components` 下。slice 的顺序为左、上、右、下，分别表示保留的原图像素。宽度必须大于左右之和，高度必须大于上下之和。容器放不下四角时使用内置表面。圆角单位为逻辑像素，范围 0–80。建议在短消息、长消息和窄屏上分别查看。

**animations/thinking.json**

```json
{"frames":["animations/0.png","animations/1.png","animations/2.png"],"frameMs":225}
```

## 资源限制和恢复

- v2 使用普通 ZIP，支持储存和 Deflate。最多 128 个条目，压缩后最多 16 MiB，解压总计最多 32 MiB。拒绝目录越界、重复路径、符号链接、加密条目和可执行文件。
- 单个 JSON 最大 64 KiB。图片使用静态 PNG，单张最大 2048 × 2048，引用的图片合计最多 12 × 1024² 像素。单张图片或字体不超过 8 MiB。
- 音效使用 16 位 PCM WAV，单声道或双声道，8–48 kHz，每段最多 10 秒和 2 MiB。动画支持 1–24 张最大 512 × 512 的 PNG，每帧 60–2000 毫秒。首版的图标和动画均使用位图。
- v1 的 manifest.json 使用 version 数字 1 和 name，配一张 texture.png，ZIP 上限 2 MiB。首次升级从已有本地纹理迁移，保留对话背景浅色 14%、深色 8%、离线隐藏的规则。
- 预览前检查素材。安装目录相互独立，包索引、当前版本和提示音引用在同一笔事务中提交。启动时清理未完成的导入。当前版本损坏时尝试上一个版本，再回退默认。材质包和个人外观选择留在手机上，解除配对时保留。
- 布局、审批动作、消息内容、权限和后台任务由 PA 控制。导出的 ZIP 只含包文件，请勿在素材中夹带个人信息。
