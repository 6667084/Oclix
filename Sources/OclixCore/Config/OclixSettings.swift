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
        self.detectBarcodesAndQR = detectBarcodesAndQR
        self.promptOpenQRLinks = promptOpenQRLinks
        self.preferredLanguages = preferredLanguages
        self.customWords = customWords
        self.playCaptureSound = playCaptureSound
    }
}

public struct TranslationSettings: Codable, Equatable, Sendable {
    public var engine: TranslationEngineKind
    public var directionMode: TranslationDirectionMode
    public var fixedSourceLanguage: String
    public var fixedTargetLanguage: String
    public var hoverEnabled: Bool
    public var hoverTriggerKey: HoverTriggerKey
    public var hoverTriggerMode: HoverTriggerMode
    public var selectionTranslateEnabled: Bool
    public var showDictionaryDefinitions: Bool
    public var autoSpeakWords: Bool
    public var speechAccent: SpeechAccent
    public var showDebugOCRBox: Bool
    public var onlineConfig: OnlineTranslationConfig

    public init(
        engine: TranslationEngineKind = .appleOffline,
        directionMode: TranslationDirectionMode = .autoChineseEnglish,
        fixedSourceLanguage: String = "en",
        fixedTargetLanguage: String = "zh-Hans",
        hoverEnabled: Bool = true,
        hoverTriggerKey: HoverTriggerKey = .option,
        hoverTriggerMode: HoverTriggerMode = .holdContinuous,
        selectionTranslateEnabled: Bool = true,
        showDictionaryDefinitions: Bool = true,
        autoSpeakWords: Bool = false,
        speechAccent: SpeechAccent = .american,
        showDebugOCRBox: Bool = false,
        onlineConfig: OnlineTranslationConfig = OnlineTranslationConfig()
    ) {
        self.engine = engine
        self.directionMode = directionMode
        self.fixedSourceLanguage = fixedSourceLanguage
        self.fixedTargetLanguage = fixedTargetLanguage
        self.hoverEnabled = hoverEnabled
        self.hoverTriggerKey = hoverTriggerKey
        self.hoverTriggerMode = hoverTriggerMode
        self.selectionTranslateEnabled = selectionTranslateEnabled
        self.showDictionaryDefinitions = showDictionaryDefinitions
        self.autoSpeakWords = autoSpeakWords
        self.speechAccent = speechAccent
        self.showDebugOCRBox = showDebugOCRBox
        self.onlineConfig = onlineConfig
    }
}

public struct OclixSettings: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public var version: Int
    public var language: AppLanguage
    public var appearance: AppAppearance
    public var showDockIcon: Bool
    public var launchAtLogin: Bool
    public var hasCompletedOnboarding: Bool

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

    public static var defaultShortcuts: [ShortcutAction: KeyCombo] {
        var map: [ShortcutAction: KeyCombo] = [:]
        for action in ShortcutAction.allCases {
            map[action] = action.defaultCombo
        }
        return map
    }

    public func makeFinderSnapshot() -> FinderMenuSnapshot {
        FinderMenuSnapshot(
            isEnabled: enableRightClickModule,
            enableOCRBridge: enableOCRModule,
            enableTranslateBridge: enableTranslationModule,
            language: language,
            rightClick: rightClick
        )
    }
}
