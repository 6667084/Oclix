# Oclix 技术架构与实施规划（v1.0）

> **Oclix** = **Oculus**（视觉识别与翻译）+ **Click**（访达右键增强）  
> 面向中文 macOS 用户的原生一体化效率软件（中英双语，Apache-2.0 开源，macOS 15.0+，提供 Apple Silicon `arm64` 原生版与 `Universal` 通用版）。

---

## 1. 产品定位与核心原则

1. **三合一但不缝合**：右键管理（Click）、截图与 OCR（Oculus·OCR）、识图翻译（Oculus·Translate）三大模块可各自独立启停、按需申请权限，同时在高频场景深度打通：
   - **Finder → Oculus**：在访达右键选中图片或 PDF，直接执行「Oclix OCR 识别」或「Oclix 识图翻译」。
   - **一次框选、多种动作**：除独立快捷键直达外，提供统一框选悬浮工具条（OCR / 翻译 / 矩形・箭头・马赛克标注 / 贴图置顶 Pin / 复制截图 / 保存图片）。
   - **OCR ↔ 翻译无缝切换**：OCR 轻量浮条与结果编辑窗支持一键转翻译；翻译卡片支持一键复制纯文本与双击二次查词。
2. **原生、隐私、零依赖**：
   - 纯 Swift 6 + SwiftUI + AppKit + Apple Vision + ScreenCaptureKit + Translation + FinderSync + AVFoundation + DictionaryServices，零第三方运行时依赖，内存占用低、启动极速。
   - 默认 **100% 本地离线**（Vision OCR + Apple Translation + 系统词典 + 系统 TTS）；用户可按需配置 OpenAI 兼容 / DeepL / Google 在线翻译源。
3. **完全独立 Clean-room 实现**：参考 RClick、TRex、SnapTraTranslator 的优秀交互理念，所有源码从零独立编写，采用 **Apache-2.0** 协议开源。

---

## 2. 系统总体架构

```mermaid
flowchart TB
    subgraph Ext["Finder 进程空间（沙盒）"]
        FS["OclixFinderSync.appex<br/>FIFinderSync 菜单渲染"]
    end

    subgraph CLI["命令行 / 自动化入口"]
        OCLI["oclix CLI"]
        URL["oclix:// URL Scheme<br/>Shortcuts / Raycast / Alfred"]
    end

    subgraph App["Oclix.app 主进程（SwiftUI + AppKit）"]
        COORD["AppCoordinator<br/>全局协调中心"]
        IPC["OclixIPC<br/>DistributedNotificationCenter"]
        CFG["SharedConfigStore<br/>配置持久化 + JSON 备份"]
        L10N["L10n 中英双语热切换"]

        subgraph ModCapture["截图・标注・贴图"]
            SC["ScreenCaptureEngine<br/>ScreenCaptureKit 多屏 HiDPI"]
            OV["CaptureOverlayController<br/>冻结屏幕 / 放大镜 / 框选"]
            AN["AnnotationCanvas<br/>矩形 / 箭头 / 马赛克"]
            PIN["PinnedImageController<br/>贴图置顶悬浮窗"]
        end

        subgraph ModOCR["OCR 引擎"]
            VIS["VisionOCREngine<br/>文字 / 二维码 / 条码 / PDF / 自定义词库"]
            FMT["TextFormatting<br/>中文与 PDF 智能排版"]
            OCRUI["OCRResultToast & OCREditorPanel"]
        end

        subgraph ModTrans["识图翻译与学习"]
            HOV["HoverLookupMonitor<br/>单键悬停取词/句 + 划词翻译"]
            ATB["AppleTranslationBridge<br/>macOS 15 隐形 SwiftUI 会话桥接"]
            ONL["OnlineTranslationProvider<br/>OpenAI 兼容 / DeepL / Google"]
            DICT["DictionaryService<br/>DCSCopyTextDefinition + 音标词性"]
            TTS["SpeechService<br/>离线 TTS 美/英/中朗读"]
            TPOP["TranslationPopupPanel<br/>全屏浮窗 / 置顶 / 双击查词 / 生词本"]
        end

        subgraph ModRClick["右键动作执行器"]
            FAE["FinderActionExecutor<br/>外部 App / 模板新建 / 路径 / 彻底删除 / 隐藏 / 目录 / AirDrop / Shell"]
            SCAN["AppScanner<br/>自动发现终端 / IDE / 笔记 / 设计 App"]
        end

        subgraph ModUI["主控台・菜单栏・体检"]
            SB["StatusBarController<br/>支持拖拽图片识别"]
            DASH["DashboardView<br/>历史 / 生词本 / 模块总览"]
            SET["SettingsView<br/>全模块可视化设置"]
            PERM["PermissionManager<br/>权限与语言包一键体检"]
        end
    end

    FS <-->|"菜单快照同步 / 动作触发"| IPC
    OCLI -->|"URL Scheme / CLI 直调"| COORD
    URL --> COORD
    IPC <--> COORD
    COORD --> ModCapture
    COORD --> ModOCR
    COORD --> ModTrans
    COORD --> ModRClick
    COORD --> ModUI
    CFG <--> COORD
    L10N <--> ModUI
```

