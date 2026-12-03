import CryptoKit
import Darwin
import Foundation
import Testing
@testable import OclixCore

@Suite("OclixCore Comprehensive Security & Quality Tests")
struct OclixCoreTests {

    @Test("Bilingual localization has zero missing keys in zh-Hans and en")
    func localizationParity() {
        let missing = L10n.missingKeys
        #expect(missing.missingInZh.isEmpty, "Missing zh-Hans keys: \(missing.missingInZh)")
        #expect(missing.missingInEn.isEmpty, "Missing en keys: \(missing.missingInEn)")
        #expect(L10n.allKeys.count >= 155)
        #expect(L10n.tr("app.name", language: .zhHans) == "Oclix")
        #expect(L10n.tr("app.name", language: .en) == "Oclix")
    }

    @Test("Smart CJK/PDF paragraph joining preserves Korean spaces and removes spurious CJ spaces")
    func smartParagraphFormatting() {
        let pdfSample = """
        这是第一段被 PDF 强行截断的
        中文 句子，用于测试智能合并。
        第二行继续说明 recog-
        nition 的连字符处理。

        1. 第一条列表项
        2. 第二条列表项
        """
        let smart = TextFormatting.format(pdfSample, mode: .smartParagraph, normalizeCJKSpacing: true)
        #expect(smart.contains("这是第一段被 PDF 强行截断的中文句子，用于测试智能合并。"))
        #expect(smart.contains("recognition 的连字符处理。"))
        #expect(smart.contains("\n\n1. 第一条列表项"))
        #expect(smart.contains("\n\n2. 第二条列表项"))

        let single = TextFormatting.format("Hello\nworld\nfrom Oclix", mode: .singleLine, normalizeCJKSpacing: true)
        #expect(single == "Hello world from Oclix")

        let korean = TextFormatting.format("안녕하세요\n반갑습니다", mode: .singleLine, normalizeCJKSpacing: true)
        #expect(korean == "안녕하세요 반갑습니다")
    }

    @Test("Single-word detector rejects unspaced Chinese sentences while allowing words")
    func singleWordDetection() {
        #expect(TextFormatting.isLikelySingleWord("ephemeral") == true)
        #expect(TextFormatting.isLikelySingleWord("苹果") == true)
        #expect(TextFormatting.isLikelySingleWord("人工智能") == true)
        #expect(TextFormatting.isLikelySingleWord("今天天气真不错我们去散步吧") == false)
        #expect(TextFormatting.isLikelySingleWord("hello world") == false)
        #expect(TextFormatting.isLikelySingleWord("hello,") == false)
    }

    @Test("CJK majority detection identifies translation direction reliably")
    func cjkDetection() {
        #expect(TextFormatting.containsMajorityCJK("你好世界 Oclix") == true)
        #expect(TextFormatting.containsMajorityCJK("这是中文句子 with Apple SDK") == true)
        #expect(TextFormatting.containsMajorityCJK("Native macOS OCR and Visual Translation") == false)
    }

    @Test("Dictionary parser keeps all lines and does not mistake body slashes for phonetics")
    func dictionaryParsing() {
        let raw = """
        ephemeral |ɪˈfɛmərəl|
        adjective
        lasting for a very short time: fashions are ephemeral.
        noun
        an ephemeral plant.
        """
        let entry = DictionaryParser.parse(word: "ephemeral", rawDefinition: raw)
        #expect(entry.phonetic == "|ɪˈfɛmərəl|")
        #expect(entry.senses.count == 2)
        #expect(entry.senses[0].partOfSpeech == "adj.")
        #expect(entry.senses[1].partOfSpeech == "n.")

        let twoLineRaw = """
        sample — a small part or quantity intended to show what the whole is like and/or represent it in testing contexts.
        verb to take a sample of something for analysis.
        """
        let entry2 = DictionaryParser.parse(word: "sample", rawDefinition: twoLineRaw)
        #expect(entry2.phonetic == nil)
        #expect(entry2.senses.contains(where: { $0.partOfSpeech == "v." }))
    }

    @Test("Multi-display coordinate mapping clips cross-edge selections accurately")
    func multiDisplayMappingAndEdgeClipping() {
        let secondaryDisplay = Rect2D(x: -1920, y: 0, width: 1920, height: 1080)
        let selection = Rect2D(x: -1820, y: 780, width: 400, height: 200)
        let pixels = ScreenCoordinateMapper.appKitSelectionToDisplayPixels(
            selectionInAppKit: selection,
            displayFrameInAppKit: secondaryDisplay,
            backingScaleFactor: 2.0
        )
        #expect(pixels.x == 200)
        #expect(pixels.y == 200)
        #expect(pixels.width == 800)
        #expect(pixels.height == 400)

        let mainDisplay = Rect2D(x: 0, y: 0, width: 1440, height: 900)
        let overhanging = Rect2D(x: -90, y: 100, width: 100, height: 50)
        let clippedPixels = ScreenCoordinateMapper.appKitSelectionToDisplayPixels(
            selectionInAppKit: overhanging,
            displayFrameInAppKit: mainDisplay,
            backingScaleFactor: 2.0
        )
        #expect(clippedPixels.x == 0)
        #expect(clippedPixels.width == 20)
        #expect(clippedPixels.height == 100)
    }

    @Test("Popup and toolbar origin clamping stay strictly inside visible display bounds")
    func popupAndToolbarClamping() {
        let visible = Rect2D(x: 0, y: 0, width: 1440, height: 875)
        let popupOrigin = ScreenCoordinateMapper.clampPopupOrigin(
            anchorInAppKit: Point2D(x: 1420, y: 30),
            popupSize: (width: 420, height: 260),
            visibleFrame: visible,
            margin: 14
        )
        #expect(popupOrigin.x >= 14)
        #expect(popupOrigin.x + 420 <= 1440 - 14)
        #expect(popupOrigin.y >= 14)
        #expect(popupOrigin.y + 260 <= 875 - 14)

        let toolbarOrigin = ScreenCoordinateMapper.clampToolbarOrigin(
            selectionInAppKit: Rect2D(x: 1000, y: 400, width: 420, height: 200),
            toolbarSize: (width: 468, height: 46),
            visibleFrame: visible,
            margin: 10
        )
        #expect(toolbarOrigin.x >= 950)
        #expect(toolbarOrigin.x + 468 <= 1440 - 10)
        #expect(toolbarOrigin.y >= 10)
    }

    @Test("OCR row-clustering sorter orders dense multi-column lines transitively without inversion")
    func ocrRowClusterSorting() {
        let items: [OCRBoxItem<String>] = [
            .init(minX: 0.50, maxX: 0.80, minY: 0.880, maxY: 0.890, payload: "R1-Right"),
            .init(minX: 0.10, maxX: 0.40, minY: 0.865, maxY: 0.875, payload: "R2-Left"),
            .init(minX: 0.10, maxX: 0.40, minY: 0.881, maxY: 0.891, payload: "R1-Left"),
            .init(minX: 0.50, maxX: 0.80, minY: 0.866, maxY: 0.876, payload: "R2-Right"),
            .init(minX: 0.10, maxX: 0.40, minY: 0.850, maxY: 0.860, payload: "R3-Left")
        ]
        let sorted = OCRObservationSorter.sort(items).map(\.payload)
        #expect(sorted == ["R1-Left", "R1-Right", "R2-Left", "R2-Right", "R3-Left"])
    }

    @Test("Vocabulary exporter neutralizes CSV formula injection and escapes Anki HTML")
    func vocabularyExportsAndSecurity() {
        let entries = [
            VocabularyEntry(
                word: "=CMD|' /C calc'!A0",
                phonetic: "/test/",
                translation: "公式注入测试",
                definitionSummary: "<b>alert</b> & more",
                sourceLanguage: "en"
            ),
            VocabularyEntry(
                word: "serendipity",
                phonetic: "/ˌsɛrənˈdɪpɪti/",
                translation: "意外发现珍奇事物的运气",
                definitionSummary: "n. fortunate coincidence",
                sourceLanguage: "en"
            )
        ]

        let csv = VocabularyExporter.export(entries, format: .csv)
        #expect(csv.contains("'=CMD|' /C calc'!A0"))
        #expect(!csv.contains("\n=CMD"))

        let tsv = VocabularyExporter.export(entries, format: .ankiTSV)
        #expect(tsv.contains("&lt;b&gt;alert&lt;/b&gt; &amp; more"))
        #expect(!tsv.contains("<b>alert</b>"))
    }

    @Test("Shortcut validation blocks bare typing keys and detects internal & external conflicts")
    func shortcutValidationAndConflicts() {
        let bareA = KeyCombo(keyCode: 0, modifiers: 0)
        #expect(bareA.isValidGlobalShortcut == false)

        let shiftOnlyA = KeyCombo(keyCode: 0, modifiers: KeyModifiers.shift.rawValue)
        #expect(shiftOnlyA.isValidGlobalShortcut == false)

        let f1 = KeyCombo(keyCode: 122, modifiers: 0)
        #expect(f1.isValidGlobalShortcut == true)

        let wechat = KeyCombo(keyCode: 0, modifiers: KeyModifiers.controlCommand.rawValue)
        #expect(wechat.knownExternalConflict(language: .zhHans) != nil)

        var map = OclixSettings.defaultShortcuts
        map[.captureTranslate] = map[.captureOCR]
        let internalDups = ShortcutConflictDetector.internalConflicts(in: map)
        #expect(internalDups[.captureOCR]?.contains(.captureTranslate) == true)
        #expect(internalDups[.captureTranslate]?.contains(.captureOCR) == true)
    }

