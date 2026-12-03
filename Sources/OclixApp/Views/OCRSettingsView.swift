import AppKit
import OclixCore
import SwiftUI

public struct OCRSettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject public var router: WindowRouter

    @State private var preferredLanguagesDraft: String = ""
    @State private var customWordsDraft: String = ""
    @State private var closeHandlerToken: UUID? = nil

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        Form {
            Section {
                Toggle(L10n.tr("module.ocr", language: lang), isOn: Binding(
                    get: { coordinator.settings.enableOCRModule },
                    set: { val in coordinator.updateSettings { $0.enableOCRModule = val } }
                ))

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

                Toggle(L10n.tr("capture.auto_snap.enable", language: lang), isOn: Binding(
                    get: { coordinator.settings.ocr.captureAutoSnapEnabled },
                    set: { val in coordinator.updateSettings { $0.ocr.captureAutoSnapEnabled = val } }
                ))

                if coordinator.settings.ocr.captureAutoSnapEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L10n.tr("capture.auto_snap.delay", language: lang))
                            Spacer()
                            Text(L10n.tr("trans.hover.dismiss_delay.seconds", language: lang, String(format: "%.1f", coordinator.settings.ocr.captureSnapHoverSeconds)))
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { coordinator.settings.ocr.captureSnapHoverSeconds },
                                set: { val in
                                    let snapped = (val * 10.0).rounded() / 10.0
                                    coordinator.updateSettings { $0.ocr.captureSnapHoverSeconds = snapped }
                                }
                            ),
                            in: 0.1...2.0,
                            step: 0.1
                        )
                    }
                    .padding(.vertical, 2)
                }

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
            }

            Section(L10n.tr("settings.section.languages", language: lang)) {
                TextField(
                    L10n.tr("ocr.languages", language: lang),
                    text: $preferredLanguagesDraft,
                    prompt: Text("zh-Hans, en-US, ja-JP")
                )
                .font(.system(size: 12.5, design: .monospaced))
                .onSubmit { commitDrafts() }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("ocr.custom_words", language: lang))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $customWordsDraft)
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(minHeight: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                        .accessibilityLabel(L10n.tr("ocr.custom_words", language: lang))
                }

                HStack {
                    Spacer()
                    Button(L10n.tr("common.done", language: lang)) {
                        commitDrafts()
                        coordinator.toastController.showMessage(L10n.tr("common.saved", language: lang), style: .success, duration: 1.6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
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
            router.unregisterCloseHandler(closeHandlerToken)
            closeHandlerToken = nil
            let words = customWordsDraft
            let langs = preferredLanguagesDraft
            let coord = coordinator
            Task { @MainActor in
                Self.commitValues(coordinator: coord, customWords: words, preferredLanguages: langs)
            }
        }
    }

    private func syncDrafts() {
        preferredLanguagesDraft = coordinator.settings.ocr.preferredLanguages.joined(separator: ", ")
        customWordsDraft = coordinator.settings.ocr.customWords.joined(separator: "\n")
    }

    private func commitDrafts() {
        Self.commitValues(
            coordinator: coordinator,
            customWords: customWordsDraft,
            preferredLanguages: preferredLanguagesDraft
        )
        preferredLanguagesDraft = coordinator.settings.ocr.preferredLanguages.joined(separator: ", ")
    }

    @MainActor
    private static func commitValues(coordinator: AppCoordinator, customWords: String, preferredLanguages: String) {
        let words = customWords
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let langs = preferredLanguages
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let wordsChanged = words != coordinator.settings.ocr.customWords
        let langsChanged = !langs.isEmpty && langs != coordinator.settings.ocr.preferredLanguages
        guard wordsChanged || langsChanged else { return }

        coordinator.updateSettings { s in
            if wordsChanged { s.ocr.customWords = words }
            if langsChanged { s.ocr.preferredLanguages = langs }
        }
    }
}
