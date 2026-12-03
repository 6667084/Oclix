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
    @State private var openAIKeyLoadError: OSStatus?
    @State private var deepLKeyLoadError: OSStatus?
    @State private var keychainNotice: String?
    @State private var keychainNoticeIsError: Bool = false
    @State private var keyLoadDebounceTask: Task<Void, Never>? = nil
    @State private var closeHandlerToken: UUID? = nil
    @State private var isSyncingDrafts = false
    @State private var openAIKeyDirty = false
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

            Section {
                Toggle(L10n.tr("module.translation", language: lang), isOn: Binding(
                    get: { coordinator.settings.enableTranslationModule },
                    set: { val in coordinator.updateSettings { $0.enableTranslationModule = val } }
                ))

                Picker(L10n.tr("trans.engine", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.engine },
                    set: { val in
                        keychainNotice = nil
                        coordinator.updateSettings { $0.translation.engine = val }
                        if val == .openAICompatible {
                            reloadOpenAIKeyFromKeychain(forEndpoint: endpointDraft)
                        } else if val == .deepL {
                            reloadDeepLKeyFromKeychain(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
                        }
                    }
                )) {
                    Text(L10n.tr("trans.engine.apple", language: lang)).tag(TranslationEngineKind.appleOffline)
                    Text(L10n.tr("trans.engine.openai", language: lang)).tag(TranslationEngineKind.openAICompatible)
                    Text(L10n.tr("trans.engine.deepl", language: lang)).tag(TranslationEngineKind.deepL)
                    Text(L10n.tr("trans.engine.google", language: lang)).tag(TranslationEngineKind.googleWeb)
                }

                if coordinator.settings.translation.engine == .openAICompatible {
                    openAIConfigRows
                } else if coordinator.settings.translation.engine == .deepL {
                    deepLConfigRows
                }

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
            router.unregisterCloseHandler(closeHandlerToken)
            closeHandlerToken = nil
            let ep = endpointDraft
            let mdl = modelDraft
            let prompt = systemPromptDraft
            let coord = coordinator
            Task { @MainActor in
                Self.commitValues(coordinator: coord, endpoint: ep, model: mdl, systemPrompt: prompt)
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

    // MARK: - OpenAI & DeepL Rows

    @ViewBuilder
    private var openAIConfigRows: some View {
        TextField(L10n.tr("trans.openai.endpoint", language: lang), text: $endpointDraft)
            .onSubmit { commitDrafts() }
            .onChange(of: endpointDraft) { _, newValue in
                guard !isSyncingDrafts else { return }
                keychainNotice = nil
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
            .onChange(of: openAIKeyDraft) { _, _ in
                if !isSyncingDrafts { openAIKeyDirty = true }
            }
            .onSubmit {
                commitDrafts()
                saveOpenAIKeyToKeychain()
            }

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if let notice = keychainNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(keychainNoticeIsError ? .orange : .green)
                }
                Spacer()
                openAIActionButtons
            }
            VStack(alignment: .trailing, spacing: 6) {
                if let notice = keychainNotice {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(keychainNoticeIsError ? .orange : .green)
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
            keychainNoticeIsError = false
            keychainNotice = L10n.tr("common.saved", language: lang)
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

        HStack(spacing: 8) {
            if let notice = keychainNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(keychainNoticeIsError ? .orange : .green)
            }
            Spacer()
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

        Toggle(L10n.tr("trans.deepl.free", language: lang), isOn: Binding(
            get: { coordinator.settings.translation.onlineConfig.deepLUseFreeAPI },
            set: { val in
                coordinator.updateSettings { $0.translation.onlineConfig.deepLUseFreeAPI = val }
                keychainNotice = nil
                reloadDeepLKeyFromKeychain(useFreeAPI: val)
            }
        ))
    }

    // MARK: - Drafts & Keychain Helpers

    private func syncDrafts() {
        isSyncingDrafts = true
        endpointDraft = coordinator.settings.translation.onlineConfig.openAIEndpoint
        modelDraft = coordinator.settings.translation.onlineConfig.openAIModel
        systemPromptDraft = coordinator.settings.translation.onlineConfig.openAISystemPrompt
        keychainNotice = nil
        openAIKeyDirty = false
        reloadOpenAIKeyFromKeychain(forEndpoint: endpointDraft)
        reloadDeepLKeyFromKeychain(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
        isSyncingDrafts = false
    }

    private func commitDrafts() {
        Self.commitValues(
            coordinator: coordinator,
            endpoint: endpointDraft,
            model: modelDraft,
            systemPrompt: systemPromptDraft
        )
        // Resync blank/rejected fields to persisted values so UI never displays stale blank text beside "Saved"
        isSyncingDrafts = true
        modelDraft = coordinator.settings.translation.onlineConfig.openAIModel
        systemPromptDraft = coordinator.settings.translation.onlineConfig.openAISystemPrompt
        isSyncingDrafts = false
    }

    @MainActor
    private static func commitValues(coordinator: AppCoordinator, endpoint: String, model: String, systemPrompt: String) {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let validEndpoint = KeychainSecretStore.validatedOrigin(forEndpoint: trimmedEndpoint) != nil ? trimmedEndpoint : nil
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)

        let changed = (validEndpoint != nil && validEndpoint != coordinator.settings.translation.onlineConfig.openAIEndpoint)
            || (!trimmedModel.isEmpty && trimmedModel != coordinator.settings.translation.onlineConfig.openAIModel)
            || (!trimmedPrompt.isEmpty && trimmedPrompt != coordinator.settings.translation.onlineConfig.openAISystemPrompt)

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
        }
    }

    private func reloadOpenAIKeyFromKeychain(forEndpoint endpoint: String) {
        let wasSyncing = isSyncingDrafts
        isSyncingDrafts = true
        defer { isSyncingDrafts = wasSyncing }
        lastLoadedOpenAIOrigin = KeychainSecretStore.validatedOrigin(forEndpoint: endpoint)
        guard let acct = KeychainSecretStore.openAIAccount(forEndpoint: endpoint) else {
            openAIKeyDraft = ""
            openAIKeyLoadError = nil
            return
        }
        switch KeychainSecretStore.loadSecretStatus(account: acct) {
        case .found(let secret):
            openAIKeyDraft = secret
            openAIKeyLoadError = nil
            openAIKeyDirty = false
        case .notFound:
            openAIKeyDraft = ""
            openAIKeyLoadError = nil
            openAIKeyDirty = false
        case .error(let status):
            openAIKeyDraft = ""
            openAIKeyLoadError = status
            openAIKeyDirty = false
        }
    }

    private func reloadDeepLKeyFromKeychain(useFreeAPI: Bool) {
        let acct = KeychainSecretStore.deepLAccount(useFreeAPI: useFreeAPI)
        switch KeychainSecretStore.loadSecretStatus(account: acct) {
        case .found(let secret):
            deepLKeyDraft = secret
            deepLKeyLoadError = nil
        case .notFound:
            deepLKeyDraft = ""
            deepLKeyLoadError = nil
        case .error(let status):
            deepLKeyDraft = ""
            deepLKeyLoadError = status
        }
    }

    private func saveOpenAIKeyToKeychain() {
        guard openAIKeyLoadError == nil,
              let account = KeychainSecretStore.openAIAccount(forEndpoint: endpointDraft) else { return }
        let trimmed = openAIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if KeychainSecretStore.saveSecret(trimmed, account: account) {
            keychainNoticeIsError = false
            keychainNotice = L10n.tr("trans.keychain.saved", language: lang)
        } else {
            keychainNoticeIsError = true
            keychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }

    private func clearOpenAIKeyFromKeychain() {
        guard let account = KeychainSecretStore.openAIAccount(forEndpoint: endpointDraft) else { return }
        if KeychainSecretStore.deleteSecret(account: account) {
            openAIKeyDraft = ""
            openAIKeyLoadError = nil
            keychainNoticeIsError = false
            keychainNotice = L10n.tr("trans.keychain.cleared", language: lang)
        } else {
            keychainNoticeIsError = true
            keychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }

    private func saveDeepLKeyToKeychain() {
        guard deepLKeyLoadError == nil else { return }
        let trimmed = deepLKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let account = KeychainSecretStore.deepLAccount(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
        if KeychainSecretStore.saveSecret(trimmed, account: account) {
            keychainNoticeIsError = false
            keychainNotice = L10n.tr("trans.keychain.saved", language: lang)
        } else {
            keychainNoticeIsError = true
            keychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }

    private func clearDeepLKeyFromKeychain() {
        let account = KeychainSecretStore.deepLAccount(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
        if KeychainSecretStore.deleteSecret(account: account) {
            deepLKeyDraft = ""
            deepLKeyLoadError = nil
            keychainNoticeIsError = false
            keychainNotice = L10n.tr("trans.keychain.cleared", language: lang)
        } else {
            keychainNoticeIsError = true
            keychainNotice = L10n.tr("trans.keychain.save_failed", language: lang)
        }
    }
}
