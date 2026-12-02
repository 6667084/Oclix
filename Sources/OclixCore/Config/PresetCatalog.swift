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
        .init(id: "tpl-pptx", nameZh: "PowerPoint 演示文稿 (.pptx)", nameEn: "PowerPoint Presentation (.pptx)", fileExtension: "pptx", builtInResourceName: "blank.pptx"),
        .init(id: "tpl-pages", nameZh: "Pages 文稿 (.pages)", nameEn: "Pages Document (.pages)", fileExtension: "pages", builtInResourceName: "blank.pages", isEnabled: false),
        .init(id: "tpl-numbers", nameZh: "Numbers 表格 (.numbers)", nameEn: "Numbers Spreadsheet (.numbers)", fileExtension: "numbers", builtInResourceName: "blank.numbers", isEnabled: false),
        .init(id: "tpl-key", nameZh: "Keynote 讲演 (.key)", nameEn: "Keynote Presentation (.key)", fileExtension: "key", builtInResourceName: "blank.key", isEnabled: false)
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
            isEnabled: true
        ),
        .init(
            id: "sh-http-server",
            name: "启动本地静态预览 / Serve Folder (HTTP 8000)",
            script: "cd \"$OCLIX_DIR\" && python3 -m http.server 8000",
            runInTerminal: true,
            placement: .submenu,
            isEnabled: false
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
