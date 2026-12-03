import Darwin
import Foundation

public enum MenuIconStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case original
    case monochrome
    case none

    public var id: String { rawValue }
}

public enum MenuPlacement: String, Codable, CaseIterable, Sendable, Identifiable {
    case topLevel
    case submenu

    public var id: String { rawValue }
}

public enum TerminalOpenMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case automatic
    case parentFolder
    case selectedTarget

    public var id: String { rawValue }
}

public enum AppCategory: String, Codable, CaseIterable, Sendable {
    case terminal
    case ide
    case notes
    case design
    case custom
}

public enum ExternalAppContextMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case automatic
    case filesAndFolders
    case filesOnly
    case foldersOnly

    public var id: String { rawValue }
}

/// Fine-grained Finder context scope controlling where a right-click section or action appears.
public enum RightClickContextScope: String, Codable, CaseIterable, Sendable, Identifiable {
    case all
    case emptySpaceOnly
    case foldersAndEmptySpace
    case itemsOnly
    case filesOnly
    case foldersOnly

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .all: return "rc.scope.all"
        case .emptySpaceOnly: return "rc.scope.empty_space"
        case .foldersAndEmptySpace: return "rc.scope.folders_and_empty"
        case .itemsOnly: return "rc.scope.items_only"
        case .filesOnly: return "rc.scope.files_only"
        case .foldersOnly: return "rc.scope.folders_only"
        }
    }

    public func matches(
        hasExplicitItems: Bool,
        allSelectedAreFolders: Bool,
        allSelectedAreFiles: Bool,
        isSidebar: Bool = false
    ) -> Bool {
        if isSidebar {
            switch self {
            case .all, .foldersAndEmptySpace, .foldersOnly:
                return hasExplicitItems && allSelectedAreFolders
            case .emptySpaceOnly, .itemsOnly, .filesOnly:
                return false
            }
        }
        switch self {
        case .all:
            return true
        case .emptySpaceOnly:
            return !hasExplicitItems
        case .foldersAndEmptySpace:
            return !hasExplicitItems || allSelectedAreFolders
        case .itemsOnly:
            return hasExplicitItems
        case .filesOnly:
            return hasExplicitItems && allSelectedAreFiles
        case .foldersOnly:
            return hasExplicitItems && allSelectedAreFolders
        }
    }
}

