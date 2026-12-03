import Foundation

public struct OclixBackupPayload: Codable, Sendable {
    public var backupFormatVersion: Int
    public var exportedAt: Date
    public var appVersion: String
    public var settings: OclixSettings
    public var vocabulary: [VocabularyEntry]

    public init(
        backupFormatVersion: Int = 2,
        exportedAt: Date = Date(),
        appVersion: String = OclixVersion.current,
        settings: OclixSettings,
        vocabulary: [VocabularyEntry] = []
    ) {
        self.backupFormatVersion = backupFormatVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.settings = settings
        self.vocabulary = vocabulary
    }

    private enum CodingKeys: String, CodingKey {
        case backupFormatVersion, exportedAt, appVersion, settings, vocabulary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backupFormatVersion = try c.decodeIfPresent(Int.self, forKey: .backupFormatVersion) ?? 1
        exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        appVersion = try c.decode(String.self, forKey: .appVersion)
        settings = try c.decode(OclixSettings.self, forKey: .settings)
        vocabulary = try c.decode([VocabularyEntry].self, forKey: .vocabulary)
    }
}

public struct ImportedBackupResult: Sendable {
    public let settings: OclixSettings
    /// `nil` for settings-only JSON files (signals caller MUST NOT modify `vocabulary.json`).
    public let vocabulary: [VocabularyEntry]?
    public let isFullBackup: Bool
    public let importedOnlineEngineResetToOffline: Bool
}

public enum ConfigStoreError: LocalizedError, Sendable {
    case invalidBackupFormat
    case safetyBackupFailed(String)
    case transactionalImportFailed(writeError: String, rollbackError: String?)

    public var errorDescription: String? {
        switch self {
        case .invalidBackupFormat:
            return "File is not a valid Oclix backup or settings JSON."
        case .safetyBackupFailed(let reason):
            return "Failed to preserve current settings before import: \(reason)"
        case .transactionalImportFailed(let writeErr, let rbErr):
            if let rbErr {
                return "Import failed (\(writeErr)); rollback also reported error (\(rbErr)). Restore from safety backup copy."
            }
            return "Import failed (\(writeErr)); previous files were restored intact."
        }
    }
}

public enum SettingsLoadResult: Sendable {
    case loaded(OclixSettings)
    case notFound(OclixSettings)
    case corrupted(backupPath: URL?, reason: String, fallback: OclixSettings)

    public var settings: OclixSettings {
        switch self {
        case .loaded(let s), .notFound(let s), .corrupted(_, _, let s):
            return s
        }
    }
}

public enum HistoryLoadResult: Sendable {
    case loaded(records: [HistoryRecord], removedCount: Int, persistError: String?)
    case notFound
    case corrupted(backupPath: URL?, reason: String)

    public var records: [HistoryRecord] {
        switch self {
        case .loaded(let records, _, _): return records
        case .notFound, .corrupted: return []
        }
    }
}

/// Thread-safe persistence layer for Oclix settings, history, vocabulary, and transactional backup payloads.
public final class SharedConfigStore: @unchecked Sendable {
    private static let finderSnapshotDefaultsKey = "oclix.finder.snapshot.v2"
    private static let legacyUnsafeHTTPServerScript = "cd \"$OCLIX_DIR\" && python3 -m http.server 8000"
    private static let hardenedHTTPServerScript = "/usr/bin/python3 -I -m http.server 8000 --bind 127.0.0.1 --directory \"$OCLIX_DIR\""

    public let baseDirectory: URL
    private let fileManager: FileManager
    private let secretStore: any SecretStoring
    private let ioLock = NSLock()

