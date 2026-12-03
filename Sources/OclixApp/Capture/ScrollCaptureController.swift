import AppKit
import CoreGraphics
import Foundation
import OclixCore
import SwiftUI

/// Vertical stitching engine for scrolling screenshots (long captures).
/// Uses normalized row-band signatures across the interior horizontal span to ignore fixed sidebars/scrollbars
/// and finds the vertical overlap shift between consecutive frames cleanly in pure Swift + CoreGraphics.
public final class VerticalImageStitcher: @unchecked Sendable {
    private let lock = NSLock()
    private var _stitchedImage: CGImage?
    private var _frameCount: Int = 0
    private var _consecutiveStaticFrames: Int = 0

    public var stitchedImage: CGImage? {
        lock.withLock { _stitchedImage }
    }
    public var frameCount: Int {
        lock.withLock { _frameCount }
    }
    public var consecutiveStaticFrames: Int {
        lock.withLock { _consecutiveStaticFrames }
    }

    private let maxStitchedHeightPx: Int = 24_000
    private var lastFrame: CGImage?
    private var lastFrameLuma: [UInt8] = []
    private var lastLumaW: Int = 0
    private var lastLumaH: Int = 0

    public init() {}

    public enum AppendOutcome: Sendable {
        case firstFrame(heightPx: Int)
        case stitched(deltaYPx: Int, totalHeightPx: Int)
        case staticFrame
        case reachedMaxHeight
    }

    public func append(frame: CGImage) -> AppendOutcome {
        lock.lock()
        defer { lock.unlock() }

        let (luma, lw, lh) = Self.extractDownsampledLuma(from: frame)
        guard lw >= 8, lh >= 12 else { return .staticFrame }

        guard let existing = _stitchedImage, let prevFrame = lastFrame else {
            _stitchedImage = frame
            lastFrame = frame
            lastFrameLuma = luma
            lastLumaW = lw
            lastLumaH = lh
            _frameCount = 1
            _consecutiveStaticFrames = 0
            return .firstFrame(heightPx: frame.height)
        }

        if existing.height >= maxStitchedHeightPx {
            return .reachedMaxHeight
        }

        guard lw == lastLumaW, lh == lastLumaH else {
            return .staticFrame
        }

        // Check if virtually identical to previous frame (no scroll occurred yet or reached bottom)
        let zeroShiftError = Self.bandMAD(
            a: lastFrameLuma, b: luma, width: lw, height: lh,
            aRowStart: lh / 8, bRowStart: lh / 8, bandRows: (lh * 3) / 4
        )
        if zeroShiftError < 2.2 {
            _consecutiveStaticFrames += 1
            return .staticFrame
        }

        // Search vertical scroll displacement `shift` in downsampled coordinates.
        // We match a probe strip from the LOWER half of the previous frame against earlier rows of the new frame
        // (avoiding fixed top toolbars / headers in the upper 18% and fixed footers in the bottom 12%).
        let probeHeight = max(8, min(lh / 4, 36))
        let footerMargin = max(4, lh / 10)
        let aProbeStart = max(lh / 4, lh - footerMargin - probeHeight)
        let minShift = max(2, lh / 40)
        let maxShift = max(minShift + 1, aProbeStart - max(2, lh / 12))

        var bestShift = -1
        var bestError = Double.greatestFiniteMagnitude
        var secondBestError = Double.greatestFiniteMagnitude

        for shift in minShift...maxShift {
            let bStart = aProbeStart - shift
            guard bStart >= 0, bStart + probeHeight <= lh else { continue }
            let err = Self.bandMAD(
                a: lastFrameLuma, b: luma, width: lw, height: lh,
                aRowStart: aProbeStart, bRowStart: bStart, bandRows: probeHeight
            )
            if err < bestError {
                secondBestError = bestError
                bestError = err
                bestShift = shift
            } else if err < secondBestError {
                secondBestError = err
            }
        }

        // Require good confidence (low MAD or clearly distinct minimum)
        guard bestShift > 0, bestError < 18.0 || (bestError < 28.0 && bestError * 1.35 < secondBestError) else {
            // Even if scroll jumped rapidly, update reference only if not static
            return .staticFrame
        }

        let scaleY = Double(frame.height) / Double(lh)
        let rawDeltaPx = Int((Double(bestShift) * scaleY).rounded())
        guard rawDeltaPx >= 6 else {
            _consecutiveStaticFrames += 1
            return .staticFrame
        }

        // Clamp delta so we never exceed frame height or max stitched height
        let clampedDelta = min(rawDeltaPx, frame.height - 4, maxStitchedHeightPx - existing.height)
        guard clampedDelta >= 4 else {
            return .reachedMaxHeight
        }

        if let merged = Self.appendBottomStrip(
            base: existing,
            newFrame: frame,
            newStripHeightPx: clampedDelta,
            overlapBlendPx: min(8, clampedDelta / 2, prevFrame.height / 4)
        ) {
            _stitchedImage = merged
            lastFrame = frame
            lastFrameLuma = luma
            _frameCount += 1
            _consecutiveStaticFrames = 0
            return .stitched(deltaYPx: clampedDelta, totalHeightPx: merged.height)
        }

        return .staticFrame
    }