/// Shared protection list preventing destructive or hidden-attribute Finder operations on critical OS/user roots.
public enum ProtectedPathPolicy {
    /// Resolves the true user home directory via POSIX `getpwuid` so sandboxed extensions (whose
    /// `FileManager.homeDirectoryForCurrentUser` points inside `~/Library/Containers/...`) apply the exact
    /// same home-directory protection as the unsandboxed host app.
    public static func realUserHomeDirectory() -> String {
        if let pw = getpwuid(getuid()), let dirPtr = pw.pointee.pw_dir {
            let path = String(cString: dirPtr)
            if !path.isEmpty {
                return URL(fileURLWithPath: path).standardizedFileURL.path
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    public static func isProtectedSystemPath(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        let realHome = realUserHomeDirectory()
        let processHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

        var forbidden: Set<String> = [
            "/", "/System", "/Applications", "/Library", "/Users", "/Volumes",
            "/bin", "/sbin", "/usr", "/etc", "/var", "/private", "/private/var", "/private/etc",
            realHome,
            "\(realHome)/Desktop", "\(realHome)/Documents", "\(realHome)/Downloads", "\(realHome)/Library"
        ]
        if processHome != realHome {
            forbidden.insert(processHome)
            forbidden.insert("\(processHome)/Desktop")
            forbidden.insert("\(processHome)/Documents")
            forbidden.insert("\(processHome)/Downloads")
            forbidden.insert("\(processHome)/Library")
        }
        if forbidden.contains(standardized) || forbidden.contains(resolved) {
            return true
        }
        if let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) {
            for vol in mounted {
                let volPath = vol.standardizedFileURL.path
                if standardized == volPath || resolved == volPath {
                    return true
                }
            }
        }
        return false
    }
}

public enum AppContextCapabilityDetector {
    private static let knownFolderCapableBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
        "org.alacritty",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf",
        "com.trae.app",
        "cn.trae.app",
        "dev.zed.Zed",
        "dev.zcode.app",
        "com.google.antigravity",
        "com.apple.dt.Xcode",
        "com.jetbrains.intellij",
        "com.jetbrains.intellij.ce",
        "com.jetbrains.pycharm",
        "com.jetbrains.pycharm.ce",
        "com.jetbrains.WebStorm",
        "com.jetbrains.goland",
        "com.jetbrains.CLion",
        "com.jetbrains.rider",
        "com.jetbrains.PhpStorm",
        "com.jetbrains.rubymine",
        "com.jetbrains.datagrip",
        "com.google.android.studio",
        "abnerworks.Typora",
        "md.obsidian",
        "com.sublimetext.4",
        "com.sublimetext.3",
        "com.coteditor.CotEditor",
        "com.panic.Nova",
        "com.barebones.bbedit",
        "com.DanPristupov.Fork",
        "com.fournova.Tower3",
        "com.github.GitHubClient",
        "com.torusknot.SourceTreeNotMAS",
        "com.panic.Transmit",
        "com.apple.finder"
    ]

    private static let knownFileOnlyBundleIDPrefixes: [String] = [
        "com.adobe.Photoshop",
        "com.adobe.illustrator",
        "com.adobe.InDesign",
        "com.adobe.PremierePro",
        "com.adobe.AfterEffects",
        "com.adobe.Lightroom",
        "com.adobe.Acrobat",
        "com.adobe.Reader",
        "com.figma.Desktop",
        "com.bohemiancoding.sketch3",
        "com.seriflabs.affinity",
        "com.pixelmatorteam.",
        "com.apple.Preview",
        "com.apple.TextEdit",
        "com.apple.iWork.",
        "com.microsoft.Word",
        "com.microsoft.Excel",
        "com.microsoft.Powerpoint",
        "com.kingsoft.wpsoffice",
        "asc.onlyoffice.",
        "com.colliderli.iina",
        "org.videolan.vlc",
        "com.apple.QuickTimePlayerX",
        "com.apple.Safari",
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.brave.Browser"
    ]

    /// Infers whether an external app can meaningfully open a folder / empty directory background.
    /// Uses preset metadata + curated bundle ID rules + `Contents/Info.plist` `CFBundleDocumentTypes` inspection.
    public static func supportsFolderContext(for app: ExternalAppItem) -> Bool {
        if app.isTerminal || app.category == .terminal || app.category == .ide || app.category == .notes {
            return true
        }
        if app.category == .design {
            return false
        }

        let bid = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bid.isEmpty {
            if knownFolderCapableBundleIDs.contains(bid) {
                return true
            }
            if knownFileOnlyBundleIDPrefixes.contains(where: { bid.hasPrefix($0) }) {
                return false
            }
        }

        let lowerName = app.name.lowercased()
        if lowerName.contains("photoshop") || lowerName.contains("figma") || lowerName.contains("sketch")
            || lowerName.contains("preview") || lowerName.contains("textedit") || lowerName.contains("illustrator") {
            return false
        }

        return infoPlistDeclaresFolderSupport(appPath: app.appPath)
    }

    public static func resolvedVisibility(for app: ExternalAppItem) -> (showsInFile: Bool, showsInFolder: Bool) {
        switch app.contextMode {
        case .filesAndFolders:
            return (true, true)
        case .filesOnly:
            return (true, false)
        case .foldersOnly:
            return (false, true)
        case .automatic:
            return (true, supportsFolderContext(for: app))
        }
    }

    public static func infoPlistDeclaresFolderSupport(appPath: String) -> Bool {
        let plistURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let docTypes = plist["CFBundleDocumentTypes"] as? [[String: Any]] else {
            return false
        }
        for dt in docTypes {
            if let role = (dt["CFBundleTypeRole"] as? String)?.lowercased(), role == "none" {
                continue
            }
            if let utis = dt["LSItemContentTypes"] as? [String] {
                if utis.contains("public.folder") || utis.contains("public.directory") {
                    return true
                }
            }
            if let osTypes = dt["CFBundleTypeOSTypes"] as? [String] {
                if osTypes.contains("fold") {
                    return true
                }
            }
        }
        return false
    }
}

public struct ExternalAppItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var bundleIdentifier: String
    public var appPath: String
    public var arguments: String
    public var argumentsList: [String]
    public var environmentVariables: [String: String]
    public var category: AppCategory
    public var isTerminal: Bool
    public var terminalOpenMode: TerminalOpenMode
    public var contextMode: ExternalAppContextMode
    public var placement: MenuPlacement
    public var isEnabled: Bool
    public var symbolName: String

