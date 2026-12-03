<p align="center">
  <img src="Resources/Assets/logo.png" width="128" height="128" alt="Oclix Logo" />
</p>

<h1 align="center">Oclix</h1>

<p align="center">
  <strong>简体中文</strong> | <a href="README.en.md">English</a>
</p>

<p align="center">
  <strong>Oculus（视觉识别）+ Click（右键管理）</strong><br/>
  一款专为 macOS 打造的一体化原生效率工具：集 <b>访达右键增强</b>、<b>截图与离线 OCR（含标注/贴图）</b>、<b>识图与悬停翻译</b> 与 <b>一键自动更新</b> 于一身。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-0071E3?style=flat-square&logo=apple" alt="macOS 15+" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Universal-10B981?style=flat-square&logo=apple" alt="Apple Silicon & Universal" />
  <img src="https://img.shields.io/badge/Swift-6.0%20%7C%20SwiftUI-F05138?style=flat-square&logo=swift" alt="Swift 6" />
  <img src="https://img.shields.io/badge/Language-简体中文%20%7C%20English-6366F1?style=flat-square" alt="Bilingual" />
  <img src="https://img.shields.io/badge/License-Apache--2.0-blue?style=flat-square" alt="Apache-2.0" />
</p>

---

## ✨ 为什么做 Oclix？

macOS 日常高频工作流里，我们常常要同时安装 3～4 个菜单栏常驻软件：一个改访达右键、一个截图 OCR、一个悬停/识图翻译、外加一个贴图工具。  
**Oclix** 以纯原生 Swift 6 + SwiftUI + AppKit 将它们深度整合并打通联动，同时保持极低内存占用、零第三方依赖；所有 OCR 与系统翻译默认在本地离线运行（仅启动时可选静默访问 GitHub Releases 检查更新，可在「通用设置」中随时关闭）：

- **三模块独立解耦，按需开启**：右键管理、OCR 识别、识图翻译均可单独开关，统一执行入口严格拦截已关闭模块，关闭即零打扰、零后台请求。
- **真正打通「右键 ↔ 视觉」联动**：在访达右键点击图片或 PDF，直接执行 **「Oclix OCR 识别文字」** 或 **「Oclix 识图翻译」**；OCR 结果可一键转翻译，翻译结果可一键复制纯文本。
- **一次框选，多种动作**：除独立快捷键直达外，提供 **统一框选悬浮工具条**——拉一次框自由点击 OCR、识图翻译、矩形/箭头/不可逆纯色隐私遮盖、贴图置顶（Pin）、复制截图或保存图片。
- **内置一键自动更新并自动重启**：已安装用户可在菜单栏或主控台点击 **「一键更新并重启」**，自动按机型匹配官方 DMG、逐跳校验官方 HTTPS、验证 SHA-256 + **固定公钥 Ed25519 发布者签名** + 深度代码签名、同卷内核原子交换（`renamex_np(RENAME_SWAP)`，全程无需 root 提权脚本）并在新版本启动自检未通过时自动原子回滚。
- **中英双语实时热切换**：默认跟随系统语言，同时支持在设置中一键手动切换 **简体中文 / English**。

---

## 🚀 核心功能一览

### 1. 访达右键管理（Click）
基于沙盒 `FinderSync Extension` 与主应用双进程架构，通过扩展容器内短路径 Unix Domain Socket + **零磁盘读取 XNU 内核 `LOCAL_PEERCRED` / `LOCAL_PEERTOKEN` / `csops_audittoken` 双向验签**（App Sandbox 下零拒绝、校验速度提升 50–100 倍、防本地进程伪造、防恶意服务端窃听、防跨重启重放与瞬时断链 `SIGPIPE`、多副本扩展路径冲突自动检测与一键清理）：
- **用指定 App 打开**：自动异步扫描并内置 **25+ 热门开发/效率应用预设**（含 `~/Applications` 与 JetBrains Toolbox，覆盖 Terminal、iTerm2、Warp、Ghostty、WezTerm、Alacritty、VS Code、Cursor、Windsurf、Trae、Zed、Xcode、JetBrains 全家桶、Typora、Obsidian、Sublime Text、CotEditor、Photoshop、Figma、Preview、IINA）；支持编辑应用名称、终端打开模式、带引号的安全启动参数与环境变量。
- **新建常用文件**：支持 `.txt`、`.md`、`.json`、完整 ECMA-376 标准 OOXML `.docx` / `.xlsx` / `.pptx` 及任意自定义文件模板（如 iWork / Sketch 等），独占原子创建防并发覆盖，创建后自动选中并在访达前台安全进入重命名。
- **高频文件动作**：复制完整路径（纯文本多选逐行）、复制文件名、彻底删除（仅针对明确选中的项目、强制主机二次确认、完整滚动清单展示全部目标、删除前二次核验目标与父目录 inode/设备身份防 TOCTOU 替换、自动保护系统路径/用户目录/挂载卷根）、切换文件隐藏状态、隔空投送（AirDrop）、常用目录快速直达（Pin）、自定义 Shell 脚本动作（通过固定 `osascript` 参数与安全编码防路径注入，内置静态预览默认隔离模式且仅绑定 `127.0.0.1`）。
- **视觉联动直达**：选中图片（PNG/JPG/HEIC/WebP 等）或 PDF 时，右键自动出现「Oclix OCR 识别文字」与「Oclix 识图翻译」。
- **菜单定制与外接盘保护**：每个动作支持自由切换 **顶层直出** 或 **收进 Oclix 子菜单**，支持原色应用图标 / 单色 SF Symbol / 无图标三种风格；覆盖外接硬盘、U盘与 iCloud Drive，且不污染侧边栏磁盘图标。

