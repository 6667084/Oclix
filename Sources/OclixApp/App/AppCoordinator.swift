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
    @Published public var corruptedConfigBackupURL: URL?
    @Published public var corruptedHistoryBackupURL: URL?
    @Published public var legacyMigrationWarning: String?
    @Published public private(set) var hasUnrecoveredCorruptedSettings = false
    @Published public private(set) var hasUnrecoveredCorruptedHistory = false
    @Published public private(set) var ipcStartupStatus: IPCServerStartResult = .bindFailed("Not started")

    public var isEssentialServicesHealthy: Bool {
        if ipcStartupStatus.isStarted { return true }
        // Only healthy without IPC when the Finder right-click module is disabled;
        // if enabled and socket failed or path exceeded OS sun_path limit, report unhealthy!
        return !settings.enableRightClickModule
    }

    public var onMenuRefreshNeeded: (() -> Void)?
    public var onOpenDashboardTab: ((DashboardTab) -> Void)?
    public var onOpenSettingsTab: ((SettingsTab) -> Void)?
    public var onHandoffURLsReceived: (([URL]) -> Void)?

    private var ipcServer: OclixIPCServer?
    private var didMigrateLegacyCredentials = false
    private var pendingHistoryPruneError: String?
    private var historyPruneTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private let snapshotBox: LockedFinderSnapshotBox

    // Unified request lifecycle & cancellation tokens for OCR & Translation
    private var activeOCRRequestID = UUID()
    private var activeOCRTask: Task<Void, Never>?
    private var activeTranslationRequestID = UUID()
    private var activeTranslationTask: Task<Void, Never>?
    private var activeTranslationHoverSessionID: UUID?

    private struct TranslationPolicySnapshot: Equatable {
        let engine: TranslationEngineKind
        let endpoint: String
        let deepLFree: Bool

        init(from settings: TranslationSettings) {
            self.engine = settings.engine
            self.endpoint = settings.onlineConfig.openAIEndpoint
            self.deepLFree = settings.onlineConfig.deepLUseFreeAPI
        }
    }

    private init() {
        let loadResult = configStore.loadSettingsResult()
        var loaded: OclixSettings
        switch loadResult {
        case .loaded(var s):
            // Explicit one-time legacy credential migration (never runs inside generic read-only loads)
            let migration = configStore.migrateLegacyCredentialsIfNeeded(&s)
            loaded = s
            self.didMigrateLegacyCredentials = migration.migratedAny
            self.legacyMigrationWarning = migration.warning
        case .notFound(let s):
            loaded = s
        case .corrupted(let backupURL, _, let fallback):
            loaded = fallback
            self.corruptedConfigBackupURL = backupURL
            self.hasUnrecoveredCorruptedSettings = true
        }

        if !loaded.rightClick.hasScannedInitialApps {
            loaded.rightClick.externalApps = AppScanner.scanInstalledPresets()
            loaded.rightClick.hasScannedInitialApps = true
        }

        loaded.launchAtLogin = LaunchAtLoginManager.isEnabled

        self.settings = loaded
        self.snapshotBox = LockedFinderSnapshotBox(initial: loaded.makeFinderSnapshot())

        // CRITICAL (P1-4): When settings.json is corrupted, retention policy is UNKNOWN -> load history READ-ONLY
        // without pruning so healthy history older than default 30 days is NEVER deleted!
        let histResult: HistoryLoadResult = hasUnrecoveredCorruptedSettings
            ? configStore.loadHistoryReadOnly()
            : configStore.loadAndPruneHistoryResult(retentionDays: loaded.historyRetentionDays)

        switch histResult {
        case .loaded(let records, _, let persistError):
            self.history = records
            self.pendingHistoryPruneError = persistError
        case .notFound:
            self.history = []
        case .corrupted(let backupURL, _):
            self.history = []
            self.corruptedHistoryBackupURL = backupURL
            self.hasUnrecoveredCorruptedHistory = true
        }

        self.vocabulary = configStore.loadVocabulary()

        wireCallbacks()
        startAuthenticatedIPCServer()
    }

    public func bootstrap(launchedPostUpdate: Bool = false) {
        // Recover any genuinely interrupted update transaction ONLY when not inside a live `--post-update` launch
        // (prevents deleting staging/backup/ACK dir before OclixMain writes the startup ACK!).
        AtomicBundleUpdater.recoverInterruptedTransactionIfNeeded(
            launchedPostUpdate: launchedPostUpdate,
            isHealthy: isEssentialServicesHealthy,
            journalURL: configStore.updateTransactionURL,
            statusRecordURL: configStore.lastUpdateResultURL
        )

        applyDockAndAppearance()
        AppleTranslationBridge.shared.ensureStarted()
        registerShortcuts()
        hoverMonitor.update(from: settings)
        schedulePeriodicHistoryPruning()

        if hasUnrecoveredCorruptedSettings {
            toastController.showMessage(
                L10n.tr("backup.config_corrupted", language: settings.language),
                isError: true
            )
        } else if let warning = legacyMigrationWarning {
            toastController.showMessage(
                L10n.tr("backup.legacy_key_warning", language: settings.language, warning),
                isError: true
            )
            pingFinderSnapshotChanged()
        } else if didMigrateLegacyCredentials || !FileManager.default.fileExists(atPath: configStore.settingsURL.path) {
            saveAndSyncSettings(pingFinder: true)
            didMigrateLegacyCredentials = false
        } else {
            pingFinderSnapshotChanged()
        }

        if case .socketPathTooLong(_, let bytes, let maxBytes) = ipcStartupStatus {
            toastController.showMessage(
                L10n.tr("rc.ipc_path_too_long", language: settings.language, bytes, maxBytes),
                isError: true
            )
        }

        if hasUnrecoveredCorruptedHistory {
            toastController.showMessage(
                L10n.tr("backup.history_corrupted", language: settings.language),
                isError: true
            )
        } else if let pruneErr = pendingHistoryPruneError {
            pendingHistoryPruneError = nil
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, pruneErr),
                isError: true
            )
        }

        let pendingExtWarning = configStore.consumePendingExtensionWarning()

        if let updateRecord = configStore.consumeLastUpdateResult() {
            let effectiveExtWarn = pendingExtWarning ?? updateRecord.extensionWarning
            if updateRecord.rolledBack {
                var msg = L10n.tr("update.rolled_back_toast", language: settings.language, updateRecord.expectedVersion)
                if let extWarn = effectiveExtWarn, !extWarn.isEmpty {
                    msg += " (" + L10n.tr("update.extension_warning", language: settings.language, extWarn) + ")"
                }
                toastController.showMessage(msg, isError: true)
            } else if updateRecord.succeeded {
                if let extWarn = effectiveExtWarn, !extWarn.isEmpty {
                    toastController.showMessage(
                        L10n.tr("update.extension_warning", language: settings.language, extWarn),
                        isError: true
                    )
                } else if launchedPostUpdate {
                    toastController.showMessage(
                        L10n.tr("update.updated_toast", language: settings.language, OclixVersion.current)
                    )
                }
            } else if !updateRecord.succeeded {
                toastController.showMessage(
                    L10n.tr("update.failed", language: settings.language, updateRecord.message),
                    isError: true
                )
            }
        } else if let extWarn = pendingExtWarning, !extWarn.isEmpty {
            toastController.showMessage(
                L10n.tr("update.extension_warning", language: settings.language, extWarn),
                isError: true
            )
        } else if launchedPostUpdate {
            toastController.showMessage(
                L10n.tr("update.updated_toast", language: settings.language, OclixVersion.current)
            )
        }

        UpdateManager.shared.onUpdateAvailabilityChanged = { [weak self] in
            self?.onMenuRefreshNeeded?()
        }
        UpdateManager.shared.scheduleStartupCheckIfEnabled(autoCheckEnabled: settings.autoCheckUpdates)

        Task { @MainActor in
            await PermissionManager.shared.refreshAll()
        }
    }

    public func shutdown() {
        historyPruneTimer?.invalidate()
        historyPruneTimer = nil
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        activeTranslationTask?.cancel()
        activeOCRTask?.cancel()
        hoverMonitor.stopMonitoring()
        GlobalShortcutManager.shared.unregisterAll()
        ipcServer?.stop()
        ipcServer = nil
    }

    // MARK: - Settings Persistence & Diff-Based Subsystem Sync

    /// Updates in-memory settings and syncs subsystems.
    /// CRITICAL (P1-3): Ordinary edits NEVER implicitly clear `hasUnrecoveredCorruptedSettings` or overwrite a corrupted `settings.json`!
    /// Only explicit user recovery (`resetFactoryDefaults` or `importSettingsBackup`) resumes disk persistence.
    public func updateSettings(_ mutate: (inout OclixSettings) -> Void) {
        let previous = settings
        mutate(&settings)
        let current = settings

        if previous.showDockIcon != current.showDockIcon || previous.appearance != current.appearance {
            applyDockAndAppearance()
        }

        let shortcutsAffected = previous.shortcuts != current.shortcuts
            || previous.enableOCRModule != current.enableOCRModule
            || previous.enableTranslationModule != current.enableTranslationModule
        if shortcutsAffected {
            registerShortcuts()
        }

        let hoverAffected = previous.enableTranslationModule != current.enableTranslationModule
            || previous.translation.engine != current.translation.engine
            || previous.translation.hoverEnabled != current.translation.hoverEnabled
            || previous.translation.hoverTriggerKey != current.translation.hoverTriggerKey
            || previous.translation.hoverTriggerMode != current.translation.hoverTriggerMode
            || previous.translation.selectionTranslateEnabled != current.translation.selectionTranslateEnabled
            || previous.ocr.preferredLanguages != current.ocr.preferredLanguages
        if hoverAffected {
            hoverMonitor.update(from: current)
        }

        // Cancel in-flight requests if modules or translation destination/hover switched
        if previous.enableOCRModule && !current.enableOCRModule {
            cancelActiveOCR()
        }
        let destinationChanged = previous.translation.engine != current.translation.engine
            || previous.translation.onlineConfig.openAIEndpoint != current.translation.onlineConfig.openAIEndpoint
            || previous.translation.onlineConfig.deepLUseFreeAPI != current.translation.onlineConfig.deepLUseFreeAPI
        if (previous.enableTranslationModule && !current.enableTranslationModule) || destinationChanged {
            cancelActiveTranslation(dismissCard: true)
        } else if previous.translation.hoverEnabled && !current.translation.hoverEnabled {
            if let hoverSID = activeTranslationHoverSessionID {
                cancelActiveTranslation(dismissCard: false)
                translationPopup.dismissIfOwnedByHoverSession(hoverSID)
            }
        }

        let finderAffected = previous.enableRightClickModule != current.enableRightClickModule
            || previous.enableOCRModule != current.enableOCRModule
            || previous.enableTranslationModule != current.enableTranslationModule
            || previous.language != current.language
            || previous.rightClick != current.rightClick

        // Persist settings FIRST; prune history on disk ONLY if settings save succeeded!
        let savedOK = saveAndSyncSettings(pingFinder: finderAffected)
        if savedOK && !hasUnrecoveredCorruptedSettings && previous.historyRetentionDays != current.historyRetentionDays {
            pruneAndPersistHistoryNow()
        }

        let menuAffected = previous.language != current.language
            || previous.enableOCRModule != current.enableOCRModule
            || previous.enableTranslationModule != current.enableTranslationModule
            || previous.shortcuts != current.shortcuts
            || previous.translation.hoverEnabled != current.translation.hoverEnabled
            || previous.translation.hoverTriggerKey != current.translation.hoverTriggerKey
        if menuAffected {
            onMenuRefreshNeeded?()
        }
    }

    @discardableResult
    public func saveAndSyncSettings(pingFinder: Bool = true) -> Bool {
        updateLatestFinderSnapshot(settings.makeFinderSnapshot())
        // Defense in depth: NEVER overwrite an unrecovered corrupted or unconfirmed-legacy settings.json
        if hasUnrecoveredCorruptedSettings || legacyMigrationWarning != nil {
            if pingFinder {
                pingFinderSnapshotChanged()
            }
            return false
        }
        var didSave = false
        do {
            try configStore.saveSettings(settings)
            didSave = true
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
        }
        if pingFinder {
            pingFinderSnapshotChanged()
        }
        return didSave
    }

    /// Explicit user confirmation that they have re-entered/checked their online keys after a legacy migration notice.
    /// Keeps protection intact unless safety copy + settings persistence BOTH succeed!
    public func acknowledgeLegacyMigrationWarning() {
        guard !hasUnrecoveredCorruptedSettings else { return }
        do {
            _ = try configStore.savePreImportSafetyCopy(includeVocabulary: false)
            try configStore.saveSettings(settings)
            legacyMigrationWarning = nil
            pingFinderSnapshotChanged()
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
        }
    }

    public func pingFinderSnapshotChanged() {
        updateLatestFinderSnapshot(settings.makeFinderSnapshot())
        DistributedNotificationCenter.default().postNotificationName(
            OclixIPC.snapshotChangedPingNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func updateLatestFinderSnapshot(_ snap: FinderMenuSnapshot) {
        snapshotBox.write(snap)
    }

    public func rescanInstalledApps() {
        updateSettings { s in
            s.rightClick.externalApps = AppScanner.scanInstalledPresets(existing: s.rightClick.externalApps)
            s.rightClick.hasScannedInitialApps = true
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

    // MARK: - Core Actions (Centralized Module Enforcement & Unified Lifecycle)

    public func cancelActiveOCR() {
        activeOCRRequestID = UUID()
        activeOCRTask?.cancel()
        activeOCRTask = nil
    }

    private func startOCRTask(_ work: @escaping @MainActor (UUID) async -> Void) {
        let reqID = UUID()
        activeOCRRequestID = reqID
        activeOCRTask?.cancel()
        activeOCRTask = Task { @MainActor in
            await work(reqID)
        }
    }

    public func startFileOCR(fileURLs: [URL]) {
        guard settings.enableOCRModule else {
            toastController.showMessage(L10n.tr("ocr.module_disabled", language: settings.language), isError: true)
            return
        }
        startOCRTask { [weak self] reqID in
            await self?.performOCR(fileURLs: fileURLs, requestID: reqID)
        }
    }

    public func triggerCapture(mode: CaptureMode) {
        switch mode {
        case .directOCR:
            guard settings.enableOCRModule else {
                toastController.showMessage(L10n.tr("ocr.module_disabled", language: settings.language), isError: true)
                return
            }
        case .directTranslate:
            guard settings.enableTranslationModule else {
                toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), isError: true)
                return
            }
        case .unifiedToolbar:
            guard settings.enableOCRModule || settings.enableTranslationModule else {
                toastController.showMessage(L10n.tr("ocr.module_disabled", language: settings.language), isError: true)
                return
            }
        }

        guard ScreenCaptureEngine.shared.hasPermission() else {
            PermissionManager.shared.openScreenRecordingSettings()
            onOpenDashboardTab?(.permissions)
            return
        }

        captureController.beginCapture(
            mode: mode,
            freezeScreen: settings.ocr.freezeScreenOnCapture,
            language: settings.language,
            enableOCR: settings.enableOCRModule,
            enableTranslate: settings.enableTranslationModule
        ) { [weak self] finalAction in
            guard let self else { return }
            switch finalAction {
            case .ocr(let image, _):
                self.startOCRTask { reqID in await self.performOCR(image: image, origin: "capture", requestID: reqID) }
            case .translate(let image, let rect):
                self.startVisualTranslation(image: image, anchor: CGPoint(x: rect.midX, y: rect.midY))
            case .pin(let image, let rect):
                self.pinController.pin(
                    image: image,
                    initialRect: rect,
                    language: self.settings.language,
                    onOCR: { [weak self] img in
                        guard let self else { return }
                        self.startOCRTask { reqID in await self.performOCR(image: img, origin: "pin", requestID: reqID) }
                    },
                    onTranslate: { [weak self] img, winRect in
                        self?.startVisualTranslation(image: img, anchor: CGPoint(x: winRect.midX, y: winRect.midY))
                    },
                    onStatusMessage: { [weak self] msg in
                        self?.toastController.showMessage(msg)
                    }
                )
            case .copyImage(let image, let logicalSize):
                let ns = NSImage(cgImage: image, size: logicalSize)
                let pb = NSPasteboard.general
                pb.clearContents()
                if pb.writeObjects([ns]) {
                    self.toastController.showMessage(L10n.tr("capture.copied", language: self.settings.language))
                } else {
                    self.toastController.showMessage(L10n.tr("capture.copy_failed", language: self.settings.language), isError: true)
                }
            case .saveImage(let image):
                self.saveImageWithPanel(image)
            case .failed(let message):
                self.toastController.showMessage(message, isError: true)
            case .cancelled:
                break
            }
        }
    }

    public func triggerClipboardOCR() {
        guard settings.enableOCRModule else {
            toastController.showMessage(L10n.tr("ocr.module_disabled", language: settings.language), isError: true)
            return
        }

        let pb = NSPasteboard.general
        let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]
        for type in imageTypes {
            if let data = pb.data(forType: type),
               let nsImg = NSImage(data: data),
               let cgImage = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                startOCRTask { reqID in await self.performOCR(image: cgImage, origin: "clipboard", requestID: reqID) }
                return
            }
        }

        let allowed = Set(["png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif", "pdf"])
        if let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let visualFiles = fileURLs.filter { allowed.contains($0.pathExtension.lowercased()) }
            if !visualFiles.isEmpty {
                startFileOCR(fileURLs: visualFiles)
                return
            }
        }

        if let nsImage = NSImage(pasteboard: pb),
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            startOCRTask { reqID in await self.performOCR(image: cgImage, origin: "clipboard", requestID: reqID) }
            return
        }

        toastController.showMessage(L10n.tr("ocr.no_text", language: settings.language))
    }

    /// Authoritative Accessibility selection translation (ZERO synthetic Cmd+C or clipboard guessing).
    /// Falls back cleanly to interactive region translation when the focused app does not expose AX selection.
    public func triggerSelectionTranslate() {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), isError: true)
            return
        }
        guard settings.translation.selectionTranslateEnabled else {
            triggerCapture(mode: .directTranslate)
            return
        }

        let mouse = NSEvent.mouseLocation
        if let axText = HoverLookupMonitor.extractAXSelectedText(), !axText.isEmpty {
            startTextTranslation(axText, near: mouse, hoverSessionID: nil)
        } else {
            triggerCapture(mode: .directTranslate)
        }
    }

    private func performOCR(image: CGImage, origin: String, requestID: UUID) async {
        guard settings.enableOCRModule, activeOCRRequestID == requestID else { return }
        do {
            let output = try await VisionOCREngine.shared.recognize(image: image, settings: settings.ocr)
            guard !Task.isCancelled, activeOCRRequestID == requestID, settings.enableOCRModule else { return }
            handleOCROutput(output, origin: origin)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activeOCRRequestID == requestID else { return }
            toastController.showMessage(error.localizedDescription, isError: true)
        }
    }

    private func performOCR(fileURLs: [URL], requestID: UUID) async {
        guard settings.enableOCRModule, activeOCRRequestID == requestID else { return }

        var combinedRaw: [String] = []
        var allLines: [OCRObservationLine] = []
        var allBarcodes: [OCRBarcodeResult] = []
        var failedFiles: [String] = []
        var totalSkippedPages = 0

        for url in fileURLs {
            if Task.isCancelled || activeOCRRequestID != requestID || !settings.enableOCRModule { return }
            do {
                let out = try await VisionOCREngine.shared.recognizeFile(at: url, settings: settings.ocr)
                if !out.rawText.isEmpty { combinedRaw.append(out.rawText) }
                allLines.append(contentsOf: out.lines)
                allBarcodes.append(contentsOf: out.barcodes)
                totalSkippedPages += out.skippedPagesCount
            } catch is CancellationError {
                return
            } catch {
                failedFiles.append("\(url.lastPathComponent) (\(error.localizedDescription))")
            }
        }

        guard !Task.isCancelled, activeOCRRequestID == requestID, settings.enableOCRModule else { return }

        let raw = combinedRaw.joined(separator: "\n\n")
        let formatted = TextFormatting.format(
            raw,
            mode: settings.ocr.formattingMode,
            normalizeCJKSpacing: settings.ocr.normalizeCJKSpacing
        )

        if formatted.isEmpty && !failedFiles.isEmpty {
            toastController.showMessage(
                L10n.tr("ocr.partial_files_failed", language: settings.language, failedFiles.count, failedFiles.prefix(2).joined(separator: "; ")),
                isError: true
            )
            return
        }

        let merged = OCROutput(
            rawText: raw,
            formattedText: formatted,
            lines: allLines,
            barcodes: allBarcodes,
            engineName: "Apple Vision",
            skippedPagesCount: totalSkippedPages
        )
        handleOCROutput(merged, origin: "file")

        if !failedFiles.isEmpty {
            toastController.showMessage(
                L10n.tr("ocr.partial_files_failed", language: settings.language, failedFiles.count, failedFiles.prefix(2).joined(separator: "; ")),
                isError: true
            )
        } else if totalSkippedPages > 0 {
            toastController.showMessage(
                L10n.tr("ocr.pdf_partial_pages", language: settings.language, totalSkippedPages),
                isError: true
            )
        }
    }

    // MARK: - Cancellable Translation Pipeline (Unified Request ID & Policy Snapshot)

    public func cancelActiveTranslation(dismissCard: Bool = false) {
        activeTranslationRequestID = UUID()
        activeTranslationHoverSessionID = nil
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
        if dismissCard {
            translationPopup.dismissUnpinned()
        }
    }

    public func startFileTranslation(fileURLs: [URL]) {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), isError: true)
            return
        }

        let requestID = UUID()
        let initialPolicy = TranslationPolicySnapshot(from: settings.translation)
        let anchor = NSEvent.mouseLocation
        activeTranslationRequestID = requestID
        activeTranslationHoverSessionID = nil
        activeTranslationTask?.cancel()

        translationPopup.showLoading(
            near: anchor,
            sourcePreview: "…",
            language: settings.language,
            requestID: requestID,
            hoverSessionID: nil
        )

        activeTranslationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var chunks: [String] = []
            var failedFiles: [String] = []
            var totalSkippedPages = 0

            for url in fileURLs {
                guard !Task.isCancelled, self.activeTranslationRequestID == requestID, self.settings.enableTranslationModule else {
                    return
                }
                do {
                    let out = try await VisionOCREngine.shared.recognizeFile(at: url, settings: self.settings.ocr)
                    if !out.formattedText.isEmpty {
                        chunks.append(out.formattedText)
                    }
                    totalSkippedPages += out.skippedPagesCount
                } catch is CancellationError {
                    return
                } catch {
                    failedFiles.append("\(url.lastPathComponent) (\(error.localizedDescription))")
                }
            }

            guard !Task.isCancelled,
                  self.activeTranslationRequestID == requestID,
                  self.settings.enableTranslationModule,
                  TranslationPolicySnapshot(from: self.settings.translation) == initialPolicy else {
                self.translationPopup.dismissIfMatchingRequestID(requestID)
                return
            }

            let merged = chunks.joined(separator: "\n\n")
            guard !merged.isEmpty else {
                self.translationPopup.dismissIfMatchingRequestID(requestID)
                if !failedFiles.isEmpty {
                    self.toastController.showMessage(
                        L10n.tr("ocr.partial_files_failed", language: self.settings.language, failedFiles.count, failedFiles.prefix(2).joined(separator: "; ")),
                        isError: true
                    )
                } else {
                    self.toastController.showMessage(L10n.tr("ocr.no_text", language: self.settings.language))
                }
                return
            }

            await self.executeTranslation(merged, near: anchor, requestID: requestID, expectedPolicy: initialPolicy, hoverSessionID: nil)

            if !failedFiles.isEmpty {
                self.toastController.showMessage(
                    L10n.tr("ocr.partial_files_failed", language: self.settings.language, failedFiles.count, failedFiles.prefix(2).joined(separator: "; ")),
                    isError: true
                )
            } else if totalSkippedPages > 0 {
                self.toastController.showMessage(
                    L10n.tr("ocr.pdf_partial_pages", language: self.settings.language, totalSkippedPages),
                    isError: true
                )
            }
        }
    }

    public func startVisualTranslation(image: CGImage, anchor: CGPoint) {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), isError: true)
            return
        }

        let requestID = UUID()
        let initialPolicy = TranslationPolicySnapshot(from: settings.translation)
        activeTranslationRequestID = requestID
        activeTranslationHoverSessionID = nil
        activeTranslationTask?.cancel()

        translationPopup.showLoading(
            near: anchor,
            sourcePreview: "…",
            language: settings.language,
            requestID: requestID,
            hoverSessionID: nil
        )

        activeTranslationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ocr = try await VisionOCREngine.shared.recognize(image: image, settings: self.settings.ocr)
                guard !Task.isCancelled,
                      self.activeTranslationRequestID == requestID,
                      self.settings.enableTranslationModule,
                      TranslationPolicySnapshot(from: self.settings.translation) == initialPolicy else {
                    self.translationPopup.dismissIfMatchingRequestID(requestID)
                    return
                }
                let text = ocr.formattedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    self.translationPopup.dismissIfMatchingRequestID(requestID)
                    self.toastController.showMessage(L10n.tr("ocr.no_text", language: self.settings.language))
                    return
                }
                await self.executeTranslation(text, near: anchor, requestID: requestID, expectedPolicy: initialPolicy, hoverSessionID: nil)
            } catch is CancellationError {
                return
            } catch {
                guard self.activeTranslationRequestID == requestID else { return }
                self.translationPopup.dismissIfMatchingRequestID(requestID)
                self.toastController.showMessage(error.localizedDescription, isError: true)
            }
        }
    }

    public func startTextTranslation(_ text: String, near anchor: CGPoint, hoverSessionID: UUID? = nil) {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), isError: true)
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let requestID = UUID()
        let initialPolicy = TranslationPolicySnapshot(from: settings.translation)
        activeTranslationRequestID = requestID
        activeTranslationHoverSessionID = hoverSessionID
        activeTranslationTask?.cancel()

        activeTranslationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeTranslation(trimmed, near: anchor, requestID: requestID, expectedPolicy: initialPolicy, hoverSessionID: hoverSessionID)
        }
    }

    private func executeTranslation(
        _ trimmed: String,
        near anchor: CGPoint,
        requestID: UUID,
        expectedPolicy: TranslationPolicySnapshot,
        hoverSessionID: UUID?
    ) async {
        guard !Task.isCancelled,
              activeTranslationRequestID == requestID,
              settings.enableTranslationModule,
              TranslationPolicySnapshot(from: settings.translation) == expectedPolicy else {
            return
        }

        translationPopup.showLoading(
            near: anchor,
            sourcePreview: trimmed,
            language: settings.language,
            requestID: requestID,
            hoverSessionID: hoverSessionID
        )

        let result = await TranslationCoordinator.shared.translate(
            text: trimmed,
            settings: settings.translation,
            appLanguage: settings.language
        )

        guard !Task.isCancelled,
              activeTranslationRequestID == requestID,
              settings.enableTranslationModule,
              TranslationPolicySnapshot(from: settings.translation) == expectedPolicy else {
            return
        }

        translationPopup.present(
            result: result,
            near: anchor,
            language: settings.language,
            speechAccent: settings.translation.speechAccent,
            requestID: requestID,
            hoverSessionID: hoverSessionID
        )

        if result.isPersistableResult {
            appendHistory(HistoryRecord(
                kind: .translation,
                sourceText: result.sourceText,
                resultText: result.translatedText,
                sourceLanguage: result.sourceLanguageCode,
                targetLanguage: result.targetLanguageCode,
                origin: result.engineUsed
            ))
        }
    }

    private func handleOCROutput(_ output: OCROutput, origin: String) {
        guard !output.formattedText.isEmpty else {
            toastController.showMessage(L10n.tr("ocr.no_text", language: settings.language))
            return
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        let copiedOK = pb.setString(output.formattedText, forType: .string)

        if settings.ocr.playCaptureSound {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }

        appendHistory(HistoryRecord(
            kind: output.barcodes.isEmpty ? .ocr : .qrCode,
            sourceText: output.formattedText,
            origin: origin
        ))

        if !copiedOK {
            toastController.showMessage(L10n.tr("ocr.copy_failed", language: settings.language), isError: true)
        }

        switch settings.ocr.feedbackMode {
        case .silent:
            break
        case .toastPreview:
            toastController.show(
                output: output,
                language: settings.language,
                promptOpenQRLinks: settings.ocr.promptOpenQRLinks,
                enableTranslate: settings.enableTranslationModule,
                onEdit: { [weak self] in
                    self?.openOCREditor(for: output)
                },
                onTranslate: { [weak self] in
                    guard let self else { return }
                    self.startTextTranslation(output.formattedText, near: NSEvent.mouseLocation)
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
            promptOpenQRLinks: settings.ocr.promptOpenQRLinks,
            enableTranslate: settings.enableTranslationModule,
            language: settings.language
        ) { [weak self] editedText in
            self?.startTextTranslation(editedText, near: NSEvent.mouseLocation)
        }
    }

    // MARK: - History & Vocabulary (Read-Only Safe When Settings Corrupted + Periodic Pruning)

    private func schedulePeriodicHistoryPruning() {
        historyPruneTimer?.invalidate()
        historyPruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pruneAndPersistHistoryNow()
            }
        }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pruneAndPersistHistoryNow()
                }
            }
        }
    }

    public func appendHistory(_ record: HistoryRecord) {
        guard settings.saveHistory else { return }
        // Never overwrite corrupted history OR prune healthy history while settings.json is corrupted!
        guard !hasUnrecoveredCorruptedHistory, !hasUnrecoveredCorruptedSettings else { return }

        var updated = [record] + history
        let pruned = configStore.pruneHistory(updated, retentionDays: settings.historyRetentionDays)
        updated = pruned.kept
        do {
            try configStore.saveHistory(updated)
            history = updated
            onMenuRefreshNeeded?()
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
        }
    }

    public func pruneAndPersistHistoryNow() {
        // CRITICAL (P1-4): Pause automatic pruning while settings retention policy is unknown!
        guard !hasUnrecoveredCorruptedHistory, !hasUnrecoveredCorruptedSettings else { return }
        switch configStore.loadAndPruneHistoryResult(retentionDays: settings.historyRetentionDays) {
        case .loaded(let records, let removedCount, let persistError):
            history = records
            if removedCount > 0 {
                onMenuRefreshNeeded?()
            }
            if let err = persistError {
                toastController.showMessage(
                    L10n.tr("common.save_failed", language: settings.language, err),
                    isError: true
                )
            }
        case .notFound:
            break
        case .corrupted(let backupURL, _):
            hasUnrecoveredCorruptedHistory = true
            corruptedHistoryBackupURL = backupURL
            toastController.showMessage(L10n.tr("backup.history_corrupted", language: settings.language), isError: true)
        }
    }

    public func clearHistory() {
        do {
            try configStore.saveHistory([])
            history.removeAll()
            hasUnrecoveredCorruptedHistory = false
            corruptedHistoryBackupURL = nil
            onMenuRefreshNeeded?()
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
        }
    }

    public func removeHistoryItem(_ id: UUID) {
        guard !hasUnrecoveredCorruptedHistory else { return }
        let next = history.filter { $0.id != id }
        do {
            try configStore.saveHistory(next)
            history = next
            onMenuRefreshNeeded?()
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
        }
    }

    public func toggleVocabulary(from result: TranslationResult) -> Bool {
        guard result.isPersistableResult else { return false }
        let key = result.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var next = vocabulary
        let savedNow: Bool
        if let idx = next.firstIndex(where: { $0.word.lowercased() == key }) {
            next.remove(at: idx)
            savedNow = false
        } else {
            let entry = VocabularyEntry(
                word: result.sourceText,
                phonetic: result.dictionaryEntry?.phonetic,
                translation: result.translatedText,
                definitionSummary: result.dictionaryEntry?.compactSummary ?? "",
                sourceLanguage: result.sourceLanguageCode
            )
            next.insert(entry, at: 0)
            savedNow = true
        }
        do {
            try configStore.saveVocabulary(next)
            vocabulary = next
            return savedNow
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
            return !savedNow
        }
    }

    public func removeVocabulary(_ id: UUID) {
        let next = vocabulary.filter { $0.id != id }
        do {
            try configStore.saveVocabulary(next)
            vocabulary = next
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
        }
    }

    public func exportVocabulary(format: VocabularyExportFormat) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Oclix-Vocabulary.\(format.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            let content = VocabularyExporter.export(vocabulary, format: format)
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                toastController.showMessage(L10n.tr("vocab.exported", language: settings.language))
            } catch {
                toastController.showMessage(
                    L10n.tr("vocab.export_failed", language: settings.language, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    // MARK: - Backup JSON (Strict Schema + Full Destination Summary + Raw-Byte Transactional Apply)

    public func exportSettingsBackup() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Oclix-Backup.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try configStore.exportBackupData(settings: settings, vocabulary: vocabulary)
                try data.write(to: url, options: .atomic)
                toastController.showMessage(L10n.tr("backup.exported", language: settings.language))
            } catch {
                toastController.showMessage(
                    L10n.tr("backup.export_failed", language: settings.language, error.localizedDescription),
                    isError: true
                )
            }
        }
    }

    public func importSettingsBackup() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Data(contentsOf: url)
            let result = try configStore.importBackupData(data, sanitizeHighRiskActions: true)

            let allAppsList = result.settings.rightClick.externalApps
                .map { "\($0.name) (\($0.appPath))" }
                .joined(separator: "\n")
            let appsPreview = allAppsList.isEmpty ? "-" : allAppsList

            let willPruneCount = configStore.pruneHistory(history, retentionDays: result.settings.historyRetentionDays).removedCount
            let historyWarningSuffix = willPruneCount > 0
                ? "\n\n" + L10n.tr("backup.import_history_prune_warning", language: settings.language, result.settings.historyRetentionDays, willPruneCount)
                : ""

            let confirm = NSAlert()
            confirm.alertStyle = .informational
            confirm.messageText = L10n.tr("backup.import_confirm.title", language: settings.language)
            let vocabCount = result.vocabulary?.count ?? 0
            confirm.informativeText = L10n.tr(
                "backup.import_confirm.message",
                language: settings.language,
                result.settings.rightClick.externalApps.count,
                result.settings.rightClick.customShellActions.count,
                vocabCount,
                result.settings.translation.onlineConfig.openAIEndpoint,
                L10n.tr("backup.import_reset_notice", language: settings.language)
            ) + historyWarningSuffix

            let builtInsByID = Dictionary(uniqueKeysWithValues: PresetCatalog.defaultFileTemplates.map { ($0.id, $0) })
            let customTemplatesSummary = result.settings.rightClick.fileTemplates
                .filter { tpl in
                    guard let canonical = builtInsByID[tpl.id] else { return true }
                    return tpl.customTemplatePath != nil
                        || tpl.fileExtension != canonical.fileExtension
                        || tpl.defaultContent != canonical.defaultContent
                }
                .map { "\($0.nameZh) (.\($0.fileExtension)) -> \($0.customTemplatePath ?? "inline(\($0.defaultContent.count) chars)")" }
                .joined(separator: "\n")

            // Provide scrollable full inspection of all imported external apps, quick folders & custom templates
            let detailsText = """
            Engine after safe import: \(result.settings.translation.engine.rawValue)
            History retention days: \(result.settings.historyRetentionDays) (will prune \(willPruneCount) existing record(s))
            OpenAI Endpoint: \(result.settings.translation.onlineConfig.openAIEndpoint)
            External Apps (\(result.settings.rightClick.externalApps.count), disabled pending review):
            \(appsPreview)
            Quick Folders (\(result.settings.rightClick.quickFolders.count), disabled pending review):
            \(result.settings.rightClick.quickFolders.map(\.path).joined(separator: "\n"))
            Custom Templates (disabled pending review):
            \(customTemplatesSummary.isEmpty ? "-" : customTemplatesSummary)
            """
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 145))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 145))
            tv.isEditable = false
            tv.isSelectable = true
            tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            tv.string = detailsText
            scroll.documentView = tv
            confirm.accessoryView = scroll

            confirm.addButton(withTitle: L10n.tr("common.ok", language: settings.language))
            confirm.addButton(withTitle: L10n.tr("common.cancel", language: settings.language))
            guard confirm.runModal() == .alertFirstButtonReturn else { return }

            if willPruneCount > 0 {
                _ = try configStore.savePrePruneHistoryBackup()
            }

            var importedSettings = result.settings
            importedSettings.launchAtLogin = LaunchAtLoginManager.isEnabled

            try configStore.applyImportedBackupTransaction(
                settings: importedSettings,
                vocabulary: result.vocabulary
            )

            // Cancel any in-flight OCR or online translation tasks before switching policy/settings
            cancelActiveOCR()
            cancelActiveTranslation(dismissCard: true)

            settings = importedSettings
            if let newVocab = result.vocabulary {
                vocabulary = newVocab
            }
            hasUnrecoveredCorruptedSettings = false
            corruptedConfigBackupURL = nil
            legacyMigrationWarning = nil

            applyDockAndAppearance()
            registerShortcuts()
            hoverMonitor.update(from: settings)
            pruneAndPersistHistoryNow()
            pingFinderSnapshotChanged()
            onMenuRefreshNeeded?()
            toastController.showMessage(L10n.tr("backup.imported", language: settings.language))
        } catch {
            toastController.showMessage(
                L10n.tr("backup.import_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
        }
    }

    public func resetFactoryDefaults() {
        var fresh = OclixSettings()
        fresh.rightClick.externalApps = AppScanner.scanInstalledPresets()
        fresh.rightClick.hasScannedInitialApps = true
        fresh.hasCompletedOnboarding = true

        // Require safety backup (if recovering corrupted config) AND saving fresh settings to BOTH succeed
        // BEFORE clearing `hasUnrecoveredCorruptedSettings` or pruning history!
        do {
            if hasUnrecoveredCorruptedSettings {
                _ = try configStore.savePreImportSafetyCopy(includeVocabulary: false)
            }
            let willPruneCount = configStore.pruneHistory(history, retentionDays: fresh.historyRetentionDays).removedCount
            if willPruneCount > 0 {
                _ = try configStore.savePrePruneHistoryBackup()
            }
            try configStore.saveSettings(fresh)
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                isError: true
            )
            return
        }

        if case .failure(let err) = LaunchAtLoginManager.setEnabled(false) {
            toastController.showMessage(
                L10n.tr("general.launch_at_login.failed", language: settings.language, err.localizedDescription),
                isError: true
            )
        }
        fresh.launchAtLogin = LaunchAtLoginManager.isEnabled

        cancelActiveOCR()
        cancelActiveTranslation(dismissCard: true)

        settings = fresh
        hasUnrecoveredCorruptedSettings = false
        corruptedConfigBackupURL = nil
        legacyMigrationWarning = nil
        applyDockAndAppearance()
        registerShortcuts()
        hoverMonitor.update(from: settings)
        saveAndSyncSettings(pingFinder: true)
        pruneAndPersistHistoryNow()
        onMenuRefreshNeeded?()
    }

    // MARK: - URL Scheme Automation (Respects Module Switches & External Sensitivity Policy)

    public func handleURL(_ url: URL) {
        guard let cmd = URLSchemeHandler.parse(url) else { return }

        if cmd.isSensitiveExternalAction && !settings.allowExternalSensitiveURLActions {
            onOpenSettingsTab?(.general)
            toastController.showMessage(L10n.tr("general.external_automation", language: settings.language), isError: true)
            return
        }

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
            startTextTranslation(text, near: NSEvent.mouseLocation)
        case .toggleHover:
            guard settings.enableTranslationModule else { return }
            updateSettings { $0.translation.hoverEnabled.toggle() }
        case .openSettings:
            onOpenSettingsTab?(.general)
        case .openHistory:
            onOpenDashboardTab?(.history)
        case .openPermissions:
            onOpenDashboardTab?(.permissions)
        case .checkUpdate:
            onOpenSettingsTab?(.backup)
            Task { @MainActor in
                await UpdateManager.shared.checkForUpdates(userInitiated: true)
            }
        }
    }

    // MARK: - Internal Wiring & Mutually Authenticated IPC Server (Atomic Main-Thread Claim)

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
                guard self.settings.enableTranslationModule else { return }
                self.updateSettings { $0.translation.hoverEnabled.toggle() }
            }
        }

        hoverMonitor.onHoverLookupText = { [weak self] text, point, hoverSessionID in
            self?.startTextTranslation(text, near: point, hoverSessionID: hoverSessionID)
        }
        hoverMonitor.onHoverDismissRequested = { [weak self] hoverSessionID in
            guard let self else { return }
            if self.activeTranslationHoverSessionID == hoverSessionID {
                self.cancelActiveTranslation(dismissCard: false)
            }
            self.translationPopup.dismissIfOwnedByHoverSession(hoverSessionID)
        }
        hoverMonitor.isPointInsideActivePopup = { [weak self] point in
            self?.translationPopup.containsScreenPoint(point) ?? false
        }

        translationPopup.onDoubleClickWord = { [weak self] word, point in
            self?.startTextTranslation(word, near: point, hoverSessionID: nil)
        }
        translationPopup.onToggleVocabulary = { [weak self] result in
            self?.toggleVocabulary(from: result) ?? false
        }
        translationPopup.isWordSaved = { [weak self] word in
            let lower = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return self?.vocabulary.contains(where: { $0.word.lowercased() == lower }) ?? false
        }
        translationPopup.onRetryAfterLanguagePackDownload = { [weak self] text, anchor, originalRequestID in
            guard let self,
                  self.activeTranslationRequestID == originalRequestID,
                  self.settings.enableTranslationModule,
                  self.settings.translation.engine == .appleOffline else {
                return
            }
            self.startTextTranslation(text, near: anchor, hoverSessionID: nil)
        }
        translationPopup.onActiveDismissed = { [weak self] dismissedID in
            guard let self else { return }
            if dismissedID == nil || dismissedID == self.activeTranslationRequestID {
                self.cancelActiveTranslation(dismissCard: false)
            }
        }

        finderExecutor.onOCRFileURLs = { [weak self] urls in
            self?.startFileOCR(fileURLs: urls)
        }
        finderExecutor.onTranslateFileURLs = { [weak self] urls in
            self?.startFileTranslation(fileURLs: urls)
        }
        finderExecutor.onOpenSettings = { [weak self] in
            self?.onOpenSettingsTab?(.rightClick)
        }
        finderExecutor.onToastMessage = { [weak self] msg in
            self?.toastController.showMessage(msg)
        }
    }

    private func startAuthenticatedIPCServer() {
        let box = snapshotBox
        let server = OclixIPCServer(
            snapshotProvider: {
                box.read()
            },
            actionHandler: { [weak self] req in
                guard let self else { return (false, "Host unavailable") }
                // Atomic claim guarantees that if the 2.5s timeout fires first, the queued MainActor closure
                // sees `.timedOut` and NEVER executes after returning "Host busy" (fixes P2-B4!).
                let claim = MainActorClaimBox()
                DispatchQueue.main.async { [weak self] in
                    guard claim.tryClaim() else { return }
                    MainActor.assumeIsolated {
                        let outcome: (Bool, String?)
                        if let self {
                            outcome = self.finderExecutor.execute(req, settings: self.settings)
                        } else {
                            outcome = (false, "Host unavailable")
                        }
                        claim.complete(with: outcome)
                    }
                }
                return claim.wait(timeoutSeconds: 2.2)
            },
            handoffHandler: { [weak self] rawURLs in
                guard let self else { return (false, "Host unavailable") }
                let parsed = rawURLs.compactMap { URL(string: $0) }
                let claim = MainActorClaimBox()
                DispatchQueue.main.async { [weak self] in
                    guard claim.tryClaim() else { return }
                    MainActor.assumeIsolated {
                        guard let self else {
                            claim.complete(with: (false, "Host unavailable"))
                            return
                        }
                        NSApp.activate(ignoringOtherApps: true)
                        self.onHandoffURLsReceived?(parsed)
                        claim.complete(with: (true, nil))
                    }
                }
                return claim.wait(timeoutSeconds: 2.2)
            }
        )
        let status = server.startWithStatus()
        ipcStartupStatus = status
        if status.isStarted {
            ipcServer = server
        }
    }

    private func saveImageWithPanel(_ image: CGImage) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Oclix-\(Int(Date().timeIntervalSince1970)).png"
        if panel.runModal() == .OK, let url = panel.url {
            let rep = NSBitmapImageRep(cgImage: image)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                toastController.showMessage(
                    L10n.tr("capture.save_failed", language: settings.language, "PNG encode failed"),
                    isError: true
                )
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                toastController.showMessage(L10n.tr("capture.saved", language: settings.language))
            } catch {
                toastController.showMessage(
                    L10n.tr("capture.save_failed", language: settings.language, error.localizedDescription),
                    isError: true
                )
            }
        }
    }
}

