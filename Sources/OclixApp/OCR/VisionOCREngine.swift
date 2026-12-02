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
            try Task.checkCancellation()
            return try Self.performRecognition(image: image, settings: settings)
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

    /// Recognizes all pages of a PDF document (supports cooperative task cancellation; never silently truncates).
    public func recognizePDF(at url: URL, settings: OCRSettings) async throws -> OCROutput {
        guard let document = PDFDocument(url: url) else {
            throw OCREngineError.unreadableFile(url.path)
        }
        let pageCount = document.pageCount
        var pageTexts: [String] = []
        var allLines: [OCRObservationLine] = []
        var allBarcodes: [OCRBarcodeResult] = []
        var skippedPages = 0

        for idx in 0..<pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: idx) else {
                skippedPages += 1
                continue
            }
            let bounds = page.bounds(for: .mediaBox)
            let renderScale: CGFloat = 2.0
            let targetSize = CGSize(
                width: max(1, bounds.width * renderScale),
                height: max(1, bounds.height * renderScale)
            )
            let thumbnail = page.thumbnail(of: targetSize, for: .mediaBox)
            if let cg = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                do {
                    let pageOutput = try await recognize(image: cg, settings: settings)
                    if !pageOutput.rawText.isEmpty {
                        pageTexts.append(pageOutput.rawText)
                    }
                    allLines.append(contentsOf: pageOutput.lines)
                    allBarcodes.append(contentsOf: pageOutput.barcodes)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    skippedPages += 1
                }
            } else {
                skippedPages += 1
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
            engineName: displayName,
            skippedPagesCount: skippedPages
        )
    }

    /// Detects the word and full line/sentence closest to the cursor inside a localized screen capture.
    public func recognizeNearCursor(
        image: CGImage,
        normalizedCursor: CGPoint,
        preferredLanguages: [String]
    ) async throws -> HoverTextHit? {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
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

            guard let matched = bestObservation, bestDistance < 0.12,
                  let topCandidate = matched.topCandidates(1).first else {
                return nil
            }

            // Always enumerate ranges against the EXACT original `topCandidate.string` so String.Index values
            // passed to `topCandidate.boundingBox(for:)` can never mismatch or trap out-of-bounds.
            let fullString = topCandidate.string
            let sentence = fullString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { return nil }

            var bestWord = sentence
            var bestWordBox = matched.boundingBox
            var bestWordDist = CGFloat.greatestFiniteMagnitude

            fullString.enumerateSubstrings(in: fullString.startIndex..<fullString.endIndex, options: .byWords) { sub, range, _, _ in
                guard let sub = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty else { return }
                if let rectObs = try? topCandidate.boundingBox(for: range) {
                    let b = rectObs.boundingBox
                    let dx = max(b.minX - normalizedCursor.x, 0, normalizedCursor.x - b.maxX)
                    let dy = max(b.minY - normalizedCursor.y, 0, normalizedCursor.y - Self.boxYClamp(b.maxY))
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

    private static func boxYClamp(_ y: CGFloat) -> CGFloat {
        min(1, max(0, y))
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

        // Strict transitive row-clustered sorting (eliminates TimSort crashes and dense-text inversions)
        let boxItems: [OCRBoxItem<VNRecognizedTextObservation>] = (textRequest.results ?? []).map { obs in
            OCRBoxItem(
                minX: Double(obs.boundingBox.minX),
                maxX: Double(obs.boundingBox.maxX),
                minY: Double(obs.boundingBox.minY),
                maxY: Double(obs.boundingBox.maxY),
                payload: obs
            )
        }
        let sortedObservations = OCRObservationSorter.sort(boxItems).map(\.payload)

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
            var seenPayloads = Set<String>()
            for b in barcodeObs {
                if let payload = b.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !payload.isEmpty,
                   seenPayloads.insert(payload).inserted {
                    barcodes.append(OCRBarcodeResult(payload: payload, symbology: b.symbology.rawValue))
                }
            }
        }

        let rawText: String
        if !lines.isEmpty {
            let lineText = lines.map(\.text).joined(separator: "\n")
            // Append distinct barcode payloads not already present in recognized text so users never miss QR content
            let missingBarcodes = barcodes.map(\.payload).filter { !lineText.contains($0) }
            if missingBarcodes.isEmpty {
                rawText = lineText
            } else {
                rawText = lineText + "\n\n" + missingBarcodes.joined(separator: "\n")
            }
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