---

## 3. 关键技术难点与解决方案

### 3.1 无付费证书下的 FinderSync 跨进程配置同步
- macOS 要求 `.appex` 沙盒化，但未签入付费 Apple Developer Team ID 时 App Group 容器不可读写。
- **方案**：
  1. 主 App 持久化全部配置至 `~/Library/Application Support/Oclix/settings.json`，并维护一份精简 `FinderMenuSnapshot`（仅含菜单项名称、ID、分组、图标风格与开关状态）。
  2. 每次配置变更或扩展上线握手（Heartbeat/Hello）时，主 App 通过 `DistributedNotificationCenter` 的 `userInfo` 发送 JSON 菜单快照，FinderSync 收到后缓存在自身沙盒 `UserDefaults.standard` 中，**零权限崩溃、断联后仍可用缓存渲染菜单**。
  3. 当未来配置正式 Developer ID + App Group 时，同步无缝兼容共享容器。
- **外接磁盘保护**：监控 `/` 与动态挂载卷（监听 `NSWorkspace.didMountNotification` / `didUnmountNotification`），只提供右键菜单而不覆盖 `FIFinderSyncController` 徽标或驱动器图标。

### 3.2 macOS 15 `TranslationSession` 离屏桥接
- 在 macOS 15.0 SDK 中，`TranslationSession` 仅可通过 SwiftUI 的 `.translationTask(configuration)` 获得，无公开初始化方法。
- **方案**：主 App 启动后维护一个不可见、永不抢焦点的 1x1 `NSPanel`（`AppleTranslationBridge`），内部挂载带 `.translationTask` 的 SwiftUI 宿主视图；任意后台异步任务（悬停取词、框选翻译、Finder 右键翻译）通过 `async/await` 队列向桥接器提交文本与语言对，支持 `LanguageAvailability` 状态检测和一键触发系统语言包下载。

### 3.3 多显示器、HiDPI 缩放与全屏 Spaces 兼容
- 统一由 `ScreenCoordinateMapper` 在 AppKit 逻辑点（左下角原点）与 ScreenCaptureKit/CoreGraphics 像素坐标系（左上角原点）间精确换算，支持副屏负坐标和混合 1x/2x 缩放。
- 截图遮罩层为每块 `NSScreen` 分别创建独立全屏 `NSPanel`（`level = .screenSaver`，`collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`），并同时通过 `SCScreenshotManager.captureImage` 冻结所有屏幕画面，确保抓视频字幕、全屏应用和瞬态菜单不抖动、不切桌面。
- 翻译气泡、OCR 浮条、贴图置顶窗统一使用 `.nonactivatingPanel` + `.canJoinAllSpaces` + `.fullScreenAuxiliary`，并在屏幕边缘自动避让防裁切。