    public init(
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default,
        secretStore: any SecretStoring = SystemKeychainSecretStore.shared
    ) {
        self.fileManager = fileManager
        self.secretStore = secretStore
        if let custom = baseDirectory {
            self.baseDirectory = custom
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("Oclix", isDirectory: true)
        }
        try? fileManager.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    public var settingsURL: URL { baseDirectory.appendingPathComponent("settings.json") }
    public var historyURL: URL { baseDirectory.appendingPathComponent("history.json") }
    public var vocabularyURL: URL { baseDirectory.appendingPathComponent("vocabulary.json") }
    public var lastUpdateResultURL: URL { baseDirectory.appendingPathComponent("last-update-result.json") }
    public var updateTransactionURL: URL { baseDirectory.appendingPathComponent("update-transaction.json") }
    public var pendingExtensionWarningURL: URL { baseDirectory.appendingPathComponent("pending-extension-warning.txt") }

    public func consumePendingExtensionWarning() -> String? {
        guard fileManager.fileExists(atPath: pendingExtensionWarningURL.path),
              let text = try? String(contentsOf: pendingExtensionWarningURL, encoding: .utf8) else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try? fileManager.removeItem(at: pendingExtensionWarningURL)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func savePrePruneHistoryBackup() throws -> URL? {
        guard fileManager.fileExists(atPath: historyURL.path) else { return nil }
        let stamp = Int(Date().timeIntervalSince1970)
        let tag = UUID().uuidString.prefix(8)
        let backupURL = baseDirectory.appendingPathComponent("history.pre-import.\(stamp)-\(tag).json")
        do {
            try fileManager.copyItem(at: historyURL, to: backupURL)
            return backupURL
        } catch {
            throw ConfigStoreError.safetyBackupFailed(error.localizedDescription)
        }
    }

    public func consumeLastUpdateResult() -> UpdateInstallRecord? {
        ioLock.lock()
        defer { ioLock.unlock() }
        guard fileManager.fileExists(atPath: lastUpdateResultURL.path) else {
            return nil
        }
        guard let data = try? Data(contentsOf: lastUpdateResultURL),
              let record = try? makeDecoder().decode(UpdateInstallRecord.self, from: data) else {
            // Quarantine corrupted result record so it does not persist indefinitely
            _ = preserveFileCopy(at: lastUpdateResultURL, prefix: "last-update-result.corrupted")
            try? fileManager.removeItem(at: lastUpdateResultURL)
            return nil
        }
        try? fileManager.removeItem(at: lastUpdateResultURL)
        return record
    }

    private func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    // MARK: - Settings (Pure Read-Only Load + Explicit One-Time Legacy Migration)

    /// Pure read-only load distinguishing missing file vs. unreadable/corrupted file.
    /// NEVER mutates Keychain or disk settings (safe for CLI `oclix doctor` and read-only callers).
    /// When corrupted, preserves the original file intact and creates a unique timestamp+UUID backup copy.
    public func loadSettingsResult() -> SettingsLoadResult {
        guard fileManager.fileExists(atPath: settingsURL.path) else {
            return .notFound(OclixSettings())
        }

        do {
            let data = try Data(contentsOf: settingsURL)
            // Validate required schema structure BEFORE decoding so truncated/empty `{}` files
            // are recognized as corrupted rather than silently filled with defaults!
            guard let rawObj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Self.isValidSettingsObject(rawObj) else {
                let backupURL = preserveFileCopy(at: settingsURL, prefix: "settings.corrupted")
                return .corrupted(
                    backupPath: backupURL,
                    reason: "Settings file is missing required schema fields or has unsupported version.",
                    fallback: OclixSettings()
                )
            }
            var decoded = try makeDecoder().decode(OclixSettings.self, from: data)
            hardenLegacyPresetScripts(&decoded)
            return .loaded(decoded)
        } catch {
            let backupURL = preserveFileCopy(at: settingsURL, prefix: "settings.corrupted")
            return .corrupted(
                backupPath: backupURL,
                reason: error.localizedDescription,
                fallback: OclixSettings()
            )
        }
    }

    public func loadSettings() -> OclixSettings {
        loadSettingsResult().settings
    }

    /// Explicit, idempotent migration for v1.0.0 plaintext keys into Keychain.
    /// - Always creates a verified pre-migration backup of `settings.json` first; aborts untouched if backup fails.
    /// - Checks `secretStore.loadStatus` first so an already-configured Keychain entry is NEVER overwritten!
    /// - Never binds a legacy OpenAI key to a non-default custom endpoint origin.
    public func migrateLegacyCredentialsIfNeeded(_ settings: inout OclixSettings) -> (migratedAny: Bool, warning: String?) {
        let legacyOpenAI = settings.translation.onlineConfig.legacyMigratedOpenAIKey
        let legacyDeepL = settings.translation.onlineConfig.legacyMigratedDeepLKey
        let hasLegacyOpenAI = (legacyOpenAI?.isEmpty == false)
        let hasLegacyDeepL = (legacyDeepL?.isEmpty == false)
        guard hasLegacyOpenAI || hasLegacyDeepL else { return (false, nil) }

        guard preserveFileCopy(at: settingsURL, prefix: "settings.legacy-migration") != nil else {
            return (false, "Could not create pre-migration backup of settings.json; legacy keys left untouched.")
        }

        var warnings: [String] = []
        var migratedAny = false

        if let openAIKey = legacyOpenAI, !openAIKey.isEmpty {
            let defaultOpenAIOrigin = "https://api.openai.com"
            let currentOrigin = KeychainSecretStore.validatedOrigin(forEndpoint: settings.translation.onlineConfig.openAIEndpoint)
            if currentOrigin == defaultOpenAIOrigin,
               let account = KeychainSecretStore.openAIAccount(forEndpoint: settings.translation.onlineConfig.openAIEndpoint) {
                switch secretStore.addSecretIfAbsent(openAIKey, account: account) {
                case .added:
                    settings.translation.onlineConfig.legacyMigratedOpenAIKey = nil
                    migratedAny = true
                case .alreadyExists:
                    if case .found(let existing) = secretStore.loadStatus(account: account), existing == openAIKey {
                        settings.translation.onlineConfig.legacyMigratedOpenAIKey = nil
                        migratedAny = true
                    } else {
                        warnings.append("Existing OpenAI Key in Keychain preserved; legacy key in settings.json skipped.")
                    }
                case .failed(let status):
                    warnings.append("Failed to migrate legacy OpenAI Key to Keychain (status \(status)); original settings kept.")
                }
            } else {
                warnings.append("Legacy OpenAI Key on custom/invalid endpoint requires manual re-entry in Settings (backup kept).")
            }
        }

        if let deepLKey = legacyDeepL, !deepLKey.isEmpty {
            let account = KeychainSecretStore.deepLAccount(useFreeAPI: settings.translation.onlineConfig.deepLUseFreeAPI)
            switch secretStore.addSecretIfAbsent(deepLKey, account: account) {
            case .added:
                settings.translation.onlineConfig.legacyMigratedDeepLKey = nil
                migratedAny = true
            case .alreadyExists:
                if case .found(let existing) = secretStore.loadStatus(account: account), existing == deepLKey {
                    settings.translation.onlineConfig.legacyMigratedDeepLKey = nil
                    migratedAny = true
                } else {
                    warnings.append("Existing DeepL Key in Keychain preserved; legacy key in settings.json skipped.")
                }
            case .failed(let status):
                warnings.append("Failed to migrate legacy DeepL Key to Keychain (status \(status)); original settings kept.")
            }
        }

        return (migratedAny, warnings.isEmpty ? nil : warnings.joined(separator: " "))
    }

    public func saveSettings(_ settings: OclixSettings) throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        try ensureDirectory()
        var toWrite = sanitizeForPersistence(settings)
        toWrite.version = OclixSettings.schemaVersion
        let data = try makeEncoder().encode(toWrite)
        try data.write(to: settingsURL, options: .atomic)
    }

    /// Saves a unique safety backup of existing `settings.json` (and `vocabulary.json` if requested).
    public func savePreImportSafetyCopy(includeVocabulary: Bool = false) throws -> URL? {
        var created: URL?
        let stamp = Int(Date().timeIntervalSince1970)
        let tag = UUID().uuidString.prefix(8)

        if fileManager.fileExists(atPath: settingsURL.path) {
            let copyURL = baseDirectory.appendingPathComponent("settings.pre-import.\(stamp)-\(tag).json")
            do {
                try fileManager.copyItem(at: settingsURL, to: copyURL)
                created = copyURL
            } catch {
                throw ConfigStoreError.safetyBackupFailed(error.localizedDescription)
            }
        }

        if includeVocabulary && fileManager.fileExists(atPath: vocabularyURL.path) {
            let vocabCopy = baseDirectory.appendingPathComponent("vocabulary.pre-import.\(stamp)-\(tag).json")
            do {
                try fileManager.copyItem(at: vocabularyURL, to: vocabCopy)
            } catch {
                throw ConfigStoreError.safetyBackupFailed(error.localizedDescription)
            }
        }
        return created
    }

    private func preserveFileCopy(at sourceURL: URL, prefix: String) -> URL? {
        guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }
        let stamp = Int(Date().timeIntervalSince1970)
        let tag = UUID().uuidString.prefix(8)
        let backupURL = baseDirectory.appendingPathComponent("\(prefix).\(stamp)-\(tag).json")
        do {
            try fileManager.copyItem(at: sourceURL, to: backupURL)
            pruneOldBackups(withPrefix: "\(prefix).", keepLatest: 5)
            return backupURL
        } catch {
            return nil
        }
    }

