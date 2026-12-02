import Foundation
import OclixCore

@MainActor
public final class TranslationCoordinator {
    public static let shared = TranslationCoordinator()

    private init() {}

    public func resolveDirection(
        for text: String,
        settings: TranslationSettings
    ) -> (source: String, target: String) {
        switch settings.directionMode {
        case .fixedPair:
            return (settings.fixedSourceLanguage, settings.fixedTargetLanguage)
        case .autoChineseEnglish:
            let detected = DictionaryService.detectLanguageCode(for: text)
            if detected == "zh-Hans" || detected == "zh-Hant" {
                return (detected, "en")
            } else {
                return (detected, "zh-Hans")
            }
        }
    }

    public func translate(
        text: String,
        settings: TranslationSettings,
        appLanguage: AppLanguage
    ) async -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (sourceCode, targetCode) = resolveDirection(for: trimmed, settings: settings)
        let isWord = TextFormatting.isLikelySingleWord(trimmed)

        let dictEntry: DictionaryEntry? = (isWord && settings.showDictionaryDefinitions)
            ? DictionaryService.lookupWord(trimmed)
            : nil

        var translatedText = ""
        var needsDownload = false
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
                    translatedText = dictEntry?.compactSummary.isEmpty == false
                        ? (dictEntry?.compactSummary ?? "")
                        : L10n.tr("trans.lang_pack_missing", language: appLanguage)
                } else {
                    translatedText = dictEntry?.compactSummary.isEmpty == false
                        ? (dictEntry?.compactSummary ?? "")
                        : err.localizedDescription
                }
            } catch {
                translatedText = error.localizedDescription
            }

        case .openAICompatible, .deepL, .googleWeb:
            engineLabel = settings.engine.rawValue
            do {
                translatedText = try await OnlineTranslationProvider.translate(
                    text: trimmed,
                    sourceCode: sourceCode,
                    targetCode: targetCode,
                    engine: settings.engine,
                    config: settings.onlineConfig
                )
            } catch {
                translatedText = "[\(engineLabel)] \(error.localizedDescription)"
            }
        }

        if isWord && settings.autoSpeakWords && !needsDownload {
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
            needsLanguagePackDownload: needsDownload
        )
    }
}
