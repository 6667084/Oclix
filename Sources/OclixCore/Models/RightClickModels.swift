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
        self.placement = placement
        self.isEnabled = isEnabled
        self.symbolName = symbolName
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, bundleIdentifier, appPath, arguments, argumentsList
        case environmentVariables, category, isTerminal, terminalOpenMode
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
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        script: String,
        runInTerminal: Bool = false,
        placement: MenuPlacement = .submenu,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.script = script
        self.runInTerminal = runInTerminal
        self.placement = placement
        self.isEnabled = isEnabled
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

    public init(kind: BuiltInActionKind, isEnabled: Bool = true, placement: MenuPlacement = .topLevel) {
        self.kind = kind
        self.isEnabled = isEnabled
        self.placement = placement
    }
}

/// Decodes a `BuiltInActionConfig` while gracefully dropping retired legacy `kind` identifiers
/// (such as `"newFolder"`) instead of flagging the entire user settings file as corrupted.
private struct LossyBuiltInActionConfig: Decodable {
    let value: BuiltInActionConfig?

    private enum CodingKeys: String, CodingKey {
        case kind, isEnabled, placement
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind = try c.decode(String.self, forKey: .kind)
        let isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        let placement = try c.decode(MenuPlacement.self, forKey: .placement)
        if let kind = BuiltInActionKind(rawValue: rawKind) {
            self.value = BuiltInActionConfig(kind: kind, isEnabled: isEnabled, placement: placement)
        } else {
            self.value = nil
        }
    }
}

public struct RightClickSettings: Codable, Equatable, Sendable {
    public var iconStyle: MenuIconStyle
    public var sectionOrder: [RightClickSectionKind]
    public var newFilePlacement: MenuPlacement
    public var quickFoldersPlacement: MenuPlacement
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
        newFilePlacement: MenuPlacement = .topLevel,
        quickFoldersPlacement: MenuPlacement = .submenu,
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
        self.newFilePlacement = newFilePlacement
        self.quickFoldersPlacement = quickFoldersPlacement
        self.customShellPlacement = customShellPlacement
        self.hasScannedInitialApps = hasScannedInitialApps
        self.externalApps = externalApps
        self.fileTemplates = fileTemplates
        self.quickFolders = quickFolders
        self.customShellActions = customShellActions
        self.builtInActions = Self.ensureAllBuiltInActions(builtInActions)
    }

    private enum CodingKeys: String, CodingKey {
        case iconStyle, sectionOrder, newFilePlacement, quickFoldersPlacement, customShellPlacement
        case hasScannedInitialApps, externalApps, fileTemplates, quickFolders
        case customShellActions, builtInActions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        iconStyle = try c.decodeIfPresent(MenuIconStyle.self, forKey: .iconStyle) ?? .original
        let decodedOrder = try c.decodeIfPresent([RightClickSectionKind].self, forKey: .sectionOrder) ?? RightClickSectionKind.defaultOrder
        sectionOrder = RightClickSectionKind.normalize(decodedOrder)
        newFilePlacement = try c.decodeIfPresent(MenuPlacement.self, forKey: .newFilePlacement) ?? .topLevel
        quickFoldersPlacement = try c.decodeIfPresent(MenuPlacement.self, forKey: .quickFoldersPlacement) ?? .submenu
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
        builtInActions = Self.ensureAllBuiltInActions(decodedBuiltIns)
    }

    public static func ensureAllBuiltInActions(_ existing: [BuiltInActionConfig]) -> [BuiltInActionConfig] {
        var result: [BuiltInActionConfig] = []
        var seen = Set<BuiltInActionKind>()
        for item in existing where seen.insert(item.kind).inserted {
            result.append(item)
        }
        for def in PresetCatalog.defaultBuiltInActions where seen.insert(def.kind).inserted {
            result.append(def)
        }
        return result
    }
}

// MARK: - Minimal IPC Snapshot (Exposes ONLY menu-rendering metadata to FinderSync; zero scripts/env vars/secrets)

public struct FinderMenuAppDescriptor: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var appPath: String
    public var symbolName: String
    public var placement: MenuPlacement

    public init(id: String, name: String, appPath: String, symbolName: String, placement: MenuPlacement) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.symbolName = symbolName
        self.placement = placement
    }
}

public struct FinderMenuSimpleDescriptor: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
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
    public var newFilePlacement: MenuPlacement
    public var quickFoldersPlacement: MenuPlacement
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
        newFilePlacement: MenuPlacement,
        quickFoldersPlacement: MenuPlacement,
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
        self.newFilePlacement = newFilePlacement
        self.quickFoldersPlacement = quickFoldersPlacement
        self.customShellPlacement = customShellPlacement
        self.externalApps = externalApps
        self.fileTemplates = fileTemplates
        self.quickFolders = quickFolders
        self.customShellActions = customShellActions
        self.builtInActions = builtInActions
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, enableOCRBridge, enableTranslateBridge, language, iconStyle, sectionOrder
        case newFilePlacement, quickFoldersPlacement, customShellPlacement
        case externalApps, fileTemplates, quickFolders, customShellActions, builtInActions, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
        enableOCRBridge = try c.decode(Bool.self, forKey: .enableOCRBridge)
        enableTranslateBridge = try c.decode(Bool.self, forKey: .enableTranslateBridge)
        language = try c.decode(AppLanguage.self, forKey: .language)
        iconStyle = try c.decode(MenuIconStyle.self, forKey: .iconStyle)
        let rawOrder = try c.decodeIfPresent([RightClickSectionKind].self, forKey: .sectionOrder) ?? RightClickSectionKind.defaultOrder
        sectionOrder = RightClickSectionKind.normalize(rawOrder)
        newFilePlacement = try c.decode(MenuPlacement.self, forKey: .newFilePlacement)
        quickFoldersPlacement = try c.decode(MenuPlacement.self, forKey: .quickFoldersPlacement)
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
            newFilePlacement: .submenu,
            quickFoldersPlacement: .submenu,
            customShellPlacement: .submenu,
            externalApps: [],
            fileTemplates: [],
            quickFolders: [],
            customShellActions: [],
            builtInActions: []
        )
    }
}
