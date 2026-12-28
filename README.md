<div align="center">
  <img src="UI/PointoIcons/Pointo-Mist-v2.png" width="96" alt="Pointo">
  <h1>Pointo</h1>
  <p><strong>截完图，圈出重点，按回车就能粘贴。</strong></p>
  <p>macOS 14+ · Apple Silicon 与 Intel · Swift 原生菜单栏应用</p>
  <p><a href="https://github.com/hooweiwei/Pointo/releases/latest">下载安装包</a> · <a href="#文字识别与翻译">文字识别与翻译</a> · <a href="#后台占用实测">后台占用实测</a></p>
</div>

截图发给同事时，最费口舌的往往是解释「看右上角第二行，按钮左边那段字」。用 Pointo 画一个箭头，按顺序打上 ① ② ③，按回车。回到聊天窗口，直接粘贴。

Pointo 是一款专注于**截图之后**的轻量标注工具。工具栏贴着图片出现，改完就收起。你可以沿用 macOS 自带截图，也可以从菜单栏直接框选。平时它安静地留在菜单栏，**不监听剪贴板，不扫描截图目录**。其他应用和自动化脚本截图时，Pointo 不会弹出来。

<p align="center"><img src="Docs/toolbar.png" width="554" alt="Pointo 深色浮动工具栏，箭头、颜色和线宽选项"></p>

## 安装与第一张图

