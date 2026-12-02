<p align="center">
  <img src="Resources/Assets/logo.png" width="128" height="128" alt="Oclix Logo" />
</p>

<h1 align="center">Oclix</h1>

<p align="center">
  <strong>简体中文</strong> | <a href="README.en.md">English</a>
</p>

<p align="center">
  <strong>Oculus（视觉识别）+ Click（右键管理）</strong><br/>
  一款专为 macOS 打造的一体化原生效率工具：集 <b>访达右键增强</b>、<b>截图与离线 OCR（含标注/贴图）</b>、<b>识图与悬停翻译</b> 于一身。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-0071E3?style=flat-square&logo=apple" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Universal-10B981?style=flat-square" alt="Apple Silicon & Universal" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%7C%20SwiftUI-F05138?style=flat-square&logo=swift" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Language-简体中文%20%7C%20English-6366F1?style=flat-square" alt="Bilingual" />
  <img src="https://img.shields.io/badge/License-Apache--2.0-blue?style=flat-square" alt="Apache-2.0" />
</p>

---

## ✨ 为什么做 Oclix？

macOS 日常高频工作流里，我们常常要同时安装 3～4 个菜单栏常驻软件：一个改访达右键、一个截图 OCR、一个悬停/识图翻译、外加一个贴图工具。  
**Oclix** 以纯原生 Swift 6 + SwiftUI + AppKit 将它们深度整合并打通联动，同时保持极低内存占用、零第三方依赖、默认 100% 本地离线保护隐私：

- **三模块独立解耦，按需开启**：右键管理、OCR 识别、识图翻译均可单独开关，关闭模块零打扰。
- **真正打通「右键 ↔ 视觉」联动**：在访达右键点击图片或 PDF，直接执行 **「Oclix OCR 识别文字」** 或 **「Oclix 识图翻译」**；OCR 结果可一键转翻译，翻译结果可一键复制纯文本。
- **一次框选，多种动作**：除独立快捷键直达外，提供 **统一框选悬浮工具条**——拉一次框自由点击 OCR、识图翻译、矩形/箭头/马赛克标注、贴图置顶（Pin）、复制截图或保存图片。
- **中英双语实时热切换**：默认跟随系统语言，同时支持在设置中一键手动切换 **简体中文 / English**。

---

## 🚀 核心功能一览

### 1. 访达右键管理（Click）
基于 `FinderSync Extension` 与主应用双进程架构（无付费开发者证书也可稳定跨进程同步配置）：
- **用指定 App 打开**：自动扫描并内置 **25+ 热门开发/效率应用预设**（Terminal、iTerm2、Warp、Ghostty、WezTerm、Alacritty、VS Code、Cursor、Windsurf、Trae、Zed、Xcode、JetBrains 全家桶、Typora、Obsidian、Sublime Text、CotEditor、Photoshop、Figma、Preview、IINA）；终端类应用智能识别所在目录，支持自定义启动参数与环境变量。
- **新建常用文件**：支持 `.txt`、`.md`、`.json`、标准 OOXML `.docx` / `.xlsx` / `.pptx`、iWork 模板及自定义任意文件模板，创建后自动选中并进入重命名。
- **高频文件动作**：复制完整路径（多选逐行 + 写入文件 URL）、复制文件名、彻底删除（跳过废纸篓，默认二次确认，按住 `Option` 免确认）、切换文件隐藏状态、隔空投送（AirDrop）、常用目录快速直达（Pin）、自定义 Shell 脚本动作（注入 `$OCLIX_DIR` 与 `$OCLIX_TARGETS`）。
- **视觉联动直达**：选中图片（PNG/JPG/HEIC/WebP 等）或 PDF 时，右键自动出现「Oclix OCR 识别文字」与「Oclix 识图翻译」。
- **菜单定制与外接盘保护**：每个动作支持自由切换 **顶层直出** 或 **收进 Oclix 子菜单**，支持原色应用图标 / 单色 SF Symbol / 无图标三种风格；覆盖外接硬盘、U盘与 iCloud Drive，且不污染侧边栏磁盘图标。

