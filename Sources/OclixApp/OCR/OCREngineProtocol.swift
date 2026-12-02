import CoreGraphics
import Foundation
import OclixCore

public struct OCRObservationLine: Sendable {
    public let text: String
    /// Vision normalized bounding box (origin at bottom-left, [0, 1]).
    public let boundingBox: CGRect
    public let confidence: Float

    public init(text: String, boundingBox: CGRect, confidence: Float) {
        self.text = text
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

public struct OCRBarcodeResult: Sendable {
    public let payload: String
    public let symbology: String
    public let url: URL?

    public init(payload: String, symbology: String) {
        self.payload = payload
        self.symbology = symbology
        if let candidate = URL(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
           let scheme = candidate.scheme?.lowercased(),
           ["http", "https", "mailto", "tel", "oclix"].contains(scheme) {
            self.url = candidate
        } else {
            self.url = nil
        }
    }
}

public struct OCROutput: Sendable {
    public let rawText: String
    public let formattedText: String
    public let lines: [OCRObservationLine]
    public let barcodes: [OCRBarcodeResult]
    public let engineName: String

    public init(
        rawText: String,
        formattedText: String,
        lines: [OCRObservationLine],
        barcodes: [OCRBarcodeResult],
        engineName: String
    ) {
        self.rawText = rawText
        self.formattedText = formattedText
        self.lines = lines
        self.barcodes = barcodes
        self.engineName = engineName
    }

    public var primaryURL: URL? {
        if let barcodeURL = barcodes.compactMap(\.url).first {
            return barcodeURL
        }
        let trimmed = formattedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains(" "), !trimmed.contains("\n"),
           let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return url
        }
        return nil
    }
}

public struct HoverTextHit: Sendable {
    public let word: String
    public let sentence: String
    public let boundingBox: CGRect
}

/// Extensible OCR engine protocol (Apple Vision is the built-in offline engine;
/// external engines like Tesseract or VLM formula/table recognizers can conform cleanly).
public protocol OCREngine: Sendable {
    var identifier: String { get }
    var displayName: String { get }
    func recognize(image: CGImage, settings: OCRSettings) async throws -> OCROutput
}
