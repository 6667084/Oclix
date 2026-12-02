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

    private static func looksLikeListOrHeading(_ line: String) -> Bool {
        let prefixes = ["- ", "• ", "* ", "· ", "— ", "# ", "## ", "### "]
        if prefixes.contains(where: { line.hasPrefix($0) }) { return true }
        // Numbered list: "1. ", "2) ", "(1) "
        if line.range(of: #"^(\d+[\.\)、]|\(\d+\)|[一二三四五六七八九十]+、)\s*"#, options: .regularExpression) != nil {
            return true
        }
        return false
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
        if isCJK(l) && isCJK(r) { return false }
        if isCJKPunctuation(l) || isCJKPunctuation(r) { return false }
        if l.isWhitespace || r.isWhitespace { return false }
        return true
    }

    /// Removes spurious OCR spaces between consecutive CJK characters while keeping clean separation around Latin words/numbers.
    public static func cleanCJKSpacing(_ text: String) -> String {
        var output = text
        // Remove accidental spaces between two CJK characters (common in PDF OCR)
        let cjkRange = #"([\p{Han}\p{Hiragana}\p{Katakana}])[ \t]+([\p{Han}\p{Hiragana}\p{Katakana}])"#
        while let range = output.range(of: cjkRange, options: .regularExpression) {
            let replaced = String(output[range]).replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\t", with: "")
            output.replaceSubrange(range, with: replaced)
        }
        // Collapse repeated spaces (preserving newlines)
        output = output.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        // Remove spaces immediately before CJK punctuation
        output = output.replacingOccurrences(of: #"[ \t]+([，。！？；：、）】》」』])"#, with: "$1", options: .regularExpression)
        return output
    }

    public static func isCJK(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF:
                return true
            default:
                continue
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
        // Each CJK ideograph carries roughly 2.5x the semantic weight of an ASCII letter
        let weightedCJK = Double(cjk) * 2.5
        return weightedCJK >= Double(latin)
    }

    public static func isLikelySingleWord(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return false }
        if trimmed.contains("\n") { return false }
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        return words.count == 1
    }
}