    public init(
        id: String = UUID().uuidString,
        name: String,
        bundleIdentifier: String,
        appPath: String,
        arguments: String = "",
        argumentsList: [String] = [],
        environmentVariables: [String: String] = [:],
        category: AppCategory = .custom,
        isTerminal: Bool = false,
        terminalOpenMode: TerminalOpenMode = .automatic,
        contextMode: ExternalAppContextMode = .automatic,
        placement: MenuPlacement = .topLevel,
        isEnabled: Bool = true,
        symbolName: String = "app.dashed"
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.appPath = appPath
        self.arguments = arguments
        self.argumentsList = argumentsList
        self.environmentVariables = environmentVariables
        self.category = category
        self.isTerminal = isTerminal
        self.terminalOpenMode = terminalOpenMode
        self.contextMode = contextMode
        self.placement = placement
        self.isEnabled = isEnabled
        self.symbolName = symbolName
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, bundleIdentifier, appPath, arguments, argumentsList
        case environmentVariables, category, isTerminal, terminalOpenMode, contextMode
        case placement, isEnabled, symbolName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decode(String.self, forKey: .name)
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier) ?? ""
        appPath = try c.decode(String.self, forKey: .appPath)
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        argumentsList = try c.decodeIfPresent([String].self, forKey: .argumentsList) ?? []
        environmentVariables = try c.decodeIfPresent([String: String].self, forKey: .environmentVariables) ?? [:]
        category = try c.decodeIfPresent(AppCategory.self, forKey: .category) ?? .custom
        isTerminal = try c.decodeIfPresent(Bool.self, forKey: .isTerminal) ?? false
        terminalOpenMode = try c.decodeIfPresent(TerminalOpenMode.self, forKey: .terminalOpenMode) ?? .automatic
        contextMode = try c.decodeIfPresent(ExternalAppContextMode.self, forKey: .contextMode) ?? .automatic
        placement = try c.decodeIfPresent(MenuPlacement.self, forKey: .placement) ?? .topLevel
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "app.dashed"
    }

    /// Resolves structured argument list, migrating legacy string arguments via quote-aware parser.
    public func resolvedArguments() throws -> [String] {
        if !argumentsList.isEmpty {
            return argumentsList
        }
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return try ShellArgumentParser.parse(trimmed)
    }
}

public struct FileTemplateItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var nameZh: String
    public var nameEn: String
    public var fileExtension: String
    public var builtInResourceName: String?
    public var customTemplatePath: String?
    public var defaultContent: String
    public var isEnabled: Bool
    public var autoRename: Bool

    public init(
        id: String = UUID().uuidString,
        nameZh: String,
        nameEn: String,
        fileExtension: String,
        builtInResourceName: String? = nil,
        customTemplatePath: String? = nil,
        defaultContent: String = "",
        isEnabled: Bool = true,
        autoRename: Bool = true
    ) {
        self.id = id
        self.nameZh = nameZh
        self.nameEn = nameEn
        self.fileExtension = fileExtension
        self.builtInResourceName = builtInResourceName
        self.customTemplatePath = customTemplatePath
        self.defaultContent = defaultContent
        self.isEnabled = isEnabled
        self.autoRename = autoRename
    }

    public func localizedName(language: AppLanguage) -> String {
        L10n.resolvedCode(for: language) == "zh-Hans" ? nameZh : nameEn
    }
}

public struct QuickFolderItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var placement: MenuPlacement
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        path: String,
        placement: MenuPlacement = .submenu,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.placement = placement
        self.isEnabled = isEnabled
    }
}

