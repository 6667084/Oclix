import Foundation
import OclixCore

@MainActor
public final class TranslationCoordinator {
    public static let shared = TranslationCoordinator()

    private struct CacheKey: Hashable {
        let engine: TranslationEngineKind
        let endpointOrMode: String
        let source: String
        let target: String
        let text: String
        let showDict: Bool
    }

    private var cache: [CacheKey: TranslationResult] = [:]
    private var cacheOrder: [CacheKey] = []
    private let maxCacheEntries = 200

    private init() {}

    public func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    public func resolveDirection(
        for text: String,
        settings: TranslationSettings
    ) -> (source: String, target: String, isExplicitSource: Bool) {
        switch settings.directionMode {
        case .fixedPair:
            return (settings.fixedSourceLanguage, settings.fixedTargetLanguage, true)
        case .autoChineseEnglish:
            let detected = DictionaryService.detectLanguageCode(for: text)
            if detected == "zh-Hans" || detected == "zh-Hant" {
                return (detected, "en", false)
            } else {
                return (detected, "zh-Hans", false)
            }
        }
    }

    public static func friendlyEngineName(_ engine: TranslationEngineKind, language: AppLanguage) -> String {
        let zh = L10n.resolvedCode(for: language) == "zh-Hans"
        switch engine {
        case .appleOffline:
            return zh ? "Apple 离线" : "Apple Offline"
        case .openAICompatible:
            return "OpenAI / AI"
        case .deepL:
            return "DeepL"
        case .googleWeb:
            return "Google"
        }
    }

    public func translate(
        text: String,
        settings: TranslationSettings,
        appLanguage: AppLanguage
    ) async -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (sourceCode, targetCode, isExplicitSource) = resolveDirection(for: trimmed, settings: settings)
        let isWord = TextFormatting.isLikelySingleWord(trimmed)

        let endpointMarker: String
        switch settings.engine {
        case .appleOffline: endpointMarker = "apple"
        case .openAICompatible: endpointMarker = "\(settings.onlineConfig.openAIEndpoint)|\(settings.onlineConfig.openAIModel)|\(settings.onlineConfig.openAISystemPrompt)"
        case .deepL: endpointMarker = settings.onlineConfig.deepLUseFreeAPI ? "deepl-free" : "deepl-pro"
        case .googleWeb: endpointMarker = "google"
        }

        let key = CacheKey(
            engine: settings.engine,
            endpointOrMode: endpointMarker,
            source: sourceCode,
            target: targetCode,
            text: trimmed,
            showDict: isWord && settings.showDictionaryDefinitions
        )

        if let cached = lookupCache(key) {
            if !Task.isCancelled && isWord && settings.autoSpeakWords && !cached.needsLanguagePackDownload && !cached.isError {
                SpeechService.shared.speak(trimmed, languageCode: sourceCode, accent: settings.speechAccent)
            }
            return cached
        }

        // Run offline dictionary lookup concurrently off the main thread while translation executes!
        async let dictTask: DictionaryEntry? = {
            guard isWord && settings.showDictionaryDefinitions else { return nil }
            return await Task.detached(priority: .userInitiated) {
                DictionaryService.lookupWord(trimmed)
            }.value
        }()

        var translatedText = ""
        var needsDownload = false
        var isError = false
        var errorMessage: String? = nil
        let engineLabel = Self.friendlyEngineName(settings.engine, language: appLanguage)

        var translationError: Error? = nil
        switch settings.engine {
        case .appleOffline:
            do {
                translatedText = try await AppleTranslationBridge.shared.translate(
                    text: trimmed,
                    sourceCode: sourceCode,
                    targetCode: targetCode
                )
            } catch {
                translationError = error
            }

        case .openAICompatible, .deepL, .googleWeb:
            do {
                translatedText = try await OnlineTranslationProvider.translate(
                    text: trimmed,
                    sourceCode: sourceCode,
                    targetCode: targetCode,
                    explicitSourceLanguage: isExplicitSource,
                    engine: settings.engine,
                    config: settings.onlineConfig
                )
            } catch {
                translationError = error
            }
        }

        let dictEntry = await dictTask

        if let err = translationError {
            if settings.engine == .appleOffline {
                if let appleErr = err as? AppleTranslationError, case .languagePackNotInstalled = appleErr {
                    needsDownload = true
                    if let summary = dictEntry?.compactSummary, !summary.isEmpty {
                        translatedText = summary
                    } else {
                        isError = true
                        errorMessage = L10n.tr("trans.lang_pack_missing", language: appLanguage)
                    }
                } else {
                    if let summary = dictEntry?.compactSummary, !summary.isEmpty {
                        translatedText = summary
                    } else {
                        isError = true
                        errorMessage = err.localizedDescription
                    }
                }
            } else {
                isError = true
                errorMessage = "[\(engineLabel)] \(err.localizedDescription)"
            }
        }

        // Only auto-pronounce when task was not cancelled and we have a clean non-error result
        if !Task.isCancelled && isWord && settings.autoSpeakWords && !needsDownload && !isError {
            SpeechService.shared.speak(trimmed, languageCode: sourceCode, accent: settings.speechAccent)
        }

        let result = TranslationResult(
            sourceText: trimmed,
            translatedText: translatedText,
            sourceLanguageCode: sourceCode,
            targetLanguageCode: targetCode,
            engineUsed: engineLabel,
            dictionaryEntry: dictEntry,
            isSingleWord: isWord,
            needsLanguagePackDownload: needsDownload,
            isError: isError,
            errorMessage: errorMessage
        )

        if !Task.isCancelled && !result.needsLanguagePackDownload && result.isPersistableResult {
            storeCache(key, value: result)
        }
        return result
    }

    private func lookupCache(_ key: CacheKey) -> TranslationResult? {
        guard let value = cache[key] else { return nil }
        if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
            cacheOrder.append(key)
        }
        return value
    }

    private func storeCache(_ key: CacheKey, value: TranslationResult) {
        if cache[key] == nil, cacheOrder.count >= maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        } else if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
        }
        cache[key] = value
        cacheOrder.append(key)
    }
}
