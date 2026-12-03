import Foundation

public enum AppAppearance: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }
}

public enum DiskAccessMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case fullDiskAccess
    case specificFolders

    public var id: String { rawValue }
}

public struct AuthorizedFolderEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var path: String
    public var displayName: String
    public var bookmarkData: Data?
    public var addedAt: Date

    public init(
        id: String = UUID().uuidString,
        path: String,
        displayName: String? = nil,
        bookmarkData: Data? = nil,
        addedAt: Date = Date()
    ) {
        let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
        self.id = id
        self.path = canonical
        let fallbackName = URL(fileURLWithPath: canonical).lastPathComponent
        self.displayName = (displayName?.isEmpty == false) ? displayName! : (fallbackName.isEmpty ? canonical : fallbackName)
        self.bookmarkData = bookmarkData
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, path, displayName, bookmarkData, addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        let rawPath = try c.decode(String.self, forKey: .path)
        let canonical = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        path = canonical
        let fallbackName = URL(fileURLWithPath: canonical).lastPathComponent
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
            ?? (fallbackName.isEmpty ? canonical : fallbackName)
        bookmarkData = try c.decodeIfPresent(Data.self, forKey: .bookmarkData)
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }
}

public enum DiskFolderAuthorizationPolicy {
    /// Returns true iff `targetURL` is identical to or strictly inside `authorizedFolderPath`.
    /// Prevents prefix collisions (e.g. `/Users/a/Doc` will NOT match `/Users/a/Documents`).
    public static func isURL(_ targetURL: URL, insideAuthorizedPath authorizedFolderPath: String) -> Bool {
        let targetStd = normalizePath(targetURL.standardizedFileURL.path)
        let targetRes = normalizePath(targetURL.resolvingSymlinksInPath().standardizedFileURL.path)
        let authURL = URL(fileURLWithPath: authorizedFolderPath)
        let authStd = normalizePath(authURL.standardizedFileURL.path)
        let authRes = normalizePath(authURL.resolvingSymlinksInPath().standardizedFileURL.path)

        return matchesHierarchy(candidate: targetStd, root: authStd)
            || matchesHierarchy(candidate: targetRes, root: authRes)
    }

    public static func isPathAuthorized(_ targetURL: URL, entries: [AuthorizedFolderEntry]) -> Bool {
        for entry in entries {
            if isURL(targetURL, insideAuthorizedPath: entry.path) {
                return true
            }
            if let bookmark = entry.bookmarkData {
                var isStale = false
                if let resolved = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withoutUI, .withoutMounting],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ), isURL(targetURL, insideAuthorizedPath: resolved.path) {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizePath(_ raw: String) -> String {
        guard raw.count > 1 else { return raw }
        var p = raw
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    private static func matchesHierarchy(candidate: String, root: String) -> Bool {
        if root == "/" { return candidate.hasPrefix("/") }
        return candidate == root || candidate.hasPrefix(root + "/")
    }
}

public enum OCRFeedbackMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case toastPreview
    case silent
    case editorPopup

    public var id: String { rawValue }
}

public enum TextFormattingMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case smartParagraph
    case preserveLines
    case singleLine

    public var id: String { rawValue }
}

public struct OCRSettings: Codable, Equatable, Sendable {
    public var feedbackMode: OCRFeedbackMode
    public var formattingMode: TextFormattingMode
    public var normalizeCJKSpacing: Bool
    public var freezeScreenOnCapture: Bool
    public var captureAutoSnapEnabled: Bool
    public var captureSnapHoverSeconds: Double
    public var detectBarcodesAndQR: Bool
    public var promptOpenQRLinks: Bool
    public var preferredLanguages: [String]
    public var customWords: [String]
    public var playCaptureSound: Bool

