import Foundation
import OclixCore

public enum OnlineTranslationError: LocalizedError, Sendable {
    case missingAPIKey(String)
    case invalidEndpoint(String)
    case unsupportedLanguagePair(String)
    case httpError(Int, String)
    case malformedResponse

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let engine):
            return "API Key is not configured for \(engine)."
        case .invalidEndpoint(let detail):
            return detail
        case .unsupportedLanguagePair(let detail):
            return detail
        case .httpError(let code, let body):
            let sanitized = body.replacingOccurrences(of: "\n", with: " ").prefix(120)
            return "HTTP \(code): \(sanitized)"
        case .malformedResponse:
            return "Unexpected response payload from translation service."
        }
    }
}

public enum OnlineTranslationProvider {
    public static func translate(
        text: String,
        sourceCode: String,
        targetCode: String,
        explicitSourceLanguage: Bool,
        engine: TranslationEngineKind,
        config: OnlineTranslationConfig
    ) async throws -> String {
        switch engine {
        case .appleOffline:
            return text
        case .openAICompatible:
            let trimmedEndpoint = config.openAIEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard KeychainSecretStore.validatedOrigin(forEndpoint: trimmedEndpoint) != nil,
                  let url = URL(string: trimmedEndpoint),
                  let host = url.host else {
                throw OnlineTranslationError.invalidEndpoint(
                    "Invalid endpoint URL. Remote endpoints must use HTTPS; HTTP is only allowed on localhost/127.0.0.1."
                )
            }
            let isLocalhost = KeychainSecretStore.isLoopbackHost(host)
            // Read Keychain once up front for all chunks (eliminating per-chunk securityd IPC)
            let key = config.currentOpenAIKey().trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty && !isLocalhost {
                throw OnlineTranslationError.missingAPIKey("OpenAI-Compatible API (\(host))")
            }
            return try await translateChunked(text: text, maxUTF8Bytes: 6000) { chunk in
                try await translateOpenAI(
                    text: chunk,
                    url: url,
                    apiKey: key,
                    sourceCode: sourceCode,
                    targetCode: targetCode,
                    explicitSource: explicitSourceLanguage,
                    config: config
                )
            }
        case .deepL:
            let key = config.currentDeepLKey().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else {
                throw OnlineTranslationError.missingAPIKey("DeepL")
            }
            return try await translateChunked(text: text, maxUTF8Bytes: 24_000) { chunk in
                try await translateDeepL(
                    text: chunk,
                    apiKey: key,
                    sourceCode: sourceCode,
                    targetCode: targetCode,
                    explicitSource: explicitSourceLanguage,
                    config: config
                )
            }
        case .googleWeb:
            return try await translateChunked(text: text, maxUTF8Bytes: 1200) { chunk in
                try await translateGoogleWeb(
                    text: chunk,
                    sourceCode: sourceCode,
                    targetCode: targetCode
                )
            }
        }
    }

    public struct TextChunk: Equatable, Sendable {
        public let text: String
        public let trailingSeparator: String
    }

    /// Splits long documents along paragraph boundaries while preserving exact separators
    /// so hard-split oversized paragraphs do not acquire artificial blank lines upon reassembly.
    public static func chunkTextWithBoundaries(_ text: String, maxUTF8Bytes: Int) -> [TextChunk] {
        guard text.utf8.count > maxUTF8Bytes else {
            return [TextChunk(text: text, trailingSeparator: "")]
        }
        let paragraphs = text.components(separatedBy: "\n\n")
        var chunks: [TextChunk] = []
        var buffer = ""

        func flushBuffer(trailing: String) {
            if !buffer.isEmpty {
                chunks.append(TextChunk(text: buffer, trailingSeparator: trailing))
                buffer = ""
            }
        }

        for (pIdx, para) in paragraphs.enumerated() {
            let isLastPara = (pIdx == paragraphs.count - 1)
            let paraTrailing = isLastPara ? "" : "\n\n"

            let candidate = buffer.isEmpty ? para : "\(buffer)\n\n\(para)"
            if candidate.utf8.count <= maxUTF8Bytes {
                buffer = candidate
                continue
            }
            flushBuffer(trailing: "\n\n")

            if para.utf8.count <= maxUTF8Bytes {
                buffer = para
                continue
            }

            // Oversized single paragraph: split in O(N) tracking UTF-8 byte length incrementally
            var piece = ""
            var pieceBytes = 0
            for ch in para {
                let chBytes = ch.utf8.count
                if pieceBytes + chBytes > maxUTF8Bytes && !piece.isEmpty {
                    chunks.append(TextChunk(text: piece, trailingSeparator: ""))
                    piece = String(ch)
                    pieceBytes = chBytes
                } else {
                    piece.append(ch)
                    pieceBytes += chBytes
                }
            }
            if !piece.isEmpty {
                chunks.append(TextChunk(text: piece, trailingSeparator: paraTrailing))
            }
        }
        flushBuffer(trailing: "")
        return chunks
    }