private final class LockedFinderSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: FinderMenuSnapshot

    init(initial: FinderMenuSnapshot) {
        self.value = initial
    }

    func read() -> FinderMenuSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func write(_ newValue: FinderMenuSnapshot) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

/// Atomic state machine preventing late MainActor execution after an IPC timeout returns "Host busy".
private final class MainActorClaimBox: @unchecked Sendable {
    private enum State {
        case pending
        case claimed
        case completed(accepted: Bool, reason: String?)
        case timedOut
    }

    private let lock = NSLock()
    private let sem = DispatchSemaphore(value: 0)
    private var state: State = .pending

    func tryClaim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .pending = state {
            state = .claimed
            return true
        }
        return false
    }

    func complete(with outcome: (accepted: Bool, reason: String?)) {
        lock.lock()
        state = .completed(accepted: outcome.accepted, reason: outcome.reason)
        lock.unlock()
        sem.signal()
    }

    func wait(timeoutSeconds: Double) -> (accepted: Bool, reason: String?) {
        if sem.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            lock.lock()
            switch state {
            case .pending:
                state = .timedOut
                lock.unlock()
                return (false, "Host busy")
            case .completed(let acc, let reason):
                lock.unlock()
                return (acc, reason)
            case .claimed:
                lock.unlock()
                // MainActor already claimed execution -> wait briefly (<= 3.0s total, strictly inside 5.0s client socket timeout)
                _ = sem.wait(timeout: .now() + 0.8)
                lock.lock()
                defer { lock.unlock() }
                if case .completed(let acc, let reason) = state {
                    return (acc, reason)
                }
                return (false, "Execution timed out")
            case .timedOut:
                lock.unlock()
                return (false, "Host busy")
            }
        }

        lock.lock()
        defer { lock.unlock() }
        if case .completed(let acc, let reason) = state {
            return (acc, reason)
        }
        return (false, "Host busy")
    }
}