    public init(
        feedbackMode: OCRFeedbackMode = .toastPreview,
        formattingMode: TextFormattingMode = .smartParagraph,
        normalizeCJKSpacing: Bool = true,
        freezeScreenOnCapture: Bool = true,
        captureAutoSnapEnabled: Bool = true,
        captureSnapHoverSeconds: Double = 0.5,
        detectBarcodesAndQR: Bool = true,
        promptOpenQRLinks: Bool = true,
        preferredLanguages: [String] = ["zh-Hans", "en-US", "zh-Hant", "ja-JP", "ko-KR"],
        customWords: [String] = ["Oclix", "SwiftUI", "macOS", "FinderSync", "GitHub"],
        playCaptureSound: Bool = false
    ) {
        self.feedbackMode = feedbackMode
        self.formattingMode = formattingMode
        self.normalizeCJKSpacing = normalizeCJKSpacing
        self.freezeScreenOnCapture = freezeScreenOnCapture
        self.captureAutoSnapEnabled = captureAutoSnapEnabled
        self.captureSnapHoverSeconds = min(2.0, max(0.1, captureSnapHoverSeconds))
        self.detectBarcodesAndQR = detectBarcodesAndQR
        self.promptOpenQRLinks = promptOpenQRLinks
        self.preferredLanguages = preferredLanguages
        self.customWords = customWords
        self.playCaptureSound = playCaptureSound
    }

    private enum CodingKeys: String, CodingKey {
        case feedbackMode, formattingMode, normalizeCJKSpacing, freezeScreenOnCapture
        case captureAutoSnapEnabled, captureSnapHoverSeconds
        case detectBarcodesAndQR, promptOpenQRLinks, preferredLanguages, customWords, playCaptureSound
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        feedbackMode = try c.decodeIfPresent(OCRFeedbackMode.self, forKey: .feedbackMode) ?? .toastPreview
        formattingMode = try c.decodeIfPresent(TextFormattingMode.self, forKey: .formattingMode) ?? .smartParagraph
        normalizeCJKSpacing = try c.decodeIfPresent(Bool.self, forKey: .normalizeCJKSpacing) ?? true
        freezeScreenOnCapture = try c.decodeIfPresent(Bool.self, forKey: .freezeScreenOnCapture) ?? true
        captureAutoSnapEnabled = try c.decodeIfPresent(Bool.self, forKey: .captureAutoSnapEnabled) ?? true
        let decodedSnap = try c.decodeIfPresent(Double.self, forKey: .captureSnapHoverSeconds) ?? 0.5
        captureSnapHoverSeconds = min(2.0, max(0.1, decodedSnap))
        detectBarcodesAndQR = try c.decodeIfPresent(Bool.self, forKey: .detectBarcodesAndQR) ?? true
        promptOpenQRLinks = try c.decodeIfPresent(Bool.self, forKey: .promptOpenQRLinks) ?? true
        preferredLanguages = try c.decodeIfPresent([String].self, forKey: .preferredLanguages)
            ?? ["zh-Hans", "en-US", "zh-Hant", "ja-JP", "ko-KR"]
        customWords = try c.decodeIfPresent([String].self, forKey: .customWords)
            ?? ["Oclix", "SwiftUI", "macOS", "FinderSync", "GitHub"]
        playCaptureSound = try c.decodeIfPresent(Bool.self, forKey: .playCaptureSound) ?? false
    }
}

public struct TranslationSettings: Codable, Equatable, Sendable {
    public var engine: TranslationEngineKind {
        didSet {
            guard engine != oldValue else { return }
            if enabledEngines.count <= 1 && (enabledEngines.isEmpty || enabledEngines.first == oldValue) {
                enabledEngines = [engine]
            } else if !enabledEngines.contains(engine) {
                enabledEngines = TranslationEngineKind.allCases.filter { enabledEngines.contains($0) || $0 == engine }
            }
        }
    }
    public var enabledEngines: [TranslationEngineKind]
    public var directionMode: TranslationDirectionMode
    public var fixedSourceLanguage: String
    public var fixedTargetLanguage: String
    public var hoverEnabled: Bool
    public var hoverTriggerKey: HoverTriggerKey
    public var hoverTriggerMode: HoverTriggerMode
    public var hoverDismissDelaySeconds: Double
    public var captureTranslateDoubleTapKey: DoubleTapModifierKey
    public var selectionTranslateEnabled: Bool
    public var showDictionaryDefinitions: Bool
    public var autoSpeakWords: Bool
    public var speechAccent: SpeechAccent
    public var onlineConfig: OnlineTranslationConfig