### 3.4 全局快捷键防冲突 & 单键悬停取词
- 组合快捷键（如 `⌥⇧O` OCR、`⌥⇧T` 框选翻译、`⌥⇧A` 统一框选、`⌥⇧C` 剪贴板 OCR、`⌥⇧D` 划词翻译）使用 Carbon `RegisterEventHotKey` 注册，并内置高频冲突软件检测提示（微信截图、系统截图、Snipaste、Raycast、Spotlight 等）。
- 单键悬停翻译（默认 `Option` 长按/单次切换，可改 `Fn` / `Shift` / `Control` / `Command`）采用 `NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged)` + 光标周边小窗口截屏 + Apple Vision 定位光标最近词/句，结合 `AXUIElement` 选中文本优先提取实现“划词跳过 OCR”。

### 3.5 双架构打包（`arm64` 原生 + `Universal` 通用版）
- **本地与 CI 统一构建脚本** `scripts/build_app.sh`：
  - 使用 SwiftPM 编译 `OclixApp`、`OclixCLI`，并使用 `swiftc -application-extension -Xlinker -e -Xlinker _NSExtensionMain` 编译 `OclixFinderSync`；
  - 支持 `--arch arm64`、`--arch x86_64`、`--arch universal`（双架构编译后通过 `lipo -create` 合成胖二进制）；
  - 自动组装 `Oclix.app`（含 `Contents/PlugIns/OclixFinderSync.appex`、`Contents/MacOS/oclix`、`Contents/Resources/AppIcon.icns` 及内置模板文件）、执行 Ad-hoc 或 Developer ID 签名、并打包标准带 `/Applications` 软链的 `.dmg`。
- 同时提供 `project.yml`（XcodeGen）和 `.github/workflows/release.yml`（GitHub Actions macOS Runner 自动发布 `Oclix-<ver>-arm64.dmg` 与 `Oclix-<ver>-universal.dmg` 两个安装包 + SHA256 校验值）。

---

## 4. 模块与文件实施清单

| 阶段 | 目标产物 | 核心验收标准 |
|---|---|---|
| 1. 工程与核心库 | `Package.swift`、`project.yml`、`OclixCore`（配置、双语、IPC、排版、词典解析、生词导出、预设目录） | `swift test` 单元测试全部通过 |
| 2. 截图与标注引擎 | `ScreenCaptureEngine`、`CaptureOverlayController`、`AnnotationCanvas`、`CaptureToolbarView`、`PinnedImageController` | 多屏冻结选区、放大镜、矩形/箭头/马赛克标注、贴图置顶编译通过 |
| 3. OCR 与自动化 | `VisionOCREngine`、`OCRResultToast`、`OCREditorPanel`、`URLSchemeHandler`、`OclixCLI`、Raycast 脚本 | 文字+二维码+PDF OCR、静默浮条/编辑窗、CLI 可实测跑通 |
| 4. 识图翻译与学习 | `AppleTranslationBridge`、`OnlineTranslationProvider`、`DictionaryService`、`HoverLookupMonitor`、`SpeechService`、`TranslationPopupPanel` | 框选/悬停/划词三模式、离线+在线引擎、音标词性、TTS、生词本导出 |
| 5. 右键管理与扩展 | `FinderSyncController`（`.appex`）、`FinderActionExecutor`、`AppScanner`、合法 OOXML 空模板 | 8 类动作 + 右键图片/PDF OCR 与翻译 + 顶层/子菜单自定义 + 扩展可打包 |
| 6. 界面与体检体验 | `StatusBarController`、`DashboardView`、`SettingsView`、`RightClickSettingsView`、`HistoryAndVocabView`、`OnboardingPermissionView` | 中英双语实时切换、Dock 显隐切换、权限与语言包体检、配置导入导出 |
| 7. 图标、打包、文档与发布 | `AppIcon.icns`、`build_app.sh`、中英双语 README、Apache-2.0 LICENSE、Homebrew Cask、GitHub Actions | 本机成功编出 `arm64` & `Universal` 双 DMG，测试验证通过并推送至 `6667084/Oclix` |
