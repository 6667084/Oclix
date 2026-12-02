import Foundation

public enum DictionaryParser {
    private static let posPatterns: [(marker: String, label: String)] = [
        ("noun", "n."),
        ("verb", "v."),
        ("adjective", "adj."),
        ("adverb", "adv."),
        ("preposition", "prep."),
        ("conjunction", "conj."),
        ("pronoun", "pron."),
        ("exclamation", "int."),
        ("interjection", "int."),
        ("determiner", "det."),
        ("vt.", "vt."),
        ("vi.", "vi."),
        ("n.", "n."),
        ("v.", "v."),
        ("adj.", "adj."),
        ("adv.", "adv."),
        ("prep.", "prep."),
        ("conj.", "conj."),
        ("pron.", "pron."),
        ("名词", "n."),
        ("动词", "v."),
        ("形容词", "adj."),
        ("副词", "adv."),
        ("介词", "prep."),
        ("连词", "conj.")
    ]

    /// Parses raw text from macOS Dictionary Services (`DCSCopyTextDefinition`) into structured phonetics and POS-grouped senses.
    public static func parse(word: String, rawDefinition: String) -> DictionaryEntry {
        let cleaned = rawDefinition
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let phonetic = extractPhonetic(from: cleaned)
        let senses = extractSenses(from: cleaned, word: word)

        let summary = cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .prefix(240)

        return DictionaryEntry(
            word: word,
            phonetic: phonetic,
            senses: senses,
            rawSummary: String(summary)
        )
    }

    public static func extractPhonetic(from text: String) -> String? {
        // Matches /ˈæpəl/ or |ˈæpəl| or [ˈæpəl]
        let patterns = [
            #"/[^/\n]{1,42}/"#,
            #"\|[^\|\n]{1,42}\|"#,
            #"\[[^\]]{1,42}\]"#
        ]
        for pattern in patterns {
            if let range = text.range(of: pattern, options: .regularExpression) {
                let candidate = String(text[range]).trimmingCharacters(in: .whitespaces)
                if candidate.count >= 3 && !candidate.contains("http") {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func extractSenses(from text: String, word: String) -> [WordSense] {
        var senses: [WordSense] = []
        let lines = text
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Split long single-line Apple Dictionary payloads around POS tokens
        var segments: [String] = []
        if lines.count <= 2, let joined = lines.first, joined.count > 80 {
            segments = splitByPOSMarkers(joined)
        } else {
            segments = lines
        }

        var currentPOS = ""
        var currentDefs: [String] = []

        func flush() {
            if !currentDefs.isEmpty {
                let limited = Array(currentDefs.prefix(4))
                senses.append(WordSense(partOfSpeech: currentPOS, definitions: limited))
                currentDefs = []
            }
        }

        for rawSeg in segments {
            var seg = rawSeg
            let lowerSeg = seg.lowercased()
            let lowerWord = word.lowercased()
            if lowerSeg == lowerWord { continue }
            // Skip headword + phonetic header lines (e.g., "ephemeral |ɪˈfɛmərəl|")
            if lowerSeg.hasPrefix(lowerWord) {
                let tail = seg.dropFirst(word.count).trimmingCharacters(in: .whitespaces)
                if tail.isEmpty || tail.hasPrefix("/") || tail.hasPrefix("|") || tail.hasPrefix("[") {
                    continue
                }
            }
            if let detected = matchLeadingPOS(seg) {
                if !currentDefs.isEmpty { flush() }
                currentPOS = detected.label
                seg = detected.remainder
            }
            let cleanedDef = sanitizeDefinition(seg)
            if cleanedDef.count >= 2 {
                currentDefs.append(cleanedDef)
            }
            if senses.count >= 5 { break }
        }
        flush()

        return senses
    }

    private static func splitByPOSMarkers(_ text: String) -> [String] {
        let pattern = #"(?=\b(?:noun|verb|adjective|adverb|preposition|conjunction|pronoun|exclamation|vt\.|vi\.|n\.|v\.|adj\.|adv\.|prep\.|conj\.)\b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [text]
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [text] }

        var parts: [String] = []
        var lastIdx = 0
        for m in matches {
            if m.range.location > lastIdx {
                let chunk = ns.substring(with: NSRange(location: lastIdx, length: m.range.location - lastIdx))
                    .trimmingCharacters(in: .whitespaces)
                if !chunk.isEmpty { parts.append(chunk) }
            }
            lastIdx = m.range.location
        }
        if lastIdx < ns.length {
            let tail = ns.substring(from: lastIdx).trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { parts.append(tail) }
        }
        return parts
    }

    private static func matchLeadingPOS(_ segment: String) -> (label: String, remainder: String)? {
        let lower = segment.lowercased()
        for (marker, label) in posPatterns {
            if lower.hasPrefix(marker) {
                let after = segment.dropFirst(marker.count)
                if after.isEmpty || after.first?.isWhitespace == true || after.first == ":" || after.first == "：" || after.first == "1" {
                    return (label, String(after).trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
        return nil
    }

    private static func sanitizeDefinition(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " :：•·;；"))
        if text.count > 160 {
            text = String(text.prefix(160)) + "…"
        }
        return text
    }
}