    public init(
        engine: TranslationEngineKind = .appleOffline,
        enabledEngines: [TranslationEngineKind]? = nil,
        directionMode: TranslationDirectionMode = .autoChineseEnglish,
        fixedSourceLanguage: String = "en",
        fixedTargetLanguage: String = "zh-Hans",
        hoverEnabled: Bool = true,
        hoverTriggerKey: HoverTriggerKey = .control,
        hoverTriggerMode: HoverTriggerMode = .holdContinuous,
        hoverDismissDelaySeconds: Double = 2.0,
        captureTranslateDoubleTapKey: DoubleTapModifierKey = .control,
        selectionTranslateEnabled: Bool = true,
        showDictionaryDefinitions: Bool = true,
        autoSpeakWords: Bool = false,
        speechAccent: SpeechAccent = .american,
        onlineConfig: OnlineTranslationConfig = OnlineTranslationConfig()
    ) {
        let normalized = Self.normalizeEngines(enabledEngines ?? [engine], fallback: engine)
        self.engine = normalized.first ?? engine
        self.enabledEngines = normalized
        self.directionMode = directionMode
        self.fixedSourceLanguage = fixedSourceLanguage
        self.fixedTargetLanguage = fixedTargetLanguage
        self.hoverEnabled = hoverEnabled
        self.hoverTriggerKey = hoverTriggerKey
        self.hoverTriggerMode = hoverTriggerMode
        self.hoverDismissDelaySeconds = min(10.0, max(0.0, hoverDismissDelaySeconds))
        self.captureTranslateDoubleTapKey = captureTranslateDoubleTapKey
        self.selectionTranslateEnabled = selectionTranslateEnabled
        self.showDictionaryDefinitions = showDictionaryDefinitions
        self.autoSpeakWords = autoSpeakWords
        self.speechAccent = speechAccent
        self.onlineConfig = onlineConfig
    }

    private enum CodingKeys: String, CodingKey {
        case engine, enabledEngines, directionMode, fixedSourceLanguage, fixedTargetLanguage
        case hoverEnabled, hoverTriggerKey, hoverTriggerMode, hoverDismissDelaySeconds, captureTranslateDoubleTapKey
        case selectionTranslateEnabled, showDictionaryDefinitions, autoSpeakWords, speechAccent, onlineConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPrimary = try c.decodeIfPresent(TranslationEngineKind.self, forKey: .engine) ?? .appleOffline
        let decodedList = try c.decodeIfPresent([TranslationEngineKind].self, forKey: .enabledEngines)
        let normalized = Self.normalizeEngines(decodedList ?? [decodedPrimary], fallback: decodedPrimary)
        engine = normalized.first ?? decodedPrimary
        enabledEngines = normalized
        directionMode = try c.decodeIfPresent(TranslationDirectionMode.self, forKey: .directionMode) ?? .autoChineseEnglish
        fixedSourceLanguage = try c.decodeIfPresent(String.self, forKey: .fixedSourceLanguage) ?? "en"
        fixedTargetLanguage = try c.decodeIfPresent(String.self, forKey: .fixedTargetLanguage) ?? "zh-Hans"
        hoverEnabled = try c.decodeIfPresent(Bool.self, forKey: .hoverEnabled) ?? true
        hoverTriggerKey = try c.decodeIfPresent(HoverTriggerKey.self, forKey: .hoverTriggerKey) ?? .control
        hoverTriggerMode = try c.decodeIfPresent(HoverTriggerMode.self, forKey: .hoverTriggerMode) ?? .holdContinuous
        let decodedDelay = try c.decodeIfPresent(Double.self, forKey: .hoverDismissDelaySeconds) ?? 2.0
        hoverDismissDelaySeconds = min(10.0, max(0.0, decodedDelay))
        captureTranslateDoubleTapKey = try c.decodeIfPresent(DoubleTapModifierKey.self, forKey: .captureTranslateDoubleTapKey) ?? .control
        selectionTranslateEnabled = try c.decodeIfPresent(Bool.self, forKey: .selectionTranslateEnabled) ?? true
        showDictionaryDefinitions = try c.decodeIfPresent(Bool.self, forKey: .showDictionaryDefinitions) ?? true
        autoSpeakWords = try c.decodeIfPresent(Bool.self, forKey: .autoSpeakWords) ?? false
        speechAccent = try c.decodeIfPresent(SpeechAccent.self, forKey: .speechAccent) ?? .american
        onlineConfig = try c.decodeIfPresent(OnlineTranslationConfig.self, forKey: .onlineConfig) ?? OnlineTranslationConfig()
    }

