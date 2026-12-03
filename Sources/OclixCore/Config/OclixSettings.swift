import Foundation

public enum AppAppearance: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }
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

    // Auto-updates & External Automation Safety
    public var autoCheckUpdates: Bool
    public var updateMirrorPrefix: String
    public var allowExternalSensitiveURLActions: Bool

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
        allowExternalSensitiveURLActions: Bool = false,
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
        self.allowExternalSensitiveURLActions = allowExternalSensitiveURLActions
        self.enableRightClickModule = enableRightClickModule
        self.enableOCRModule = enableOCRModule
        self.enableTranslationModule = enableTranslationModule
        self.saveHistory = saveHistory
        self.historyRetentionDays = historyRetentionDays
        self.shortcuts = shortcuts
        self.rightClick = rightClick
        self.ocr = ocr
        self.translation = translation
    }

    private enum CodingKeys: String, CodingKey {
        case version, language, appearance, showDockIcon, launchAtLogin, hasCompletedOnboarding
        case autoCheckUpdates, updateMirrorPrefix, allowExternalSensitiveURLActions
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
        enableRightClickModule = try c.decodeIfPresent(Bool.self, forKey: .enableRightClickModule) ?? true
        enableOCRModule = try c.decodeIfPresent(Bool.self, forKey: .enableOCRModule) ?? true
        enableTranslationModule = try c.decodeIfPresent(Bool.self, forKey: .enableTranslationModule) ?? true
        saveHistory = try c.decodeIfPresent(Bool.self, forKey: .saveHistory) ?? true
        historyRetentionDays = try c.decodeIfPresent(Int.self, forKey: .historyRetentionDays) ?? 30
        shortcuts = try c.decodeIfPresent([ShortcutAction: KeyCombo].self, forKey: .shortcuts) ?? OclixSettings.defaultShortcuts
        rightClick = try c.decodeIfPresent(RightClickSettings.self, forKey: .rightClick) ?? RightClickSettings()
        ocr = try c.decodeIfPresent(OCRSettings.self, forKey: .ocr) ?? OCRSettings()
        translation = try c.decodeIfPresent(TranslationSettings.self, forKey: .translation) ?? TranslationSettings()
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
            newFilePlacement: rightClick.newFilePlacement,
            quickFoldersPlacement: rightClick.quickFoldersPlacement,
            customShellPlacement: rightClick.customShellPlacement,
            externalApps: rightClick.externalApps
                .filter(\.isEnabled)
                .map {
                    FinderMenuAppDescriptor(
                        id: $0.id,
                        name: $0.name,
                        appPath: $0.appPath,
                        symbolName: $0.symbolName,
                        placement: $0.placement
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
                    FinderMenuSimpleDescriptor(id: $0.id, title: $0.name)
                },
            builtInActions: rightClick.builtInActions
        )
    }
}
