import AppKit
import OclixCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @Binding public var selectedTab: SettingsTab
    @ObservedObject private var shortcutManager = GlobalShortcutManager.shared
    @ObservedObject private var updater = UpdateManager.shared

    // Local draft buffers so typing newlines/spaces/endpoints never rewrites or interrupts subsystems per keystroke
    @State private var customWordsDraft: String = ""
    @State private var preferredLanguagesDraft: String = ""
    @State private var endpointDraft: String = ""
    @State private var modelDraft: String = ""
    @State private var openAIKeyDraft: String = ""
    @State private var deepLKeyDraft: String = ""
    @State private var openAIKeyLoadError: OSStatus?
    @State private var deepLKeyLoadError: OSStatus?
    @State private var keychainNotice: String?
    @State private var keychainNoticeIsError: Bool = false
    @State private var launchLoginNotice: String?

    public init(coordinator: AppCoordinator, selectedTab: Binding<SettingsTab>) {
        self.coordinator = coordinator
        self._selectedTab = selectedTab
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    tabChip(.general, key: "settings.general", symbol: "gearshape")
                    tabChip(.rightClick, key: "settings.rightclick", symbol: "cursorarrow.click.2")
                    tabChip(.ocr, key: "settings.ocr", symbol: "text.viewfinder")
                    tabChip(.translation, key: "settings.translation", symbol: "translate")
                    tabChip(.shortcuts, key: "settings.shortcuts", symbol: "command")
                    tabChip(.backup, key: "settings.backup", symbol: "externaldrive.badge.checkmark")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }

            Divider()

            switch selectedTab {
            case .general, .modules:
                generalSettingsPane
            case .rightClick:
                RightClickSettingsView(coordinator: coordinator)
            case .ocr:
                ocrSettingsPane
            case .translation:
                translationSettingsPane
            case .shortcuts:
                shortcutsSettingsPane
            case .permissions:
                OnboardingPermissionView(coordinator: coordinator)
            case .backup:
                backupAndAboutPane
            }
        }
        .onAppear {
            syncDraftsFromSettings()
        }
        .onChange(of: selectedTab) { _, _ in
            syncDraftsFromSettings()
        }
    }

    private func syncDraftsFromSettings() {
        customWordsDraft = coordinator.settings.ocr.customWords.joined(separator: "\n")
        preferredLanguagesDraft = coordinator.settings.ocr.preferredLanguages.joined(separator: ", ")
        endpointDraft = coordinator.settings.translation.onlineConfig.openAIEndpoint
        modelDraft = coordinator.settings.translation.onlineConfig.openAIModel
        keychainNotice = nil
        reloadOpenAIKeyFromKeychain(forEndpoint: endpointDraft)
        reloadDeepLKeyFromKeychain(useFreeAPI: coordinator.settings.translation.onlineConfig.deepLUseFreeAPI)
    }

    private func reloadOpenAIKeyFromKeychain(forEndpoint endpoint: String) {
        guard let acct = KeychainSecretStore.openAIAccount(forEndpoint: endpoint) else {
            openAIKeyDraft = ""
            openAIKeyLoadError = nil
            return
        }
        switch KeychainSecretStore.loadSecretStatus(account: acct) {
        case .found(let secret):
            openAIKeyDraft = secret
            openAIKeyLoadError = nil
        case .notFound:
            openAIKeyDraft = ""
            openAIKeyLoadError = nil
        case .error(let status):
            openAIKeyDraft = ""
            openAIKeyLoadError = status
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

    private func tabChip(_ tab: SettingsTab, key: String, symbol: String) -> some View {
        let active = selectedTab == tab
        return Button {
            selectedTab = tab
        } label: {
            Label(L10n.tr(key, language: lang), systemImage: symbol)
                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(active ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - General Pane

    private var generalSettingsPane: some View {
        Form {
            Section(L10n.tr("settings.general", language: lang)) {
                Picker(L10n.tr("general.language", language: lang), selection: Binding(
                    get: { coordinator.settings.language },
                    set: { val in coordinator.updateSettings { $0.language = val } }
                )) {
                    Text(L10n.tr("general.language.system", language: lang)).tag(AppLanguage.system)
                    Text(L10n.tr("general.language.zh", language: lang)).tag(AppLanguage.zhHans)
                    Text(L10n.tr("general.language.en", language: lang)).tag(AppLanguage.en)
                }

                Picker(L10n.tr("general.appearance", language: lang), selection: Binding(
                    get: { coordinator.settings.appearance },
                    set: { val in coordinator.updateSettings { $0.appearance = val } }
                )) {
                    Text(L10n.tr("general.appearance.system", language: lang)).tag(AppAppearance.system)
                    Text(L10n.tr("general.appearance.light", language: lang)).tag(AppAppearance.light)
                    Text(L10n.tr("general.appearance.dark", language: lang)).tag(AppAppearance.dark)
                }

                Toggle(isOn: Binding(
                    get: { coordinator.settings.showDockIcon },
                    set: { val in coordinator.updateSettings { $0.showDockIcon = val } }
                )) {
                    VStack(alignment: .leading) {
                        Text(L10n.tr("general.dock", language: lang))
                        Text(L10n.tr("general.dock.desc", language: lang))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L10n.tr("general.launch_at_login", language: lang), isOn: Binding(
                        get: { LaunchAtLoginManager.isEnabled },
                        set: { val in
                            switch LaunchAtLoginManager.setEnabled(val) {
                            case .success(let actualState):
                                coordinator.updateSettings { $0.launchAtLogin = (actualState == .enabled) }
                                if actualState == .requiresApproval {
                                    launchLoginNotice = L10n.tr("general.launch_at_login.pending", language: lang)
                                } else {
                                    launchLoginNotice = nil
                                }
                            case .failure(let err):
                                coordinator.updateSettings { $0.launchAtLogin = LaunchAtLoginManager.isEnabled }
                                launchLoginNotice = L10n.tr("general.launch_at_login.failed", language: lang, err.localizedDescription)
                            }
                        }
                    ))
                    if let notice = launchLoginNotice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Toggle(L10n.tr("general.auto_update", language: lang), isOn: Binding(
                    get: { coordinator.settings.autoCheckUpdates },
                    set: { val in coordinator.updateSettings { $0.autoCheckUpdates = val } }
                ))

                Toggle(isOn: Binding(
                    get: { coordinator.settings.allowExternalSensitiveURLActions },
                    set: { val in coordinator.updateSettings { $0.allowExternalSensitiveURLActions = val } }
                )) {
                    VStack(alignment: .leading) {
                        Text(L10n.tr("general.external_automation", language: lang))
                        Text(L10n.tr("general.external_automation.desc", language: lang))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(L10n.tr("nav.history", language: lang)) {
                Toggle(L10n.tr("general.history_enabled", language: lang), isOn: Binding(
                    get: { coordinator.settings.saveHistory },
                    set: { val in coordinator.updateSettings { $0.saveHistory = val } }
                ))

                if !coordinator.settings.saveHistory {
                    Text(L10n.tr("general.history_disabled_hint", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker(L10n.tr("general.history_retention", language: lang), selection: Binding(
                    get: { coordinator.settings.historyRetentionDays },
                    set: { val in coordinator.updateSettings { $0.historyRetentionDays = val } }
                )) {
                    Text(L10n.tr("general.history_retention.days", language: lang, 7)).tag(7)
                    Text(L10n.tr("general.history_retention.days", language: lang, 30)).tag(30)
                    Text(L10n.tr("general.history_retention.days", language: lang, 90)).tag(90)
                    Text(L10n.tr("general.history_retention.forever", language: lang)).tag(0)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - OCR Pane

    private var ocrSettingsPane: some View {
        Form {
            Section(L10n.tr("settings.ocr", language: lang)) {
                Picker(L10n.tr("ocr.feedback_mode", language: lang), selection: Binding(
                    get: { coordinator.settings.ocr.feedbackMode },
                    set: { val in coordinator.updateSettings { $0.ocr.feedbackMode = val } }
                )) {
                    Text(L10n.tr("ocr.feedback.toast", language: lang)).tag(OCRFeedbackMode.toastPreview)
                    Text(L10n.tr("ocr.feedback.silent", language: lang)).tag(OCRFeedbackMode.silent)
                    Text(L10n.tr("ocr.feedback.popup", language: lang)).tag(OCRFeedbackMode.editorPopup)
                }

                Picker(L10n.tr("ocr.formatting_mode", language: lang), selection: Binding(
                    get: { coordinator.settings.ocr.formattingMode },
                    set: { val in coordinator.updateSettings { $0.ocr.formattingMode = val } }
                )) {
                    Text(L10n.tr("ocr.formatting.smart", language: lang)).tag(TextFormattingMode.smartParagraph)
                    Text(L10n.tr("ocr.formatting.preserve", language: lang)).tag(TextFormattingMode.preserveLines)
                    Text(L10n.tr("ocr.formatting.compact", language: lang)).tag(TextFormattingMode.singleLine)
                }

                Toggle(L10n.tr("ocr.space_cleanup", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.normalizeCJKSpacing },
                    set: { val in coordinator.updateSettings { $0.ocr.normalizeCJKSpacing = val } }
                ))

                Toggle(L10n.tr("ocr.freeze_screen", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.freezeScreenOnCapture },
                    set: { val in coordinator.updateSettings { $0.ocr.freezeScreenOnCapture = val } }
                ))

                Toggle(L10n.tr("ocr.play_sound", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.playCaptureSound },
                    set: { val in coordinator.updateSettings { $0.ocr.playCaptureSound = val } }
                ))

                Toggle(L10n.tr("ocr.qr_barcode", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.detectBarcodesAndQR },
                    set: { val in coordinator.updateSettings { $0.ocr.detectBarcodesAndQR = val } }
                ))

                Toggle(L10n.tr("ocr.qr_auto_open", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.promptOpenQRLinks },
                    set: { val in coordinator.updateSettings { $0.ocr.promptOpenQRLinks = val } }
                ))

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("ocr.languages", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("zh-Hans, en-US, zh-Hant, ja-JP, ko-KR", text: $preferredLanguagesDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .onSubmit { commitPreferredLanguages() }
                        .onDisappear { commitPreferredLanguages() }
                }
            }

            Section(L10n.tr("ocr.custom_words", language: lang)) {
                // Local draft prevents stripping newlines/trailing spaces mid-typing (P2-24)
                TextEditor(text: $customWordsDraft)
                    .font(.system(size: 12.5, design: .monospaced))
                    .frame(minHeight: 88)
                    .onDisappear { commitCustomWords() }

                HStack {
                    Text(L10n.tr("ocr.engine.custom_note", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("common.done", language: lang)) {
                        commitCustomWords()
                        commitPreferredLanguages()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func commitCustomWords() {
        let words = customWordsDraft
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if words != coordinator.settings.ocr.customWords {
            coordinator.updateSettings { $0.ocr.customWords = words }
        }
    }

    private func commitPreferredLanguages() {
        let langs = preferredLanguagesDraft
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !langs.isEmpty && langs != coordinator.settings.ocr.preferredLanguages {
            coordinator.updateSettings { $0.ocr.preferredLanguages = langs }
        }
    }

    // MARK: - Translation Pane (Origin-Bound Keychain Credentials)

    private var translationSettingsPane: some View {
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
                    .padding(.vertical, 4)
                }
            }

            Section(L10n.tr("trans.engine", language: lang)) {
                Picker(L10n.tr("trans.engine", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.engine },
                    set: { val in coordinator.updateSettings { $0.translation.engine = val } }
                )) {
                    Text(L10n.tr("trans.engine.apple", language: lang)).tag(TranslationEngineKind.appleOffline)
                    Text(L10n.tr("trans.engine.openai", language: lang)).tag(TranslationEngineKind.openAICompatible)
                    Text(L10n.tr("trans.engine.deepl", language: lang)).tag(TranslationEngineKind.deepL)
                    Text(L10n.tr("trans.engine.google", language: lang)).tag(TranslationEngineKind.googleWeb)
                }

                if coordinator.settings.translation.engine == .openAICompatible {
                    TextField(L10n.tr("trans.openai.endpoint", language: lang), text: $endpointDraft)
                        .onSubmit { commitOpenAIEndpoint() }
                        .onChange(of: endpointDraft) { _, newValue in
                            // Immediately reload the Keychain key bound strictly to the new origin (never leak key across hosts)
                            keychainNotice = nil
                            reloadOpenAIKeyFromKeychain(forEndpoint: newValue)
                        }
                        .onDisappear { commitOpenAIEndpoint() }

                    if KeychainSecretStore.validatedOrigin(forEndpoint: endpointDraft) == nil {
                        Label(L10n.tr("trans.openai.invalid_endpoint", language: lang), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    TextField(L10n.tr("trans.openai.model", language: lang), text: $modelDraft)
                        .onSubmit { commitOpenAIModel() }
                        .onDisappear { commitOpenAIModel() }

                    if let status = openAIKeyLoadError {
                        HStack(spacing: 8) {
                            Label(L10n.tr("trans.keychain.read_failed", language: lang, Int(status)), systemImage: "lock.trianglebadge.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button(L10n.tr("trans.keychain.reload", language: lang)) {
                                reloadOpenAIKeyFromKeychain(forEndpoint: endpointDraft)
                            }
                            .controlSize(.small)
                        }
                    }

                    // Explicit Save/Clear prevents transient Keychain read failures or typing mid-edit from deleting saved keys
                    SecureField(L10n.tr("trans.openai.key", language: lang), text: $openAIKeyDraft)
                        .disabled(openAIKeyLoadError != nil)
                        .onSubmit { saveOpenAIKeyToKeychain() }

                    HStack(spacing: 8) {
                        if let notice = keychainNotice {
                            Text(notice)
                                .font(.caption)
                                .foregroundStyle(keychainNoticeIsError ? .orange : .green)
                        }
                        Spacer()
                        Button(L10n.tr("trans.keychain.clear_key", language: lang), role: .destructive) {
                            clearOpenAIKeyFromKeychain()
                        }
                        .controlSize(.small)
                        .disabled(KeychainSecretStore.validatedOrigin(forEndpoint: endpointDraft) == nil)

                        Button(L10n.tr("trans.keychain.save_key", language: lang)) {
                            commitOpenAIEndpoint()
                            commitOpenAIModel()
                            saveOpenAIKeyToKeychain()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(openAIKeyLoadError != nil || KeychainSecretStore.validatedOrigin(forEndpoint: endpointDraft) == nil || openAIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else if coordinator.settings.translation.engine == .deepL {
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
                            clearDeepLKeyFromKeychain()
                        }
                        .controlSize(.small)

                        Button(L10n.tr("trans.keychain.save_key", language: lang)) {
                            saveDeepLKeyToKeychain()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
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

                Picker(L10n.tr("trans.direction", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.directionMode },
                    set: { val in coordinator.updateSettings { $0.translation.directionMode = val } }
                )) {
                    Text(L10n.tr("trans.direction.auto", language: lang)).tag(TranslationDirectionMode.autoChineseEnglish)
                    Text(L10n.tr("trans.direction.fixed", language: lang)).tag(TranslationDirectionMode.fixedPair)
                }

                if coordinator.settings.translation.directionMode == .fixedPair {
                    HStack {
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
    }

    private func commitOpenAIEndpoint() {
        let trimmed = endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard KeychainSecretStore.validatedOrigin(forEndpoint: trimmed) != nil else { return }
        if trimmed != coordinator.settings.translation.onlineConfig.openAIEndpoint {
            coordinator.updateSettings { $0.translation.onlineConfig.openAIEndpoint = trimmed }
        }
    }

    private func commitOpenAIModel() {
        let trimmed = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != coordinator.settings.translation.onlineConfig.openAIModel {
            coordinator.updateSettings { $0.translation.onlineConfig.openAIModel = trimmed }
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

    // MARK: - Shortcuts Pane (Internal Duplicates, Bare Key Rejection & Live OS Status)

    private var shortcutsSettingsPane: some View {
        let internalDuplicates = ShortcutConflictDetector.internalConflicts(in: coordinator.settings.shortcuts)
        return Form {
            Section(L10n.tr("settings.shortcuts", language: lang)) {
                ForEach(ShortcutAction.allCases) { action in
                    ShortcutRowView(
                        action: action,
                        combo: coordinator.settings.shortcuts[action] ?? action.defaultCombo,
                        duplicateActions: internalDuplicates[action] ?? [],
                        registrationError: shortcutManager.registrationFailures[action],
                        language: lang
                    ) { updated in
                        coordinator.updateSettings { $0.shortcuts[action] = updated }
                    }
                }

                HStack {
                    Spacer()
                    Button(L10n.tr("shortcut.reset", language: lang)) {
                        coordinator.updateSettings { $0.shortcuts = OclixSettings.defaultShortcuts }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Backup, Auto-Update & About Pane

    private var backupAndAboutPane: some View {
        Form {
            if coordinator.hasUnrecoveredCorruptedSettings {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L10n.tr("backup.corrupted_banner", language: lang), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                        HStack(spacing: 10) {
                            Button(L10n.tr("backup.import", language: lang)) {
                                coordinator.importSettingsBackup()
                            }
                            .buttonStyle(.borderedProminent)
                            Button(L10n.tr("backup.reset", language: lang), role: .destructive) {
                                coordinator.resetFactoryDefaults()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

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
                    .padding(.vertical, 4)
                }
            }

            Section(L10n.tr("update.section_title", language: lang)) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("about.version", language: lang, OclixVersion.current))
                                .font(.headline)
                            Text(L10n.tr("about.architecture", language: lang, OclixVersion.currentArchitectureDisplayName))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await updater.checkForUpdates(userInitiated: true) }
                        } label: {
                            Label(L10n.tr("update.check_now", language: lang), systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.bordered)
                        .disabled(updater.state.isBusy)
                    }

                    updateStatusView
                }
                .padding(.vertical, 4)
            }

            Section(L10n.tr("settings.backup", language: lang)) {
                HStack(spacing: 10) {
                    Button(L10n.tr("backup.export", language: lang)) {
                        coordinator.exportSettingsBackup()
                    }
                    .buttonStyle(.borderedProminent)

                    Button(L10n.tr("backup.import", language: lang)) {
                        coordinator.importSettingsBackup()
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(L10n.tr("backup.reset", language: lang), role: .destructive) {
                        coordinator.resetFactoryDefaults()
                    }
                }
            }

            Section("Oclix") {
                Text(L10n.tr("about.license", language: lang))
                Link(L10n.tr("about.repo", language: lang), destination: URL(string: "https://github.com/6667084/Oclix")!)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            EmptyView()

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("update.checking", language: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .upToDate(let ver, _):
            Label(L10n.tr("update.up_to_date", language: lang, ver), systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)

        case .updateAvailable(let info):
            VStack(alignment: .leading, spacing: 8) {
                Label(L10n.tr("update.available_title", language: lang, info.version.description), systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                Text(L10n.tr("update.available_desc", language: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !info.releaseNotes.isEmpty {
                    DisclosureGroup(L10n.tr("update.release_notes", language: lang)) {
                        ScrollView {
                            Text(info.releaseNotes)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 110)
                    }
                    .font(.caption)
                }

                HStack(spacing: 10) {
                    Button {
                        updater.installUpdateAndRestart(info, language: lang)
                    } label: {
                        Label(
                            L10n.tr("update.install_restart", language: lang, info.version.description),
                            systemImage: "arrow.down.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)

                    Link(L10n.tr("update.view_release", language: lang), destination: info.releasePageURL)
                        .font(.caption)
                }
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

        case .manualUpdateAvailable(let version, let pageURL, let reason):
            VStack(alignment: .leading, spacing: 6) {
                Label(L10n.tr("update.manual_only_title", language: lang, version.description), systemImage: "exclamationmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(L10n.tr("update.manual_only_desc", language: lang, reason))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link(L10n.tr("update.view_release", language: lang), destination: pageURL)
                    .font(.caption.weight(.medium))
            }
            .padding(10)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

        case .downloading(let info, let progress, let received, let total):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress)
                HStack {
                    Text(L10n.tr("update.downloading", language: lang, info.dmgAssetName, Int((progress * 100).rounded())))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(formatMB(received)) / \(formatMB(total))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(L10n.tr("update.cancel_download", language: lang)) {
                        updater.cancelOngoingUpdate()
                    }
                    .controlSize(.small)
                    .disabled(!updater.state.isCancellable)
                }
            }

        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("update.verifying", language: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .installingAndRestarting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("update.installing", language: lang))
                    .font(.caption)
                    .foregroundStyle(.blue)
            }

        case .failed(let msg):
            Label(L10n.tr("update.failed", language: lang, msg), systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private func formatMB(_ bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / 1_048_576.0
        return String(format: "%.1f MB", mb)
    }
}

private struct ShortcutRowView: View {
    let action: ShortcutAction
    let combo: KeyCombo
    let duplicateActions: [ShortcutAction]
    let registrationError: OSStatus?
    let language: AppLanguage
    let onChanged: (KeyCombo) -> Void

    @State private var isRecording = false
    @State private var invalidAttemptMessage: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L10n.tr(action.localizationKey, language: language))
                Spacer()
                Button {
                    if isRecording { stopRecording() } else { startRecording() }
                } label: {
                    Text(isRecording ? L10n.tr("shortcut.recording", language: language) : combo.displayString)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            isRecording ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .buttonStyle(.plain)
            }

            if let invalidMsg = invalidAttemptMessage {
                Label(invalidMsg, systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !duplicateActions.isEmpty {
                let names = duplicateActions.map { L10n.tr($0.localizationKey, language: language) }.joined(separator: ", ")
                Label(L10n.tr("shortcut.internal_conflict", language: language, names), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let conflict = combo.knownExternalConflict(language: language) {
                Label(
                    L10n.tr("shortcut.conflict_warning", language: language, conflict),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            if let errCode = registrationError {
                Label(
                    L10n.tr("shortcut.register_failed", language: language, Int(errCode)),
                    systemImage: "exclamationmark.octagon.fill"
                )
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        invalidAttemptMessage = nil
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // ESC
                stopRecording()
                return nil
            }
            let mods = GlobalShortcutManager.carbonModifiers(from: event.modifierFlags)
            let candidate = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
            guard candidate.isValidGlobalShortcut else {
                invalidAttemptMessage = L10n.tr("shortcut.invalid_bare_key", language: language)
                return nil
            }
            invalidAttemptMessage = nil
            onChanged(candidate)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let mon = monitor {
            NSEvent.removeMonitor(mon)
            monitor = nil
        }
    }
}