    private func pruneOldBackups(withPrefix prefix: String, keepLatest: Int) {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let matching = entries
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }
        if matching.count > keepLatest {
            for obsolete in matching.dropFirst(keepLatest) {
                try? fileManager.removeItem(at: obsolete)
            }
        }
    }

    private func sanitizeForPersistence(_ settings: OclixSettings) -> OclixSettings {
        var copy = settings
        copy.translation.onlineConfig.legacyMigratedOpenAIKey = nil
        copy.translation.onlineConfig.legacyMigratedDeepLKey = nil
        copy.translation.enabledEngines = copy.translation.effectiveEngines
        copy.translation.engine = copy.translation.enabledEngines.first ?? .appleOffline
        // Reject credential-bearing or malformed endpoints before encoding into settings.json or exported backups
        if KeychainSecretStore.validatedOrigin(forEndpoint: copy.translation.onlineConfig.openAIEndpoint) == nil {
            copy.translation.onlineConfig.openAIEndpoint = "https://api.openai.com/v1/chat/completions"
        }
        // Keep top-level networkProxy as single source of truth (legacy migration already happens in
        // `OclixSettings.init(from:)`), strip credential-bearing strings, and sync legacy translation fields.
        var sanitizedProxy = copy.networkProxy
        let rawProxy = sanitizedProxy.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawProxy.isEmpty && TranslationProxyEndpoint.parse(rawProxy) == nil {
            if rawProxy.contains("@") || rawProxy.contains("?") || rawProxy.contains("#") {
                sanitizedProxy.customProxyURL = ""
            }
        }
        copy.networkProxy = sanitizedProxy
        copy.syncNetworkProxyToTranslation()
        return copy
    }

    private func hardenLegacyPresetScripts(_ settings: inout OclixSettings) {
        for idx in settings.rightClick.customShellActions.indices {
            if settings.rightClick.customShellActions[idx].id == "sh-http-server",
               settings.rightClick.customShellActions[idx].script == Self.legacyUnsafeHTTPServerScript {
                settings.rightClick.customShellActions[idx].script = Self.hardenedHTTPServerScript
            }
        }
    }

    // MARK: - Extension-local Snapshot Cache

    public func loadCachedFinderSnapshot() -> FinderMenuSnapshot? {
        guard let cached = UserDefaults.standard.data(forKey: Self.finderSnapshotDefaultsKey),
              let snap = try? makeDecoder().decode(FinderMenuSnapshot.self, from: cached) else {
            return nil
        }
        return snap
    }

    public func cacheFinderSnapshotInDefaults(_ snapshot: FinderMenuSnapshot) {
        if let data = try? makeEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.finderSnapshotDefaultsKey)
        }
    }

    // MARK: - History (Read-Only Safe Mode + Disk-Backed Retention Pruning)

    public func pruneHistory(_ records: [HistoryRecord], retentionDays: Int, now: Date = Date()) -> (kept: [HistoryRecord], removedCount: Int) {
        let sorted = records.sorted { $0.createdAt > $1.createdAt }
        guard retentionDays > 0 else {
            let capped = Array(sorted.prefix(500))
            return (capped, max(0, sorted.count - capped.count))
        }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        let kept = Array(sorted.filter { $0.createdAt >= cutoff }.prefix(500))
        return (kept, max(0, sorted.count - kept.count))
    }

    /// Loads `history.json` strictly READ-ONLY without pruning or modifying disk (used when `settings.json`
    /// is corrupted so unknown retention policies NEVER delete healthy history records!).
    public func loadHistoryReadOnly() -> HistoryLoadResult {
        guard fileManager.fileExists(atPath: historyURL.path) else {
            return .notFound
        }
        do {
            let data = try Data(contentsOf: historyURL)
            let records = try makeDecoder().decode([HistoryRecord].self, from: data)
            let sorted = records.sorted { $0.createdAt > $1.createdAt }
            return .loaded(records: sorted, removedCount: 0, persistError: nil)
        } catch {
            let backup = preserveFileCopy(at: historyURL, prefix: "history.corrupted")
            return .corrupted(backupPath: backup, reason: error.localizedDescription)
        }
    }

    public func loadAndPruneHistoryResult(retentionDays: Int = 30, now: Date = Date()) -> HistoryLoadResult {
        guard fileManager.fileExists(atPath: historyURL.path) else {
            return .notFound
        }
        do {
            let data = try Data(contentsOf: historyURL)
            let records = try makeDecoder().decode([HistoryRecord].self, from: data)
            let result = pruneHistory(records, retentionDays: retentionDays, now: now)
            if result.removedCount > 0 {
                do {
                    try saveHistory(result.kept)
                } catch {
                    return .loaded(records: result.kept, removedCount: result.removedCount, persistError: error.localizedDescription)
                }
            }
            return .loaded(records: result.kept, removedCount: result.removedCount, persistError: nil)
        } catch {
            let backup = preserveFileCopy(at: historyURL, prefix: "history.corrupted")
            return .corrupted(backupPath: backup, reason: error.localizedDescription)
        }
    }

    public func loadHistory(retentionDays: Int = 30) -> [HistoryRecord] {
        loadAndPruneHistoryResult(retentionDays: retentionDays).records
    }

    public func saveHistory(_ records: [HistoryRecord]) throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        try ensureDirectory()
        let trimmed = Array(records.prefix(500))
        let data = try makeEncoder().encode(trimmed)
        try data.write(to: historyURL, options: .atomic)
    }

    // MARK: - Vocabulary

    public func loadVocabulary() -> [VocabularyEntry] {
        guard let data = try? Data(contentsOf: vocabularyURL),
              let items = try? makeDecoder().decode([VocabularyEntry].self, from: data) else {
            return []
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    public func saveVocabulary(_ items: [VocabularyEntry]) throws {
        ioLock.lock()
        defer { ioLock.unlock() }
        try ensureDirectory()
        let data = try makeEncoder().encode(items)
        try data.write(to: vocabularyURL, options: .atomic)
    }

    // MARK: - Backup Export / Strict Schema Import / Raw-Byte Transactional Apply

    public func exportBackupData(settings: OclixSettings, vocabulary: [VocabularyEntry]) throws -> Data {
        let cleanSettings = sanitizeForPersistence(settings)
        let payload = OclixBackupPayload(
            backupFormatVersion: 2,
            appVersion: OclixVersion.current,
            settings: cleanSettings,
            vocabulary: vocabulary
        )
        return try makeEncoder().encode(payload)
    }

    /// Strictly validates backup JSON schema (rejects arbitrary objects like `{}` or empty stub dicts),
    /// separates full backups from settings-only backups (so settings-only import NEVER rewrites vocabulary.json),
    /// and sanitizes high-risk actions, online engines, and untrusted destinations pending user review.
    public func importBackupData(_ data: Data, sanitizeHighRiskActions: Bool = true) throws -> ImportedBackupResult {
        guard let jsonObj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConfigStoreError.invalidBackupFormat
        }
        let dec = makeDecoder()
        var importedSettings: OclixSettings
        var importedVocab: [VocabularyEntry]?
        let isFullBackup: Bool

        if let settingsObj = jsonObj["settings"] as? [String: Any],
           jsonObj["exportedAt"] is String,
           jsonObj["appVersion"] is String,
           jsonObj["vocabulary"] is [Any],
           Self.isValidSettingsObject(settingsObj) {
            if let fmtVer = jsonObj["backupFormatVersion"] as? Int, !(1...2).contains(fmtVer) {
                throw ConfigStoreError.invalidBackupFormat
            }
            let full = try dec.decode(OclixBackupPayload.self, from: data)
            importedSettings = full.settings
            importedVocab = full.vocabulary
            isFullBackup = true
        } else if Self.isValidSettingsObject(jsonObj) {
            importedSettings = try dec.decode(OclixSettings.self, from: data)
            importedVocab = nil
            isFullBackup = false
        } else {
            throw ConfigStoreError.invalidBackupFormat
        }

        hardenLegacyPresetScripts(&importedSettings)
        importedSettings = sanitizeForPersistence(importedSettings)

        var resetOnlineEngine = false
        if sanitizeHighRiskActions {
            if importedSettings.translation.usesAnyOnlineEngine || importedSettings.translation.engine != .appleOffline {
                importedSettings.translation.engine = .appleOffline
                importedSettings.translation.enabledEngines = [.appleOffline]
                resetOnlineEngine = true
            }
            if importedSettings.networkProxy.mode == .custom || importedSettings.translation.onlineConfig.proxyMode == .custom {
                importedSettings.networkProxy.mode = .system
                importedSettings.translation.onlineConfig.proxyMode = .system
                resetOnlineEngine = true
            }
            // Always strip any imported customProxyURL even if proxyMode was .system/.direct, and reset custom mirror prefix
            importedSettings.networkProxy.customProxyURL = ""
            importedSettings.translation.onlineConfig.customProxyURL = ""
            importedSettings.updateMirrorPrefix = ""
            for idx in importedSettings.rightClick.customShellActions.indices {
                importedSettings.rightClick.customShellActions[idx].isEnabled = false
            }
            for idx in importedSettings.rightClick.externalApps.indices {
                importedSettings.rightClick.externalApps[idx].environmentVariables = [:]
                importedSettings.rightClick.externalApps[idx].arguments = ""
                importedSettings.rightClick.externalApps[idx].argumentsList = []
                importedSettings.rightClick.externalApps[idx].isEnabled = false
            }
            for idx in importedSettings.rightClick.quickFolders.indices {
                importedSettings.rightClick.quickFolders[idx].isEnabled = false
            }
            // Disable ALL non-built-in OR content/extension-modified templates (prevents spoofing a built-in ID!)
            let builtInsByID = Dictionary(uniqueKeysWithValues: PresetCatalog.defaultFileTemplates.map { ($0.id, $0) })
            for idx in importedSettings.rightClick.fileTemplates.indices {
                let tpl = importedSettings.rightClick.fileTemplates[idx]
                let exactBuiltInMatch: Bool
                if let canonical = builtInsByID[tpl.id],
                   tpl.customTemplatePath == nil,
                   tpl.fileExtension == canonical.fileExtension,
                   tpl.defaultContent == canonical.defaultContent {
                    exactBuiltInMatch = true
                } else {
                    exactBuiltInMatch = false
                }
                if !exactBuiltInMatch {
                    importedSettings.rightClick.fileTemplates[idx].isEnabled = false
                }
            }
            importedSettings.allowExternalSensitiveURLActions = false
            // Never trust foreign backup folder-authorization bookmarks without fresh local user consent
            importedSettings.authorizedFolders = []
        }

        return ImportedBackupResult(
            settings: importedSettings,
            vocabulary: importedVocab,
            isFullBackup: isFullBackup,
            importedOnlineEngineResetToOffline: resetOnlineEngine
        )
    }

    /// Applies an imported backup transactionally using raw-byte snapshots of both existing files
    /// so any mid-import error restores exact original bytes (and reports rollback failures explicitly).
    public func applyImportedBackupTransaction(
        settings: OclixSettings,
        vocabulary: [VocabularyEntry]?
    ) throws {
        try ensureDirectory()
        _ = try savePreImportSafetyCopy(includeVocabulary: vocabulary != nil)

        let hadSettings = fileManager.fileExists(atPath: settingsURL.path)
        let originalSettingsBytes: Data? = hadSettings ? try Data(contentsOf: settingsURL) : nil

        let hadVocab = (vocabulary != nil) && fileManager.fileExists(atPath: vocabularyURL.path)
        let originalVocabBytes: Data? = hadVocab ? try Data(contentsOf: vocabularyURL) : nil

        do {
            try saveSettings(settings)
            if let newVocab = vocabulary {
                try saveVocabulary(newVocab)
            }
        } catch let writeError {
            var rollbackErrors: [String] = []
            do {
                if let bytes = originalSettingsBytes {
                    try bytes.write(to: settingsURL, options: .atomic)
                } else if !hadSettings && fileManager.fileExists(atPath: settingsURL.path) {
                    try fileManager.removeItem(at: settingsURL)
                }
            } catch {
                rollbackErrors.append("settings.json rollback: \(error.localizedDescription)")
            }

            if vocabulary != nil {
                do {
                    if let bytes = originalVocabBytes {
                        try bytes.write(to: vocabularyURL, options: .atomic)
                    } else if !hadVocab && fileManager.fileExists(atPath: vocabularyURL.path) {
                        try fileManager.removeItem(at: vocabularyURL)
                    }
                } catch {
                    rollbackErrors.append("vocabulary.json rollback: \(error.localizedDescription)")
                }
            }

            throw ConfigStoreError.transactionalImportFailed(
                writeError: writeError.localizedDescription,
                rollbackError: rollbackErrors.isEmpty ? nil : rollbackErrors.joined(separator: "; ")
            )
        }
    }

    /// Validates that a decoded JSON object represents a real OclixSettings document (not `{}` or partial stub keys).
    /// Requires explicit `historyRetentionDays` so truncated configs can NEVER fall back to default 30-day history pruning!
    private static func isValidSettingsObject(_ dict: [String: Any]) -> Bool {
        guard let ver = dict["version"] as? Int, (1...OclixSettings.schemaVersion).contains(ver),
              dict["historyRetentionDays"] is Int else {
            return false
        }
        // Support legacy v1.0.0 configs carrying concrete translation config alongside retention policy
        if ver == 1,
           let trans = dict["translation"] as? [String: Any],
           trans["engine"] is String || trans["onlineConfig"] is [String: Any] {
            return true
        }
        guard let rc = dict["rightClick"] as? [String: Any],
              rc["builtInActions"] is [Any] || rc["externalApps"] is [Any] || rc["iconStyle"] is String,
              let ocr = dict["ocr"] as? [String: Any],
              ocr["formattingMode"] is String || ocr["feedbackMode"] is String,
              let trans = dict["translation"] as? [String: Any],
              trans["engine"] is String || trans["enabledEngines"] is [Any] || trans["onlineConfig"] is [String: Any] else {
            return false
        }
        return true
    }

    private func ensureDirectory() throws {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
    }
}

