import Foundation

public enum AppLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en

    public var id: String { rawValue }
}

public enum L10n {
    public static func resolvedCode(for language: AppLanguage) -> String {
        switch language {
        case .zhHans:
            return "zh-Hans"
        case .en:
            return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "zh-Hans"
            return preferred.lowercased().hasPrefix("zh") ? "zh-Hans" : "en"
        }
    }

    public static func tr(_ key: String, language: AppLanguage = .system) -> String {
        let code = resolvedCode(for: language)
        if code == "zh-Hans", let zh = zhStrings[key] {
            return zh
        }
        if let en = enStrings[key] {
            return en
        }
        return zhStrings[key] ?? key
    }

    public static func tr(_ key: String, language: AppLanguage = .system, _ args: CVarArg...) -> String {
        let format = tr(key, language: language)
        return String(format: format, arguments: args)
    }

    public static var allKeys: Set<String> {
        Set(zhStrings.keys).union(enStrings.keys)
    }

    public static var missingKeys: (missingInZh: [String], missingInEn: [String]) {
        let zhKeys = Set(zhStrings.keys)
        let enKeys = Set(enStrings.keys)
        return (
            missingInZh: Array(enKeys.subtracting(zhKeys)).sorted(),
            missingInEn: Array(zhKeys.subtracting(enKeys)).sorted()
        )
    }

