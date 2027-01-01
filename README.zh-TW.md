<p align="center">
  <img src="docs/assets/header.webp" alt="Snapdragon8Elite-Hackintosh" width="100%">
</p>

<h1 align="center">Snapdragon8Elite-Hackintosh</h1>

<p align="center">
  <b>v1.0.1-rc · 升級自癒與全系視訊硬解</b><br>
  <b>我們主宰比賽。</b> 在小米平板 8 Pro 上直啟裸金屬原生 macOS 27.3（26C5035r）<br>
  SM8750 · 8 核 Oryon · 144 Hz TurnipMetal · 純 Linux 一鍵圖形安裝器
</p>

<p align="center">
  <a href="https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest"><img src="https://img.shields.io/badge/Download-v1.0.1--rc-0f766e?style=flat-square" alt="Download v1.0.1-rc"></a>
  <img src="https://img.shields.io/badge/SoC-SM8750%20Snapdragon%208%20Elite-111827?style=flat-square" alt="SM8750">
  <img src="https://img.shields.io/badge/GPU-144%20Hz%20TurnipMetal-b45309?style=flat-square" alt="144 Hz TurnipMetal">
  <img src="https://img.shields.io/badge/macOS-27.3%20(26C5035r)-1f2937?style=flat-square" alt="macOS 27.3">
  <img src="https://img.shields.io/badge/License-MIT-374151?style=flat-square" alt="MIT License">
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <b>繁體中文</b> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest"><b>立即下載</b></a> ·
  <a href="docs/zh-CN/restore-android.md">恢復原廠安卓（免 9008）</a> ·
  <a href="docs/zh-CN/troubleshooting.md">故障排查</a> ·
  <a href="docs/zh-CN/benchmarks.md">跑分參考</a> ·
  <a href="docs/">開發者文件</a>
</p>

> [!CAUTION]
> **強制前置版本要求：目前僅支援澎湃 OS `OS4.0.5.0.XPYCNXM`（HyperOS 4.0.5），其他任何系統版本均不支援！** 未切換至 `OS4.0.5.0.XPYCNXM` 前請勿安裝或刷入，否則可能導致無法開機或異常。

> [!IMPORTANT]
> 公開主倉程式碼分支目前凍結接收 PR；主線原生零轉譯（Native Metal V2）暫且擱置，仍在積極開發中。

---

## 我們主宰比賽

> [!IMPORTANT]
> **安裝前置要求**：安裝前必須先恢復原廠安卓（HyperOS）系統並保持**原廠單一分區結構**。如果平板此前安裝過其他專案（改動過分區表，或殘留其他專案的分區/引導），直接安裝會失敗；請先刷回官方原廠系統恢復單一分區（參見 [恢復原廠安卓教學](docs/zh-CN/restore-android.md)），再使用本專案一鍵安裝。

> **你只需要做一件事：`fastboot boot piano-installer.img`。**
> 剩下的——無損拖滑塊分區、連 Wi-Fi、下載校驗、修補靈動島/攝影機/快充/指紋、寫入 UEFI 引導、重新開機直進 144 Hz macOS 桌面——平板自己全自動搞定。

```bash
fastboot boot piano-installer.img
```