public struct CustomShellAction: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var script: String
    public var runInTerminal: Bool
    public var placement: MenuPlacement
    public var contextScope: RightClickContextScope
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        script: String,
        runInTerminal: Bool = false,
        placement: MenuPlacement = .submenu,
        contextScope: RightClickContextScope = .all,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.script = script
        self.runInTerminal = runInTerminal
        self.placement = placement
        self.contextScope = contextScope
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, script, runInTerminal, placement, contextScope, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decode(String.self, forKey: .name)
        script = try c.decode(String.self, forKey: .script)
        runInTerminal = try c.decodeIfPresent(Bool.self, forKey: .runInTerminal) ?? false
        placement = try c.decodeIfPresent(MenuPlacement.self, forKey: .placement) ?? .submenu
        contextScope = try c.decodeIfPresent(RightClickContextScope.self, forKey: .contextScope) ?? .all
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

public enum BuiltInActionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case copyPath
    case copyFileName
    case directDelete
    case toggleHidden
    case airDrop
    case ocrImage
    case translateImage

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .copyPath: return "rc.action.copy_path"
        case .copyFileName: return "rc.action.copy_filename"
        case .directDelete: return "rc.action.direct_delete"
        case .toggleHidden: return "rc.action.toggle_hidden"
        case .airDrop: return "rc.action.airdrop"
        case .ocrImage: return "rc.action.ocr_image"
        case .translateImage: return "rc.action.translate_image"
        }
    }

    public var symbolName: String {
        switch self {
        case .copyPath: return "doc.on.clipboard"
        case .copyFileName: return "textformat.abc"
        case .directDelete: return "trash.slash"
        case .toggleHidden: return "eye.slash"
        case .airDrop: return "airplayaudio"
        case .ocrImage: return "text.viewfinder"
        case .translateImage: return "translate"
        }
    }
}

public enum RightClickSectionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case visualBridge
    case externalApps
    case newFile
    case builtInActions
    case quickFolders
    case customShell

    public var id: String { rawValue }

    public static let defaultOrder: [RightClickSectionKind] = [
        .visualBridge,
        .externalApps,
        .newFile,
        .builtInActions,
        .quickFolders,
        .customShell
    ]

    public var localizationKey: String {
        switch self {
        case .visualBridge: return "rc.section.visual_bridge"
        case .externalApps: return "rc.open_with"
        case .newFile: return "rc.new_file"
        case .builtInActions: return "rc.builtin_actions"
        case .quickFolders: return "rc.quick_folders"
        case .customShell: return "rc.custom_shell"
        }
    }

    public var symbolName: String {
        switch self {
        case .visualBridge: return "text.viewfinder"
        case .externalApps: return "app.badge"
        case .newFile: return "doc.badge.plus"
        case .builtInActions: return "bolt.circle"
        case .quickFolders: return "folder.badge.gearshape"
        case .customShell: return "terminal"
        }
    }

    public static func normalize(_ raw: [RightClickSectionKind]) -> [RightClickSectionKind] {
        var seen = Set<RightClickSectionKind>()
        var result: [RightClickSectionKind] = []
        for item in raw where seen.insert(item).inserted {
            result.append(item)
        }
        for item in defaultOrder where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}

public struct BuiltInActionConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: String { kind.rawValue }
    public var kind: BuiltInActionKind
    public var isEnabled: Bool
    public var placement: MenuPlacement
    public var customTitle: String?

    public init(
        kind: BuiltInActionKind,
        isEnabled: Bool = true,
        placement: MenuPlacement = .topLevel,
        customTitle: String? = nil
    ) {
        self.kind = kind
        self.isEnabled = isEnabled
        self.placement = placement
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customTitle = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public func resolvedDisplayTitle(language: AppLanguage, fallbackKey: String? = nil) -> String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return L10n.tr(fallbackKey ?? kind.localizationKey, language: language)
    }

    private enum CodingKeys: String, CodingKey {
        case kind, isEnabled, placement, customTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(BuiltInActionKind.self, forKey: .kind)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        placement = try c.decode(MenuPlacement.self, forKey: .placement)
        let rawTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)?.trimmingCharacters(in: .whitespacesAndNewlines)
        customTitle = (rawTitle?.isEmpty == false) ? rawTitle : nil
    }
}

/// Decodes a `BuiltInActionConfig` while gracefully dropping retired legacy `kind` identifiers
/// (such as `"newFolder"`) instead of flagging the entire user settings file as corrupted.
private struct LossyBuiltInActionConfig: Decodable {
    let value: BuiltInActionConfig?

