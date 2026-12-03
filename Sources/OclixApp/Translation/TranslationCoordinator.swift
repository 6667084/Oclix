import Foundation
import OclixCore

@MainActor
public final class TranslationCoordinator {
    public static let shared = TranslationCoordinator()

    private struct CacheKey: Hashable {
        let engines: [TranslationEngineKind]
        let configMarker: String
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

    public func cachedResult(for text: String, settings: TranslationSettings) -> TranslationResult? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let (sourceCode, targetCode, _) = resolveDirection(for: trimmed, settings: settings)
        let isWord = TextFormatting.isLikelySingleWord(trimmed)
        let activeEngines = settings.effectiveEngines
        let configMarker = Self.configMarker(for: activeEngines, onlineConfig: settings.onlineConfig)
        let key = CacheKey(
            engines: activeEngines,
            configMarker: configMarker,
            source: sourceCode,
            target: targetCode,
            text: trimmed,
            showDict: isWord && settings.showDictionaryDefinitions
        )
        return cache[key]
    }

    /// Concurrently translates across all enabled engines (+ offline dictionary for single words).
    /// When multiple engines are active, invokes `onPartialResult` incrementally as each engine finishes
    /// so fast engines (Apple Offline / Google) render immediately without waiting for slower LLM responses.
    public func translate(
        text: String,
        settings: TranslationSettings,
        appLanguage: AppLanguage,
        onPartialResult: (@MainActor (TranslationResult) -> Void)? = nil
    ) async -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let (sourceCode, targetCode, isExplicitSource) = resolveDirection(for: trimmed, settings: settings)
        let isWord = TextFormatting.isLikelySingleWord(trimmed)
        let activeEngines = settings.effectiveEngines

        let configMarker = Self.configMarker(for: activeEngines, onlineConfig: settings.onlineConfig)
        let key = CacheKey(
            engines: activeEngines,
            configMarker: configMarker,
            source: sourceCode,
            target: targetCode,
            text: trimmed,
            showDict: isWord && settings.showDictionaryDefinitions
        )

        if let cached = lookupCache(key) {
            if !Task.isCancelled && isWord && settings.autoSpeakWords && !cached.isError {
                SpeechService.shared.speak(trimmed, languageCode: sourceCode, accent: settings.speechAccent)
            }
            return cached
        }

