<div align="center">
  <img src="UI/PointoIcons/Pointo-Mist-v2.png" width="96" alt="Pointo">
  <h1>Pointo</h1>
  <p><strong>不重造 macOS 已有的截图，只补齐它缺少的标注。</strong></p>
  <p>macOS 自带的截图已经很好用，但截图之后的标注需求，不该逼你常驻一个完整的截图软件。<br>Pointo 不重造截图、OCR 和翻译能力，它只是一个常驻菜单栏的轻量标注工具。</p>
  <p>macOS 14+ · Apple Silicon 与 Intel · Swift 原生菜单栏应用 · DMG 约 5 MiB</p>
  <p><a href="https://github.com/hooweiwei/Pointo/releases/latest">下载安装包</a> · <a href="#为什么做-pointo">为什么做 Pointo</a> · <a href="#轻量不是少做功能">轻量实测</a></p>
</div>

## 为什么做 Pointo

我原本只用 macOS 自带的截图快捷键，但在截完图后需要标注时，实在不方便。我试用过很多优秀的截图软件，但最后都因为太「重」放弃了——我其实只想给 macOS 截图补上一个箭头而已。

为了这个需求，再常驻一整套截图、OCR、翻译和云同步工具，不值得。macOS 已经把截图、取字和翻译做得很好，Pointo 选择站在这些原生能力之上，只补标注这一层：

- **截图，继续交给 macOS**　可以沿用系统截图截到剪贴板；从 Pointo 直接框选时，调用系统 ScreenCaptureKit。
- **取字与翻译，继续交给 macOS**　OCR 使用本机 Apple Vision，翻译使用系统 Translation。不内置识别与翻译引擎，也不需要配置 API 密钥。
- **Pointo 只补标注这一层**　核心只负责把截图后的标注、复制和粘贴做顺手。应用使用 Swift、AppKit 和 SwiftUI，无需 Electron 或第三方运行库。
- **不主动打扰**　平时安静地留在菜单栏，**不监听剪贴板，不扫描截图目录**。其他应用和自动化脚本截图时，Pointo 不会弹出来。

## 从截图到完成标注

<p align="center"><img src="Docs/toolbar.png" width="699" alt="Pointo 深色浮动工具栏，箭头与联动编号同时开启"></p>
<p align="center"><sub>需要标注时，工具栏贴着图片出现；完成后收起。</sub></p>

1. **获得截图。** 用 macOS 自带截图截到剪贴板，或者从 Pointo 菜单栏直接框选。
2. **在图上把事情说清楚。** 画箭头、圈重点、打上 ① ② ③，需要时再加上文字和隐私遮挡。
3. **按回车，粘贴。** 拷贝成功后窗口自动关闭；按 **⌘C** 拷贝则保留窗口，方便继续调整。

## 标注是核心，不是附属功能

| 你想做的事 | 怎么做 |
| --- | --- |
| 把问题指出来 | 手绘、箭头、线条、矩形、圆角矩形、椭圆和文字。开启「联动编号」后，每次绘制都在起点自动编号。可指定起点、重新编号。 |
| 调整标注 | 按 V 后拖动空白处移动窗口，按住 Shift 多选。双击编辑文字，拖动文本框左右节点调宽。删除、清空均可撤销。 |
| 核对设计 | 荧光笔标重点，放大镜突出局部，标尺读出原图像素距离。取色后切换 HEX、RGB、HSL、CMYK，点击数值即可拷贝。 |
| 隐去内容 | 点「一键隐私遮挡」，在本机找出人脸、条码、邮箱和长号码，生成可编辑的实色遮挡。可能有遗漏，请核对图片和文件名。也可手动模糊或打马赛克。 |
| 裁剪和导出 | 拖动八个节点裁剪，双击边框恢复范围。拖出尺寸标签，即可把标注图存到 Finder。 |