    private enum CodingKeys: String, CodingKey {
        case kind, isEnabled, placement, customTitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind = try c.decode(String.self, forKey: .kind)
        let isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        let placement = try c.decode(MenuPlacement.self, forKey: .placement)
        let customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        if let kind = BuiltInActionKind(rawValue: rawKind) {
            self.value = BuiltInActionConfig(kind: kind, isEnabled: isEnabled, placement: placement, customTitle: customTitle)
        } else {
            self.value = nil
        }
    }
}

/// Lossy decoder for `[BuiltInActionKind]` that skips retired legacy keys.
private struct LossyBuiltInActionKind: Decodable {
    let value: BuiltInActionKind?
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self.value = BuiltInActionKind(rawValue: raw)
    }
}

/// Lossy decoder for `[RightClickSectionKind]` that skips unknown section keys.
private struct LossyRightClickSectionKind: Decodable {
    let value: RightClickSectionKind?
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self.value = RightClickSectionKind(rawValue: raw)
    }
}

public struct RightClickSettings: Codable, Equatable, Sendable {
    public var iconStyle: MenuIconStyle
    public var sectionOrder: [RightClickSectionKind]
    /// Sections explicitly removed/hidden by the user (empty by default).
    public var disabledSections: [RightClickSectionKind]
    /// Built-in actions explicitly removed by the user (empty by default; can be re-added anytime).
    public var removedBuiltInActions: [BuiltInActionKind]
    public var newFilePlacement: MenuPlacement
    public var quickFoldersPlacement: MenuPlacement
    public var quickFoldersScope: RightClickContextScope
    public var customShellPlacement: MenuPlacement
    public var hasScannedInitialApps: Bool
    public var externalApps: [ExternalAppItem]
    public var fileTemplates: [FileTemplateItem]
    public var quickFolders: [QuickFolderItem]
    public var customShellActions: [CustomShellAction]
    public var builtInActions: [BuiltInActionConfig]

    public init(
        iconStyle: MenuIconStyle = .original,
        sectionOrder: [RightClickSectionKind] = RightClickSectionKind.defaultOrder,
        disabledSections: [RightClickSectionKind] = [],
        removedBuiltInActions: [BuiltInActionKind] = [],
        newFilePlacement: MenuPlacement = .topLevel,
        quickFoldersPlacement: MenuPlacement = .submenu,
        quickFoldersScope: RightClickContextScope = .emptySpaceOnly,
        customShellPlacement: MenuPlacement = .submenu,
        hasScannedInitialApps: Bool = false,
        externalApps: [ExternalAppItem] = [],
        fileTemplates: [FileTemplateItem] = PresetCatalog.defaultFileTemplates,
        quickFolders: [QuickFolderItem] = PresetCatalog.defaultQuickFolders,
        customShellActions: [CustomShellAction] = PresetCatalog.defaultShellActions,
        builtInActions: [BuiltInActionConfig] = PresetCatalog.defaultBuiltInActions
    ) {
        self.iconStyle = iconStyle
        self.sectionOrder = RightClickSectionKind.normalize(sectionOrder)
        self.disabledSections = Self.deduplicateSections(disabledSections)
        let dedupRemoved = Self.deduplicateBuiltIns(removedBuiltInActions)
        self.removedBuiltInActions = dedupRemoved
        self.newFilePlacement = newFilePlacement
        self.quickFoldersPlacement = quickFoldersPlacement
        self.quickFoldersScope = quickFoldersScope
        self.customShellPlacement = customShellPlacement
        self.hasScannedInitialApps = hasScannedInitialApps
        self.externalApps = externalApps
        self.fileTemplates = fileTemplates
        self.quickFolders = quickFolders
        self.customShellActions = customShellActions
        self.builtInActions = Self.ensureAllBuiltInActions(builtInActions, excluding: dedupRemoved)
    }