    private static func extractDownsampledLuma(from image: CGImage) -> ([UInt8], Int, Int) {
        let targetW = min(160, max(16, image.width / 4))
        let targetH = min(240, max(16, Int((Double(image.height) * Double(targetW) / Double(max(1, image.width))).rounded())))
        var pixels = [UInt8](repeating: 0, count: targetW * targetH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        pixels.withUnsafeMutableBytes { ptr in
            if let ctx = CGContext(
                data: ptr.baseAddress,
                width: targetW,
                height: targetH,
                bitsPerComponent: 8,
                bytesPerRow: targetW,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) {
                ctx.interpolationQuality = .low
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            }
        }
        return (pixels, targetW, targetH)
    }

    /// Mean Absolute Difference over the interior horizontal 80% (ignoring scrollbars at the right edge).
    private static func bandMAD(
        a: [UInt8],
        b: [UInt8],
        width: Int,
        height: Int,
        aRowStart: Int,
        bRowStart: Int,
        bandRows: Int
    ) -> Double {
        let xStart = max(0, width / 10)
        let xEnd = max(xStart + 1, width - max(2, width / 8))
        var sum = 0
        var count = 0
        for r in 0..<bandRows {
            let rowA = (aRowStart + r) * width
            let rowB = (bRowStart + r) * width
            for x in xStart..<xEnd {
                sum += abs(Int(a[rowA + x]) - Int(b[rowB + x]))
                count += 1
            }
        }
        return count > 0 ? Double(sum) / Double(count) : 255.0
    }

    private static func appendBottomStrip(
        base: CGImage,
        newFrame: CGImage,
        newStripHeightPx: Int,
        overlapBlendPx: Int
    ) -> CGImage? {
        let width = base.width
        let newTotalHeight = base.height + newStripHeightPx
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: newTotalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // CoreGraphics coordinate origin is bottom-left:
        // Existing top content goes at y = newStripHeightPx ... newTotalHeight
        ctx.draw(base, in: CGRect(x: 0, y: newStripHeightPx, width: width, height: base.height))

        // Crop the newly exposed bottom strip from newFrame (CGImage.cropping uses top-left origin)
        let cropHeight = min(newFrame.height, newStripHeightPx + overlapBlendPx)
        let cropY = max(0, newFrame.height - cropHeight)
        let cropRect = CGRect(x: 0, y: cropY, width: newFrame.width, height: cropHeight)
        guard let strip = newFrame.cropping(to: cropRect) else { return nil }
        ctx.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: cropHeight))

        return ctx.makeImage()
    }
}

@MainActor
private final class ScrollCapturePanelModel: ObservableObject {
    @Published var previewImage: NSImage?
    @Published var stitchedWidthPx: Int = 0
    @Published var stitchedHeightPx: Int = 0
    @Published var frameCount: Int = 0
    @Published var isAutoScrolling: Bool = false
    @Published var statusNote: String = ""
}

/// Interactive scrolling screenshot session:
/// - Draws a click-through border around the selected region so mouse wheels pass directly into the target app.
/// - Supports BOTH automatic synthetic wheel scrolling (toggleable) AND manual user scrolling.
/// - Continuously captures & stitches frames and shows a live side preview panel.
@MainActor
public final class ScrollCaptureController {
    private var borderPanel: NSPanel?
    private var controlPanel: NSPanel?
    private var model = ScrollCapturePanelModel()
    private var stitcher = VerticalImageStitcher()
    private var captureTask: Task<Void, Never>?
    private var autoScrollTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?

