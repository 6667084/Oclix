import AppKit
import CoreGraphics
import Foundation
import ImageIO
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

    private static let maxPDFRenderDimension: CGFloat = 2400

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
        if ext == "pdf" {
            return try await recognizePDF(at: url, settings: settings, onProgress: onProgress)
        }
        // Decode image completely off the main thread using CGImageSource with cancellation propagation
        let cgImage: CGImage = try await Self.runDetachedCancellable {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return cg
            }
            if let nsImage = NSImage(contentsOf: url),
               let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return cg
            }
            throw OCREngineError.unreadableFile(url.path)
        }
        return try await recognize(image: cgImage, settings: settings)
    }

    /// Recognizes all pages of a PDF document off the main thread with bounded streaming memory:
    /// - Serialized on-demand PDF page rasterization + up to 3 concurrent Vision workers (at most 3 page bitmaps in memory at once!).
    /// - Fast-path extracts clean digital text layer directly when barcode scanning is disabled.
    /// - Cancellation propagates cleanly across both rasterization and Vision inference.
    public func recognizePDF(
        at url: URL,
        settings: OCRSettings,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> OCROutput {
        enum PageWorkItem: @unchecked Sendable {
            case nativeText(String)
            case rasterImage(CGImage)
            case failed
        }

        final class LockedPDFReader: @unchecked Sendable {
            private let lock = NSLock()
            private let document: PDFDocument
            let pageCount: Int

            init(document: PDFDocument) {
                self.document = document
                self.pageCount = document.pageCount
            }

            func renderOrExtractPage(at idx: Int, detectBarcodes: Bool) -> PageWorkItem {
                lock.lock()
                defer { lock.unlock() }
                return autoreleasepool {
                    guard let page = document.page(at: idx) else {
                        return .failed
                    }
                    if !detectBarcodes,
                       let native = page.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                       VisionOCREngine.isUsableNativePDFText(native) {
                        return .nativeText(native)
                    }
                    let bounds = page.bounds(for: .mediaBox)
                    guard bounds.width > 0, bounds.height > 0 else { return .failed }
                    let maxDim = max(bounds.width, bounds.height)
                    let renderScale = max(0.5, min(2.0, VisionOCREngine.maxPDFRenderDimension / maxDim))
                    let targetSize = CGSize(
                        width: max(1, (bounds.width * renderScale).rounded()),
                        height: max(1, (bounds.height * renderScale).rounded())
                    )
                    let thumbnail = page.thumbnail(of: targetSize, for: .mediaBox)
                    if let cg = thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        return .rasterImage(cg)
                    }
                    if let native = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), !native.isEmpty {
                        return .nativeText(native)
                    }
                    return .failed
                }
            }
        }

        let reader: LockedPDFReader = try await Self.runDetachedCancellable {
            guard let document = PDFDocument(url: url) else {
                throw OCREngineError.unreadableFile(url.path)
            }
            return LockedPDFReader(document: document)
        }

        struct PageOutcome: Sendable {
            let index: Int
            let rawText: String
            let lines: [OCRObservationLine]
            let barcodes: [OCRBarcodeResult]
            let skipped: Bool
        }

        let pageCount = reader.pageCount
        let maxConcurrency = 3
        var outcomes: [PageOutcome] = []
        outcomes.reserveCapacity(pageCount)
        var completedCount = 0

        try await withThrowingTaskGroup(of: PageOutcome.self) { group in
            var nextPageIndex = 0
            func enqueueNext() {
                guard nextPageIndex < pageCount else { return }
                let pageIndex = nextPageIndex
                nextPageIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    let item = reader.renderOrExtractPage(at: pageIndex, detectBarcodes: settings.detectBarcodesAndQR)
                    try Task.checkCancellation()
                    switch item {
                    case .nativeText(let text):
                        return PageOutcome(index: pageIndex, rawText: text, lines: [], barcodes: [], skipped: false)
                    case .failed:
                        return PageOutcome(index: pageIndex, rawText: "", lines: [], barcodes: [], skipped: true)
                    case .rasterImage(let cg):
                        do {
                            let out = try Self.performRecognition(image: cg, settings: settings)
                            return PageOutcome(
                                index: pageIndex,
                                rawText: out.rawText,
                                lines: out.lines,
                                barcodes: out.barcodes,
                                skipped: false
                            )
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            return PageOutcome(index: pageIndex, rawText: "", lines: [], barcodes: [], skipped: true)
                        }
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, pageCount) {
                enqueueNext()
            }

            while let result = try await group.next() {
                outcomes.append(result)
                completedCount += 1
                onProgress?(completedCount, pageCount)
                enqueueNext()
            }
        }

        outcomes.sort { $0.index < $1.index }

        var pageTexts: [String] = []
        var allLines: [OCRObservationLine] = []
        var allBarcodes: [OCRBarcodeResult] = []
        var skippedPages = 0

        for o in outcomes {
            if o.skipped {
                skippedPages += 1
            } else {
                if !o.rawText.isEmpty { pageTexts.append(o.rawText) }
                allLines.append(contentsOf: o.lines)
                allBarcodes.append(contentsOf: o.barcodes)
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

    private static func isUsableNativePDFText(_ text: String) -> Bool {
        guard text.count >= 16 else { return false }
        let replacementCount = text.unicodeScalars.filter { $0.value == 0xFFFD }.count
        return Double(replacementCount) / Double(max(1, text.unicodeScalars.count)) < 0.05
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