| Mac 机型 | Pointo 1.0.1（Build 5） | 下载大小 |
| --- | --- | --- |
| Apple Silicon，M 系列 | [下载 arm64 DMG](https://github.com/hooweiwei/Pointo/releases/download/v1.0.1/Pointo-1.0.1-macOS-arm64.dmg) | 约 3.6 MiB |
| Intel | [下载 x86_64 DMG](https://github.com/hooweiwei/Pointo/releases/download/v1.0.1/Pointo-1.0.1-macOS-x86_64.dmg) | 约 3.7 MiB |

在  →「关于本机」查看芯片型号。打开 DMG，把 Pointo 拖进「应用程序」，推出安装盘，再从「应用程序」打开。Pointo 常驻菜单栏，隐藏图标后重新打开应用即可进入设置。

> **签名说明**　本版使用本地临时签名，尚未使用 Developer ID 签名或经 Apple 公证。macOS 可能阻止首次打开。请确认来源并核对发布页的 SHA-256 校验文件，也可以[从源码构建](#从源码构建)。升级或混用多个副本可能需要重新授权。

**任选一种方式开始。**

- **沿用系统截图**　按 ⌃⇧⌘4 将选区截到剪贴板，点菜单栏的「标注剪贴板图片」。也可以「打开图片…」编辑本地文件。这两种方式都不需要给 Pointo 录屏权限。
- **直接框选**　点击「截图并标注」，首次按提示允许屏幕录制。Pointo 使用 macOS ScreenCaptureKit 获取选区。全新安装不占用全局热键，可在「设置 → 快捷键」绑定。
- **固定对照**　点「固定剪贴板图片」，让参考图浮在其他窗口上方。适合边改稿边对照。

## 在一张图上把事情说清楚

| 场景 | 怎么用 |
| --- | --- |
| 反馈问题 | 手绘、箭头、线条、矩形、圆角矩形、椭圆和文字。连续编号可指定起点，也能重新编号。 |
| 调整标注 | 按 V 选中对象，拖动位置或端点，双击修改文字。删除、清空均可撤销。 |
| 核对设计 | 标尺读出原图像素距离。取色后切换 HEX、RGB、HSL、CMYK，点击数值即可拷贝。 |
| 隐去内容 | 可局部模糊。敏感文字请用不透明实心矩形完整遮盖，导出前检查结果。 |
| 交给快捷指令 | 在「管理快捷指令」添加系统指令，最多固定三个。运行时传入带标注的 PNG，可接入自己的归档、转换等流程。 |

在画布上按 **回车** 或点击拷贝按钮，拷贝成功后自动关闭。**⌘C** 拷贝后保留窗口，**⌘S** 另存原像素尺寸的 PNG，**Esc** 取消或关闭。默认文件名形如 `Screenshot 2026-12-27 at 21.30.00.png`，粘贴时是否保留文件名取决于目标应用。

## 文字识别与翻译

**先识别，再翻译。** 点击「识别文字」可以选中一小段拷贝或翻译。没有选区时使用全文。直接点「翻译」也会先识别图片。识别基于当前带标注的合成图，修改标注后旧结果失效。

| 功能 | 系统要求与处理方式 |
| --- | --- |
| OCR 文字识别 | macOS 14.0 起，调用 [Apple Vision](https://developer.apple.com/documentation/vision/recognizing-text-in-images) 的 `VNRecognizeTextRequest`。在本机处理，可离线使用。当前优先简体中文和英语，开启自动语言检测。 |
| 内置翻译浮层 | macOS 14.4 起，使用系统 Translation 框架的 `translationPresentation`。Pointo 只把选中文字或识别全文交给系统翻译，语言组合取决于 macOS 支持情况。 |
| macOS 14.0–14.3 | 可正常 OCR。选中识别结果后右键，若系统菜单提供「翻译」即可使用。此版本没有应用内翻译浮层。 |

两项功能均无需配置 API 密钥。**系统翻译可能把文字发送到 Apple 服务器。** 如需离线使用，请在「系统设置 → 通用 → 语言与地区 → 翻译语言」下载源语言和目标语言，并启用「设备端模式」。详见 [Apple 的 Mac 翻译说明](https://support.apple.com/zh-cn/guide/mac-help/mchldd8b3c15/mac)。

## 后台占用实测

**只驻留菜单栏时，内存足迹约 13 MB，平均 CPU 约占单核的 0.02%。** 在 Apple M5、16 GB、macOS 27.3.1 上，使用 1.0.1 的 arm64 发布包副本，更换测试用应用标识和可执行文件名后重新临时签名。冷启动后未打开窗口，连续测量 60 秒。每 5 秒读取一次，13 次 `footprint` 均为 13 MB，`ps` 累计 CPU 时间增加约 0.01 秒。可用[采样脚本](Docs/measure.sh)复测。

### 一张 4K 图片需要多少内存？

下面两版使用相同的[基准程序](Tests/Benchmark.swift)分别编译。每个场景启动独立进程，打开一张 3840 × 2160 的合成图，完成操作后复制 PNG 到专用剪贴板并关闭。表中为主进程物理内存足迹，单位 MiB。

| 场景 | 1.0.0 峰值 | 1.0.1 峰值 | 1.0.1 关窗约 5 秒后 |
| --- | ---: | ---: | ---: |
| 画箭头 | 170.22 | 148.31 | 25.70 |
| 画箭头后取色 | 170.81 | 148.88 | 26.11 |
| 在三块 600 × 200 区域分别使用弱、中、强模糊 | 657.70 | 199.17 | 38.05 |

局部模糊的峰值降低约 **70%**。Pointo 现在只处理标记区域及其周围用于计算模糊的像素，模糊结果缓存上限为 8 MiB。已标注图片取色时只合成鼠标附近最多 128 × 128 像素的区域。

连续测试中，第 1 次和第 101 次画箭头、复制并关窗约 2 秒后，1.0.1 分别占用 25.80 和 30.66 MiB，增加 4.86 MiB。整轮峰值为 153.22 MiB。模糊和连续操作后，内存可能超过 30 MiB。另一次局部模糊复测中，关窗约 5 秒时为 38.44 MiB，约 40 秒时降至 30.31 MiB。

这些是单机样本，受屏幕尺寸、缩放和图片内容影响。基准程序调用真实编辑窗口和导出逻辑，使用独立偏好设置和临时目录，未采集屏幕。结果不含系统服务、OCR、翻译和快捷指令的开销。冷启动、使用后待机和峰值分别测量，不能直接横比。

```sh
Tests/benchmark.sh normal picker blur repeat
```

## 权限与文件

- **录屏**　只在主动框选时需要。若开关已开启仍反复提示，请先退出所有副本，确认从「应用程序」启动。必要时在「隐私与安全 → 录屏与系统录音」移除旧记录，重新添加安装的 Pointo。
- **快捷指令**　读取原生图标可能请求自动化权限。首次运行每条指令前会确认，后续点选即可执行。请检查指令自身是否联网或修改文件。
- **临时文件**　为支持带文件名粘贴，拷贝时会在系统临时目录的 `Pointo-<uid>/Clipboard` 暂存 PNG。快捷指令输入放在 `Runs` 下，运行结束后尝试删除。应用启动时尝试清理这两个目录内超过 24 小时的临时子目录。
- **登录启动**　如果系统拒绝自动注册，可在「系统设置 → 通用 → 登录项与扩展」手动添加已安装的应用。本版未配置在线更新源，请从 GitHub Releases 获取更新。

## 从源码构建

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

由 **weiwei** 开发。浮动工具栏使用 [Tabler Icons](Resources/Tabler/LICENSE) 和 [Kubai Icons](Resources/Kubai/LICENSE) 的 SVG 图标。感谢 macshot 带来的交互灵感。
