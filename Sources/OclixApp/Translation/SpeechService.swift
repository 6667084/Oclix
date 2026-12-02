import AVFoundation
import Foundation
import OclixCore

@MainActor
public final class SpeechService {
    public static let shared = SpeechService()

    private let synthesizer = AVSpeechSynthesizer()

    private init() {}

    public func speak(_ text: String, languageCode: String, accent: SpeechAccent) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: trimmed)
        let bcp47 = resolveVoiceLanguage(languageCode: languageCode, accent: accent)
        utterance.voice = AVSpeechSynthesisVoice(language: bcp47) ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    public func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func resolveVoiceLanguage(languageCode: String, accent: SpeechAccent) -> String {
        if languageCode.hasPrefix("en") {
            switch accent {
            case .american: return "en-US"
            case .british: return "en-GB"
            case .auto: return "en-US"
            }
        }
        switch languageCode {
        case "zh-Hans": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        case "fr": return "fr-FR"
        case "de": return "de-DE"
        case "es": return "es-ES"
        case "it": return "it-IT"
        case "pt": return "pt-BR"
        case "ru": return "ru-RU"
        default: return languageCode
        }
    }
}