    /// Deduplicated, guaranteed non-empty list of enabled engines in canonical display order.
    public var effectiveEngines: [TranslationEngineKind] {
        Self.normalizeEngines(enabledEngines, fallback: engine)
    }

    public var usesAnyOnlineEngine: Bool {
        effectiveEngines.contains { $0 != .appleOffline }
    }

    public var usesAppleOffline: Bool {
        effectiveEngines.contains(.appleOffline)
    }

    public func isEngineEnabled(_ kind: TranslationEngineKind) -> Bool {
        effectiveEngines.contains(kind)
    }

    /// Toggles a translation engine on or off while guaranteeing at least one engine remains active
    /// and keeping legacy `engine` synchronized with the primary active engine.
    public mutating func setEngine(_ kind: TranslationEngineKind, enabled: Bool) {
        var current = effectiveEngines
        if enabled {
            if !current.contains(kind) {
                current.append(kind)
            }
        } else {
            guard current.count > 1 else { return }
            current.removeAll { $0 == kind }
        }
        let ordered = TranslationEngineKind.allCases.filter { current.contains($0) }
        enabledEngines = ordered.isEmpty ? [.appleOffline] : ordered
        engine = enabledEngines.first ?? .appleOffline
    }

    public static func normalizeEngines(
        _ raw: [TranslationEngineKind],
        fallback: TranslationEngineKind = .appleOffline
    ) -> [TranslationEngineKind] {
        var seen = Set<TranslationEngineKind>()
        var result: [TranslationEngineKind] = []
        for item in raw {
            if seen.insert(item).inserted {
                result.append(item)
            }
        }
        if result.isEmpty {
            return [fallback]
        }
        return result
    }
}

public struct OclixSettings: Codable, Equatable, Sendable {
    public static let schemaVersion = 2

    public var version: Int
    public var language: AppLanguage
    public var appearance: AppAppearance
    public var showDockIcon: Bool
    public var launchAtLogin: Bool
    public var hasCompletedOnboarding: Bool

    // Auto-updates, Global Network Proxy & External Automation Safety
    public var autoCheckUpdates: Bool
    public var updateMirrorPrefix: String
    public var networkProxy: NetworkProxyConfig
    public var allowExternalSensitiveURLActions: Bool

    // Disk Access Policy (Full Disk Access vs Specific Authorized Folders)
    public var diskAccessMode: DiskAccessMode
    public var authorizedFolders: [AuthorizedFolderEntry]

    // Independent module toggles
    public var enableRightClickModule: Bool
    public var enableOCRModule: Bool
    public var enableTranslationModule: Bool

    // History & Privacy
    public var saveHistory: Bool
    public var historyRetentionDays: Int // 0 = forever

    // Shortcuts
    public var shortcuts: [ShortcutAction: KeyCombo]

