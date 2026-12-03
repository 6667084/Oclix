import Foundation

public struct AppPresetDefinition: Sendable {
    public let name: String
    public let bundleIdentifiers: [String]
    public let candidatePaths: [String]
    public let category: AppCategory
    public let isTerminal: Bool
    public let defaultPlacement: MenuPlacement
    public let symbolName: String

    public init(
        name: String,
        bundleIdentifiers: [String],
        candidatePaths: [String],
        category: AppCategory,
        isTerminal: Bool = false,
        defaultPlacement: MenuPlacement = .topLevel,
        symbolName: String
    ) {
        self.name = name
        self.bundleIdentifiers = bundleIdentifiers
        self.candidatePaths = candidatePaths
        self.category = category
        self.isTerminal = isTerminal
        self.defaultPlacement = defaultPlacement
        self.symbolName = symbolName
    }
}

public enum PresetCatalog {
    public static let knownApps: [AppPresetDefinition] = [
        // Terminals
        .init(
            name: "Terminal",
            bundleIdentifiers: ["com.apple.Terminal"],
            candidatePaths: ["/System/Applications/Utilities/Terminal.app"],
            category: .terminal,
            isTerminal: true,
            defaultPlacement: .topLevel,
            symbolName: "terminal"
        ),
        .init(
            name: "iTerm2",
            bundleIdentifiers: ["com.googlecode.iterm2"],
            candidatePaths: ["/Applications/iTerm.app"],
            category: .terminal,
            isTerminal: true,
            defaultPlacement: .topLevel,
            symbolName: "terminal.fill"
        ),
        .init(
            name: "Warp",
            bundleIdentifiers: ["dev.warp.Warp-Stable"],
            candidatePaths: ["/Applications/Warp.app"],
            category: .terminal,
            isTerminal: true,
            defaultPlacement: .topLevel,
            symbolName: "terminal"
        ),
        .init(
            name: "Ghostty",
            bundleIdentifiers: ["com.mitchellh.ghostty"],
            candidatePaths: ["/Applications/Ghostty.app"],
            category: .terminal,
            isTerminal: true,
            defaultPlacement: .topLevel,
            symbolName: "terminal"
        ),
        .init(
            name: "WezTerm",
            bundleIdentifiers: ["com.github.wez.wezterm"],
            candidatePaths: ["/Applications/WezTerm.app"],
            category: .terminal,
            isTerminal: true,
            defaultPlacement: .submenu,
            symbolName: "terminal"
        ),
        .init(
            name: "Alacritty",
            bundleIdentifiers: ["org.alacritty"],
            candidatePaths: ["/Applications/Alacritty.app"],
            category: .terminal,
            isTerminal: true,
            defaultPlacement: .submenu,
            symbolName: "terminal"
        ),

        // IDEs & Code Editors
        .init(
            name: "VS Code",
            bundleIdentifiers: ["com.microsoft.VSCode"],
            candidatePaths: ["/Applications/Visual Studio Code.app"],
            category: .ide,
            defaultPlacement: .topLevel,
            symbolName: "chevron.left.forwardslash.chevron.right"
        ),
        .init(
            name: "Cursor",
            bundleIdentifiers: ["com.todesktop.230313mzl4w4u92"],
            candidatePaths: ["/Applications/Cursor.app"],
            category: .ide,
            defaultPlacement: .topLevel,
            symbolName: "sparkles"
        ),
        .init(
            name: "Windsurf",
            bundleIdentifiers: ["com.exafunction.windsurf"],
            candidatePaths: ["/Applications/Windsurf.app"],
            category: .ide,
            defaultPlacement: .topLevel,
            symbolName: "wind"
        ),
        .init(
            name: "Trae",
            bundleIdentifiers: ["com.trae.app", "cn.trae.app"],
            candidatePaths: ["/Applications/Trae.app"],
            category: .ide,
            defaultPlacement: .topLevel,
            symbolName: "chevron.left.forwardslash.chevron.right"
        ),
        .init(
            name: "Zed",
            bundleIdentifiers: ["dev.zed.Zed"],
            candidatePaths: ["/Applications/Zed.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "bolt.horizontal"
        ),
        .init(
            name: "Xcode",
            bundleIdentifiers: ["com.apple.dt.Xcode"],
            candidatePaths: ["/Applications/Xcode.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "hammer"
        ),
        .init(
            name: "IntelliJ IDEA",
            bundleIdentifiers: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"],
            candidatePaths: ["/Applications/IntelliJ IDEA.app", "/Applications/IntelliJ IDEA CE.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "curlybraces"
        ),
        .init(
            name: "PyCharm",
            bundleIdentifiers: ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"],
            candidatePaths: ["/Applications/PyCharm.app", "/Applications/PyCharm CE.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "curlybraces"
        ),
        .init(
            name: "WebStorm",
            bundleIdentifiers: ["com.jetbrains.WebStorm"],
            candidatePaths: ["/Applications/WebStorm.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "curlybraces"
        ),
        .init(
            name: "GoLand",
            bundleIdentifiers: ["com.jetbrains.goland"],
            candidatePaths: ["/Applications/GoLand.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "curlybraces"
        ),
        .init(
            name: "CLion",
            bundleIdentifiers: ["com.jetbrains.CLion"],
            candidatePaths: ["/Applications/CLion.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "curlybraces"
        ),
        .init(
            name: "Android Studio",
            bundleIdentifiers: ["com.google.android.studio"],
            candidatePaths: ["/Applications/Android Studio.app"],
            category: .ide,
            defaultPlacement: .submenu,
            symbolName: "iphone"
        ),

        // Docs & Notes
        .init(
            name: "Typora",
            bundleIdentifiers: ["abnerworks.Typora"],
            candidatePaths: ["/Applications/Typora.app"],
            category: .notes,
            defaultPlacement: .submenu,
            symbolName: "doc.richtext"
        ),
        .init(
            name: "Obsidian",
            bundleIdentifiers: ["md.obsidian"],
            candidatePaths: ["/Applications/Obsidian.app"],
            category: .notes,
            defaultPlacement: .submenu,
            symbolName: "diamond"
        ),
        .init(
            name: "Sublime Text",
            bundleIdentifiers: ["com.sublimetext.4", "com.sublimetext.3"],
            candidatePaths: ["/Applications/Sublime Text.app"],
            category: .notes,
            defaultPlacement: .submenu,
            symbolName: "doc.plaintext"
        ),
        .init(
            name: "CotEditor",
            bundleIdentifiers: ["com.coteditor.CotEditor"],
            candidatePaths: ["/Applications/CotEditor.app"],
            category: .notes,
            defaultPlacement: .submenu,
            symbolName: "doc.text"
        ),

        // Design & Media
        .init(
            name: "Adobe Photoshop",
            bundleIdentifiers: ["com.adobe.Photoshop"],
            candidatePaths: [
                "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app",
                "/Applications/Adobe Photoshop 2025/Adobe Photoshop 2025.app",
                "/Applications/Adobe Photoshop 2024/Adobe Photoshop 2024.app"
            ],
            category: .design,
            defaultPlacement: .submenu,
            symbolName: "paintbrush"
        ),
        .init(
            name: "Figma",
            bundleIdentifiers: ["com.figma.Desktop"],
            candidatePaths: ["/Applications/Figma.app"],
            category: .design,
            defaultPlacement: .submenu,
            symbolName: "square.on.circle"
        ),
        .init(
            name: "Preview",
            bundleIdentifiers: ["com.apple.Preview"],
            candidatePaths: ["/System/Applications/Preview.app"],
            category: .design,
            defaultPlacement: .submenu,
            symbolName: "eye"
        ),
        .init(
            name: "IINA",
            bundleIdentifiers: ["com.colliderli.iina"],
            candidatePaths: ["/Applications/IINA.app"],
            category: .design,
            defaultPlacement: .submenu,
            symbolName: "play.rectangle"
        )
    ]

    public static let defaultFileTemplates: [FileTemplateItem] = [
        .init(id: "tpl-txt", nameZh: "纯文本文档 (.txt)", nameEn: "Plain Text (.txt)", fileExtension: "txt", defaultContent: ""),
        .init(id: "tpl-md", nameZh: "Markdown 文档 (.md)", nameEn: "Markdown (.md)", fileExtension: "md", defaultContent: "# New Document\n\n"),
        .init(id: "tpl-json", nameZh: "JSON 文件 (.json)", nameEn: "JSON File (.json)", fileExtension: "json", defaultContent: "{\n  \n}\n"),
        .init(id: "tpl-docx", nameZh: "Word 文档 (.docx)", nameEn: "Word Document (.docx)", fileExtension: "docx", builtInResourceName: "blank.docx"),
        .init(id: "tpl-xlsx", nameZh: "Excel 表格 (.xlsx)", nameEn: "Excel Spreadsheet (.xlsx)", fileExtension: "xlsx", builtInResourceName: "blank.xlsx"),
        .init(id: "tpl-pptx", nameZh: "PowerPoint 演示文稿 (.pptx)", nameEn: "PowerPoint Presentation (.pptx)", fileExtension: "pptx", builtInResourceName: "blank.pptx")
    ]

    public static var defaultQuickFolders: [QuickFolderItem] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            .init(id: "qf-desktop", name: "Desktop / 桌面", path: "\(home)/Desktop", placement: .submenu, isEnabled: true),
            .init(id: "qf-downloads", name: "Downloads / 下载", path: "\(home)/Downloads", placement: .submenu, isEnabled: true),
            .init(id: "qf-documents", name: "Documents / 文稿", path: "\(home)/Documents", placement: .submenu, isEnabled: true)
        ]
    }

    public static let defaultShellActions: [CustomShellAction] = [
        .init(
            id: "sh-clean-dsstore",
            name: "清理当前目录 .DS_Store / Clean .DS_Store",
            script: "find \"$OCLIX_DIR\" -maxdepth 2 -name '.DS_Store' -delete",
            runInTerminal: false,
            placement: .submenu,
            contextScope: .foldersAndEmptySpace,
            isEnabled: true
        ),
        .init(
            id: "sh-http-server",
            name: "启动本地静态预览 / Serve Folder (127.0.0.1:8000)",
            script: "/usr/bin/python3 -I -m http.server 8000 --bind 127.0.0.1 --directory \"$OCLIX_DIR\"",
            runInTerminal: true,
            placement: .submenu,
            contextScope: .foldersAndEmptySpace,
            isEnabled: false
        )
    ]

    public struct ShellActionPreset: Identifiable, Sendable {
        public let id: String
        public let nameZh: String
        public let nameEn: String
        public let script: String
        public let runInTerminal: Bool
        public let contextScope: RightClickContextScope

        public func localizedName(language: AppLanguage) -> String {
            L10n.resolvedCode(for: language) == "zh-Hans" ? nameZh : nameEn
        }
    }

    public static let shellActionPresets: [ShellActionPreset] = [
        .init(
            id: "preset-zip",
            nameZh: "打包所选项目为 ZIP",
            nameEn: "Compress Selected to ZIP",
            script: "cd \"$OCLIX_DIR\" && /usr/bin/zip -r \"archive-$(date +%Y%m%d-%H%M%S).zip\" -- ${${(f)OCLIX_TARGETS}:t}",
            runInTerminal: false,
            contextScope: .itemsOnly
        ),
        .init(
            id: "preset-sha256",
            nameZh: "计算文件 SHA-256 并复制",
            nameEn: "Compute & Copy File SHA-256",
            script: "shasum -a 256 -- ${(f)OCLIX_TARGETS} | pbcopy",
            runInTerminal: false,
            contextScope: .filesOnly
        ),
        .init(
            id: "preset-du",
            nameZh: "终端查看目录占用大小",
            nameEn: "Inspect Folder Disk Usage in Terminal",
            script: "du -hd 1 \"$OCLIX_DIR\" 2>/dev/null | sort -hr | head -n 30",
            runInTerminal: true,
            contextScope: .foldersAndEmptySpace
        ),
        .init(
            id: "preset-git-status",
            nameZh: "终端查看 Git 状态",
            nameEn: "Check Git Status in Terminal",
            script: "cd \"$OCLIX_DIR\" && git status -sb && git log -n 5 --oneline",
            runInTerminal: true,
            contextScope: .foldersAndEmptySpace
        ),
        .init(
            id: "preset-clean-dsstore",
            nameZh: "清理当前目录 .DS_Store",
            nameEn: "Clean .DS_Store in Folder",
            script: "find \"$OCLIX_DIR\" -maxdepth 2 -name '.DS_Store' -delete",
            runInTerminal: false,
            contextScope: .foldersAndEmptySpace
        )
    ]

    public static let defaultBuiltInActions: [BuiltInActionConfig] = [
        .init(kind: .copyPath, isEnabled: true, placement: .topLevel),
        .init(kind: .copyFileName, isEnabled: true, placement: .submenu),
        .init(kind: .ocrImage, isEnabled: true, placement: .topLevel),
        .init(kind: .translateImage, isEnabled: true, placement: .topLevel),
        .init(kind: .toggleHidden, isEnabled: true, placement: .submenu),
        .init(kind: .airDrop, isEnabled: true, placement: .submenu),
        .init(kind: .directDelete, isEnabled: true, placement: .submenu)
    ]
}