    public static func chunkText(_ text: String, maxUTF8Bytes: Int) -> [String] {
        chunkTextWithBoundaries(text, maxUTF8Bytes: maxUTF8Bytes).map(\.text)
    }

    private static func translateChunked(
        text: String,
        maxUTF8Bytes: Int,
        worker: @escaping @Sendable (String) async throws -> String
    ) async throws -> String {
        let chunks = chunkTextWithBoundaries(text, maxUTF8Bytes: maxUTF8Bytes)
        if chunks.count == 1 {
            try Task.checkCancellation()
            return try await worker(chunks[0].text)
        }

        // Bounded concurrency (up to 3 in-flight chunks) preserving exact paragraph order
        let maxConcurrency = 3
        var results = Array<String?>(repeating: nil, count: chunks.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var nextIdx = 0
            func enqueue() {
                guard nextIdx < chunks.count else { return }
                let idx = nextIdx
                let chunkText = chunks[idx].text
                nextIdx += 1
                group.addTask {
                    try Task.checkCancellation()
                    let out = try await worker(chunkText)
                    return (idx, out)
                }
            }
            for _ in 0..<min(maxConcurrency, chunks.count) { enqueue() }
            while let (idx, translated) = try await group.next() {
                results[idx] = translated
                enqueue()
            }
        }

        var combined = ""
        for idx in 0..<chunks.count {
            combined += results[idx] ?? ""
            if idx < chunks.count - 1 {
                combined += chunks[idx].trailingSeparator
            }
        }
        return combined
    }

    private static func translateOpenAI(
        text: String,
        url: URL,
        apiKey: String,
        sourceCode: String,
        targetCode: String,
        explicitSource: Bool,
        config: OnlineTranslationConfig
    ) async throws -> String {
        let targetName = SupportedLanguageOption.all.first(where: { $0.code == targetCode })?.nameEn ?? targetCode
        let sourceName = SupportedLanguageOption.all.first(where: { $0.code == sourceCode })?.nameEn ?? sourceCode
        let sourceClause = explicitSource ? "Source language: \(sourceName). " : ""
        let systemPrompt = config.openAISystemPrompt.isEmpty
            ? "You are a precise translator. \(sourceClause)Translate the user text into \(targetName). Output only the translation."
            : "\(config.openAISystemPrompt)\n\(sourceClause)Target language: \(targetName)."

        let body: [String: Any] = [
            "model": config.openAIModel.isEmpty ? "gpt-4o-mini" : config.openAIModel,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": text]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await SameOriginSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OnlineTranslationError.malformedResponse }
        guard (200...299).contains(http.statusCode) else {
            throw OnlineTranslationError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw OnlineTranslationError.malformedResponse
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func translateDeepL(
        text: String,
        apiKey: String,
        sourceCode: String,
        targetCode: String,
        explicitSource: Bool,
        config: OnlineTranslationConfig
    ) async throws -> String {
        let host = config.deepLUseFreeAPI ? "https://api-free.deepl.com/v2/translate" : "https://api.deepl.com/v2/translate"
        guard let url = URL(string: host) else {
            throw OnlineTranslationError.invalidEndpoint("Invalid DeepL endpoint URL.")
        }

        guard let deepLTarget = mapToDeepLTargetCode(targetCode) else {
            throw OnlineTranslationError.unsupportedLanguagePair("DeepL does not support target language '\(targetCode)'.")
        }
        var payload: [String: Any] = [
            "text": [text],
            "target_lang": deepLTarget
        ]
        if explicitSource {
            guard let deepLSource = mapToDeepLSourceCode(sourceCode) else {
                throw OnlineTranslationError.unsupportedLanguagePair("DeepL does not support fixed source language '\(sourceCode)'.")
            }
            payload["source_lang"] = deepLSource
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await SameOriginSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OnlineTranslationError.malformedResponse }
        guard (200...299).contains(http.statusCode) else {
            throw OnlineTranslationError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let translations = json["translations"] as? [[String: Any]],
              let translated = translations.first?["text"] as? String else {
            throw OnlineTranslationError.malformedResponse
        }
        return translated.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func translateGoogleWeb(
        text: String,
        sourceCode: String,
        targetCode: String
    ) async throws -> String {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: sourceCode.isEmpty ? "auto" : mapToGoogleCode(sourceCode)),
            URLQueryItem(name: "tl", value: mapToGoogleCode(targetCode)),
            URLQueryItem(name: "dt", value: "t")
        ]
        guard let url = components?.url else {
            throw OnlineTranslationError.invalidEndpoint("Invalid Google Translate URL.")
        }

        // Send text in POST form body rather than GET query string to avoid URL length rejection
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "q", value: text)]
        let formBody = form.percentEncodedQuery ?? ""

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formBody.utf8)

        let (data, response) = try await SameOriginSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OnlineTranslationError.malformedResponse }
        guard (200...299).contains(http.statusCode) else {
            throw OnlineTranslationError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any] else {
            throw OnlineTranslationError.malformedResponse
        }
        let translated = segments.compactMap { seg -> String? in
            guard let arr = seg as? [Any], let chunk = arr.first as? String else { return nil }
            return chunk
        }.joined()
        return translated.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mapToDeepLTargetCode(_ code: String) -> String? {
        switch code {
        case "zh-Hans": return "ZH-HANS"
        case "zh-Hant": return "ZH-HANT"
        case "en": return "EN-US"
        case "ja": return "JA"
        case "ko": return "KO"
        case "fr": return "FR"
        case "de": return "DE"
        case "es": return "ES"
        case "it": return "IT"
        case "pt": return "PT-BR"
        case "ru": return "RU"
        case "ar": return "AR"
        default: return nil
        }
    }

