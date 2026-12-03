import AppKit
import CoreGraphics
import Foundation
import ImageIO
import OclixCore
import Vision

public enum OCREngineError: LocalizedError {
    case unreadableFile(String)
    case unsupportedFileType(String)
    case emptyImage

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let path):
            return "Unable to load image at path: \(path)"
        case .unsupportedFileType(let ext):
            return "Unsupported file format for OCR: .\(ext) (only image files are supported)"
        case .emptyImage:
            return "No valid image data provided for OCR."
        }
    }
}

public final class VisionOCREngine: OCREngine, @unchecked Sendable {
    public static let shared = VisionOCREngine()

    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif"
    ]

    public let identifier = "apple.vision"
    public let displayName = "Apple Vision"

    public init() {}

    private static func runDetachedCancellable<T: Sendable>(
        priority: TaskPriority = .userInitiated,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func recognize(image: CGImage, settings: OCRSettings) async throws -> OCROutput {
        try await Self.runDetachedCancellable {
            try Self.performRecognition(image: image, settings: settings)
        }
    }

    public func recognizeFile(at url: URL, settings: OCRSettings) async throws -> OCROutput {
        try await recognizeFile(at: url, settings: settings, onProgress: nil)
    }

    public func recognizeFile(
        at url: URL,
        settings: OCRSettings,
        onProgress: (@Sendable (Int, Int) -> Void)?
    ) async throws -> OCROutput {
        let ext = url.pathExtension.lowercased()
        guard Self.supportedImageExtensions.contains(ext) else {
            throw OCREngineError.unsupportedFileType(ext.isEmpty ? "unknown" : ext)
        }
        // Decode image completely off the main thread using CGImageSource with cancellation propagation;
        // only fall back to AppKit `NSImage` on the MainActor so AppKit image APIs never run off-main.
        let decodedOffMain: CGImage? = try await Self.runDetachedCancellable {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return cg
            }
            return nil
        }
        let cgImage: CGImage
        if let decodedOffMain {
            cgImage = decodedOffMain
        } else {
            try Task.checkCancellation()
            let fallback: CGImage? = await MainActor.run {
                guard let nsImage = NSImage(contentsOf: url) else { return nil }
                return nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            guard let fallback else {
                throw OCREngineError.unreadableFile(url.path)
            }
            cgImage = fallback
        }
        guard cgImage.width >= 3, cgImage.height >= 3 else {
            throw OCREngineError.emptyImage
        }
        return try await recognize(image: cgImage, settings: settings)
    }

    /// Detects the word and full line/sentence closest to the cursor inside a localized screen capture.
    /// Uses `.fast` Vision tier first for ultra-low-latency hover feel (~30-60ms), falling back to `.accurate`
    /// only when `.fast` yields no match near the cursor.
    public func recognizeNearCursor(
        image: CGImage,
        normalizedCursor: CGPoint,
        preferredLanguages: [String]
    ) async throws -> HoverTextHit? {
        try await Self.runDetachedCancellable {
            if let fastHit = try Self.runCursorOCRPass(
                image: image,
                normalizedCursor: normalizedCursor,
                preferredLanguages: preferredLanguages,
                level: .fast
            ) {
                let isLikelyNoise = fastHit.word.count <= 1 && !fastHit.word.contains(where: { TextFormatting.isCJK($0) })
                if !isLikelyNoise {
                    return fastHit
                }
            }
            try Task.checkCancellation()
            return try Self.runCursorOCRPass(
                image: image,
                normalizedCursor: normalizedCursor,
                preferredLanguages: preferredLanguages,
                level: .accurate
            )
        }
    }

    private static func runCursorOCRPass(
        image: CGImage,
        normalizedCursor: CGPoint,
        preferredLanguages: [String],
        level: VNRequestTextRecognitionLevel
    ) throws -> HoverTextHit? {
        guard image.width >= 3, image.height >= 3 else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = (level == .accurate)
        request.automaticallyDetectsLanguage = (level == .accurate)
        if !preferredLanguages.isEmpty {
            request.recognitionLanguages = preferredLanguages
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }

        // Compare distances in isotropic aspect-corrected image space so wide 420x180 hover strips don't skew Y vs X
        let aspectX = CGFloat(max(1, image.width))
        let aspectY = CGFloat(max(1, image.height))
        let maxHoverRadiusPx = min(aspectX, aspectY) * 0.22

        var bestObservation: VNRecognizedTextObservation?
        var bestDistancePx = CGFloat.greatestFiniteMagnitude

        for obs in observations {
            let box = obs.boundingBox
            let dx = max(box.minX - normalizedCursor.x, 0, normalizedCursor.x - box.maxX) * aspectX
            let dy = max(Self.boxClamp(box.minY) - normalizedCursor.y, 0, normalizedCursor.y - Self.boxClamp(box.maxY)) * aspectY
            let distPx = hypot(dx, dy)
            if distPx < bestDistancePx {
                bestDistancePx = distPx
                bestObservation = obs
            }
        }

        guard let matched = bestObservation, bestDistancePx <= maxHoverRadiusPx,
              let topCandidate = matched.topCandidates(1).first else {
            return nil
        }

        // Enumerate ranges against exact original `topCandidate.string` so String.Index values never trap out-of-bounds
        let fullString = topCandidate.string
        let sentence = fullString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return nil }

        var bestWord = sentence
        var bestWordBox = matched.boundingBox
        var bestWordDistPx = CGFloat.greatestFiniteMagnitude

        fullString.enumerateSubstrings(in: fullString.startIndex..<fullString.endIndex, options: .byWords) { sub, range, _, _ in
            guard let sub = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty else { return }
            if let rectObs = try? topCandidate.boundingBox(for: range) {
                let b = rectObs.boundingBox
                let dx = max(Self.boxClamp(b.minX) - normalizedCursor.x, 0, normalizedCursor.x - Self.boxClamp(b.maxX)) * aspectX
                let dy = max(Self.boxClamp(b.minY) - normalizedCursor.y, 0, normalizedCursor.y - Self.boxClamp(b.maxY)) * aspectY
                let dPx = hypot(dx, dy)
                if dPx < bestWordDistPx {
                    bestWordDistPx = dPx
                    bestWord = sub
                    bestWordBox = b
                }
            }
        }

        return HoverTextHit(word: bestWord, sentence: sentence, boundingBox: bestWordBox)
    }

    private static func boxClamp(_ v: CGFloat) -> CGFloat {
        min(1, max(0, v))
    }

    private static func performRecognition(image: CGImage, settings: OCRSettings) throws -> OCROutput {
        guard image.width >= 3, image.height >= 3 else {
            throw OCREngineError.emptyImage
        }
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