    private var targetScreen: NSScreen?
    private var selectionGlobalRect: CGRect = .zero
    private var language: AppLanguage = .system
    private var onComplete: ((CGImage?) -> Void)?

    public var isRunning: Bool { borderPanel != nil }

    public init() {}

    public func start(
        selectionGlobalRect: CGRect,
        on screen: NSScreen,
        language: AppLanguage,
        completion: @escaping (CGImage?) -> Void
    ) {
        stopAndCleanup()

        self.selectionGlobalRect = selectionGlobalRect
        self.targetScreen = screen
        self.language = language
        self.onComplete = completion
        self.stitcher = VerticalImageStitcher()
        self.model = ScrollCapturePanelModel()
        self.model.statusNote = L10n.tr("capture.scroll.hint", language: language)

        presentBorderOverlay(on: screen, selectionGlobalRect: selectionGlobalRect)
        presentControlPanel(near: selectionGlobalRect, on: screen)
        installEscapeMonitors()
        startCaptureLoop()
    }

    public func finish() {
        let finalImage = stitcher.stitchedImage
        let cb = onComplete
        onComplete = nil
        stopAndCleanup()
        cb?(finalImage)
    }

    public func cancel() {
        let cb = onComplete
        onComplete = nil
        stopAndCleanup()
        cb?(nil)
    }

    private func toggleAutoScroll() {
        model.isAutoScrolling.toggle()
        if model.isAutoScrolling {
            model.statusNote = L10n.tr("capture.scroll.auto_running", language: language)
            startAutoScrollLoop()
        } else {
            autoScrollTask?.cancel()
            autoScrollTask = nil
            model.statusNote = L10n.tr("capture.scroll.hint", language: language)
        }
    }

    private func startCaptureLoop() {
        captureTask?.cancel()
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Brief settle pause so overlay finishes ordering out before first frame
            try? await Task.sleep(for: .milliseconds(120))
            while !Task.isCancelled, self.isRunning, let screen = self.targetScreen {
                do {
                    let frame = try await ScreenCaptureEngine.shared.captureSelection(
                        on: screen,
                        selectionInAppKit: self.selectionGlobalRect
                    )
                    guard !Task.isCancelled, self.isRunning else { break }

                    let outcome = await Task.detached(priority: .userInitiated) { [stitcher = self.stitcher] in
                        stitcher.append(frame: frame)
                    }.value
                    guard !Task.isCancelled, self.isRunning else { break }

                    switch outcome {
                    case .firstFrame(let h):
                        self.updatePreview(width: frame.width, height: h)
                    case .stitched(_, let totalH):
                        self.updatePreview(width: frame.width, height: totalH)
                    case .reachedMaxHeight:
                        self.stopAutoScroll(note: L10n.tr("capture.scroll.max_height", language: self.language))
                    case .staticFrame:
                        if self.model.isAutoScrolling && self.stitcher.consecutiveStaticFrames >= 6 {
                            self.stopAutoScroll(note: L10n.tr("capture.scroll.reached_end", language: self.language))
                        }
                    }
                } catch {
                    // Transient frame failure: continue polling
                }
                try? await Task.sleep(for: .milliseconds(190))
            }
        }
    }

    private func startAutoScrollLoop() {
        autoScrollTask?.cancel()
        let rect = selectionGlobalRect
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 900.0
        let centerQuartz = CGPoint(x: rect.midX, y: primaryHeight - rect.midY)

        autoScrollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Move cursor once into the scroll area so macOS routes wheel events to the scrollable view
            CGWarpMouseCursorPosition(centerQuartz)
            try? await Task.sleep(for: .milliseconds(120))

            while !Task.isCancelled, self.isRunning, self.model.isAutoScrolling {
                if let event = CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .pixel,
                    wheelCount: 1,
                    wheel1: -160,
                    wheel2: 0,
                    wheel3: 0
                ) {
                    event.location = centerQuartz
                    event.post(tap: .cghidEventTap)
                }
                try? await Task.sleep(for: .milliseconds(280))
            }
        }
    }

    private func stopAutoScroll(note: String) {
        model.isAutoScrolling = false
        autoScrollTask?.cancel()
        autoScrollTask = nil
        model.statusNote = note
    }

    private func updatePreview(width: Int, height: Int) {
        model.stitchedWidthPx = width
        model.stitchedHeightPx = height
        model.frameCount = stitcher.frameCount
        if let cg = stitcher.stitchedImage {
            model.previewImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }

    private func presentBorderOverlay(on screen: NSScreen, selectionGlobalRect: CGRect) {
        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // Click & scroll wheel events pass straight through to the underlying scrollable app!
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let localRect = CGRect(
            x: selectionGlobalRect.origin.x - screen.frame.origin.x,
            y: selectionGlobalRect.origin.y - screen.frame.origin.y,
            width: selectionGlobalRect.width,
            height: selectionGlobalRect.height
        )
        panel.contentView = ScrollCaptureBorderView(frame: NSRect(origin: .zero, size: screen.frame.size), selectionRect: localRect)
        panel.orderFrontRegardless()
        self.borderPanel = panel
    }

    private func presentControlPanel(near selectionGlobalRect: CGRect, on screen: NSScreen) {
        let panelWidth: CGFloat = 230
        let panelHeight: CGFloat = 340
        let visible = screen.visibleFrame

        var originX = selectionGlobalRect.maxX + 12
        if originX + panelWidth > visible.maxX - 8 {
            originX = selectionGlobalRect.minX - panelWidth - 12
        }
        if originX < visible.minX + 8 {
            originX = visible.maxX - panelWidth - 12
        }
        var originY = selectionGlobalRect.maxY - panelHeight
        originY = min(max(originY, visible.minY + 12), visible.maxY - panelHeight - 12)

        let panel = NSPanel(
            contentRect: NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating + 2
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let view = ScrollCaptureHUDView(
            model: model,
            language: language,
            onToggleAutoScroll: { [weak self] in self?.toggleAutoScroll() },
            onFinish: { [weak self] in self?.finish() },
            onCancel: { [weak self] in self?.cancel() }
        )
        panel.contentView = NSHostingView(rootView: view)
        panel.orderFrontRegardless()
        self.controlPanel = panel
    }

    private func installEscapeMonitors() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancel()
                return nil
            }
            return event
        }
        globalKeyMonitor = Self.addGlobalEscapeMonitor { [weak self] in
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }
    }

    private nonisolated static func addGlobalEscapeMonitor(
        onEscape: @escaping @Sendable () -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                onEscape()
            }
        }
    }

    private func stopAndCleanup() {
        captureTask?.cancel()
        captureTask = nil
        autoScrollTask?.cancel()
        autoScrollTask = nil
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        let retiringBorder = borderPanel
        let retiringControl = controlPanel
        retiringBorder?.orderOut(nil)
        borderPanel = nil
        retiringControl?.orderOut(nil)
        controlPanel = nil
        targetScreen = nil
        if retiringBorder != nil || retiringControl != nil {
            DispatchQueue.main.async {
                _ = retiringBorder
                _ = retiringControl
            }
        }
    }
}

