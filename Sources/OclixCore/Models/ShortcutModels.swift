import Foundation

public enum ShortcutAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case unifiedCapture
    case captureOCR
    case captureTranslate
    case clipboardOCR

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .unifiedCapture: return "shortcut.unified_capture"
        case .captureOCR: return "shortcut.capture_ocr"
        case .captureTranslate: return "shortcut.capture_translate"
        case .clipboardOCR: return "shortcut.clipboard_ocr"
        }
    }

    public var defaultCombo: KeyCombo {
        // Conservative defaults avoiding WeChat (Ctrl+Cmd+A), macOS screenshot (Cmd+Shift+3/4/5),
        // Spotlight (Cmd+Space), and Snipaste (F1).
        switch self {
        case .unifiedCapture:
            return KeyCombo(keyCode: 0, modifiers: KeyModifiers.optionShift.rawValue)  // ⌥⇧A
        case .captureOCR:
            return KeyCombo(keyCode: 31, modifiers: KeyModifiers.optionShift.rawValue) // ⌥⇧O
        case .captureTranslate:
            return KeyCombo(keyCode: 17, modifiers: KeyModifiers.optionShift.rawValue) // ⌥⇧T
        case .clipboardOCR:
            return KeyCombo(keyCode: 8, modifiers: KeyModifiers.optionShift.rawValue)  // ⌥⇧C
        }
    }
}

/// Lossy decoder for `[ShortcutAction: KeyCombo]` that silently drops retired legacy action keys
/// (such as `"selectionTranslate"` and `"toggleHoverTranslate"`) while supporting both Swift's
/// alternating-array JSON dictionary format and standard JSON object-key format.
public struct LossyShortcutMap: Decodable, Sendable {
    public let value: [ShortcutAction: KeyCombo]

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        // 1. Swift's default Codable encoding for Dictionary<Enum, Value> is an alternating array [k1, v1, k2, v2, ...]
        if var unkeyed = try? decoder.unkeyedContainer() {
            var map: [ShortcutAction: KeyCombo] = [:]
            while !unkeyed.isAtEnd {
                let rawKey = try unkeyed.decode(String.self)
                let combo = try unkeyed.decode(KeyCombo.self)
                if let action = ShortcutAction(rawValue: rawKey) {
                    map[action] = combo
                }
            }
            self.value = map
            return
        }

        // 2. Fallback for hand-authored or object-encoded JSON dictionaries {"captureOCR": {...}}
        let keyed = try decoder.container(keyedBy: DynamicKey.self)
        var map: [ShortcutAction: KeyCombo] = [:]
        for key in keyed.allKeys {
            let combo = try keyed.decode(KeyCombo.self, forKey: key)
            if let action = ShortcutAction(rawValue: key.stringValue) {
                map[action] = combo
            }
        }
        self.value = map
    }
}

public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    // Carbon modifier bitmask values
    public static let command = KeyModifiers(rawValue: 1 << 8)  // cmdKey (256)
    public static let shift   = KeyModifiers(rawValue: 1 << 9)  // shiftKey (512)
    public static let option  = KeyModifiers(rawValue: 1 << 11) // optionKey (2048)
    public static let control = KeyModifiers(rawValue: 1 << 12) // controlKey (4096)

    public static let optionShift: KeyModifiers = [.option, .shift]
    public static let commandShift: KeyModifiers = [.command, .shift]
    public static let controlCommand: KeyModifiers = [.control, .command]
}

