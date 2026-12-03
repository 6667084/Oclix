import CoreServices
import Foundation
import NaturalLanguage
import OclixCore

public enum DictionaryService {
    /// Serializes macOS Dictionary Services calls (`DCSCopyTextDefinition` is not thread-safe under concurrent calls).
    private static let dcsLock = NSLock()

    /// Looks up a single word offline using macOS built-in Dictionary Services (`DCSCopyTextDefinition`).
    public static func lookupWord(_ word: String) -> DictionaryEntry? {
        let cleaned = word.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        guard !cleaned.isEmpty, cleaned.count <= 48 else { return nil }

        let range = CFRangeMake(0, cleaned.utf16.count)
        dcsLock.lock()
        let unmanaged = DCSCopyTextDefinition(nil, cleaned as CFString, range)
        dcsLock.unlock()
        guard let unmanaged else {
            return nil
        }
        let raw = unmanaged.takeRetainedValue() as String
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return DictionaryParser.parse(word: cleaned, rawDefinition: raw)
    }

    /// Detects the dominant language code (`zh-Hans`, `zh-Hant`, `en`, `ja`, `ko`, etc.) offline via NaturalLanguage.
    public static func detectLanguageCode(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        if let dominant = recognizer.dominantLanguage {
            switch dominant {
            case .simplifiedChinese: return "zh-Hans"
            case .traditionalChinese: return "zh-Hant"
            case .english: return "en"
            case .japanese: return "ja"
            case .korean: return "ko"
            case .french: return "fr"
            case .german: return "de"
            case .spanish: return "es"
            case .italian: return "it"
            case .portuguese: return "pt"
            case .russian: return "ru"
            case .arabic: return "ar"
            case .thai: return "th"
            case .vietnamese: return "vi"
            default: break
            }
        }

        return TextFormatting.containsMajorityCJK(trimmed) ? "zh-Hans" : "en"
    }
}
