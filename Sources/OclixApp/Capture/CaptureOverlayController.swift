import AppKit
import Foundation
import OclixCore
import QuartzCore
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
    private var toolbarState = CaptureToolbarState()
    private var frozenFrames: [CGDirectDisplayID: CapturedDisplayFrame] = [:]
    private var currentMode: CaptureMode = .unifiedToolbar
    private var currentLanguage: AppLanguage = .system
    private var enableOCRButton: Bool = true
    private var enableTranslateButton: Bool = true
    private var onComplete: ((CaptureFinalAction) -> Void)?
    private var activeSelectionScreen: NSScreen?
    private var activeSelectionGlobalRect: CGRect = .zero
    private var annotations: [AnnotationElement] = []
    private weak var activeCanvasView: CaptureSelectionCanvasView?
    private var keyMonitor: Any?
    private var screenParamsObserver: NSObjectProtocol?
    private var previouslyActiveApp: NSRunningApplication?

    // Session lifecycle isolation prevents overlapping captures & leaked monitors
    private var activeSessionID = UUID()
    private var pendingCaptureTask: Task<Void, Never>?

    public var isCapturing: Bool { !panels.isEmpty || pendingCaptureTask != nil }

    public init() {}

    deinit {
        // Explicit cleanup is performed via dismiss() on MainActor
    }

    public func beginCapture(
        mode: CaptureMode,
        freezeScreen: Bool,
        language: AppLanguage,
        enableOCR: Bool = true,
        enableTranslate: Bool = true,
        completion: @escaping (CaptureFinalAction) -> Void
    ) {
        dismiss(restorePreviousApp: false)
        let sessionID = UUID()
        self.activeSessionID = sessionID
        self.currentMode = mode
        self.currentLanguage = language
        self.enableOCRButton = enableOCR
        self.enableTranslateButton = enableTranslate
        self.onComplete = completion
        self.annotations = []
        self.toolbarState = CaptureToolbarState()
        let front = NSWorkspace.shared.frontmostApplication
        self.previouslyActiveApp = (front?.bundleIdentifier != Bundle.main.bundleIdentifier) ? front : nil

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
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.pendingCaptureTask = nil
                self.finish(with: .failed(error.localizedDescription), expectedSessionID: sessionID)
            }
        }
    }

    public func dismiss(restorePreviousApp: Bool = false) {
        activeSessionID = UUID()
        pendingCaptureTask?.cancel()
        pendingCaptureTask = nil

        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let obs = screenParamsObserver {
            NotificationCenter.default.removeObserver(obs)
            screenParamsObserver = nil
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
        toolbarState.activeTool = .none
        toolbarState.canUndo = false
        NSCursor.arrow.set()

        let appToRestore = previouslyActiveApp
        previouslyActiveApp = nil
        if restorePreviousApp, let appToRestore, !appToRestore.isTerminated {
            appToRestore.activate()
        }
    }

    private func hintTextForCurrentMode() -> String {
        switch currentMode {
        case .directOCR:
            return L10n.tr("capture.hint.ocr", language: currentLanguage)
        case .directTranslate:
            return L10n.tr("capture.hint.translate", language: currentLanguage)
        case .unifiedToolbar:
            return L10n.tr("capture.hint", language: currentLanguage)
        }
    }

    private func presentOverlayPanels(sessionID: UUID) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let obs = screenParamsObserver {
            NotificationCenter.default.removeObserver(obs)
            screenParamsObserver = nil
        }

        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.finish(with: .cancelled, expectedSessionID: sessionID)
            }
        }

        let hint = hintTextForCurrentMode()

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
                hintText: hint
            )

            canvas.onNewSelectionStarted = { [weak self, weak canvas] in
                guard let self, self.activeSessionID == sessionID else { return }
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
                self.toolbarState.canUndo = !updated.isEmpty
            }

            canvas.onCancelRequested = { [weak self] in
                self?.finish(with: .cancelled, expectedSessionID: sessionID)
            }

            panel.contentView = canvas
            panel.orderFrontRegardless()
            panels.append(panel)
        }

        // Activate briefly so our overlay panels reliably receive ESC / Space / ⌘Z / ⌘C / Return even in LSUIElement mode
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        if let targetPanel = panels.first(where: { $0.frame.contains(mouse) }) ?? panels.first {
            targetPanel.makeKeyAndOrderFront(nil)
        }
        NSCursor.crosshair.set()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.activeSessionID == sessionID else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            if event.keyCode == 53 { // ESC
                if self.toolbarState.activeTool != .none {
                    self.toolbarState.activeTool = .none
                    self.activeCanvasView?.activeAnnotationTool = .none
                } else {
                    self.finish(with: .cancelled, expectedSessionID: sessionID)
                }
                return nil
            }
            if mods == [.command] && event.keyCode == 6 { // ⌘Z -> undo annotation
                self.activeCanvasView?.undoAnnotation()
                return nil
            }
            if mods == [.command] && event.keyCode == 8, self.activeSelectionGlobalRect.width >= 6 { // ⌘C -> copy selection
                self.dispatchFinalCapture(sessionID: sessionID, kind: .copy(self.activeSelectionGlobalRect.size))
                return nil
            }
            if (event.keyCode == 36 || event.keyCode == 76), self.activeSelectionGlobalRect.width >= 6 { // Return -> primary action
                if self.enableOCRButton {
                    self.dispatchFinalCapture(sessionID: sessionID, kind: .ocr(self.activeSelectionGlobalRect))
                } else if self.enableTranslateButton {
                    self.dispatchFinalCapture(sessionID: sessionID, kind: .translate(self.activeSelectionGlobalRect))
                } else {
                    self.dispatchFinalCapture(sessionID: sessionID, kind: .copy(self.activeSelectionGlobalRect.size))
                }
                return nil
            }
            if event.keyCode == 49 { // Space -> select entire active screen (ignored if annotations exist to prevent accidental wipe)
                guard self.annotations.isEmpty && self.toolbarState.activeTool == .none else { return nil }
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
        toolbarState.activeTool = .none
        toolbarState.canUndo = false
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
            } catch is CancellationError {
                return
            } catch is AnnotationRenderError {
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.finish(
                    with: .failed(L10n.tr("capture.redaction_failed", language: self.currentLanguage)),
                    expectedSessionID: sessionID
                )
            } catch {
                guard !Task.isCancelled, self.activeSessionID == sessionID else { return }
                self.finish(
                    with: .failed(error.localizedDescription),
                    expectedSessionID: sessionID
                )
            }
        }
    }

    private func presentToolbar(near globalRect: CGRect, on screen: NSScreen, sessionID: UUID) {
        toolbarPanel?.orderOut(nil)

        toolbarState.activeTool = .none
        toolbarState.canUndo = !annotations.isEmpty

        let view = CaptureToolbarView(
            language: currentLanguage,
            enableOCR: enableOCRButton,
            enableTranslate: enableTranslateButton,
            state: toolbarState,
            onToolSelected: { [weak self] newTool in
                guard let self, self.activeSessionID == sessionID else { return }
                self.activeCanvasView?.activeAnnotationTool = newTool
            },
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

        // Measure true localized content + shadow padding via fittingSize so labels NEVER truncate in ZH or EN!
        let hosting = NSHostingView(rootView: view)
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let toolbarWidth = max(360, ceil(fitted.width))
        let toolbarHeight = max(60, ceil(fitted.height))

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
            margin: 4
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
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = hosting
        toolbarPanel = panel
        panel.orderFrontRegardless()
    }

    private enum ImageRenderMode: Sendable {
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
            try? await Task.sleep(for: .milliseconds(45))
            guard activeSessionID == sessionID else { return nil }
            // Fast single-display region capture (never re-captures all displays when Freeze Screen is off!)
            base = try await ScreenCaptureEngine.shared.captureSelection(
                on: screen,
                selectionInAppKit: activeSelectionGlobalRect
            )
        }

        guard let cropped = base else { return nil }
        let currentAnnotations = self.annotations
        if currentAnnotations.isEmpty {
            return cropped
        }
        // Composite annotations off the main thread for snappy responsiveness on large HiDPI crops
        return try await Task.detached(priority: .userInitiated) {
            switch renderMode {
            case .privacyRedactionsOnly:
                return try AnnotationRenderer.renderPrivacyRedactedOnly(baseImage: cropped, annotations: currentAnnotations)
            case .fullAnnotations:
                return try AnnotationRenderer.renderComposite(baseImage: cropped, annotations: currentAnnotations)
            }
        }.value
    }

    private func finish(with action: CaptureFinalAction, expectedSessionID: UUID) {
        guard activeSessionID == expectedSessionID else { return }
        let cb = onComplete
        onComplete = nil
        let shouldRestoreApp: Bool
        switch action {
        case .cancelled, .copyImage, .ocr, .pin:
            shouldRestoreApp = true
        case .translate, .saveImage, .failed:
            shouldRestoreApp = false
        }
        dismiss(restorePreviousApp: shouldRestoreApp)
        cb?(action)
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// GPU-layered capture canvas:
/// - Static frozen display bitmap lives in a dedicated GPU `CALayer` (zero 5K CPU redraws on mouse movement!).
/// - Dim cutout mask lives in a `CAShapeLayer` updated only when the selection rect changes.
/// - Magnifier loupe lives in a tiny 96x96 subview that moves without dirtying the screen canvas.
private final class CaptureSelectionCanvasView: NSView {
    private let screen: NSScreen
    private let frozenImage: CGImage?
    private let hintText: String

    private let frozenLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let overlayDrawingView: SelectionAndAnnotationLayerView
    private let loupeView: CaptureLoupeView?

    private var dragStart: CGPoint?
    private var selectionRect: CGRect? {
        didSet {
            updateDimMask()
            overlayDrawingView.selectionRect = selectionRect
            overlayDrawingView.needsDisplay = true
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    var activeAnnotationTool: AnnotationTool = .none {
        didSet {
            loupeView?.isHidden = (activeAnnotationTool != .none)
        }
    }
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
        self.overlayDrawingView = SelectionAndAnnotationLayerView(frame: NSRect(origin: .zero, size: frame.size), hintText: hintText)
        self.loupeView = frozenImage.map { CaptureLoupeView(frozenImage: $0, canvasSize: frame.size) }
        super.init(frame: frame)

        wantsLayer = true
        let rootLayer = CALayer()
        rootLayer.frame = bounds
        self.layer = rootLayer

        if let frozenImage {
            frozenLayer.frame = bounds
            frozenLayer.contents = frozenImage
            frozenLayer.contentsGravity = .resize
            frozenLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            rootLayer.addSublayer(frozenLayer)
        }

        dimLayer.frame = bounds
        dimLayer.fillColor = NSColor.black.withAlphaComponent(0.34).cgColor
        dimLayer.fillRule = .evenOdd
        dimLayer.actions = ["path": NSNull()]
        rootLayer.addSublayer(dimLayer)
        updateDimMask()

        overlayDrawingView.autoresizingMask = [.width, .height]
        addSubview(overlayDrawingView)

        if let loupe = loupeView {
            loupe.isHidden = true
            addSubview(loupe)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func updateDimMask() {
        let path = CGMutablePath()
        path.addRect(bounds)
        if let sel = selectionRect, sel.width > 1, sel.height > 1 {
            path.addRect(sel)
        }
        dimLayer.path = path
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    func clearSelectionAndAnnotations() {
        dragStart = nil
        inProgressAnnotation = nil
        annotations.removeAll()
        activeAnnotationTool = .none
        overlayDrawingView.annotations = []
        overlayDrawingView.inProgressAnnotation = nil
        selectionRect = nil
    }

    func setProgrammaticSelection(_ rect: CGRect) {
        annotations.removeAll()
        inProgressAnnotation = nil
        activeAnnotationTool = .none
        overlayDrawingView.annotations = []
        overlayDrawingView.inProgressAnnotation = nil
        selectionRect = rect
    }

    func undoAnnotation() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        overlayDrawingView.annotations = annotations
        overlayDrawingView.needsDisplay = true
        onAnnotationsChanged?(annotations)
    }

    override func mouseExited(with event: NSEvent) {
        loupeView?.isHidden = true
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        NSCursor.crosshair.set()
        updateLoupe(at: pt)
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancelRequested?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))

        if activeAnnotationTool != .none {
            if let sel = selectionRect, sel.contains(pt) {
                let norm = normalizedPoint(pt, inside: sel)
                inProgressAnnotation = AnnotationElement(tool: activeAnnotationTool, startNormalized: norm, endNormalized: norm)
                overlayDrawingView.inProgressAnnotation = inProgressAnnotation
                overlayDrawingView.needsDisplay = true
            }
            // Clicking outside selection while an annotation tool is active NEVER wipes existing work!
            return
        }

        // If user already drew annotations and accidentally clicks outside without dragging, keep annotations safe;
        // only start a brand-new selection if no annotations exist yet (user can press Undo or ESC to restart).
        if !annotations.isEmpty {
            return
        }

        activeAnnotationTool = .none
        annotations.removeAll()
        inProgressAnnotation = nil
        overlayDrawingView.annotations = []
        overlayDrawingView.inProgressAnnotation = nil
        onNewSelectionStarted?()
        dragStart = pt
        selectionRect = CGRect(origin: pt, size: .zero)
        updateLoupe(at: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))

        if var draft = inProgressAnnotation, let sel = selectionRect {
            draft.endNormalized = normalizedPoint(pt, inside: sel)
            inProgressAnnotation = draft
            overlayDrawingView.inProgressAnnotation = draft
            overlayDrawingView.needsDisplay = true
            return
        }

        if let start = dragStart {
            selectionRect = CGRect(
                x: min(start.x, pt.x),
                y: min(start.y, pt.y),
                width: abs(pt.x - start.x),
                height: abs(pt.y - start.y)
            )
            updateLoupe(at: pt)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))

        if var draft = inProgressAnnotation, let sel = selectionRect {
            draft.endNormalized = normalizedPoint(pt, inside: sel)
            let wPts = abs(draft.endNormalized.x - draft.startNormalized.x) * sel.width
            let hPts = abs(draft.endNormalized.y - draft.startNormalized.y) * sel.height
            inProgressAnnotation = nil
            overlayDrawingView.inProgressAnnotation = nil
            let isValidDrag = (draft.tool == .arrow) ? hypot(wPts, hPts) >= 4 : (wPts >= 3 && hPts >= 3)
            if isValidDrag {
                annotations.append(draft)
                overlayDrawingView.annotations = annotations
                onAnnotationsChanged?(annotations)
            }
            overlayDrawingView.needsDisplay = true
            return
        }

        dragStart = nil
        if let rect = selectionRect, rect.width >= 6, rect.height >= 6 {
            loupeView?.isHidden = true
            onSelectionFinished?(rect)
        } else {
            selectionRect = nil
        }
    }

    private func updateLoupe(at point: CGPoint) {
        guard activeAnnotationTool == .none, let loupe = loupeView else { return }
        loupe.isHidden = false
        loupe.update(forMousePoint: point, insideBounds: bounds)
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
}

/// Lightweight transparent overlay that ONLY redraws selection border, dimension badge, hint banner, and annotations
/// (never touches the 5K frozen display bitmap!).
private final class SelectionAndAnnotationLayerView: NSView {
    let hintText: String
    var selectionRect: CGRect?
    var annotations: [AnnotationElement] = []
    var inProgressAnnotation: AnnotationElement?

    init(frame: NSRect, hintText: String) {
        self.hintText = hintText
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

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
}

/// Independent 96x96pt magnifier subview that tracks the cursor at 120 FPS without dirtying the full-screen canvas.
private final class CaptureLoupeView: NSView {
    private let frozenImage: CGImage
    private let scaleX: CGFloat
    private let scaleY: CGFloat
    private let canvasHeight: CGFloat
    private let loupeSize: CGFloat = 96
    private let samplePts: CGFloat = 20
    private var sampledImage: CGImage?

    init(frozenImage: CGImage, canvasSize: CGSize) {
        self.frozenImage = frozenImage
        self.scaleX = CGFloat(frozenImage.width) / max(1.0, canvasSize.width)
        self.scaleY = CGFloat(frozenImage.height) / max(1.0, canvasSize.height)
        self.canvasHeight = canvasSize.height
        super.init(frame: NSRect(x: 0, y: 0, width: 96, height: 96))
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(forMousePoint point: CGPoint, insideBounds bounds: CGRect) {
        let cropX = (point.x - samplePts / 2) * scaleX
        let cropY = (canvasHeight - point.y - samplePts / 2) * scaleY
        let cropRect = CGRect(x: cropX, y: cropY, width: samplePts * scaleX, height: samplePts * scaleY)
            .intersection(CGRect(x: 0, y: 0, width: frozenImage.width, height: frozenImage.height))
        sampledImage = frozenImage.cropping(to: cropRect)

        var origin = CGPoint(x: point.x + 22, y: point.y - loupeSize - 22)
        if origin.x + loupeSize > bounds.maxX - 10 {
            origin.x = point.x - loupeSize - 22
        }
        if origin.y < 10 {
            origin.y = point.y + 22
        }
        frame = CGRect(origin: origin, size: CGSize(width: loupeSize, height: loupeSize))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let sample = sampledImage else { return }
        ctx.interpolationQuality = .none
        ctx.draw(sample, in: bounds)

        ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: bounds.midX, y: bounds.minY))
        ctx.addLine(to: CGPoint(x: bounds.midX, y: bounds.maxY))
        ctx.move(to: CGPoint(x: bounds.minX, y: bounds.midY))
        ctx.addLine(to: CGPoint(x: bounds.maxX, y: bounds.midY))
        ctx.strokePath()
    }
}
