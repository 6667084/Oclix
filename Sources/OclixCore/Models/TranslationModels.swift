import Foundation

public enum TranslationEngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case appleOffline
    case openAICompatible
    case deepL
    case googleWeb

    public var id: String { rawValue }
}

public enum TranslationDirectionMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case autoChineseEnglish
    case fixedPair

    public var id: String { rawValue }
}

public enum SpeechAccent: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto
    case american
    case british

    public var id: String { rawValue }
}

public struct SupportedLanguageOption: Identifiable, Hashable, Sendable {
    public let code: String
    public let nameZh: String
    public let nameEn: String

    public var id: String { code }

    public func displayName(language: AppLanguage) -> String {
        L10n.resolvedCode(for: language) == "zh-Hans" ? nameZh : nameEn
    }

    public static let all: [SupportedLanguageOption] = [
        .init(code: "zh-Hans", nameZh: "简体中文", nameEn: "Chinese (Simplified)"),
        .init(code: "zh-Hant", nameZh: "繁体中文", nameEn: "Chinese (Traditional)"),
        .init(code: "en", nameZh: "英语", nameEn: "English"),
        .init(code: "ja", nameZh: "日语", nameEn: "Japanese"),
        .init(code: "ko", nameZh: "韩语", nameEn: "Korean"),
        .init(code: "fr", nameZh: "法语", nameEn: "French"),
        .init(code: "de", nameZh: "德语", nameEn: "German"),
        .init(code: "es", nameZh: "西班牙语", nameEn: "Spanish"),
        .init(code: "it", nameZh: "意大利语", nameEn: "Italian"),
        .init(code: "pt", nameZh: "葡萄牙语", nameEn: "Portuguese"),
        .init(code: "ru", nameZh: "俄语", nameEn: "Russian"),
        .init(code: "ar", nameZh: "阿拉伯语", nameEn: "Arabic"),
        .init(code: "th", nameZh: "泰语", nameEn: "Thai"),
        .init(code: "vi", nameZh: "越南语", nameEn: "Vietnamese")
    ]
}

/// Online translation endpoint configuration.
/// API keys are NEVER encoded into `settings.json` or JSON backups; they live in macOS Keychain
/// bound strictly to the validated endpoint origin (`KeychainSecretStore`).
public struct OnlineTranslationConfig: Codable, Equatable, Sendable {
    public var openAIEndpoint: String
    public var openAIModel: String
    public var openAISystemPrompt: String
    public var deepLUseFreeAPI: Bool

    /// Transient migration-only holders populated if decoding an older v1.0.0 settings file.
    /// Never written back by `encode(to:)`.
    public var legacyMigratedOpenAIKey: String?
    public var legacyMigratedDeepLKey: String?

    public init(
        openAIEndpoint: String = "https://api.openai.com/v1/chat/completions",
        openAIModel: String = "gpt-4o-mini",
        openAISystemPrompt: String = "You are a concise, accurate translator. Return only the translated text without commentary.",
        deepLUseFreeAPI: Bool = true
    ) {
        self.openAIEndpoint = openAIEndpoint
        self.openAIModel = openAIModel
        self.openAISystemPrompt = openAISystemPrompt
        self.deepLUseFreeAPI = deepLUseFreeAPI
        self.legacyMigratedOpenAIKey = nil
        self.legacyMigratedDeepLKey = nil
    }

    private enum CodingKeys: String, CodingKey {
        case openAIEndpoint
        case openAIModel
        case openAISystemPrompt
        case deepLUseFreeAPI
        // Legacy v1.0.0 read-only keys for migration to Keychain
        case openAIKey
        case deepLKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        openAIEndpoint = try c.decodeIfPresent(String.self, forKey: .openAIEndpoint)
            ?? "https://api.openai.com/v1/chat/completions"
        openAIModel = try c.decodeIfPresent(String.self, forKey: .openAIModel) ?? "gpt-4o-mini"
        openAISystemPrompt = try c.decodeIfPresent(String.self, forKey: .openAISystemPrompt)
            ?? "You are a concise, accurate translator. Return only the translated text without commentary."
        deepLUseFreeAPI = try c.decodeIfPresent(Bool.self, forKey: .deepLUseFreeAPI) ?? true

