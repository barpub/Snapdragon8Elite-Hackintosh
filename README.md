<p align="center">
  <img src="docs/assets/header.webp" alt="Snapdragon8Elite-Hackintosh" width="100%">
</p>

<h1 align="center">Snapdragon8Elite-Hackintosh</h1>

<p align="center">
  <b>v1.0.1-rc · 升级自愈与全系视频硬解</b><br>
  <b>我们主宰比赛。</b> 在小米平板 8 Pro 上直启裸金属原生 macOS 27.3（26C5035r）<br>
  SM8750 · 8 核 Oryon · 144 Hz TurnipMetal · 纯 Linux 一键图形安装器
</p>

<p align="center">
  <a href="https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest"><img src="https://img.shields.io/badge/Download-v1.0.1--rc-0f766e?style=flat-square" alt="Download v1.0.1-rc"></a>
  <img src="https://img.shields.io/badge/SoC-SM8750%20Snapdragon%208%20Elite-111827?style=flat-square" alt="SM8750">
  <img src="https://img.shields.io/badge/GPU-144%20Hz%20TurnipMetal-b45309?style=flat-square" alt="144 Hz TurnipMetal">
  <img src="https://img.shields.io/badge/macOS-27.3%20(26C5035r)-1f2937?style=flat-square" alt="macOS 27.3">
  <img src="https://img.shields.io/badge/License-MIT-374151?style=flat-square" alt="MIT License">
</p>

<p align="center">
  <b>简体中文</b> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest"><b>立即下载</b></a> ·
  <a href="docs/zh-CN/restore-android.md">恢复原厂安卓（免 9008）</a> ·
  <a href="docs/zh-CN/troubleshooting.md">故障排查</a> ·
  <a href="docs/zh-CN/benchmarks.md">跑分参考</a> ·
  <a href="docs/">开发者文档</a>
</p>

> [!CAUTION]
> **强制前置版本要求：当前仅支持澎湃 OS `OS4.0.5.0.XPYCNXM`（HyperOS 4.0.5），其他任何系统版本均不支持！** 未升级或降级至 `OS4.0.5.0.XPYCNXM` 前请勿安装或刷入，否则可能导致无法启动或异常。

> [!IMPORTANT]
> 公开主仓代码分支当前冻结接收 PR；主线原生零转译（Native Metal V2）暂且搁置，仍在积极开发中。

---

## 我们主宰比赛

> [!IMPORTANT]
> **安装前置要求**：安装前必须先恢复原厂安卓（HyperOS）系统并保持**原厂单一分区结构**。如果平板此前安装过其他项目（改动过分区表，或残留其他项目的分区/引导），直接安装会失败；请先刷回官方原厂系统恢复单一分区（参见 [恢复原厂安卓教程](docs/zh-CN/restore-android.md)），再使用本项目一键安装。

> **你只需要做一件事：`fastboot boot piano-installer.img`。**
> 剩下的——无损拖滑块分区、连 Wi-Fi、下包校验、修补灵动岛/摄像头/快充/指纹、写 UEFI 引导、重启直进 144 Hz macOS 桌面——平板自己全自动搞定。

```bash
fastboot boot piano-installer.img
```

1. 前往 [**GitHub Releases**](https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest) 下载 **`piano-installer.img`**。
2. 将平板重启至 Fastboot 模式并连接电脑，运行上面这一行命令。
3. 在平板图形界面里**拖动滑块分配容量、连上 Wi-Fi、点击开始**——全程触控或磁吸键盘操作，无需电脑再插手，完成后自动重启直进 **144 Hz macOS 27.3 桌面**。

> [!TIP]
> 研究者与开发者如需查看手工构建、源码结构、可复现清单及历史版本（上一公开标签 `v0.7.6.1`）资料，请参阅 [`docs/`](docs/) 与 [纯 Linux 构建文档](docs/zh-CN/build-and-install.md)；想无损退回原厂单安卓分区见 [恢复原厂安卓教程](docs/zh-CN/restore-android.md)。

> [!WARNING]
> 本项目仍属实验性社区开源项目，一切按现状提供，与 Apple、高通、小米无任何官方关系。刷机与分区存在数据丢失风险，请提前备份重要数据。本仓库不含任何 Apple 系统文件、私钥或高通/小米专有固件。

---

## 为什么是 Spinning Earth