在画布上按 **回车** 或点击拷贝按钮，拷贝成功后窗口自动关闭。**⌘C** 拷贝后保留窗口，**⌘S** 按裁剪范围另存原分辨率 PNG，**Esc** 取消或关闭。默认文件名形如 `Screenshot_20260628_143025.png`，可在「标注与保存」中[自定义命名模板](Docs/capture-workflow.md#文件命名)，粘贴时是否保留文件名取决于目标应用。

## OCR 和翻译，还是交给 macOS

**先识别，再翻译。** 点击「识别文字」后，可以选中其中一小段拷贝或翻译；没有选区时使用全文。直接点「翻译」也会先识别图片。识别基于当前带标注的合成图，修改标注后原有结果会失效。

| 功能 | 系统要求与处理方式 |
| --- | --- |
| 文字识别（OCR） | macOS 14.0 起，调用 [Apple Vision](https://developer.apple.com/documentation/vision/recognizing-text-in-images) 的 `VNRecognizeTextRequest`。在本机处理，可离线使用。在「设置 → 识别与翻译」中可选自动检测、简体中文优先或英语优先。 |
| 翻译浮层 | macOS 14.4 起，使用系统 Translation 框架的 `translationPresentation`。Pointo 只把选中文字或识别全文交给系统翻译，语言组合取决于 macOS 支持情况。 |
| macOS 14.0–14.3 | 可正常 OCR。选中识别结果后右键，若系统菜单提供「翻译」即可使用。此版本没有应用内翻译浮层。 |

OCR 与翻译均无需配置 API 密钥。**系统翻译可能把文字发送到 Apple 服务器。** 如需离线翻译，请在「系统设置 → 通用 → 语言与地区 → 翻译语言」下载源语言和目标语言，并启用「设备端模式」。详见 [Apple 的 Mac 翻译说明](https://support.apple.com/zh-cn/guide/mac-help/mchldd8b3c15/mac)。

## 需要时，再多走一步

- **滚动长截图**　单击吸附窗口或拖动框选正文，可以手动滚动，也可以自动滚动。[查看操作与长度限制](Docs/capture-workflow.md#滚动长截图)
- **连续截图与标注**　框选一次，翻页后按快捷键，就能把同一位置连续保存为 PNG。使用时间、应用和窗口标题自动命名，详见[连续截图与标注指南](Docs/capture-workflow.md)。
- **固定对照**　点「固定剪切板图片」，让参考图浮在其他窗口上方，适合边改稿边对照。
- **交给快捷指令**　在「管理快捷指令」添加系统指令，最多固定三个。运行时传入带标注的 PNG，可接入自己的归档、转换等流程。

## 轻量，不是少做功能

轻量不是把功能删到只剩几个按钮，而是不把 macOS 已经具备的能力再带一份。

| 项目 | 实测结果 |
| --- | --- |
| DMG 安装包 | arm64 约 5.1 MiB，x86_64 约 5.2 MiB |
| 只驻留菜单栏 | 内存足迹 13–14 MB |
| 菜单栏待机 CPU | 60 秒内累计 CPU 时间增加约 0.01 秒 |

1.4.8 起，设置与编辑器共用按需启动的界面进程。关闭最后一个窗口且没有贴图或运行中的快捷指令后，约 5 秒退出界面进程。连续截图会复用该进程。[查看关窗后的内存实测](Docs/process-isolation.md)

驻留测试使用 Apple M5、16 GB、macOS 27.3.1 和 1.4.6 arm64 发布包副本，关闭自动检查更新，未打开编辑或设置窗口，连续采样 60 秒。使用后的占用通常更高。历史版本 1.4.3 依次浏览六页设置三轮，关窗约 29 秒后的内存足迹为 38.83 MiB。完整测量条件、历史基准与复测方法见[性能实测](Docs/performance.md)。

## 安装与第一张图

| Mac 机型 | Pointo 1.4.9（Build 17） | 备用下载 |
| --- | --- | --- |
| Apple Silicon，M 系列 | [下载 arm64 DMG](https://github.com/hooweiwei/Pointo/releases/download/v1.4.9/Pointo-1.4.9-macOS-arm64.dmg)（5.1 MiB） | [下载 arm64 ZIP](https://github.com/hooweiwei/Pointo/releases/download/v1.4.9/Pointo-1.4.9-macOS-arm64.zip)（2.2 MiB） |
| Intel | [下载 x86_64 DMG](https://github.com/hooweiwei/Pointo/releases/download/v1.4.9/Pointo-1.4.9-macOS-x86_64.dmg)（5.2 MiB） | [下载 x86_64 ZIP](https://github.com/hooweiwei/Pointo/releases/download/v1.4.9/Pointo-1.4.9-macOS-x86_64.zip)（2.3 MiB） |

在  →「关于本机」查看芯片型号。请先退出旧版。打开 DMG，将 Pointo 拖入 Applications（应用程序），推出安装盘，再从「应用程序」打开。**不要直接在 DMG 中运行。** 下载 ZIP 时，解压后同样将 Pointo 拖入「应用程序」。

### 首次打开时遇到拦截

本版使用临时签名（ad-hoc），尚未使用 Developer ID 签名或经 Apple 公证。网页下载的文件可能带有隔离标记。若提示「无法验证开发者」或「Pointo.app 已损坏，无法打开。您应该将它移到废纸篓」，请点「取消」或关闭弹窗，不要点「移到废纸篓」。

这类提示可能由签名限制引起。请确认文件来自 [Pointo 正式发布页](https://github.com/hooweiwei/Pointo/releases/tag/v1.4.9)，并核对同名 `.sha256` 文件。若校验不符或系统明确提示恶意软件，请停止安装。也可以[从源码构建](#从源码构建)。

**方法一　通过系统设置打开（推荐）**

打开「系统设置 → 隐私与安全性」，向下滚动至「安全性」，找到被拦截的 Pointo，点「仍要打开」，输入密码或使用 Touch ID 验证，再点「打开」。参见 [Apple 关于安全打开 App 的说明](https://support.apple.com/zh-cn/102445)。

**方法二　使用终端（没有「仍要打开」或仍被拦截时）**

确认来源和校验值后，双击安装盘里的「打开指南.html」，点「复制命令」。已推出安装盘时可重新打开 DMG。使用 ZIP 或浏览器限制复制时，也可手动选中下方整行并按 ⌘C。

此命令会移除已安装的 Pointo 的隔离标记，跳过该副本的隔离检查，不改变 SIP 或全局 Gatekeeper 设置。

```sh
xattr -dr com.apple.quarantine /Applications/Pointo.app
```

1. 按 ⌘ 空格，输入「终端」，按回车打开。
2. 按 ⌘V 粘贴，核对命令后按回车。
3. 若无报错，从「应用程序」重新打开 Pointo。若提示权限不足，请联系 Mac 管理员。

### 开始使用

Pointo 常驻菜单栏，隐藏图标后重新打开应用即可进入设置。升级或混用多个副本可能需要重新授权。

**任选一种方式开始。**

- **沿用系统截图**　按 ⌃⇧⌘4 将选区截到剪贴板，点菜单栏的「标注剪切板图片」。也可以用「标注访达图片」编辑本地文件。这两种方式都不需要给 Pointo 录屏权限。
- **直接截图**　点击「自定义截图」，首次按提示允许屏幕录制。单击高亮窗口，或拖动框选。空格切换窗口吸附，Esc 取消。菜单栏还支持全屏和延迟截图。全新安装不占用全局热键，可在「设置 → 快捷键」绑定。

## 权限与文件

- **录屏**　从 Pointo 主动截图时使用 ScreenCaptureKit，需要屏幕录制权限。若开关已开启仍反复提示，请先退出所有副本，确认从「应用程序」启动。若仍无法截图，在 Pointo「设置 → 通用设置 → 屏幕录制权限」点击「重新授权…」。确认后只重置当前用户对 Pointo 的录屏授权，请按 macOS 提示重新允许，必要时重启 Pointo。若重置失败，可在「隐私与安全 → 录屏与系统录音」移除旧记录，重新添加安装的 Pointo。
- **自动滚动**　可能需要在「隐私与安全性 → 辅助功能」允许 Pointo 模拟滚动。手动滚动无需此权限。暂停自动滚动后仍会采集选区，点击完成或取消结束。
- **快捷指令**　读取原生图标可能请求自动化权限。首次运行每条指令前会确认，后续点选即可执行。请检查指令自身是否联网或修改文件。
- **临时文件**　为支持带文件名粘贴和拖出图片，拷贝或拖出时会在系统临时目录的 `Pointo-<uid>/Clipboard` 暂存 PNG。快捷指令的输入文件放在 `Runs` 下，运行结束后尝试删除。应用启动时尝试清理这两个目录内超过 24 小时的临时子目录。
- **登录启动**　如果系统拒绝自动注册，可在「系统设置 → 通用 → 登录项与扩展」手动添加已安装的应用。
- **重新编辑**　「允许恢复上次截图」默认关闭。开启后保留最近一次编辑输出的原图和标注，10 分钟后释放。可继续标注的贴图单独保留原图直到关闭。原图可能包含遮挡前的内容。
- **检查更新**　在「设置 → 通用设置」选择「检查更新…」。可选的每日检查只提醒，不自动下载。
  - 从 1.4.8 起，「重启并更新」会下载匹配芯片的 ZIP，校验大小、SHA-256、应用标识、版本、架构和代码签名。点击「重启并更新」即可替换并启动新版。请从系统或个人「应用程序」文件夹运行 Pointo.app。若系统禁止替换，请从发布页手动安装。临时签名仍可能需要重新确认录屏权限。
  - 应用内下载的 ZIP 位于当前用户的临时目录。取消更新、正常退出或安装完成时会清理。异常中断留下的临时文件会在后续启动时清理（保留至少 24 小时）。启动失败时尝试恢复旧版。
  - 1.4.4 至 1.4.7 会将 DMG 保存到「下载」并打开安装盘，仍需退出并手动拖入「应用程序」。旧版下载的 DMG 不会自动删除。1.4.3 及更早版本请从发布页手动下载。

## 从源码构建

开发前可查看[项目背景、代码入口与回归检查](Docs/README.md)。

需要 macOS、Swift 编译器和包含 Translation 框架的 macOS SDK。应用使用 AppKit 和 SwiftUI，无需安装第三方运行库。建议先退出已安装的 Pointo，避免两个副本争用全局快捷键。

```sh
./build.sh
open Pointo.app
Tests/run.sh
```

`./build.sh --split` 分别构建两种架构的 ZIP，`./build.sh --release` 额外生成通用版。构建 DMG 时，完成其中一项后再运行以下命令。Python 和 dmgbuild 仅用于制作安装盘。

```sh
python3 -m venv build/dmg-env
build/dmg-env/bin/python -m pip install dmgbuild==1.6.5
PATH="$PWD/build/dmg-env/bin:$PATH" ./Packaging/package.sh
```

## 致谢

由 **hooweiwei** 开发。浮动工具栏使用 [Hugeicons Free](Resources/Hugeicons/README.md) 和 Pointo 自有图标。应用还包含 [Tabler Icons](Resources/Tabler/LICENSE) 和 [Kubai Icons](Resources/Kubai/LICENSE) 资源。特别感谢 macshot 带来的交互灵感。

## 开源许可

Pointo 以 [GNU General Public License v3.0](LICENSE) 开源。你可以自由使用、修改和分发；分发修改后的版本时，需同样以 GPL-3.0 公开源代码并保留许可声明。
