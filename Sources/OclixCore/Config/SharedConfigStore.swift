import Foundation

public struct OclixBackupPayload: Codable, Sendable {
    public var exportedAt: Date
    public var appVersion: String
    public var settings: OclixSettings
    public var vocabulary: [VocabularyEntry]

    public init(
        exportedAt: Date = Date(),
        appVersion: String = "1.0.0",
        settings: OclixSettings,
        vocabulary: [VocabularyEntry] = []
    ) {
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.settings = settings
        self.vocabulary = vocabulary
    }
}

public final class SharedConfigStore: @unchecked Sendable {
    public static let appGroupIdentifier = "group.io.github.6667084.oclix"
    private static let finderSnapshotDefaultsKey = "oclix.finder.snapshot.v1"

    public let baseDirectory: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(baseDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let custom = baseDirectory {
            self.baseDirectory = custom
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("Oclix", isDirectory: true)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        try? fileManager.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    public var settingsURL: URL { baseDirectory.appendingPathComponent("settings.json") }
    public var historyURL: URL { baseDirectory.appendingPathComponent("history.json") }
    public var vocabularyURL: URL { baseDirectory.appendingPathComponent("vocabulary.json") }
    public var snapshotURL: URL { baseDirectory.appendingPathComponent("finder-snapshot.json") }

    // MARK: - Settings

    public func loadSettings() -> OclixSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let decoded = try? decoder.decode(OclixSettings.self, from: data) else {
            return OclixSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: OclixSettings) throws {
        try ensureDirectory()
        let data = try encoder.encode(settings)
        try data.write(to: settingsURL, options: .atomic)

        // Also persist lightweight snapshot for FinderSync fallback
        let snapshot = settings.makeFinderSnapshot()
        let snapData = try encoder.encode(snapshot)
        try snapData.write(to: snapshotURL, options: .atomic)
        writeSnapshotToOptionalAppGroup(snapData)
    }

    // MARK: - Finder Snapshot (Extension-safe helpers)

    public func encodeFinderSnapshot(_ snapshot: FinderMenuSnapshot) -> String? {
        guard let data = try? encoder.encode(snapshot) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func decodeFinderSnapshot(from json: String) -> FinderMenuSnapshot? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(FinderMenuSnapshot.self, from: data)
    }

    /// Reads the latest snapshot from (1) App Group container, (2) local UserDefaults cache, (3) disk fallback.
    public func loadFinderSnapshot() -> FinderMenuSnapshot {
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)?
            .appendingPathComponent("finder-snapshot.json"),
           let data = try? Data(contentsOf: groupURL),
           let snap = try? decoder.decode(FinderMenuSnapshot.self, from: data) {
            return snap
        }

        if let cached = UserDefaults.standard.data(forKey: Self.finderSnapshotDefaultsKey),
           let snap = try? decoder.decode(FinderMenuSnapshot.self, from: cached) {
            return snap
        }

        if let data = try? Data(contentsOf: snapshotURL),
           let snap = try? decoder.decode(FinderMenuSnapshot.self, from: data) {
            return snap
        }

        return OclixSettings().makeFinderSnapshot()
    }

    public func cacheFinderSnapshotInDefaults(_ snapshot: FinderMenuSnapshot) {
        if let data = try? encoder.encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.finderSnapshotDefaultsKey)
        }
    }

    private func writeSnapshotToOptionalAppGroup(_ data: Data) {
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) {
            let target = groupURL.appendingPathComponent("finder-snapshot.json")
            try? data.write(to: target, options: .atomic)
        }
    }

    // MARK: - History

    public func loadHistory(retentionDays: Int = 30) -> [HistoryRecord] {
        guard let data = try? Data(contentsOf: historyURL),
              var records = try? decoder.decode([HistoryRecord].self, from: data) else {
            return []
        }
        if retentionDays > 0 {
            let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
            records = records.filter { $0.createdAt >= cutoff }
        }
        return records.sorted { $0.createdAt > $1.createdAt }
    }

    public func saveHistory(_ records: [HistoryRecord]) throws {
        try ensureDirectory()
        let trimmed = Array(records.prefix(500))
        let data = try encoder.encode(trimmed)
        try data.write(to: historyURL, options: .atomic)
    }

    // MARK: - Vocabulary

    public func loadVocabulary() -> [VocabularyEntry] {
        guard let data = try? Data(contentsOf: vocabularyURL),
              let items = try? decoder.decode([VocabularyEntry].self, from: data) else {
            return []
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    public func saveVocabulary(_ items: [VocabularyEntry]) throws {
        try ensureDirectory()
        let data = try encoder.encode(items)
        try data.write(to: vocabularyURL, options: .atomic)
    }

    // MARK: - Backup Export / Import

    public func exportBackupData(settings: OclixSettings, vocabulary: [VocabularyEntry]) throws -> Data {
        let payload = OclixBackupPayload(settings: settings, vocabulary: vocabulary)
        return try encoder.encode(payload)
    }

    public func importBackupData(_ data: Data) throws -> OclixBackupPayload {
        if let full = try? decoder.decode(OclixBackupPayload.self, from: data) {
            return full
        }
        // Fallback: allow importing a raw OclixSettings JSON file directly
        let settingsOnly = try decoder.decode(OclixSettings.self, from: data)
        return OclixBackupPayload(settings: settingsOnly, vocabulary: loadVocabulary())
    }

    private func ensureDirectory() throws {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
    }
}
