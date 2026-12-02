import Foundation
import Testing
@testable import OclixCore

@Suite("OclixCore Tests")
struct OclixCoreTests {
    @Test("Bilingual localization has zero missing keys in zh-Hans and en")
    func localizationParity() {
        let missing = L10n.missingKeys
        #expect(missing.missingInZh.isEmpty)
        #expect(missing.missingInEn.isEmpty)
        #expect(L10n.tr("app.name", language: .zhHans) == "Oclix")
        #expect(L10n.tr("menu.capture_ocr", language: .zhHans) == "截图 OCR 识别")
        #expect(L10n.tr("menu.capture_ocr", language: .en) == "Capture & OCR Text")
    }

    @Test("Smart CJK/PDF paragraph joining removes hard breaks and spurious CJK spaces")
    func smartParagraphFormatting() {
        let raw = """
        这是一段从 PDF 截取的
        中 文 测试文本，包含了
        英文 recog-
        nition 换行。

        1. 第一条要点
        2. 第二条要点
        """
        let formatted = TextFormatting.format(raw, mode: .smartParagraph, normalizeCJKSpacing: true)
        #expect(formatted.contains("这是一段从 PDF 截取的中文测试文本，包含了英文 recognition 换行。"))
        #expect(formatted.contains("1. 第一条要点"))
        #expect(formatted.contains("2. 第二条要点"))
    }

    @Test("CJK majority detection identifies translation direction reliably")
    func cjkDirectionDetection() {
        #expect(TextFormatting.containsMajorityCJK("这是中文句子 with Apple SDK"))
        #expect(!TextFormatting.containsMajorityCJK("ScreenCaptureKit captures display frames cleanly."))
        #expect(TextFormatting.isLikelySingleWord("serendipity"))
        #expect(!TextFormatting.isLikelySingleWord("hello world"))
    }

    @Test("Dictionary parser extracts phonetics and POS-grouped senses")
    func dictionaryParsing() {
        let sample = """
        ephemeral |ɪˈfɛmərəl|
        adjective lasting for a very short time: fashions are ephemeral.
        noun an ephemeral plant or insect.
        """
        let entry = DictionaryParser.parse(word: "ephemeral", rawDefinition: sample)
        #expect(entry.phonetic == "|ɪˈfɛmərəl|")
        #expect(entry.senses.count == 2)
        #expect(entry.senses[0].partOfSpeech == "adj.")
        #expect(entry.senses[1].partOfSpeech == "n.")
    }

    @Test("Multi-display mixed-DPI coordinate mapping handles negative secondary displays")
    func multiDisplayMapping() {
        // Secondary 2x Retina screen placed to the left of primary screen: x = -1920, y = 0, w = 1920, h = 1080
        let display = Rect2D(x: -1920, y: 0, width: 1920, height: 1080)
        // Selection near top-left of that secondary screen in AppKit coordinates
        let selection = Rect2D(x: -1820, y: 880, width: 200, height: 100)
        let px = ScreenCoordinateMapper.appKitSelectionToDisplayPixels(
            selectionInAppKit: selection,
            displayFrameInAppKit: display,
            backingScaleFactor: 2.0
        )
        #expect(px == Rect2D(x: 200, y: 200, width: 400, height: 200))
    }

    @Test("Popup clamping keeps floating cards inside visible frame near right/bottom edges")
    func popupEdgeClamping() {
        let visible = Rect2D(x: 0, y: 0, width: 1440, height: 900)
        let origin = ScreenCoordinateMapper.clampPopupOrigin(
            anchorInAppKit: Point2D(x: 1420, y: 30),
            popupSize: (width: 320, height: 220),
            visibleFrame: visible,
            margin: 12
        )
        #expect(origin.x >= 12 && origin.x + 320 <= 1440 - 12)
        #expect(origin.y >= 12 && origin.y + 220 <= 900 - 12)
    }

    @Test("Vocabulary exports TXT, CSV, and Anki TSV formats properly")
    func vocabExportFormats() {
        let items = [
            VocabularyEntry(
                word: "resilient",
                phonetic: "/rɪˈzɪliənt/",
                translation: "有弹性的；能迅速恢复的",
                definitionSummary: "adj. able to withstand or recover quickly",
                contextSentence: "Build a resilient, offline-first app."
            )
        ]
        let txt = VocabularyExporter.export(items, format: .txt)
        let csv = VocabularyExporter.export(items, format: .csv)
        let tsv = VocabularyExporter.export(items, format: .ankiTSV)

        #expect(txt.contains("resilient /rɪˈzɪliənt/ — 有弹性的"))
        #expect(csv.contains("\"Build a resilient, offline-first app.\""))
        #expect(tsv.contains("resilient\t") && tsv.hasSuffix("\tOclix"))
    }

    @Test("Shortcut conflict detector flags WeChat and macOS screenshot shortcuts")
    func shortcutConflictDetection() {
        let wechat = KeyCombo(keyCode: 0, modifiers: KeyModifiers.controlCommand.rawValue)
        #expect(wechat.knownExternalConflict(language: .zhHans)?.contains("微信") == true)

        let defaultOCR = ShortcutAction.captureOCR.defaultCombo
        #expect(defaultOCR.displayString == "⌥⇧O")
        #expect(defaultOCR.knownExternalConflict(language: .zhHans) == nil)
    }

    @Test("SharedConfigStore persists settings and round-trips JSON backups")
    func configStoreBackupRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("oclix-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = SharedConfigStore(baseDirectory: tmp)
        var settings = OclixSettings()
        settings.language = .en
        settings.showDockIcon = true
        settings.ocr.customWords.append("ScreenCaptureKit")
        try store.saveSettings(settings)

        let loaded = store.loadSettings()
        #expect(loaded.language == .en)
        #expect(loaded.showDockIcon == true)
        #expect(loaded.ocr.customWords.contains("ScreenCaptureKit"))

        let vocab = [VocabularyEntry(word: "swift", translation: "迅速的")]
        let backupData = try store.exportBackupData(settings: loaded, vocabulary: vocab)
        let restored = try store.importBackupData(backupData)
        #expect(restored.settings == loaded)
        #expect(restored.vocabulary.count == 1)
    }
}
