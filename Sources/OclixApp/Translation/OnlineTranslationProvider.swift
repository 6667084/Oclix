import Foundation
import OclixCore

public enum OnlineTranslationError: LocalizedError {
    case missingAPIKey(String)
    case invalidEndpoint
    case httpError(Int, String)
    case malformedResponse

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let engine):
            return "API Key is not configured for \(engine)."
        case .invalidEndpoint:
            return "Invalid translation API endpoint URL."
        case .httpError(let code, let body):
            return "HTTP \(code): \(body.prefix(160))"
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
        engine: TranslationEngineKind,
        config: OnlineTranslationConfig
    ) async throws -> String {
        switch engine {
        case .appleOffline:
            return text
        case .openAICompatible:
            return try await translateOpenAI(text: text, targetCode: targetCode, config: config)
        case .deepL:
            return try await translateDeepL(text: text, targetCode: targetCode, config: config)
        case .googleWeb:
            return try await translateGoogleWeb(text: text, sourceCode: sourceCode, targetCode: targetCode)
        }
    }

    private static func translateOpenAI(
        text: String,
        targetCode: String,
        config: OnlineTranslationConfig
    ) async throws -> String {
        guard let url = URL(string: config.openAIEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw OnlineTranslationError.invalidEndpoint
        }
        let isLocalhost = (url.host == "127.0.0.1" || url.host == "localhost")
        let key = config.openAIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty && !isLocalhost {
            throw OnlineTranslationError.missingAPIKey("OpenAI-Compatible API")
        }

        let targetName = SupportedLanguageOption.all.first(where: { $0.code == targetCode })?.nameEn ?? targetCode
        let systemPrompt = config.openAISystemPrompt.isEmpty
            ? "You are a precise translator. Translate the user text into \(targetName). Output only the translation."
            : "\(config.openAISystemPrompt)\nTarget language: \(targetName)."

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
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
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
        targetCode: String,
        config: OnlineTranslationConfig
    ) async throws -> String {
        let key = config.deepLKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw OnlineTranslationError.missingAPIKey("DeepL")
        }

        let host = config.deepLUseFreeAPI ? "https://api-free.deepl.com/v2/translate" : "https://api.deepl.com/v2/translate"
        guard let url = URL(string: host) else { throw OnlineTranslationError.invalidEndpoint }

        let deepLTarget = mapToDeepLCode(targetCode)
        let payload: [String: Any] = [
            "text": [text],
            "target_lang": deepLTarget
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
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
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = components?.url else { throw OnlineTranslationError.invalidEndpoint }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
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

    private static func mapToDeepLCode(_ code: String) -> String {
        switch code {
        case "zh-Hans": return "ZH-HANS"
        case "zh-Hant": return "ZH-HANT"
        case "en": return "EN-US"
        default: return code.prefix(2).uppercased()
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
