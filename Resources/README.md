# 品牌资源

Pointo 构建时从 [UI/PointoIcons](../UI/PointoIcons) 直接复制以下原稿，任一缺失会停止构建。

| 用途 | 资源 | 显示方式 |
| --- | --- | --- |
| macOS 应用、关于 | Pointo-Mist-v2.icns | 由 Info.plist 的 CFBundleIconFile 指定 |
| 菜单栏 | PointoV2Template.svg | 22 × 18 pt，保留原始宽高比，AppKit 模板图像自动适配深浅色 |

如需单独覆盖「关于」图标，可在 Resources 放入 Logo.pdf 或 Logo.png。更换资源后运行项目根目录的 `./build.sh --release`，退出并重新启动 Pointo。

## 工具栏

主工具栏的 19 个动作和二级工具栏图标使用 [Hugeicons Free 1.2.37](Hugeicons/README.md)（MIT），随应用打包为本地 SVG 模板图像。工具组固定显示主图标，二级线条、箭头和直角矩形使用独立资源。固定的快捷指令沿用用户所选的原生图标或名称缩写。