### 2. 截图、标注、贴图与离线 OCR（Oculus · OCR）
- **冻结屏幕 + 多屏 HiDPI 精准框选**：基于 `ScreenCaptureKit`，支持内建屏 + 外接 4K/2K 异形缩放精准对齐，全屏视频/游戏/虚拟桌面（Spaces）上均可呼出，附带 8x 像素放大镜与 `Space` 整屏选区。
- **轻量标注与贴图置顶（Pin）**：内置矩形、矢量箭头、CoreImage 真实像素马赛克与撤销；支持将截图置顶悬停（滚轮缩放、`Option + 滚轮` 调透明度、右键直接 OCR/翻译/保存）。
- **Apple Vision 离线识别**：高精度识别中/英/日/韩等多语混排文字、二维码与条形码（含 URL 一键打开）、多页 PDF 文档、剪贴板图片，以及直接**拖拽图片/PDF 到菜单栏图标识别**。
- **中文与 PDF 智能排版**：自动合并 PDF 硬换行、修复英文断词连字符、清理汉字间误识别空格，可在可编辑结果窗一键切换「智能段落 / 保持原换行 / 单行」。
- **自定义词库 & 自动化生态**：支持自定义专业术语词库；提供 `oclix://` URL Scheme、`oclix` CLI 工具、Apple Shortcuts 与 Raycast 脚本命令（位于 `Resources/Integrations/Raycast/`）；预留 `OCREngine` 多引擎扩展协议。

### 3. 识图翻译、悬停取词与生词本（Oculus · Translate）
- **三种翻译触发方式**：
  1. **快捷键框选截图翻译**：拉框即识别整段文字并弹出毛玻璃对照卡片；
  2. **光标悬停即时取词 / 取句**：按住或轻按单修饰键（默认 `Option`，可选 `Control / Shift / Command / Fn`），支持「按住持续跟随 / 单次交互 / 短按保留」三种模式；
  3. **划词翻译**：通过辅助功能提取已选中文本直接翻译（跳过 OCR 更快更准）。
- **离线优先 + 可选在线/AI 引擎**：默认使用 **macOS 15 原生 Apple 离线翻译** + **macOS 本地系统词典（`DCSCopyTextDefinition`）**，零费用零隐私上传；也支持在设置中自由切换 **OpenAI 兼容接口（DeepSeek / GPT / Claude / 本地 Ollama）**、**DeepL API** 或 **Google 翻译**。
- **词典释义、发音与生词本**：自动识别中英互译方向；单词模式展示音标与按词性分组的词典释义；离线 TTS 朗读（美音/英音切换）；翻译卡片支持 **图钉置顶**、**双击句子内任意单词二次查词**、一键收藏生词并导出 **TXT / CSV / Anki TSV**。

### 4. 菜单栏 + 可选主控台 + 权限体检
- 菜单栏常驻，并可在设置中随时开启/关闭 **Dock 图标** 打开独立主控台窗口（总览、历史记录搜索、生词本、偏好设置）。
- 内置 **可视化「权限与语言包体检」面板**：一站式检测屏幕录制、辅助功能、FinderSync 扩展状态与 macOS 15 离线翻译语言包，支持一键跳转或触发系统语言包下载。
- 支持 **一键导出 / 导入全部配置与生词本（JSON）**，换机无缝迁移。

---

## 📦 安装方式

> **系统要求**：macOS 15.0 (Sequoia) 及以上。

### 方式一：GitHub Releases 下载（推荐）