    private enum CodingKeys: String, CodingKey {
        case iconStyle, sectionOrder, disabledSections, removedBuiltInActions
        case newFilePlacement, quickFoldersPlacement, quickFoldersScope, customShellPlacement
        case hasScannedInitialApps, externalApps, fileTemplates, quickFolders
        case customShellActions, builtInActions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        iconStyle = try c.decodeIfPresent(MenuIconStyle.self, forKey: .iconStyle) ?? .original
        let decodedOrder = try c.decodeIfPresent([LossyRightClickSectionKind].self, forKey: .sectionOrder)?.compactMap(\.value)
            ?? RightClickSectionKind.defaultOrder
        sectionOrder = RightClickSectionKind.normalize(decodedOrder)
        let decodedDisabled = try c.decodeIfPresent([LossyRightClickSectionKind].self, forKey: .disabledSections)?.compactMap(\.value) ?? []
        disabledSections = Self.deduplicateSections(decodedDisabled)
        let decodedRemoved = try c.decodeIfPresent([LossyBuiltInActionKind].self, forKey: .removedBuiltInActions)?.compactMap(\.value) ?? []
        removedBuiltInActions = Self.deduplicateBuiltIns(decodedRemoved)
        newFilePlacement = try c.decodeIfPresent(MenuPlacement.self, forKey: .newFilePlacement) ?? .topLevel
        quickFoldersPlacement = try c.decodeIfPresent(MenuPlacement.self, forKey: .quickFoldersPlacement) ?? .submenu
        quickFoldersScope = try c.decodeIfPresent(RightClickContextScope.self, forKey: .quickFoldersScope) ?? .emptySpaceOnly
        customShellPlacement = try c.decodeIfPresent(MenuPlacement.self, forKey: .customShellPlacement) ?? .submenu
        externalApps = try c.decodeIfPresent([ExternalAppItem].self, forKey: .externalApps) ?? []
        hasScannedInitialApps = try c.decodeIfPresent(Bool.self, forKey: .hasScannedInitialApps) ?? !externalApps.isEmpty
        fileTemplates = try c.decodeIfPresent([FileTemplateItem].self, forKey: .fileTemplates) ?? PresetCatalog.defaultFileTemplates
        quickFolders = try c.decodeIfPresent([QuickFolderItem].self, forKey: .quickFolders) ?? PresetCatalog.defaultQuickFolders
        customShellActions = try c.decodeIfPresent([CustomShellAction].self, forKey: .customShellActions) ?? PresetCatalog.defaultShellActions
        let decodedBuiltIns: [BuiltInActionConfig]
        if let lossy = try c.decodeIfPresent([LossyBuiltInActionConfig].self, forKey: .builtInActions) {
            decodedBuiltIns = lossy.compactMap(\.value)
        } else {
            decodedBuiltIns = PresetCatalog.defaultBuiltInActions
        }
        builtInActions = Self.ensureAllBuiltInActions(decodedBuiltIns, excluding: removedBuiltInActions)
    }

    public func isSectionEnabled(_ section: RightClickSectionKind) -> Bool {
        !disabledSections.contains(section)
    }

    public var activeSectionsInOrder: [RightClickSectionKind] {
        let hidden = Set(disabledSections)
        return RightClickSectionKind.normalize(sectionOrder).filter { !hidden.contains($0) }
    }

    public var hiddenSections: [RightClickSectionKind] {
        let hidden = Set(disabledSections)
        return RightClickSectionKind.normalize(sectionOrder).filter { hidden.contains($0) }
    }

    public var missingBuiltInActionKinds: [BuiltInActionKind] {
        let present = Set(builtInActions.map(\.kind))
        return PresetCatalog.defaultBuiltInActions.map(\.kind).filter { !present.contains($0) }
    }

    public mutating func removeSection(_ section: RightClickSectionKind) {
        if !disabledSections.contains(section) {
            disabledSections.append(section)
        }
    }

    public mutating func restoreSection(_ section: RightClickSectionKind) {
        disabledSections.removeAll { $0 == section }
        if !sectionOrder.contains(section) {
            sectionOrder.append(section)
        }
        sectionOrder = RightClickSectionKind.normalize(sectionOrder)
    }

    public mutating func removeBuiltInAction(_ kind: BuiltInActionKind) {
        builtInActions.removeAll { $0.kind == kind }
        if !removedBuiltInActions.contains(kind) {
            removedBuiltInActions.append(kind)
        }
    }