| 开箱即用一键安装 | 满血原生体验 | 安全双系统与在线升级 |
| --- | --- | --- |
| 纯 Linux 图形安装器，支持触控与磁吸键盘、无损动态容量滑块、Ed25519 强校验与国内镜像自动加速 | 裸金属原生 macOS 27.3（非虚拟机、非云电脑），144 Hz TurnipMetal、原生灵动岛、前后摄像头、面容与侧边指纹、67W 快充 | 60 FPS Silk2 UEFI 引导菜单、2 次失败自动回滚 BootGuard、一键切回原厂 HyperOS、脱离电脑线上 OTA 升级 |

---

## 硬件支持与待办

| 子系统 / 功能 | 状态 | 说明 |
| --- | :---: | --- |
| **系统** · 裸金属原生 macOS 27.3 | ✅ | 直接运行于 SM8750 硬件（非虚拟机、非云电脑），原生 APFS 持久化系统盘 |
| **机型** · 全规格小米平板 8 Pro | ✅ | 全面兼容 256 / 512 / 1024 GB 存储与 8 / 12 / 16 / 24 GB 内存自动识别 |
| **安装器** · 纯 Linux 一键图形安装器 | ✅ | 触控 + 磁吸键盘、无损动态容量滑块、Ed25519 强校验、60 FPS Silk2 UEFI、2 次失败自动回滚 BootGuard、脱离电脑线上 OTA |
| **引导** · 无损双系统切换 | ✅ | macOS / HyperOS 一键无缝切回原厂安卓，完整保留原厂引导校验结构 |
| **GPU** · 144 Hz TurnipMetal | ✅ | 满血 GPU 加速，支持 120 / 144 Hz 高刷、原生 HiDPI 缩放、夜览与自动亮度 |
| **桌面** · 原生灵动岛 | ✅ | 按需显示，不再常驻黑药丸 |
| **影像** · 前后原生摄像头（CMIO） | ✅ | 前后双摄 1080p30 + 后置自动对焦，安装器自动完成配置，系统应用即开即用 |
| **生物识别** · Face ID 面容解锁 | ✅ | 默认预装 [RecognizeMe-piano](https://github.com/mccding/RecognizeMe-piano)（GPL-3.0 开源）+ 独立 Face ID 灵动岛动效；首次授权并录入即可刷脸解锁，桌面附一键卸载脚本 |
| **生物识别** · 侧边指纹 Touch ID | ✅ | 侧边电源键指纹解锁（锁屏解锁、`sudo` 验证），安装期从本机自动提取部署 |
| **电源** · 67W 小米 MiPPS 快充 | ✅ | 安装期自动提取并启用 MiPPS / PPS 快充协议，支持 80% 充电上限 |
| **电源** · 息屏深度睡眠 | ✅ | 硬件睡眠、冷唤醒与深睡功耗控制 |
| **网络** · Wi-Fi 7（WCN7860） | ✅ | 固定 `en0`，支持开机自动连接与断线重连 |
| **无线** · 蓝牙 & AirDrop | ✅ | 蓝牙键鼠、蓝牙音频、手机配对及隔空投送 / 接力 |
| **音频** · 四扬声器 / 麦克风 | ✅ | 原厂杜比音效四扬声器外放与内置麦克风 |
| **输入** · 触控 / 键盘触控板 / 物理按键 | ✅ | 原生多指触控、磁吸键盘与触控板、电源键与音量加减键开箱即用 |
| **媒体** · 视频硬件编解码 | ✅ | H.264 / HEVC / VP9 / AV1 硬件解码与 H.264 / HEVC 硬件编码，浏览器原生 WebGL 2 / WebGPU |
| **NPU / ANE** · Hexagon V79 | ✅ | 支持实况文本、照片抠图（拷贝对象） |
| **存储** · UFS 4.0 / APFS | ✅ | 原生高速读写与动态容量扩展 |
| **外设** · USB-C 10 Gbps / OTG | ✅ | 高速外接存储与常规 USB 外设 |
| **监控** · `PianoStatus` | ✅ | 状态栏实时显示快充协议、整机功耗与系统状态 |
| **显示** · 外接显示器（USB-C DP） | ⏳ | 驱动已就绪，待真机验收 |
| **输入** · 自动旋转 | 🔧 | 传感器数据已通，持续调优中 |
| **影像** · FaceTime | ⏳ | 待真机验证 |

✅ 已在实机验证 · 🔧 调试中 · ⏳ 待验证

---

## 许可证与致谢

本项目原创代码以 [MIT 许可证](LICENSE) 发布，逐文件 `SPDX-License-Identifier`（如 `BSD-2-Clause-Patent` / `GPL-2.0-or-later`）优先于根目录 [LICENSE](LICENSE)，第三方代码说明见 [NOTICE](NOTICE)。完整上游参考索引见 [`refs/INDEX.md`](refs/INDEX.md)；反馈与问题请提交至 [GitHub Issues](https://github.com/mccding/Snapdragon8Elite-Hackintosh/issues)。

| 领域 | 致谢项目 |
| --- | --- |
| **内核、引导与工具链** | [apple-oss-distributions/xnu](https://github.com/apple-oss-distributions/xnu) · [Droid-VM/macOS-DroidVM](https://github.com/Droid-VM/macOS-DroidVM) · [Project-Silicium/Mu-Silicium](https://github.com/Project-Silicium/Mu-Silicium) · [UniXNU](https://github.com/UniXNU/UniXNU) · [AFK-surf/xnulinux](https://github.com/AFK-surf/xnulinux) · [mccding/UniXNU-sheng](https://github.com/mccding/UniXNU-sheng) · [torvalds/linux](https://github.com/torvalds/linux) |
| **GPU 与 Metal 管线** | [gdsjzh/SnapMetal](https://github.com/gdsjzh/SnapMetal) · [mesa/mesa](https://gitlab.freedesktop.org/mesa/mesa) · [Snapintosh/air2ir3](https://github.com/Snapintosh/air2ir3) · [Snapintosh/SnapAdreno](https://github.com/Snapintosh/SnapAdreno) · [ry-diffusion/Crimson](https://github.com/ry-diffusion/Crimson) |
| **设备与无线/生态驱动** | [lenzhang/UniXNU-xiaomipad8pro](https://github.com/lenzhang/UniXNU-xiaomipad8pro)（早期设备驱动基线） · [counhopig/xiaomipad-8pro-macos-linux](https://github.com/counhopig/xiaomipad-8pro-macos-linux)（相机 ISP） · [yzddmr6/onepluspad-2pro-macos](https://github.com/yzddmr6/onepluspad-2pro-macos) · [IssacL04/UniXNU-sm8750-common](https://github.com/IssacL04/UniXNU-sm8750-common) · [yzddmr6/xiaomipad-8pro-mainline](https://github.com/yzddmr6/xiaomipad-8pro-mainline) · [u0er/Unixnu-WCN7860-WiFiDriver](https://github.com/u0er/Unixnu-WCN7860-WiFiDriver) · [zheznanohana/nekodrop](https://github.com/zheznanohana/nekodrop) · [slwyts/Project-SunUEFI](https://github.com/slwyts/Project-SunUEFI) |
| **社区贡献与面容 ID** | [sqlsec/Snapdragon-Hackintosh](https://github.com/sqlsec/Snapdragon-Hackintosh) · [mccding/RecognizeMe-piano](https://github.com/mccding/RecognizeMe-piano)（GPL-3.0） |

## 支持与赞赏

如果这个项目对你有帮助，欢迎请作者喝杯咖啡：

<p align="center">
  <img src="docs/assets/wechat-donate.png" width="200" alt="微信赞赏"><br>
  微信赞赏
</p>

### 赞助 Token 致谢名单

排名不分先后，感谢每一位赞助支持本项目开发与 AI Token 算力的朋友！（共 38 位）

<p align="center">
  <code>陀螺</code> · <code>wosdkdhbwjs</code> · <code>Elwis.</code> · <code>Zzzz丶</code> · <code>liuxiaoming</code> · <code>interP</code> · <code>汐シャドー°（wx哪鹕不鹈鹈哪鹕）</code> · <code>兴起</code> · <code>轻舟已过万重山</code> · <code>Pleasure API</code> · <code>小豪</code> · <code>Archy</code> · <code>seiyou</code> · <code>花开、若夕</code> · <code>Sky.Zhu</code> · <code>ctby</code> · <code>MX</code> · <code>知与君同</code> · <code>泽日一番</code> · <code>╰ 靖﹎℡</code> · <code>程先明</code> · <code>薄雾</code> · <code>cheinrhaeguo</code> · <code>bakuman</code> · <code>满冬</code> · <code>Yuan-Hao</code> · <code>大低谷纪念碑</code> · <code>向国庆</code> · <code>Yosemite（aliez）</code> · <code>cotton_pro</code> · <code>かん先森</code> · <code>陈</code> · <code>wandayu3306</code> · <code>雨落人</code> · <code>周先生</code> · <code>大马</code> · <code>Daniel兔兔</code> · <code>Accelerator</code>
</p>
