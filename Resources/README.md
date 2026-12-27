# 品牌资源

Pointo 1.0.0 构建时从 [UI/PointoIcons](../UI/PointoIcons) 直接复制以下原稿，任一缺失会停止构建。

| 用途 | 资源 | 显示方式 |
| --- | --- | --- |
| macOS 应用、关于 | Pointo-Mist-v2.icns | 由 Info.plist 的 CFBundleIconFile 指定 |
| 菜单栏 | PointoV2Template.svg | 22 × 18 pt，保留原始宽高比，AppKit 模板图像自动适配深浅色 |

如需单独覆盖「关于」图标，可在 Resources 放入 Logo.pdf 或 Logo.png。更换资源后运行项目根目录的 `./build.sh --release`，退出并重新启动 Pointo。