### 2. 截图、标注、贴图与离线 OCR（Oculus · OCR）
- **冻结屏幕 + 多屏 HiDPI GPU 分层框选**：基于 `ScreenCaptureKit` 多屏并发截图（自动排除 Oclix 自身窗口防残影）与硬件加速图层分离渲染，拖拽零卡顿，支持内建屏 + 外接 4K/2K 异形缩放精准交集裁剪，全屏视频/游戏/虚拟桌面（Spaces）上均可呼出，附带独立 8x 像素放大镜与 `Space` 整屏选区。
- **不可逆隐私遮盖标注与贴图置顶（Pin）**：内置矩形、矢量箭头、不可逆纯色隐私遮盖与撤销；无论 OCR、翻译、贴图、复制还是保存，隐私遮盖均向外像素对齐绘制 **100% 不透明实心色块**（不保留任何源自原图的像素化纹理，退化或渲染失败直接中止绝不回退原图）；支持按原图比例置顶贴图（滚轮缩放、`Option + 滚轮` 或右键菜单调透明度、ESC/双击关闭、右键直接 OCR/翻译/后台异步保存）。
- **Apple Vision 离线识别**：采用严格传递的行聚类排序算法，高精度识别中/英/日/韩等多语混排文字、二维码与条形码（浮条自动适配高度展示主链接与数量徽章、编辑窗列出全部已识别链接、拒绝自定义应用协议）、**流式有界内存多页 PDF 并发 OCR**（实时进度反馈、支持即时取消与异常页提示）、剪贴板图片/图片文件，以及直接**拖拽图片/PDF 到菜单栏图标识别**。
- **中文与 PDF 智能排版**：自动合并 PDF 硬换行、修复英文断词连字符、清理中日汉字间误识别空格同时保留韩文词间空格；编辑结果窗切换排版时自动保留手工修改。
- **自定义词库 & 自动化生态**：支持自定义识别语言与专业术语词库；提供 `oclix://` URL Scheme（敏感外部自动化默认关闭可按需开启）、`oclix` CLI 工具、Apple Shortcuts 与 Raycast 脚本命令（位于 `Resources/Integrations/Raycast/`）；预留 `OCREngine` 多引擎扩展协议。

### 3. 识图翻译、悬停取词、多引擎并发与代理（Oculus · Translate）
- **三种高频触发方式（开箱即用，全部可自定义）**：
  1. **按住 `Control (⌃)` 悬停单词自动翻译**：鼠标悬停任意英文单词或句子，按住 `Control`（可在「翻译」或「快捷键」自由切换 `Control / Option / Shift / Command / Fn`）即时弹出翻译卡片，离线、在线与多引擎均支持按住跟随，并严格隔离 `Ctrl+C`、`Ctrl+Tab`、`Ctrl+滚轮` 等组合操作防误触；
  2. **双击 `Control (⌃⌃)` 或自定义快捷键框选区域翻译**：快速双击 `Control`（可自定义其他双击修饰键或使用 `⌥⇧T` 等自定义全局组合键），屏幕立即出现十字准星与 **「框选翻译」取景标识**，拖拽框选任意英文或外语区域，自动 OCR 识别并翻译成目标语言；
  3. **划词翻译**：直接通过辅助功能（`AXUIElement`）权威提取已选中文本（零剪贴板改写）；若当前应用未暴露辅助功能选区，则无缝切换为框选识图翻译。
