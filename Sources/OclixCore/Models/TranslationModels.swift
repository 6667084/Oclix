import CFNetwork
import Foundation

public enum TranslationEngineKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case appleOffline
    case googleWeb
    case deepL
    case openAICompatible

    public var id: String { rawValue }
}

public enum TranslationProxyMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case direct
    case custom

    public var id: String { rawValue }
}

public enum TranslationProxyScheme: String, Codable, Sendable, Equatable, Hashable {
    case http
    case socks5
}

/// Validated custom network proxy endpoint (HTTP / SOCKS5) without embedded credentials.
public struct TranslationProxyEndpoint: Equatable, Hashable, Sendable {
    public let scheme: TranslationProxyScheme
    public let host: String
    public let port: Int

    public init(scheme: TranslationProxyScheme, host: String, port: Int) {
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    public var normalizedURLString: String {
        let formattedHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
        return "\(scheme.rawValue)://\(formattedHost):\(port)"
    }

    /// Parses user-entered proxy strings such as `http://127.0.0.1:7890`, `socks5://127.0.0.1:1080`,
    /// `http://[::1]:7890`, or shorthand `127.0.0.1:7890` (defaults to HTTP).
    /// Rejects `https://` (CFNetwork proxy dictionaries establish plaintext CONNECT tunnels, not TLS-to-proxy),
    /// embedded credentials, queries, paths, or invalid ports.
    public static func parse(_ raw: String) -> TranslationProxyEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains(where: \.isWhitespace) else { return nil }

        let candidate = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let comps = URLComponents(string: candidate),
              let rawScheme = comps.scheme?.lowercased(),
              let rawHost = comps.host?.lowercased(),
              !rawHost.isEmpty,
              let port = comps.port,
              (1...65535).contains(port) else {
            return nil
        }
        guard comps.user == nil, comps.password == nil else { return nil }
        if let q = comps.query, !q.isEmpty { return nil }
        if let f = comps.fragment, !f.isEmpty { return nil }
        if !comps.path.isEmpty && comps.path != "/" { return nil }

        let scheme: TranslationProxyScheme
        switch rawScheme {
        case "http":
            scheme = .http
        case "socks5", "socks5h", "socks":
            scheme = .socks5
        default:
            return nil
        }

        return TranslationProxyEndpoint(scheme: scheme, host: rawHost, port: port)
    }
}

public enum NetworkProxyError: LocalizedError, Sendable, Equatable {
    case invalidAddress(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let detail):
            return detail
        }
    }
}

/// Global network proxy configuration shared by online translation engines (Google, DeepL, remote OpenAI)
/// and one-click GitHub Releases auto-updates. Local loopback addresses automatically bypass proxies.
public struct NetworkProxyConfig: Codable, Equatable, Hashable, Sendable {
    public var mode: TranslationProxyMode
    public var customProxyURL: String

    public init(
        mode: TranslationProxyMode = .system,
        customProxyURL: String = ""
    ) {
        self.mode = mode
        self.customProxyURL = customProxyURL
    }

    private enum CodingKeys: String, CodingKey {
        case mode, customProxyURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(TranslationProxyMode.self, forKey: .mode) ?? .system
        customProxyURL = try c.decodeIfPresent(String.self, forKey: .customProxyURL) ?? ""
    }