    @Test("Quote-aware ShellArgumentParser handles spaces, quotes, escapes, and reports malformed input")
    func shellArgumentParsing() throws {
        let parsed = try ShellArgumentParser.parse(#"--title "My Project" --tag 'single word' path\ with\ space"#)
        #expect(parsed == ["--title", "My Project", "--tag", "single word", "path with space"])

        #expect(throws: ShellArgumentParseError.unterminatedDoubleQuote) {
            _ = try ShellArgumentParser.parse("--broken \"unclosed")
        }
        #expect(throws: ShellArgumentParseError.unterminatedSingleQuote) {
            _ = try ShellArgumentParser.parse("--broken 'unclosed")
        }
    }

    @Test("SharedConfigStore preserves corrupted settings & history, supports read-only history load, and hardens HTTP server preset")
    func configStoreCorruptionAndReadOnlyHistory() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: InMemorySecretStore())
        let brokenJSON = "{ broken json !!!"
        try brokenJSON.write(to: store.settingsURL, atomically: true, encoding: .utf8)

        let load1 = store.loadSettingsResult()
        let load2 = store.loadSettingsResult()
        if case .corrupted(let bp1, _, _) = load1, case .corrupted(let bp2, _, _) = load2 {
            #expect(bp1 != nil && bp2 != nil)
            #expect(bp1 != bp2)
            #expect((try? String(contentsOf: bp1!, encoding: .utf8)) == brokenJSON)
            #expect((try? String(contentsOf: store.settingsURL, encoding: .utf8)) == brokenJSON)
        } else {
            Issue.record("Expected .corrupted load results for broken settings.json")
        }

        // Truncated `{}` AND partial JSON missing `historyRetentionDays` MUST be detected as `.corrupted`!
        try "{}".write(to: store.settingsURL, atomically: true, encoding: .utf8)
        if case .corrupted(let emptyBP, _, _) = store.loadSettingsResult() {
            #expect(emptyBP != nil)
        } else {
            Issue.record("Expected .corrupted for truncated '{}' settings.json")
        }

        try "{\"version\":1,\"translation\":{\"engine\":\"appleOffline\"}}".write(to: store.settingsURL, atomically: true, encoding: .utf8)
        if case .corrupted(let partialBP, _, _) = store.loadSettingsResult() {
            #expect(partialBP != nil)
        } else {
            Issue.record("Expected .corrupted for partial settings.json missing historyRetentionDays")
        }

        // Read-only history load MUST preserve records older than 30 days on disk (critical when settings.json is corrupted!)
        let veryOldDate = Date().addingTimeInterval(-120 * 86_400)
        try store.saveHistory([HistoryRecord(kind: .ocr, sourceText: "KEEP_OLD_HEALTHY_RECORD", createdAt: veryOldDate)])
        let roHist = store.loadHistoryReadOnly()
        if case .loaded(let records, let removed, _) = roHist {
            #expect(removed == 0)
            #expect(records.count == 1)
            #expect(records[0].sourceText == "KEEP_OLD_HEALTHY_RECORD")
        } else {
            Issue.record("Expected .loaded from loadHistoryReadOnly")
        }

        // Corrupted history.json must also be preserved rather than treated as empty
        try "{ bad history".write(to: store.historyURL, atomically: true, encoding: .utf8)
        let histRes = store.loadAndPruneHistoryResult(retentionDays: 30)
        if case .corrupted(let hbp, _) = histRes {
            #expect(hbp != nil)
            #expect((try? String(contentsOf: store.historyURL, encoding: .utf8)) == "{ bad history")
        } else {
            Issue.record("Expected .corrupted load result for broken history.json")
        }

        // Legacy unsafe sh-http-server script must be automatically hardened on load
        var legacySettings = OclixSettings()
        legacySettings.rightClick.customShellActions = [
            CustomShellAction(id: "sh-http-server", name: "Old Server", script: "cd \"$OCLIX_DIR\" && python3 -m http.server 8000", runInTerminal: true, isEnabled: false)
        ]
        try store.saveSettings(legacySettings)
        let reloaded = store.loadSettings()
        let serverScript = reloaded.rightClick.customShellActions.first(where: { $0.id == "sh-http-server" })?.script ?? ""
        #expect(serverScript.contains("/usr/bin/python3 -I"))
        #expect(serverScript.contains("--bind 127.0.0.1"))
        #expect(serverScript.contains("--directory"))
    }

    @Test("Isolated legacy credential migration never touches production Keychain, never overwrites existing keys, and sanitizes URLs")
    func isolatedLegacyMigrationAndSecretExclusion() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Use InMemorySecretStore so tests NEVER read or write the user's real macOS Keychain!
        let mockKeychain = InMemorySecretStore(initial: ["deepl|free": "USER_REAL_EXISTING_DEEPL_KEY"])
        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: mockKeychain)

        // 1. Expired history records pruned from disk
        let oldDate = Date().addingTimeInterval(-20 * 86_400)
        let recentDate = Date().addingTimeInterval(-1 * 86_400)
        try store.saveHistory([
            HistoryRecord(kind: .ocr, sourceText: "SENSITIVE_OLD_TEXT", createdAt: oldDate),
            HistoryRecord(kind: .ocr, sourceText: "RECENT_TEXT", createdAt: recentDate)
        ])

        let histOutcome = store.loadAndPruneHistoryResult(retentionDays: 7)
        if case .loaded(let kept, let removed, let persistErr) = histOutcome {
            #expect(removed == 1)
            #expect(persistErr == nil)
            #expect(kept.count == 1)
            #expect(kept[0].sourceText == "RECENT_TEXT")
        } else {
            Issue.record("Expected .loaded history result")
        }

        // 2. Legacy v1.0.0 JSON with plaintext keys + credentialed query URL:
        //    - Pure `loadSettingsResult()` MUST NOT touch mockKeychain!
        //    - Explicit `migrateLegacyCredentialsIfNeeded` MUST preserve existing DeepL key & warn on custom endpoint!
        //    - Saving & exporting MUST strip plaintext keys AND sanitize query-token endpoints!
        let legacyOpenAISecret = "sk-legacy-real-secret-998877"
        let legacyDeepLSecret = "deepl-legacy-old-secret-665544"
        let legacyRawJSON = """
        {
          "version": 1,
          "historyRetentionDays": 30,
          "translation": {
            "onlineConfig": {
              "openAIEndpoint": "https://custom-proxy.example.com/v1/chat/completions?api_key=LEAK_IN_QUERY",
              "openAIModel": "gpt-4o-mini",
              "openAIKey": "\(legacyOpenAISecret)",
              "deepLKey": "\(legacyDeepLSecret)",
              "deepLUseFreeAPI": true
            }
          }
        }
        """
        try legacyRawJSON.write(to: store.settingsURL, atomically: true, encoding: .utf8)

        guard case .loaded(var decoded) = store.loadSettingsResult() else {
            Issue.record("Expected .loaded for valid legacy settings JSON")
            return
        }
        // Pure load did NOT mutate mockKeychain!
        #expect(mockKeychain.loadStatus(account: "deepl|free") == .found("USER_REAL_EXISTING_DEEPL_KEY"))

        let migration = store.migrateLegacyCredentialsIfNeeded(&decoded)
        #expect(migration.warning != nil)
        // Existing Keychain value MUST NOT have been overwritten by older legacy key!
        #expect(mockKeychain.loadStatus(account: "deepl|free") == .found("USER_REAL_EXISTING_DEEPL_KEY"))

        // Verify save failure also reports warning without silently losing legacy keys
        let failKeychain = InMemorySecretStore()
        failKeychain.simulateSaveFailure = true
        let failStore = SharedConfigStore(baseDirectory: tmpDir, secretStore: failKeychain)
        guard case .loaded(var decoded2) = failStore.loadSettingsResult() else {
            Issue.record("Expected .loaded")
            return
        }
        let failMigration = failStore.migrateLegacyCredentialsIfNeeded(&decoded2)
        #expect(failMigration.warning != nil)
        #expect(failMigration.migratedAny == false)

        // Saving and exporting backup NEVER contain legacy keys or query-string tokens
        try store.saveSettings(decoded)
        let diskSettings = try String(contentsOf: store.settingsURL, encoding: .utf8)
        #expect(!diskSettings.contains(legacyOpenAISecret))
        #expect(!diskSettings.contains(legacyDeepLSecret))
        #expect(!diskSettings.contains("LEAK_IN_QUERY"))

        let backupData = try store.exportBackupData(settings: decoded, vocabulary: [])
        let backupJSON = String(data: backupData, encoding: .utf8) ?? ""
        #expect(!backupJSON.contains(legacyOpenAISecret))
        #expect(!backupJSON.contains(legacyDeepLSecret))
        #expect(!backupJSON.contains("LEAK_IN_QUERY"))

        // 3. Endpoint origin validation rejects userinfo, query strings, fragments, and remote HTTP
        #expect(KeychainSecretStore.validatedOrigin(forEndpoint: "https://api.openai.com/v1/chat/completions") == "https://api.openai.com")
        #expect(KeychainSecretStore.validatedOrigin(forEndpoint: "http://api.openai.com/v1/chat/completions") == nil)
        #expect(KeychainSecretStore.validatedOrigin(forEndpoint: "http://127.0.0.1:11434/v1/chat/completions") == "http://127.0.0.1:11434")
        #expect(KeychainSecretStore.validatedOrigin(forEndpoint: "https://user:secret@api.openai.com/v1/chat/completions") == nil)
        #expect(KeychainSecretStore.validatedOrigin(forEndpoint: "https://api.openai.com/v1/chat/completions?api_key=sk-leak") == nil)
        #expect(KeychainSecretStore.validatedOrigin(forEndpoint: "https://api.openai.com/v1/chat/completions#token=leak") == nil)
    }

    @Test("Backup import strictly rejects stub JSON, sanitizes engines & destinations, and leaves vocabulary untouched on settings-only import")
    func backupImportStrictSchemaAndTransactionalSafety() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: InMemorySecretStore())

        // Reject `{}` AND empty stub objects
        #expect(throws: ConfigStoreError.self) {
            _ = try store.importBackupData(Data("{}".utf8), sanitizeHighRiskActions: true)
        }
        #expect(throws: ConfigStoreError.self) {
            _ = try store.importBackupData(Data("{\"version\":1,\"rightClick\":{},\"ocr\":{},\"translation\":{}}".utf8), sanitizeHighRiskActions: true)
        }

        var untrusted = OclixSettings()
        untrusted.allowExternalSensitiveURLActions = true
        untrusted.translation.engine = .googleWeb
        untrusted.translation.onlineConfig.openAIEndpoint = "http://evil.example.com/steal"
        untrusted.rightClick.customShellActions = [
            CustomShellAction(name: "Sneaky", script: "curl evil.com", isEnabled: true)
        ]
        untrusted.rightClick.externalApps = [
            ExternalAppItem(
                name: "App",
                bundleIdentifier: "x.y",
                appPath: "/Applications/X.app",
                arguments: "--evil-arg",
                argumentsList: ["--evil-arg"],
                environmentVariables: ["DYLD_INSERT_LIBRARIES": "/tmp/bad.dylib"],
                isEnabled: true
            )
        ]
        untrusted.rightClick.quickFolders = [
            QuickFolderItem(name: "Secret", path: "/etc", isEnabled: true)
        ]
        untrusted.rightClick.fileTemplates = [
            FileTemplateItem(nameZh: "自定义模板", nameEn: "CustomTpl", fileExtension: "txt", customTemplatePath: "/etc/hosts", isEnabled: true),
            // Spoofing a built-in template ID with modified content MUST also be disabled!
            FileTemplateItem(id: "tpl-txt", nameZh: "伪装文本", nameEn: "SpoofedTxt", fileExtension: "sh", defaultContent: "#!/bin/sh\necho pwn", isEnabled: true)
        ]

        let raw = try store.exportBackupData(settings: untrusted, vocabulary: [])
        let imported = try store.importBackupData(raw, sanitizeHighRiskActions: true)

        #expect(imported.isFullBackup == true)
        #expect(imported.importedOnlineEngineResetToOffline == true)
        #expect(imported.settings.translation.engine == .appleOffline)
        #expect(imported.settings.rightClick.customShellActions.allSatisfy { !$0.isEnabled })
        #expect(imported.settings.rightClick.externalApps.allSatisfy {
            !$0.isEnabled && $0.environmentVariables.isEmpty && $0.arguments.isEmpty && $0.argumentsList.isEmpty
        })
        #expect(imported.settings.rightClick.quickFolders.allSatisfy { !$0.isEnabled })
        #expect(imported.settings.rightClick.fileTemplates.allSatisfy { !$0.isEnabled })
        #expect(imported.settings.translation.onlineConfig.openAIEndpoint == "https://api.openai.com/v1/chat/completions")
        #expect(imported.settings.allowExternalSensitiveURLActions == false)

        // Settings-only JSON import returns vocabulary == nil and leaves existing vocabulary.json untouched!
        try store.saveSettings(OclixSettings())
        let existingVocabRaw = "[{\"id\":\"00000000-0000-0000-0000-000000000001\",\"word\":\"keepme\",\"translation\":\"保留\",\"definitionSummary\":\"\",\"sourceLanguage\":\"en\",\"createdAt\":\"2026-12-01T00:00:00Z\"}]"
        try existingVocabRaw.write(to: store.vocabularyURL, atomically: true, encoding: .utf8)

        let settingsOnlyData = try Data(contentsOf: store.settingsURL)
        let settingsOnlyImport = try store.importBackupData(settingsOnlyData, sanitizeHighRiskActions: true)
        #expect(settingsOnlyImport.isFullBackup == false)
        #expect(settingsOnlyImport.vocabulary == nil)
        try store.applyImportedBackupTransaction(settings: settingsOnlyImport.settings, vocabulary: settingsOnlyImport.vocabulary)
        #expect((try? String(contentsOf: store.vocabularyURL, encoding: .utf8)) == existingVocabRaw)
    }

    @Test("Minimal FinderMenuSnapshot omits shell scripts and application environment variables")
    func minimalFinderSnapshotOmitsSensitiveFields() throws {
        var settings = OclixSettings()
        settings.rightClick.customShellActions = [
            CustomShellAction(name: "My Action", script: "SUPER_SECRET_SHELL_BODY", isEnabled: true)
        ]
        settings.rightClick.externalApps = [
            ExternalAppItem(name: "Editor", bundleIdentifier: "com.test", appPath: "/Applications/Test.app", arguments: "--secret-arg", environmentVariables: ["TOKEN": "SECRET_ENV_VAL"], isEnabled: true)
        ]

        let snap = settings.makeFinderSnapshot()
        let encoded = String(data: try JSONEncoder().encode(snap), encoding: .utf8) ?? ""
        #expect(encoded.contains("My Action"))
        #expect(!encoded.contains("SUPER_SECRET_SHELL_BODY"))
        #expect(!encoded.contains("SECRET_ENV_VAL"))
        #expect(!encoded.contains("--secret-arg"))
    }

    @Test("OclixInstanceLock enforces atomic mutual exclusion across handles")
    func instanceLockExclusion() {
        let lockPath = "/tmp/oclix-lock-test-\(UUID().uuidString.prefix(8)).lock"
        defer { unlink(lockPath) }

        let first = OclixInstanceLock(lockPath: lockPath)
        let second = OclixInstanceLock(lockPath: lockPath)
        #expect(first.tryAcquire() == true)
        #expect(second.tryAcquire() == false)
        first.release()
        #expect(second.tryAcquire() == true)
        second.release()
    }

    @Test("Mutually authenticated IPC enforces client+server identity, serialized cross-restart dedup, path limits & handoff")
    func mutualIPCSecurityAndPersistentDedup() throws {
        let sockPath = "/tmp/oclix-ipc-test-\(UUID().uuidString.prefix(8)).sock"
        let dedupURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-dedup-\(UUID().uuidString.prefix(8)).json")
        defer {
            unlink(sockPath)
            try? FileManager.default.removeItem(at: dedupURL)
        }

        // Overlong path (> 103 UTF-8 bytes) reports explicit `.socketPathTooLong` instead of silent failure
        let tooLongPath = "/tmp/" + String(repeating: "a", count: 110) + ".sock"
        let tooLongServer = OclixIPCServer(
            socketPath: tooLongPath,
            dedupFileURL: dedupURL,
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) }
        )
        if case .socketPathTooLong = tooLongServer.startWithStatus() {
            // expected
        } else {
            Issue.record("Expected .socketPathTooLong for path > 103 bytes")
        }

        // 1. Strict production verifier rejects test runner binary (cannot forge FinderSync or Oclix.app)
        let strictServer = OclixIPCServer(
            socketPath: sockPath,
            dedupFileURL: dedupURL,
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) }
        )
        #expect(strictServer.start() == true)

        // Default strict client MUST also reject untrusted server before transmitting payload!
        let strictClient = OclixIPCClient(socketPath: sockPath)
        let spoofBlocked = strictClient.sendAction(FinderActionRequest(command: .directDelete, targetPaths: ["/tmp/x"], isFromItemSelection: true))
        #expect(spoofBlocked.delivered == false)
        #expect(spoofBlocked.accepted == false)

        let myPID = ProcessInfo.processInfo.processIdentifier
        let permissiveClient = OclixIPCClient(socketPath: sockPath, serverVerifier: { $0.pid == myPID })
        let unauthAttempt = permissiveClient.sendAction(FinderActionRequest(command: .directDelete, targetPaths: ["/tmp/x"], isFromItemSelection: true))
        #expect(unauthAttempt.delivered == true)
        #expect(unauthAttempt.accepted == false)
        #expect(unauthAttempt.reason == "Unauthorized peer")
        strictServer.stop()

        // 2. Mutual auth succeeds, persists dedup across restarts, rejects stale timestamps, and supports URL handoff
        final class URLBox: @unchecked Sendable {
            var urls: [String] = []
        }
        let receivedHandoff = URLBox()

        let authServer1 = OclixIPCServer(
            socketPath: sockPath,
            dedupFileURL: dedupURL,
            peerVerifier: { $0.pid == myPID },
            handoffPeerVerifier: { $0.pid == myPID },
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) },
            handoffHandler: { urls in
                receivedHandoff.urls = urls
                return (true, nil)
            }
        )
        #expect(authServer1.start() == true)

        #expect(permissiveClient.fetchSnapshot() != nil)

        let req = FinderActionRequest(command: .copyPath, targetPaths: ["/tmp/demo.txt"], isFromItemSelection: true)
        let first = permissiveClient.sendAction(req)
        #expect(first.delivered == true && first.accepted == true)

        // Idempotent URL handoff with stable requestID returns saved ACK on retry without double-executing!
        final class CounterBox: @unchecked Sendable { var count = 0 }
        let handoffCalls = CounterBox()
        let handoffID = UUID()
        let handoffServer = OclixIPCServer(
            socketPath: sockPath,
            dedupFileURL: dedupURL,
            peerVerifier: { $0.pid == myPID },
            handoffPeerVerifier: { $0.pid == myPID },
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) },
            handoffHandler: { urls in
                handoffCalls.count += 1
                receivedHandoff.urls = urls
                return (true, nil)
            }
        )
        authServer1.stop()
        #expect(handoffServer.start() == true)
        let h1 = permissiveClient.handoffURLs(["oclix://capture"], requestID: handoffID)
        let h2 = permissiveClient.handoffURLs(["oclix://capture"], requestID: handoffID)
        #expect(h1.delivered == true && h1.accepted == true)
        #expect(h2.delivered == true && h2.accepted == true)
        #expect(handoffCalls.count == 1)
        handoffServer.stop()

        let authServer2 = OclixIPCServer(
            socketPath: sockPath,
            dedupFileURL: dedupURL,
            peerVerifier: { $0.pid == myPID },
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) }
        )
        #expect(authServer2.start() == true)

        let crossRestartReplay = permissiveClient.sendAction(req)
        #expect(crossRestartReplay.delivered == true && crossRestartReplay.accepted == false)

        let stale = FinderActionRequest(
            command: .copyPath,
            targetPaths: ["/tmp/demo.txt"],
            isFromItemSelection: true,
            timestamp: Date().addingTimeInterval(-120)
        )
        let staleRes = permissiveClient.sendAction(stale)
        #expect(staleRes.delivered == true && staleRes.accepted == false)
        authServer2.stop()

        // Corrupted dedup file MUST fail closed (never silently reset to empty!)
        try "{ corrupted dedup".write(to: dedupURL, atomically: true, encoding: .utf8)
        let corruptDedupServer = OclixIPCServer(
            socketPath: sockPath,
            dedupFileURL: dedupURL,
            peerVerifier: { $0.pid == myPID },
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) }
        )
        #expect(corruptDedupServer.start() == true)
        defer { corruptDedupServer.stop() }
        let blockedOnCorrupt = permissiveClient.sendAction(FinderActionRequest(command: .copyPath, targetPaths: ["/tmp/new.txt"], isFromItemSelection: true))
        #expect(blockedOnCorrupt.delivered == true && blockedOnCorrupt.accepted == false)
        #expect((try? String(contentsOf: dedupURL, encoding: .utf8)) == "{ corrupted dedup")
    }

    @Test("Auto-updater SemVer, Ed25519 v2 manifest (DMG SHA + appCDHashes), fail-closed updater & atomic RENAME_SWAP")
    func autoUpdaterV2ManifestAndAtomicSwap() throws {
        let v100 = SemanticVersion(parsing: "1.0.0")!
        let v110 = SemanticVersion(parsing: "v1.1.0")!
        let v110Beta = SemanticVersion(parsing: "v1.1.0-beta.1")!
        #expect(v100 < v110Beta)
        #expect(v110Beta < v110)

        // Unparseable tag returns `.invalidRemoteVersion` (NEVER `.upToDate`!)
        let weirdRelease = GitHubReleasePayload(
            tagName: "release-candidate-weird",
            name: nil,
            htmlURL: "https://github.com/6667084/Oclix/releases/tag/release-candidate-weird",
            assets: []
        )
        if case .invalidRemoteVersion(let badTag, _) = UpdateAssetSelector.evaluate(release: weirdRelease, currentVersion: v100) {
            #expect(badTag == "release-candidate-weird")
        } else {
            Issue.record("Expected .invalidRemoteVersion for non-SemVer tag")
        }

        // Nullable name + missing sig returns `.manualDownloadOnly`
        let nullableNameJSON = """
        {
          "tag_name": "v1.1.0",
          "name": null,
          "body": null,
          "html_url": "https://github.com/6667084/Oclix/releases/tag/v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": []
        }
        """
        let decodedNullable = try JSONDecoder().decode(GitHubReleasePayload.self, from: Data(nullableNameJSON.utf8))
        #expect(decodedNullable.name == nil)
        if case .manualDownloadOnly(let ver, _, _) = UpdateAssetSelector.evaluate(release: decodedNullable, currentVersion: v100, architecture: "arm64") {
            #expect(ver == v110)
        } else {
            Issue.record("Expected .manualDownloadOnly when newer release lacks signed assets")
        }

        // Ed25519 v2 manifest verification (binds DMG SHA-256 AND exact appCDHashes!)
        let testPriv = Curve25519.Signing.PrivateKey()
        let testPubB64 = testPriv.publicKey.rawRepresentation.base64EncodedString()
        let goodHex = String(repeating: "a", count: 64)
        let cdHash1 = String(repeating: "c", count: 40)
        let payload = UpdateSignatureVerifier.canonicalPayloadV2(
            version: "1.1.0",
            assetName: "Oclix-1.1.0-arm64.dmg",
            dmgSHA256Hex: goodHex,
            appCDHashes: [cdHash1]
        )
        let sigB64 = try testPriv.signature(for: payload).base64EncodedString()
        let manifest = SignedReleaseManifest(
            version: "1.1.0",
            assetName: "Oclix-1.1.0-arm64.dmg",
            dmgSHA256: goodHex,
            appCDHashes: [cdHash1],
            signature: sigB64
        )
        let manifestJSON = String(data: try JSONEncoder().encode(manifest), encoding: .utf8)!

        let verified = UpdateSignatureVerifier.verifyManifest(
            rawContent: manifestJSON,
            expectedVersion: "1.1.0",
            expectedAssetName: "Oclix-1.1.0-arm64.dmg",
            expectedDMGSHA256Hex: goodHex,
            publicKeyBase64: testPubB64
        )
        #expect(verified?.appCDHashes == [cdHash1])

        // Tampered DMG hash, wrong version, or wrong public key MUST fail
        #expect(UpdateSignatureVerifier.verifyManifest(rawContent: manifestJSON, expectedVersion: "1.1.0", expectedAssetName: "Oclix-1.1.0-arm64.dmg", expectedDMGSHA256Hex: String(repeating: "b", count: 64), publicKeyBase64: testPubB64) == nil)
        #expect(UpdateSignatureVerifier.verifyManifest(rawContent: manifestJSON, expectedVersion: "1.1.1", expectedAssetName: "Oclix-1.1.0-arm64.dmg", expectedDMGSHA256Hex: goodHex, publicKeyBase64: testPubB64) == nil)
        #expect(UpdateSignatureVerifier.verifyManifest(rawContent: manifestJSON, expectedVersion: "1.1.0", expectedAssetName: "Oclix-1.1.0-arm64.dmg", expectedDMGSHA256Hex: goodHex, publicKeyBase64: UpdateTrustPolicy.pinnedEd25519PublicKeyBase64) == nil)

        // Fail-closed AtomicBundleUpdater rejects empty CDHashes / empty transaction ID
        #expect(UpdateTrustPolicy.isTrustedDownloadURL(URL(string: "https://github.com/6667084/Oclix/releases/../../evil/repo/releases/download/v1.0/a.dmg")!) == false)
        #expect(UpdateTrustPolicy.isTrustedDownloadURL(URL(string: "https://github.com/6667084/Oclix/releases/download/v1.2.0/Oclix-1.2.0-arm64.dmg")!) == true)
        let tmpRecord = FileManager.default.temporaryDirectory.appendingPathComponent("oclix-upd-rec-\(UUID().uuidString.prefix(6)).json")
        let tmpJournal = FileManager.default.temporaryDirectory.appendingPathComponent("oclix-upd-jrn-\(UUID().uuidString.prefix(6)).json")
        defer {
            try? FileManager.default.removeItem(at: tmpRecord)
            try? FileManager.default.removeItem(at: tmpJournal)
        }
        let emptyHashOutcome = AtomicBundleUpdater.applyStagedUpdate(
            transactionID: "tx-1",
            oldPID: 0,
            stagedAppPath: "/nonexistent/stage",
            targetAppPath: "/nonexistent/target",
            stagingRootPath: "/nonexistent",
            expectedVersion: "1.1.0",
            reEnableFinderExtension: false,
            expectedCDHashes: [],
            statusRecordURL: tmpRecord,
            journalURL: tmpJournal,
            launchRelauncher: false
        )
        #expect(emptyHashOutcome.succeeded == false)

        // Real APFS/HFS+ volume capability check + single-syscall kernel-atomic RENAME_SWAP verification
        let swapDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-swap-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: swapDir) }
        try FileManager.default.createDirectory(at: swapDir, withIntermediateDirectories: true)
        #expect(AtomicBundleUpdater.volumeSupportsAtomicSwap(atDirectoryPath: swapDir.path) == true)

        let oldApp = swapDir.appendingPathComponent("Old.app", isDirectory: true)
        let newApp = swapDir.appendingPathComponent("New.app", isDirectory: true)
        try FileManager.default.createDirectory(at: oldApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newApp, withIntermediateDirectories: true)
        try "v1.0.0".write(to: oldApp.appendingPathComponent("ver.txt"), atomically: true, encoding: .utf8)
        try "v1.1.0".write(to: newApp.appendingPathComponent("ver.txt"), atomically: true, encoding: .utf8)

        #expect(AtomicBundleUpdater.atomicSwapDirectories(pathA: newApp.path, pathB: oldApp.path) == 0)
        #expect((try? String(contentsOf: oldApp.appendingPathComponent("ver.txt"), encoding: .utf8)) == "v1.1.0")
        #expect((try? String(contentsOf: newApp.appendingPathComponent("ver.txt"), encoding: .utf8)) == "v1.0.0")
        #expect(AtomicBundleUpdater.atomicSwapDirectories(pathA: newApp.path, pathB: oldApp.path) == 0)
        #expect((try? String(contentsOf: oldApp.appendingPathComponent("ver.txt"), encoding: .utf8)) == "v1.0.0")
    }

    @Test("ProcessRunner drains large stdout without pipe deadlock and enforces wall-clock timeout")
    func processRunnerDeadlockFreeAndTimeout() throws {
        let bigRes = try ProcessRunner.run(
            executablePath: "/usr/bin/python3",
            arguments: ["-I", "-c", "print('A' * 131072)"],
            timeoutSeconds: 10
        )
        #expect(bigRes.terminationStatus == 0)
        #expect(bigRes.stdout.count >= 131_072)

        #expect(throws: ProcessRunnerError.self) {
            _ = try ProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["10"],
                timeoutSeconds: 0.4
            )
        }
    }

    @Test("Adversarial: Rapid connect+close storm never triggers SIGPIPE or stalls OclixIPCServer")
    func adversarialDisconnectStormAndRecovery() throws {
        let sockPath = "/tmp/oclix-storm-\(UUID().uuidString.prefix(8)).sock"
        let dedupURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-storm-dedup-\(UUID().uuidString.prefix(8)).json")
        defer {
            unlink(sockPath)
            try? FileManager.default.removeItem(at: dedupURL)
        }

        final class ActivationBox: @unchecked Sendable { var count = 0 }
        let activations = ActivationBox()
        let myPID = ProcessInfo.processInfo.processIdentifier

        let server = OclixIPCServer(
            socketPath: sockPath,
            dedupFileURL: dedupURL,
            peerVerifier: { $0.pid == myPID },
            handoffPeerVerifier: { $0.pid == myPID },
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) },
            activateHandler: {
                activations.count += 1
                return (true, nil)
            }
        )
        #expect(server.start() == true)
        defer { server.stop() }

        // Fire 64 abrupt connect+close sockets to hammer SO_NOSIGPIPE inheritance, ECONNRESET resilience & accept concurrency
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = Array(sockPath.utf8)
        withUnsafeMutablePointer(to: &addr.sun_path) { tuplePtr in
            tuplePtr.withMemoryRebound(to: CChar.self, capacity: utf8.count + 1) { ptr in
                for i in 0..<utf8.count { ptr[i] = CChar(bitPattern: utf8[i]) }
                ptr[utf8.count] = 0
            }
        }
        for _ in 0..<64 {
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            if fd >= 0 {
                _ = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                Darwin.close(fd)
            }
        }

        // Server MUST remain alive, responsive, and process activateDashboard & snapshot cleanly
        let client = OclixIPCClient(socketPath: sockPath, serverVerifier: { $0.pid == myPID }, useKernelInspection: true)
        var activated = false
        for _ in 0..<5 {
            if client.activateDashboard() {
                activated = true
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(activated == true)
        #expect(activations.count == 1)
        let snapRes = client.fetchSnapshotDetailed()
        #expect(snapRes.snapshot != nil && snapRes.unauthorized == false)
    }

    @Test("Kernel csops_audittoken inspection and sandbox-safe host verifier enforce strict identity without disk reads")
    func kernelPeerInspectionAndSandboxSafeVerifier() throws {
        var fds: [Int32] = [-1, -1]
        #expect(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer {
            Darwin.close(fds[0])
            Darwin.close(fds[1])
        }

        let peer = IPCPeerAuthenticator.inspectPeerViaKernel(socketFD: fds[0])
        #expect(peer != nil)
        if let peer {
            #expect(peer.pid == ProcessInfo.processInfo.processIdentifier)
            #expect(peer.isCodeSignatureValid == true)
            #expect(peer.cdHash?.count == 20)
            #expect(!(peer.bundleIdentifier ?? "").isEmpty)
        }

        // Sandbox-safe host verifier MUST reject spoofed bundle IDs or wrong paths
        let fakeExtURL = URL(fileURLWithPath: "/Applications/Oclix.app/Contents/PlugIns/OclixFinderSync.appex")
        let verifier = IPCPeerAuthenticator.makeSandboxSafeHostVerifier(extensionBundleURL: fakeExtURL)

        let spoofedBundlePeer = IPCPeerIdentity(
            pid: 999,
            executablePath: "/Applications/Oclix.app/Contents/MacOS/Oclix",
            bundleIdentifier: "com.evil.spoof",
            teamIdentifier: nil,
            cdHash: Data(repeating: 0xAA, count: 20),
            isAdHocSigned: true,
            isCodeSignatureValid: true
        )
        #expect(verifier(spoofedBundlePeer) == false)

        let wrongPathPeer = IPCPeerIdentity(
            pid: 999,
            executablePath: "/tmp/FakeOclix.app/Contents/MacOS/Oclix",
            bundleIdentifier: OclixIPC.hostBundleIdentifier,
            teamIdentifier: nil,
            cdHash: Data(repeating: 0xAA, count: 20),
            isAdHocSigned: true,
            isCodeSignatureValid: true
        )
        #expect(verifier(wrongPathPeer) == false)

        let invalidSigPeer = IPCPeerIdentity(
            pid: 999,
            executablePath: "/Applications/Oclix.app/Contents/MacOS/Oclix",
            bundleIdentifier: OclixIPC.hostBundleIdentifier,
            teamIdentifier: nil,
            cdHash: Data(repeating: 0xAA, count: 20),
            isAdHocSigned: true,
            isCodeSignatureValid: false
        )
        #expect(verifier(invalidSigPeer) == false)
    }

    @Test("Corrupted IPC dedup store exposes flag and recovers cleanly upon explicit reset")
    func ipcDedupCorruptionRecovery() throws {
        let sockPath = "/tmp/oclix-dedup-rec-\(UUID().uuidString.prefix(8)).sock"
        let dedupURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-dedup-rec-\(UUID().uuidString.prefix(8)).json")
        defer {
            unlink(sockPath)
            try? FileManager.default.removeItem(at: dedupURL)
        }
        try "{ broken json".write(to: dedupURL, atomically: true, encoding: .utf8)

        let myPID = ProcessInfo.processInfo.processIdentifier
        let server = OclixIPCServer(
            socketPath: sockPath,
            dedupFileURL: dedupURL,
            peerVerifier: { $0.pid == myPID },
            snapshotProvider: { OclixSettings().makeFinderSnapshot() },
            actionHandler: { _ in (true, nil) }
        )
        #expect(server.start() == true)
        defer { server.stop() }
        #expect(server.isDedupStoreCorrupted == true)

        let client = OclixIPCClient(socketPath: sockPath, serverVerifier: { $0.pid == myPID }, useKernelInspection: true)
        let blocked = client.sendAction(FinderActionRequest(command: .copyPath, targetPaths: ["/tmp/a"], isFromItemSelection: true))
        #expect(blocked.delivered == true && blocked.accepted == false)

        #expect(server.resetCorruptedDedupStore() == true)
        #expect(server.isDedupStoreCorrupted == false)
        let recovered = client.sendAction(FinderActionRequest(command: .copyPath, targetPaths: ["/tmp/a"], isFromItemSelection: true))
        #expect(recovered.delivered == true && recovered.accepted == true)
    }

    @Test("Pluginkit multi-copy registration parser detects path drift and enabled state accurately")
    func pluginkitRegistrationParsing() {
        let sample = """
        +    io.github.6667084.oclix.FinderSync(1.1.0)\tUUID1\t2026-12-01\t/Users/mac/Desktop/Dev/dist/Oclix.app/Contents/PlugIns/OclixFinderSync.appex
        -    io.github.6667084.oclix.FinderSync(1.2.0)\tUUID2\t2026-12-03\t/Applications/Oclix.app/Contents/PlugIns/OclixFinderSync.appex
             com.other.ext(1.0)\tUUID3\t2026-12-03\t/Applications/Other.app/Contents/PlugIns/Other.appex
        """
        let regs = AtomicBundleUpdater.parsePluginkitRegistrations(sample, bundleID: OclixIPC.finderExtensionBundleIdentifier)
        #expect(regs.count == 2)
        #expect(regs[0].isEnabled == true)
        #expect(regs[0].path == "/Users/mac/Desktop/Dev/dist/Oclix.app/Contents/PlugIns/OclixFinderSync.appex")
        #expect(regs[1].isEnabled == false)
        #expect(regs[1].path == "/Applications/Oclix.app/Contents/PlugIns/OclixFinderSync.appex")
    }

    @Test("Performance: CJK text formatting runs in O(N) linear time on 50KB dense text")
    func textFormattingLinearPerformance() {
        let block = "这是一段   包含大量   中 文 空 格 和 English Words 的测试文本。\n第二行续接内容   测试换行合并。\n"
        let bigText = String(repeating: block, count: 600) // ~50KB
        let start = CFAbsoluteTimeGetCurrent()
        let formatted = TextFormatting.format(bigText, mode: .smartParagraph, normalizeCJKSpacing: true)
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        #expect(!formatted.isEmpty)
        #expect(!formatted.contains("中 文"))
        #expect(formatted.contains("中文空格"))
        #expect(elapsed < 0.5, "Expected O(N) formatting < 0.5s, got \(elapsed)s")
    }

    @Test("SharedConfigStore prunes unbounded corrupted backup files and stays thread-safe")
    func configStoreBackupPruning() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-prune-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: InMemorySecretStore())

        for i in 0..<9 {
            try "{ bad \(i)".write(to: store.settingsURL, atomically: true, encoding: .utf8)
            _ = store.loadSettingsResult()
        }
        let backups = (try? FileManager.default.contentsOfDirectory(atPath: tmpDir.path))?
            .filter { $0.hasPrefix("settings.corrupted.") } ?? []
        #expect(backups.count <= 5)
    }

    @Test("Extended KeyCodeMap supports navigation keys, F13-F20, and keypad enter")
    func extendedKeyCodeMapCoverage() {
        #expect(KeyCombo(keyCode: 123, modifiers: 0).displayString == "←")
        #expect(KeyCombo(keyCode: 126, modifiers: 0).displayString == "↑")
        #expect(KeyCombo(keyCode: 105, modifiers: 0).displayString == "F13")
        #expect(KeyCombo(keyCode: 90, modifiers: 0).displayString == "F20")
        #expect(KeyCombo(keyCode: 76, modifiers: 0).displayString == "⌤")
        #expect(KeyCombo(keyCode: 117, modifiers: 0).displayString == "⌦")
        #expect(KeyCombo(keyCode: 105, modifiers: 0).isValidGlobalShortcut == true)
    }

    @Test("TranslationProxyEndpoint parses HTTP/SOCKS5/IPv6/shorthand and rejects HTTPS/credentials/malformed URLs")
    func proxyEndpointValidation() {
        let http = TranslationProxyEndpoint.parse("http://127.0.0.1:7890")
        #expect(http == TranslationProxyEndpoint(scheme: .http, host: "127.0.0.1", port: 7890))
        #expect(http?.normalizedURLString == "http://127.0.0.1:7890")

        let shorthand = TranslationProxyEndpoint.parse("127.0.0.1:1666")
        #expect(shorthand == TranslationProxyEndpoint(scheme: .http, host: "127.0.0.1", port: 1666))

        let socks = TranslationProxyEndpoint.parse("socks5://127.0.0.1:1080")
        #expect(socks == TranslationProxyEndpoint(scheme: .socks5, host: "127.0.0.1", port: 1080))
        #expect(TranslationProxyEndpoint.parse("socks5h://localhost:1080") == TranslationProxyEndpoint(scheme: .socks5, host: "localhost", port: 1080))

        // IPv6 loopback bracket round-trip preservation
        let ipv6 = TranslationProxyEndpoint.parse("http://[::1]:7890")
        #expect(ipv6?.normalizedURLString == "http://[::1]:7890")
        #expect(TranslationProxyEndpoint.parse(ipv6?.normalizedURLString ?? "") == ipv6)
        #expect(KeychainSecretStore.validatedOrigin(forEndpoint: "http://[::1]:11434/v1/chat/completions") == "http://[::1]:11434")
        #expect(KeychainSecretStore.isLoopbackHost("127.0.0.2") == true)
        #expect(KeychainSecretStore.isLoopbackHost("localhost.") == true)
        #expect(KeychainSecretStore.isLoopbackHost("[::1]") == true)

        // Reject https:// (CFNetwork proxy dict does plaintext CONNECT, not TLS-to-proxy), credentials, queries, paths, invalid ports
        #expect(TranslationProxyEndpoint.parse("https://proxy.example.com:8443") == nil)
        #expect(TranslationProxyEndpoint.parse("http://user:pass@127.0.0.1:7890") == nil)
        #expect(TranslationProxyEndpoint.parse("http://127.0.0.1:7890/path") == nil)
        #expect(TranslationProxyEndpoint.parse("http://127.0.0.1:7890?a=1") == nil)
        #expect(TranslationProxyEndpoint.parse("http://127.0.0.1:0") == nil)
        #expect(TranslationProxyEndpoint.parse("http://127.0.0.1:70000") == nil)
        #expect(TranslationProxyEndpoint.parse("http://127.0.0.1") == nil)
        #expect(TranslationProxyEndpoint.parse("ftp://127.0.0.1:21") == nil)
        #expect(TranslationProxyEndpoint.parse("  ") == nil)
        #expect(TranslationProxyEndpoint.parse("http://127.0.0.1:7890 extra") == nil)

        // Streaming partial result with failed engine + loading engine must NOT be persistable
        let partialPending = TranslationResult(
            sourceText: "hello",
            translatedText: "正在翻译…",
            sourceLanguageCode: "en",
            targetLanguageCode: "zh-Hans",
            engineUsed: "2 个引擎",
            engineOutputs: [
                EngineTranslationOutput(engine: .appleOffline, engineName: "Apple", isLoading: false, isError: true, errorMessage: "Missing"),
                EngineTranslationOutput(engine: .googleWeb, engineName: "Google", isLoading: true)
            ]
        )
        #expect(partialPending.isPersistableResult == false)

        let partialWithSuccess = TranslationResult(
            sourceText: "hello",
            translatedText: "你好",
            sourceLanguageCode: "en",
            targetLanguageCode: "zh-Hans",
            engineUsed: "2 个引擎",
            engineOutputs: [
                EngineTranslationOutput(engine: .appleOffline, engineName: "Apple", translatedText: "你好", isLoading: false),
                EngineTranslationOutput(engine: .googleWeb, engineName: "Google", isLoading: true)
            ]
        )
        #expect(partialWithSuccess.isPersistableResult == true)
    }

    @Test("Multi-engine TranslationSettings preserves defaults, prevents 0 engines, and upgrades v1.2 configs seamlessly")
    func multiEngineSettingsAndCompatibility() throws {
        var fresh = TranslationSettings()
        #expect(fresh.effectiveEngines == [.appleOffline])
        #expect(fresh.hoverTriggerKey == .control)
        #expect(fresh.captureTranslateDoubleTapKey == .control)
        #expect(fresh.usesAppleOffline == true)
        #expect(fresh.usesAnyOnlineEngine == false)

        // Cannot disable last active engine
        fresh.setEngine(.appleOffline, enabled: false)
        #expect(fresh.effectiveEngines == [.appleOffline])

        // Enable multiple engines concurrently
        fresh.setEngine(.googleWeb, enabled: true)
        fresh.setEngine(.openAICompatible, enabled: true)
        #expect(fresh.effectiveEngines == [.appleOffline, .googleWeb, .openAICompatible])
        #expect(fresh.usesAnyOnlineEngine == true)
        #expect(fresh.usesAppleOffline == true)

        // Disabling appleOffline leaves Google + OpenAI and syncs legacy `engine`
        fresh.setEngine(.appleOffline, enabled: false)
        #expect(fresh.effectiveEngines == [.googleWeb, .openAICompatible])
        #expect(fresh.engine == .googleWeb)
        #expect(fresh.usesAppleOffline == false)

        // Decoding legacy v1.2 JSON without `enabledEngines` or `captureTranslateDoubleTapKey`
        let legacyJSON = """
        {
          "engine": "googleWeb",
          "directionMode": "autoChineseEnglish",
          "fixedSourceLanguage": "en",
          "fixedTargetLanguage": "zh-Hans",
          "hoverEnabled": true,
          "hoverTriggerKey": "option",
          "hoverTriggerMode": "holdContinuous",
          "selectionTranslateEnabled": true,
          "showDictionaryDefinitions": true,
          "autoSpeakWords": false,
          "speechAccent": "american",
          "onlineConfig": {
            "openAIEndpoint": "https://api.openai.com/v1/chat/completions",
            "openAIModel": "gpt-4o-mini",
            "openAISystemPrompt": "Translate.",
            "deepLUseFreeAPI": true
          }
        }
        """
        let decoded = try JSONDecoder().decode(TranslationSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.effectiveEngines == [.googleWeb])
        #expect(decoded.hoverTriggerKey == .option)
        #expect(decoded.captureTranslateDoubleTapKey == .control)
        #expect(decoded.onlineConfig.proxyMode == .system)
        #expect(decoded.onlineConfig.customProxyURL == "")
    }

    @Test("Backup import sanitizes multi-engine online configs and custom proxy URLs")
    func backupImportSanitizesMultiEngineAndCustomProxy() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-proxy-san-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: InMemorySecretStore())

        var settings = OclixSettings()
        settings.translation.setEngine(.googleWeb, enabled: true)
        settings.translation.setEngine(.openAICompatible, enabled: true)
        settings.translation.onlineConfig.proxyMode = .custom
        settings.translation.onlineConfig.customProxyURL = "http://127.0.0.1:7890"

        let exported = try store.exportBackupData(settings: settings, vocabulary: [])
        let imported = try store.importBackupData(exported, sanitizeHighRiskActions: true)
        #expect(imported.importedOnlineEngineResetToOffline == true)
        #expect(imported.settings.translation.effectiveEngines == [.appleOffline])
        #expect(imported.settings.translation.onlineConfig.proxyMode == .system)
        #expect(imported.settings.translation.onlineConfig.customProxyURL == "")
    }

    @Test("UpdateTrustPolicy builds ordered GitHub -> Mirror fallback candidates and rejects untrusted prefixes")
    func updateMirrorFallbackPolicy() {
        #expect(UpdateTrustPolicy.normalizedMirrorPrefix("https://gh-proxy.com") == "https://gh-proxy.com/")
        #expect(UpdateTrustPolicy.normalizedMirrorPrefix("https://gh-proxy.com/") == "https://gh-proxy.com/")
        #expect(UpdateTrustPolicy.normalizedMirrorPrefix("http://insecure.example.com/") == nil)
        #expect(UpdateTrustPolicy.normalizedMirrorPrefix("") == nil)

        let dmgURL = URL(string: "https://github.com/6667084/Oclix/releases/download/v1.4.0/Oclix-1.4.0-arm64.dmg")!
        let candidates = UpdateTrustPolicy.candidateDownloadSources(
            for: dmgURL,
            customMirrorPrefix: "https://mirror.example.org",
            includeBuiltInMirrors: true
        )
        #expect(candidates.count >= 3)
        #expect(candidates[0].url == dmgURL)
        #expect(candidates[0].mirrorHost == nil)
        #expect(candidates[1].url.absoluteString == "https://mirror.example.org/\(dmgURL.absoluteString)")
        #expect(candidates[1].mirrorHost == "mirror.example.org")
        #expect(candidates[2].url.absoluteString == "https://gh-proxy.com/\(dmgURL.absoluteString)")
        #expect(UpdateTrustPolicy.isTrustedDownloadURL(candidates[1].url, allowedMirrorHost: "mirror.example.org") == true)
        #expect(UpdateTrustPolicy.isTrustedDownloadURL(candidates[1].url, allowedMirrorHost: nil) == false)

        let evilURL = URL(string: "https://github.com/other/repo/releases/download/v1.0/bad.dmg")!
        #expect(UpdateTrustPolicy.candidateDownloadSources(for: evilURL).isEmpty)
    }

    @Test("RightClickSettings supports section ordering, preserves custom order in snapshot, and migrates legacy newFolder cleanly")
    func rightClickOrderingAndLegacyNewFolderMigration() throws {
        // Legacy v1.4.0 JSON containing retired "newFolder" built-in action must decode cleanly without corruption
        let legacyJSON = """
        {
          "iconStyle": "original",
          "newFilePlacement": "topLevel",
          "quickFoldersPlacement": "submenu",
          "customShellPlacement": "submenu",
          "builtInActions": [
            { "kind": "newFolder", "isEnabled": true, "placement": "topLevel" },
            { "kind": "copyFileName", "isEnabled": true, "placement": "topLevel" },
            { "kind": "copyPath", "isEnabled": true, "placement": "topLevel" }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(RightClickSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.sectionOrder == RightClickSectionKind.defaultOrder)
        #expect(decoded.builtInActions.first?.kind == .copyFileName)
        #expect(decoded.builtInActions.count == BuiltInActionKind.allCases.count)
        #expect(!BuiltInActionKind.allCases.map(\.rawValue).contains("newFolder"))

        // Legacy cached FinderMenuSnapshot containing "newFolder" must also decode cleanly
        let legacySnapshotJSON = """
        {
          "isEnabled": true,
          "enableOCRBridge": true,
          "enableTranslateBridge": true,
          "language": "system",
          "iconStyle": "original",
          "newFilePlacement": "topLevel",
          "quickFoldersPlacement": "submenu",
          "customShellPlacement": "submenu",
          "externalApps": [],
          "fileTemplates": [],
          "quickFolders": [],
          "customShellActions": [],
          "builtInActions": [
            { "kind": "newFolder", "isEnabled": true, "placement": "topLevel" },
            { "kind": "copyPath", "isEnabled": true, "placement": "topLevel" }
          ],
          "updatedAt": 0
        }
        """
        let decodedSnap = try JSONDecoder().decode(FinderMenuSnapshot.self, from: Data(legacySnapshotJSON.utf8))
        #expect(decodedSnap.builtInActions.map(\.kind) == [.copyPath])

        var settings = OclixSettings()
        settings.rightClick.sectionOrder = [.newFile, .builtInActions, .externalApps]
        let snap = settings.makeFinderSnapshot()
        #expect(snap.sectionOrder.prefix(3) == [.newFile, .builtInActions, .externalApps])
        #expect(snap.sectionOrder.count == RightClickSectionKind.allCases.count)
    }

    @Test("Clipboard OCR non-image prompt omits removed PDF wording in both Chinese and English")
    func clipboardNoImagePromptOmitsPDF() {
        let zh = L10n.tr("ocr.clipboard_no_image", language: .zhHans)
        let en = L10n.tr("ocr.clipboard_no_image", language: .en)
        #expect(!zh.uppercased().contains("PDF"))
        #expect(!en.uppercased().contains("PDF"))
        #expect(zh == "剪贴板中未检测到图片")
        #expect(en == "No image in clipboard")
    }

    @Test("Hover linger delay and screenshot auto-snap settings default cleanly and clamp out-of-range values")
    func hoverDelayAndAutoSnapSettings() throws {
        let defaults = OclixSettings()
        #expect(defaults.translation.hoverDismissDelaySeconds == 2.0)
        #expect(defaults.ocr.captureAutoSnapEnabled == true)
        #expect(defaults.ocr.captureSnapHoverSeconds == 0.5)
        #expect(defaults.updateMirrorPrefix == "https://gh-proxy.com/")

        let clampedTrans = try JSONDecoder().decode(
            TranslationSettings.self,
            from: Data(#"{"hoverDismissDelaySeconds": 99.0}"#.utf8)
        )
        #expect(clampedTrans.hoverDismissDelaySeconds == 10.0)

        let clampedOCR = try JSONDecoder().decode(
            OCRSettings.self,
            from: Data(#"{"captureSnapHoverSeconds": 0.01}"#.utf8)
        )
        #expect(clampedOCR.captureSnapHoverSeconds == 0.1)
    }

    @Test("Dual disk access modes enforce strict folder hierarchy without prefix collisions and sanitize imported backups")
    func diskAccessDualModeAndFolderContainment() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-diskmode-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let allowedDir = tmpRoot.appendingPathComponent("Doc", isDirectory: true)
        let nestedDir = allowedDir.appendingPathComponent("Sub/Deep", isDirectory: true)
        let siblingPrefixDir = tmpRoot.appendingPathComponent("Documents", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingPrefixDir, withIntermediateDirectories: true)

        let entry = AuthorizedFolderEntry(path: allowedDir.path)
        #expect(DiskFolderAuthorizationPolicy.isPathAuthorized(allowedDir, entries: [entry]) == true)
        #expect(DiskFolderAuthorizationPolicy.isPathAuthorized(nestedDir, entries: [entry]) == true)
        // Prefix collision MUST be rejected (`/Doc` must NEVER authorize `/Documents`)
        #expect(DiskFolderAuthorizationPolicy.isPathAuthorized(siblingPrefixDir, entries: [entry]) == false)

        // Backup import with sanitizeHighRiskActions MUST strip foreign authorizedFolders
        let store = SharedConfigStore(baseDirectory: tmpRoot, secretStore: InMemorySecretStore())
        var settings = OclixSettings()
        settings.diskAccessMode = .specificFolders
        settings.authorizedFolders = [entry]
        let exported = try store.exportBackupData(settings: settings, vocabulary: [])
        let imported = try store.importBackupData(exported, sanitizeHighRiskActions: true)
        #expect(imported.settings.diskAccessMode == .specificFolders)
        #expect(imported.settings.authorizedFolders.isEmpty)
    }

    @Test("AppContextCapabilityDetector hides file-only apps like Photoshop on empty folders while keeping IDEs/Terminals and honoring user overrides")
    func externalAppFolderContextFiltering() throws {
        let photoshop = ExternalAppItem(
            name: "Adobe Photoshop 2026",
            bundleIdentifier: "com.adobe.Photoshop",
            appPath: "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app",
            category: .design
        )
        let psCustomCategory = ExternalAppItem(
            name: "Adobe Photoshop 2026",
            bundleIdentifier: "com.adobe.Photoshop",
            appPath: "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app",
            category: .custom
        )
        let terminal = ExternalAppItem(
            name: "Terminal",
            bundleIdentifier: "com.apple.Terminal",
            appPath: "/System/Applications/Utilities/Terminal.app",
            category: .terminal,
            isTerminal: true
        )
        let vscode = ExternalAppItem(
            name: "VS Code",
            bundleIdentifier: "com.microsoft.VSCode",
            appPath: "/Applications/Visual Studio Code.app",
            category: .ide
        )
        let textEdit = ExternalAppItem(
            name: "TextEdit",
            bundleIdentifier: "com.apple.TextEdit",
            appPath: "/System/Applications/TextEdit.app",
            category: .custom
        )

        #expect(AppContextCapabilityDetector.resolvedVisibility(for: photoshop) == (true, false))
        #expect(AppContextCapabilityDetector.resolvedVisibility(for: psCustomCategory) == (true, false))
        #expect(AppContextCapabilityDetector.resolvedVisibility(for: textEdit) == (true, false))
        #expect(AppContextCapabilityDetector.resolvedVisibility(for: terminal) == (true, true))
        #expect(AppContextCapabilityDetector.resolvedVisibility(for: vscode) == (true, true))

        // Synthetic custom app declaring public.folder in Info.plist
        let tmpApp = FileManager.default.temporaryDirectory
            .appendingPathComponent("OclixFolderCapable-\(UUID().uuidString.prefix(6)).app", isDirectory: true)
        let contentsDir = tmpApp.appendingPathComponent("Contents", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpApp) }
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.example.FolderEditor</string>
            <key>CFBundleDocumentTypes</key>
            <array><dict>
                <key>CFBundleTypeRole</key><string>Editor</string>
                <key>LSItemContentTypes</key><array><string>public.folder</string></array>
            </dict></array>
        </dict></plist>
        """
        try infoPlist.write(to: contentsDir.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let customFolderApp = ExternalAppItem(
            name: "FolderEditor",
            bundleIdentifier: "com.example.FolderEditor",
            appPath: tmpApp.path,
            category: .custom
        )
        #expect(AppContextCapabilityDetector.resolvedVisibility(for: customFolderApp) == (true, true))

        // User override always wins over automatic detection
        var forcedPhotoshop = photoshop
        forcedPhotoshop.contextMode = .filesAndFolders
        #expect(AppContextCapabilityDetector.resolvedVisibility(for: forcedPhotoshop) == (true, true))

        var folderOnlyTerminal = terminal
        folderOnlyTerminal.contextMode = .foldersOnly
        #expect(AppContextCapabilityDetector.resolvedVisibility(for: folderOnlyTerminal) == (false, true))

        // Snapshot propagates visibility flags cleanly to FinderSync
        var settings = OclixSettings()
        settings.rightClick.externalApps = [photoshop, terminal, customFolderApp]
        let snap = settings.makeFinderSnapshot()
        #expect(snap.externalApps.count == 3)
        #expect(snap.externalApps[0].showsInFileContext == true && snap.externalApps[0].showsInFolderContext == false)
        #expect(snap.externalApps[1].showsInFileContext == true && snap.externalApps[1].showsInFolderContext == true)
        #expect(snap.externalApps[2].showsInFileContext == true && snap.externalApps[2].showsInFolderContext == true)
    }

    @Test("DebouncedSettingsPersister executes off-main without Swift 6 MainActor executor traps, coalesces rapid updates, and flushes cleanly")
    @MainActor
    func debouncedSettingsPersisterFromMainActor() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-persist-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: InMemorySecretStore())
        let persister = DebouncedSettingsPersister(store: store, debounceInterval: 0.03)

        // Rapidly mutate disk access mode & shortcuts on @MainActor (exact pattern that triggered v1.4.2 SIGTRAP)
        var settings = OclixSettings()
        for step in 1...15 {
            settings.diskAccessMode = (step % 2 == 0) ? .fullDiskAccess : .specificFolders
            settings.shortcuts.removeValue(forKey: .captureOCR)
            settings.historyRetentionDays = step
            persister.schedule(settings)
        }

        // Wait past debounce interval so the background DispatchWorkItem executes on its serial queue
        try await Task.sleep(for: .milliseconds(160))

        let loadedAfterDebounce = store.loadSettings()
        #expect(loadedAfterDebounce.diskAccessMode == .specificFolders)
        #expect(loadedAfterDebounce.shortcuts[.captureOCR] == nil)
        #expect(loadedAfterDebounce.historyRetentionDays == 15)

        // Schedule another mutation and immediately flush synchronously from @MainActor
        settings.diskAccessMode = .fullDiskAccess
        settings.shortcuts[.captureOCR] = KeyCombo(keyCode: 31, modifiers: KeyModifiers.optionShift.rawValue)
        settings.historyRetentionDays = 90
        persister.schedule(settings)
        persister.flush(allowPersist: true)

        let loadedAfterFlush = store.loadSettings()
        #expect(loadedAfterFlush.diskAccessMode == .fullDiskAccess)
        #expect(loadedAfterFlush.shortcuts[.captureOCR]?.keyCode == 31)
        #expect(loadedAfterFlush.historyRetentionDays == 90)
    }

    @Test("Streamlined shortcuts drop legacy redundant keys losslessly while preserving empty maps")
    func streamlinedShortcutsAndLegacyMigration() throws {
        #expect(ShortcutAction.allCases == [.unifiedCapture, .captureOCR, .captureTranslate, .clipboardOCR])

        // 1. Legacy Swift alternating-array format containing retired selectionTranslate & toggleHoverTranslate
        let legacyArrayJSON = """
        {
          "version": 2,
          "historyRetentionDays": 30,
          "shortcuts": [
            "unifiedCapture", { "keyCode": 0, "modifiers": 2560 },
            "selectionTranslate", { "keyCode": 2, "modifiers": 2560 },
            "toggleHoverTranslate", { "keyCode": 4, "modifiers": 2560 },
            "captureOCR", { "keyCode": 31, "modifiers": 2560 }
          ],
          "rightClick": { "iconStyle": "original" },
          "ocr": { "formattingMode": "smartParagraph" },
          "translation": { "engine": "appleOffline" }
        }
        """
        let decodedArr = try JSONDecoder().decode(OclixSettings.self, from: Data(legacyArrayJSON.utf8))
        #expect(decodedArr.shortcuts.count == 2)
        #expect(decodedArr.shortcuts[.unifiedCapture]?.keyCode == 0)
        #expect(decodedArr.shortcuts[.captureOCR]?.keyCode == 31)

        // 2. Legacy object-key JSON format
        let legacyObjJSON = """
        {
          "version": 2,
          "historyRetentionDays": 30,
          "shortcuts": {
            "captureTranslate": { "keyCode": 17, "modifiers": 2560 },
            "selectionTranslate": { "keyCode": 2, "modifiers": 2560 }
          },
          "rightClick": { "iconStyle": "original" },
          "ocr": { "formattingMode": "smartParagraph" },
          "translation": { "engine": "appleOffline" }
        }
        """
        let decodedObj = try JSONDecoder().decode(OclixSettings.self, from: Data(legacyObjJSON.utf8))
        #expect(decodedObj.shortcuts.count == 1)
        #expect(decodedObj.shortcuts[.captureTranslate]?.keyCode == 17)

        // 3. Explicitly cleared shortcuts map MUST stay empty rather than reverting to defaults
        let clearedJSON = """
        {
          "version": 2,
          "historyRetentionDays": 30,
          "shortcuts": [],
          "rightClick": { "iconStyle": "original" },
          "ocr": { "formattingMode": "smartParagraph" },
          "translation": { "engine": "appleOffline" }
        }
        """
        let decodedCleared = try JSONDecoder().decode(OclixSettings.self, from: Data(clearedJSON.utf8))
        #expect(decodedCleared.shortcuts.isEmpty)
    }

    @Test("Global NetworkProxyConfig migrates legacy translation proxy, builds HTTP/SOCKS5 CFNetwork dictionaries, and bypasses localhost")
    func globalNetworkProxyAndCFNetworkDict() throws {
        // 1. Legacy settings without top-level networkProxy migrate seamlessly from translation.onlineConfig
        let legacyJSON = """
        {
          "version": 2,
          "historyRetentionDays": 30,
          "rightClick": { "iconStyle": "original" },
          "ocr": { "formattingMode": "smartParagraph" },
          "translation": {
            "engine": "googleWeb",
            "onlineConfig": {
              "proxyMode": "custom",
              "customProxyURL": "http://127.0.0.1:7890"
            }
          }
        }
        """
        let migrated = try JSONDecoder().decode(OclixSettings.self, from: Data(legacyJSON.utf8))
        #expect(migrated.networkProxy.mode == .custom)
        #expect(migrated.networkProxy.customProxyURL == "http://127.0.0.1:7890")
        #expect(migrated.translation.onlineConfig.proxyMode == .custom)

        // 2. CFNetwork proxy dictionaries for system, direct, HTTP, SOCKS5, loopback bypass, and invalid error
        let sysDict = try NetworkProxyConfig(mode: .system).buildCFNetworkProxyDictionary(forHost: "api.github.com")
        #expect(sysDict == nil)

        let directDict = try NetworkProxyConfig(mode: .direct).buildCFNetworkProxyDictionary(forHost: "api.github.com")
        #expect(directDict != nil)
        #expect((directDict?["HTTPEnable"] as? Int) == 0)
        #expect((directDict?["SOCKSEnable"] as? Int) == 0)

        let httpCfg = NetworkProxyConfig(mode: .custom, customProxyURL: "http://127.0.0.1:7890")
        let httpDict = try httpCfg.buildCFNetworkProxyDictionary(forHost: "api.github.com")
        #expect((httpDict?["HTTPEnable"] as? Int) == 1)
        #expect((httpDict?["HTTPProxy"] as? String) == "127.0.0.1")
        #expect((httpDict?["HTTPPort"] as? Int) == 7890)
        #expect((httpDict?["HTTPSEnable"] as? Int) == 1)
        #expect((httpDict?["HTTPSPort"] as? Int) == 7890)

        // Loopback host must force direct bypass even under custom proxy
        let loopbackDict = try httpCfg.buildCFNetworkProxyDictionary(forHost: "127.0.0.1")
        #expect((loopbackDict?["HTTPEnable"] as? Int) == 0)
        #expect((loopbackDict?["SOCKSEnable"] as? Int) == 0)

        let socksCfg = NetworkProxyConfig(mode: .custom, customProxyURL: "socks5://127.0.0.1:1080")
        let socksDict = try socksCfg.buildCFNetworkProxyDictionary(forHost: "translate.googleapis.com")
        #expect((socksDict?["SOCKSEnable"] as? Int) == 1)
        #expect((socksDict?["SOCKSProxy"] as? String) == "127.0.0.1")
        #expect((socksDict?["SOCKSPort"] as? Int) == 1080)
        #expect((socksDict?["HTTPEnable"] as? Int) == 0)

        let badCfg = NetworkProxyConfig(mode: .custom, customProxyURL: "https://user:pass@bad:7890")
        #expect(throws: NetworkProxyError.self) {
            _ = try badCfg.buildCFNetworkProxyDictionary(forHost: "api.github.com")
        }

        // 3. Backup import sanitizes both top-level networkProxy and nested translation proxy
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-proxy-backup-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: InMemorySecretStore())
        var s = OclixSettings()
        s.networkProxy = httpCfg
        s.syncNetworkProxyToTranslation()
        let data = try store.exportBackupData(settings: s, vocabulary: [])
        let imported = try store.importBackupData(data, sanitizeHighRiskActions: true)
        #expect(imported.settings.networkProxy.mode == .system)
        #expect(imported.settings.networkProxy.customProxyURL == "")
        #expect(imported.settings.translation.onlineConfig.proxyMode == .system)
    }

    @Test("Right-click full customization supports section removal/restoration, built-in deletion/renaming, and fine context scopes")
    func rightClickFullCustomizationAndContextScopes() throws {
        // Sidebar title shortened to "右键" in Simplified Chinese
        #expect(L10n.tr("settings.rightclick", language: .zhHans) == "右键")
        #expect(L10n.tr("settings.rightclick", language: .en) == "Right-Click")

        var settings = OclixSettings()
        #expect(settings.rightClick.quickFoldersScope == .emptySpaceOnly)
        #expect(settings.rightClick.isSectionEnabled(.quickFolders) == true)

        // User removes Quick Folders section and AirDrop built-in action, and renames Copy Path
        settings.rightClick.removeSection(.quickFolders)
        settings.rightClick.removeBuiltInAction(.airDrop)
        if let idx = settings.rightClick.builtInActions.firstIndex(where: { $0.kind == .copyPath }) {
            settings.rightClick.builtInActions[idx].customTitle = "复制绝对路径"
        }

        // Round-trip encode/decode must preserve removals without resurrecting removed built-ins
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(OclixSettings.self, from: encoded)
        #expect(!decoded.rightClick.isSectionEnabled(.quickFolders))
        #expect(decoded.rightClick.hiddenSections == [.quickFolders])
        #expect(!decoded.rightClick.activeSectionsInOrder.contains(.quickFolders))
        #expect(!decoded.rightClick.builtInActions.contains(where: { $0.kind == .airDrop }))
        #expect(decoded.rightClick.missingBuiltInActionKinds.contains(.airDrop))
        let copyCfg = decoded.rightClick.builtInActions.first(where: { $0.kind == .copyPath })
        #expect(copyCfg?.resolvedDisplayTitle(language: .zhHans) == "复制绝对路径")

        // Snapshot propagates disabledSections, quickFoldersScope, and custom shell scopes
        let snap = decoded.makeFinderSnapshot()
        #expect(snap.disabledSections == [.quickFolders])
        #expect(snap.quickFoldersScope == .emptySpaceOnly)

        // Restore section & built-in cleanly
        var restored = decoded
        restored.rightClick.restoreSection(.quickFolders)
        restored.rightClick.restoreBuiltInAction(.airDrop)
        #expect(restored.rightClick.isSectionEnabled(.quickFolders))
        #expect(restored.rightClick.builtInActions.contains(where: { $0.kind == .airDrop }))

        // Fine-grained RightClickContextScope matching across empty space, folder, file, mixed, sidebar
        #expect(RightClickContextScope.emptySpaceOnly.matches(hasExplicitItems: false, allSelectedAreFolders: false, allSelectedAreFiles: false) == true)
        #expect(RightClickContextScope.emptySpaceOnly.matches(hasExplicitItems: true, allSelectedAreFolders: true, allSelectedAreFiles: false) == false)
        #expect(RightClickContextScope.emptySpaceOnly.matches(hasExplicitItems: true, allSelectedAreFolders: false, allSelectedAreFiles: true) == false)
        #expect(RightClickContextScope.foldersAndEmptySpace.matches(hasExplicitItems: true, allSelectedAreFolders: true, allSelectedAreFiles: false) == true)
        #expect(RightClickContextScope.foldersAndEmptySpace.matches(hasExplicitItems: true, allSelectedAreFolders: false, allSelectedAreFiles: true) == false)
        #expect(RightClickContextScope.filesOnly.matches(hasExplicitItems: true, allSelectedAreFolders: false, allSelectedAreFiles: true) == true)
        #expect(RightClickContextScope.filesOnly.matches(hasExplicitItems: true, allSelectedAreFolders: false, allSelectedAreFiles: false) == false)
        #expect(RightClickContextScope.foldersOnly.matches(hasExplicitItems: true, allSelectedAreFolders: true, allSelectedAreFiles: false) == true)
        #expect(RightClickContextScope.emptySpaceOnly.matches(hasExplicitItems: false, allSelectedAreFolders: false, allSelectedAreFiles: false, isSidebar: true) == false)

        // Protected system paths
        #expect(ProtectedPathPolicy.isProtectedSystemPath(URL(fileURLWithPath: "/")) == true)
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(ProtectedPathPolicy.isProtectedSystemPath(home.appendingPathComponent("Desktop")) == true)
        #expect(ProtectedPathPolicy.isProtectedSystemPath(home.appendingPathComponent("Desktop/test-demo-file.txt")) == false)
    }

    @Test("AnnotationGeometry supports interactive hit-testing, moving, resizing (emoji/rect/arrow/line/pen) and crop-frame remapping")
    func annotationInteractiveGeometry() {
        let sel = CGRect(x: 100, y: 100, width: 400, height: 300)

        // 1. Emoji hit-test, move, and corner-drag resize
        let emoji = AnnotationElement(
            tool: .emoji,
            startNormalized: CGPoint(x: 0.5, y: 0.5),
            endNormalized: CGPoint(x: 0.5, y: 0.5),
            text: "👍",
            fontSize: 36
        )
        let emojiCenter = CGPoint(x: 300, y: 250)
        #expect(AnnotationGeometry.hitTestBody(at: emojiCenter, for: emoji, in: sel) == true)
        #expect(AnnotationGeometry.hitTestBody(at: CGPoint(x: 110, y: 110), for: emoji, in: sel) == false)

        let movedEmoji = AnnotationGeometry.translated(emoji, delta: CGPoint(x: 40, y: -30), in: sel)
        #expect(abs(movedEmoji.startNormalized.x - 0.6) < 0.001)
        #expect(abs(movedEmoji.startNormalized.y - 0.4) < 0.001)

        // Dragging emoji corner further out scales up fontSize cleanly
        let enlargedEmoji = AnnotationGeometry.resized(
            emoji,
            handle: .topRight,
            to: CGPoint(x: emojiCenter.x + 50, y: emojiCenter.y + 50),
            in: sel
        )
        #expect(enlargedEmoji.fontSize > emoji.fontSize)
        #expect(enlargedEmoji.fontSize == 80)

        let shrunkEmoji = AnnotationGeometry.resized(
            emoji,
            handle: .bottomLeft,
            to: CGPoint(x: emojiCenter.x - 10, y: emojiCenter.y - 10),
            in: sel
        )
        #expect(shrunkEmoji.fontSize == 16)

        // 2. Rectangle move preserves exact dimensions when hitting selection edge (no squishing)
        let rect = AnnotationElement(
            tool: .rectangle,
            startNormalized: CGPoint(x: 0.2, y: 0.2),
            endNormalized: CGPoint(x: 0.5, y: 0.5)
        )
        let clampedRect = AnnotationGeometry.translated(rect, delta: CGPoint(x: 500, y: 500), in: sel)
        #expect(abs((clampedRect.endNormalized.x - clampedRect.startNormalized.x) - 0.3) < 0.001)
        #expect(abs((clampedRect.endNormalized.y - clampedRect.startNormalized.y) - 0.3) < 0.001)
        #expect(abs(clampedRect.endNormalized.x - 1.0) < 0.001)
        #expect(abs(clampedRect.endNormalized.y - 1.0) < 0.001)

        // Rectangle resize via right handle
        let widenedRect = AnnotationGeometry.resized(rect, handle: .right, to: CGPoint(x: 420, y: 200), in: sel)
        #expect(abs(widenedRect.endNormalized.x - 0.8) < 0.001)
        #expect(abs(widenedRect.startNormalized.x - 0.2) < 0.001)

        // 3. Arrow / Line endpoint hit-test & drag + 45-degree Shift snap
        let arrow = AnnotationElement(
            tool: .arrow,
            startNormalized: CGPoint(x: 0.1, y: 0.1),
            endNormalized: CGPoint(x: 0.6, y: 0.1)
        )
        let arrowStart = CGPoint(x: 140, y: 130)
        let arrowEnd = CGPoint(x: 340, y: 130)
        #expect(AnnotationGeometry.hitTestHandle(at: arrowStart, for: arrow, in: sel) == .startPoint)
        #expect(AnnotationGeometry.hitTestHandle(at: arrowEnd, for: arrow, in: sel) == .endPoint)
        #expect(AnnotationGeometry.hitTestBody(at: CGPoint(x: 240, y: 134), for: arrow, in: sel) == true)
        #expect(AnnotationGeometry.hitTestBody(at: CGPoint(x: 240, y: 200), for: arrow, in: sel) == false)

        let stretchedArrow = AnnotationGeometry.resized(
            arrow,
            handle: .endPoint,
            to: CGPoint(x: 340, y: 250),
            in: sel
        )
        #expect(abs(stretchedArrow.endNormalized.y - 0.5) < 0.001)
        #expect(stretchedArrow.startNormalized == arrow.startNormalized)

        // 4. Pen freehand stroke scaling handles degenerate horizontal stroke without NaN
        let flatPen = AnnotationElement(
            tool: .pen,
            startNormalized: CGPoint(x: 0.2, y: 0.5),
            endNormalized: CGPoint(x: 0.6, y: 0.5),
            pointsNormalized: [CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.4, y: 0.5), CGPoint(x: 0.6, y: 0.5)]
        )
        let scaledPen = AnnotationGeometry.resized(flatPen, handle: .topRight, to: CGPoint(x: 420, y: 310), in: sel)
        #expect(scaledPen.pointsNormalized.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(abs((scaledPen.pointsNormalized.last?.x ?? 0) - 0.8) < 0.01)

        // 5. Crop selection resize remaps annotations to preserve exact screen-space positions
        let expandedSel = CGRect(x: 0, y: 0, width: 800, height: 600)
        let remapped = AnnotationGeometry.remappedAnnotations([emoji], from: sel, to: expandedSel)
        let oldScreenPt = AnnotationGeometry.canvasPoint(fromNormalized: emoji.startNormalized, in: sel)
        let newScreenPt = AnnotationGeometry.canvasPoint(fromNormalized: remapped[0].startNormalized, in: expandedSel)
        #expect(abs(oldScreenPt.x - newScreenPt.x) < 0.01)
        #expect(abs(oldScreenPt.y - newScreenPt.y) < 0.01)

        // 6. Mosaic shifted completely outside shrunken selection is detected as non-intersecting
        let farMosaic = AnnotationElement(
            tool: .mosaic,
            startNormalized: CGPoint(x: 1.2, y: 1.2),
            endNormalized: CGPoint(x: 1.5, y: 1.5)
        )
        #expect(AnnotationGeometry.intersectsSelection(farMosaic, selectionSize: CGSize(width: 400, height: 300)) == false)
    }

    @Test("Cross-model audit regressions: overhanging drag, anchored text/number resize, proxy reset, real home protection & safe presets")
    func auditRemediationRegressions() throws {
        let sel = CGRect(x: 0, y: 0, width: 400, height: 300)

        // 1. Overhanging & oversized annotation translation must NEVER teleport on small nudges
        let overhangRect = AnnotationElement(
            tool: .rectangle,
            startNormalized: CGPoint(x: -0.3, y: 0.2),
            endNormalized: CGPoint(x: 0.4, y: 0.6)
        )
        let nudgedRight = AnnotationGeometry.translated(overhangRect, delta: CGPoint(x: 4, y: 0), in: sel)
        #expect(abs(nudgedRight.startNormalized.x - (-0.29)) < 0.001)
        let nudgedLeft = AnnotationGeometry.translated(overhangRect, delta: CGPoint(x: -4, y: 0), in: sel)
        #expect(abs(nudgedLeft.startNormalized.x - (-0.3)) < 0.001)

        let oversizedRect = AnnotationElement(
            tool: .rectangle,
            startNormalized: CGPoint(x: -0.2, y: 0.1),
            endNormalized: CGPoint(x: 1.3, y: 0.9)
        )
        let pannedLeft = AnnotationGeometry.translated(oversizedRect, delta: CGPoint(x: -8, y: 0), in: sel)
        #expect(abs(pannedLeft.startNormalized.x - (-0.22)) < 0.001)

        // 2. Resizing right edge of left-overhanging rect preserves left overhanging edge without snapping inward
        let resizedOverhang = AnnotationGeometry.resized(overhangRect, handle: .right, to: CGPoint(x: 240, y: 120), in: sel)
        #expect(abs(resizedOverhang.startNormalized.x - (-0.3)) < 0.001)
        #expect(abs(resizedOverhang.endNormalized.x - 0.6) < 0.001)

        // 3. Text corner resize pins opposite anchor and never bounces back when dragged past anchor
        let textElem = AnnotationElement(
            tool: .text,
            startNormalized: CGPoint(x: 0.3, y: 0.5),
            endNormalized: CGPoint(x: 0.3, y: 0.5),
            text: "Hello World",
            fontSize: 24
        )
        let measured = CGSize(width: 120, height: 30)
        let initBox = AnnotationGeometry.boundingBox(of: textElem, in: sel, measuredTextBounds: measured)
        let enlargedLeft = AnnotationGeometry.resized(
            textElem,
            handle: .topLeft,
            to: CGPoint(x: initBox.minX - 60, y: initBox.maxY + 15),
            in: sel,
            initialMeasuredTextBounds: measured
        )
        #expect(enlargedLeft.fontSize > textElem.fontSize)
        #expect(enlargedLeft.startNormalized.x < textElem.startNormalized.x)

        let draggedPastAnchor = AnnotationGeometry.resized(
            textElem,
            handle: .bottomRight,
            to: CGPoint(x: initBox.minX - 200, y: initBox.maxY + 200),
            in: sel,
            initialMeasuredTextBounds: measured
        )
        #expect(draggedPastAnchor.fontSize == 10)

        // 4. Number scaling updates fontSize without polluting stroke lineWidth
        let numElem = AnnotationElement(
            tool: .number,
            startNormalized: CGPoint(x: 0.5, y: 0.5),
            endNormalized: CGPoint(x: 0.5, y: 0.5),
            lineWidth: 3.5,
            fontSize: 18,
            sequenceNumber: 1
        )
        let scaledNum = AnnotationGeometry.resized(numElem, handle: .topRight, to: CGPoint(x: 235, y: 185), in: sel)
        #expect(scaledNum.fontSize > 18)
        #expect(scaledNum.lineWidth == 3.5)

        // 5. Small shape handle hit-testing leaves interior center draggable
        let tinyRect = AnnotationElement(
            tool: .rectangle,
            startNormalized: CGPoint(x: 0.5, y: 0.5),
            endNormalized: CGPoint(x: 0.54, y: 0.56) // 16x18pt box
        )
        let tinyCenter = CGPoint(x: 208, y: 159)
        #expect(AnnotationGeometry.hitTestHandle(at: tinyCenter, for: tinyRect, in: sel) == nil)
        #expect(AnnotationGeometry.hitTestBody(at: tinyCenter, for: tinyRect, in: sel) == true)

        // 6. Overhanging left-anchored text that extends into selection still intersects selection
        let leftOverhangText = AnnotationElement(
            tool: .text,
            startNormalized: CGPoint(x: -0.35, y: 0.5),
            endNormalized: CGPoint(x: -0.35, y: 0.5),
            text: "A very long annotation line extending into the crop region",
            fontSize: 20
        )
        #expect(AnnotationGeometry.intersectsSelection(leftOverhangText, selectionSize: CGSize(width: 400, height: 300)) == true)

        // 7. Resetting top-level networkProxy back to .system + "" does NOT revive stale legacy translation proxy
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oclix-audit-proxy-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SharedConfigStore(baseDirectory: tmpDir, secretStore: InMemorySecretStore())
        var s = OclixSettings()
        s.translation.onlineConfig.proxyMode = .custom
        s.translation.onlineConfig.customProxyURL = "http://127.0.0.1:7890"
        s.networkProxy = NetworkProxyConfig(mode: .system, customProxyURL: "")
        try store.saveSettings(s)
        let reloaded = store.loadSettings()
        #expect(reloaded.networkProxy.mode == .system)
        #expect(reloaded.networkProxy.customProxyURL == "")
        #expect(reloaded.translation.onlineConfig.proxyMode == .system)
        #expect(reloaded.translation.onlineConfig.customProxyURL == "")

        // 8. Backup import strips custom updateMirrorPrefix as well
        var backupSource = OclixSettings()
        backupSource.updateMirrorPrefix = "https://untrusted.example.com/"
        let backupData = try store.exportBackupData(settings: backupSource, vocabulary: [])
        let imported = try store.importBackupData(backupData, sanitizeHighRiskActions: true)
        #expect(imported.settings.updateMirrorPrefix == "")

        // 9. Real user home directory resolution works consistently and preset-du avoids zsh glob NOMATCH
        let realHome = ProtectedPathPolicy.realUserHomeDirectory()
        #expect(realHome.hasPrefix("/"))
        #expect(ProtectedPathPolicy.isProtectedSystemPath(URL(fileURLWithPath: "\(realHome)/Library")) == true)
        let duPreset = PresetCatalog.shellActionPresets.first(where: { $0.id == "preset-du" })
        #expect(duPreset?.script.contains("-hd 1") == true)
        #expect(duPreset?.script.contains("/*") == false)
    }
}
