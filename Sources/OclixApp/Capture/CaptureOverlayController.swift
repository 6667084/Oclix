import AppKit
import Foundation
import OclixCore
import SwiftUI

public enum CaptureMode: Sendable {
    case directOCR
    case directTranslate
    case unifiedToolbar
}

public enum CaptureFinalAction: Sendable {
    case ocr(CGImage, CGRect)
    case translate(CGImage, CGRect)
    case pin(CGImage, CGRect)
    case copyImage(CGImage, CGSize)
    case saveImage(CGImage)
    case failed(String)
    case cancelled
}

@MainActor
public final class CaptureOverlayController {
    private var panels: [OverlayPanel] = []
    private var toolbarPanel: NSPanel?
    private var frozenFrames: [CGDirectDisplayID: CapturedDisplayFrame] = [:]
    private var currentMode: CaptureMode = .unifiedToolbar
    private var currentLanguage: AppLanguage = .system
    private var enableOCRButton: Bool = true
    private var enableTranslateButton: Bool = true
    private var onComplete: ((CaptureFinalAction) -> Void)?
    private var activeSelectionScreen: NSScreen?
    private var activeSelectionGlobalRect: CGRect = .zero
    private var activeTool: AnnotationTool = .none
    private var annotations: [AnnotationElement] = []
    private weak var activeCanvasView: CaptureSelectionCanvasView?
    private var keyMonitor: Any?

    // Session lifecycle isolation prevents overlapping captures & leaked monitors
    private var activeSessionID = UUID()
    private var pendingCaptureTask: Task<Void, Never>?

    public var isCapturing: Bool { !panels.isEmpty || pendingCaptureTask != nil }

    public init() {}