    // Sub-module settings
    public var rightClick: RightClickSettings
    public var ocr: OCRSettings
    public var translation: TranslationSettings

    public init(
        version: Int = OclixSettings.schemaVersion,
        language: AppLanguage = .system,
        appearance: AppAppearance = .system,
        showDockIcon: Bool = false,
        launchAtLogin: Bool = false,
        hasCompletedOnboarding: Bool = false,
        autoCheckUpdates: Bool = true,
        updateMirrorPrefix: String = "https://gh-proxy.com/",
        networkProxy: NetworkProxyConfig? = nil,
        allowExternalSensitiveURLActions: Bool = false,
        diskAccessMode: DiskAccessMode = .fullDiskAccess,
        authorizedFolders: [AuthorizedFolderEntry] = [],
        enableRightClickModule: Bool = true,
        enableOCRModule: Bool = true,
        enableTranslationModule: Bool = true,
        saveHistory: Bool = true,
        historyRetentionDays: Int = 30,
        shortcuts: [ShortcutAction: KeyCombo] = OclixSettings.defaultShortcuts,
        rightClick: RightClickSettings = RightClickSettings(),
        ocr: OCRSettings = OCRSettings(),
        translation: TranslationSettings = TranslationSettings()
    ) {
        self.version = version
        self.language = language
        self.appearance = appearance
        self.showDockIcon = showDockIcon
        self.launchAtLogin = launchAtLogin
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.autoCheckUpdates = autoCheckUpdates
        self.updateMirrorPrefix = updateMirrorPrefix
        let resolvedProxy = networkProxy ?? NetworkProxyConfig(
            mode: translation.onlineConfig.proxyMode,
            customProxyURL: translation.onlineConfig.customProxyURL
        )
        self.networkProxy = resolvedProxy
        self.allowExternalSensitiveURLActions = allowExternalSensitiveURLActions
        self.diskAccessMode = diskAccessMode
        self.authorizedFolders = authorizedFolders
        self.enableRightClickModule = enableRightClickModule
        self.enableOCRModule = enableOCRModule
        self.enableTranslationModule = enableTranslationModule
        self.saveHistory = saveHistory
        self.historyRetentionDays = historyRetentionDays
        self.shortcuts = shortcuts
        self.rightClick = rightClick
        self.ocr = ocr
        var syncedTranslation = translation
        syncedTranslation.onlineConfig.proxyMode = resolvedProxy.mode
        syncedTranslation.onlineConfig.customProxyURL = resolvedProxy.customProxyURL
        self.translation = syncedTranslation
    }

