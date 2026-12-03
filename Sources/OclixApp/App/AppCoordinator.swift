import AppKit
import CoreFoundation
import Foundation
import ImageIO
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
    @Published public private(set) var isIPCDedupCorrupted = false
    @Published public private(set) var isScanningApps = false

    public var isEssentialServicesHealthy: Bool {
        if ipcStartupStatus.isStarted { return true }
        // Do NOT treat OS sun_path length overflow as an update failure (avoids false rollback loops
        // on machines with long home directories); UI still surfaces explicit diagnostics.
        if case .socketPathTooLong = ipcStartupStatus { return true }
        return !settings.enableRightClickModule
    }

    public var preferredTranslationCheckPair: (source: String, target: String) {
        if settings.translation.directionMode == .fixedPair {
            return (settings.translation.fixedSourceLanguage, settings.translation.fixedTargetLanguage)
        }
        return ("en", "zh-Hans")
    }

    public var onMenuRefreshNeeded: (() -> Void)?
    public var onOpenRoute: ((AppRoute) -> Void)?
    public var onHandoffURLsReceived: (([URL]) -> Void)?
    public var onActivateDashboardRequested: (() -> Void)?

    private var ipcServer: OclixIPCServer?
    private var ipcRestartAttempts = 0
    private var ipcRestartTask: Task<Void, Never>?
    private var ipcStableResetTask: Task<Void, Never>?
    private var didMigrateLegacyCredentials = false
    private var historyPruneTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var becomeActiveObserver: NSObjectProtocol?
    private let snapshotBox: LockedFinderSnapshotBox
    private let settingsPersister: DebouncedSettingsPersister
    private nonisolated static let finderPingQueue = DispatchQueue(label: "io.github.6667084.oclix.finder-ping", qos: .utility)
    private var isShuttingDown = false
    private var hasLoadedInitialData = false
    private var pendingEarlyHistory: [HistoryRecord] = []
    private var pendingHistoryRemovedIDs: Set<UUID> = []
    private var pendingHistoryClearedBeforeLoad = false
    private var pendingEarlyVocabAdds: [VocabularyEntry] = []
    private var pendingEarlyVocabRemovedKeys: Set<String> = []
    private var pendingEarlyVocabRemovedIDs: Set<UUID> = []

    // Unified request lifecycle & cancellation tokens for OCR & Translation
    private var activeOCRRequestID = UUID()
    private var activeOCRTask: Task<Void, Never>?
    private var activeTranslationRequestID = UUID()
    private var activeTranslationTask: Task<Void, Never>?
    private var activeTranslationHoverSessionID: UUID?

    private struct TranslationPolicySnapshot: Equatable {
        let engines: [TranslationEngineKind]
        let endpoint: String
        let deepLFree: Bool
        let proxySignature: String

        init(from settings: TranslationSettings) {
            self.engines = settings.effectiveEngines
            self.endpoint = settings.onlineConfig.openAIEndpoint
            self.deepLFree = settings.onlineConfig.deepLUseFreeAPI
            self.proxySignature = settings.onlineConfig.proxyCacheSignature
        }
    }

    private init() {
        let loadResult = configStore.loadSettingsResult()
        var loaded: OclixSettings
        switch loadResult {
        case .loaded(var s):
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

        loaded.launchAtLogin = LaunchAtLoginManager.isEnabled

        self.settings = loaded
        self.snapshotBox = LockedFinderSnapshotBox(initial: loaded.makeFinderSnapshot())
        self.settingsPersister = DebouncedSettingsPersister(store: configStore, debounceInterval: 0.06)

        wireCallbacks()
        startAuthenticatedIPCServer()
    }

    public func bootstrap(launchedPostUpdate: Bool = false) {
        isShuttingDown = false

        AtomicBundleUpdater.recoverInterruptedTransactionIfNeeded(
            launchedPostUpdate: launchedPostUpdate,
            isHealthy: isEssentialServicesHealthy,
            journalURL: configStore.updateTransactionURL,
            statusRecordURL: configStore.lastUpdateResultURL
        )

        applyDockAndAppearance()
        registerShortcuts()
        hoverMonitor.update(from: settings)
        schedulePeriodicHistoryPruning()
        installAppLifecycleObservers()

        if hasUnrecoveredCorruptedSettings {
            toastController.showMessage(
                L10n.tr("backup.config_corrupted", language: settings.language),
                style: .error
            )
        } else if let warning = legacyMigrationWarning {
            toastController.showMessage(
                L10n.tr("backup.legacy_key_warning", language: settings.language, warning),
                style: .error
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
                style: .error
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
                toastController.showMessage(msg, style: .error)
            } else if updateRecord.succeeded {
                if let extWarn = effectiveExtWarn, !extWarn.isEmpty {
                    toastController.showMessage(
                        L10n.tr("update.extension_warning", language: settings.language, extWarn),
                        style: .error
                    )
                } else if launchedPostUpdate {
                    toastController.showMessage(
                        L10n.tr("update.updated_toast", language: settings.language, OclixVersion.current),
                        style: .success
                    )
                }
            } else if !updateRecord.succeeded {
                toastController.showMessage(
                    L10n.tr("update.failed", language: settings.language, updateRecord.message),
                    style: .error
                )
            }
        } else if let extWarn = pendingExtWarning, !extWarn.isEmpty {
            toastController.showMessage(
                L10n.tr("update.extension_warning", language: settings.language, extWarn),
                style: .error
            )
        } else if launchedPostUpdate {
            toastController.showMessage(
                L10n.tr("update.updated_toast", language: settings.language, OclixVersion.current),
                style: .success
            )
        }

        UpdateManager.shared.networkProxyProvider = { [weak self] in
            self?.settings.networkProxy ?? NetworkProxyConfig()
        }
        UpdateManager.shared.onUpdateAvailabilityChanged = { [weak self] in
            self?.onMenuRefreshNeeded?()
        }
        UpdateManager.shared.scheduleStartupCheckIfEnabled(autoCheckEnabled: settings.autoCheckUpdates)

        // Defer disk-heavy history/vocabulary load, initial app scan, and permission probes off synchronous cold start
        loadInitialDataAsync()

        if !settings.rightClick.hasScannedInitialApps && !hasUnrecoveredCorruptedSettings {
            Task { @MainActor [weak self] in
                await self?.performInitialAppScanAsync()
            }
        }

        // Pre-warm ScreenCaptureKit shareable content cache so the very first capture hotkey opens instantly
        ScreenCaptureEngine.shared.warmUpIfPermitted()

        let pair = preferredTranslationCheckPair
        Task { @MainActor in
            await PermissionManager.shared.refreshAll(
                force: false,
                translationSource: pair.source,
                translationTarget: pair.target
            )
        }
    }

    private func loadInitialDataAsync() {
        let store = configStore
        let corruptedSettings = hasUnrecoveredCorruptedSettings
        let retentionDays = settings.historyRetentionDays

        Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> (HistoryLoadResult, [VocabularyEntry]) in
                let histResult: HistoryLoadResult = corruptedSettings
                    ? store.loadHistoryReadOnly()
                    : store.loadAndPruneHistoryResult(retentionDays: retentionDays)
                let vocab = store.loadVocabulary()
                return (histResult, vocab)
            }.value

            guard let self, !self.isShuttingDown else { return }
            self.hasLoadedInitialData = true

            // Merge early pre-load history mutations safely and persist so nothing is ever lost or overwritten
            let clearedBeforeLoad = self.pendingHistoryClearedBeforeLoad
            let earlyAdds = self.pendingEarlyHistory
            let earlyRemovals = self.pendingHistoryRemovedIDs
            self.pendingHistoryClearedBeforeLoad = false
            self.pendingEarlyHistory.removeAll()
            self.pendingHistoryRemovedIDs.removeAll()

            if clearedBeforeLoad {
                self.history = []
            } else {
                switch loaded.0 {
                case .loaded(let records, _, let persistError):
                    if earlyAdds.isEmpty && earlyRemovals.isEmpty {
                        self.history = records
                    } else {
                        let earlyIDs = Set(earlyAdds.map(\.id))
                        var merged = earlyAdds + records.filter { !earlyIDs.contains($0.id) && !earlyRemovals.contains($0.id) }
                        if !self.hasUnrecoveredCorruptedSettings {
                            merged = self.configStore.pruneHistory(merged, retentionDays: self.settings.historyRetentionDays).kept
                            try? self.configStore.saveHistory(merged)
                        }
                        self.history = merged
                    }
                    if let err = persistError {
                        self.toastController.showMessage(
                            L10n.tr("common.save_failed", language: self.settings.language, err),
                            style: .error
                        )
                    }
                case .notFound:
                    if !earlyAdds.isEmpty {
                        let kept = self.hasUnrecoveredCorruptedSettings
                            ? earlyAdds
                            : self.configStore.pruneHistory(earlyAdds, retentionDays: self.settings.historyRetentionDays).kept
                        if !self.hasUnrecoveredCorruptedSettings {
                            try? self.configStore.saveHistory(kept)
                        }
                        self.history = kept
                    } else {
                        self.history = []
                    }
                case .corrupted(let backupURL, _):
                    // Preserve read-only protection on corrupted history; drop unpersisted early orphan items
                    self.history = []
                    self.corruptedHistoryBackupURL = backupURL
                    self.hasUnrecoveredCorruptedHistory = true
                    self.toastController.showMessage(
                        L10n.tr("backup.history_corrupted", language: self.settings.language),
                        style: .error
                    )
                }
            }

            // Merge early pre-load vocabulary mutations onto disk vocabulary and persist ONLY when changed
            let vocabAdds = self.pendingEarlyVocabAdds
            let vocabRemovedKeys = self.pendingEarlyVocabRemovedKeys
            let vocabRemovedIDs = self.pendingEarlyVocabRemovedIDs
            self.pendingEarlyVocabAdds.removeAll()
            self.pendingEarlyVocabRemovedKeys.removeAll()
            self.pendingEarlyVocabRemovedIDs.removeAll()

            if vocabAdds.isEmpty && vocabRemovedKeys.isEmpty && vocabRemovedIDs.isEmpty {
                self.vocabulary = loaded.1
            } else {
                let addKeys = Set(vocabAdds.map { $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
                let filteredDisk = loaded.1.filter { entry in
                    let k = entry.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return !addKeys.contains(k) && !vocabRemovedKeys.contains(k) && !vocabRemovedIDs.contains(entry.id)
                }
                let mergedVocab = vocabAdds + filteredDisk
                self.vocabulary = mergedVocab
                try? self.configStore.saveVocabulary(mergedVocab)
            }
            self.onMenuRefreshNeeded?()
        }
    }

    private func performInitialAppScanAsync() async {
        guard !isScanningApps else { return }
        isScanningApps = true
        defer { isScanningApps = false }

        let currentApps = settings.rightClick.externalApps
        let scanned = await AppScanner.scanInstalledPresetsAsync(existing: currentApps)
        guard !isShuttingDown else { return }
        updateSettings { s in
            let existingIDs = Set(s.rightClick.externalApps.map(\.bundleIdentifier))
            let existingPaths = Set(s.rightClick.externalApps.map(\.appPath))
            let newlyFound = scanned.apps.filter {
                !existingIDs.contains($0.bundleIdentifier) && !existingPaths.contains($0.appPath)
            }
            if !newlyFound.isEmpty {
                s.rightClick.externalApps.append(contentsOf: newlyFound)
            }
            s.rightClick.hasScannedInitialApps = true
        }
    }

    public func shutdown() {
        isShuttingDown = true
        flushPendingSettingsSave()
        ipcRestartTask?.cancel()
        ipcRestartTask = nil
        ipcStableResetTask?.cancel()
        ipcStableResetTask = nil
        historyPruneTimer?.invalidate()
        historyPruneTimer = nil
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        if let obs = becomeActiveObserver {
            NotificationCenter.default.removeObserver(obs)
            becomeActiveObserver = nil
        }
        activeTranslationTask?.cancel()
        activeOCRTask?.cancel()
        hoverMonitor.stopMonitoring()
        captureController.dismiss(restorePreviousApp: false)
        toastController.dismiss()
        ocrEditorController.close()
        translationPopup.dismissAll()
        pinController.closeAll()
        GlobalShortcutManager.shared.shutdown()
        AppleTranslationBridge.shared.shutdown()
        ipcServer?.stop()
        ipcServer = nil
    }

    // MARK: - Settings Persistence & Diff-Based Subsystem Sync

    public func updateSettings(_ mutate: (inout OclixSettings) -> Void) {
        let previous = settings
        mutate(&settings)
        if previous.networkProxy != settings.networkProxy {
            settings.syncNetworkProxyToTranslation()
        } else if previous.translation.onlineConfig.proxyMode != settings.translation.onlineConfig.proxyMode
            || previous.translation.onlineConfig.customProxyURL != settings.translation.onlineConfig.customProxyURL {
            settings.networkProxy = NetworkProxyConfig(
                mode: settings.translation.onlineConfig.proxyMode,
                customProxyURL: settings.translation.onlineConfig.customProxyURL
            )
        }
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
            || previous.translation.effectiveEngines != current.translation.effectiveEngines
            || previous.translation.hoverEnabled != current.translation.hoverEnabled
            || previous.translation.hoverTriggerKey != current.translation.hoverTriggerKey
            || previous.translation.hoverTriggerMode != current.translation.hoverTriggerMode
            || previous.translation.hoverDismissDelaySeconds != current.translation.hoverDismissDelaySeconds
            || previous.translation.captureTranslateDoubleTapKey != current.translation.captureTranslateDoubleTapKey
            || previous.translation.selectionTranslateEnabled != current.translation.selectionTranslateEnabled
            || previous.ocr.preferredLanguages != current.ocr.preferredLanguages
        if hoverAffected {
            hoverMonitor.update(from: current)
        }

        if previous.enableOCRModule && !current.enableOCRModule {
            cancelActiveOCR()
        }

        let proxyChanged = previous.networkProxy.cacheSignature != current.networkProxy.cacheSignature
            || previous.translation.onlineConfig.proxyCacheSignature != current.translation.onlineConfig.proxyCacheSignature
        if proxyChanged {
            OnlineTranslationProvider.invalidateProxySessions()
        }

        let translationConfigChanged = previous.language != current.language
            || previous.translation.effectiveEngines != current.translation.effectiveEngines
            || previous.translation.directionMode != current.translation.directionMode
            || previous.translation.fixedSourceLanguage != current.translation.fixedSourceLanguage
            || previous.translation.fixedTargetLanguage != current.translation.fixedTargetLanguage
            || previous.translation.onlineConfig != current.translation.onlineConfig
            || previous.translation.showDictionaryDefinitions != current.translation.showDictionaryDefinitions
        if translationConfigChanged {
            TranslationCoordinator.shared.clearCache()
        }

        let destinationChanged = previous.translation.effectiveEngines != current.translation.effectiveEngines
            || previous.translation.onlineConfig.openAIEndpoint != current.translation.onlineConfig.openAIEndpoint
            || previous.translation.onlineConfig.deepLUseFreeAPI != current.translation.onlineConfig.deepLUseFreeAPI
            || proxyChanged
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
            || previous.translation.captureTranslateDoubleTapKey != current.translation.captureTranslateDoubleTapKey
        if menuAffected {
            onMenuRefreshNeeded?()
        }
    }

    @discardableResult
    public func saveAndSyncSettings(pingFinder: Bool = true) -> Bool {
        updateLatestFinderSnapshot(settings.makeFinderSnapshot())
        if hasUnrecoveredCorruptedSettings || legacyMigrationWarning != nil {
            if pingFinder {
                pingFinderSnapshotChanged()
            }
            return false
        }
        scheduleSettingsPersistence(settings)
        if pingFinder {
            pingFinderSnapshotChanged()
        }
        return true
    }

    private func scheduleSettingsPersistence(_ snapshot: OclixSettings) {
        let lang = snapshot.language
        settingsPersister.schedule(snapshot) { [weak self] errDesc in
            Task { @MainActor [weak self] in
                self?.toastController.showMessage(
                    L10n.tr("common.save_failed", language: lang, errDesc),
                    style: .error
                )
            }
        }
    }

    public func flushPendingSettingsSave() {
        let canPersist = !hasUnrecoveredCorruptedSettings && legacyMigrationWarning == nil
        settingsPersister.flush(allowPersist: canPersist)
    }

    public func addAuthorizedFolders(_ entries: [AuthorizedFolderEntry]) {
        guard !entries.isEmpty else { return }
        updateSettings { s in
            for entry in entries {
                if let existingIdx = s.authorizedFolders.firstIndex(where: { $0.path == entry.path }) {
                    s.authorizedFolders[existingIdx] = entry
                } else {
                    s.authorizedFolders.append(entry)
                }
            }
        }
    }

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
                style: .error
            )
        }
    }

    public func pingFinderSnapshotChanged(showFeedback: Bool = false) {
        updateLatestFinderSnapshot(settings.makeFinderSnapshot())
        Self.postFinderSnapshotPingOffMain()
        if showFeedback {
            toastController.showMessage(L10n.tr("rc.synced_toast", language: settings.language), style: .success)
        }
    }

    private nonisolated static func postFinderSnapshotPingOffMain() {
        finderPingQueue.async {
            DistributedNotificationCenter.default().postNotificationName(
                OclixIPC.snapshotChangedPingNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    private func updateLatestFinderSnapshot(_ snap: FinderMenuSnapshot) {
        snapshotBox.write(snap)
    }

    public func rescanInstalledApps() {
        Task { @MainActor [weak self] in
            await self?.rescanInstalledAppsAsync()
        }
    }

    public func rescanInstalledAppsAsync() async {
        guard !isScanningApps else { return }
        isScanningApps = true
        defer { isScanningApps = false }

        let existing = settings.rightClick.externalApps
        let outcome = await AppScanner.scanInstalledPresetsAsync(existing: existing)
        guard !isShuttingDown else { return }

        updateSettings { s in
            s.rightClick.externalApps = outcome.apps
            s.rightClick.hasScannedInitialApps = true
        }
        toastController.showMessage(
            L10n.tr("rc.scan_result", language: settings.language, outcome.addedCount),
            style: .info
        )
    }

    public func toggleHoverWithFeedback() {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), style: .error)
            return
        }
        let next = !settings.translation.hoverEnabled
        updateSettings { $0.translation.hoverEnabled = next }
        toastController.showMessage(
            L10n.tr(next ? "hover.toggled_on" : "hover.toggled_off", language: settings.language),
            style: .info,
            duration: 2.0
        )
    }

    public func retryStartIPCServer() {
        ipcRestartAttempts = 0
        ipcRestartTask?.cancel()
        ipcRestartTask = nil
        ipcServer?.stop()
        ipcServer = nil
        startAuthenticatedIPCServer()
        if ipcStartupStatus.isStarted {
            pingFinderSnapshotChanged()
            toastController.showMessage(L10n.tr("perm.ipc_restarted", language: settings.language), style: .success)
        }
    }

    public func resetCorruptedIPCDedupStore() {
        guard let server = ipcServer else { return }
        if server.resetCorruptedDedupStore() {
            isIPCDedupCorrupted = false
            toastController.showMessage(L10n.tr("perm.ipc_dedup_reset_ok", language: settings.language), style: .success)
        } else {
            toastController.showMessage(L10n.tr("common.save_failed", language: settings.language, "ipc-dedup.json"), style: .error)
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
            case .captureTranslate:
                if settings.enableTranslationModule { active[action] = combo }
            case .unifiedCapture:
                active[action] = combo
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
            toastController.showMessage(L10n.tr("ocr.module_disabled", language: settings.language), style: .error)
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
                toastController.showMessage(L10n.tr("ocr.module_disabled", language: settings.language), style: .error)
                return
            }
        case .directTranslate:
            guard settings.enableTranslationModule else {
                toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), style: .error)
                return
            }
        case .unifiedToolbar:
            // Screenshot mode is always available regardless of OCR/Translation module toggles
            break
        }

        guard ScreenCaptureEngine.shared.hasPermission() else {
            PermissionManager.shared.openScreenRecordingSettings()
            onOpenRoute?(.permissions)
            return
        }

        captureController.beginCapture(
            mode: mode,
            freezeScreen: settings.ocr.freezeScreenOnCapture,
            language: settings.language,
            enableOCR: settings.enableOCRModule,
            enableTranslate: settings.enableTranslationModule,
            autoSnapEnabled: settings.ocr.captureAutoSnapEnabled,
            snapHoverSeconds: settings.ocr.captureSnapHoverSeconds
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
                    onStatusMessage: { [weak self] msg, isError in
                        self?.toastController.showMessage(msg, style: isError ? .error : .success)
                    }
                )
            case .copyImage(let image, let logicalSize):
                let ns = NSImage(cgImage: image, size: logicalSize)
                let pb = NSPasteboard.general
                pb.clearContents()
                if pb.writeObjects([ns]) {
                    self.toastController.showMessage(L10n.tr("capture.copied", language: self.settings.language), style: .success)
                } else {
                    self.toastController.showMessage(L10n.tr("capture.copy_failed", language: self.settings.language), style: .error)
                }
            case .saveImage(let image):
                self.saveImageWithPanel(image)
            case .scrollCaptureFinished(let image, let rect):
                let scale = NSScreen.screens.first(where: { $0.frame.intersects(rect) })?.backingScaleFactor ?? 2.0
                let logicalSize = CGSize(
                    width: max(1, CGFloat(image.width) / max(1.0, scale)),
                    height: max(1, CGFloat(image.height) / max(1.0, scale))
                )
                let ns = NSImage(cgImage: image, size: logicalSize)
                let pb = NSPasteboard.general
                pb.clearContents()
                _ = pb.writeObjects([ns])

                // Fit tall stitched image comfortably into visible screen height while preserving full-res CGImage for copy/save/OCR
                let visibleH = (NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main)?.visibleFrame.height ?? 800
                let maxDisplayH = max(240, visibleH * 0.78)
                let aspect = logicalSize.width / max(1, logicalSize.height)
                let dispH = min(logicalSize.height, maxDisplayH)
                let dispW = max(120, dispH * aspect)
                let pinRect = CGRect(
                    x: rect.midX - dispW / 2,
                    y: max(60, rect.midY - dispH / 2),
                    width: dispW,
                    height: dispH
                )
                self.pinController.pin(
                    image: image,
                    initialRect: pinRect,
                    language: self.settings.language,
                    onOCR: { [weak self] img in
                        guard let self else { return }
                        self.startOCRTask { reqID in await self.performOCR(image: img, origin: "scroll-capture", requestID: reqID) }
                    },
                    onTranslate: { [weak self] img, winRect in
                        self?.startVisualTranslation(image: img, anchor: CGPoint(x: winRect.midX, y: winRect.midY))
                    },
                    onStatusMessage: { [weak self] msg, isError in
                        self?.toastController.showMessage(msg, style: isError ? .error : .success)
                    }
                )
                self.toastController.showMessage(L10n.tr("capture.scroll.done_copied", language: self.settings.language), style: .success)
            case .failed(let message):
                self.toastController.showMessage(message, style: .error)
            case .cancelled:
                break
            }
        }
    }

    public func triggerClipboardOCR() {
        guard settings.enableOCRModule else {
            toastController.showMessage(L10n.tr("ocr.module_disabled", language: settings.language), style: .error)
            return
        }

        let pb = NSPasteboard.general
        let availableTypes = Set(pb.types ?? [])

        // 1. Check copied file URLs FIRST (only when file URLs are actually advertised on pasteboard).
        //    When copying a file in Finder (⌘C), macOS also writes the file's icon thumbnail as `.tiff`
        //    onto the pasteboard. Reading file URLs first ensures we OCR the real image file and NEVER
        //    the Finder icon thumbnail or a non-image document.
        if availableTypes.contains(.fileURL),
           let fileURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            let imageFiles = fileURLs.filter { url in
                guard VisionOCREngine.supportedImageExtensions.contains(url.pathExtension.lowercased()) else {
                    return false
                }
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
            if !imageFiles.isEmpty {
                startFileOCR(fileURLs: imageFiles)
                return
            }
            // Clipboard contains only non-image files (e.g. document, archive, folder): do NOT fall back to icon TIFF!
            toastController.showMessage(L10n.tr("ocr.clipboard_no_image", language: settings.language), style: .info)
            return
        }

        // 2. Direct raster bitmap image on pasteboard (screenshots, browser/WeChat "Copy Image", etc.)
        if let cgImage = Self.decodeClipboardImage(from: pb, availableTypes: availableTypes) {
            startOCRTask { reqID in await self.performOCR(image: cgImage, origin: "clipboard", requestID: reqID) }
            return
        }

        toastController.showMessage(L10n.tr("ocr.clipboard_no_image", language: settings.language), style: .info)
    }

    private static func decodeClipboardImage(
        from pb: NSPasteboard,
        availableTypes: Set<NSPasteboard.PasteboardType>
    ) -> CGImage? {
        let imageTypes: [NSPasteboard.PasteboardType] = [
            .png,
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.heic"),
            NSPasteboard.PasteboardType("org.webmproject.webp"),
            .tiff,
            NSPasteboard.PasteboardType("com.compuserve.gif"),
            NSPasteboard.PasteboardType("com.microsoft.bmp")
        ]
        for type in imageTypes where availableTypes.contains(type) {
            guard let data = pb.data(forType: type), !data.isEmpty else { continue }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            // Explicitly reject PDF / PostScript payloads so non-raster documents are never rasterized as images
            if let uti = CGImageSourceGetType(source) as String? {
                let lower = uti.lowercased()
                if lower.contains("pdf") || lower.contains("postscript") {
                    continue
                }
            }
            if let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
               cg.width >= 3, cg.height >= 3 {
                return cg
            }
        }
        return nil
    }

    /// Authoritative async Accessibility selection translation (off main thread, zero synthetic Cmd+C).
    /// Falls back cleanly to interactive region translation when the focused app does not expose AX selection.
    public func triggerSelectionTranslate() {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), style: .error)
            return
        }
        guard settings.translation.selectionTranslateEnabled else {
            triggerCapture(mode: .directTranslate)
            return
        }

        let mouse = NSEvent.mouseLocation
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let axText = await HoverLookupMonitor.extractAXSelectedTextAsync(), !axText.isEmpty {
                self.startTextTranslation(axText, near: mouse, hoverSessionID: nil)
            } else {
                if !AXIsProcessTrusted() {
                    self.toastController.showMessage(
                        L10n.tr("hover.permission_ax", language: self.settings.language),
                        style: .info,
                        duration: 3.0
                    )
                }
                self.triggerCapture(mode: .directTranslate)
            }
        }
    }

    private func performOCR(image: CGImage, origin: String, requestID: UUID) async {
        guard settings.enableOCRModule, activeOCRRequestID == requestID else { return }
        do {
            let output = try await VisionOCREngine.shared.recognize(image: image, settings: settings.ocr)
            guard !Task.isCancelled, activeOCRRequestID == requestID, settings.enableOCRModule else { return }
            handleOCROutput(output, origin: origin, warningMessage: nil)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, activeOCRRequestID == requestID else { return }
            toastController.showMessage(error.localizedDescription, style: .error)
        }
    }

    private func performOCR(fileURLs: [URL], requestID: UUID) async {
        guard settings.enableOCRModule, activeOCRRequestID == requestID else { return }

        var combinedRaw: [String] = []
        var allLines: [OCRObservationLine] = []
        var allBarcodes: [OCRBarcodeResult] = []
        var failedFiles: [String] = []

        for url in fileURLs {
            if Task.isCancelled || activeOCRRequestID != requestID || !settings.enableOCRModule { return }
            do {
                let out = try await VisionOCREngine.shared.recognizeFile(
                    at: url,
                    settings: settings.ocr,
                    onProgress: nil
                )
                if !out.rawText.isEmpty { combinedRaw.append(out.rawText) }
                allLines.append(contentsOf: out.lines)
                allBarcodes.append(contentsOf: out.barcodes)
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

        var warningMessage: String? = nil
        if !failedFiles.isEmpty {
            warningMessage = L10n.tr(
                "ocr.partial_files_failed",
                language: settings.language,
                failedFiles.count,
                failedFiles.prefix(2).joined(separator: "; ")
            )
        }

        if formatted.isEmpty && warningMessage != nil {
            toastController.showMessage(warningMessage!, style: .error)
            return
        }

        let merged = OCROutput(
            rawText: raw,
            formattedText: formatted,
            lines: allLines,
            barcodes: allBarcodes,
            engineName: "Apple Vision"
        )
        handleOCROutput(merged, origin: "file", warningMessage: warningMessage)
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
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), style: .error)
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
            hoverSessionID: nil,
            isSingleWord: false
        )

        activeTranslationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var chunks: [String] = []
            var failedFiles: [String] = []

            for url in fileURLs {
                guard !Task.isCancelled, self.activeTranslationRequestID == requestID, self.settings.enableTranslationModule else {
                    return
                }
                do {
                    let out = try await VisionOCREngine.shared.recognizeFile(at: url, settings: self.settings.ocr)
                    if !out.formattedText.isEmpty {
                        chunks.append(out.formattedText)
                    }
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
                        style: .error
                    )
                } else {
                    self.toastController.showMessage(L10n.tr("ocr.no_text", language: self.settings.language), style: .info)
                }
                return
            }

            await self.executeTranslation(merged, near: anchor, requestID: requestID, expectedPolicy: initialPolicy, hoverSessionID: nil)

            if !failedFiles.isEmpty {
                self.toastController.showMessage(
                    L10n.tr("ocr.partial_files_failed", language: self.settings.language, failedFiles.count, failedFiles.prefix(2).joined(separator: "; ")),
                    style: .error
                )
            }
        }
    }

    public func startVisualTranslation(image: CGImage, anchor: CGPoint) {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), style: .error)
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
            hoverSessionID: nil,
            isSingleWord: false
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
                    self.toastController.showMessage(L10n.tr("ocr.no_text", language: self.settings.language), style: .info)
                    return
                }
                await self.executeTranslation(text, near: anchor, requestID: requestID, expectedPolicy: initialPolicy, hoverSessionID: nil)
            } catch is CancellationError {
                return
            } catch {
                guard self.activeTranslationRequestID == requestID else { return }
                self.translationPopup.dismissIfMatchingRequestID(requestID)
                self.toastController.showMessage(error.localizedDescription, style: .error)
            }
        }
    }

    public func startTextTranslation(
        _ text: String,
        near anchor: CGPoint,
        hoverSessionID: UUID? = nil,
        recordHistory: Bool = true
    ) {
        guard settings.enableTranslationModule else {
            toastController.showMessage(L10n.tr("trans.module_disabled", language: settings.language), style: .error)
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
            await self.executeTranslation(
                trimmed,
                near: anchor,
                requestID: requestID,
                expectedPolicy: initialPolicy,
                hoverSessionID: hoverSessionID,
                recordHistory: recordHistory
            )
        }
    }

    private func executeTranslation(
        _ trimmed: String,
        near anchor: CGPoint,
        requestID: UUID,
        expectedPolicy: TranslationPolicySnapshot,
        hoverSessionID: UUID?,
        recordHistory: Bool = true
    ) async {
        guard !Task.isCancelled,
              activeTranslationRequestID == requestID,
              settings.enableTranslationModule,
              TranslationPolicySnapshot(from: settings.translation) == expectedPolicy else {
            return
        }

        SpeechService.shared.stop()
        let singleWord = TextFormatting.isLikelySingleWord(trimmed)
        let hasCached = TranslationCoordinator.shared.cachedResult(for: trimmed, settings: settings.translation) != nil
        if !hasCached {
            translationPopup.showLoading(
                near: anchor,
                sourcePreview: trimmed,
                language: settings.language,
                requestID: requestID,
                hoverSessionID: hoverSessionID,
                isSingleWord: singleWord,
                engineCount: settings.translation.effectiveEngines.count
            )
        }

        let result = await TranslationCoordinator.shared.translate(
            text: trimmed,
            settings: settings.translation,
            appLanguage: settings.language,
            onPartialResult: { [weak self] partial in
                guard let self,
                      !Task.isCancelled,
                      self.activeTranslationRequestID == requestID,
                      self.settings.enableTranslationModule,
                      TranslationPolicySnapshot(from: self.settings.translation) == expectedPolicy else {
                    return
                }
                let stillLoadingAny = partial.engineOutputs.contains(where: \.isLoading)
                self.translationPopup.present(
                    result: partial,
                    near: anchor,
                    language: self.settings.language,
                    speechAccent: self.settings.translation.speechAccent,
                    requestID: requestID,
                    hoverSessionID: hoverSessionID,
                    isLoading: stillLoadingAny
                )
            }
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

        if recordHistory && result.isPersistableResult {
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

    private func handleOCROutput(_ output: OCROutput, origin: String, warningMessage: String?) {
        guard !output.formattedText.isEmpty else {
            toastController.showMessage(L10n.tr("ocr.no_text", language: settings.language), style: .info)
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

        switch settings.ocr.feedbackMode {
        case .silent:
            if !copiedOK {
                toastController.showMessage(L10n.tr("ocr.copy_failed", language: settings.language), style: .error)
            } else if let warn = warningMessage, !warn.isEmpty {
                toastController.showMessage(warn, style: .error)
            }
        case .toastPreview:
            toastController.show(
                output: output,
                language: settings.language,
                promptOpenQRLinks: settings.ocr.promptOpenQRLinks,
                enableTranslate: settings.enableTranslationModule,
                copiedSuccessfully: copiedOK,
                warningMessage: warningMessage,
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
            if !copiedOK {
                toastController.showMessage(L10n.tr("ocr.copy_failed", language: settings.language), style: .error)
            } else if let warn = warningMessage, !warn.isEmpty {
                toastController.showMessage(warn, style: .error)
            }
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
    }

    private func installAppLifecycleObservers() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.pruneAndPersistHistoryNow()
                    ScreenCaptureEngine.shared.warmUpIfPermitted()
                    let pair = self.preferredTranslationCheckPair
                    await PermissionManager.shared.refreshAll(
                        force: false,
                        translationSource: pair.source,
                        translationTarget: pair.target
                    )
                }
            }
        }
        if becomeActiveObserver == nil {
            becomeActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Avoid triggering background permission/XPC probes mid-capture when the overlay activates Oclix
                    guard !self.captureController.isCapturing else { return }
                    let pair = self.preferredTranslationCheckPair
                    await PermissionManager.shared.refreshAll(
                        force: false,
                        translationSource: pair.source,
                        translationTarget: pair.target
                    )
                    self.hoverMonitor.rebuildMonitorsIfIncomplete()
                }
            }
        }
    }

    public func appendHistory(_ record: HistoryRecord) {
        guard settings.saveHistory else { return }
        guard !hasUnrecoveredCorruptedHistory, !hasUnrecoveredCorruptedSettings else { return }

        if !hasLoadedInitialData {
            pendingEarlyHistory.insert(record, at: 0)
            history.insert(record, at: 0)
            onMenuRefreshNeeded?()
            return
        }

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
                style: .error
            )
        }
    }

    public func pruneAndPersistHistoryNow() {
        guard hasLoadedInitialData else { return }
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
                    style: .error
                )
            }
        case .notFound:
            break
        case .corrupted(let backupURL, _):
            hasUnrecoveredCorruptedHistory = true
            corruptedHistoryBackupURL = backupURL
            toastController.showMessage(L10n.tr("backup.history_corrupted", language: settings.language), style: .error)
        }
    }

    public func clearHistory() {
        do {
            try configStore.saveHistory([])
            if !hasLoadedInitialData {
                pendingHistoryClearedBeforeLoad = true
            }
            pendingEarlyHistory.removeAll()
            pendingHistoryRemovedIDs.removeAll()
            history.removeAll()
            hasUnrecoveredCorruptedHistory = false
            corruptedHistoryBackupURL = nil
            onMenuRefreshNeeded?()
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                style: .error
            )
        }
    }

    public func removeHistoryItem(_ id: UUID) {
        guard !hasUnrecoveredCorruptedHistory else { return }
        let next = history.filter { $0.id != id }
        if !hasLoadedInitialData {
            pendingEarlyHistory.removeAll { $0.id == id }
            pendingHistoryRemovedIDs.insert(id)
            history = next
            onMenuRefreshNeeded?()
            return
        }
        do {
            try configStore.saveHistory(next)
            history = next
            onMenuRefreshNeeded?()
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                style: .error
            )
        }
    }

    public func toggleVocabulary(from result: TranslationResult) -> Bool {
        guard result.isPersistableResult else { return false }
        let key = result.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var next = vocabulary
        let savedNow: Bool
        if let idx = next.firstIndex(where: { $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }) {
            next.remove(at: idx)
            savedNow = false
            if !hasLoadedInitialData {
                pendingEarlyVocabAdds.removeAll { $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
                pendingEarlyVocabRemovedKeys.insert(key)
                vocabulary = next
                return false
            }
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
            if !hasLoadedInitialData {
                pendingEarlyVocabRemovedKeys.remove(key)
                pendingEarlyVocabAdds.removeAll { $0.word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
                pendingEarlyVocabAdds.insert(entry, at: 0)
                vocabulary = next
                return true
            }
        }
        do {
            try configStore.saveVocabulary(next)
            vocabulary = next
            return savedNow
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                style: .error
            )
            return !savedNow
        }
    }

    public func removeVocabulary(_ id: UUID) {
        let next = vocabulary.filter { $0.id != id }
        if !hasLoadedInitialData {
            pendingEarlyVocabAdds.removeAll { $0.id == id }
            pendingEarlyVocabRemovedIDs.insert(id)
            vocabulary = next
            return
        }
        do {
            try configStore.saveVocabulary(next)
            vocabulary = next
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                style: .error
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
                toastController.showMessage(L10n.tr("vocab.exported", language: settings.language), style: .success)
            } catch {
                toastController.showMessage(
                    L10n.tr("vocab.export_failed", language: settings.language, error.localizedDescription),
                    style: .error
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
                toastController.showMessage(L10n.tr("backup.exported", language: settings.language), style: .success)
            } catch {
                toastController.showMessage(
                    L10n.tr("backup.export_failed", language: settings.language, error.localizedDescription),
                    style: .error
                )
            }
        }
    }

    @discardableResult
    public func importSettingsBackup() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }

        do {
            let data = try Data(contentsOf: url)
            let result = try configStore.importBackupData(data, sanitizeHighRiskActions: true)

            let allAppsList = result.settings.rightClick.externalApps
                .map { "\($0.name) (\($0.appPath))" }
                .joined(separator: "\n")
            let appsPreview = allAppsList.isEmpty ? "-" : allAppsList
            let shortAppsPreview: String = {
                let names = result.settings.rightClick.externalApps.prefix(4).map(\.name)
                if names.isEmpty { return "-" }
                let extra = result.settings.rightClick.externalApps.count - names.count
                return extra > 0 ? "\(names.joined(separator: ", ")) (+\(extra))" : names.joined(separator: ", ")
            }()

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
                shortAppsPreview
            ) + "\n\n" + L10n.tr("backup.import_reset_notice", language: settings.language) + historyWarningSuffix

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

            let detailsText = """
            Engines after safe import: \(result.settings.translation.effectiveEngines.map(\.rawValue).joined(separator: ", "))
            Proxy after safe import: \(result.settings.networkProxy.mode.rawValue)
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
            guard confirm.runModal() == .alertFirstButtonReturn else { return false }

            if willPruneCount > 0 {
                _ = try configStore.savePrePruneHistoryBackup()
            }

            var importedSettings = result.settings
            importedSettings.launchAtLogin = LaunchAtLoginManager.isEnabled

            try configStore.applyImportedBackupTransaction(
                settings: importedSettings,
                vocabulary: result.vocabulary
            )

            cancelActiveOCR()
            cancelActiveTranslation(dismissCard: true)
            OnlineTranslationProvider.invalidateProxySessions()
            TranslationCoordinator.shared.clearCache()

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
            toastController.showMessage(L10n.tr("backup.imported", language: settings.language), style: .success)
            return true
        } catch {
            toastController.showMessage(
                L10n.tr("backup.import_failed", language: settings.language, error.localizedDescription),
                style: .error
            )
            return false
        }
    }

    public func resetFactoryDefaults() {
        var fresh = OclixSettings()
        fresh.rightClick.externalApps = AppScanner.scanInstalledPresets()
        fresh.rightClick.hasScannedInitialApps = true
        fresh.hasCompletedOnboarding = true

        if case .failure(let err) = LaunchAtLoginManager.setEnabled(false) {
            toastController.showMessage(
                L10n.tr("general.launch_at_login.failed", language: settings.language, err.localizedDescription),
                style: .error
            )
        }
        fresh.launchAtLogin = LaunchAtLoginManager.isEnabled

        // Always save a pre-reset safety backup (even when healthy!) and persist settings ONCE before updating state.
        do {
            _ = try configStore.savePreImportSafetyCopy(includeVocabulary: false)
            let willPruneCount = configStore.pruneHistory(history, retentionDays: fresh.historyRetentionDays).removedCount
            if willPruneCount > 0 {
                _ = try configStore.savePrePruneHistoryBackup()
            }
            try configStore.saveSettings(fresh)
        } catch {
            toastController.showMessage(
                L10n.tr("common.save_failed", language: settings.language, error.localizedDescription),
                style: .error
            )
            return
        }

        cancelActiveOCR()
        cancelActiveTranslation(dismissCard: true)
        OnlineTranslationProvider.invalidateProxySessions()
        TranslationCoordinator.shared.clearCache()

        settings = fresh
        hasUnrecoveredCorruptedSettings = false
        corruptedConfigBackupURL = nil
        legacyMigrationWarning = nil
        PermissionManager.shared.launchAtLoginState = LaunchAtLoginManager.status
        applyDockAndAppearance()
        registerShortcuts()
        hoverMonitor.update(from: settings)
        pingFinderSnapshotChanged()
        pruneAndPersistHistoryNow()
        onMenuRefreshNeeded?()
        toastController.showMessage(L10n.tr("backup.reset_done", language: settings.language), style: .success)
    }

    // MARK: - URL Scheme Automation (Respects Module Switches & External Sensitivity Policy)

    public func handleURL(_ url: URL) {
        guard let cmd = URLSchemeHandler.parse(url) else { return }

        if cmd.isSensitiveExternalAction && !settings.allowExternalSensitiveURLActions {
            onOpenRoute?(.general)
            toastController.showMessage(
                L10n.tr("general.external_automation_blocked", language: settings.language),
                style: .error
            )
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
            toggleHoverWithFeedback()
        case .openDashboard:
            onOpenRoute?(.overview)
        case .openSettings:
            onOpenRoute?(.general)
        case .openRightClick:
            onOpenRoute?(.rightClick)
        case .openHistory:
            onOpenRoute?(.history)
        case .openVocabulary:
            onOpenRoute?(.vocabulary)
        case .openPermissions:
            onOpenRoute?(.permissions)
        case .checkUpdate:
            onOpenRoute?(.backup)
            Task { @MainActor in
                await UpdateManager.shared.checkForUpdates(userInitiated: true, language: settings.language)
            }
        }
    }

    // MARK: - Internal Wiring & Mutually Authenticated IPC Server (CommonModes Main-Thread Claim)

    private func wireCallbacks() {
        GlobalShortcutManager.shared.onActionTriggered = { [weak self] action in
            guard let self else { return }
            switch action {
            case .captureOCR: self.triggerCapture(mode: .directOCR)
            case .captureTranslate: self.triggerCapture(mode: .directTranslate)
            case .unifiedCapture: self.triggerCapture(mode: .unifiedToolbar)
            case .clipboardOCR:
                if self.captureController.isCapturing {
                    self.captureController.dismiss(restorePreviousApp: false)
                }
                self.triggerClipboardOCR()
            }
        }

        PermissionManager.shared.onAccessibilityBecameGranted = { [weak self] in
            self?.hoverMonitor.rebuildMonitorsIfIncomplete()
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
        hoverMonitor.onDoubleTapCaptureTranslate = { [weak self] in
            self?.triggerCapture(mode: .directTranslate)
        }
        hoverMonitor.shouldSuppressTriggers = { [weak self] in
            (self?.captureController.isCapturing ?? false) || GlobalShortcutManager.shared.isRecordingPaused
        }
        hoverMonitor.isPointInsideActivePopup = { [weak self] point in
            self?.translationPopup.containsScreenPoint(point) ?? false
        }
        hoverMonitor.onPermissionRequired = { [weak self] kind in
            guard let self else { return }
            let key = (kind == "screen_recording") ? "hover.permission_screen" : "hover.permission_ax"
            self.toastController.showMessage(L10n.tr(key, language: self.settings.language), style: .error)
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
                  self.settings.translation.usesAppleOffline else {
                return
            }
            self.startTextTranslation(text, near: anchor, hoverSessionID: nil)
        }
        translationPopup.onActiveDismissed = { [weak self] dismissedID in
            guard let self else { return }
            self.hoverMonitor.notifyPopupDismissedExternally()
            if dismissedID == nil || dismissedID == self.activeTranslationRequestID {
                self.cancelActiveTranslation(dismissCard: false)
            }
        }
        translationPopup.onActivePinned = { [weak self] in
            self?.hoverMonitor.notifyPopupDismissedExternally()
        }

        finderExecutor.onOCRFileURLs = { [weak self] urls in
            self?.startFileOCR(fileURLs: urls)
        }
        finderExecutor.onTranslateFileURLs = { [weak self] urls in
            self?.startFileTranslation(fileURLs: urls)
        }
        finderExecutor.onOpenSettings = { [weak self] in
            self?.onOpenRoute?(.rightClick)
        }
        finderExecutor.onAuthorizeFolder = { [weak self] entry in
            self?.addAuthorizedFolders([entry])
        }
        finderExecutor.onSwitchToFullDiskAccess = { [weak self] in
            guard let self else { return }
            self.updateSettings { $0.diskAccessMode = .fullDiskAccess }
            self.onOpenRoute?(.permissions)
            PermissionManager.shared.openFullDiskAccessSettings()
        }
        finderExecutor.onToastMessage = { [weak self] msg, isError in
            self?.toastController.showMessage(msg, style: isError ? .error : .success)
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
                let claim = MainActorClaimBox()
                Self.scheduleOnMainCommonModes {
                    guard claim.tryClaim() else { return }
                    MainActor.assumeIsolated { [weak self] in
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
                Self.scheduleOnMainCommonModes {
                    guard claim.tryClaim() else { return }
                    MainActor.assumeIsolated { [weak self] in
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
            },
            activateHandler: { [weak self] in
                guard let self else { return (false, "Host unavailable") }
                let claim = MainActorClaimBox()
                Self.scheduleOnMainCommonModes {
                    guard claim.tryClaim() else { return }
                    MainActor.assumeIsolated { [weak self] in
                        guard let self else {
                            claim.complete(with: (false, "Host unavailable"))
                            return
                        }
                        self.onActivateDashboardRequested?()
                        claim.complete(with: (true, nil))
                    }
                }
                return claim.wait(timeoutSeconds: 2.2)
            }
        )
        server.onServerStoppedUnexpectedly = { [weak self] reason in
            Task { @MainActor [weak self] in
                self?.handleUnexpectedIPCStop(reason: reason)
            }
        }
        let status = server.startWithStatus()
        ipcStartupStatus = status
        isIPCDedupCorrupted = server.isDedupStoreCorrupted
        if status.isStarted {
            ipcServer = server
            // Reset retry counter only after server remains stably alive for 5 seconds (prevents hot crash loops)
            ipcStableResetTask?.cancel()
            ipcStableResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled, self.ipcStartupStatus.isStarted else { return }
                self.ipcRestartAttempts = 0
            }
        }
    }

    private func handleUnexpectedIPCStop(reason: String) {
        guard !isShuttingDown else { return }
        ipcStableResetTask?.cancel()
        ipcStableResetTask = nil
        ipcStartupStatus = .bindFailed(reason)
        ipcServer = nil
        guard ipcRestartTask == nil, ipcRestartAttempts < 3 else { return }

        ipcRestartTask = Task { @MainActor [weak self] in
            defer { self?.ipcRestartTask = nil }
            while let self, !Task.isCancelled, !self.isShuttingDown, self.ipcRestartAttempts < 3 {
                self.ipcRestartAttempts += 1
                let delaySeconds = Double(self.ipcRestartAttempts) * 1.5
                try? await Task.sleep(for: .seconds(delaySeconds))
                guard !Task.isCancelled, !self.isShuttingDown else { return }
                self.startAuthenticatedIPCServer()
                if self.ipcStartupStatus.isStarted {
                    self.pingFinderSnapshotChanged()
                    return
                }
            }
        }
    }

    /// Runs a block on the main thread's RunLoop in `.commonModes` so even when an NSAlert or
    /// NSSavePanel/NSOpenPanel modal loop is open, Finder IPC requests are not starved into timeout.
    private nonisolated static func scheduleOnMainCommonModes(_ block: @escaping @Sendable () -> Void) {
        let rl = CFRunLoopGetMain()
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
            block()
        }
        CFRunLoopWakeUp(rl)
    }

    private func saveImageWithPanel(_ image: CGImage) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Oclix-\(Int(Date().timeIntervalSince1970)).png"
        if panel.runModal() == .OK, let url = panel.url {
            let lang = settings.language
            Task { @MainActor [weak self] in
                let saveError: String? = await Task.detached(priority: .userInitiated) {
                    let mutableData = NSMutableData()
                    guard let dest = CGImageDestinationCreateWithData(
                        mutableData,
                        UTType.png.identifier as CFString,
                        1,
                        nil
                    ) else {
                        return "PNG encoder initialization failed"
                    }
                    CGImageDestinationAddImage(dest, image, nil)
                    guard CGImageDestinationFinalize(dest) else {
                        return "PNG encode failed"
                    }
                    do {
                        try (mutableData as Data).write(to: url, options: .atomic)
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }.value
                guard let self else { return }
                if let errMsg = saveError {
                    self.toastController.showMessage(
                        L10n.tr("capture.save_failed", language: lang, errMsg),
                        style: .error
                    )
                } else {
                    self.toastController.showMessage(L10n.tr("capture.saved", language: lang), style: .success)
                }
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