        let oldOpenAI = try c.decodeIfPresent(String.self, forKey: .openAIKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldDeepL = try c.decodeIfPresent(String.self, forKey: .deepLKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        legacyMigratedOpenAIKey = (oldOpenAI?.isEmpty == false) ? oldOpenAI : nil
        legacyMigratedDeepLKey = (oldDeepL?.isEmpty == false) ? oldDeepL : nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(openAIEndpoint, forKey: .openAIEndpoint)
        try c.encode(openAIModel, forKey: .openAIModel)
        try c.encode(openAISystemPrompt, forKey: .openAISystemPrompt)
        try c.encode(deepLUseFreeAPI, forKey: .deepLUseFreeAPI)
        // Deliberately NEVER encode openAIKey or deepLKey into JSON files.
    }

    /// Reads the origin-bound OpenAI API key from macOS Keychain for the current `openAIEndpoint`.
    public func currentOpenAIKey() -> String {
        guard let account = KeychainSecretStore.openAIAccount(forEndpoint: openAIEndpoint) else {
            return ""
        }
        return KeychainSecretStore.loadSecret(account: account)
    }

    /// Reads the DeepL API key from macOS Keychain for the current Free/Pro mode.
    public func currentDeepLKey() -> String {
        KeychainSecretStore.loadSecret(account: KeychainSecretStore.deepLAccount(useFreeAPI: deepLUseFreeAPI))
    }
}

public struct WordSense: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var partOfSpeech: String
    public var definitions: [String]

    public init(id: String = UUID().uuidString, partOfSpeech: String, definitions: [String]) {
        self.id = id
        self.partOfSpeech = partOfSpeech
        self.definitions = definitions
    }
}

public struct DictionaryEntry: Codable, Equatable, Sendable {
    public var word: String
    public var phonetic: String?
    public var senses: [WordSense]
    public var rawSummary: String?

    public init(word: String, phonetic: String? = nil, senses: [WordSense] = [], rawSummary: String? = nil) {
        self.word = word
        self.phonetic = phonetic
        self.senses = senses
        self.rawSummary = rawSummary
    }

    public var compactSummary: String {
        if !senses.isEmpty {
            return senses.prefix(3).map { sense in
                let joined = sense.definitions.prefix(2).joined(separator: "；")
                return sense.partOfSpeech.isEmpty ? joined : "\(sense.partOfSpeech) \(joined)"
            }.joined(separator: " | ")
        }
        return rawSummary ?? ""
    }
}

public struct TranslationResult: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var sourceText: String
    public var translatedText: String
    public var sourceLanguageCode: String
    public var targetLanguageCode: String
    public var engineUsed: String
    public var dictionaryEntry: DictionaryEntry?
    public var isSingleWord: Bool
    public var needsLanguagePackDownload: Bool
    public var isError: Bool
    public var errorMessage: String?
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        sourceLanguageCode: String,
        targetLanguageCode: String,
        engineUsed: String,
        dictionaryEntry: DictionaryEntry? = nil,
        isSingleWord: Bool = false,
        needsLanguagePackDownload: Bool = false,
        isError: Bool = false,
        errorMessage: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.engineUsed = engineUsed
        self.dictionaryEntry = dictionaryEntry
        self.isSingleWord = isSingleWord
        self.needsLanguagePackDownload = needsLanguagePackDownload
        self.isError = isError
        self.errorMessage = errorMessage
        self.timestamp = timestamp
    }

    /// True when the result holds a real translation (or valid dictionary fallback) safe to store in history/vocab.
    public var isPersistableResult: Bool {
        !isError && !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
