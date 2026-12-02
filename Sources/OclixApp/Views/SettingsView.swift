import AppKit
import OclixCore
import SwiftUI

public struct SettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @Binding public var selectedTab: SettingsTab

    public init(coordinator: AppCoordinator, selectedTab: Binding<SettingsTab>) {
        self.coordinator = coordinator
        self._selectedTab = selectedTab
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        VStack(spacing: 0) {
            // Segmented horizontal settings tabs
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

                Toggle(L10n.tr("general.launch_at_login", language: lang), isOn: Binding(
                    get: { coordinator.settings.launchAtLogin },
                    set: { val in
                        LaunchAtLoginManager.setEnabled(val)
                        coordinator.updateSettings { $0.launchAtLogin = val }
                    }
                ))
            }

            Section(L10n.tr("nav.history", language: lang)) {
                Toggle(L10n.tr("general.history_enabled", language: lang), isOn: Binding(
                    get: { coordinator.settings.saveHistory },
                    set: { val in coordinator.updateSettings { $0.saveHistory = val } }
                ))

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

                Toggle(L10n.tr("ocr.qr_barcode", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.detectBarcodesAndQR },
                    set: { val in coordinator.updateSettings { $0.ocr.detectBarcodesAndQR = val } }
                ))

                Toggle(L10n.tr("ocr.qr_auto_open", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.promptOpenQRLinks },
                    set: { val in coordinator.updateSettings { $0.ocr.promptOpenQRLinks = val } }
                ))
            }

            Section(L10n.tr("ocr.custom_words", language: lang)) {
                TextEditor(text: Binding(
                    get: { coordinator.settings.ocr.customWords.joined(separator: "\n") },
                    set: { raw in
                        let words = raw.components(separatedBy: .newlines)
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                        coordinator.updateSettings { $0.ocr.customWords = words }
                    }
                ))
                .font(.system(size: 12.5, design: .monospaced))
                .frame(minHeight: 80)

                Text(L10n.tr("ocr.engine.custom_note", language: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Translation Pane

    private var translationSettingsPane: some View {
        Form {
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
                    TextField("Endpoint URL", text: Binding(
                        get: { coordinator.settings.translation.onlineConfig.openAIEndpoint },
                        set: { val in coordinator.updateSettings { $0.translation.onlineConfig.openAIEndpoint = val } }
                    ))
                    TextField("Model", text: Binding(
                        get: { coordinator.settings.translation.onlineConfig.openAIModel },
                        set: { val in coordinator.updateSettings { $0.translation.onlineConfig.openAIModel = val } }
                    ))
                    SecureField("API Key (optional for localhost/Ollama)", text: Binding(
                        get: { coordinator.settings.translation.onlineConfig.openAIKey },
                        set: { val in coordinator.updateSettings { $0.translation.onlineConfig.openAIKey = val } }
                    ))
                } else if coordinator.settings.translation.engine == .deepL {
                    SecureField("DeepL Auth Key", text: Binding(
                        get: { coordinator.settings.translation.onlineConfig.deepLKey },
                        set: { val in coordinator.updateSettings { $0.translation.onlineConfig.deepLKey = val } }
                    ))
                    Toggle("Use DeepL Free API (api-free.deepl.com)", isOn: Binding(
                        get: { coordinator.settings.translation.onlineConfig.deepLUseFreeAPI },
                        set: { val in coordinator.updateSettings { $0.translation.onlineConfig.deepLUseFreeAPI = val } }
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
                        Picker("Source", selection: Binding(
                            get: { coordinator.settings.translation.fixedSourceLanguage },
                            set: { val in coordinator.updateSettings { $0.translation.fixedSourceLanguage = val } }
                        )) {
                            ForEach(SupportedLanguageOption.all) { opt in
                                Text(opt.displayName(language: lang)).tag(opt.code)
                            }
                        }
                        Picker("Target", selection: Binding(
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

            Section("Hover & Learning") {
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

    // MARK: - Shortcuts Pane

    private var shortcutsSettingsPane: some View {
        Form {
            Section(L10n.tr("settings.shortcuts", language: lang)) {
                ForEach(ShortcutAction.allCases) { action in
                    ShortcutRowView(
                        action: action,
                        combo: coordinator.settings.shortcuts[action] ?? action.defaultCombo,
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

    // MARK: - Backup & About Pane

    private var backupAndAboutPane: some View {
        Form {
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
                Text(L10n.tr("about.version", language: lang, "1.0.0"))
                Text(L10n.tr("about.architecture", language: lang, currentArchName))
                Text(L10n.tr("about.license", language: lang))
                Link(L10n.tr("about.repo", language: lang), destination: URL(string: "https://github.com/6667084/Oclix")!)
            }
        }
        .formStyle(.grouped)
    }

    private var currentArchName: String {
        #if arch(arm64)
        return "Apple Silicon (arm64 Native)"
        #elseif arch(x86_64)
        return "Intel (x86_64)"
        #else
        return "Universal"
        #endif
    }
}

private struct ShortcutRowView: View {
    let action: ShortcutAction
    let combo: KeyCombo
    let language: AppLanguage
    let onChanged: (KeyCombo) -> Void

    @State private var isRecording = false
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

            if let conflict = combo.knownExternalConflict(language: language) {
                Label(
                    L10n.tr("shortcut.conflict_warning", language: language, conflict),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // ESC
                stopRecording()
                return nil
            }
            let mods = GlobalShortcutManager.carbonModifiers(from: event.modifierFlags)
            let updated = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
            onChanged(updated)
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