1. 前往 [**GitHub Releases**](https://github.com/mccding/Snapdragon8Elite-Hackintosh/releases/latest) 下載 **`piano-installer.img`**。
2. 將平板重啟至 Fastboot 模式並連接電腦，執行上面這一行指令。
3. 在平板圖形介面中**拖動滑塊分配容量、連上 Wi-Fi、點擊開始**——全程觸控或磁吸鍵盤操作，無需電腦再插手，完成後自動重啟直進 **144 Hz macOS 27.3 桌面**。

> [!TIP]
> 研究者與開發者如需查看手工建置、原始碼結構、可重現清單及歷史版本（上一公開標籤 `v0.7.6.1`）資料，請參閱 [`docs/`](docs/) 與 [建置指南](docs/BUILD-GUIDE.md)；想無損退回原廠單安卓分區見 [恢復原廠安卓教學](docs/zh-CN/restore-android.md)。

> [!WARNING]
> 本專案仍屬實驗性社群開源專案，一切依現狀提供，與 Apple、高通、小米無任何官方關係。刷機與分區存在資料遺失風險，請提前備份重要資料。本倉庫不含任何 Apple 系統檔案、私鑰或高通/小米專有韌體。

---

## 為什麼是 Spinning Earth

| 開箱即用一鍵安裝 | 滿血原生體驗 | 安全雙系統與線上更新 |
| --- | --- | --- |
| 純 Linux 圖形安裝器，支援觸控與磁吸鍵盤、無損動態容量滑塊、Ed25519 強校驗與鏡像自動加速 | 裸金屬原生 macOS 27.3（非虛擬機、非雲端電腦），144 Hz TurnipMetal、原生靈動島、前後攝影機、面容與側邊指紋、67W 快充 | 60 FPS Silk2 UEFI 啟動選單、2 次失敗自動回滾 BootGuard、一鍵切回原廠 HyperOS、脫離電腦線上 OTA 升級 |

---

## 硬體支援與待辦

| 子系統 / 功能 | 狀態 | 說明 |
| --- | :---: | --- |
| **系統** · 裸金屬原生 macOS 27.3 | ✅ | 直接運行於 SM8750 硬體（非虛擬機、非雲端電腦），原生 APFS 持久化系統碟 |
| **機型** · 全規格小米平板 8 Pro | ✅ | 全面相容 256 / 512 / 1024 GB 儲存空間與 8 / 12 / 16 / 24 GB 記憶體自動偵測 |
| **安裝器** · 純 Linux 一鍵圖形安裝器 | ✅ | 觸控 + 磁吸鍵盤、無損動態容量滑塊、Ed25519 強校驗、60 FPS Silk2 UEFI、2 次失敗自動回滾 BootGuard、脫離電腦線上 OTA |
| **引導** · 無損雙系統切換 | ✅ | macOS / HyperOS 一鍵無縫切回原廠安卓，完整保留原廠引導校驗結構 |
| **GPU** · 144 Hz TurnipMetal | ✅ | 滿血 GPU 加速，支援 120 / 144 Hz 高更新率、原生 HiDPI 縮放、夜覽與自動亮度 |
| **桌面** · 原生靈動島 | ✅ | 按需顯示，不再常駐黑藥丸 |
| **影像** · 前後原生攝影機（CMIO） | ✅ | 前後雙攝 1080p30 + 後置自動對焦，安裝器自動完成設定，系統應用即開即用 |
| **生物辨識** · Face ID 面容解鎖 | ✅ | 預設預裝 [RecognizeMe-piano](https://github.com/mccding/RecognizeMe-piano)（GPL-3.0 開源）+ 獨立 Face ID 靈動島動畫；首次授權並錄入即可刷臉解鎖，桌面附一鍵卸載腳本 |
| **生物辨識** · 側邊指紋 Touch ID | ✅ | 側邊電源鍵指紋解鎖（鎖定畫面解鎖、`sudo` 驗證），安裝期從本機自動擷取部署 |
| **電源** · 67W 小米 MiPPS 快充 | ✅ | 安裝期自動擷取並啟用 MiPPS / PPS 快充協定，支援 80% 充電上限 |
| **電源** · 息屏深度睡眠 | ✅ | 硬體睡眠、冷喚醒與深睡功耗控制 |
| **網絡** · Wi-Fi 7（WCN7860） | ✅ | 固定 `en0`，支援開機自動連線與斷線重連 |
| **無線** · 藍牙 & AirDrop | ✅ | 藍牙鍵鼠、藍牙音訊、手機配對及隔空投送 / 接力 |
| **音訊** · 四喇叭 / 麥克風 | ✅ | 原廠杜比音效四喇叭外放與內建麥克風 |
| **輸入** · 觸控 / 鍵盤觸控板 / 實體按鍵 | ✅ | 原生多指觸控、磁吸鍵盤與觸控板、電源鍵與音量加減鍵開箱即用 |
| **媒體** · 視訊硬體編解碼 | ✅ | H.264 / HEVC / VP9 / AV1 硬體解碼與 H.264 / HEVC 硬體編碼，瀏覽器原生 WebGL 2 / WebGPU |
| **NPU / ANE** · Hexagon V79 | ✅ | 支援實況文字、照片摳圖（拷貝主體） |
| **儲存** · UFS 4.0 / APFS | ✅ | 原生高速讀寫與動態容量擴充 |
| **外設** · USB-C 10 Gbps / OTG | ✅ | 高速外接儲存與常規 USB 外設 |
| **監控** · `PianoStatus` | ✅ | 狀態列即時顯示快充協定、整機功耗與系統狀態 |
| **顯示** · 外接顯示器（USB-C DP） | ⏳ | 驅動已就緒，待實機驗收 |
| **輸入** · 自動旋轉 | 🔧 | 感測器資料已通，持續調優中 |
| **影像** · FaceTime | ⏳ | 待實機驗證 |

✅ 已在實機驗證 · 🔧 除錯中 · ⏳ 待驗證

---

## 授權與致謝

本專案原創程式碼以 [MIT 授權](LICENSE) 發布，逐檔案 `SPDX-License-Identifier`（如 `BSD-2-Clause-Patent` / `GPL-2.0-or-later`）優先於根目錄 [LICENSE](LICENSE)，第三方程式碼說明見 [NOTICE](NOTICE)。完整上游參考索引見 [`refs/INDEX.md`](refs/INDEX.md)；回饋與問題請提交至 [GitHub Issues](https://github.com/mccding/Snapdragon8Elite-Hackintosh/issues)。

| 領域 | 致謝專案 |
| --- | --- |
| **核心、引導與工具鏈** | [apple-oss-distributions/xnu](https://github.com/apple-oss-distributions/xnu) · [Droid-VM/macOS-DroidVM](https://github.com/Droid-VM/macOS-DroidVM) · [Project-Silicium/Mu-Silicium](https://github.com/Project-Silicium/Mu-Silicium) · [UniXNU](https://github.com/UniXNU/UniXNU) · [AFK-surf/xnulinux](https://github.com/AFK-surf/xnulinux) · [mccding/UniXNU-sheng](https://github.com/mccding/UniXNU-sheng) · [torvalds/linux](https://github.com/torvalds/linux) |
| **GPU 與 Metal 管線** | [gdsjzh/SnapMetal](https://github.com/gdsjzh/SnapMetal) · [mesa/mesa](https://gitlab.freedesktop.org/mesa/mesa) · [Snapintosh/air2ir3](https://github.com/Snapintosh/air2ir3) · [Snapintosh/SnapAdreno](https://github.com/Snapintosh/SnapAdreno) · [ry-diffusion/Crimson](https://github.com/ry-diffusion/Crimson) |
| **裝置與無線/生態驅動** | [lenzhang/UniXNU-xiaomipad8pro](https://github.com/lenzhang/UniXNU-xiaomipad8pro)（早期裝置驅動基線） · [counhopig/xiaomipad-8pro-macos-linux](https://github.com/counhopig/xiaomipad-8pro-macos-linux)（相機 ISP） · [yzddmr6/onepluspad-2pro-macos](https://github.com/yzddmr6/onepluspad-2pro-macos) · [IssacL04/UniXNU-sm8750-common](https://github.com/IssacL04/UniXNU-sm8750-common) · [yzddmr6/xiaomipad-8pro-mainline](https://github.com/yzddmr6/xiaomipad-8pro-mainline) · [u0er/Unixnu-WCN7860-WiFiDriver](https://github.com/u0er/Unixnu-WCN7860-WiFiDriver) · [zheznanohana/nekodrop](https://github.com/zheznanohana/nekodrop) · [slwyts/Project-SunUEFI](https://github.com/slwyts/Project-SunUEFI) |
| **社群貢獻與面容 ID** | [sqlsec/Snapdragon-Hackintosh](https://github.com/sqlsec/Snapdragon-Hackintosh) · [mccding/RecognizeMe-piano](https://github.com/mccding/RecognizeMe-piano)（GPL-3.0） |

## 支援與贊賞

如果這個專案對你有幫助，歡迎請作者喝杯咖啡：

<p align="center">
  <img src="docs/assets/wechat-donate.png" width="200" alt="微信贊賞"><br>
  微信贊賞
</p>

### 贊助 Token 致謝名單

排名不分先後，感謝每一位贊助支持本專案開發與 AI Token 算力的朋友！（共 38 位）

<p align="center">
  <code>陀螺</code> · <code>wosdkdhbwjs</code> · <code>Elwis.</code> · <code>Zzzz丶</code> · <code>liuxiaoming</code> · <code>interP</code> · <code>汐シャドー°（wx哪鹕不鹈鹈哪鹕）</code> · <code>兴起</code> · <code>轻舟已过万重山</code> · <code>Pleasure API</code> · <code>小豪</code> · <code>Archy</code> · <code>seiyou</code> · <code>花开、若夕</code> · <code>Sky.Zhu</code> · <code>ctby</code> · <code>MX</code> · <code>知与君同</code> · <code>泽日一番</code> · <code>╰ 靖﹎℡</code> · <code>程先明</code> · <code>薄雾</code> · <code>cheinrhaeguo</code> · <code>bakuman</code> · <code>满冬</code> · <code>Yuan-Hao</code> · <code>大低谷纪念碑</code> · <code>向国庆</code> · <code>Yosemite（aliez）</code> · <code>cotton_pro</code> · <code>かん先森</code> · <code>陈</code> · <code>wandayu3306</code> · <code>雨落人</code> · <code>周先生</code> · <code>大马</code> · <code>Daniel兔兔</code> · <code>Accelerator</code>
</p>