public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var modifierSet: KeyModifiers {
        KeyModifiers(rawValue: modifiers)
    }

    /// Global shortcuts must include at least one non-Shift modifier (⌘ / ⌥ / ⌃),
    /// unless the key is a dedicated Function key (F1–F20). Blocks bare typing keys.
    public var isValidGlobalShortcut: Bool {
        let functionKeys: Set<UInt32> = [
            64, 79, 80, 90, 96, 97, 98, 99, 100, 101,
            103, 105, 106, 107, 109, 111, 113, 118, 120, 122
        ]
        if functionKeys.contains(keyCode) {
            return true
        }
        let mods = modifierSet
        return mods.contains(.command) || mods.contains(.option) || mods.contains(.control)
    }

    public var displayString: String {
        var parts: [String] = []
        let mods = modifierSet
        if mods.contains(.control) { parts.append("⌃") }
        if mods.contains(.option)  { parts.append("⌥") }
        if mods.contains(.shift)   { parts.append("⇧") }
        if mods.contains(.command) { parts.append("⌘") }
        parts.append(KeyCodeMap.symbol(for: keyCode))
        return parts.joined()
    }

    /// Detects conflicts with common macOS & Chinese desktop software shortcuts.
    public func knownExternalConflict(language: AppLanguage = .system) -> String? {
        let zh = L10n.resolvedCode(for: language) == "zh-Hans"
        let mods = modifierSet
        if mods == [.command, .shift] && [20, 21, 23].contains(keyCode) {
            return zh ? "macOS 系统截图" : "macOS Screenshot"
        }
        if mods == [.control, .command] && keyCode == 0 {
            return zh ? "微信截图 (⌃⌘A)" : "WeChat Screenshot (⌃⌘A)"
        }
        if mods == [.command] && keyCode == 49 {
            return zh ? "Spotlight / Raycast" : "Spotlight / Raycast"
        }
        if mods.isEmpty && keyCode == 122 {
            return "Snipaste (F1)"
        }
        if mods == [.option] && keyCode == 0 {
            return zh ? "QQ 截图 / 常见划词软件" : "QQ / Common Capture Tool"
        }
        if mods == [.command] && [6, 7, 8, 9, 12, 13, 0, 1].contains(keyCode) {
            return zh ? "系统常用编辑快捷键" : "Standard macOS Editing Shortcut"
        }
        return nil
    }
}

public enum ShortcutConflictDetector {
    /// Returns a map of actions whose KeyCombo collides with another Oclix action.
    public static func internalConflicts(in shortcuts: [ShortcutAction: KeyCombo]) -> [ShortcutAction: [ShortcutAction]] {
        var byCombo: [KeyCombo: [ShortcutAction]] = [:]
        for action in ShortcutAction.allCases {
            if let combo = shortcuts[action] {
                byCombo[combo, default: []].append(action)
            }
        }
        var conflicts: [ShortcutAction: [ShortcutAction]] = [:]
        for (_, actions) in byCombo where actions.count > 1 {
            for action in actions {
                conflicts[action] = actions.filter { $0 != action }
            }
        }
        return conflicts
    }
}

public enum HoverTriggerKey: String, Codable, CaseIterable, Sendable, Identifiable {
    case control
    case option
    case shift
    case command
    case fn

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .control: return "Control (⌃)"
        case .option: return "Option (⌥)"
        case .shift: return "Shift (⇧)"
        case .command: return "Command (⌘)"
        case .fn: return "Fn (🌐)"
        }
    }

    public var shortSymbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        case .fn: return "Fn"
        }
    }
}

public enum DoubleTapModifierKey: String, Codable, CaseIterable, Sendable, Identifiable {
    case disabled
    case control
    case option
    case shift
    case command

    public var id: String { rawValue }

    public func displayName(language: AppLanguage = .system) -> String {
        switch self {
        case .disabled: return L10n.tr("common.disabled", language: language)
        case .control: return "Control (⌃⌃)"
        case .option: return "Option (⌥⌥)"
        case .shift: return "Shift (⇧⇧)"
        case .command: return "Command (⌘⌘)"
        }
    }

    public var shortSymbol: String? {
        switch self {
        case .disabled: return nil
        case .control: return "⌃⌃"
        case .option: return "⌥⌥"
        case .shift: return "⇧⇧"
        case .command: return "⌘⌘"
        }
    }
}

public enum HoverTriggerMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case holdContinuous
    case tapSingle
    case shortPressSticky

    public var id: String { rawValue }
}

public enum KeyCodeMap {
    public static func symbol(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "="
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "↩"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "⇥"
        case 49: return "Space"
        case 50: return "`"
        case 51: return "⌫"
        case 53: return "⎋"
        case 64: return "F17"
        case 76: return "⌤"
        case 79: return "F18"
        case 80: return "F19"
        case 90: return "F20"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 105: return "F13"
        case 106: return "F16"
        case 107: return "F14"
        case 109: return "F10"
        case 111: return "F12"
        case 113: return "F15"
        case 115: return "↖"
        case 116: return "⇞"
        case 117: return "⌦"
        case 118: return "F4"
        case 119: return "↘"
        case 120: return "F2"
        case 121: return "⇟"
        case 122: return "F1"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: return "#\(keyCode)"
        }
    }
}