    private static func mapToDeepLSourceCode(_ code: String) -> String? {
        switch code {
        case "zh-Hans", "zh-Hant": return "ZH"
        case "en": return "EN"
        case "ja": return "JA"
        case "ko": return "KO"
        case "fr": return "FR"
        case "de": return "DE"
        case "es": return "ES"
        case "it": return "IT"
        case "pt": return "PT"
        case "ru": return "RU"
        case "ar": return "AR"
        default: return nil
        }
    }

    private static func mapToGoogleCode(_ code: String) -> String {
        switch code {
        case "zh-Hans": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        default: return code
        }
    }
}

/// Blocks cross-origin HTTP redirects (e.g. 307/302) while reusing per-origin URLSessions
/// for TCP Keep-Alive, TLS 1.3 resumption, and HTTP/2 multiplexing.
private final class SameOriginSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static let poolLock = NSLock()
    private nonisolated(unsafe) static var pooledSessions: [String: (session: URLSession, delegate: SameOriginSession)] = [:]
    private static let maxPoolSize = 12

    private let allowedOrigin: String

    private init(allowedOrigin: String) {
        self.allowedOrigin = allowedOrigin
    }

    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url,
              let origin = normalizedOriginAllowingQuery(url) else {
            throw OnlineTranslationError.invalidEndpoint("Invalid translation request URL.")
        }
        let session = sharedSession(forOrigin: origin)
        return try await session.data(for: request)
    }

    private static func sharedSession(forOrigin origin: String) -> URLSession {
        poolLock.lock()
        defer { poolLock.unlock() }
        if let existing = pooledSessions[origin] {
            return existing.session
        }
        if pooledSessions.count >= maxPoolSize, let oldestKey = pooledSessions.keys.first {
            pooledSessions[oldestKey]?.session.finishTasksAndInvalidate()
            pooledSessions.removeValue(forKey: oldestKey)
        }
        let delegate = SameOriginSession(allowedOrigin: origin)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        cfg.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        pooledSessions[origin] = (session, delegate)
        return session
    }

    private static func normalizedOriginAllowingQuery(_ url: URL) -> String? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(),
              !host.isEmpty,
              comps.user == nil, comps.password == nil else {
            return nil
        }
        guard scheme == "https" || (scheme == "http" && KeychainSecretStore.isLoopbackHost(host)) else {
            return nil
        }
        if let port = comps.port {
            let def = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            return def ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let nextURL = request.url,
           let nextOrigin = Self.normalizedOriginAllowingQuery(nextURL),
           nextOrigin == allowedOrigin {
            completionHandler(request)
        } else {
            completionHandler(nil)
            task.cancel()
        }
    }
}