    public mutating func restoreBuiltInAction(_ kind: BuiltInActionKind) {
        removedBuiltInActions.removeAll { $0 == kind }
        guard !builtInActions.contains(where: { $0.kind == kind }) else { return }
        let def = PresetCatalog.defaultBuiltInActions.first(where: { $0.kind == kind })
            ?? BuiltInActionConfig(kind: kind, isEnabled: true, placement: .submenu)
        builtInActions.append(def)
    }

    public static func ensureAllBuiltInActions(
        _ existing: [BuiltInActionConfig],
        excluding removed: [BuiltInActionKind] = []
    ) -> [BuiltInActionConfig] {
        let removedSet = Set(removed)
        var result: [BuiltInActionConfig] = []
        var seen = Set<BuiltInActionKind>()
        for item in existing where !removedSet.contains(item.kind) && seen.insert(item.kind).inserted {
            result.append(item)
        }
        for def in PresetCatalog.defaultBuiltInActions where !removedSet.contains(def.kind) && seen.insert(def.kind).inserted {
            result.append(def)
        }
        return result
    }

    private static func deduplicateSections(_ raw: [RightClickSectionKind]) -> [RightClickSectionKind] {
        var seen = Set<RightClickSectionKind>()
        return raw.filter { seen.insert($0).inserted }
    }

    private static func deduplicateBuiltIns(_ raw: [BuiltInActionKind]) -> [BuiltInActionKind] {
        var seen = Set<BuiltInActionKind>()
        return raw.filter { seen.insert($0).inserted }
    }
}

// MARK: - Minimal IPC Snapshot (Exposes ONLY menu-rendering metadata to FinderSync; zero scripts/env vars/secrets)

public struct FinderMenuAppDescriptor: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var appPath: String
    public var symbolName: String
    public var placement: MenuPlacement
    public var showsInFileContext: Bool
    public var showsInFolderContext: Bool

    public init(
        id: String,
        name: String,
        appPath: String,
        symbolName: String,
        placement: MenuPlacement,
        showsInFileContext: Bool = true,
        showsInFolderContext: Bool = true
    ) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.symbolName = symbolName
        self.placement = placement
        self.showsInFileContext = showsInFileContext
        self.showsInFolderContext = showsInFolderContext
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, appPath, symbolName, placement, showsInFileContext, showsInFolderContext
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        appPath = try c.decode(String.self, forKey: .appPath)
        symbolName = try c.decode(String.self, forKey: .symbolName)
        placement = try c.decode(MenuPlacement.self, forKey: .placement)
        showsInFileContext = try c.decodeIfPresent(Bool.self, forKey: .showsInFileContext) ?? true
        showsInFolderContext = try c.decodeIfPresent(Bool.self, forKey: .showsInFolderContext) ?? true
    }
}

public struct FinderMenuSimpleDescriptor: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var contextScope: RightClickContextScope?

    public init(id: String, title: String, contextScope: RightClickContextScope? = nil) {
        self.id = id
        self.title = title
        self.contextScope = contextScope
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, contextScope
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        contextScope = try c.decodeIfPresent(RightClickContextScope.self, forKey: .contextScope)
    }
}

