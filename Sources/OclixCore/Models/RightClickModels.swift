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
        self.environmentVariables = environmentVariables
        self.category = category
        self.isTerminal = isTerminal
        self.terminalOpenMode = terminalOpenMode
        self.placement = placement
        self.isEnabled = isEnabled
        self.symbolName = symbolName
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

public struct RightClickSettings: Codable, Equatable, Sendable {
    public var iconStyle: MenuIconStyle
    public var newFilePlacement: MenuPlacement
    public var quickFoldersPlacement: MenuPlacement
    public var customShellPlacement: MenuPlacement
    public var externalApps: [ExternalAppItem]
    public var fileTemplates: [FileTemplateItem]
    public var quickFolders: [QuickFolderItem]
    public var customShellActions: [CustomShellAction]
    public var builtInActions: [BuiltInActionConfig]

    public init(
        iconStyle: MenuIconStyle = .original,
        newFilePlacement: MenuPlacement = .topLevel,
        quickFoldersPlacement: MenuPlacement = .submenu,
        customShellPlacement: MenuPlacement = .submenu,
        externalApps: [ExternalAppItem] = [],
        fileTemplates: [FileTemplateItem] = PresetCatalog.defaultFileTemplates,
        quickFolders: [QuickFolderItem] = PresetCatalog.defaultQuickFolders,
        customShellActions: [CustomShellAction] = PresetCatalog.defaultShellActions,
        builtInActions: [BuiltInActionConfig] = PresetCatalog.defaultBuiltInActions
    ) {
        self.iconStyle = iconStyle
        self.newFilePlacement = newFilePlacement
        self.quickFoldersPlacement = quickFoldersPlacement
        self.customShellPlacement = customShellPlacement
        self.externalApps = externalApps
        self.fileTemplates = fileTemplates
        self.quickFolders = quickFolders
        self.customShellActions = customShellActions
        self.builtInActions = builtInActions
    }
}

/// Lightweight configuration snapshot mirrored to OclixFinderSync.appex over IPC.
public struct FinderMenuSnapshot: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var enableOCRBridge: Bool
    public var enableTranslateBridge: Bool
    public var language: AppLanguage
    public var rightClick: RightClickSettings
    public var updatedAt: Date

    public init(
        isEnabled: Bool,
        enableOCRBridge: Bool,
        enableTranslateBridge: Bool,
        language: AppLanguage,
        rightClick: RightClickSettings,
        updatedAt: Date = Date()
    ) {
        self.isEnabled = isEnabled
        self.enableOCRBridge = enableOCRBridge
        self.enableTranslateBridge = enableTranslateBridge
        self.language = language
        self.rightClick = rightClick
        self.updatedAt = updatedAt
    }
}