        // Start offline dictionary lookup concurrently off the main thread without blocking fast engine streaming
        final class DictResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var completed = false
            private var value: DictionaryEntry?
            func set(_ entry: DictionaryEntry?) {
                lock.lock()
                value = entry
                completed = true
                lock.unlock()
            }
            func getIfReady() -> (ready: Bool, value: DictionaryEntry?) {
                lock.lock()
                defer { lock.unlock() }
                return (completed, value)
            }
        }
        let dictBox = DictResultBox()
        let dictTask: Task<DictionaryEntry?, Never> = Task.detached(priority: .userInitiated) {
            guard isWord && settings.showDictionaryDefinitions else {
                dictBox.set(nil)
                return nil
            }
            if Task.isCancelled { return nil }
            let found = DictionaryService.lookupWord(trimmed)
            dictBox.set(found)
            return found
        }
        defer { dictTask.cancel() }

        // Initial loading placeholders in deterministic engine order
        var outputsByIndex: [EngineTranslationOutput] = activeEngines.map { engine in
            EngineTranslationOutput(
                engine: engine,
                engineName: Self.friendlyEngineName(engine, language: appLanguage),
                isLoading: true
            )
        }

        let onlineConfig = settings.onlineConfig
        var latestDict: DictionaryEntry? = nil
        var didSpeak = false

        // Run all enabled engines concurrently via TaskGroup
        await withTaskGroup(of: (Int, EngineTranslationOutput).self) { group in
            for (idx, engine) in activeEngines.enumerated() {
                let engineLabel = Self.friendlyEngineName(engine, language: appLanguage)
                group.addTask {
                    let started = CFAbsoluteTimeGetCurrent()
                    do {
                        let translated: String
                        switch engine {
                        case .appleOffline:
                            translated = try await AppleTranslationBridge.shared.translate(
                                text: trimmed,
                                sourceCode: sourceCode,
                                targetCode: targetCode
                            )
                        case .openAICompatible, .deepL, .googleWeb:
                            translated = try await OnlineTranslationProvider.translate(
                                text: trimmed,
                                sourceCode: sourceCode,
                                targetCode: targetCode,
                                explicitSourceLanguage: isExplicitSource,
                                engine: engine,
                                config: onlineConfig
                            )
                        }
                        let latency = max(1, Int(((CFAbsoluteTimeGetCurrent() - started) * 1000).rounded()))
                        return (
                            idx,
                            EngineTranslationOutput(
                                engine: engine,
                                engineName: engineLabel,
                                translatedText: translated,
                                isLoading: false,
                                isError: false,
                                errorMessage: nil,
                                needsLanguagePackDownload: false,
                                latencyMs: latency
                            )
                        )
                    } catch is CancellationError {
                        return (
                            idx,
                            EngineTranslationOutput(
                                engine: engine,
                                engineName: engineLabel,
                                isLoading: false,
                                isError: true,
                                errorMessage: "Cancelled"
                            )
                        )
                    } catch {
                        let latency = max(1, Int(((CFAbsoluteTimeGetCurrent() - started) * 1000).rounded()))
                        var needsPack = false
                        var errText = error.localizedDescription
                        if engine == .appleOffline,
                           let appleErr = error as? AppleTranslationError,
                           case .languagePackNotInstalled = appleErr {
                            needsPack = true
                            errText = L10n.tr("trans.lang_pack_missing", language: appLanguage)
                        }
                        return (
                            idx,
                            EngineTranslationOutput(
                                engine: engine,
                                engineName: engineLabel,
                                translatedText: "",
                                isLoading: false,
                                isError: true,
                                errorMessage: errText,
                                needsLanguagePackDownload: needsPack,
                                latencyMs: latency
                            )
                        )
                    }
                }
            }

            for await (idx, output) in group {
                if Task.isCancelled { break }
                outputsByIndex[idx] = output

                // Attach dictionary entry ONLY if already ready (never stall fast streaming engines!)
                if latestDict == nil {
                    let readyState = dictBox.getIfReady()
                    if readyState.ready {
                        latestDict = readyState.value
                    }
                }

                // Stream intermediate multi-engine progress live to the popup
                if activeEngines.count > 1,
                   let onPartialResult,
                   outputsByIndex.contains(where: \.isLoading) {
                    let partial = Self.assembleResult(
                        sourceText: trimmed,
                        sourceCode: sourceCode,
                        targetCode: targetCode,
                        isSingleWord: isWord,
                        outputs: outputsByIndex,
                        dictEntry: latestDict,
                        appLanguage: appLanguage,
                        isFinal: false
                    )
                    if !didSpeak && isWord && settings.autoSpeakWords && partial.isPersistableResult {
                        didSpeak = true
                        SpeechService.shared.speak(trimmed, languageCode: sourceCode, accent: settings.speechAccent)
                    }
                    onPartialResult(partial)
                }
            }
        }

        if !Task.isCancelled && latestDict == nil && isWord && settings.showDictionaryDefinitions {
            latestDict = await dictTask.value
        }

        // Apply offline dictionary fallback for Apple Offline single-word failures when dictionary has definitions
        if let summary = latestDict?.compactSummary, !summary.isEmpty {
            for idx in outputsByIndex.indices {
                if outputsByIndex[idx].engine == .appleOffline && outputsByIndex[idx].isError {
                    outputsByIndex[idx].translatedText = summary
                    outputsByIndex[idx].isError = false
                    outputsByIndex[idx].errorMessage = nil
                }
            }
        }

        let finalResult = Self.assembleResult(
            sourceText: trimmed,
            sourceCode: sourceCode,
            targetCode: targetCode,
            isSingleWord: isWord,
            outputs: outputsByIndex,
            dictEntry: latestDict,
            appLanguage: appLanguage,
            isFinal: true
        )

        if !Task.isCancelled && !didSpeak && isWord && settings.autoSpeakWords && finalResult.isPersistableResult {
            SpeechService.shared.speak(trimmed, languageCode: sourceCode, accent: settings.speechAccent)
        }

        let allSucceeded = !outputsByIndex.isEmpty && outputsByIndex.allSatisfy(\.hasSuccessfulText)
        if !Task.isCancelled && allSucceeded && !finalResult.needsLanguagePackDownload && finalResult.isPersistableResult {
            storeCache(key, value: finalResult)
        }
        return finalResult
    }

    private static func assembleResult(
        sourceText: String,
        sourceCode: String,
        targetCode: String,
        isSingleWord: Bool,
        outputs: [EngineTranslationOutput],
        dictEntry: DictionaryEntry?,
        appLanguage: AppLanguage,
        isFinal: Bool
    ) -> TranslationResult {
        let firstSuccess = outputs.first(where: \.hasSuccessfulText)
        let anyNeedsPack = outputs.contains(where: \.needsLanguagePackDownload)
        let anyLoading = outputs.contains(where: \.isLoading)

        let primaryText: String
        let isError: Bool
        let errorMessage: String?

        if let good = firstSuccess {
            primaryText = good.translatedText
            isError = false
            errorMessage = nil
        } else if !isFinal && anyLoading {
            primaryText = L10n.tr("trans.popup.translating", language: appLanguage)
            isError = false
            errorMessage = nil
        } else {
            primaryText = ""
            isError = true
            let errSummaries = outputs
                .filter { $0.isError }
                .compactMap { out -> String? in
                    guard let msg = out.errorMessage, !msg.isEmpty else { return nil }
                    return outputs.count > 1 ? "[\(out.engineName)] \(msg)" : msg
                }
            errorMessage = errSummaries.isEmpty ? "Translation failed." : errSummaries.joined(separator: "\n")
        }

        let headerEngineLabel: String
        if outputs.count == 1, let only = outputs.first {
            headerEngineLabel = only.engineName
        } else {
            let names = outputs.map(\.engineName)
            if names.count <= 2 {
                headerEngineLabel = names.joined(separator: " + ")
            } else {
                headerEngineLabel = L10n.tr("trans.multi_engine_count", language: appLanguage, names.count)
            }
        }

        return TranslationResult(
            sourceText: sourceText,
            translatedText: primaryText,
            sourceLanguageCode: sourceCode,
            targetLanguageCode: targetCode,
            engineUsed: headerEngineLabel,
            engineOutputs: outputs,
            dictionaryEntry: dictEntry,
            isSingleWord: isSingleWord,
            needsLanguagePackDownload: anyNeedsPack,
            isError: isError,
            errorMessage: errorMessage
        )
    }

    private static func configMarker(for engines: [TranslationEngineKind], onlineConfig: OnlineTranslationConfig) -> String {
        var parts: [String] = []
        if engines.contains(.openAICompatible) {
            parts.append("openai:\(onlineConfig.openAIEndpoint)|\(onlineConfig.openAIModel)|\(onlineConfig.openAISystemPrompt)")
        }
        if engines.contains(.deepL) {
            parts.append(onlineConfig.deepLUseFreeAPI ? "deepl-free" : "deepl-pro")
        }
        if engines.contains(where: { $0 != .appleOffline }) {
            parts.append("proxy:\(onlineConfig.proxyCacheSignature)")
        }
        return parts.joined(separator: ";")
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