private final class ScrollCaptureBorderView: NSView {
    private let selectionRect: CGRect

    init(frame: NSRect, selectionRect: CGRect) {
        self.selectionRect = selectionRect
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let border = selectionRect.insetBy(dx: -2, dy: -2)
        ctx.setStrokeColor(NSColor.systemBlue.cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineDash(phase: 0, lengths: [7, 4])
        ctx.stroke(border)
        ctx.restoreGState()
    }
}

private struct ScrollCaptureHUDView: View {
    @ObservedObject var model: ScrollCapturePanelModel
    let language: AppLanguage
    let onToggleAutoScroll: () -> Void
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.and.down.text.horizontal")
                    .foregroundStyle(Color.accentColor)
                    .font(.system(size: 13, weight: .semibold))
                Text(L10n.tr("capture.scroll", language: language))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if model.stitchedHeightPx > 0 {
                    Text("\(model.stitchedWidthPx)×\(model.stitchedHeightPx)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            // Live stitched preview
            ScrollView {
                if let img = model.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.tr("capture.scroll.capturing", language: language))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 160)
                }
            }
            .frame(height: 180)
            .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))

            Text(model.statusNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Button(action: onToggleAutoScroll) {
                HStack(spacing: 6) {
                    Image(systemName: model.isAutoScrolling ? "pause.circle.fill" : "play.circle.fill")
                    Text(L10n.tr(model.isAutoScrolling ? "capture.scroll.stop_auto" : "capture.scroll.start_auto", language: language))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            HStack(spacing: 8) {
                Button(L10n.tr("common.cancel", language: language), action: onCancel)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                Button(L10n.tr("common.done", language: language), action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(model.stitchedHeightPx == 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }
}
