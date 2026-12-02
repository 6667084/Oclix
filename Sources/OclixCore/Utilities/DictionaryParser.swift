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

    private static let whitespaceCollapseRegex = try! NSRegularExpression(pattern: #"\s+"#)
    private static let phoneticRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?:^|[\s,(])(/[^\s/\n][^/\n]{0,40}/)"#),
        try! NSRegularExpression(pattern: #"(?:^|[\s,(])(\|[^\|\n]{1,42}\|)"#),
        try! NSRegularExpression(pattern: #"(?:^|[\s,(])(\[[^\]\n]{1,42}\])"#)
    ]
    private static let posSplitRegex = try! NSRegularExpression(
        pattern: #"(?=(?:\b(?:noun|verb|adjective|adverb|preposition|conjunction|pronoun|exclamation|interjection|determiner)\b|\b(?:vt|vi|n|v|adj|adv|prep|conj|pron)\.(?=\s|$)))"#,
        options: [.caseInsensitive]
    )

    /// Parses raw text from macOS Dictionary Services (`DCSCopyTextDefinition`) into structured phonetics and POS-grouped senses.
    public static func parse(word: String, rawDefinition: String) -> DictionaryEntry {
        let cleaned = rawDefinition
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let phonetic = extractPhonetic(from: cleaned)
        let senses = extractSenses(from: cleaned, word: word)

        let collapsed = whitespaceCollapseRegex.stringByReplacingMatches(
            in: cleaned,
            range: NSRange(location: 0, length: (cleaned as NSString).length),
            withTemplate: " "
        )
        let summary = collapsed.prefix(240)

        return DictionaryEntry(
            word: word,
            phonetic: phonetic,
            senses: senses,
            rawSummary: String(summary)
        )
    }

    /// Extracts phonetic transcription strictly from the headword header region (first line / leading 120 chars),
    /// rejecting body-text slashes such as `and/or` or `km/h`.
    public static func extractPhonetic(from text: String) -> String? {
        let firstLine = text.components(separatedBy: CharacterSet.newlines).first ?? text
        let headerRegion = String(firstLine.prefix(120))
        let ns = headerRegion as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        for regex in phoneticRegexes {
            let matches = regex.matches(in: headerRegion, range: fullRange)
            for match in matches where match.numberOfRanges > 1 {
                let candidate = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                if isPlausiblePhonetic(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func isPlausiblePhonetic(_ candidate: String) -> Bool {
        guard candidate.count >= 3, !candidate.contains("http") else { return false }
        let inner = candidate.dropFirst().dropLast()
        guard !inner.isEmpty else { return false }
        // Must not be purely digits or contain sentence punctuation
        if inner.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" }) { return false }
        if inner.contains("=") || inner.contains(":") { return false }

        // If delimited by '/', require IPA/stress markers or non-ASCII phonetic characters when short
        // so ordinary prose like "and/or" is never mistaken for pronunciation.
        if candidate.hasPrefix("/") && candidate.hasSuffix("/") {
            let hasIPA = inner.unicodeScalars.contains { scalar in
                let v = scalar.value
                return (0x0250...0x02AF).contains(v) // IPA Extensions
                    || (0x02B0...0x02FF).contains(v) // Spacing Modifier Letters (ˈ ˌ ː)
                    || (0x00E0...0x024F).contains(v) // Latin Extended (æ ð ŋ etc.)
                    || v == 0x03B8 // θ
                    || v == 0x014B // ŋ
            }
            if hasIPA { return true }
            // Allow ASCII phonetic transcriptions only if single-token without spaces (e.g. /test/)
            return !inner.contains(" ") && inner.allSatisfy { $0.isLetter || $0 == "'" || $0 == "-" }
        }
        return true
    }

    private static func extractSenses(from text: String, word: String) -> [WordSense] {
        var senses: [WordSense] = []
        let lines = text
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Process ALL lines (never drop the 2nd line when lines.count == 2), splitting any long line by POS tokens.
        var segments: [String] = []
        for line in lines {
            if line.count > 80 {
                segments.append(contentsOf: splitByPOSMarkers(line))
            } else {
                segments.append(line)
            }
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
        let ns = text as NSString
        let matches = posSplitRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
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