    private static let zhStrings: [String: String] = [
        // App & Navigation
        "app.name": "Oclix",
        "app.tagline": "视觉识别、即时翻译与访达右键管理一体化效率工具",
        "nav.overview": "总览",
        "nav.history": "历史记录",
        "nav.vocabulary": "生词本",
        "nav.settings": "偏好设置",
        "nav.permissions": "权限体检",

        // Settings Tabs
        "settings.general": "通用与外观",
        "settings.modules": "模块开关",
        "settings.rightclick": "右键管理",
        "settings.ocr": "OCR 识别",
        "settings.translation": "识图翻译",
        "settings.shortcuts": "全局快捷键",
        "settings.permissions": "权限与语言包",
        "settings.backup": "备份与关于",

        // Menu bar
        "menu.unified_capture": "统一框选（OCR / 翻译 / 标注 / 贴图）",
        "menu.capture_ocr": "截图 OCR 识别",
        "menu.capture_translate": "截图识图翻译",
        "menu.clipboard_ocr": "识别剪贴板图片",
        "menu.selection_translate": "划词翻译",
        "menu.hover_translate": "光标悬停即时取词翻译",
        "menu.open_dashboard": "打开 Oclix 主控台",
        "menu.open_settings": "偏好设置…",
        "menu.permission_doctor": "权限与语言包体检…",
        "menu.recent_history": "最近记录",
        "menu.no_history": "暂无记录",
        "menu.drop_hint": "提示：可直接拖拽图片或 PDF 到菜单栏图标识别",
        "menu.quit": "退出 Oclix",

        // General Settings
        "general.language": "界面语言",
        "general.language.system": "跟随系统",
        "general.language.zh": "简体中文",
        "general.language.en": "English",
        "general.dock": "在程序坞（Dock）中显示图标",
        "general.dock.desc": "开启后可通过 Command+Tab 快速切回主控台；关闭则仅驻留菜单栏。",
        "general.launch_at_login": "开机登录时自动启动",
        "general.appearance": "外观主题",
        "general.appearance.system": "跟随系统",
        "general.appearance.light": "浅色",
        "general.appearance.dark": "深色",
        "general.history_enabled": "保存本地 OCR 与翻译历史记录",
        "general.history_retention": "历史自动保留天数",
        "general.history_retention.forever": "永久保留",
        "general.history_retention.days": "%d 天",

        // Modules
        "module.rightclick": "访达右键管理（Click）",
        "module.rightclick.desc": "自定义右键菜单：外部应用打开、新建文件模板、复制路径、彻底删除、常用目录、自定义 Shell 及直接 OCR/翻译图片与 PDF。",
        "module.ocr": "截图与 OCR 识别（Oculus·OCR）",
        "module.ocr.desc": "基于 Apple Vision 的本地离线文字/二维码/条形码与 PDF 识别，附带冻结屏幕框选、截图标注与贴图置顶。",
        "module.translation": "识图与悬停翻译（Oculus·Translate）",
        "module.translation.desc": "支持框选翻译、单键悬停取词/句、划词翻译、系统词典音标释义、离线发音与生词本导出。",

        // Right-Click Actions & UI
        "rc.submenu_title": "Oclix",
        "rc.open_with": "用以下应用打开",
        "rc.new_file": "新建文件",
        "rc.quick_folders": "常用目录直达",
        "rc.custom_shell": "自定义脚本动作",
        "rc.action.copy_path": "复制完整路径",
        "rc.action.copy_filename": "复制文件名",
        "rc.action.direct_delete": "彻底删除（跳过废纸篓）",
        "rc.action.direct_delete_immediate": "彻底删除（免确认）",
        "rc.action.toggle_hidden": "切换显示/隐藏文件",
        "rc.action.airdrop": "隔空投送（AirDrop）",
        "rc.action.ocr_image": "Oclix OCR 识别文字",
        "rc.action.translate_image": "Oclix 识图翻译",
        "rc.icon_style": "菜单图标风格",
        "rc.icon_style.original": "应用原色图标",
        "rc.icon_style.monochrome": "简约单色符号",
        "rc.icon_style.none": "不显示图标",
        "rc.placement.top": "顶层直出",
        "rc.placement.submenu": "收进 Oclix 子菜单",
        "rc.scan_apps": "重新扫描本机已安装应用",
        "rc.add_app": "添加应用…",
        "rc.add_folder": "添加常用目录…",
        "rc.add_template": "添加自定义模板…",
        "rc.add_shell": "添加 Shell 动作",
        "rc.sync_finder": "同步菜单配置到访达扩展",
        "rc.delete_confirm.title": "确定要彻底删除所选项目吗？",
        "rc.delete_confirm.message": "以下 %d 个项目将被永久移除且无法从废纸篓恢复：\n%@",
        "rc.delete_confirm.ok": "彻底删除",
        "rc.delete_confirm.cancel": "取消",
        "rc.new_file.default_name": "未命名",

        // Capture Toolbar & Annotation
        "capture.hint": "拖拽框选区域 · ESC 取消 · 右键取消 · 空格切换整屏",
        "capture.ocr": "OCR 识别",
        "capture.translate": "识图翻译",
        "capture.rect": "矩形",
        "capture.arrow": "箭头",
        "capture.mosaic": "马赛克",
        "capture.undo": "撤销",
        "capture.pin": "贴图置顶",
        "capture.copy": "复制截图",
        "capture.save": "保存",
        "capture.cancel": "取消",
        "capture.saved": "截图已保存",
        "capture.copied": "截图已复制到剪贴板",

        // Pin Window
        "pin.ocr": "OCR 识别文字",
        "pin.translate": "识图翻译",
        "pin.copy": "复制图片",
        "pin.save": "另存为…",
        "pin.opacity": "透明度",
        "pin.close": "关闭贴图",

        // OCR Settings & UI
        "ocr.feedback_mode": "识别完成后交互模式",
        "ocr.feedback.toast": "静默进剪贴板 + 轻量预览浮条（推荐）",
        "ocr.feedback.silent": "纯静默进剪贴板（无浮窗打扰）",
        "ocr.feedback.popup": "直接弹出可编辑结果窗口",
        "ocr.formatting_mode": "中文 / PDF 智能排版",
        "ocr.formatting.smart": "智能合并段落（去除 PDF 硬换行）",
        "ocr.formatting.preserve": "保持原始逐行换行",
        "ocr.formatting.compact": "合并为单行文本",
        "ocr.space_cleanup": "智能规范中英文空格",
        "ocr.freeze_screen": "截图框选时自动冻结屏幕（抓视频字幕/瞬态菜单）",
        "ocr.qr_barcode": "自动检测二维码与条形码",
        "ocr.qr_auto_open": "识别出单个网址二维码时提示一键打开",
        "ocr.languages": "优先识别语言",
        "ocr.custom_words": "自定义专业词库（每行一个词，提高术语准确率）",
        "ocr.engine": "OCR 引擎",
        "ocr.engine.vision": "Apple Vision（本地离线，推荐）",
        "ocr.engine.custom_note": "架构已预留多引擎插件接口，后续可扩展 Tesseract 与视觉大模型公式/表格识别。",
        "ocr.copied_badge": "已复制 %d 字",
        "ocr.no_text": "未在选区中识别到文字",
        "ocr.open_editor": "展开编辑",
        "ocr.send_translate": "一键翻译",
        "ocr.open_url": "打开链接",
        "ocr.copy_all": "复制全文",
        "ocr.close": "关闭",

        // Translation Settings & UI
        "trans.engine": "翻译引擎",
        "trans.engine.apple": "Apple 系统离线翻译（macOS 15+，免费无上传）",
        "trans.engine.openai": "OpenAI 兼容接口（DeepSeek / GPT / Claude / Ollama）",
        "trans.engine.deepl": "DeepL API",
        "trans.engine.google": "Google 网页翻译",
        "trans.direction": "语言方向",
        "trans.direction.auto": "智能中英互译（外文→中文，中文→英文）",
        "trans.direction.fixed": "固定源语言 → 目标语言",
        "trans.hover.enable": "启用光标悬停即时取词 / 取句翻译",
        "trans.hover.key": "悬停触发修饰键",
        "trans.hover.mode": "悬停交互模式",
        "trans.hover.mode.hold": "按住持续跟随翻译（松手关闭）",
        "trans.hover.mode.tap": "单次触发（卡片可交互复制）",
        "trans.hover.mode.sticky": "短按保留卡片（移开鼠标关闭）",
        "trans.selection.enable": "启用划词翻译（已选中文本时跳过 OCR 直接翻译）",
        "trans.tts.auto": "翻译单词后自动朗读发音",
        "trans.tts.accent": "英语朗读口音",
        "trans.tts.us": "美式英语",
        "trans.tts.uk": "英式英语",
        "trans.tts.auto_accent": "自动",
        "trans.dict.enable": "单词模式附带音标与本地词典词性释义",
        "trans.popup.translating": "正在翻译…",
        "trans.popup.source": "原文",
        "trans.popup.result": "译文",
        "trans.popup.dictionary": "词典释义",
        "trans.popup.pin": "图钉置顶",
        "trans.popup.speak": "朗读发音",
        "trans.popup.save_vocab": "加入生词本",
        "trans.popup.saved_vocab": "已收藏",
        "trans.popup.copy_source": "复制原文",
        "trans.popup.copy_result": "复制译文",
        "trans.popup.double_click_hint": "双击任意单词可二次查词",
        "trans.popup.download_lang_pack": "下载系统离线语言包",
        "trans.lang_pack_missing": "尚未下载对应的 macOS 系统离线翻译语言包，请点击下方按钮下载或前往「系统设置 → 通用 → 语言与地区 → 翻译语言」。",

        // Shortcuts
        "shortcut.capture_ocr": "截图 OCR 识别",
        "shortcut.capture_translate": "截图识图翻译",
        "shortcut.unified_capture": "统一框选工具条",
        "shortcut.clipboard_ocr": "识别剪贴板图片",
        "shortcut.selection_translate": "划词翻译",
        "shortcut.toggle_hover": "开关悬停取词翻译",
        "shortcut.record": "点击录制快捷键",
        "shortcut.recording": "请按下组合键（ESC 取消）…",
        "shortcut.reset": "恢复默认",
        "shortcut.conflict_warning": "可能与「%@」快捷键冲突",

        // Permissions
        "perm.title": "权限与环境体检",
        "perm.subtitle": "Oclix 按需使用系统能力，所有本地识别均在您的 Mac 上离线完成。",
        "perm.screen_recording": "屏幕录制权限",
        "perm.screen_recording.desc": "用于截图框选、OCR 识别与悬停屏幕取词。",
        "perm.accessibility": "辅助功能权限",
        "perm.accessibility.desc": "用于全局悬停单键监听、划词提取以及访达新建文件自动重命名。",
        "perm.finder_ext": "访达右键扩展（FinderSync）",
        "perm.finder_ext.desc": "在系统设置启用 Oclix 扩展后即可在访达右键显示自定义菜单。",
        "perm.lang_pack": "macOS 15 离线翻译语言包（中 ↔ 英）",
        "perm.lang_pack.desc": "离线免费翻译必需；若未安装可一键触发系统下载。",
        "perm.status.granted": "已就绪",
        "perm.status.missing": "未授权 / 未启用",
        "perm.status.downloadable": "待下载语言包",
        "perm.open_settings": "前往系统设置",
        "perm.refresh": "重新检测",
        "perm.enable_finder_ext": "一键尝试启用扩展",

        // History & Vocab
        "history.search": "搜索历史记录…",
        "history.clear": "清空全部历史",
        "history.all": "全部",
        "history.ocr": "OCR",
        "history.translate": "翻译",
        "history.qr": "二维码",
        "vocab.search": "搜索生词…",
        "vocab.export_txt": "导出 TXT",
        "vocab.export_csv": "导出 CSV",
        "vocab.export_anki": "导出 Anki TSV",
        "vocab.empty": "生词本为空，可在翻译卡片中点击星标收藏。",

        // Backup & About
        "backup.export": "导出全部配置（JSON）",
        "backup.import": "导入配置（JSON）",
        "backup.reset": "恢复出厂默认配置",
        "backup.exported": "配置已成功导出",
        "backup.imported": "配置已成功导入并生效",
        "about.version": "版本 %@",
        "about.license": "开源协议：Apache-2.0",
        "about.repo": "GitHub 仓库：github.com/6667084/Oclix",
        "about.architecture": "运行架构：%@",

        // Common
        "common.copy": "复制",
        "common.delete": "删除",
        "common.edit": "编辑",
        "common.done": "完成",
        "common.cancel": "取消",
        "common.ok": "确定",
        "common.enabled": "已启用",
        "common.disabled": "已停用"
    ]