    public var cacheSignature: String {
        switch mode {
        case .system:
            return "system"
        case .direct:
            return "direct"
        case .custom:
            if let parsed = TranslationProxyEndpoint.parse(customProxyURL) {
                return "custom:\(parsed.normalizedURLString)"
            }
            return "custom:invalid:\(customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    /// Builds a `URLSessionConfiguration.connectionProxyDictionary` for the target host.
    /// Returns `nil` when system proxy settings should be used; forces direct connection for loopback hosts.
    public func buildCFNetworkProxyDictionary(forHost host: String? = nil) throws -> [AnyHashable: Any]? {
        if let host, KeychainSecretStore.isLoopbackHost(host) {
            return Self.directProxyDictionary()
        }
        switch mode {
        case .system:
            return nil
        case .direct:
            return Self.directProxyDictionary()
        case .custom:
            guard let ep = TranslationProxyEndpoint.parse(customProxyURL) else {
                throw NetworkProxyError.invalidAddress(
                    "Invalid proxy address. Use format http://127.0.0.1:7890 or socks5://127.0.0.1:1080."
                )
            }
            let exceptions = ["localhost", "127.0.0.1", "::1", "*.local"]
            switch ep.scheme {
            case .http:
                return [
                    kCFNetworkProxiesHTTPEnable as String: 1,
                    kCFNetworkProxiesHTTPProxy as String: ep.host,
                    kCFNetworkProxiesHTTPPort as String: ep.port,
                    kCFNetworkProxiesHTTPSEnable as String: 1,
                    kCFNetworkProxiesHTTPSProxy as String: ep.host,
                    kCFNetworkProxiesHTTPSPort as String: ep.port,
                    kCFNetworkProxiesSOCKSEnable as String: 0,
                    kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
                    kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0,
                    kCFNetworkProxiesExcludeSimpleHostnames as String: 1,
                    kCFNetworkProxiesExceptionsList as String: exceptions
                ]
            case .socks5:
                return [
                    kCFNetworkProxiesHTTPEnable as String: 0,
                    kCFNetworkProxiesHTTPSEnable as String: 0,
                    kCFNetworkProxiesSOCKSEnable as String: 1,
                    kCFNetworkProxiesSOCKSProxy as String: ep.host,
                    kCFNetworkProxiesSOCKSPort as String: ep.port,
                    kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
                    kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0,
                    kCFNetworkProxiesExcludeSimpleHostnames as String: 1,
                    kCFNetworkProxiesExceptionsList as String: exceptions
                ]
            }
        }
    }

    private static func directProxyDictionary() -> [AnyHashable: Any] {
        [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPSEnable as String: 0,
            kCFNetworkProxiesSOCKSEnable as String: 0,
            kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
            kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0
        ]
    }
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

/// Online translation endpoint & proxy configuration.
/// API keys are NEVER encoded into `settings.json` or JSON backups; they live in macOS Keychain
/// bound strictly to the validated endpoint origin (`KeychainSecretStore`).
public struct OnlineTranslationConfig: Codable, Equatable, Sendable {
    public var openAIEndpoint: String
    public var openAIModel: String
    public var openAISystemPrompt: String
    public var deepLUseFreeAPI: Bool
    public var proxyMode: TranslationProxyMode
    public var customProxyURL: String

    /// Transient migration-only holders populated if decoding an older v1.0.0 settings file.
    /// Never written back by `encode(to:)`.
    public var legacyMigratedOpenAIKey: String?
    public var legacyMigratedDeepLKey: String?

    public init(
        openAIEndpoint: String = "https://api.openai.com/v1/chat/completions",
        openAIModel: String = "gpt-4o-mini",
        openAISystemPrompt: String = "You are a concise, accurate translator. Return only the translated text without commentary.",
        deepLUseFreeAPI: Bool = true,
        proxyMode: TranslationProxyMode = .system,
        customProxyURL: String = ""
    ) {
        self.openAIEndpoint = openAIEndpoint
        self.openAIModel = openAIModel
        self.openAISystemPrompt = openAISystemPrompt
        self.deepLUseFreeAPI = deepLUseFreeAPI
        self.proxyMode = proxyMode
        self.customProxyURL = customProxyURL
        self.legacyMigratedOpenAIKey = nil
        self.legacyMigratedDeepLKey = nil
    }

    private enum CodingKeys: String, CodingKey {
        case openAIEndpoint
        case openAIModel
        case openAISystemPrompt
        case deepLUseFreeAPI
        case proxyMode
        case customProxyURL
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
        proxyMode = try c.decodeIfPresent(TranslationProxyMode.self, forKey: .proxyMode) ?? .system
        customProxyURL = try c.decodeIfPresent(String.self, forKey: .customProxyURL) ?? ""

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
        try c.encode(proxyMode, forKey: .proxyMode)
        try c.encode(customProxyURL, forKey: .customProxyURL)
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

    /// Stable cache/session key representing effective proxy routing.
    public var proxyCacheSignature: String {
        switch proxyMode {
        case .system:
            return "system"
        case .direct:
            return "direct"
        case .custom:
            if let parsed = TranslationProxyEndpoint.parse(customProxyURL) {
                return "custom:\(parsed.normalizedURLString)"
            }
            return "custom:invalid:\(customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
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

public struct EngineTranslationOutput: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var engine: TranslationEngineKind
    public var engineName: String
    public var translatedText: String
    public var isLoading: Bool
    public var isError: Bool
    public var errorMessage: String?
    public var needsLanguagePackDownload: Bool
    public var latencyMs: Int?

    public init(
        engine: TranslationEngineKind,
        engineName: String,
        translatedText: String = "",
        isLoading: Bool = false,
        isError: Bool = false,
        errorMessage: String? = nil,
        needsLanguagePackDownload: Bool = false,
        latencyMs: Int? = nil
    ) {
        self.id = engine.rawValue
        self.engine = engine
        self.engineName = engineName
        self.translatedText = translatedText
        self.isLoading = isLoading
        self.isError = isError
        self.errorMessage = errorMessage
        self.needsLanguagePackDownload = needsLanguagePackDownload
        self.latencyMs = latencyMs
    }

    public var hasSuccessfulText: Bool {
        !isLoading && !isError && !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct TranslationResult: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var sourceText: String
    public var translatedText: String
    public var sourceLanguageCode: String
    public var targetLanguageCode: String
    public var engineUsed: String
    public var engineOutputs: [EngineTranslationOutput]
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
        engineOutputs: [EngineTranslationOutput] = [],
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
        self.engineOutputs = engineOutputs
        self.dictionaryEntry = dictionaryEntry
        self.isSingleWord = isSingleWord
        self.needsLanguagePackDownload = needsLanguagePackDownload
        self.isError = isError
        self.errorMessage = errorMessage
        self.timestamp = timestamp
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceText, translatedText, sourceLanguageCode, targetLanguageCode
        case engineUsed, engineOutputs, dictionaryEntry, isSingleWord
        case needsLanguagePackDownload, isError, errorMessage, timestamp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        sourceText = try c.decode(String.self, forKey: .sourceText)
        translatedText = try c.decode(String.self, forKey: .translatedText)
        sourceLanguageCode = try c.decode(String.self, forKey: .sourceLanguageCode)
        targetLanguageCode = try c.decode(String.self, forKey: .targetLanguageCode)
        engineUsed = try c.decode(String.self, forKey: .engineUsed)
        engineOutputs = try c.decodeIfPresent([EngineTranslationOutput].self, forKey: .engineOutputs) ?? []
        dictionaryEntry = try c.decodeIfPresent(DictionaryEntry.self, forKey: .dictionaryEntry)
        isSingleWord = try c.decodeIfPresent(Bool.self, forKey: .isSingleWord) ?? false
        needsLanguagePackDownload = try c.decodeIfPresent(Bool.self, forKey: .needsLanguagePackDownload) ?? false
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
    }

    /// True when the result holds a real translation (or valid dictionary fallback) safe to store in history/vocab.
    /// In multi-engine mode, requires at least one engine to have actually succeeded (never persists streaming placeholders).
    public var isPersistableResult: Bool {
        guard !isError, !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if !engineOutputs.isEmpty {
            return engineOutputs.contains(where: \.hasSuccessfulText)
        }
        return true
    }
}