/// Thread-safe, non-`@MainActor` debounced persistence coordinator for `OclixSettings`.
/// Runs disk writes strictly on a private serial utility queue so UI updates stay stutter-free
/// while avoiding Swift 6 `@MainActor` executor assertions on `DispatchWorkItem` / `DispatchQueue.sync`.
public final class DebouncedSettingsPersister: @unchecked Sendable {
    private let store: SharedConfigStore
    private let debounceInterval: TimeInterval
    private let queue = DispatchQueue(label: "io.github.6667084.oclix.settings-io", qos: .utility)
    private let stateLock = NSLock()
    private var pendingWork: DispatchWorkItem?
    private var pendingSnapshot: OclixSettings?
    private var latestGeneration: UInt64 = 0

    public init(store: SharedConfigStore, debounceInterval: TimeInterval = 0.06) {
        self.store = store
        self.debounceInterval = max(0, debounceInterval)
    }

    public func schedule(
        _ snapshot: OclixSettings,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        stateLock.lock()
        latestGeneration &+= 1
        let targetGeneration = latestGeneration
        pendingSnapshot = snapshot
        pendingWork?.cancel()

        let store = self.store
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            guard self.latestGeneration == targetGeneration,
                  let toWrite = self.pendingSnapshot else {
                self.stateLock.unlock()
                return
            }
            self.pendingSnapshot = nil
            self.pendingWork = nil
            self.stateLock.unlock()

            do {
                try store.saveSettings(toWrite)
            } catch {
                onError?(error.localizedDescription)
            }
        }
        pendingWork = work
        stateLock.unlock()

        if debounceInterval <= 0 {
            queue.async(execute: work)
        } else {
            queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
        }
    }

    /// Synchronously drains any in-flight write and persists the newest pending snapshot before shutdown.
    public func flush(allowPersist: Bool = true) {
        stateLock.lock()
        latestGeneration &+= 1
        pendingWork?.cancel()
        pendingWork = nil
        let pending = pendingSnapshot
        pendingSnapshot = nil
        stateLock.unlock()

        let store = self.store
        queue.sync {
            if allowPersist, let pending {
                try? store.saveSettings(pending)
            }
        }
    }
}
