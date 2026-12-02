import Foundation

public enum ShellArgumentParseError: LocalizedError, Equatable, Sendable {
    case unterminatedSingleQuote
    case unterminatedDoubleQuote
    case trailingBackslash

    public var errorDescription: String? {
        switch self {
        case .unterminatedSingleQuote: return "Unterminated single quote in arguments."
        case .unterminatedDoubleQuote: return "Unterminated double quote in arguments."
        case .trailingBackslash: return "Trailing escape backslash in arguments."
        }
    }
}

/// POSIX-like quote-aware argument splitter supporting single quotes, double quotes, and backslash escapes.
public enum ShellArgumentParser {
    public static func parse(_ input: String) throws -> [String] {
        var result: [String] = []
        var current = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var isEscaping = false
        var hasToken = false

        for ch in input {
            if isEscaping {
                current.append(ch)
                isEscaping = false
                hasToken = true
                continue
            }

            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    current.append(ch)
                }
                hasToken = true
                continue
            }

            if inDoubleQuote {
                if ch == "\"" {
                    inDoubleQuote = false
                } else if ch == "\\" {
                    isEscaping = true
                } else {
                    current.append(ch)
                }
                hasToken = true
                continue
            }

            switch ch {
            case "\\":
                isEscaping = true
                hasToken = true
            case "'":
                inSingleQuote = true
                hasToken = true
            case "\"":
                inDoubleQuote = true
                hasToken = true
            case let c where c.isWhitespace:
                if hasToken {
                    result.append(current)
                    current = ""
                    hasToken = false
                }
            default:
                current.append(ch)
                hasToken = true
            }
        }

        if isEscaping { throw ShellArgumentParseError.trailingBackslash }
        if inSingleQuote { throw ShellArgumentParseError.unterminatedSingleQuote }
        if inDoubleQuote { throw ShellArgumentParseError.unterminatedDoubleQuote }

        if hasToken {
            result.append(current)
        }
        return result
    }
}
