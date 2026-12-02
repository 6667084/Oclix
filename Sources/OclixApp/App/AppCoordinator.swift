import AppKit
import Foundation
import OclixCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class AppCoordinator: ObservableObject {
    public static let shared = AppCoordinator()

    public let configStore = SharedConfigStore()
    public let captureController = CaptureOverlayController()
    public let pinController = PinnedImageController()
    public let toastController = OCRResultToastController()
    public let ocrEditorController = OCREditorPanelController()
    public let translationPopup = TranslationPopupController()
    public let hoverMonitor = HoverLookupMonitor()
    public let finderExecutor = FinderActionExecutor()

    @Published public var settings: OclixSettings
    @Published public var history: [HistoryRecord] = []
    @Published public var vocabulary: [VocabularyEntry] = []

    public var onMenuRefreshNeeded: (() -> Void)?
    public var onOpenDashboardTab: ((DashboardTab) -> Void)?
    public var onOpenSettingsTab: ((SettingsTab) -> Void)?

    private var ipcObservers: [NSObjectProtocol] = []

    private init() {
        var loaded = configStore.loadSettings()
        if loaded.rightClick.externalApps.isEmpty {
            loaded.rightClick.externalApps = AppScanner.scanInstalledPresets()
        }
        self.settings = loaded
        self.history = configStore.loadHistory(retentionDays: loaded.historyRetentionDays)
        self.vocabulary = configStore.loadVocabulary()

        wireCallbacks()
        observeFinderIPC()
    }

    public func bootstrap() {
        applyDockAndAppearance()
        AppleTranslationBridge.shared.ensureStarted()
        registerShortcuts()
        hoverMonitor.update(from: settings)
        saveAndSyncSettings()

        Task { @MainActor in
            await PermissionManager.shared.refreshAll()
        }
    }

    // MARK: - Settings Persistence & Sync

    public func updateSettings(_ mutate: (inout OclixSettings) -> Void) {
        mutate(&settings)
        applyDockAndAppearance()
        registerShortcuts()
        hoverMonitor.update(from: settings)
        saveAndSyncSettings()
        onMenuRefreshNeeded?()
    }

    public func saveAndSyncSettings() {
        try? configStore.saveSettings(settings)
        broadcastFinderSnapshot()
    }

    public func broadcastFinderSnapshot() {
        let snap = settings.makeFinderSnapshot()
        guard let json = configStore.encodeFinderSnapshot(snap) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            OclixIPC.snapshotSyncNotification,
            object: nil,
            userInfo: [OclixIPC.payloadKey: json],
            deliverImmediately: true
        )
    }

    public func rescanInstalledApps() {
        updateSettings { s in
            s.rightClick.externalApps = AppScanner.scanInstalledPresets(existing: s.rightClick.externalApps)
        }
    }

    public func applyDockAndAppearance() {
        let policy: NSApplication.ActivationPolicy = settings.showDockIcon ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }

        switch settings.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    public func registerShortcuts() {
        var active: [ShortcutAction: KeyCombo] = [:]
        for (action, combo) in settings.shortcuts {
            switch action {
            case .captureOCR, .clipboardOCR:
                if settings.enableOCRModule { active[action] = combo }
            case .captureTranslate, .selectionTranslate, .toggleHoverTranslate:
                if settings.enableTranslationModule { active[action] = combo }
            case .unifiedCapture:
                if settings.enableOCRModule || settings.enableTranslationModule { active[action] = combo }
            }
        }
        GlobalShortcutManager.shared.register(shortcuts: active)
    }

    // MARK: - Core Actions

    public func triggerCapture(mode: CaptureMode) {
        guard ScreenCaptureEngine.shared.hasPermission() else {
            PermissionManager.shared.openScreenRecordingSettings()
            onOpenDashboardTab?(.permissions)
            return
        }

        captureController.beginCapture(
            mode: mode,
            freezeScreen: settings.ocr.freezeScreenOnCapture,
            language: settings.language
        ) { [weak self] finalAction in
            guard let self else { return }
            switch finalAction {
            case .ocr(let image, _):
                Task { @MainActor in await self.performOCR(image: image, origin: "capture") }
            case .translate(let image, let rect):
                Task { @MainActor in await self.performVisualTranslation(image: image, anchor: CGPoint(x: rect.midX, y: rect.midY)) }
            case .pin(let image, let rect):
                self.pinController.pin(
                    image: image,
                    initialRect: rect,
                    language: self.settings.language,
                    onOCR: { [weak self] img in
                        Task { @MainActor in await self?.performOCR(image: img, origin: "pin") }
                    },
                    onTranslate: { [weak self] img, winRect in
                        Task { @MainActor in
                            await self?.performVisualTranslation(image: img, anchor: CGPoint(x: winRect.midX, y: winRect.midY))
                        }
                    }
                )
            case .copyImage(let image):
                let ns = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([ns])
                self.toastController.showMessage(L10n.tr("capture.copied", language: self.settings.language))
            case .saveImage(let image):
                self.saveImageWithPanel(image)
            case .cancelled:
                break
            }
        }
    }

    public func triggerClipboardOCR() {
        let pb = NSPasteboard.general
        guard let nsImage = NSImage(pasteboard: pb),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            toastController.showMessage(L10n.tr("ocr.no_text", language: settings.language))
            return
        }
        Task { @MainActor in
            await performOCR(image: cgImage, origin: "clipboard")
        }
    }

    public func triggerSelectionTranslate() {
        let mouse = NSEvent.mouseLocation
        Task { @MainActor in
            if let text = await HoverLookupMonitor.extractSelectedTextWithClipboardFallback(), !text.isEmpty {
                await translateText(text, near: mouse)
            } else {
                triggerCapture(mode: .directTranslate)
            }
        }
    }

    public func performOCR(image: CGImage, origin: String) async {
        do {
            let output = try await VisionOCREngine.shared.recognize(image: image, settings: settings.ocr)
            handleOCROutput(output, origin: origin)
        } catch {
            toastController.showMessage(error.localizedDescription)
        }
    }

    public func performOCR(fileURLs: [URL]) async {
        var combinedRaw: [String] = []
        var allLines: [OCRObservationLine] = []
        var allBarcodes: [OCRBarcodeResult] = []

        for url in fileURLs {
            if let out = try? await VisionOCREngine.shared.recognizeFile(at: url, settings: settings.ocr) {
                if !out.rawText.isEmpty { combinedRaw.append(out.rawText) }
                allLines.append(contentsOf: out.lines)
                allBarcodes.append(contentsOf: out.barcodes)
            }
        }

        let raw = combinedRaw.joined(separator: "\n\n")
        let formatted = TextFormatting.format(
            raw,
            mode: settings.ocr.formattingMode,
            normalizeCJKSpacing: settings.ocr.normalizeCJKSpacing
        )
        let merged = OCROutput(
            rawText: raw,
            formattedText: formatted,
            lines: allLines,
            barcodes: allBarcodes,
            engineName: "Apple Vision"
        )
        handleOCROutput(merged, origin: "file")
    }

    public func performTranslate(fileURLs: [URL]) async {
        var chunks: [String] = []
        for url in fileURLs {
            if let out = try? await VisionOCREngine.shared.recognizeFile(at: url, settings: settings.ocr),
               !out.formattedText.isEmpty {
                chunks.append(out.formattedText)
            }
        }
        let merged = chunks.joined(separator: "\n\n")
        guard !merged.isEmpty else {
            toastController.showMessage(L10n.tr("ocr.no_text", language: settings.language))
            return
        }
        await translateText(merged, near: NSEvent.mouseLocation)
    }

    public func performVisualTranslation(image: CGImage, anchor: CGPoint) async {
        translationPopup.showLoading(near: anchor, sourcePreview: "…", language: settings.language)
        do {
            let ocr = try await VisionOCREngine.shared.recognize(image: image, settings: settings.ocr)
            let text = ocr.formattedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                translationPopup.dismissUnpinned()
                toastController.showMessage(L10n.tr("ocr.no_text", language: settings.language))
                return
            }
            await translateText(text, near: anchor)
        } catch {
            translationPopup.dismissUnpinned()
            toastController.showMessage(error.localizedDescription)
        }
    }

    public func translateText(_ text: String, near anchor: CGPoint) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        translationPopup.showLoading(near: anchor, sourcePreview: trimmed, language: settings.language)
        let result = await TranslationCoordinator.shared.translate(
            text: trimmed,
            settings: settings.translation,
            appLanguage: settings.language
        )

        translationPopup.present(
            result: result,
            near: anchor,
            language: settings.language,
            speechAccent: settings.translation.speechAccent
        )

        appendHistory(HistoryRecord(
            kind: .translation,
            sourceText: result.sourceText,
            resultText: result.translatedText,
            sourceLanguage: result.sourceLanguageCode,
            targetLanguage: result.targetLanguageCode,
            origin: result.engineUsed
        ))
    }

    private func handleOCROutput(_ output: OCROutput, origin: String) {
        guard !output.formattedText.isEmpty else {
            toastController.showMessage(L10n.tr("ocr.no_text", language: settings.language))
            return
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(output.formattedText, forType: .string)

        appendHistory(HistoryRecord(
            kind: output.barcodes.isEmpty ? .ocr : .qrCode,
            sourceText: output.formattedText,
            origin: origin
        ))

        switch settings.ocr.feedbackMode {
        case .silent:
            break
        case .toastPreview:
            toastController.show(
                output: output,
                language: settings.language,
                onEdit: { [weak self] in
                    self?.openOCREditor(for: output)
                },
                onTranslate: { [weak self] in
                    guard let self else { return }
                    Task { @MainActor in
                        await self.translateText(output.formattedText, near: NSEvent.mouseLocation)
                    }
                },
                onOpenURL: { url in
                    NSWorkspace.shared.open(url)
                }
            )
        case .editorPopup:
            openOCREditor(for: output)
        }
    }

    private func openOCREditor(for output: OCROutput) {
        ocrEditorController.present(
            output: output,
            initialMode: settings.ocr.formattingMode,
            normalizeCJKSpacing: settings.ocr.normalizeCJKSpacing,
            language: settings.language
        ) { [weak self] editedText in
            guard let self else { return }
            Task { @MainActor in
                await self.translateText(editedText, near: NSEvent.mouseLocation)
            }
        }
    }

    // MARK: - History & Vocabulary

    public func appendHistory(_ record: HistoryRecord) {
        guard settings.saveHistory else { return }
        history.insert(record, at: 0)
        if history.count > 500 {
            history = Array(history.prefix(500))
        }
        try? configStore.saveHistory(history)
        onMenuRefreshNeeded?()
    }

    public func clearHistory() {
        history.removeAll()
        try? configStore.saveHistory([])
        onMenuRefreshNeeded?()
    }

    public func removeHistoryItem(_ id: UUID) {
        history.removeAll { $0.id == id }
        try? configStore.saveHistory(history)
        onMenuRefreshNeeded?()
    }

    public func toggleVocabulary(from result: TranslationResult) -> Bool {
        let key = result.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let idx = vocabulary.firstIndex(where: { $0.word.lowercased() == key }) {
            vocabulary.remove(at: idx)
            try? configStore.saveVocabulary(vocabulary)
            return false
        } else {
            let entry = VocabularyEntry(
                word: result.sourceText,
                phonetic: result.dictionaryEntry?.phonetic,
                translation: result.translatedText,
                definitionSummary: result.dictionaryEntry?.compactSummary ?? ""
            )
            vocabulary.insert(entry, at: 0)
            try? configStore.saveVocabulary(vocabulary)
            return true
        }
    }

    public func removeVocabulary(_ id: UUID) {
        vocabulary.removeAll { $0.id == id }
        try? configStore.saveVocabulary(vocabulary)
    }

    public func exportVocabulary(format: VocabularyExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Oclix-Vocabulary.\(format.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            let content = VocabularyExporter.export(vocabulary, format: format)
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Backup JSON

    public func exportSettingsBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Oclix-Backup.json"
        if panel.runModal() == .OK, let url = panel.url {
            if let data = try? configStore.exportBackupData(settings: settings, vocabulary: vocabulary) {
                try? data.write(to: url, options: .atomic)
                toastController.showMessage(L10n.tr("backup.exported", language: settings.language))
            }
        }
    }

    public func importSettingsBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url),
           let payload = try? configStore.importBackupData(data) {
            settings = payload.settings
            vocabulary = payload.vocabulary
            try? configStore.saveVocabulary(vocabulary)
            applyDockAndAppearance()
            registerShortcuts()
            hoverMonitor.update(from: settings)
            saveAndSyncSettings()
            onMenuRefreshNeeded?()
            toastController.showMessage(L10n.tr("backup.imported", language: settings.language))
        }
    }

    public func resetFactoryDefaults() {
        var fresh = OclixSettings()
        fresh.rightClick.externalApps = AppScanner.scanInstalledPresets()
        fresh.hasCompletedOnboarding = true
        settings = fresh
        applyDockAndAppearance()
        registerShortcuts()
        hoverMonitor.update(from: settings)
        saveAndSyncSettings()
        onMenuRefreshNeeded?()
    }

    // MARK: - URL Scheme Automation

    public func handleURL(_ url: URL) {
        guard let cmd = URLSchemeHandler.parse(url) else { return }
        switch cmd {
        case .captureOCR:
            triggerCapture(mode: .directOCR)
        case .captureTranslate:
            triggerCapture(mode: .directTranslate)
        case .unifiedCapture:
            triggerCapture(mode: .unifiedToolbar)
        case .clipboardOCR:
            triggerClipboardOCR()
        case .selectionTranslate:
            triggerSelectionTranslate()
        case .translateText(let text):
            Task { @MainActor in await translateText(text, near: NSEvent.mouseLocation) }
        case .toggleHover:
            updateSettings { $0.translation.hoverEnabled.toggle() }
        case .openSettings:
            onOpenSettingsTab?(.general)
        case .openHistory:
            onOpenDashboardTab?(.history)
        case .openPermissions:
            onOpenDashboardTab?(.permissions)
        }
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        GlobalShortcutManager.shared.onActionTriggered = { [weak self] action in
            guard let self else { return }
            switch action {
            case .captureOCR: self.triggerCapture(mode: .directOCR)
            case .captureTranslate: self.triggerCapture(mode: .directTranslate)
            case .unifiedCapture: self.triggerCapture(mode: .unifiedToolbar)
            case .clipboardOCR: self.triggerClipboardOCR()
            case .selectionTranslate: self.triggerSelectionTranslate()
            case .toggleHoverTranslate:
                self.updateSettings { $0.translation.hoverEnabled.toggle() }
            }
        }

        hoverMonitor.onHoverLookupText = { [weak self] text, point in
            guard let self else { return }
            Task { @MainActor in
                await self.translateText(text, near: point)
            }
        }
        hoverMonitor.onHoverDismissRequested = { [weak self] in
            self?.translationPopup.dismissUnpinned()
        }

        translationPopup.onDoubleClickWord = { [weak self] word, point in
            guard let self else { return }
            Task { @MainActor in
                await self.translateText(word, near: point)
            }
        }
        translationPopup.onToggleVocabulary = { [weak self] result in
            self?.toggleVocabulary(from: result) ?? false
        }
        translationPopup.isWordSaved = { [weak self] word in
            let lower = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return self?.vocabulary.contains(where: { $0.word.lowercased() == lower }) ?? false
        }

        finderExecutor.onOCRFileURLs = { [weak self] urls in
            Task { @MainActor in await self?.performOCR(fileURLs: urls) }
        }
        finderExecutor.onTranslateFileURLs = { [weak self] urls in
            Task { @MainActor in await self?.performTranslate(fileURLs: urls) }
        }
        finderExecutor.onOpenSettings = { [weak self] in
            self?.onOpenSettingsTab?(.rightClick)
        }
        finderExecutor.onToastMessage = { [weak self] msg in
            self?.toastController.showMessage(msg)
        }
    }

    private func observeFinderIPC() {
        let dnc = DistributedNotificationCenter.default()

        let actionObs = dnc.addObserver(
            forName: OclixIPC.finderActionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let json = note.userInfo?[OclixIPC.payloadKey] as? String,
                  let req = FinderActionRequest.fromJSONString(json) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.finderExecutor.execute(req, settings: self.settings)
            }
        }

        let helloObs = dnc.addObserver(
            forName: OclixIPC.finderHelloNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.broadcastFinderSnapshot()
            }
        }

        ipcObservers = [actionObs, helloObs]
    }

    private func saveImageWithPanel(_ image: CGImage) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Oclix-\(Int(Date().timeIntervalSince1970)).png"
        if panel.runModal() == .OK, let url = panel.url {
            let rep = NSBitmapImageRep(cgImage: image)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: url)
                toastController.showMessage(L10n.tr("capture.saved", language: settings.language))
            }
        }
    }
}
