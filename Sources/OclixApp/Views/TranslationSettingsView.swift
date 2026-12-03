import AppKit
import OclixCore
import SwiftUI

public struct TranslationSettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject public var router: WindowRouter

    @State private var endpointDraft: String = ""
    @State private var modelDraft: String = ""
    @State private var systemPromptDraft: String = ""
    @State private var openAIKeyDraft: String = ""
    @State private var deepLKeyDraft: String = ""
    @State private var proxyURLDraft: String = ""
    @State private var openAIKeyLoadError: OSStatus?
    @State private var deepLKeyLoadError: OSStatus?
    @State private var openAIKeychainNotice: String?
    @State private var openAIKeychainNoticeIsError: Bool = false
    @State private var deepLKeychainNotice: String?
    @State private var deepLKeychainNoticeIsError: Bool = false
    @State private var proxyTestTask: Task<Void, Never>? = nil
    @State private var isTestingProxy: Bool = false
    @State private var proxyTestNotice: String? = nil
    @State private var proxyTestIsError: Bool = false
    @State private var keyLoadDebounceTask: Task<Void, Never>? = nil
    @State private var openAIKeyLoadTask: Task<Void, Never>? = nil
    @State private var deepLKeyLoadTask: Task<Void, Never>? = nil
    @State private var closeHandlerToken: UUID? = nil
    @State private var isSyncingDrafts = false
    @State private var openAIKeyDirty = false
    @State private var lastLoadedOpenAIKeyValue: String = ""
    @State private var lastLoadedOpenAIOrigin: String? = nil

    private enum PendingConfirmation {
        case clearOpenAIKey
        case clearDeepLKey
    }
    @State private var pendingConfirmation: PendingConfirmation? = nil

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
    }

    private var lang: AppLanguage { coordinator.settings.language }
    private var activeEngines: [TranslationEngineKind] { coordinator.settings.translation.effectiveEngines }

    public var body: some View {
        Form {
            if let warn = coordinator.legacyMigrationWarning {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L10n.tr("backup.legacy_key_warning", language: lang, warn), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                        Button(L10n.tr("backup.legacy_ack_button", language: lang)) {
                            coordinator.acknowledgeLegacyMigrationWarning()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }

            // Master switch + Multi-engine toggles
            Section(L10n.tr("trans.engines_section", language: lang)) {
                Toggle(L10n.tr("module.translation", language: lang), isOn: Binding(
                    get: { coordinator.settings.enableTranslationModule },
                    set: { val in coordinator.updateSettings { $0.enableTranslationModule = val } }
                ))

                ForEach(TranslationEngineKind.allCases) { kind in
                    let isOn = coordinator.settings.translation.isEngineEnabled(kind)
                    let isLastActive = isOn && activeEngines.count <= 1
                    Toggle(engineTitle(for: kind), isOn: Binding(
                        get: { isOn },
                        set: { enabled in
                            if kind == .openAICompatible { openAIKeychainNotice = nil }
                            if kind == .deepL { deepLKeychainNotice = nil }
                            coordinator.updateSettings { $0.translation.setEngine(kind, enabled: enabled) }
                            if enabled && kind == .openAICompatible {
                                reloadOpenAIKeyFromKeychain(forEndpoint: endpointDraft)
                            } else if enabled && kind == .deepL {
                                reloadDeepLKeyFromKeychain(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
                            }
                        }
                    ))
                    .disabled(isLastActive)
                }
            }

            // Network Proxy (applies to Google, DeepL, and remote OpenAI endpoints; localhost auto-bypasses)
            Section(L10n.tr("trans.proxy_section", language: lang)) {
                proxyConfigRows
            }

            if coordinator.settings.translation.isEngineEnabled(.openAICompatible) {
                Section(L10n.tr("trans.engine.openai", language: lang)) {
                    openAIConfigRows
                }
            }

            if coordinator.settings.translation.isEngineEnabled(.deepL) {
                Section(L10n.tr("trans.engine.deepl", language: lang)) {
                    deepLConfigRows
                }
            }

            // Language Direction
            Section(L10n.tr("trans.direction_section", language: lang)) {
                Picker(L10n.tr("trans.direction", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.directionMode },
                    set: { val in coordinator.updateSettings { $0.translation.directionMode = val } }
                )) {
                    Text(L10n.tr("trans.direction.auto", language: lang)).tag(TranslationDirectionMode.autoChineseEnglish)
                    Text(L10n.tr("trans.direction.fixed", language: lang)).tag(TranslationDirectionMode.fixedPair)
                }

                if coordinator.settings.translation.directionMode == .fixedPair {
                    Picker(L10n.tr("trans.source_lang", language: lang), selection: Binding(
                        get: { coordinator.settings.translation.fixedSourceLanguage },
                        set: { val in coordinator.updateSettings { $0.translation.fixedSourceLanguage = val } }
                    )) {
                        ForEach(SupportedLanguageOption.all) { opt in
                            Text(opt.displayName(language: lang)).tag(opt.code)
                        }
                    }
                    Picker(L10n.tr("trans.target_lang", language: lang), selection: Binding(
                        get: { coordinator.settings.translation.fixedTargetLanguage },
                        set: { val in coordinator.updateSettings { $0.translation.fixedTargetLanguage = val } }
                    )) {
                        ForEach(SupportedLanguageOption.all) { opt in
                            Text(opt.displayName(language: lang)).tag(opt.code)
                        }
                    }
                }
            }

            // Hover, Double-Tap Capture & Dictionary
            Section(L10n.tr("trans.hover_section", language: lang)) {
                Toggle(L10n.tr("trans.hover.enable", language: lang), isOn: Binding(
                    get: { coordinator.settings.translation.hoverEnabled },
                    set: { val in coordinator.updateSettings { $0.translation.hoverEnabled = val } }
                ))

                Picker(L10n.tr("trans.hover.key", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.hoverTriggerKey },
                    set: { val in coordinator.updateSettings { $0.translation.hoverTriggerKey = val } }
                )) {
                    ForEach(HoverTriggerKey.allCases) { k in
                        Text(k.displayName).tag(k)
                    }
                }

                Picker(L10n.tr("trans.hover.mode", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.hoverTriggerMode },
                    set: { val in coordinator.updateSettings { $0.translation.hoverTriggerMode = val } }
                )) {
                    Text(L10n.tr("trans.hover.mode.hold", language: lang)).tag(HoverTriggerMode.holdContinuous)
                    Text(L10n.tr("trans.hover.mode.tap", language: lang)).tag(HoverTriggerMode.tapSingle)
                    Text(L10n.tr("trans.hover.mode.sticky", language: lang)).tag(HoverTriggerMode.shortPressSticky)
                }

                if coordinator.settings.translation.hoverTriggerMode == .holdContinuous {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.tr("trans.hover.dismiss_delay", language: lang))
                            Spacer()
                            let delay = coordinator.settings.translation.hoverDismissDelaySeconds
                            Text(delay <= 0.01
                                ? L10n.tr("trans.hover.dismiss_delay.instant", language: lang)
                                : L10n.tr("trans.hover.dismiss_delay.seconds", language: lang, String(format: "%.1f", delay))
                            )
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { coordinator.settings.translation.hoverDismissDelaySeconds },
                                set: { val in
                                    let snapped = (val * 2.0).rounded() / 2.0
                                    coordinator.updateSettings { $0.translation.hoverDismissDelaySeconds = snapped }
                                }
                            ),
                            in: 0.0...10.0,
                            step: 0.5
                        )
                        Text(L10n.tr("trans.hover.dismiss_delay.hint", language: lang))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Picker(L10n.tr("trans.double_tap_capture", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.captureTranslateDoubleTapKey },
                    set: { val in coordinator.updateSettings { $0.translation.captureTranslateDoubleTapKey = val } }
                )) {
                    ForEach(DoubleTapModifierKey.allCases) { key in
                        Text(key.displayName(language: lang)).tag(key)
                    }
                }

                Toggle(L10n.tr("trans.selection.enable", language: lang), isOn: Binding(
                    get: { coordinator.settings.translation.selectionTranslateEnabled },
                    set: { val in coordinator.updateSettings { $0.translation.selectionTranslateEnabled = val } }
                ))

                Toggle(L10n.tr("trans.dict.enable", language: lang), isOn: Binding(
                    get: { coordinator.settings.translation.showDictionaryDefinitions },
                    set: { val in coordinator.updateSettings { $0.translation.showDictionaryDefinitions = val } }
                ))

                Toggle(L10n.tr("trans.tts.auto", language: lang), isOn: Binding(
                    get: { coordinator.settings.translation.autoSpeakWords },
                    set: { val in coordinator.updateSettings { $0.translation.autoSpeakWords = val } }
                ))

                Picker(L10n.tr("trans.tts.accent", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.speechAccent },
                    set: { val in coordinator.updateSettings { $0.translation.speechAccent = val } }
                )) {
                    Text(L10n.tr("trans.tts.us", language: lang)).tag(SpeechAccent.american)
                    Text(L10n.tr("trans.tts.uk", language: lang)).tag(SpeechAccent.british)
                    Text(L10n.tr("trans.tts.auto_accent", language: lang)).tag(SpeechAccent.auto)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            syncDrafts()
            closeHandlerToken = router.registerCloseHandler { [weak coordinator] in
                guard coordinator != nil else { return }
                commitDrafts()
            }
        }
        .onDisappear {
            keyLoadDebounceTask?.cancel()
            openAIKeyLoadTask?.cancel()
            deepLKeyLoadTask?.cancel()
            proxyTestTask?.cancel()
            router.unregisterCloseHandler(closeHandlerToken)
            closeHandlerToken = nil
            let ep = endpointDraft
            let mdl = modelDraft
            let prompt = systemPromptDraft
            let proxy = proxyURLDraft
            let coord = coordinator
            Task { @MainActor in
                Self.commitValues(coordinator: coord, endpoint: ep, model: mdl, systemPrompt: prompt, customProxy: proxy)
            }
        }
        .confirmationDialog(
            L10n.tr("trans.keychain.clear_confirm", language: lang),
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if pendingConfirmation == .clearOpenAIKey {
                Button(L10n.tr("trans.keychain.clear_key", language: lang), role: .destructive) {
                    pendingConfirmation = nil
                    clearOpenAIKeyFromKeychain()
                }
            } else if pendingConfirmation == .clearDeepLKey {
                Button(L10n.tr("trans.keychain.clear_key", language: lang), role: .destructive) {
                    pendingConfirmation = nil
                    clearDeepLKeyFromKeychain()
                }
            }
            Button(L10n.tr("common.cancel", language: lang), role: .cancel) {
                pendingConfirmation = nil
            }
        }
    }

    private func engineTitle(for kind: TranslationEngineKind) -> String {
        switch kind {
        case .appleOffline: return L10n.tr("trans.engine.apple", language: lang)
        case .googleWeb: return L10n.tr("trans.engine.google", language: lang)
        case .deepL: return L10n.tr("trans.engine.deepl", language: lang)
        case .openAICompatible: return L10n.tr("trans.engine.openai", language: lang)
        }
    }

    // MARK: - Network Proxy Rows

    @ViewBuilder
    private var proxyConfigRows: some View {
        Picker(L10n.tr("trans.proxy.mode", language: lang), selection: Binding(
            get: { coordinator.settings.translation.onlineConfig.proxyMode },
            set: { mode in
                proxyTestTask?.cancel()
                isTestingProxy = false
                proxyTestNotice = nil
                coordinator.updateSettings { $0.translation.onlineConfig.proxyMode = mode }
            }
        )) {
            Text(L10n.tr("trans.proxy.system", language: lang)).tag(TranslationProxyMode.system)
            Text(L10n.tr("trans.proxy.direct", language: lang)).tag(TranslationProxyMode.direct)
            Text(L10n.tr("trans.proxy.custom", language: lang)).tag(TranslationProxyMode.custom)
        }

        if coordinator.settings.translation.onlineConfig.proxyMode == .custom {
            let trimmedProxy = proxyURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let isProxyValid = TranslationProxyEndpoint.parse(trimmedProxy) != nil

            TextField(
                L10n.tr("trans.proxy.address", language: lang),
                text: $proxyURLDraft,
                prompt: Text("http://127.0.0.1:7890")
            )
            .onSubmit {
                commitDrafts()
                proxyTestIsError = false
                proxyTestNotice = isProxyValid ? L10n.tr("common.saved", language: lang) : nil
            }
            .onChange(of: proxyURLDraft) { _, newValue in
                let trimmedNew = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedNew != coordinator.settings.translation.onlineConfig.customProxyURL {
                    proxyTestNotice = nil
                }
            }

            if !trimmedProxy.isEmpty && !isProxyValid {
                Label(L10n.tr("trans.proxy.invalid", language: lang), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    proxyNoticeLabel
                    Spacer()
                    proxyActionButtons(isProxyValid: isProxyValid)
                }
                VStack(alignment: .trailing, spacing: 6) {
                    proxyNoticeLabel
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        Spacer()
                        proxyActionButtons(isProxyValid: isProxyValid)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var proxyNoticeLabel: some View {
        if isTestingProxy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("trans.proxy.testing", language: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if let notice = proxyTestNotice {
            Text(notice)
                .font(.caption)
                .foregroundStyle(proxyTestIsError ? .orange : .green)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func proxyActionButtons(isProxyValid: Bool) -> some View {
        Button(L10n.tr("trans.openai.save_config", language: lang)) {
            commitDrafts()
            proxyTestIsError = false
            proxyTestNotice = L10n.tr("common.saved", language: lang)
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(!isProxyValid)

        Button(L10n.tr("trans.proxy.test", language: lang)) {
            commitDrafts()
            runProxyTest()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
        .disabled(!isProxyValid || isTestingProxy)
    }

    private func runProxyTest() {
        proxyTestTask?.cancel()
        isTestingProxy = true
        proxyTestNotice = nil
        let testConfig = coordinator.settings.translation.onlineConfig
        let currentLang = lang
        proxyTestTask = Task { @MainActor in
            let outcome = await OnlineTranslationProvider.testProxyConnection(config: testConfig)
            guard !Task.isCancelled else { return }
            isTestingProxy = false
            switch outcome {
            case .success(let ms):
                proxyTestIsError = false
                proxyTestNotice = L10n.tr("trans.proxy.test_ok", language: currentLang, ms)
            case .failure(let error):
                proxyTestIsError = true
                proxyTestNotice = L10n.tr("trans.proxy.test_failed", language: currentLang, error.localizedDescription)
            }
        }
    }

    // MARK: - OpenAI & DeepL Rows

    @ViewBuilder
    private var openAIConfigRows: some View {
        TextField(L10n.tr("trans.openai.endpoint", language: lang), text: $endpointDraft)
            .onSubmit { commitDrafts() }
            .onChange(of: endpointDraft) { _, newValue in
                guard !isSyncingDrafts else { return }
                openAIKeychainNotice = nil
                let newOrigin = KeychainSecretStore.validatedOrigin(forEndpoint: newValue)
                if newOrigin != lastLoadedOpenAIOrigin {
                    openAIKeyDirty = false
                }
                keyLoadDebounceTask?.cancel()
                keyLoadDebounceTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    guard !openAIKeyDirty else { return }
                    reloadOpenAIKeyFromKeychain(forEndpoint: newValue)
                }
            }

        if KeychainSecretStore.validatedOrigin(forEndpoint: endpointDraft) == nil {
            Label(L10n.tr("trans.openai.invalid_endpoint", language: lang), systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }

        TextField(L10n.tr("trans.openai.model", language: lang), text: $modelDraft)
            .onSubmit { commitDrafts() }

        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.tr("trans.openai.system_prompt", language: lang))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $systemPromptDraft)
                .font(.system(size: 12))
                .frame(minHeight: 54, maxHeight: 84)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .accessibilityLabel(L10n.tr("trans.openai.system_prompt", language: lang))
        }

        if let status = openAIKeyLoadError {
            HStack(spacing: 8) {
                Label(L10n.tr("trans.keychain.read_failed", language: lang, Int(status)), systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Spacer()
                Button(L10n.tr("trans.keychain.reload", language: lang)) {
                    openAIKeyDirty = false
                    reloadOpenAIKeyFromKeychain(forEndpoint: endpointDraft)
                }
                .controlSize(.small)
            }
        }

        SecureField(L10n.tr("trans.openai.key", language: lang), text: $openAIKeyDraft)
            .disabled(openAIKeyLoadError != nil)
            .onChange(of: openAIKeyDraft) { _, newValue in
                openAIKeyDirty = (newValue != lastLoadedOpenAIKeyValue)
            }
            .onSubmit {
                commitDrafts()
                saveOpenAIKeyToKeychain()
            }

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if let notice = openAIKeychainNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(openAIKeychainNoticeIsError ? .orange : .green)
                }
                Spacer()
                openAIActionButtons
            }
            VStack(alignment: .trailing, spacing: 6) {
                if let notice = openAIKeychainNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(openAIKeychainNoticeIsError ? .orange : .green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    Spacer()
                    openAIActionButtons
                }
            }
        }
    }

    @ViewBuilder
    private var openAIActionButtons: some View {
        Button(L10n.tr("trans.openai.save_config", language: lang)) {
            commitDrafts()
            openAIKeychainNoticeIsError = false
            openAIKeychainNotice = L10n.tr("common.saved", language: lang)
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(KeychainSecretStore.validatedOrigin(forEndpoint: endpointDraft) == nil)

        Button(L10n.tr("trans.keychain.clear_key", language: lang), role: .destructive) {
            pendingConfirmation = .clearOpenAIKey
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(openAIKeyLoadError != nil || KeychainSecretStore.validatedOrigin(forEndpoint: endpointDraft) == nil)

        Button(L10n.tr("trans.keychain.save_key", language: lang)) {
            commitDrafts()
            saveOpenAIKeyToKeychain()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
        .disabled(
            openAIKeyLoadError != nil
                || KeychainSecretStore.validatedOrigin(forEndpoint: endpointDraft) == nil
                || openAIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }

    @ViewBuilder
    private var deepLConfigRows: some View {
        if let status = deepLKeyLoadError {
            HStack(spacing: 8) {
                Label(L10n.tr("trans.keychain.read_failed", language: lang, Int(status)), systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Spacer()
                Button(L10n.tr("trans.keychain.reload", language: lang)) {
                    reloadDeepLKeyFromKeychain(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
                }
                .controlSize(.small)
            }
        }

        SecureField(L10n.tr("trans.deepl.key", language: lang), text: $deepLKeyDraft)
            .disabled(deepLKeyLoadError != nil)
            .onSubmit { saveDeepLKeyToKeychain() }

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if let notice = deepLKeychainNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(deepLKeychainNoticeIsError ? .orange : .green)
                }
                Spacer()
                deepLActionButtons
            }
            VStack(alignment: .trailing, spacing: 6) {
                if let notice = deepLKeychainNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(deepLKeychainNoticeIsError ? .orange : .green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    Spacer()
                    deepLActionButtons
                }
            }
        }

        Toggle(L10n.tr("trans.deepl.free", language: lang), isOn: Binding(
            get: { coordinator.settings.translation.onlineConfig.deepLUseFreeAPI },
            set: { val in
                coordinator.updateSettings { $0.translation.onlineConfig.deepLUseFreeAPI = val }
                deepLKeychainNotice = nil
                reloadDeepLKeyFromKeychain(useFreeAPI: val)
            }
        ))
    }

    @ViewBuilder
    private var deepLActionButtons: some View {
        Button(L10n.tr("trans.keychain.clear_key", language: lang), role: .destructive) {
            pendingConfirmation = .clearDeepLKey
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(deepLKeyLoadError != nil)

        Button(L10n.tr("trans.keychain.save_key", language: lang)) {
            saveDeepLKeyToKeychain()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
        .disabled(deepLKeyLoadError != nil || deepLKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: - Drafts & Keychain Helpers

    private func syncDrafts() {
        isSyncingDrafts = true
        endpointDraft = coordinator.settings.translation.onlineConfig.openAIEndpoint
        modelDraft = coordinator.settings.translation.onlineConfig.openAIModel
        systemPromptDraft = coordinator.settings.translation.onlineConfig.openAISystemPrompt
        proxyURLDraft = coordinator.settings.translation.onlineConfig.customProxyURL
        openAIKeychainNotice = nil
        deepLKeychainNotice = nil
        proxyTestNotice = nil
        openAIKeyDirty = false
        lastLoadedOpenAIKeyValue = ""
        if coordinator.settings.translation.isEngineEnabled(.openAICompatible) {
            reloadOpenAIKeyFromKeychain(forEndpoint: endpointDraft)
        }
        if coordinator.settings.translation.isEngineEnabled(.deepL) {
            reloadDeepLKeyFromKeychain(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
        }
        isSyncingDrafts = false
    }

    private func commitDrafts() {
        Self.commitValues(
            coordinator: coordinator,
            endpoint: endpointDraft,
            model: modelDraft,
            systemPrompt: systemPromptDraft,
            customProxy: proxyURLDraft
        )
        // Resync blank/normalized fields so UI matches persisted values
        isSyncingDrafts = true
        modelDraft = coordinator.settings.translation.onlineConfig.openAIModel
        systemPromptDraft = coordinator.settings.translation.onlineConfig.openAISystemPrompt
        proxyURLDraft = coordinator.settings.translation.onlineConfig.customProxyURL
        isSyncingDrafts = false
    }

    @MainActor
    private static func commitValues(
        coordinator: AppCoordinator,
        endpoint: String,
        model: String,
        systemPrompt: String,
        customProxy: String
    ) {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let validEndpoint = KeychainSecretStore.validatedOrigin(forEndpoint: trimmedEndpoint) != nil ? trimmedEndpoint : nil
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProxy = customProxy.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProxy: String? = {
            if trimmedProxy.isEmpty { return "" }
            return TranslationProxyEndpoint.parse(trimmedProxy)?.normalizedURLString
        }()

        let changed = (validEndpoint != nil && validEndpoint != coordinator.settings.translation.onlineConfig.openAIEndpoint)
            || (!trimmedModel.isEmpty && trimmedModel != coordinator.settings.translation.onlineConfig.openAIModel)
            || (!trimmedPrompt.isEmpty && trimmedPrompt != coordinator.settings.translation.onlineConfig.openAISystemPrompt)
            || (normalizedProxy != nil && normalizedProxy != coordinator.settings.translation.onlineConfig.customProxyURL)

        guard changed else { return }
        coordinator.updateSettings { s in
            if let ep = validEndpoint, ep != s.translation.onlineConfig.openAIEndpoint {
                s.translation.onlineConfig.openAIEndpoint = ep
            }
            if !trimmedModel.isEmpty && trimmedModel != s.translation.onlineConfig.openAIModel {
                s.translation.onlineConfig.openAIModel = trimmedModel
            }
            if !trimmedPrompt.isEmpty && trimmedPrompt != s.translation.onlineConfig.openAISystemPrompt {
                s.translation.onlineConfig.openAISystemPrompt = trimmedPrompt
            }
            if let proxy = normalizedProxy, proxy != s.translation.onlineConfig.customProxyURL {
                s.translation.onlineConfig.customProxyURL = proxy
            }
        }
    }

    private func reloadOpenAIKeyFromKeychain(forEndpoint endpoint: String) {
        openAIKeyLoadTask?.cancel()
        let origin = KeychainSecretStore.validatedOrigin(forEndpoint: endpoint)
        lastLoadedOpenAIOrigin = origin
        guard let acct = KeychainSecretStore.openAIAccount(forEndpoint: endpoint) else {
            let wasSyncing = isSyncingDrafts
            isSyncingDrafts = true
            lastLoadedOpenAIKeyValue = ""
            openAIKeyDraft = ""
            openAIKeyLoadError = nil
            openAIKeyDirty = false
            isSyncingDrafts = wasSyncing
            return
        }
        // Load Keychain off main thread so clicking the Translation tab never stalls UI on securityd XPC.
        openAIKeyLoadTask = Task { @MainActor in
            let status = await Task.detached(priority: .userInitiated) {
                KeychainSecretStore.loadSecretStatus(account: acct)
            }.value
            guard !Task.isCancelled, lastLoadedOpenAIOrigin == origin else { return }
            let wasSyncing = isSyncingDrafts
            isSyncingDrafts = true
            defer { isSyncingDrafts = wasSyncing }
            switch status {
            case .found(let secret):
                lastLoadedOpenAIKeyValue = secret
                openAIKeyDraft = secret
                openAIKeyLoadError = nil
                openAIKeyDirty = false
            case .notFound:
                lastLoadedOpenAIKeyValue = ""
                openAIKeyDraft = ""
                openAIKeyLoadError = nil
                openAIKeyDirty = false
            case .error(let errStatus):
                lastLoadedOpenAIKeyValue = ""
                openAIKeyDraft = ""
                openAIKeyLoadError = errStatus
                openAIKeyDirty = false
            }
        }
    }

    private func reloadDeepLKeyFromKeychain(useFreeAPI: Bool) {
        deepLKeyLoadTask?.cancel()
        let acct = KeychainSecretStore.deepLAccount(useFreeAPI: useFreeAPI)
        deepLKeyLoadTask = Task { @MainActor in
            let status = await Task.detached(priority: .userInitiated) {
                KeychainSecretStore.loadSecretStatus(account: acct)
            }.value
            guard !Task.isCancelled else { return }
            switch status {
            case .found(let secret):
                deepLKeyDraft = secret
                deepLKeyLoadError = nil
            case .notFound:
                deepLKeyDraft = ""
                deepLKeyLoadError = nil
            case .error(let errStatus):
                deepLKeyDraft = ""
                deepLKeyLoadError = errStatus
            }
        }
    }

    private func saveOpenAIKeyToKeychain() {
        guard openAIKeyLoadError == nil,
              let account = KeychainSecretStore.openAIAccount(forEndpoint: endpointDraft) else { return }
        let trimmed = openAIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if KeychainSecretStore.saveSecret(trimmed, account: account) {
            lastLoadedOpenAIKeyValue = trimmed
            openAIKeyDraft = trimmed
            openAIKeyDirty = false
            openAIKeychainNoticeIsError = false
            openAIKeychainNotice = L10n.tr("trans.keychain.saved", language: lang)
        } else {
            openAIKeychainNoticeIsError = true
            openAIKeychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }

    private func clearOpenAIKeyFromKeychain() {
        guard let account = KeychainSecretStore.openAIAccount(forEndpoint: endpointDraft) else { return }
        if KeychainSecretStore.deleteSecret(account: account) {
            lastLoadedOpenAIKeyValue = ""
            openAIKeyDraft = ""
            openAIKeyLoadError = nil
            openAIKeyDirty = false
            openAIKeychainNoticeIsError = false
            openAIKeychainNotice = L10n.tr("trans.keychain.cleared", language: lang)
        } else {
            openAIKeychainNoticeIsError = true
            openAIKeychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }

    private func saveDeepLKeyToKeychain() {
        guard deepLKeyLoadError == nil else { return }
        let trimmed = deepLKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let account = KeychainSecretStore.deepLAccount(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
        if KeychainSecretStore.saveSecret(trimmed, account: account) {
            deepLKeyDraft = trimmed
            deepLKeychainNoticeIsError = false
            deepLKeychainNotice = L10n.tr("trans.keychain.saved", language: lang)
        } else {
            deepLKeychainNoticeIsError = true
            deepLKeychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }

    private func clearDeepLKeyFromKeychain() {
        let account = KeychainSecretStore.deepLAccount(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
        if KeychainSecretStore.deleteSecret(account: account) {
            deepLKeyDraft = ""
            deepLKeyLoadError = nil
            deepLKeychainNoticeIsError = false
            deepLKeychainNotice = L10n.tr("trans.keychain.cleared", language: lang)
        } else {
            deepLKeychainNoticeIsError = true
            deepLKeychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }
}
