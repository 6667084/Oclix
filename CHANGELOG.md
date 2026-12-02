# Changelog / 更新日志

## [1.0.0] - 2026-12-02

### Added / 新增
- **一体化原生 macOS 15+ 架构**：纯 Swift 6 + SwiftUI + AppKit，菜单栏常驻并支持 Dock 图标与主控台窗口切换，中英双语实时热切换。
- **访达右键管理（OclixFinderSync）**：
  - 自动扫描内置 25+ 热门终端、IDE、文档与设计应用预设，支持终端父目录智能打开、参数与环境变量定制；
  - 新建常用文件（`.txt` / `.md` / `.json` / 标准 OOXML `.docx` / `.xlsx` / `.pptx` / 自定义模板）与自动重命名；
  - 复制完整路径、复制文件名、彻底删除（二次确认 / `Option` 免确认）、切换显示隐藏、隔空投送、常用目录收藏、自定义 Shell 脚本动作；
  - 右键选中图片/PDF 直出「Oclix OCR 识别文字」与「Oclix 识图翻译」联动项；
  - 支持顶层/子菜单自定义、原色/单色/无图标三种风格，安全覆盖外接卷与 iCloud Drive。
- **截图、标注、贴图与离线 OCR**：
  - ScreenCaptureKit 多显示器 HiDPI 精准对齐、冻结屏幕选区、8x 像素放大镜、全屏 Spaces 兼容；
  - 统一框选工具条，支持矩形、矢量箭头、CoreImage 马赛克标注、撤销与无边框贴图置顶（Pin）；
  - Apple Vision 离线文字/二维码/条码/多页 PDF/剪贴板/菜单栏拖拽识别、中文与 PDF 智能排版、自定义词库、轻量预览浮条与可编辑结果窗；
  - 内置 `oclix` 命令行工具、`oclix://` URL Scheme 与 Raycast 脚本命令。
- **识图与悬停翻译**：
  - 框选截图翻译、单键光标悬停取词/取句（按住持续 / 单次 / 短按保留）、划词翻译；
  - macOS 15 原生 Apple 离线翻译 + 系统本地词典音标与词性分组释义 + 离线 TTS 朗读，可选配置 OpenAI 兼容 / DeepL / Google 引擎；
  - 毛玻璃可置顶卡片、双击二次查词、生词本收藏与 TXT / CSV / Anki TSV 导出。
- **工程与分发**：
  - 可视化「权限与语言包体检」面板、本地历史记录与 JSON 全量配置导入导出；
  - 完整构建脚本与 GitHub Actions 流水线，同步产出 Apple Silicon 原生版（`arm64`）与通用版（`Universal`）双 DMG 安装包与 Homebrew Cask。
