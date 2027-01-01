# PianoPencilBanner — 小米焦点触控笔悬浮弹窗 HUD（Xiaomi Pad 8 Pro）

基于 [Cui-Tianfu/PencilBanner](https://github.com/Cui-Tianfu/PencilBanner)（MIT License）适配小米平板 8 Pro（`piano`, SM8750）与**小米焦点触控笔（Xiaomi Focus Pen 白/黑）**的原生 `arm64` macOS 悬浮磁吸/蓝牙电量弹窗。

## 核心特性

- **零第三方依赖**：纯 Swift（`AppKit` / `QuartzCore` / `SceneKit` / `Metal` / `IOKit`），可直接用 `swiftc` 编译。
- **内置小米笔 3D PBR 模型**：
  - `xiaomi_focus_pen_white`（默认）：小米焦点触控笔（白金版 — 温润哑光白笔身 + 香槟金阳极环与尾环 + `xiaomi` 标识）
  - `xiaomi_focus_pen_black`：小米焦点触控笔（曜石黑 — 哑光黑笔身 + 香槟金环 + `xiaomi` 标识）
  - `xiaomi_smart_pen_2`：小米灵感触控笔 2 代（极简白）
  - 也支持自定义 2D 透明底 PNG 或 3D `.usdz` / `.scn` / `.obj` 模型。
- **双模式数据源（当前 `v1.0.1-rc` 即可直接用！）**：
  1. **内核 `PianoPenCharger` IOKit 模式**（配合 `drivers/PianoPenCharger/`）：读取 `PianoPenCharger` 服务的 `PenCharger` 字典（`Attached`、`Mislocated`、`MislocatedCount`、`Charging`、`Full`、`PenSOC`），完整支持磁吸吸附动画、偏移倾斜警告、充电闪电与电量滚动。
  2. **蓝牙独立回退模式（免重编内核）**：当 `PianoPenCharger` kext 尚未加载时，自动监听 macOS 蓝牙配件电量服务（`IOPSCopyPowerSourcesByType(4)`），识别已配对的 `Xiaomi Focus Pen` / `Xiaomi Smart Pen` / `小米焦点触控笔` / `M80p`，连接或充电状态变化时自动弹出 3D 液态玻璃弹窗并显示实时电量。

## 在小米平板 8 Pro（macOS）或 Mac 上构建与安装

```bash
cd tooling/userland/piano-pencil-banner
make build
# 立即预览小米焦点触控笔（白金版）弹窗：
./build/PianoPencilBanner.app/Contents/MacOS/PianoPencilBanner --demo --once
# 切换曜石黑并预览：
./build/PianoPencilBanner.app/Contents/MacOS/PianoPencilBanner --set stylusModel xiaomi_focus_pen_black --demo --once
# 安装到 /Applications 并注册登录自启：
make install
```

常用调试命令：
```bash
# 查看当前 PianoPenCharger 与蓝牙手写笔状态
/Applications/PianoPencilBanner.app/Contents/MacOS/PianoPencilBanner --print-state
# 打开实时图形设置面板
/Applications/PianoPencilBanner.app/Contents/MacOS/PianoPencilBanner --settings
```

## 许可证与致谢

- 本目录用户态 UI 代码基于 [Cui-Tianfu/PencilBanner](https://github.com/Cui-Tianfu/PencilBanner)（MIT License，见本目录 [LICENSE](LICENSE)）修改适配。
- `Sources/WaveSpring.swift` 源自 [jtrivedi/Wave](https://github.com/jtrivedi/Wave)（MIT License）。