/// Minimal configuration snapshot sent to `OclixFinderSync.appex` over authenticated IPC.
/// Deliberately omits shell scripts, application arguments, environment variables, and credentials.
public struct FinderMenuSnapshot: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var enableOCRBridge: Bool
    public var enableTranslateBridge: Bool
    public var language: AppLanguage
    public var iconStyle: MenuIconStyle
    public var sectionOrder: [RightClickSectionKind]
    public var disabledSections: [RightClickSectionKind]
    public var newFilePlacement: MenuPlacement
    public var quickFoldersPlacement: MenuPlacement
    public var quickFoldersScope: RightClickContextScope
    public var customShellPlacement: MenuPlacement
    public var externalApps: [FinderMenuAppDescriptor]
    public var fileTemplates: [FinderMenuSimpleDescriptor]
    public var quickFolders: [FinderMenuSimpleDescriptor]
    public var customShellActions: [FinderMenuSimpleDescriptor]
    public var builtInActions: [BuiltInActionConfig]
    public var updatedAt: Date

    public init(
        isEnabled: Bool,
        enableOCRBridge: Bool,
        enableTranslateBridge: Bool,
        language: AppLanguage,
        iconStyle: MenuIconStyle,
        sectionOrder: [RightClickSectionKind] = RightClickSectionKind.defaultOrder,
        disabledSections: [RightClickSectionKind] = [],
        newFilePlacement: MenuPlacement,
        quickFoldersPlacement: MenuPlacement,
        quickFoldersScope: RightClickContextScope = .emptySpaceOnly,
        customShellPlacement: MenuPlacement,
        externalApps: [FinderMenuAppDescriptor],
        fileTemplates: [FinderMenuSimpleDescriptor],
        quickFolders: [FinderMenuSimpleDescriptor],
        customShellActions: [FinderMenuSimpleDescriptor],
        builtInActions: [BuiltInActionConfig],
        updatedAt: Date = Date()
    ) {
        self.isEnabled = isEnabled
        self.enableOCRBridge = enableOCRBridge
        self.enableTranslateBridge = enableTranslateBridge
        self.language = language
        self.iconStyle = iconStyle
        self.sectionOrder = RightClickSectionKind.normalize(sectionOrder)
        self.disabledSections = disabledSections
        self.newFilePlacement = newFilePlacement
        self.quickFoldersPlacement = quickFoldersPlacement
        self.quickFoldersScope = quickFoldersScope
        self.customShellPlacement = customShellPlacement
        self.externalApps = externalApps
        self.fileTemplates = fileTemplates
        self.quickFolders = quickFolders
        self.customShellActions = customShellActions
        self.builtInActions = builtInActions
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, enableOCRBridge, enableTranslateBridge, language, iconStyle, sectionOrder, disabledSections
        case newFilePlacement, quickFoldersPlacement, quickFoldersScope, customShellPlacement
        case externalApps, fileTemplates, quickFolders, customShellActions, builtInActions, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        enableOCRBridge = try c.decode(Bool.self, forKey: .enableOCRBridge)
        enableTranslateBridge = try c.decode(Bool.self, forKey: .enableTranslateBridge)
        language = try c.decode(AppLanguage.self, forKey: .language)
        iconStyle = try c.decode(MenuIconStyle.self, forKey: .iconStyle)
        let rawOrder = try c.decodeIfPresent([LossyRightClickSectionKind].self, forKey: .sectionOrder)?.compactMap(\.value)
            ?? RightClickSectionKind.defaultOrder
        sectionOrder = RightClickSectionKind.normalize(rawOrder)
        disabledSections = try c.decodeIfPresent([LossyRightClickSectionKind].self, forKey: .disabledSections)?.compactMap(\.value) ?? []
        newFilePlacement = try c.decode(MenuPlacement.self, forKey: .newFilePlacement)
        quickFoldersPlacement = try c.decode(MenuPlacement.self, forKey: .quickFoldersPlacement)
        quickFoldersScope = try c.decodeIfPresent(RightClickContextScope.self, forKey: .quickFoldersScope) ?? .emptySpaceOnly
        customShellPlacement = try c.decode(MenuPlacement.self, forKey: .customShellPlacement)
        externalApps = try c.decode([FinderMenuAppDescriptor].self, forKey: .externalApps)
        fileTemplates = try c.decode([FinderMenuSimpleDescriptor].self, forKey: .fileTemplates)
        quickFolders = try c.decode([FinderMenuSimpleDescriptor].self, forKey: .quickFolders)
        customShellActions = try c.decode([FinderMenuSimpleDescriptor].self, forKey: .customShellActions)
        builtInActions = try c.decode([LossyBuiltInActionConfig].self, forKey: .builtInActions).compactMap(\.value)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    /// Fail-closed minimal default snapshot used ONLY before the extension receives an authenticated
    /// snapshot from the host app: disables destructive/script actions by default.
    public static func failClosedDefault() -> FinderMenuSnapshot {
        FinderMenuSnapshot(
            isEnabled: false,
            enableOCRBridge: false,
            enableTranslateBridge: false,
            language: .system,
            iconStyle: .monochrome,
            sectionOrder: RightClickSectionKind.defaultOrder,
            disabledSections: [],
            newFilePlacement: .submenu,
            quickFoldersPlacement: .submenu,
            quickFoldersScope: .emptySpaceOnly,
            customShellPlacement: .submenu,
            externalApps: [],
            fileTemplates: [],
            quickFolders: [],
            customShellActions: [],
            builtInActions: []
        )
    }
}
