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
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        word: String,
        phonetic: String? = nil,
        translation: String,
        definitionSummary: String = "",
        contextSentence: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.word = word
        self.phonetic = phonetic
        self.translation = translation
        self.definitionSummary = definitionSummary
        self.contextSentence = contextSentence
        self.createdAt = createdAt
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
            var lines = ["word,phonetic,translation,definition,context,created_at"]
            let formatter = ISO8601DateFormatter()
            for entry in entries {
                let fields = [
                    entry.word,
                    entry.phonetic ?? "",
                    entry.translation,
                    entry.definitionSummary,
                    entry.contextSentence ?? "",
                    formatter.string(from: entry.createdAt)
                ].map(escapeCSV)
                lines.append(fields.joined(separator: ","))
            }
            return lines.joined(separator: "\n")

        case .ankiTSV:
            // Anki format: Front \t Back \t Tags
            return entries.map { entry in
                let front = sanitizeTSV(entry.word)
                var backParts: [String] = []
                if let p = entry.phonetic, !p.isEmpty { backParts.append(p) }
                backParts.append(entry.translation)
                if !entry.definitionSummary.isEmpty { backParts.append(entry.definitionSummary) }
                if let ctx = entry.contextSentence, !ctx.isEmpty { backParts.append("Ex: \(ctx)") }
                let back = sanitizeTSV(backParts.joined(separator: "<br>"))
                return "\(front)\t\(back)\tOclix"
            }.joined(separator: "\n")
        }
    }

    private static func escapeCSV(_ value: String) -> String {
        let needsQuotes = value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r")
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        return needsQuotes ? "\"\(escaped)\"" : escaped
    }

    private static func sanitizeTSV(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
