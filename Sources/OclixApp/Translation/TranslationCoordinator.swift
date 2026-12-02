import Foundation
import OclixCore

@MainActor
public final class TranslationCoordinator {
    public static let shared = TranslationCoordinator()

    private init() {}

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

    public func translate(
        text: String,
        settings: TranslationSettings,
        appLanguage: AppLanguage
    ) async -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (sourceCode, targetCode, isExplicitSource) = resolveDirection(for: trimmed, settings: settings)
        let isWord = TextFormatting.isLikelySingleWord(trimmed)

        let dictEntry: DictionaryEntry? = (isWord && settings.showDictionaryDefinitions)
            ? DictionaryService.lookupWord(trimmed)
            : nil

        var translatedText = ""
        var needsDownload = false
        var isError = false
        var errorMessage: String? = nil
        var engineLabel = ""

        switch settings.engine {
        case .appleOffline:
            engineLabel = "Apple Offline"
            do {
                translatedText = try await AppleTranslationBridge.shared.translate(
                    text: trimmed,
                    sourceCode: sourceCode,
                    targetCode: targetCode
                )
            } catch let err as AppleTranslationError {
                if case .languagePackNotInstalled = err {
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
            } catch {
                isError = true
                errorMessage = error.localizedDescription
            }

        case .openAICompatible, .deepL, .googleWeb:
            engineLabel = settings.engine.rawValue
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
                isError = true
                errorMessage = "[\(engineLabel)] \(error.localizedDescription)"
            }
        }

        // Only auto-pronounce when task was not cancelled and we have a clean non-error result
        if !Task.isCancelled && isWord && settings.autoSpeakWords && !needsDownload && !isError {
            SpeechService.shared.speak(trimmed, languageCode: sourceCode, accent: settings.speechAccent)
        }

        return TranslationResult(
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
    }
}