- **多翻译引擎同时并发对照 + 实时流式展示**：支持**同时启用多个翻译引擎**（**macOS 15 Apple 离线翻译**、**Google 翻译**、**DeepL API**、**OpenAI 兼容接口（DeepSeek / GPT / Claude / 本地无 Key Ollama）**）并搭配 **macOS 本地系统词典（`DCSCopyTextDefinition`）**；翻译时多引擎并发执行、流式逐个呈现结果（单引擎失败不影响其他引擎），浮窗内支持单引擎一键复制与总览对照；内置 200 条 LRU 翻译缓存。
- **自定义本地代理支持（HTTP / SOCKS5）**：翻译设置内置「网络代理」，支持 **跟随系统代理 / 直连 / 自定义代理**（如 `http://127.0.0.1:7890`、`socks5://127.0.0.1:1080`、`http://[::1]:7890`），内置 **一键测试连接与延迟探测**；请求 `localhost` / `127.0.0.0/8` / `::1` 本地模型接口时自动绕过代理，且所有在线 API Key 仍按域名（Origin）隔离存入 macOS 钥匙串、永不写入配置文件。
- **词典释义、发音与生词本**：自动识别中英互译方向（或指定固定语言对）；单词模式展示音标与按词性分组的词典释义；离线 TTS 朗读（支持美音/英音切换）；翻译卡片支持 **图钉置顶**、**ESC 关闭**、**双击单词二次查词**、一键收藏生词并导出 **TXT / CSV（带电子表格公式注入防护） / Anki TSV（HTML 安全转义）**。

### 4. 一键自动更新、菜单栏主控台与权限体检
- **一键自动更新并自动重启**：启动时可选自动静默检查 GitHub Releases，或随时在菜单栏/主控台/设置页/CLI（`oclix update`）手动检查；发现新版本后逐跳校验官方 HTTPS 并限制下载体积上限 → 校验 `.sha256` 与 **固定 Ed25519 发布者公钥签名清单（`.sig`，同时绑定 DMG 哈希与内部 `Oclix.app` 全架构 CDHash 精确集合）** → 只读挂载校验 Bundle ID / 版本号 / `codesign --verify --deep --strict` / 签名清单 CDHash（Developer ID 签名版同时强制 Team ID 一致）→ 在目标同卷暂存并由当前已安装受信任原生二进制（复制后复核 CDHash）执行事务日志化的单系统调用 `renamex_np(RENAME_SWAP)` 原子替换 → 清除隔离属性并重新注册 FinderSync 扩展（如有提示持久保留至下次展示）→ **自动重启并校验绑定本次事务 ID 与进程身份的启动健康 ACK，超时未通过则终止候选进程并原子回滚至旧版；异常中断的残留事务会在下次正常启动时自动清理**（注：只读 DMG 映像、不支持 `RENAME_SWAP` 的卷或当前用户不可写目录会安全提示手动下载，不以管理员权限执行临时脚本）。
- **极简原生侧边栏主控台与实时环境诊断**：采用 Apple Notes / Linear 风格的透明融合标题栏与单层分组侧边栏（工作区：总览 / 历史 / 生词本 / 权限；偏好设置：通用 / 右键菜单 / OCR / 翻译 / 快捷键 / 更新与备份），彻底消除多级横向标签裁切，支持切换 **Dock 图标**，最低 `720×500` 窗口下中英双语零遮挡；内置实时权限与运行环境诊断（自动识别 macOS 版本/Build、原生 arm64 或 Rosetta 架构、安装位置、IPC 通信服务状态及已登记的访达扩展副本路径，一键修复多副本冲突）。
- **安全备份迁移**：支持一键导出 / 导入 JSON 配置与生词本（严格校验格式拒绝任意 JSON 与空模板、自动排除密钥并清洗异常 Endpoint、纯设置导入不改动生词本、导入前弹窗展示完整应用与目录清单、先保留原文件安全副本并按原始字节事务式回滚，导入时将在线引擎重置为离线 Apple 翻译并默认停用导入的外部应用、常用目录、Shell 动作与自定义模板路径待审阅；配置文件损坏时普通设置改动绝不覆盖原损坏文件，仅用户明确导入或恢复出厂默认后才恢复写入）。

---

## 📦 安装与自动更新方式

> **系统要求**：macOS 15.0 (Sequoia) 及以上。

### 方式一：GitHub Releases 下载（推荐）