    private enum CodingKeys: String, CodingKey {
        case version, language, appearance, showDockIcon, launchAtLogin, hasCompletedOnboarding
        case autoCheckUpdates, updateMirrorPrefix, networkProxy, allowExternalSensitiveURLActions
        case diskAccessMode, authorizedFolders
        case enableRightClickModule, enableOCRModule, enableTranslationModule
        case saveHistory, historyRetentionDays, shortcuts, rightClick, ocr, translation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? OclixSettings.schemaVersion
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        appearance = try c.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? .system
        showDockIcon = try c.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? false
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        updateMirrorPrefix = try c.decodeIfPresent(String.self, forKey: .updateMirrorPrefix) ?? "https://gh-proxy.com/"
        allowExternalSensitiveURLActions = try c.decodeIfPresent(Bool.self, forKey: .allowExternalSensitiveURLActions) ?? false
        diskAccessMode = try c.decodeIfPresent(DiskAccessMode.self, forKey: .diskAccessMode) ?? .fullDiskAccess
        authorizedFolders = try c.decodeIfPresent([AuthorizedFolderEntry].self, forKey: .authorizedFolders) ?? []
        enableRightClickModule = try c.decodeIfPresent(Bool.self, forKey: .enableRightClickModule) ?? true
        enableOCRModule = try c.decodeIfPresent(Bool.self, forKey: .enableOCRModule) ?? true
        enableTranslationModule = try c.decodeIfPresent(Bool.self, forKey: .enableTranslationModule) ?? true
        saveHistory = try c.decodeIfPresent(Bool.self, forKey: .saveHistory) ?? true
        historyRetentionDays = try c.decodeIfPresent(Int.self, forKey: .historyRetentionDays) ?? 30
        shortcuts = try c.decodeIfPresent(LossyShortcutMap.self, forKey: .shortcuts)?.value ?? OclixSettings.defaultShortcuts
        rightClick = try c.decodeIfPresent(RightClickSettings.self, forKey: .rightClick) ?? RightClickSettings()
        ocr = try c.decodeIfPresent(OCRSettings.self, forKey: .ocr) ?? OCRSettings()
        var decodedTranslation = try c.decodeIfPresent(TranslationSettings.self, forKey: .translation) ?? TranslationSettings()
        if let topProxy = try c.decodeIfPresent(NetworkProxyConfig.self, forKey: .networkProxy) {
            networkProxy = topProxy
            decodedTranslation.onlineConfig.proxyMode = topProxy.mode
            decodedTranslation.onlineConfig.customProxyURL = topProxy.customProxyURL
        } else {
            // Seamless migration from v1.3–v1.4.3 settings where proxy lived inside translation.onlineConfig
            networkProxy = NetworkProxyConfig(
                mode: decodedTranslation.onlineConfig.proxyMode,
                customProxyURL: decodedTranslation.onlineConfig.customProxyURL
            )
        }
        translation = decodedTranslation
    }

    public mutating func syncNetworkProxyToTranslation() {
        translation.onlineConfig.proxyMode = networkProxy.mode
        translation.onlineConfig.customProxyURL = networkProxy.customProxyURL
    }

    public static var defaultShortcuts: [ShortcutAction: KeyCombo] {
        var map: [ShortcutAction: KeyCombo] = [:]
        for action in ShortcutAction.allCases {
            map[action] = action.defaultCombo
        }
        return map
    }

    /// Produces a minimized menu snapshot for `OclixFinderSync.appex`.
    /// Omits scripts, environment variables, app launch arguments, and credentials.
    public func makeFinderSnapshot() -> FinderMenuSnapshot {
        FinderMenuSnapshot(
            isEnabled: enableRightClickModule,
            enableOCRBridge: enableOCRModule,
            enableTranslateBridge: enableTranslationModule,
            language: language,
            iconStyle: rightClick.iconStyle,
            sectionOrder: RightClickSectionKind.normalize(rightClick.sectionOrder),
            disabledSections: rightClick.disabledSections,
            newFilePlacement: rightClick.newFilePlacement,
            quickFoldersPlacement: rightClick.quickFoldersPlacement,
            quickFoldersScope: rightClick.quickFoldersScope,
            customShellPlacement: rightClick.customShellPlacement,
            externalApps: rightClick.externalApps
                .filter(\.isEnabled)
                .map { app in
                    let vis = AppContextCapabilityDetector.resolvedVisibility(for: app)
                    return FinderMenuAppDescriptor(
                        id: app.id,
                        name: app.name,
                        appPath: app.appPath,
                        symbolName: app.symbolName,
                        placement: app.placement,
                        showsInFileContext: vis.showsInFile,
                        showsInFolderContext: vis.showsInFolder
                    )
                },
            fileTemplates: rightClick.fileTemplates
                .filter(\.isEnabled)
                .map {
                    FinderMenuSimpleDescriptor(id: $0.id, title: $0.localizedName(language: language))
                },
            quickFolders: rightClick.quickFolders
                .filter(\.isEnabled)
                .map {
                    FinderMenuSimpleDescriptor(id: $0.id, title: $0.name)
                },
            customShellActions: rightClick.customShellActions
                .filter(\.isEnabled)
                .map {
                    FinderMenuSimpleDescriptor(id: $0.id, title: $0.name, contextScope: $0.contextScope)
                },
            builtInActions: rightClick.builtInActions
        )
    }
}
