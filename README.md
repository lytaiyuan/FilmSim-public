# FilmSim

**把暗房，放进口袋。**

FilmSim 是一款专注于真实胶片质感还原的 iPhone / iPad 摄影 App。它不是给照片叠一层滤镜，而是让照片走一遍胶片与相纸的显影、印相、扫描和装裱流程。全程在本机完成，不需要账号，也不会上传照片。

<p align="center">
  <img src="https://filmsim.pages.dev/assets/img/devices/iphone18-home.webp" width="300" alt="FilmSim 图库">
</p>

<p align="center">
  <a href="https://filmsim.pages.dev">官网</a> ·
  <a href="https://filmsim.pages.dev/manual">使用手册</a> ·
  <a href="https://filmsim.pages.dev/privacy">隐私政策</a> ·
  <a href="https://testflight.apple.com/join/RYkvfg5m">TestFlight</a>
</p>

## FilmSim 在做什么

很多胶片 App 的做法是给照片套一个颜色预设。FilmSim 走的是物理显影流程：

1. 照片先进入虚拟胶片，产生潜影、颗粒、光晕与成色剂效果；
2. 再印到相纸上，经过印片曝光与滤色；
3. 最后扫描成数字成片，或加画框装裱。

所以同一张照片换一卷胶片，颜色、颗粒和反差都会跟着变。目前提供：

- **25 款胶片**：12 款彩色负片、4 款反转片、4 款黑白负片、5 款电影负片；
- **9 款相纸**：纸基与涂塑相纸，可调印相曝光和滤色；
- **20 款画框**：经典装裱、木作与金属、悬浮装裱、展签与版式；
- **0 上传**：显影、调色与导出全部在设备上完成。

## 一张照片，四步

| 步骤 | 做什么 |
|---|---|
| **拍下，或导入** | 用 FilmSim 相机拍标准 RAW / ProRAW，也可以从系统相册与「文件」导入 RAW、HEIF、JPEG |
| **冲：选一卷胶片** | 在 25 款胶片里选择，设置曝光补偿与画幅 |
| **印：选一张相纸** | 从 9 款相纸里挑选，调整印相曝光和滤色；反转片会跳过相纸直接扫描 |
| **装裱，然后导出** | 选 20 款画框之一，设置留白、题签或个人签名，可选片边与日期后背，导出到系统相册 |

<p align="center">
  <img src="https://filmsim.pages.dev/assets/img/shots/library-device.webp" width="240" alt="图库">
  <img src="https://filmsim.pages.dev/assets/img/shots/editor-front-device.webp" width="240" alt="编辑">
</p>

## 功能亮点

- **真实显影模型**：按胶片密度生成颗粒，按显影顺序生成光晕；不是叠加噪点纹理。
- **iPhone 直接拍 RAW**：支持标准 Bayer RAW，不依赖 Pro 机型；提供自动、光圈优先、快门优先与手动模式。
- **拍摄辅助**：九宫格、水平仪与实时直方图，可在相机内或 App「设置 → 拍摄设置」中分别开关，只影响取景，不写入原片。
- **片边与日期后背**：135、120、XPan、6×17 等画幅的片边、齿孔与机身编号，日期可以曝光在负片上。
- **本地优先**：无需账号、无云端、无分析 SDK；照片不会离开设备。
- **完整导出**：JPEG、HEIF、PNG、16-bit TIFF；sRGB、Display P3、ProPhoto RGB。
- **多设备布局**：iPhone、iPad、iPhone Duo 折叠屏各有对应布局。

## 构建

要求：macOS、Xcode（含 Metal Toolchain）、Python 3、iOS 17+。

```sh
python3 Tools/gen-project.py
open FilmSim.xcodeproj
```

无签名模拟器构建：

```sh
xcodebuild -project FilmSim.xcodeproj -scheme FilmSim \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/FilmSimDerived CODE_SIGNING_ALLOWED=NO build
```

更多检查脚本、模拟器与真机说明见 [Tools/README.md](Tools/README.md)。

## 目录

| 路径 | 内容 |
|---|---|
| `FilmSim/` | SwiftUI 应用层：相机、图库、编辑器、导出、画框与字体 |
| `engine/` | C++20 / Metal 显影引擎与资源（来源说明见 `engine/PROVENANCE.md`） |
| `FilmSimTests/` | 回归与界面测试 |
| `Tools/` | 工程生成、构建资源、检查与截图脚本 |
| `Resources/Licenses/` | 随包许可文本 |

## 开源与致谢

- App 与 C++/Metal 显影引擎：**GPL-3.0-or-later**，见 [LICENSE](LICENSE)；源码在 <https://github.com/lytaiyuan/FilmSim-public>；
- 显影模型与材料档案：上游 **spektrafilm**（Andrea Volpato），代码与模型 **GPL-3.0-or-later**，材料档案与印相 LUT **CC BY-SA 4.0**；
- 字体等第三方组件：SIL OFL 1.1、Apache-2.0、IJG/BSD，各自许可见 `Resources/Licenses/`。

FilmSim 是基于 spektrafilm 的独立项目，非官方版本；Kodak、Fujifilm、Ilford、CineStill 等名称与商标为各自权利人所有。

---

© 2026 FilmSim · [官网](https://filmsim.pages.dev) · [使用手册](https://filmsim.pages.dev/manual)