    private static let enStrings: [String: String] = [
        // App & Navigation
        "app.name": "Oclix",
        "app.tagline": "All-in-one native macOS OCR, visual translation & Finder right-click enhancer",
        "nav.overview": "Overview",
        "nav.history": "History",
        "nav.vocabulary": "Vocabulary",
        "nav.settings": "Settings",
        "nav.permissions": "Permissions",

        // Settings Tabs
        "settings.general": "General",
        "settings.modules": "Modules",
        "settings.rightclick": "Right-Click",
        "settings.ocr": "OCR",
        "settings.translation": "Translation",
        "settings.shortcuts": "Shortcuts",
        "settings.permissions": "Permissions & Packs",
        "settings.backup": "Backup & About",

        // Menu bar
        "menu.unified_capture": "Unified Capture (OCR / Translate / Annotate / Pin)",
        "menu.capture_ocr": "Capture & OCR Text",
        "menu.capture_translate": "Capture & Translate",
        "menu.clipboard_ocr": "OCR Image from Clipboard",
        "menu.selection_translate": "Translate Selected Text",
        "menu.hover_translate": "Hover Instant Translation",
        "menu.open_dashboard": "Open Oclix Dashboard",
        "menu.open_settings": "Settings…",
        "menu.permission_doctor": "Permission & Language Check…",
        "menu.recent_history": "Recent Activity",
        "menu.no_history": "No recent items",
        "menu.drop_hint": "Tip: Drag & drop images or PDFs onto the menu bar icon",
        "menu.quit": "Quit Oclix",

        // General Settings
        "general.language": "Interface Language",
        "general.language.system": "Follow System",
        "general.language.zh": "简体中文",
        "general.language.en": "English",
        "general.dock": "Show Icon in Dock",
        "general.dock.desc": "Enable to switch to the Dashboard via Command+Tab; disable to live quietly in the menu bar.",
        "general.launch_at_login": "Launch Oclix at Login",
        "general.appearance": "Appearance",
        "general.appearance.system": "System",
        "general.appearance.light": "Light",
        "general.appearance.dark": "Dark",
        "general.history_enabled": "Keep Local OCR & Translation History",
        "general.history_retention": "Auto-clean History After",
        "general.history_retention.forever": "Forever",
        "general.history_retention.days": "%d Days",

        // Modules
        "module.rightclick": "Finder Right-Click Manager (Click)",
        "module.rightclick.desc": "Enhance Finder context menus with external apps, file templates, copy path/name, direct delete, pinned folders, custom shell actions, and direct OCR/translate on images & PDFs.",
        "module.ocr": "Capture & OCR (Oculus·OCR)",
        "module.ocr.desc": "Offline Apple Vision text, QR/barcode & PDF recognition with frozen-screen capture, lightweight annotation, and pinned screenshots.",
        "module.translation": "Visual & Hover Translation (Oculus·Translate)",
        "module.translation.desc": "Region translation, single-key hover lookup, selection translation, native dictionary phonetics, offline TTS, and vocabulary export.",

        // Right-Click Actions & UI
        "rc.submenu_title": "Oclix",
        "rc.open_with": "Open With",
        "rc.new_file": "New File",
        "rc.quick_folders": "Quick Folders",
        "rc.custom_shell": "Custom Shell Actions",
        "rc.action.copy_path": "Copy Full Path",
        "rc.action.copy_filename": "Copy File Name",
        "rc.action.direct_delete": "Delete Directly (Bypass Trash)",
        "rc.action.direct_delete_immediate": "Delete Directly (No Prompt)",
        "rc.action.toggle_hidden": "Toggle Hidden Visibility",
        "rc.action.airdrop": "Share via AirDrop",
        "rc.action.ocr_image": "Oclix OCR Text",
        "rc.action.translate_image": "Oclix Visual Translate",
        "rc.icon_style": "Menu Icon Style",
        "rc.icon_style.original": "Original App Icons",
        "rc.icon_style.monochrome": "Monochrome SF Symbols",
        "rc.icon_style.none": "No Icons",
        "rc.placement.top": "Top-Level Menu",
        "rc.placement.submenu": "Inside Oclix Submenu",
        "rc.scan_apps": "Rescan Installed Apps",
        "rc.add_app": "Add App…",
        "rc.add_folder": "Add Quick Folder…",
        "rc.add_template": "Add Custom Template…",
        "rc.add_shell": "Add Shell Action",
        "rc.sync_finder": "Sync Menu to Finder Extension",
        "rc.delete_confirm.title": "Permanently Delete Selected Items?",
        "rc.delete_confirm.message": "The following %d item(s) will be deleted immediately without going to Trash:\n%@",
        "rc.delete_confirm.ok": "Delete Permanently",
        "rc.delete_confirm.cancel": "Cancel",
        "rc.new_file.default_name": "Untitled",

        // Capture Toolbar & Annotation
        "capture.hint": "Drag to select · ESC or Right-click to cancel · Space for full screen",
        "capture.ocr": "OCR",
        "capture.translate": "Translate",
        "capture.rect": "Rectangle",
        "capture.arrow": "Arrow",
        "capture.mosaic": "Mosaic",
        "capture.undo": "Undo",
        "capture.pin": "Pin",
        "capture.copy": "Copy Image",
        "capture.save": "Save",
        "capture.cancel": "Cancel",
        "capture.saved": "Screenshot saved",
        "capture.copied": "Screenshot copied to clipboard",

        // Pin Window
        "pin.ocr": "OCR Text",
        "pin.translate": "Translate",
        "pin.copy": "Copy Image",
        "pin.save": "Save As…",
        "pin.opacity": "Opacity",
        "pin.close": "Close Pin",

        // OCR Settings & UI
        "ocr.feedback_mode": "Post-OCR Feedback Mode",
        "ocr.feedback.toast": "Copy Silently + Lightweight Preview Bar (Recommended)",
        "ocr.feedback.silent": "Copy Silently Only (Zero Distraction)",
        "ocr.feedback.popup": "Always Open Editable Result Window",
        "ocr.formatting_mode": "CJK / PDF Smart Formatting",
        "ocr.formatting.smart": "Smart Paragraph Join (Remove PDF Hard Breaks)",
        "ocr.formatting.preserve": "Preserve Original Line Breaks",
        "ocr.formatting.compact": "Join into Single Line",
        "ocr.space_cleanup": "Normalize CJK & Latin Spacing",
        "ocr.freeze_screen": "Freeze Screen While Selecting (Video Subtitles / Transient Menus)",
        "ocr.qr_barcode": "Auto-Detect QR Codes & Barcodes",
        "ocr.qr_auto_open": "Offer Quick-Open for URL QR Codes",
        "ocr.languages": "Preferred Recognition Languages",
        "ocr.custom_words": "Custom Vocabulary (One Term Per Line)",
        "ocr.engine": "OCR Engine",
        "ocr.engine.vision": "Apple Vision (Local Offline, Recommended)",
        "ocr.engine.custom_note": "Extensible protocol ready for future Tesseract and VLM formula/table OCR plugins.",
        "ocr.copied_badge": "Copied %d chars",
        "ocr.no_text": "No text detected in selected region",
        "ocr.open_editor": "Edit",
        "ocr.send_translate": "Translate",
        "ocr.open_url": "Open Link",
        "ocr.copy_all": "Copy All",
        "ocr.close": "Close",

        // Translation Settings & UI
        "trans.engine": "Translation Engine",
        "trans.engine.apple": "Apple Offline Translation (macOS 15+, Private & Free)",
        "trans.engine.openai": "OpenAI-Compatible API (DeepSeek / GPT / Claude / Ollama)",
        "trans.engine.deepl": "DeepL API",
        "trans.engine.google": "Google Web Translate",
        "trans.direction": "Language Direction",
        "trans.direction.auto": "Auto ZH ↔ EN (Foreign → Chinese, Chinese → English)",
        "trans.direction.fixed": "Fixed Source → Target Pair",
        "trans.hover.enable": "Enable Cursor Hover Instant Translation",
        "trans.hover.key": "Hover Trigger Modifier Key",
        "trans.hover.mode": "Hover Interaction Mode",
        "trans.hover.mode.hold": "Hold to Follow Cursor (Release to Dismiss)",
        "trans.hover.mode.tap": "Single Tap (Interactive Card)",
        "trans.hover.mode.sticky": "Short Press Sticky (Move Mouse Away to Dismiss)",
        "trans.selection.enable": "Enable Selection Translate (Bypass OCR When Text Selected)",
        "trans.tts.auto": "Auto-Pronounce Words After Lookup",
        "trans.tts.accent": "English Pronunciation Accent",
        "trans.tts.us": "American English",
        "trans.tts.uk": "British English",
        "trans.tts.auto_accent": "Automatic",
        "trans.dict.enable": "Show Phonetics & Dictionary POS Definitions for Words",
        "trans.popup.translating": "Translating…",
        "trans.popup.source": "Source",
        "trans.popup.result": "Translation",
        "trans.popup.dictionary": "Dictionary",
        "trans.popup.pin": "Pin Window",
        "trans.popup.speak": "Pronounce",
        "trans.popup.save_vocab": "Save Word",
        "trans.popup.saved_vocab": "Saved",
        "trans.popup.copy_source": "Copy Source",
        "trans.popup.copy_result": "Copy Result",
        "trans.popup.double_click_hint": "Double-click any word to look it up",
        "trans.popup.download_lang_pack": "Download Offline Language Pack",
        "trans.lang_pack_missing": "macOS offline translation pack is not installed yet. Click below to download or open System Settings → General → Language & Region → Translation Languages.",

        // Shortcuts
        "shortcut.capture_ocr": "Capture & OCR",
        "shortcut.capture_translate": "Capture & Translate",
        "shortcut.unified_capture": "Unified Capture Toolbar",
        "shortcut.clipboard_ocr": "Clipboard Image OCR",
        "shortcut.selection_translate": "Selection Translate",
        "shortcut.toggle_hover": "Toggle Hover Lookup",
        "shortcut.record": "Click to Record",
        "shortcut.recording": "Press Shortcut (ESC to Cancel)…",
        "shortcut.reset": "Reset Defaults",
        "shortcut.conflict_warning": "May conflict with \"%@\"",

        // Permissions
        "perm.title": "Permissions & Environment Check",
        "perm.subtitle": "Oclix only requests permissions for enabled modules. Local OCR & Apple Translation run completely on-device.",
        "perm.screen_recording": "Screen Recording",
        "perm.screen_recording.desc": "Required for region capture, OCR, and hover screen lookup.",
        "perm.accessibility": "Accessibility",
        "perm.accessibility.desc": "Used for global single-key hover triggers, selected text extraction, and Finder auto-rename.",
        "perm.finder_ext": "Finder Right-Click Extension (FinderSync)",
        "perm.finder_ext.desc": "Enable Oclix in System Settings → Extensions to display custom Finder context menus.",
        "perm.lang_pack": "macOS 15 Offline Translation Pack (ZH ↔ EN)",
        "perm.lang_pack.desc": "Required for offline Apple Translation; click to trigger system download if missing.",
        "perm.status.granted": "Ready",
        "perm.status.missing": "Not Granted / Disabled",
        "perm.status.downloadable": "Pack Needs Download",
        "perm.open_settings": "Open System Settings",
        "perm.refresh": "Re-check",
        "perm.enable_finder_ext": "Attempt Auto-Enable",

        // History & Vocab
        "history.search": "Search history…",
        "history.clear": "Clear All History",
        "history.all": "All",
        "history.ocr": "OCR",
        "history.translate": "Translate",
        "history.qr": "QR",
        "vocab.search": "Search vocabulary…",
        "vocab.export_txt": "Export TXT",
        "vocab.export_csv": "Export CSV",
        "vocab.export_anki": "Export Anki TSV",
        "vocab.empty": "Your vocabulary list is empty. Star words inside translation cards to save them.",

        // Backup & About
        "backup.export": "Export All Settings (JSON)",
        "backup.import": "Import Settings (JSON)",
        "backup.reset": "Reset to Factory Defaults",
        "backup.exported": "Settings exported successfully",
        "backup.imported": "Settings imported and applied",
        "about.version": "Version %@",
        "about.license": "License: Apache-2.0",
        "about.repo": "GitHub: github.com/6667084/Oclix",
        "about.architecture": "Architecture: %@",

        // Common
        "common.copy": "Copy",
        "common.delete": "Delete",
        "common.edit": "Edit",
        "common.done": "Done",
        "common.cancel": "Cancel",
        "common.ok": "OK",
        "common.enabled": "Enabled",
        "common.disabled": "Disabled"
    ]
}