前往 [Releases 页面](https://github.com/6667084/Oclix/releases) 按机型选择安装包：

| 安装包 | 适用机型 | 说明 |
|---|---|---|
| `Oclix-<版本>-arm64.dmg` | Apple Silicon（M1 / M2 / M3 / M4） | **原生 arm64 精简包**，体积最小、性能最优 |
| `Oclix-<版本>-universal.dmg` | Apple Silicon 与 Intel Mac 通用 | **Universal 胖二进制**（内含原生 arm64 + x86_64） |

打开 `.dmg` 后将 **Oclix.app** 拖入「应用程序」文件夹即可。

> **关于开源免签版本的首次打开提示**：  
> 开源 Release 当前采用免费 Ad-hoc 签名（仓库 CI 已完整预留 Developer ID 签名与 Apple 公证流程）。如果 macOS 提示“无法验证开发者”或“文件已损坏”，请在终端执行一次移除隔离属性命令即可正常打开：
> ```bash
> xattr -cr /Applications/Oclix.app
> ```

### 方式二：Homebrew Cask

```bash
brew install --cask --no-quarantine ./Formula/oclix.rb
```

---

## ⌨️ 默认全局快捷键（防冲突预设）

默认快捷键避开了微信截图（`⌃⌘A`）、系统截图（`⌘⇧3/4/5`）、Spotlight/Raycast（`⌘Space`）与 Snipaste（`F1`），全部可在设置中重新录制并内置冲突提示：

| 功能 | 默认快捷键 |
|---|---|
| 统一框选工具条（OCR / 翻译 / 标注 / 贴图） | `⌥⇧A` |
| 截图 OCR 识别 | `⌥⇧O` |
| 截图识图翻译 | `⌥⇧T` |
| 识别剪贴板图片 | `⌥⇧C` |
| 划词翻译 | `⌥⇧D` |
| 开关光标悬停取词 | `⌥⇧H` |
| 光标悬停即时取词触发键 | 按住 `Option (⌥)` |

---

## 🧰 CLI 工具与 URL Scheme 自动化

应用内置命令行工具 `/Applications/Oclix.app/Contents/MacOS/cli/oclix`：

```bash
# 本地离线 OCR 识别图片或 PDF 并复制到剪贴板
oclix ocr ~/Desktop/paper.pdf --smart --copy

# 识别剪贴板中的图片
oclix clipboard --copy

# 触发桌面交互功能
oclix capture
oclix translate "Hello macOS"
oclix doctor
```

支持的 URL Scheme（可用于 Apple Shortcuts、Raycast、Alfred）：
- `oclix://capture` — 启动统一框选工具条
- `oclix://ocr` — 启动截图 OCR
- `oclix://translate` / `oclix://translate?text=Hello` — 启动截图翻译或直接翻译指定文本
- `oclix://clipboard-ocr` — 识别剪贴板图片
- `oclix://selection-translate` — 划词翻译
- `oclix://hover-toggle` — 切换悬停取词开关
- `oclix://settings` / `oclix://history` / `oclix://permissions` — 打开对应界面

---

## 🛠 从源码构建

仅需 macOS 15+ 与 Swift 6 工具链（有无 Xcode 均可构建）：

```bash
git clone https://github.com/6667084/Oclix.git
cd Oclix

# 运行单元测试
swift test

# 构建 Apple Silicon 原生版 .app 与 .dmg
bash scripts/build_app.sh --arch arm64 --version 1.0.0

# 构建 Universal (arm64 + x86_64) 通用版 .app 与 .dmg
bash scripts/build_app.sh --arch universal --version 1.0.0
```

如需在 Xcode 中打开工程，可使用仓库内置的 `project.yml` 执行 `xcodegen generate`。

---

## 🙏 灵感与致谢

Oclix 在产品交互设计上深受以下优秀开源 macOS 项目启发，全部源码均独立从零原生实现：
- [wflixu/RClick](https://github.com/wflixu/RClick) — 访达右键菜单增强理念
- [amebalabs/TRex](https://github.com/amebalabs/TRex) — 极简离线屏幕 OCR 与自动化工作流
- [yelog/SnapTraTranslator](https://github.com/yelog/SnapTraTranslator) — 光标悬停离线即时翻译与词典气泡体验

## 📄 开源协议

本项目基于 [Apache License 2.0](LICENSE) 开源。
