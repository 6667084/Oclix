import AppKit
import CoreGraphics
import Foundation
import OclixCore
import PDFKit
import Vision

public enum OCREngineError: LocalizedError {
    case unreadableFile(String)
    case emptyImage

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let path):
            return "Unable to load image or PDF at path: \(path)"
        case .emptyImage:
            return "No valid image data provided for OCR."
        }
    }
}

public final class VisionOCREngine: OCREngine, @unchecked Sendable {
    public static let shared = VisionOCREngine()

    public let identifier = "apple.vision"
    public let displayName = "Apple Vision"

    public init() {}

    public func recognize(image: CGImage, settings: OCRSettings) async throws -> OCROutput {
        try await Task.detached(priority: .userInitiated) {
            try Self.performRecognition(image: image, settings: settings)
        }.value
    }

    public func recognizeFile(at url: URL, settings: OCRSettings) async throws -> OCROutput {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            return try await recognizePDF(at: url, settings: settings)
        }
        guard let nsImage = NSImage(contentsOf: url),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw OCREngineError.unreadableFile(url.path)
        }
        return try await recognize(image: cgImage, settings: settings)
    }

    public func recognizePDF(at url: URL, settings: OCRSettings, maxPages: Int = 12) async throws -> OCROutput {
        guard let document = PDFDocument(url: url) else {
            throw OCREngineError.unreadableFile(url.path)
        }
        let pageCount = min(document.pageCount, maxPages)
        var pageTexts: [String] = []
        var allLines: [OCRObservationLine] = []
        var allBarcodes: [OCRBarcodeResult] = []

        for idx in 0..<pageCount {
            guard let page = document.page(at: idx) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            let renderScale: CGFloat = 2.0
            let targetSize = CGSize(
                width: max(1, bounds.width * renderScale),
                height: max(1, bounds.height * renderScale)
            )
            let thumbnail = page.thumbnail(of: targetSize, for: .mediaBox)
            if let cg = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let pageOutput = try await recognize(image: cg, settings: settings)
                if !pageOutput.rawText.isEmpty {
                    pageTexts.append(pageOutput.rawText)
                }
                allLines.append(contentsOf: pageOutput.lines)
                allBarcodes.append(contentsOf: pageOutput.barcodes)
            }
        }

        let combinedRaw = pageTexts.joined(separator: "\n\n")
        let formatted = TextFormatting.format(
            combinedRaw,
            mode: settings.formattingMode,
            normalizeCJKSpacing: settings.normalizeCJKSpacing
        )
        return OCROutput(
            rawText: combinedRaw,
            formattedText: formatted,
            lines: allLines,
            barcodes: allBarcodes,
            engineName: displayName
        )
    }

    /// Detects the word and full line/sentence closest to the cursor inside a localized screen capture.
    public func recognizeNearCursor(
        image: CGImage,
        normalizedCursor: CGPoint,
        preferredLanguages: [String]
    ) async throws -> HoverTextHit? {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            if !preferredLanguages.isEmpty {
                request.recognitionLanguages = preferredLanguages
            }

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])

            guard let observations = request.results, !observations.isEmpty else {
                return nil
            }

            // Find observation containing or closest to cursor
            var bestObservation: VNRecognizedTextObservation?
            var bestDistance = CGFloat.greatestFiniteMagnitude

            for obs in observations {
                let box = obs.boundingBox
                let dx = max(box.minX - normalizedCursor.x, 0, normalizedCursor.x - box.maxX)
                let dy = max(box.minY - normalizedCursor.y, 0, normalizedCursor.y - box.maxY)
                let dist = hypot(dx, dy)
                if dist < bestDistance {
                    bestDistance = dist
                    bestObservation = obs
                }
            }

            // Ignore hits far away from the pointer
            guard let matched = bestObservation, bestDistance < 0.12,
                  let topCandidate = matched.topCandidates(1).first else {
                return nil
            }

            let sentence = topCandidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { return nil }

            // Refine to the exact word under cursor using Vision character-range bounding boxes
            var bestWord = sentence
            var bestWordBox = matched.boundingBox
            var bestWordDist = CGFloat.greatestFiniteMagnitude

            sentence.enumerateSubstrings(in: sentence.startIndex..<sentence.endIndex, options: .byWords) { sub, range, _, _ in
                guard let sub = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty else { return }
                if let rectObs = try? topCandidate.boundingBox(for: range) {
                    let b = rectObs.boundingBox
                    let dx = max(b.minX - normalizedCursor.x, 0, normalizedCursor.x - b.maxX)
                    let dy = max(b.minY - normalizedCursor.y, 0, normalizedCursor.y - b.maxY)
                    let d = hypot(dx, dy)
                    if d < bestWordDist {
                        bestWordDist = d
                        bestWord = sub
                        bestWordBox = b
                    }
                }
            }

            return HoverTextHit(word: bestWord, sentence: sentence, boundingBox: bestWordBox)
        }.value
    }

    private static func performRecognition(image: CGImage, settings: OCRSettings) throws -> OCROutput {
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        textRequest.automaticallyDetectsLanguage = true
        if !settings.preferredLanguages.isEmpty {
            textRequest.recognitionLanguages = settings.preferredLanguages
        }
        if !settings.customWords.isEmpty {
            textRequest.customWords = settings.customWords
        }

        var requests: [VNRequest] = [textRequest]
        let barcodeRequest = VNDetectBarcodesRequest()
        if settings.detectBarcodesAndQR {
            requests.append(barcodeRequest)
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform(requests)

        // Sort top-to-bottom, then left-to-right
        let sortedObservations = (textRequest.results ?? []).sorted { a, b in
            if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.015 {
                return a.boundingBox.midY > b.boundingBox.midY
            }
            return a.boundingBox.minX < b.boundingBox.minX
        }

        var lines: [OCRObservationLine] = []
        for obs in sortedObservations {
            if let candidate = obs.topCandidates(1).first {
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    lines.append(OCRObservationLine(
                        text: text,
                        boundingBox: obs.boundingBox,
                        confidence: candidate.confidence
                    ))
                }
            }
        }

        var barcodes: [OCRBarcodeResult] = []
        if settings.detectBarcodesAndQR, let barcodeObs = barcodeRequest.results {
            for b in barcodeObs {
                if let payload = b.payloadStringValue, !payload.isEmpty {
                    barcodes.append(OCRBarcodeResult(payload: payload, symbology: b.symbology.rawValue))
                }
            }
        }

        let rawText: String
        if !lines.isEmpty {
            rawText = lines.map(\.text).joined(separator: "\n")
        } else if !barcodes.isEmpty {
            rawText = barcodes.map(\.payload).joined(separator: "\n")
        } else {
            rawText = ""
        }

        let formatted = TextFormatting.format(
            rawText,
            mode: settings.formattingMode,
            normalizeCJKSpacing: settings.normalizeCJKSpacing
        )

        return OCROutput(
            rawText: rawText,
            formattedText: formatted,
            lines: lines,
            barcodes: barcodes,
            engineName: "Apple Vision"
        )
    }
}
