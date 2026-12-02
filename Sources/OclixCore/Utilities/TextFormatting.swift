import Foundation

public enum TextFormatting {
    /// Formats OCR text with CJK & PDF-aware paragraph joining and optional CJK/Latin spacing cleanup.
    public static func format(
        _ rawText: String,
        mode: TextFormattingMode,
        normalizeCJKSpacing: Bool
    ) -> String {
        let normalizedLineEndings = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalizedLineEndings.isEmpty else { return "" }

        let stage1: String
        switch mode {
        case .preserveLines:
            stage1 = normalizedLineEndings
        case .singleLine:
            stage1 = joinLinesSmart(normalizedLineEndings.components(separatedBy: "\n"), preserveParagraphs: false)
        case .smartParagraph:
            stage1 = joinLinesSmart(normalizedLineEndings.components(separatedBy: "\n"), preserveParagraphs: true)
        }

        return normalizeCJKSpacing ? cleanCJKSpacing(stage1) : stage1
    }

    private static func joinLinesSmart(_ lines: [String], preserveParagraphs: Bool) -> String {
        var resultParagraphs: [String] = []
        var buffer = ""

        func flushBuffer() {
            if !buffer.isEmpty {
                resultParagraphs.append(buffer)
                buffer = ""
            }
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                if preserveParagraphs {
                    flushBuffer()
                }
                continue
            }

            if preserveParagraphs && looksLikeListOrHeading(trimmed) {
                flushBuffer()
                buffer = trimmed
                continue
            }

            if buffer.isEmpty {
                buffer = trimmed
                continue
            }

            // Handle English hyphenated word wraps (e.g., "recog-\nnition" -> "recognition")
            if buffer.hasSuffix("-"),
               let prev = buffer.dropLast().last, prev.isASCII && prev.isLetter,
               let nextFirst = trimmed.first, nextFirst.isASCII && nextFirst.isLetter {
                buffer.removeLast()
                buffer += trimmed
                continue
            }

            if preserveParagraphs && endsSentenceClearly(buffer) && trimmed.count > 2 && startsNewParagraphHint(trimmed) {
                flushBuffer()
                buffer = trimmed
                continue
            }

            let separator = needsSpaceBetween(buffer.last, trimmed.first) ? " " : ""
            buffer += separator + trimmed
        }

        flushBuffer()
        return preserveParagraphs ? resultParagraphs.joined(separator: "\n\n") : resultParagraphs.joined(separator: " ")
    }

    private static let listHeadingRegex = try! NSRegularExpression(
        pattern: #"^(\d+[\.\)、]|\(\d+\)|[一二三四五六七八九十]+、)\s*"#
    )
    private static let cjInterSpaceRegex = try! NSRegularExpression(
        pattern: #"(?<=[\p{Han}\p{Hiragana}\p{Katakana}])[ \t]+(?=[\p{Han}\p{Hiragana}\p{Katakana}])"#
    )
    private static let multiSpaceRegex = try! NSRegularExpression(pattern: #"[ \t]{2,}"#)
    private static let cjkPunctSpaceRegex = try! NSRegularExpression(pattern: #"[ \t]+([，。！？；：、）】》」』])"#)

    private static func looksLikeListOrHeading(_ line: String) -> Bool {
        let prefixes = ["- ", "• ", "* ", "· ", "— ", "# ", "## ", "### "]
        if prefixes.contains(where: { line.hasPrefix($0) }) { return true }
        let ns = line as NSString
        return listHeadingRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func endsSentenceClearly(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return "。！？!?：:".contains(last)
    }

    private static func startsNewParagraphHint(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return first == "“" || first == "「" || first == "【" || first == "["
    }

    private static func needsSpaceBetween(_ left: Character?, _ right: Character?) -> Bool {
        guard let l = left, let r = right else { return false }
        // Chinese & Japanese do not separate words with spaces; Korean Hangul DOES use spaces between words.
        if isUnspacedCJ(l) && isUnspacedCJ(r) { return false }
        if isCJKPunctuation(l) || isCJKPunctuation(r) { return false }
        if l.isWhitespace || r.isWhitespace { return false }
        return true
    }

    /// Removes spurious OCR spaces between consecutive Chinese/Japanese characters in O(N) using precompiled lookaround regexes.
    public static func cleanCJKSpacing(_ text: String) -> String {
        let fullRange1 = NSRange(location: 0, length: (text as NSString).length)
        var output = cjInterSpaceRegex.stringByReplacingMatches(in: text, range: fullRange1, withTemplate: "")
        let fullRange2 = NSRange(location: 0, length: (output as NSString).length)
        output = multiSpaceRegex.stringByReplacingMatches(in: output, range: fullRange2, withTemplate: " ")
        let fullRange3 = NSRange(location: 0, length: (output as NSString).length)
        output = cjkPunctSpaceRegex.stringByReplacingMatches(in: output, range: fullRange3, withTemplate: "$1")
        return output
    }

    /// Han ideographs, Hiragana, and Katakana (scripts written without inter-word spaces).
    public static func isUnspacedCJ(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF:
                return true
            default:
                continue
            }
        }
        return false
    }

    public static func isCJK(_ ch: Character) -> Bool {
        if isUnspacedCJ(ch) { return true }
        for scalar in ch.unicodeScalars {
            if (0xAC00...0xD7AF).contains(scalar.value) {
                return true
            }
        }
        return false
    }

    public static func isCJKPunctuation(_ ch: Character) -> Bool {
        "，。！？；：、（）【】《》「」『』—…".contains(ch)
    }

    public static func containsMajorityCJK(_ text: String) -> Bool {
        var cjk = 0
        var latin = 0
        for ch in text {
            if isCJK(ch) {
                cjk += 1
            } else if ch.isASCII && ch.isLetter {
                latin += 1
            }
        }
        if cjk == 0 { return false }
        let weightedCJK = Double(cjk) * 2.5
        return weightedCJK >= Double(latin)
    }

    /// Distinguishes genuine single words (for dictionary lookup & auto-pronounce) from space-less CJK phrases/sentences.
    public static func isLikelySingleWord(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return false }
        if trimmed.contains("\n") || trimmed.contains("\r") { return false }

        // Reject strings containing sentence punctuation
        if trimmed.contains(where: { "，。！？；：、,.!?;:".contains($0) }) {
            return false
        }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard words.count == 1 else { return false }

        // Unspaced CJK strings longer than 4 characters are phrases/sentences rather than single dictionary words
        let cjCount = trimmed.filter { isUnspacedCJ($0) }.count
        if cjCount > 0 {
            return trimmed.count <= 4
        }

        return true
    }
}
