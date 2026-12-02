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
        // Restrict QR/barcode auto-open URLs strictly to safe standard schemes (never custom app schemes like oclix://)
        if let candidate = URL(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
           let scheme = candidate.scheme?.lowercased(),
           ["http", "https", "mailto", "tel"].contains(scheme) {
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
    public let skippedPagesCount: Int

    public init(
        rawText: String,
        formattedText: String,
        lines: [OCRObservationLine],
        barcodes: [OCRBarcodeResult],
        engineName: String,
        skippedPagesCount: Int = 0
    ) {
        self.rawText = rawText
        self.formattedText = formattedText
        self.lines = lines
        self.barcodes = barcodes
        self.engineName = engineName
        self.skippedPagesCount = skippedPagesCount
    }

    public var allURLs: [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        for url in barcodes.compactMap(\.url) {
            if seen.insert(url.absoluteString).inserted {
                result.append(url)
            }
        }
        if result.isEmpty {
            let trimmed = formattedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.contains(" "), !trimmed.contains("\n"),
               let url = URL(string: trimmed),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                result.append(url)
            }
        }
        return result
    }

    public var primaryURL: URL? {
        allURLs.first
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
