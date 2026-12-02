import Foundation

public enum HistoryRecordKind: String, Codable, CaseIterable, Sendable {
    case ocr
    case qrCode
    case translation
}

public struct HistoryRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: HistoryRecordKind
    public var sourceText: String
    public var resultText: String?
    public var sourceLanguage: String?
    public var targetLanguage: String?
    public var origin: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: HistoryRecordKind,
        sourceText: String,
        resultText: String? = nil,
        sourceLanguage: String? = nil,
        targetLanguage: String? = nil,
        origin: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.sourceText = sourceText
        self.resultText = resultText
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.origin = origin
        self.createdAt = createdAt
    }
}

public struct VocabularyEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var word: String
    public var phonetic: String?
    public var translation: String
    public var definitionSummary: String
    public var contextSentence: String?
    public var sourceLanguage: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        word: String,
        phonetic: String? = nil,
        translation: String,
        definitionSummary: String = "",
        contextSentence: String? = nil,
        sourceLanguage: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.word = word
        self.phonetic = phonetic
        self.translation = translation
        self.definitionSummary = definitionSummary
        self.contextSentence = contextSentence
        self.sourceLanguage = sourceLanguage
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, word, phonetic, translation, definitionSummary, contextSentence, sourceLanguage, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        word = try c.decode(String.self, forKey: .word)
        phonetic = try c.decodeIfPresent(String.self, forKey: .phonetic)
        translation = try c.decode(String.self, forKey: .translation)
        definitionSummary = try c.decodeIfPresent(String.self, forKey: .definitionSummary) ?? ""
        contextSentence = try c.decodeIfPresent(String.self, forKey: .contextSentence)
        sourceLanguage = try c.decodeIfPresent(String.self, forKey: .sourceLanguage)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

public enum VocabularyExportFormat: String, CaseIterable, Sendable {
    case txt
    case csv
    case ankiTSV

    public var fileExtension: String {
        switch self {
        case .txt: return "txt"
        case .csv: return "csv"
        case .ankiTSV: return "tsv"
        }
    }
}

public enum VocabularyExporter {
    public static func export(_ entries: [VocabularyEntry], format: VocabularyExportFormat) -> String {
        switch format {
        case .txt:
            return entries.map { entry in
                var parts = [entry.word]
                if let p = entry.phonetic, !p.isEmpty { parts.append(p) }
                parts.append("— \(entry.translation)")
                if !entry.definitionSummary.isEmpty {
                    parts.append("(\(entry.definitionSummary))")
                }
                return parts.joined(separator: " ")
            }.joined(separator: "\n")

        case .csv:
            var lines = ["word,phonetic,translation,definition,context,source_language,created_at"]
            let formatter = ISO8601DateFormatter()
            for entry in entries {
                let fields = [
                    entry.word,
                    entry.phonetic ?? "",
                    entry.translation,
                    entry.definitionSummary,
                    entry.contextSentence ?? "",
                    entry.sourceLanguage ?? "",
                    formatter.string(from: entry.createdAt)
                ].map(escapeCSV)
                lines.append(fields.joined(separator: ","))
            }
            return lines.joined(separator: "\n")

        case .ankiTSV:
            // Anki format: Front \t Back \t Tags (HTML-escaped so untrusted OCR text cannot inject HTML/JS)
            return entries.map { entry in
                let front = sanitizeTSV(escapeHTML(entry.word))
                var backParts: [String] = []
                if let p = entry.phonetic, !p.isEmpty { backParts.append(escapeHTML(p)) }
                backParts.append(escapeHTML(entry.translation))
                if !entry.definitionSummary.isEmpty { backParts.append(escapeHTML(entry.definitionSummary)) }
                if let ctx = entry.contextSentence, !ctx.isEmpty { backParts.append("Ex: \(escapeHTML(ctx))") }
                let back = sanitizeTSV(backParts.joined(separator: "<br>"))
                return "\(front)\t\(back)\tOclix"
            }.joined(separator: "\n")
        }
    }

    /// Escapes a CSV field and neutralizes spreadsheet formula injection (`=`, `+`, `-`, `@`, tab, CR).
    public static func escapeCSV(_ value: String) -> String {
        var safe = value
        let trimmedLeading = value.drop(while: { $0 == " " || $0 == "\t" })
        if let first = trimmedLeading.first,
           first == "=" || first == "+" || first == "-" || first == "@" || value.hasPrefix("\t") || value.hasPrefix("\r") {
            safe = "'" + safe
        }
        let needsQuotes = safe.contains(",") || safe.contains("\"") || safe.contains("\n") || safe.contains("\r")
        let escaped = safe.replacingOccurrences(of: "\"", with: "\"\"")
        return needsQuotes ? "\"\(escaped)\"" : escaped
    }

    public static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func sanitizeTSV(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
