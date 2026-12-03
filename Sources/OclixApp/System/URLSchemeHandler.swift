import Foundation

public enum OclixURLCommand: Sendable, Equatable {
    case captureOCR
    case captureTranslate
    case unifiedCapture
    case clipboardOCR
    case selectionTranslate
    case translateText(String)
    case toggleHover
    case openDashboard
    case openSettings
    case openRightClick
    case openHistory
    case openVocabulary
    case openPermissions
    case checkUpdate

    /// Commands that silently read clipboard/selection, mutate settings, or send text to translation engines
    /// without interactive user screen selection.
    public var isSensitiveExternalAction: Bool {
        switch self {
        case .clipboardOCR, .selectionTranslate, .translateText, .toggleHover:
            return true
        case .captureOCR, .captureTranslate, .unifiedCapture, .openDashboard, .openSettings, .openRightClick, .openHistory, .openVocabulary, .openPermissions, .checkUpdate:
            return false
        }
    }
}

public enum URLSchemeHandler {
    /// Parses `oclix://...` automation URLs used by CLI, Shortcuts, Raycast, and Alfred.
    public static func parse(_ url: URL) -> OclixURLCommand? {
        guard url.scheme?.lowercased() == "oclix" else { return nil }
        let host = (url.host ?? "").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryText = components?.queryItems?.first(where: { $0.name == "text" })?.value

        switch host {
        case "ocr", "capture-ocr":
            return .captureOCR
        case "translate", "capture-translate":
            if let text = queryText, !text.isEmpty {
                return .translateText(text)
            }
            return .captureTranslate
        case "capture", "unified":
            return .unifiedCapture
        case "clipboard", "clipboard-ocr":
            return .clipboardOCR
        case "selection", "selection-translate":
            return .selectionTranslate
        case "hover-toggle":
            return .toggleHover
        case "dashboard", "overview", "":
            return .openDashboard
        case "settings", "preferences":
            return .openSettings
        case "right-click", "rightclick":
            return .openRightClick
        case "history":
            return .openHistory
        case "vocab", "vocabulary":
            return .openVocabulary
        case "permissions", "doctor":
            return .openPermissions
        case "update", "check-update":
            return .checkUpdate
        default:
            return nil
        }
    }
}