    public func beginCapture(
        mode: CaptureMode,
        freezeScreen: Bool,
        language: AppLanguage,
        enableOCR: Bool = true,
        enableTranslate: Bool = true,
        completion: @escaping (CaptureFinalAction) -> Void
    ) {
        dismiss()
        let sessionID = UUID()
        self.activeSessionID = sessionID
        self.currentMode = mode
        self.currentLanguage = language
        self.enableOCRButton = enableOCR
        self.enableTranslateButton = enableTranslate
        self.onComplete = completion
        self.annotations = []
        self.activeTool = .none

        pendingCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let captured: [CGDirectDisplayID: CapturedDisplayFrame]
                if freezeScreen {
                    captured = try await ScreenCaptureEngine.shared.captureAllDisplays()
                } else {
                    captured = [:]
                }
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.frozenFrames = captured
                self.pendingCaptureTask = nil
                self.presentOverlayPanels(sessionID: sessionID)
            } catch {
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.pendingCaptureTask = nil
                self.finish(with: .cancelled, expectedSessionID: sessionID)
            }
        }
    }

    public func dismiss() {
        activeSessionID = UUID()
        pendingCaptureTask?.cancel()
        pendingCaptureTask = nil

        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        toolbarPanel?.orderOut(nil)
        toolbarPanel = nil
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
        frozenFrames.removeAll()
        activeSelectionScreen = nil
        activeSelectionGlobalRect = .zero
        activeCanvasView = nil
        annotations = []
        activeTool = .none
        NSCursor.arrow.set()
    }

    private func presentOverlayPanels(sessionID: UUID) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }

        for screen in NSScreen.screens {
            guard let displayID = screen.oclixDisplayID else { continue }
            let frozen = frozenFrames[displayID]

            let panel = OverlayPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.ignoresMouseEvents = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.setFrame(screen.frame, display: true)

            let canvas = CaptureSelectionCanvasView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                screen: screen,
                frozenImage: frozen?.image,
                hintText: L10n.tr("capture.hint", language: currentLanguage)
            )

            canvas.onNewSelectionStarted = { [weak self, weak canvas] in
                guard let self, self.activeSessionID == sessionID else { return }
                // Single source of truth: hide toolbar and reset selection/tool/annotations across all canvases
                self.clearActiveSelectionState(exceptCanvas: canvas)
            }

            canvas.onSelectionFinished = { [weak self, weak canvas] localRect in
                guard let self, let canvas, self.activeSessionID == sessionID else { return }
                let globalRect = CGRect(
                    x: screen.frame.origin.x + localRect.origin.x,
                    y: screen.frame.origin.y + localRect.origin.y,
                    width: localRect.width,
                    height: localRect.height
                ).intersection(screen.frame)
                self.handleSelectionCommitted(screen: screen, globalRect: globalRect, canvas: canvas, sessionID: sessionID)
            }

            canvas.onAnnotationsChanged = { [weak self] updated in
                guard let self, self.activeSessionID == sessionID else { return }
                self.annotations = updated
                self.refreshToolbar(sessionID: sessionID)
            }

            canvas.onCancelRequested = { [weak self] in
                self?.finish(with: .cancelled, expectedSessionID: sessionID)
            }

            panel.contentView = canvas
            panel.orderFrontRegardless()
            panels.append(panel)
        }

        let mouse = NSEvent.mouseLocation
        if let targetPanel = panels.first(where: { $0.frame.contains(mouse) }) ?? panels.first {
            targetPanel.makeKeyAndOrderFront(nil)
        }
        NSCursor.crosshair.set()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.activeSessionID == sessionID else { return event }
            if event.keyCode == 53 { // ESC
                self.finish(with: .cancelled, expectedSessionID: sessionID)
                return nil
            }
            if event.keyCode == 49 { // Space -> select entire active screen (clearing any prior annotations/tool)
                if let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main,
                   let panel = self.panels.first(where: { $0.frame == activeScreen.frame }),
                   let canvas = panel.contentView as? CaptureSelectionCanvasView {
                    self.clearActiveSelectionState(exceptCanvas: nil)
                    let fullLocal = NSRect(origin: .zero, size: activeScreen.frame.size)
                    canvas.setProgrammaticSelection(fullLocal)
                    self.handleSelectionCommitted(
                        screen: activeScreen,
                        globalRect: activeScreen.frame,
                        canvas: canvas,
                        sessionID: sessionID
                    )
                }
                return nil
            }
            return event
        }
    }

    private func clearActiveSelectionState(exceptCanvas: CaptureSelectionCanvasView?) {
        toolbarPanel?.orderOut(nil)
        toolbarPanel = nil
        activeSelectionScreen = nil
        activeSelectionGlobalRect = .zero
        activeCanvasView = exceptCanvas
        activeTool = .none
        annotations = []
        for panel in panels {
            if let c = panel.contentView as? CaptureSelectionCanvasView {
                c.activeAnnotationTool = .none
                if c !== exceptCanvas {
                    c.clearSelectionAndAnnotations()
                }
            }
        }
    }

    private func handleSelectionCommitted(
        screen: NSScreen,
        globalRect: CGRect,
        canvas: CaptureSelectionCanvasView,
        sessionID: UUID
    ) {
        guard globalRect.width >= 6, globalRect.height >= 6 else {
            clearActiveSelectionState(exceptCanvas: nil)
            return
        }
        self.activeSelectionScreen = screen
        self.activeSelectionGlobalRect = globalRect
        self.activeCanvasView = canvas

        switch currentMode {
        case .directOCR:
            dispatchFinalCapture(sessionID: sessionID, kind: .ocr(globalRect))
        case .directTranslate:
            dispatchFinalCapture(sessionID: sessionID, kind: .translate(globalRect))
        case .unifiedToolbar:
            presentToolbar(near: globalRect, on: screen, sessionID: sessionID)
        }
    }

    private enum FinalCaptureKind {
        case ocr(CGRect)
        case translate(CGRect)
        case pin(CGRect)
        case copy(CGSize)
        case save
    }

    private func dispatchFinalCapture(sessionID: UUID, kind: FinalCaptureKind) {
        let modeForRender: ImageRenderMode
        switch kind {
        case .ocr, .translate:
            modeForRender = .privacyRedactionsOnly
        case .pin, .copy, .save:
            modeForRender = .fullAnnotations
        }

        pendingCaptureTask?.cancel()
        pendingCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let image = try await self.captureFinalImage(renderMode: modeForRender, sessionID: sessionID)
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                guard let img = image else {
                    self.finish(with: .cancelled, expectedSessionID: sessionID)
                    return
                }
                switch kind {
                case .ocr(let rect): self.finish(with: .ocr(img, rect), expectedSessionID: sessionID)
                case .translate(let rect): self.finish(with: .translate(img, rect), expectedSessionID: sessionID)
                case .pin(let rect): self.finish(with: .pin(img, rect), expectedSessionID: sessionID)
                case .copy(let logicalSize): self.finish(with: .copyImage(img, logicalSize), expectedSessionID: sessionID)
                case .save: self.finish(with: .saveImage(img), expectedSessionID: sessionID)
                }
            } catch {
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.finish(
                    with: .failed(L10n.tr("capture.redaction_failed", language: self.currentLanguage)),
                    expectedSessionID: sessionID
                )
            }
        }
    }

    private func presentToolbar(near globalRect: CGRect, on screen: NSScreen, sessionID: UUID) {
        toolbarPanel?.orderOut(nil)

        let toolbarWidth: CGFloat = (enableOCRButton && enableTranslateButton) ? 468 : 390
        let toolbarHeight: CGFloat = 46
        let desiredOrigin = ScreenCoordinateMapper.clampToolbarOrigin(
            selectionInAppKit: Rect2D(
                x: globalRect.origin.x,
                y: globalRect.origin.y,
                width: globalRect.width,
                height: globalRect.height
            ),
            toolbarSize: (width: Double(toolbarWidth), height: Double(toolbarHeight)),
            visibleFrame: Rect2D(
                x: screen.visibleFrame.origin.x,
                y: screen.visibleFrame.origin.y,
                width: screen.visibleFrame.width,
                height: screen.visibleFrame.height
            ),
            margin: 10
        )

        let panel = NSPanel(
            contentRect: NSRect(x: desiredOrigin.x, y: desiredOrigin.y, width: toolbarWidth, height: toolbarHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver + 1
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        toolbarPanel = panel
        refreshToolbar(sessionID: sessionID)
        panel.orderFrontRegardless()
    }

    private func refreshToolbar(sessionID: UUID) {
        guard let toolbarPanel, activeSessionID == sessionID else { return }
        let binding = Binding<AnnotationTool>(
            get: { [weak self] in self?.activeTool ?? .none },
            set: { [weak self] newTool in
                guard let self, self.activeSessionID == sessionID else { return }
                self.activeTool = newTool
                self.activeCanvasView?.activeAnnotationTool = newTool
                self.refreshToolbar(sessionID: sessionID)
            }
        )

        let view = CaptureToolbarView(
            language: currentLanguage,
            enableOCR: enableOCRButton,
            enableTranslate: enableTranslateButton,
            activeTool: binding,
            canUndo: !annotations.isEmpty,
            onOCR: { [weak self] in
                guard let self else { return }
                self.dispatchFinalCapture(sessionID: sessionID, kind: .ocr(self.activeSelectionGlobalRect))
            },
            onTranslate: { [weak self] in
                guard let self else { return }
                self.dispatchFinalCapture(sessionID: sessionID, kind: .translate(self.activeSelectionGlobalRect))
            },
            onUndo: { [weak self] in
                self?.activeCanvasView?.undoAnnotation()
            },
            onPin: { [weak self] in
                guard let self else { return }
                self.dispatchFinalCapture(sessionID: sessionID, kind: .pin(self.activeSelectionGlobalRect))
            },
            onCopy: { [weak self] in
                guard let self else { return }
                self.dispatchFinalCapture(sessionID: sessionID, kind: .copy(self.activeSelectionGlobalRect.size))
            },
            onSave: { [weak self] in
                guard let self else { return }
                self.dispatchFinalCapture(sessionID: sessionID, kind: .save)
            },
            onCancel: { [weak self] in
                self?.finish(with: .cancelled, expectedSessionID: sessionID)
            }
        )

        toolbarPanel.contentView = NSHostingView(rootView: view)
    }

    private enum ImageRenderMode {
        case privacyRedactionsOnly
        case fullAnnotations
    }

    private func captureFinalImage(renderMode: ImageRenderMode, sessionID: UUID) async throws -> CGImage? {
        guard activeSessionID == sessionID,
              let screen = activeSelectionScreen,
              let displayID = screen.oclixDisplayID,
              activeSelectionGlobalRect.width >= 6,
              activeSelectionGlobalRect.height >= 6 else {
            return nil
        }

        let base: CGImage?
        if let frozen = frozenFrames[displayID] {
            base = ScreenCaptureEngine.shared.crop(frame: frozen, selectionInAppKit: activeSelectionGlobalRect)
        } else {
            toolbarPanel?.orderOut(nil)
            for p in panels { p.orderOut(nil) }
            try? await Task.sleep(for: .milliseconds(50))
            guard activeSessionID == sessionID else { return nil }
            if let liveFrames = try? await ScreenCaptureEngine.shared.captureAllDisplays(),
               let frame = liveFrames[displayID] {
                base = ScreenCaptureEngine.shared.crop(frame: frame, selectionInAppKit: activeSelectionGlobalRect)
            } else {
                base = nil
            }
        }

        guard let cropped = base else { return nil }
        switch renderMode {
        case .privacyRedactionsOnly:
            return try AnnotationRenderer.renderPrivacyRedactedOnly(baseImage: cropped, annotations: annotations)
        case .fullAnnotations:
            return try AnnotationRenderer.renderComposite(baseImage: cropped, annotations: annotations)
        }
    }

    private func finish(with action: CaptureFinalAction, expectedSessionID: UUID) {
        guard activeSessionID == expectedSessionID else { return }
        let cb = onComplete
        onComplete = nil
        dismiss()
        cb?(action)
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class CaptureSelectionCanvasView: NSView {
    private let screen: NSScreen
    private let frozenImage: CGImage?
    private let hintText: String

    private var dragStart: CGPoint?
    private var selectionRect: CGRect?
    private var currentMousePoint: CGPoint?
    private var trackingAreaRef: NSTrackingArea?

    var activeAnnotationTool: AnnotationTool = .none
    private var annotations: [AnnotationElement] = []
    private var inProgressAnnotation: AnnotationElement?

    var onNewSelectionStarted: (() -> Void)?
    var onSelectionFinished: ((CGRect) -> Void)?
    var onAnnotationsChanged: (([AnnotationElement]) -> Void)?
    var onCancelRequested: (() -> Void)?

    init(frame: NSRect, screen: NSScreen, frozenImage: CGImage?, hintText: String) {
        self.screen = screen
        self.frozenImage = frozenImage
        self.hintText = hintText
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    func clearSelectionAndAnnotations() {
        dragStart = nil
        selectionRect = nil
        inProgressAnnotation = nil
        annotations.removeAll()
        activeAnnotationTool = .none
        needsDisplay = true
    }

    func setProgrammaticSelection(_ rect: CGRect) {
        annotations.removeAll()
        inProgressAnnotation = nil
        activeAnnotationTool = .none
        selectionRect = rect
        needsDisplay = true
    }

    func undoAnnotation() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        onAnnotationsChanged?(annotations)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        currentMousePoint = convert(event.locationInWindow, from: nil)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancelRequested?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        currentMousePoint = pt

        if activeAnnotationTool != .none, let sel = selectionRect, sel.contains(pt) {
            let norm = normalizedPoint(pt, inside: sel)
            inProgressAnnotation = AnnotationElement(tool: activeAnnotationTool, startNormalized: norm, endNormalized: norm)
            needsDisplay = true
            return
        }

        // Start a brand-new selection: notify controller first so toolbar & old state clear atomically
        activeAnnotationTool = .none
        annotations.removeAll()
        inProgressAnnotation = nil
        onNewSelectionStarted?()
        dragStart = pt
        selectionRect = CGRect(origin: pt, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        currentMousePoint = pt

        if var draft = inProgressAnnotation, let sel = selectionRect {
            draft.endNormalized = normalizedPoint(pt, inside: sel)
            inProgressAnnotation = draft
            needsDisplay = true
            return
        }

        if let start = dragStart {
            selectionRect = CGRect(
                x: min(start.x, pt.x),
                y: min(start.y, pt.y),
                width: abs(pt.x - start.x),
                height: abs(pt.y - start.y)
            )
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        currentMousePoint = pt

        if var draft = inProgressAnnotation, let sel = selectionRect {
            draft.endNormalized = normalizedPoint(pt, inside: sel)
            let wPts = abs(draft.endNormalized.x - draft.startNormalized.x) * sel.width
            let hPts = abs(draft.endNormalized.y - draft.startNormalized.y) * sel.height
            inProgressAnnotation = nil
            // Discard accidental micro-clicks (< 3pt) for rectangle/redaction so degenerate boxes aren't committed
            let isValidDrag = (draft.tool == .arrow) ? hypot(wPts, hPts) >= 4 : (wPts >= 3 && hPts >= 3)
            if isValidDrag {
                annotations.append(draft)
                onAnnotationsChanged?(annotations)
            }
            needsDisplay = true
            return
        }

        dragStart = nil
        if let rect = selectionRect, rect.width >= 6, rect.height >= 6 {
            onSelectionFinished?(rect)
        } else {
            selectionRect = nil
            needsDisplay = true
        }
    }

    private func clampedToBounds(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(pt.x, bounds.minX), bounds.maxX),
            y: min(max(pt.y, bounds.minY), bounds.maxY)
        )
    }

    private func normalizedPoint(_ pt: CGPoint, inside rect: CGRect) -> CGPoint {
        CGPoint(
            x: min(1, max(0, (pt.x - rect.minX) / max(1, rect.width))),
            y: min(1, max(0, (pt.y - rect.minY) / max(1, rect.height)))
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if let frozen = frozenImage {
            ctx.draw(frozen, in: bounds)
        }

        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.34).cgColor)
        if let sel = selectionRect, sel.width > 1, sel.height > 1 {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(sel)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        if let sel = selectionRect, sel.width > 1, sel.height > 1 {
            drawAnnotationsPreview(in: ctx, selection: sel)

            ctx.saveGState()
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.stroke(sel.insetBy(dx: -0.75, dy: -0.75))
            ctx.restoreGState()

            let dimLabel = "\(Int(sel.width)) × \(Int(sel.height))"
            drawBadge(dimLabel, at: CGPoint(x: sel.minX, y: min(bounds.maxY - 26, sel.maxY + 6)))
        } else {
            drawHintBanner()
        }

        if activeAnnotationTool == .none, let mouse = currentMousePoint, let frozen = frozenImage {
            drawMagnifier(at: mouse, frozenImage: frozen, in: ctx)
        }
    }

    private func drawAnnotationsPreview(in ctx: CGContext, selection: CGRect) {
        let all = annotations + (inProgressAnnotation.map { [$0] } ?? [])
        for item in all {
            let p1 = CGPoint(
                x: selection.minX + item.startNormalized.x * selection.width,
                y: selection.minY + item.startNormalized.y * selection.height
            )
            let p2 = CGPoint(
                x: selection.minX + item.endNormalized.x * selection.width,
                y: selection.minY + item.endNormalized.y * selection.height
            )
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
            switch item.tool {
            case .none:
                break
            case .rectangle:
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.systemRed.cgColor)
                ctx.setLineWidth(2.5)
                ctx.stroke(rect)
                ctx.restoreGState()
            case .arrow:
                AnnotationRenderer.drawArrow(in: ctx, from: p1, to: p2, lineWidth: 2.5)
            case .mosaic:
                ctx.saveGState()
                ctx.setFillColor(NSColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1.0).cgColor)
                ctx.fill(rect)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.stroke(rect)
                ctx.restoreGState()
            }
        }
    }

    private func drawHintBanner() {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (hintText as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 14
        let padY: CGFloat = 7
        let box = CGRect(
            x: (bounds.width - size.width) / 2 - padX,
            y: bounds.height - 64,
            width: size.width + padX * 2,
            height: size.height + padY * 2
        )
        let path = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
        NSColor.black.withAlphaComponent(0.68).setFill()
        path.fill()
        (hintText as NSString).draw(at: CGPoint(x: box.minX + padX, y: box.minY + padY), withAttributes: attrs)
    }

    private func drawBadge(_ text: String, at origin: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let rect = CGRect(x: origin.x, y: origin.y, width: size.width + 12, height: size.height + 6)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.75).setFill()
        path.fill()
        (text as NSString).draw(at: CGPoint(x: rect.minX + 6, y: rect.minY + 3), withAttributes: attrs)
    }

    private func drawMagnifier(at point: CGPoint, frozenImage: CGImage, in ctx: CGContext) {
        let loupeSize: CGFloat = 96
        let samplePts: CGFloat = 20
        // Use true frozenImage-to-bounds pixel ratios for exact scaled/fractional HiDPI alignment
        let scaleX = CGFloat(frozenImage.width) / max(1.0, bounds.width)
        let scaleY = CGFloat(frozenImage.height) / max(1.0, bounds.height)

        let cropX = (point.x - samplePts / 2) * scaleX
        let cropY = (bounds.height - point.y - samplePts / 2) * scaleY
        let cropRect = CGRect(x: cropX, y: cropY, width: samplePts * scaleX, height: samplePts * scaleY)
            .intersection(CGRect(x: 0, y: 0, width: frozenImage.width, height: frozenImage.height))
        guard let sample = frozenImage.cropping(to: cropRect) else { return }

        var loupeOrigin = CGPoint(x: point.x + 22, y: point.y - loupeSize - 22)
        if loupeOrigin.x + loupeSize > bounds.maxX - 10 {
            loupeOrigin.x = point.x - loupeSize - 22
        }
        if loupeOrigin.y < 10 {
            loupeOrigin.y = point.y + 22
        }
        let loupeRect = CGRect(origin: loupeOrigin, size: CGSize(width: loupeSize, height: loupeSize))

        ctx.saveGState()
        let clipPath = CGPath(roundedRect: loupeRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()
        ctx.interpolationQuality = .none
        ctx.draw(sample, in: loupeRect)

        ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: loupeRect.midX, y: loupeRect.minY))
        ctx.addLine(to: CGPoint(x: loupeRect.midX, y: loupeRect.maxY))
        ctx.move(to: CGPoint(x: loupeRect.minX, y: loupeRect.midY))
        ctx.addLine(to: CGPoint(x: loupeRect.maxX, y: loupeRect.midY))
        ctx.strokePath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()
    }
}