前往 [Releases 页面](https://github.com/6667084/Oclix/releases) 按机型选择安装包：

| 安装包 | 适用机型 | 说明 |
|---|---|---|
| `Oclix-<版本>-arm64.dmg` | Apple Silicon（M1 / M2 / M3 / M4） | **原生 arm64 精简包**，体积最小、性能最优 |
| `Oclix-<版本>-universal.dmg` | Apple Silicon 与 Intel Mac 通用 | **Universal 胖二进制**（内含原生 arm64 + x86_64） |

打开 `.dmg` 后将 **Oclix.app** 拖入「应用程序」文件夹即可。验证下载完整性：

```bash
shasum -a 256 -c Oclix-1.3.0-arm64.dmg.sha256
```

> **关于开源免签版本的首次打开提示**：  
> 开源 Release 当前采用免费 Ad-hoc 签名（仓库 CI 已完整预留 Developer ID 签名与 Apple 公证流程）。首次打开如遇 macOS 提示“无法验证开发者”或“文件已损坏”，请在终端执行一次移除隔离属性命令即可正常打开：
> ```bash
> xattr -cr /Applications/Oclix.app
> ```
> **后续新版本更新**：打开已安装的 Oclix，在菜单栏点击 **「检查更新…」** 或 **「发现新版本 — 一键更新并重启」**，即可全自动下载、校验、替换并重启，无需手动下载 DMG。

### 方式二：Homebrew Cask（标准 Tap）

```bash
brew tap 6667084/oclix https://github.com/6667084/Oclix.git
brew install --cask --no-quarantine 6667084/oclix/oclix
```

---

## ⌨️ 默认全局快捷键（防冲突预设）

默认快捷键避开了微信截图（`⌃⌘A`）、系统截图（`⌘⇧3/4/5`）、Spotlight/Raycast（`⌘Space`）与 Snipaste（`F1`），全部可在设置中重新录制，内置裸键拦截、应用内重复检测、常见软件冲突提示与系统注册状态实时反馈：

| 功能 | 默认快捷键 |
|---|---|
| 统一框选工具条（OCR / 翻译 / 标注 / 贴图） | `⌥⇧A` |
| 截图 OCR 识别 | `⌥⇧O` |
| 截图识图翻译（框选区域翻译） | 双击 `Control (⌃⌃)` 或 `⌥⇧T` |
| 识别剪贴板图片 | `⌥⇧C` |
| 划词翻译 | `⌥⇧D` |
| 开关光标悬停取词 | `⌥⇧H` |
| 光标悬停即时取词触发键 | 独立按住 `Control (⌃)` |

---

## 🧰 CLI 工具与 URL Scheme 自动化

应用内置命令行工具 `/Applications/Oclix.app/Contents/MacOS/cli/oclix`：

```bash
# 本地离线 OCR 识别图片或 PDF 并复制到剪贴板
oclix ocr ~/Desktop/paper.pdf --smart --copy

# 识别剪贴板中的图片
oclix clipboard --copy

# 触发桌面交互功能与一键检查更新
oclix capture
oclix translate "Hello & welcome to macOS"
oclix update
oclix doctor
```

支持的 URL Scheme（可用于 Apple Shortcuts、Raycast、Alfred）：
- `oclix://capture` — 启动统一框选工具条
- `oclix://ocr` — 启动截图 OCR
- `oclix://translate` — 启动截图翻译
- `oclix://translate?text=Hello` — 直接翻译指定文本（属于外部敏感自动化，需先在「通用设置」中启用）
- `oclix://clipboard-ocr` — 识别剪贴板图片（需在「通用设置」中启用外部敏感自动化）
- `oclix://selection-translate` — 划词翻译（需在「通用设置」中启用外部敏感自动化）
- `oclix://hover-toggle` — 切换悬停取词开关
- `oclix://check-update` — 检查更新并呼出更新面板
- `oclix://settings` / `oclix://history` / `oclix://vocabulary` / `oclix://permissions` — 打开对应界面

---

## 🛠 从源码构建

仅需 macOS 15+ 与 Swift 6 工具链（有无 Xcode 均可构建）：

```bash
git clone https://github.com/6667084/Oclix.git
cd Oclix

# 运行单元测试
swift test

# 构建 Apple Silicon 原生版 .app 与 .dmg
bash scripts/build_app.sh --arch arm64 --version 1.3.0

# 构建 Universal (arm64 + x86_64) 通用版 .app 与 .dmg
bash scripts/build_app.sh --arch universal --version 1.3.0
```

如需在 Xcode 中打开工程，可使用仓库内置的 `project.yml` 执行 `xcodegen generate`（采用只读引用 `INFOPLIST_FILE` 与 `CODE_SIGN_ENTITLEMENTS`，不会覆盖仓库配置文件，并自动内置签名 CLI）。

---

## 🙏 灵感与致谢

Oclix 在产品交互设计上深受以下优秀开源 macOS 项目启发，全部源码均独立从零原生实现：
- [wflixu/RClick](https://github.com/wflixu/RClick) — 访达右键菜单增强理念
- [amebalabs/TRex](https://github.com/amebalabs/TRex) — 极简离线屏幕 OCR 与自动化工作流
- [yelog/SnapTraTranslator](https://github.com/yelog/SnapTraTranslator) — 光标悬停离线即时翻译与词典气泡体验

## 📄 开源协议

本项目基于 [Apache License 2.0](LICENSE) 开源。
