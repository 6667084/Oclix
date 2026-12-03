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
    case scrollCaptureFinished(CGImage, CGRect)
    case failed(String)
    case cancelled
}

@MainActor
public final class CaptureOverlayController {
    private var panels: [OverlayPanel] = []
    private var toolbarPanel: NSPanel?
    private var toolbarHostingView: NSHostingView<CaptureToolbarView>?
    private var toolbarState = CaptureToolbarState()
    private var frozenFrames: [CGDirectDisplayID: CapturedDisplayFrame] = [:]
    private var snapDetector: WindowElementSnapDetector?
    private let scrollCaptureController = ScrollCaptureController()

    private var currentMode: CaptureMode = .unifiedToolbar
    private var currentLanguage: AppLanguage = .system
    private var enableOCRButton: Bool = true
    private var enableTranslateButton: Bool = true
    private var autoSnapEnabled: Bool = true
    private var snapHoverSeconds: TimeInterval = 0.5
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
    private var isFinalizingCapture = false
    private var lastBeginCaptureAt: Date = .distantPast

    public var isCapturing: Bool { !panels.isEmpty || pendingCaptureTask != nil || scrollCaptureController.isRunning }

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
        autoSnapEnabled: Bool = true,
        snapHoverSeconds: TimeInterval = 0.5,
        completion: @escaping (CaptureFinalAction) -> Void
    ) {
        // Coalesce rapid duplicate presses of the same capture shortcut while displays are still being captured
        let now = Date()
        if pendingCaptureTask != nil, currentMode == mode, now.timeIntervalSince(lastBeginCaptureAt) < 0.35 {
            return
        }
        lastBeginCaptureAt = now

        // Preserve the real previously active app when switching or restarting capture while Oclix overlay is frontmost
        let carriedPreviousApp = previouslyActiveApp
        dismiss(restorePreviousApp: false)
        let sessionID = UUID()
        self.activeSessionID = sessionID
        self.isFinalizingCapture = false
        self.currentMode = mode
        self.currentLanguage = language
        self.enableOCRButton = enableOCR
        self.enableTranslateButton = enableTranslate
        self.autoSnapEnabled = autoSnapEnabled
        self.snapHoverSeconds = min(2.0, max(0.1, snapHoverSeconds))
        self.onComplete = completion
        self.annotations = []
        self.toolbarState = CaptureToolbarState()
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front.bundleIdentifier != Bundle.main.bundleIdentifier {
            self.previouslyActiveApp = front
        } else if let carriedPreviousApp, !carriedPreviousApp.isTerminated {
            self.previouslyActiveApp = carriedPreviousApp
        } else {
            self.previouslyActiveApp = nil
        }

        // Snapshot visible windows BEFORE presenting our overlay panels so Z-order & bounds are pristine
        self.snapDetector = autoSnapEnabled ? WindowElementSnapDetector() : nil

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
        isFinalizingCapture = false
        pendingCaptureTask?.cancel()
        pendingCaptureTask = nil
        if scrollCaptureController.isRunning {
            scrollCaptureController.cancel()
        }

        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let obs = screenParamsObserver {
            NotificationCenter.default.removeObserver(obs)
            screenParamsObserver = nil
        }
        activeCanvasView?.cancelInlineTextEditor()
        let retiringToolbar = toolbarPanel
        let retiringToolbarHosting = toolbarHostingView
        let retiringPanels = panels
        retiringToolbar?.orderOut(nil)
        toolbarPanel = nil
        toolbarHostingView = nil
        for panel in retiringPanels {
            (panel.contentView as? CaptureSelectionCanvasView)?.prepareForTeardown()
            panel.orderOut(nil)
        }
        panels.removeAll()
        if retiringToolbar != nil || retiringToolbarHosting != nil || !retiringPanels.isEmpty {
            DispatchQueue.main.async {
                _ = retiringToolbar
                _ = retiringToolbarHosting
                _ = retiringPanels
            }
        }
        frozenFrames.removeAll()
        snapDetector = nil
        activeSelectionScreen = nil
        activeSelectionGlobalRect = .zero
        activeCanvasView = nil
        annotations = []
        toolbarState.activeTool = .none
        toolbarState.canUndo = false
        toolbarState.canRedo = false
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
            return L10n.tr(autoSnapEnabled ? "capture.hint.snap" : "capture.hint", language: currentLanguage)
        }
    }

    private func modeBadgeTextForCurrentMode() -> String {
        switch currentMode {
        case .directOCR:
            return L10n.tr("capture.badge.ocr", language: currentLanguage)
        case .directTranslate:
            return L10n.tr("capture.badge.translate", language: currentLanguage)
        case .unifiedToolbar:
            return L10n.tr("capture.badge.unified", language: currentLanguage)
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
        let modeBadge = modeBadgeTextForCurrentMode()
        let snapPrompt = L10n.tr("capture.snap.click_hint", language: currentLanguage)
        let initialMouse = NSEvent.mouseLocation

        for screen in NSScreen.screens {
            guard let displayID = screen.oclixDisplayID else { continue }
            let frozen = frozenFrames[displayID]

            let panel = OverlayPanel(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.setFrame(screen.frame, display: true)

            let localCursor: CGPoint? = screen.frame.contains(initialMouse)
                ? CGPoint(x: initialMouse.x - screen.frame.origin.x, y: initialMouse.y - screen.frame.origin.y)
                : nil

            let canvas = CaptureSelectionCanvasView(
                frame: NSRect(origin: .zero, size: screen.frame.size),
                screen: screen,
                frozenImage: frozen?.image,
                hintText: hint,
                modeBadgeText: modeBadge,
                snapPromptText: snapPrompt,
                textPlaceholder: L10n.tr("capture.text.placeholder", language: currentLanguage),
                toolbarState: toolbarState,
                snapDetector: snapDetector,
                autoSnapEnabled: autoSnapEnabled,
                snapHoverSeconds: snapHoverSeconds,
                initialCursorPoint: localCursor
            )

            canvas.onCursorMovedOnScreen = { [weak self, weak canvas] in
                guard let self, self.activeSessionID == sessionID else { return }
                for p in self.panels {
                    if let other = p.contentView as? CaptureSelectionCanvasView, other !== canvas {
                        other.clearCursorIndicator()
                    }
                }
            }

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

            canvas.onSelectionAdjusted = { [weak self] localRect in
                guard let self, self.activeSessionID == sessionID else { return }
                let globalRect = CGRect(
                    x: screen.frame.origin.x + localRect.origin.x,
                    y: screen.frame.origin.y + localRect.origin.y,
                    width: localRect.width,
                    height: localRect.height
                ).intersection(screen.frame)
                guard globalRect.width >= 6, globalRect.height >= 6 else { return }
                self.activeSelectionScreen = screen
                self.activeSelectionGlobalRect = globalRect
                self.repositionToolbarPanel()
            }

            canvas.onAnnotationsChanged = { [weak self] updated, canUndo, canRedo in
                guard let self, self.activeSessionID == sessionID else { return }
                self.annotations = updated
                self.toolbarState.canUndo = canUndo
                self.toolbarState.canRedo = canRedo
            }

            canvas.onCancelRequested = { [weak self] in
                self?.finish(with: .cancelled, expectedSessionID: sessionID)
            }

            canvas.onQuickCopyRequested = { [weak self] in
                guard let self, self.activeSessionID == sessionID, self.activeSelectionGlobalRect.width >= 6 else { return }
                self.dispatchFinalCapture(sessionID: sessionID, kind: .copy(self.activeSelectionGlobalRect.size))
            }

            canvas.onToolAutoCleared = { [weak self] in
                guard let self, self.activeSessionID == sessionID else { return }
                if self.toolbarState.activeTool != .none {
                    self.toolbarState.activeTool = .none
                    self.repositionToolbarPanel()
                }
            }

            panel.contentView = canvas
            panel.orderFrontRegardless()
            panels.append(panel)
        }

        // Activate briefly so overlay panels reliably receive ESC / Space / ⌘Z / ⇧⌘Z / ⌘C / Return even in LSUIElement mode
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        if let targetPanel = panels.first(where: { $0.frame.contains(mouse) }) ?? panels.first {
            targetPanel.makeKeyAndOrderFront(nil)
        }
        NSCursor.crosshair.set()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.activeSessionID == sessionID else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // When user is actively typing inside an inline text annotation field, let standard text editing keys & IME pass through!
            if let canvas = self.activeCanvasView, canvas.isEditingText {
                if event.keyCode == 53 { // ESC: let active IME composition dismiss first before cancelling the text box
                    if canvas.hasActiveMarkedText {
                        return event
                    }
                    canvas.cancelInlineTextEditor()
                    return nil
                }
                if (event.keyCode == 36 || event.keyCode == 76) && mods.contains(.command) { // ⌘Return commits text
                    canvas.commitInlineTextEditorIfNeeded()
                    return nil
                }
                return event
            }

            if event.keyCode == 53 { // ESC
                if !self.isFinalizingCapture, let canvas = self.activeCanvasView, canvas.hasSelectedAnnotation {
                    canvas.clearSelectedAnnotation()
                } else if !self.isFinalizingCapture && self.toolbarState.activeTool != .none {
                    self.toolbarState.activeTool = .none
                    self.activeCanvasView?.activeAnnotationTool = .none
                    self.repositionToolbarPanel()
                } else {
                    self.finish(with: .cancelled, expectedSessionID: sessionID)
                }
                return nil
            }
            if self.isFinalizingCapture {
                return nil
            }
            if (event.keyCode == 51 || event.keyCode == 117), mods.isEmpty,
               let canvas = self.activeCanvasView { // Delete / Forward Delete
                canvas.cancelActiveInteractionsIfNeeded()
                if canvas.deleteSelectedAnnotation() {
                    return nil
                }
            }
            if [123, 124, 125, 126].contains(event.keyCode), (mods.isEmpty || mods == [.shift]),
               let canvas = self.activeCanvasView, canvas.hasSelectedAnnotation { // Arrow keys nudge selected annotation
                canvas.cancelActiveInteractionsIfNeeded()
                let step: CGFloat = mods.contains(.shift) ? 8.0 : 1.0
                let dx: CGFloat = (event.keyCode == 123) ? -step : (event.keyCode == 124 ? step : 0)
                let dy: CGFloat = (event.keyCode == 125) ? -step : (event.keyCode == 126 ? step : 0)
                canvas.nudgeSelectedAnnotation(dx: dx, dy: dy)
                return nil
            }
            if mods == [.command] && event.keyCode == 6 { // ⌘Z -> undo annotation
                self.activeCanvasView?.cancelActiveInteractionsIfNeeded()
                self.activeCanvasView?.undoAnnotation()
                return nil
            }
            if mods == [.command, .shift] && event.keyCode == 6 { // ⇧⌘Z -> redo annotation
                self.activeCanvasView?.cancelActiveInteractionsIfNeeded()
                self.activeCanvasView?.redoAnnotation()
                return nil
            }
            if mods == [.command] && event.keyCode == 8, self.activeSelectionGlobalRect.width >= 6 { // ⌘C -> copy selection
                self.activeCanvasView?.commitInlineTextEditorIfNeeded()
                self.dispatchFinalCapture(sessionID: sessionID, kind: .copy(self.activeSelectionGlobalRect.size))
                return nil
            }
            if (event.keyCode == 36 || event.keyCode == 76), self.activeSelectionGlobalRect.width >= 6 { // Return -> primary action
                self.activeCanvasView?.commitInlineTextEditorIfNeeded()
                if self.currentMode == .unifiedToolbar {
                    self.dispatchFinalCapture(sessionID: sessionID, kind: .copy(self.activeSelectionGlobalRect.size))
                } else if self.enableOCRButton {
                    self.dispatchFinalCapture(sessionID: sessionID, kind: .ocr(self.activeSelectionGlobalRect))
                } else if self.enableTranslateButton {
                    self.dispatchFinalCapture(sessionID: sessionID, kind: .translate(self.activeSelectionGlobalRect))
                } else {
                    self.dispatchFinalCapture(sessionID: sessionID, kind: .copy(self.activeSelectionGlobalRect.size))
                }
                return nil
            }
            if event.keyCode == 49 { // Space -> select entire active screen (ignored if annotations exist or already selected)
                guard self.annotations.isEmpty && self.toolbarState.activeTool == .none else { return nil }
                if let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main,
                   let panel = self.panels.first(where: { $0.frame == activeScreen.frame }),
                   let canvas = panel.contentView as? CaptureSelectionCanvasView {
                    if self.activeSelectionScreen === activeScreen,
                       self.activeSelectionGlobalRect == activeScreen.frame,
                       self.toolbarPanel != nil {
                        return nil
                    }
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
        activeCanvasView?.commitInlineTextEditorIfNeeded()
        let retiringToolbar = toolbarPanel
        let retiringToolbarHosting = toolbarHostingView
        retiringToolbar?.orderOut(nil)
        toolbarPanel = nil
        toolbarHostingView = nil
        if retiringToolbar != nil || retiringToolbarHosting != nil {
            DispatchQueue.main.async {
                _ = retiringToolbar
                _ = retiringToolbarHosting
            }
        }
        activeSelectionScreen = nil
        activeSelectionGlobalRect = .zero
        activeCanvasView = exceptCanvas
        toolbarState.activeTool = .none
        toolbarState.canUndo = false
        toolbarState.canRedo = false
        toolbarState.nextSequenceNumber = 1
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
        guard activeSessionID == sessionID, !isFinalizingCapture else { return }
        isFinalizingCapture = true
        activeCanvasView?.commitInlineTextEditorIfNeeded()
        let modeForRender: ImageRenderMode
        switch kind {
        case .ocr, .translate:
            modeForRender = .privacyRedactionsOnly
        case .pin, .copy, .save:
            modeForRender = .fullAnnotations
        }

        let logicalSize = activeSelectionGlobalRect.size
        pendingCaptureTask?.cancel()
        pendingCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let image = try await self.captureFinalImage(
                    renderMode: modeForRender,
                    logicalSize: logicalSize,
                    sessionID: sessionID
                )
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

    private func beginScrollCapture(sessionID: UUID) {
        guard activeSessionID == sessionID,
              let screen = activeSelectionScreen,
              activeSelectionGlobalRect.width >= 20,
              activeSelectionGlobalRect.height >= 20 else {
            return
        }

        let rect = activeSelectionGlobalRect
        let lang = currentLanguage
        let cb = onComplete
        onComplete = nil
        let appToRestore = previouslyActiveApp

        // Tear down frozen overlay so target window is live and scrollable
        dismiss(restorePreviousApp: false)
        if let appToRestore, !appToRestore.isTerminated {
            appToRestore.activate()
        }

        scrollCaptureController.start(
            selectionGlobalRect: rect,
            on: screen,
            language: lang
        ) { stitched in
            if let stitched {
                cb?(.scrollCaptureFinished(stitched, rect))
            } else {
                cb?(.cancelled)
            }
        }
    }

    private func presentToolbar(near globalRect: CGRect, on screen: NSScreen, sessionID: UUID) {
        toolbarPanel?.orderOut(nil)

        toolbarState.activeTool = .none
        toolbarState.canUndo = !annotations.isEmpty
        // Anchor secondary tool attribute bar away from the selection edge so opening/switching tools
        // NEVER shifts the primary toolbar row out from under the user's cursor!
        let spaceBelowSelection = globalRect.minY - screen.visibleFrame.minY
        toolbarState.secondaryBarAbovePrimary = (spaceBelowSelection < 142)

        let view = CaptureToolbarView(
            language: currentLanguage,
            enableOCR: enableOCRButton,
            enableTranslate: enableTranslateButton,
            enableScrollCapture: true,
            state: toolbarState,
            onToolSelected: { [weak self] newTool in
                guard let self, self.activeSessionID == sessionID else { return }
                self.activeCanvasView?.commitInlineTextEditorIfNeeded()
                self.activeCanvasView?.activeAnnotationTool = newTool
                // Ensure the overlay panel stays key window so clicks & text input respond on the very first tap
                self.activeCanvasView?.window?.makeKeyAndOrderFront(nil)
                self.repositionToolbarPanel()
            },
            onStyleChanged: { [weak self] in
                guard let self, self.activeSessionID == sessionID else { return }
                self.activeCanvasView?.syncActiveTextEditorStyle()
                self.activeCanvasView?.applyToolbarStyleToSelectedAnnotation()
            },
            onScrollCapture: { [weak self] in
                self?.beginScrollCapture(sessionID: sessionID)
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
            onRedo: { [weak self] in
                self?.activeCanvasView?.redoAnnotation()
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

        let retiringToolbar = toolbarPanel
        let retiringToolbarHosting = toolbarHostingView
        retiringToolbar?.orderOut(nil)
        toolbarPanel = nil
        toolbarHostingView = nil
        if retiringToolbar != nil || retiringToolbarHosting != nil {
            DispatchQueue.main.async {
                _ = retiringToolbar
                _ = retiringToolbarHosting
            }
        }

        let hosting = NSHostingView(rootView: view)
        self.toolbarHostingView = hosting

        let panel = NSPanel(
            contentRect: NSRect(x: globalRect.origin.x, y: globalRect.origin.y, width: 460, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver + 1
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = hosting
        let frame = computeToolbarFrame(for: hosting, selection: globalRect, on: screen)
        panel.setFrame(frame, display: true)
        toolbarPanel = panel
        panel.orderFrontRegardless()
    }

    private func repositionToolbarPanel() {
        guard let panel = toolbarPanel,
              let hosting = toolbarHostingView,
              let screen = activeSelectionScreen,
              activeSelectionGlobalRect.width >= 6 else {
            return
        }
        // Keep primary toolbar row anchored at its current screen edge without a 1-frame jump
        let spaceBelowSelection = activeSelectionGlobalRect.minY - screen.visibleFrame.minY
        let shouldPlaceSecondaryAbove = (spaceBelowSelection < 142)
        if toolbarState.secondaryBarAbovePrimary != shouldPlaceSecondaryAbove {
            toolbarState.secondaryBarAbovePrimary = shouldPlaceSecondaryAbove
        }
        DispatchQueue.main.async { [weak self, weak panel, weak hosting] in
            guard let self,
                  let panel,
                  let hosting,
                  self.toolbarPanel === panel,
                  self.toolbarHostingView === hosting,
                  let screen = self.activeSelectionScreen,
                  self.activeSelectionGlobalRect.width >= 6,
                  self.activeSelectionGlobalRect.height >= 6 else {
                return
            }
            let frame = self.computeToolbarFrame(for: hosting, selection: self.activeSelectionGlobalRect, on: screen)
            if abs(panel.frame.origin.x - frame.origin.x) > 0.5
                || abs(panel.frame.origin.y - frame.origin.y) > 0.5
                || abs(panel.frame.width - frame.width) > 0.5
                || abs(panel.frame.height - frame.height) > 0.5 {
                panel.setFrame(frame, display: true, animate: false)
            }
        }
    }

    private func computeToolbarFrame(
        for hosting: NSHostingView<CaptureToolbarView>,
        selection globalRect: CGRect,
        on screen: NSScreen
    ) -> NSRect {
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let safeW = (fitted.width.isFinite && fitted.width > 0) ? fitted.width : 640
        let safeH = (fitted.height.isFinite && fitted.height > 0) ? fitted.height : 84
        let toolbarWidth = max(360, ceil(safeW))
        let toolbarHeight = max(72, ceil(safeH))

        let visible = screen.visibleFrame
        let margin: CGFloat = 4
        let minX = visible.minX + margin
        let maxX = max(minX, visible.maxX - toolbarWidth - margin)
        let minY = visible.minY + margin
        let maxY = max(minY, visible.maxY - toolbarHeight - margin)

        let desiredX = globalRect.maxX - toolbarWidth
        let clampedX = min(max(desiredX, minX), maxX)

        // When secondary bar expands below primary (`!secondaryBarAbovePrimary`), pin TOP edge under selection;
        // when secondary bar expands above primary (`secondaryBarAbovePrimary`), pin BOTTOM edge above selection
        // (or inset near bottom edge) so the primary row stays completely stationary during tool switches!
        let desiredY: CGFloat
        if !toolbarState.secondaryBarAbovePrimary {
            desiredY = globalRect.minY - toolbarHeight - 4
        } else {
            let aboveY = globalRect.maxY + 4
            if aboveY <= maxY {
                desiredY = aboveY
            } else {
                desiredY = max(minY, globalRect.minY + 10)
            }
        }
        let clampedY = min(max(desiredY, minY), maxY)
        return NSRect(x: clampedX, y: clampedY, width: toolbarWidth, height: toolbarHeight)
    }

    private enum ImageRenderMode: Sendable {
        case privacyRedactionsOnly
        case fullAnnotations
    }

    private func captureFinalImage(
        renderMode: ImageRenderMode,
        logicalSize: CGSize,
        sessionID: UUID
    ) async throws -> CGImage? {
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
        return try await Task.detached(priority: .userInitiated) {
            switch renderMode {
            case .privacyRedactionsOnly:
                return try AnnotationRenderer.renderPrivacyRedactedOnly(baseImage: cropped, annotations: currentAnnotations)
            case .fullAnnotations:
                return try AnnotationRenderer.renderComposite(
                    baseImage: cropped,
                    annotations: currentAnnotations,
                    logicalSelectionSize: logicalSize
                )
            }
        }.value
    }

    private func finish(with action: CaptureFinalAction, expectedSessionID: UUID) {
        guard activeSessionID == expectedSessionID else { return }
        let cb = onComplete
        onComplete = nil
        let shouldRestoreApp: Bool
        switch action {
        case .cancelled, .copyImage, .ocr, .pin, .scrollCaptureFinished:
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

// MARK: - Selection & Rich Annotation Canvas

private enum SelectionResizeHandle {
    case move
    case topLeft, top, topRight
    case left, right
    case bottomLeft, bottom, bottomRight
}

private enum ActiveAnnotationDrag {
    case move(id: UUID, initialElement: AnnotationElement, initialCanvasPoint: CGPoint, initialAnnotations: [AnnotationElement], didMoveBeyondThreshold: Bool)
    case resize(id: UUID, handle: AnnotationHandle, initialElement: AnnotationElement, initialTextSize: CGSize?, initialAnnotations: [AnnotationElement])
}

private final class CaptureSelectionCanvasView: NSView, NSTextFieldDelegate {
    private let screen: NSScreen
    private let frozenImage: CGImage?
    private let hintText: String
    private let textPlaceholder: String
    private let toolbarState: CaptureToolbarState
    private let snapDetector: WindowElementSnapDetector?
    private let autoSnapEnabled: Bool
    private let snapHoverSeconds: TimeInterval

    private let frozenLayer = CALayer()
    private let dimLayer = CAShapeLayer()
    private let overlayDrawingView: SelectionAndAnnotationLayerView
    private let loupeView: CaptureLoupeView?

    private var dragStart: CGPoint?
    private var pendingSnapOnMouseDown: CGRect?
    private var activeResizeHandle: SelectionResizeHandle?
    private var resizeInitialRect: CGRect?
    private var resizeInitialAnnotations: [AnnotationElement] = []

    private var snapHoverTask: Task<Void, Never>?
    private var lastSnapAnchorPoint: CGPoint = .zero
    private var snappedLocalRect: CGRect? {
        didSet {
            overlayDrawingView.snappedRect = snappedLocalRect
            overlayDrawingView.needsDisplay = true
        }
    }

    private var selectionRect: CGRect? {
        didSet {
            updateDimMask()
            overlayDrawingView.selectionRect = selectionRect
            refreshMosaicPreviewImageIfNeeded()
            overlayDrawingView.needsDisplay = true
        }
    }

    /// Computes cropped frozen image ONLY when a pixelate/blur mosaic annotation actually needs it,
    /// eliminating expensive per-frame CGImage crops during selection dragging for 120Hz responsiveness.
    private func refreshMosaicPreviewImageIfNeeded() {
        let needsMosaicBackdrop = annotations.contains(where: { $0.tool == .mosaic && $0.mosaicStyle != .solidPrivacy })
            || (inProgressAnnotation?.tool == .mosaic && inProgressAnnotation?.mosaicStyle != .solidPrivacy)
            || activeAnnotationTool == .mosaic
        if needsMosaicBackdrop {
            overlayDrawingView.selectionCroppedImage = croppedSelectionPreviewImage()
        } else {
            overlayDrawingView.selectionCroppedImage = nil
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    var activeAnnotationTool: AnnotationTool = .none {
        didSet {
            loupeView?.isHidden = (activeAnnotationTool != .none)
            if activeAnnotationTool != .text {
                commitInlineTextEditorIfNeeded()
            }
            if activeAnnotationTool == .mosaic {
                refreshMosaicPreviewImageIfNeeded()
                overlayDrawingView.needsDisplay = true
            }
            if activeAnnotationTool != .none,
               let selID = selectedAnnotationID,
               let elem = annotations.first(where: { $0.id == selID }),
               elem.tool != activeAnnotationTool {
                // Switching to a different drawing tool clears the previous incompatible selection
                selectedAnnotationID = nil
            }
            updateCursorForTool()
        }
    }
    private var annotations: [AnnotationElement] = []
    private var undoHistory: [[AnnotationElement]] = []
    private var redoHistory: [[AnnotationElement]] = []
    private let maxHistoryDepth = 80
    private var inProgressAnnotation: AnnotationElement?
    private var selectedAnnotationID: UUID? {
        didSet {
            overlayDrawingView.selectedAnnotationID = selectedAnnotationID
            overlayDrawingView.needsDisplay = true
        }
    }
    private var activeAnnotationDrag: ActiveAnnotationDrag?
    private var isSyncingToolbarFromSelection = false

    // Inline text annotation editor (supports both new text and double-click re-editing existing text)
    private var activeTextField: NSTextField?
    private var activeTextNormalizedOrigin: CGPoint = .zero
    private var editingExistingTextID: UUID?
    private var isTornDown = false
    var isEditingText: Bool { activeTextField != nil }
    var hasSelectedAnnotation: Bool {
        guard let id = selectedAnnotationID else { return false }
        return annotations.contains(where: { $0.id == id })
    }

    var onCursorMovedOnScreen: (() -> Void)?
    var onNewSelectionStarted: (() -> Void)?
    var onSelectionFinished: ((CGRect) -> Void)?
    var onSelectionAdjusted: ((CGRect) -> Void)?
    var onAnnotationsChanged: (([AnnotationElement], Bool, Bool) -> Void)?
    var onCancelRequested: (() -> Void)?
    var onQuickCopyRequested: (() -> Void)?
    var onToolAutoCleared: (() -> Void)?

    init(
        frame: NSRect,
        screen: NSScreen,
        frozenImage: CGImage?,
        hintText: String,
        modeBadgeText: String,
        snapPromptText: String,
        textPlaceholder: String,
        toolbarState: CaptureToolbarState,
        snapDetector: WindowElementSnapDetector?,
        autoSnapEnabled: Bool,
        snapHoverSeconds: TimeInterval,
        initialCursorPoint: CGPoint?
    ) {
        self.screen = screen
        self.frozenImage = frozenImage
        self.hintText = hintText
        self.textPlaceholder = textPlaceholder
        self.toolbarState = toolbarState
        self.snapDetector = snapDetector
        self.autoSnapEnabled = autoSnapEnabled
        self.snapHoverSeconds = snapHoverSeconds
        self.overlayDrawingView = SelectionAndAnnotationLayerView(
            frame: NSRect(origin: .zero, size: frame.size),
            hintText: hintText,
            modeBadgeText: modeBadgeText,
            snapPromptText: snapPromptText,
            hasLoupe: frozenImage != nil
        )
        self.overlayDrawingView.cursorPoint = initialCursorPoint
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

        if let initPt = initialCursorPoint, autoSnapEnabled {
            applyInstantWindowSnap(atLocalPoint: initPt)
            scheduleSnapProbe(atLocalPoint: initPt)
        }
    }

    /// Critical for instant responsiveness: ensures the very first click after clicking any toolbar button
    /// is delivered straight to `mouseDown` instead of being swallowed to activate the overlay window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func croppedSelectionPreviewImage() -> CGImage? {
        guard let frozenImage, let sel = selectionRect, sel.width >= 4, sel.height >= 4 else {
            return nil
        }
        let scaleX = CGFloat(frozenImage.width) / max(1.0, bounds.width)
        let scaleY = CGFloat(frozenImage.height) / max(1.0, bounds.height)
        // CGImage.cropping uses top-left origin
        let cropRect = CGRect(
            x: sel.minX * scaleX,
            y: (bounds.height - sel.maxY) * scaleY,
            width: sel.width * scaleX,
            height: sel.height * scaleY
        ).intersection(CGRect(x: 0, y: 0, width: frozenImage.width, height: frozenImage.height))
        guard !cropRect.isNull, cropRect.width >= 2, cropRect.height >= 2 else { return nil }
        return frozenImage.cropping(to: cropRect)
    }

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

    func cancelSnapHoverTimer() {
        snapHoverTask?.cancel()
        snapHoverTask = nil
    }

    func prepareForTeardown() {
        isTornDown = true
        cancelSnapHoverTimer()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
            trackingAreaRef = nil
        }
        if let tf = activeTextField {
            tf.delegate = nil
            tf.removeFromSuperview()
            activeTextField = nil
        }
        onCursorMovedOnScreen = nil
        onNewSelectionStarted = nil
        onSelectionFinished = nil
        onSelectionAdjusted = nil
        onAnnotationsChanged = nil
        onCancelRequested = nil
        onQuickCopyRequested = nil
        onToolAutoCleared = nil
    }

    func clearCursorIndicator() {
        cancelSnapHoverTimer()
        loupeView?.isHidden = true
        snappedLocalRect = nil
        overlayDrawingView.snappedTitle = ""
        if overlayDrawingView.cursorPoint != nil {
            overlayDrawingView.cursorPoint = nil
            overlayDrawingView.needsDisplay = true
        }
    }

    func clearSelectionAndAnnotations() {
        cancelSnapHoverTimer()
        cancelInlineTextEditor()
        dragStart = nil
        pendingSnapOnMouseDown = nil
        activeResizeHandle = nil
        resizeInitialRect = nil
        resizeInitialAnnotations.removeAll()
        activeAnnotationDrag = nil
        selectedAnnotationID = nil
        inProgressAnnotation = nil
        annotations.removeAll()
        undoHistory.removeAll()
        redoHistory.removeAll()
        activeAnnotationTool = .none
        overlayDrawingView.annotations = []
        overlayDrawingView.inProgressAnnotation = nil
        overlayDrawingView.selectedAnnotationID = nil
        overlayDrawingView.cursorPoint = nil
        snappedLocalRect = nil
        overlayDrawingView.snappedTitle = ""
        selectionRect = nil
    }

    func setProgrammaticSelection(_ rect: CGRect) {
        cancelSnapHoverTimer()
        cancelInlineTextEditor()
        annotations.removeAll()
        undoHistory.removeAll()
        redoHistory.removeAll()
        activeAnnotationDrag = nil
        selectedAnnotationID = nil
        inProgressAnnotation = nil
        activeAnnotationTool = .none
        overlayDrawingView.annotations = []
        overlayDrawingView.inProgressAnnotation = nil
        overlayDrawingView.selectedAnnotationID = nil
        overlayDrawingView.cursorPoint = nil
        snappedLocalRect = nil
        overlayDrawingView.snappedTitle = ""
        loupeView?.isHidden = true
        selectionRect = rect
    }

    func clearSelectedAnnotation() {
        selectedAnnotationID = nil
    }

    @discardableResult
    func deleteSelectedAnnotation() -> Bool {
        guard let selID = selectedAnnotationID,
              let idx = annotations.firstIndex(where: { $0.id == selID }) else {
            return false
        }
        pushUndoSnapshot(annotations)
        annotations.remove(at: idx)
        selectedAnnotationID = nil
        notifyAnnotationsMutated()
        return true
    }

    func nudgeSelectedAnnotation(dx: CGFloat, dy: CGFloat) {
        guard let sel = selectionRect,
              let selID = selectedAnnotationID,
              let idx = annotations.firstIndex(where: { $0.id == selID }) else {
            return
        }
        let moved = AnnotationGeometry.translated(annotations[idx], delta: CGPoint(x: dx, y: dy), in: sel)
        guard moved != annotations[idx] else { return }
        pushUndoSnapshot(annotations)
        annotations[idx] = moved
        notifyAnnotationsMutated()
    }

    var hasActiveMarkedText: Bool {
        guard let editor = activeTextField?.currentEditor() as? NSTextView else { return false }
        return editor.hasMarkedText()
    }

    func cancelActiveInteractionsIfNeeded() {
        if let drag = activeAnnotationDrag {
            switch drag {
            case .move(_, _, _, let initialAnnotations, _),
                 .resize(_, _, _, _, let initialAnnotations):
                annotations = initialAnnotations
                overlayDrawingView.annotations = annotations
                overlayDrawingView.needsDisplay = true
            }
            activeAnnotationDrag = nil
        }
        if inProgressAnnotation != nil {
            inProgressAnnotation = nil
            overlayDrawingView.inProgressAnnotation = nil
            overlayDrawingView.needsDisplay = true
        }
        if activeResizeHandle != nil {
            if let initial = resizeInitialRect {
                selectionRect = initial
                if !resizeInitialAnnotations.isEmpty {
                    annotations = resizeInitialAnnotations
                    overlayDrawingView.annotations = annotations
                }
            }
            activeResizeHandle = nil
            resizeInitialRect = nil
            resizeInitialAnnotations.removeAll()
            dragStart = nil
        }
    }

    func applyToolbarStyleToSelectedAnnotation() {
        guard !isSyncingToolbarFromSelection,
              !isEditingText,
              let selID = selectedAnnotationID,
              let idx = annotations.firstIndex(where: { $0.id == selID }) else {
            return
        }
        var updated = annotations[idx]
        switch updated.tool {
        case .none:
            return
        case .rectangle, .ellipse, .arrow, .line, .pen, .highlighter:
            updated.strokeHex = toolbarState.strokeHex
            updated.lineWidth = toolbarState.lineWidth
        case .number:
            updated.strokeHex = toolbarState.strokeHex
        case .text:
            updated.strokeHex = toolbarState.strokeHex
            updated.fontFamily = toolbarState.fontFamily
            updated.fontSize = toolbarState.fontSize
            updated.isUnderlined = toolbarState.isUnderlined
        case .emoji:
            updated.text = toolbarState.selectedEmoji
            updated.fontSize = toolbarState.emojiSize
        case .mosaic:
            updated.mosaicStyle = toolbarState.mosaicStyle
            updated.mosaicBlockSize = toolbarState.mosaicBlockSize
        }
        guard updated != annotations[idx] else { return }
        pushUndoSnapshot(annotations)
        annotations[idx] = updated
        notifyAnnotationsMutated()
    }

    private func syncToolbarState(from element: AnnotationElement) {
        isSyncingToolbarFromSelection = true
        defer { isSyncingToolbarFromSelection = false }
        switch element.tool {
        case .none:
            break
        case .rectangle, .ellipse, .arrow, .line, .pen, .highlighter:
            toolbarState.strokeHex = element.strokeHex
            toolbarState.lineWidth = element.lineWidth
        case .number:
            toolbarState.strokeHex = element.strokeHex
        case .text:
            toolbarState.strokeHex = element.strokeHex
            toolbarState.fontFamily = element.fontFamily
            toolbarState.fontSize = element.fontSize
            toolbarState.isUnderlined = element.isUnderlined
        case .emoji:
            toolbarState.selectedEmoji = element.text
            toolbarState.emojiSize = element.fontSize
        case .mosaic:
            toolbarState.mosaicStyle = element.mosaicStyle
            toolbarState.mosaicBlockSize = element.mosaicBlockSize
        }
    }

    func undoAnnotation() {
        if isEditingText {
            cancelInlineTextEditor()
            return
        }
        guard let prev = undoHistory.popLast() else { return }
        redoHistory.append(annotations)
        annotations = prev
        if let selID = selectedAnnotationID, let elem = annotations.first(where: { $0.id == selID }) {
            syncToolbarState(from: elem)
        } else {
            selectedAnnotationID = nil
        }
        notifyAnnotationsMutated()
    }

    func redoAnnotation() {
        if isEditingText {
            cancelInlineTextEditor()
            return
        }
        guard let restored = redoHistory.popLast() else { return }
        undoHistory.append(annotations)
        annotations = restored
        if let selID = selectedAnnotationID, let elem = annotations.first(where: { $0.id == selID }) {
            syncToolbarState(from: elem)
        } else {
            selectedAnnotationID = nil
        }
        notifyAnnotationsMutated()
    }

    private func pushUndoSnapshot(_ snapshot: [AnnotationElement]) {
        undoHistory.append(snapshot)
        if undoHistory.count > maxHistoryDepth {
            undoHistory.removeFirst(undoHistory.count - maxHistoryDepth)
        }
        redoHistory.removeAll()
    }

    private func notifyAnnotationsMutated() {
        recomputeSequenceCounter()
        refreshMosaicPreviewImageIfNeeded()
        overlayDrawingView.annotations = annotations
        overlayDrawingView.selectedAnnotationID = selectedAnnotationID
        overlayDrawingView.needsDisplay = true
        onAnnotationsChanged?(annotations, !undoHistory.isEmpty, !redoHistory.isEmpty)
    }

    private func recomputeSequenceCounter() {
        let maxNum = annotations.filter { $0.tool == .number }.map(\.sequenceNumber).max() ?? 0
        toolbarState.nextSequenceNumber = maxNum + 1
    }

    private func updateCursorForTool() {
        switch activeAnnotationTool {
        case .none:
            NSCursor.crosshair.set()
        case .text:
            NSCursor.iBeam.set()
        case .emoji, .number:
            NSCursor.pointingHand.set()
        default:
            NSCursor.crosshair.set()
        }
    }

    // MARK: - Auto-Snap Hover Probing (0ms instant window highlight like WeChat + optional fine AX dwell)

    private func applyInstantWindowSnap(atLocalPoint localPt: CGPoint) {
        guard autoSnapEnabled, selectionRect == nil, dragStart == nil, let detector = snapDetector else {
            return
        }
        let screenFrame = screen.frame
        let globalPt = CGPoint(x: screenFrame.origin.x + localPt.x, y: screenFrame.origin.y + localPt.y)
        if let winTarget = detector.bestWindowMatch(at: globalPt, onScreenFrame: screenFrame) {
            let localSnap = CGRect(
                x: winTarget.rectInAppKit.origin.x - screenFrame.origin.x,
                y: winTarget.rectInAppKit.origin.y - screenFrame.origin.y,
                width: winTarget.rectInAppKit.width,
                height: winTarget.rectInAppKit.height
            ).intersection(self.bounds)
            if !localSnap.isNull, localSnap.width >= 20, localSnap.height >= 20 {
                if snappedLocalRect != localSnap || overlayDrawingView.snappedTitle != winTarget.title {
                    overlayDrawingView.snappedTitle = winTarget.title
                    snappedLocalRect = localSnap
                }
                return
            }
        }
        if snappedLocalRect != nil {
            overlayDrawingView.snappedTitle = ""
            snappedLocalRect = nil
        }
    }

    private func scheduleSnapProbe(atLocalPoint localPt: CGPoint) {
        guard autoSnapEnabled, selectionRect == nil, dragStart == nil, let detector = snapDetector else {
            return
        }
        let movedFromAnchor = hypot(localPt.x - lastSnapAnchorPoint.x, localPt.y - lastSnapAnchorPoint.y)
        if movedFromAnchor < 6, snapHoverTask != nil {
            return
        }
        lastSnapAnchorPoint = localPt
        snapHoverTask?.cancel()

        let delayMs = max(80, Int((snapHoverSeconds * 1000.0).rounded()))
        let screenFrame = screen.frame
        let globalPt = CGPoint(x: screenFrame.origin.x + localPt.x, y: screenFrame.origin.y + localPt.y)

        snapHoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.selectionRect == nil, self.dragStart == nil else { return }

            let target = await detector.detectTarget(at: globalPt, onScreenFrame: screenFrame)
            guard !Task.isCancelled, self.selectionRect == nil, self.dragStart == nil else { return }

            if let target {
                let localSnap = CGRect(
                    x: target.rectInAppKit.origin.x - screenFrame.origin.x,
                    y: target.rectInAppKit.origin.y - screenFrame.origin.y,
                    width: target.rectInAppKit.width,
                    height: target.rectInAppKit.height
                ).intersection(self.bounds)
                if !localSnap.isNull, localSnap.width >= 20, localSnap.height >= 20 {
                    self.overlayDrawingView.snappedTitle = target.title
                    self.snappedLocalRect = localSnap
                }
            }
        }
    }

    // MARK: - WeChat-Style Live Inline Text Annotation Editor (Multi-line, Auto-sizing, Full IME Support)

    private func beginInlineTextEditor(at localPoint: CGPoint, inside selection: CGRect, editingExisting existing: AnnotationElement? = nil) {
        commitInlineTextEditorIfNeeded()

        if let existing {
            editingExistingTextID = existing.id
            syncToolbarState(from: existing)
            overlayDrawingView.hiddenAnnotationID = existing.id
            overlayDrawingView.needsDisplay = true
        } else {
            editingExistingTextID = nil
            selectedAnnotationID = nil
        }

        let norm = existing?.startNormalized ?? normalizedPoint(localPoint, inside: selection)
        activeTextNormalizedOrigin = norm
        let anchorPt = AnnotationGeometry.canvasPoint(fromNormalized: norm, in: selection)

        let fontFamily = existing?.fontFamily ?? toolbarState.fontFamily
        let fontSize = existing?.fontSize ?? toolbarState.fontSize
        let lineH = AnnotationRenderer.singleLineHeight(family: fontFamily, size: fontSize)
        let fieldHeight = max(32, ceil(lineH) + 12)
        let maxAvailW = max(120, selection.maxX - anchorPt.x - 6)
        let initialWidth = min(max(160, min(260, maxAvailW)), max(120, selection.width - 12))
        let desiredX = (existing != nil) ? (anchorPt.x - 4.0) : anchorPt.x
        let desiredTopY = (existing != nil) ? (anchorPt.y + lineH + 4.0) : (anchorPt.y + lineH * 0.65 + 4.0)
        let clampedX = min(max(selection.minX + 4, desiredX), max(selection.minX + 4, selection.maxX - initialWidth - 4))
        let clampedY = min(max(selection.minY + 4, desiredTopY - fieldHeight), max(selection.minY + 4, selection.maxY - fieldHeight - 4))

        let tf = NSTextField(frame: NSRect(x: clampedX, y: clampedY, width: initialWidth, height: fieldHeight))
        tf.isEditable = true
        tf.isSelectable = true
        tf.isBordered = false
        tf.drawsBackground = true
        tf.focusRingType = .none
        tf.usesSingleLineMode = false
        tf.lineBreakMode = .byWordWrapping
        tf.cell?.wraps = true
        tf.cell?.isScrollable = false
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 6
        tf.layer?.borderWidth = 1.6
        tf.layer?.borderColor = NSColor.controlAccentColor.cgColor
        tf.delegate = self
        tf.placeholderString = textPlaceholder
        if let existing {
            tf.stringValue = existing.text
        }
        addSubview(tf)
        activeTextField = tf
        syncActiveTextEditorStyle()
        resizeActiveTextFieldToFitContent()

        // Activate app & make overlay panel key window so Chinese/English IME and live caret work immediately!
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(tf)
        if let editor = tf.currentEditor() as? NSTextView {
            editor.insertionPointColor = AnnotationRenderer.color(fromHex: toolbarState.strokeHex)
            let endPos = (tf.stringValue as NSString).length
            editor.selectedRange = NSRange(location: endPos, length: 0)
        }
    }

    func syncActiveTextEditorStyle() {
        guard let tf = activeTextField else { return }
        let font = AnnotationRenderer.resolveFont(family: toolbarState.fontFamily, size: toolbarState.fontSize, weight: .semibold)
        let color = AnnotationRenderer.color(fromHex: toolbarState.strokeHex)
        let isLightInk = (toolbarState.strokeHex.uppercased() == "#FFFFFF" || toolbarState.strokeHex.uppercased() == "#FFCC00")
        tf.backgroundColor = isLightInk
            ? NSColor.black.withAlphaComponent(0.58)
            : NSColor.white.withAlphaComponent(0.86)
        tf.font = font
        tf.textColor = color
        tf.placeholderAttributedString = NSAttributedString(
            string: textPlaceholder,
            attributes: [
                .font: font,
                .foregroundColor: isLightInk
                    ? NSColor.white.withAlphaComponent(0.55)
                    : NSColor.black.withAlphaComponent(0.38)
            ]
        )
        if let editor = tf.currentEditor() as? NSTextView {
            editor.insertionPointColor = color
            editor.typingAttributes = [
                .font: font,
                .foregroundColor: color
            ]
        }
        resizeActiveTextFieldToFitContent()
    }

    private func resizeActiveTextFieldToFitContent() {
        guard let tf = activeTextField, let sel = selectionRect else { return }
        let font = AnnotationRenderer.resolveFont(family: toolbarState.fontFamily, size: toolbarState.fontSize, weight: .semibold)
        let measureStr = tf.stringValue.isEmpty ? textPlaceholder : tf.stringValue
        let maxAllowedW = max(140, sel.maxX - tf.frame.minX - 6)
        let lines = measureStr.components(separatedBy: .newlines)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var widestLine: CGFloat = 140
        for line in lines {
            let w = (line as NSString).size(withAttributes: attrs).width + 24
            widestLine = max(widestLine, w)
        }
        let targetW = min(maxAllowedW, max(150, ceil(widestLine)))
        let bounding = (measureStr as NSString).boundingRect(
            with: NSSize(width: targetW - 10, height: max(200, sel.height)),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let singleLineH = max(36, toolbarState.fontSize * 1.45 + 10)
        let maxAllowedH = max(singleLineH, sel.height - 12)
        let targetH = min(maxAllowedH, max(singleLineH, ceil(bounding.height) + 14))

        var f = tf.frame
        let topY = f.maxY
        f.size.width = targetW
        f.size.height = targetH
        // Grow downward as additional lines are typed, clamping inside selection bounds
        f.origin.y = max(sel.minY + 4, min(sel.maxY - targetH - 4, topY - targetH))
        f.origin.x = min(max(sel.minX + 4, f.origin.x), max(sel.minX + 4, sel.maxX - targetW - 4))
        tf.frame = f
    }

    func controlTextDidChange(_ obj: Notification) {
        resizeActiveTextFieldToFitContent()
    }

    private func extractVisuallyWrappedText(from tf: NSTextField, fallback: String) -> String {
        guard let editor = tf.currentEditor() as? NSTextView,
              let layoutManager = editor.layoutManager,
              let textContainer = editor.textContainer else {
            return fallback
        }
        let fullStr = editor.string as NSString
        guard fullStr.length > 0 else { return fallback }
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(for: textContainer)
        guard glyphRange.length > 0 else { return fallback }

        var visualLines: [String] = []
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, lineGlyphRange, _ in
            let charRange = layoutManager.characterRange(forGlyphRange: lineGlyphRange, actualGlyphRange: nil)
            guard charRange.location != NSNotFound, charRange.location + charRange.length <= fullStr.length else { return }
            var piece = fullStr.substring(with: charRange)
            if piece.hasSuffix("\r\n") {
                piece.removeLast(2)
            } else if piece.hasSuffix("\n") || piece.hasSuffix("\r") {
                piece.removeLast()
            }
            visualLines.append(piece)
        }
        let joined = visualLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? fallback : joined
    }

    func commitInlineTextEditorIfNeeded() {
        guard let tf = activeTextField else { return }
        let rawTrimmed = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = rawTrimmed.isEmpty ? "" : extractVisuallyWrappedText(from: tf, fallback: rawTrimmed)
        let fieldFrame = tf.frame
        let existingID = editingExistingTextID
        editingExistingTextID = nil
        overlayDrawingView.hiddenAnnotationID = nil
        tf.delegate = nil
        tf.abortEditing()
        if tf.window?.firstResponder === tf.currentEditor() || tf.window?.firstResponder === tf {
            tf.window?.makeFirstResponder(nil)
        }
        tf.removeFromSuperview()
        activeTextField = nil

        guard let sel = selectionRect else {
            overlayDrawingView.needsDisplay = true
            return
        }

        if let existingID, let idx = annotations.firstIndex(where: { $0.id == existingID }) {
            if raw.isEmpty {
                pushUndoSnapshot(annotations)
                annotations.remove(at: idx)
                selectedAnnotationID = nil
                notifyAnnotationsMutated()
            } else {
                var updated = annotations[idx]
                updated.text = raw
                updated.strokeHex = toolbarState.strokeHex
                updated.fontFamily = toolbarState.fontFamily
                updated.fontSize = toolbarState.fontSize
                updated.isUnderlined = toolbarState.isUnderlined
                if updated.fontSize != annotations[idx].fontSize {
                    let oldLH = AnnotationRenderer.singleLineHeight(family: annotations[idx].fontFamily, size: annotations[idx].fontSize)
                    let newLH = AnnotationRenderer.singleLineHeight(family: updated.fontFamily, size: updated.fontSize)
                    let oldPt = AnnotationGeometry.canvasPoint(fromNormalized: annotations[idx].startNormalized, in: sel)
                    let shifted = normalizedPoint(CGPoint(x: oldPt.x, y: oldPt.y + oldLH - newLH), inside: sel)
                    updated.startNormalized = shifted
                    updated.endNormalized = shifted
                }
                if updated != annotations[idx] {
                    pushUndoSnapshot(annotations)
                    annotations[idx] = updated
                    selectedAnnotationID = updated.id
                    notifyAnnotationsMutated()
                } else {
                    overlayDrawingView.needsDisplay = true
                }
            }
            return
        }

        guard !raw.isEmpty else {
            overlayDrawingView.needsDisplay = true
            return
        }
        // Derive line-0 bottom uniformly from the field's top edge so single-line & multi-line never jump on commit
        let lineH = AnnotationRenderer.singleLineHeight(family: toolbarState.fontFamily, size: toolbarState.fontSize)
        let originPt = CGPoint(x: fieldFrame.minX + 4.0, y: fieldFrame.maxY - 4.0 - lineH)
        let normOrigin = normalizedPoint(originPt, inside: sel)
        let element = AnnotationElement(
            tool: .text,
            startNormalized: normOrigin,
            endNormalized: normOrigin,
            strokeHex: toolbarState.strokeHex,
            lineWidth: toolbarState.lineWidth,
            text: raw,
            fontFamily: toolbarState.fontFamily,
            fontSize: toolbarState.fontSize,
            isUnderlined: toolbarState.isUnderlined
        )
        appendCommittedAnnotation(element, selectAfterCommit: true)
    }

    func cancelInlineTextEditor() {
        guard let tf = activeTextField else { return }
        editingExistingTextID = nil
        overlayDrawingView.hiddenAnnotationID = nil
        tf.delegate = nil
        tf.abortEditing()
        if tf.window?.firstResponder === tf.currentEditor() || tf.window?.firstResponder === tf {
            tf.window?.makeFirstResponder(nil)
        }
        tf.removeFromSuperview()
        activeTextField = nil
        overlayDrawingView.needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let mods = NSApp.currentEvent?.modifierFlags.intersection([.shift, .option, .command]) ?? []
            if mods.contains(.shift) || mods.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                resizeActiveTextFieldToFitContent()
                return true
            }
            commitInlineTextEditorIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineTextEditor()
            return true
        }
        return false
    }

    private func appendCommittedAnnotation(_ element: AnnotationElement, selectAfterCommit: Bool = true) {
        pushUndoSnapshot(annotations)
        annotations.append(element)
        if selectAfterCommit {
            selectedAnnotationID = element.id
        }
        notifyAnnotationsMutated()
    }

    // MARK: - Interactive Annotation Hit-Testing Helpers

    private func measuredTextBounds(for item: AnnotationElement) -> CGSize? {
        guard item.tool == .text else { return nil }
        return AnnotationRenderer.measureTextSize(for: item, pixelScale: 1.0)
    }

    private func selectedAnnotationElement() -> AnnotationElement? {
        guard let id = selectedAnnotationID else { return nil }
        return annotations.first(where: { $0.id == id })
    }

    /// Finds the topmost annotation whose body contains `pt`, optionally restricted to a filter predicate.
    private func hitTestAnnotationBody(
        at pt: CGPoint,
        in selection: CGRect,
        where predicate: (AnnotationElement) -> Bool = { _ in true }
    ) -> AnnotationElement? {
        for item in annotations.reversed() where predicate(item) {
            if AnnotationGeometry.hitTestBody(
                at: pt,
                for: item,
                in: selection,
                measuredTextBounds: measuredTextBounds(for: item)
            ) {
                return item
            }
        }
        return nil
    }

    /// Determines whether an annotation is eligible for direct click-to-move/select under the current tool.
    private func interactiveAnnotationHit(at pt: CGPoint, in selection: CGRect) -> AnnotationElement? {
        if activeAnnotationTool == .none {
            return hitTestAnnotationBody(at: pt, in: selection)
        }
        // In pen / highlighter drawing mode, avoid intercepting strokes on body clicks (handles still resize selected stroke)
        if activeAnnotationTool == .pen || activeAnnotationTool == .highlighter {
            return nil
        }
        // For stamp/text tools, clicking any existing item of the same kind (or the currently selected item) selects & moves it
        if activeAnnotationTool == .emoji || activeAnnotationTool == .number || activeAnnotationTool == .text {
            return hitTestAnnotationBody(at: pt, in: selection) { item in
                item.tool == activeAnnotationTool || item.id == selectedAnnotationID
            }
        }
        // For shape/arrow/line/mosaic tools, clicking the currently selected element lets user immediately reposition it;
        // clicking elsewhere draws a fresh annotation without interruption
        if let selID = selectedAnnotationID {
            return hitTestAnnotationBody(at: pt, in: selection) { $0.id == selID }
        }
        return nil
    }

    private func updateCursorForAnnotationHandle(_ handle: AnnotationHandle) {
        switch handle {
        case .left, .right:
            NSCursor.resizeLeftRight.set()
        case .top, .bottom:
            NSCursor.resizeUpDown.set()
        case .startPoint, .endPoint, .topLeft, .topRight, .bottomLeft, .bottomRight:
            NSCursor.crosshair.set()
        }
    }

    // MARK: - Mouse Handling

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseExited(with event: NSEvent) {
        guard !isTornDown else { return }
        cancelSnapHoverTimer()
        loupeView?.isHidden = true
        snappedLocalRect = nil
        overlayDrawingView.snappedTitle = ""
        overlayDrawingView.cursorPoint = nil
        overlayDrawingView.needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        guard !isTornDown else { return }
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        onCursorMovedOnScreen?()
        overlayDrawingView.cursorPoint = pt

        guard let sel = selectionRect else {
            NSCursor.crosshair.set()
            overlayDrawingView.needsDisplay = true
            updateLoupe(at: pt)
            applyInstantWindowSnap(atLocalPoint: pt)
            scheduleSnapProbe(atLocalPoint: pt)
            return
        }

        // 1. Selected annotation handle takes highest priority across all tools
        if let selectedElem = selectedAnnotationElement(),
           let annHandle = AnnotationGeometry.hitTestHandle(
            at: pt,
            for: selectedElem,
            in: sel,
            measuredTextBounds: measuredTextBounds(for: selectedElem)
           ) {
            updateCursorForAnnotationHandle(annHandle)
            return
        }

        // 2. Outer selection border resize takes priority when cursor is strictly outside the selection frame
        let allowSelectionMove = (activeAnnotationTool == .none && annotations.isEmpty)
        if !sel.contains(pt),
           let outerSelHandle = hitTestHandle(at: pt, in: sel, includeInteriorMove: false, outerBorderOnly: true) {
            updateResizeCursor(for: outerSelHandle)
            return
        }

        // 3. Interactive annotation body hover -> openHand (ready to drag-move)
        if interactiveAnnotationHit(at: pt, in: sel) != nil {
            NSCursor.openHand.set()
            return
        }

        // 4. Selection frame border/corner handles (always resizable even after adding annotations!)
        let selHandle = hitTestHandle(at: pt, in: sel, includeInteriorMove: allowSelectionMove, outerBorderOnly: activeAnnotationTool != .none)
        if let selHandle {
            updateResizeCursor(for: selHandle)
            return
        }

        if activeAnnotationTool == .none {
            NSCursor.arrow.set()
        } else {
            updateCursorForTool()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !isTornDown else { return }
        if isEditingText {
            cancelInlineTextEditor()
            return
        }
        if selectedAnnotationID != nil {
            selectedAnnotationID = nil
            return
        }
        if activeAnnotationTool != .none {
            activeAnnotationTool = .none
            onToolAutoCleared?()
            return
        }
        onCancelRequested?()
    }

    override func mouseDown(with event: NSEvent) {
        guard !isTornDown else { return }
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))
        cancelSnapHoverTimer()

        let wasEditingText = isEditingText
        if wasEditingText {
            commitInlineTextEditorIfNeeded()
        }

        if let sel = selectionRect {
            // 1. Selected annotation resize / endpoint handle (highest priority across all modes)
            if let selectedElem = selectedAnnotationElement(),
               let annHandle = AnnotationGeometry.hitTestHandle(
                at: pt,
                for: selectedElem,
                in: sel,
                measuredTextBounds: measuredTextBounds(for: selectedElem)
               ) {
                activeAnnotationDrag = .resize(
                    id: selectedElem.id,
                    handle: annHandle,
                    initialElement: selectedElem,
                    initialTextSize: measuredTextBounds(for: selectedElem),
                    initialAnnotations: annotations
                )
                updateCursorForAnnotationHandle(annHandle)
                return
            }

            // 2. Outer selection border handle (outside selection rect) so edge-hugging annotations never block crop resize
            if !sel.contains(pt),
               let outerHandle = hitTestHandle(at: pt, in: sel, includeInteriorMove: false, outerBorderOnly: true) {
                activeResizeHandle = outerHandle
                resizeInitialRect = sel
                resizeInitialAnnotations = annotations
                dragStart = pt
                updateResizeCursor(for: outerHandle)
                return
            }

            // 3. Interactive annotation body click -> select & drag-move (or double-click text to edit in place)
            if let hitElem = interactiveAnnotationHit(at: pt, in: sel) {
                selectedAnnotationID = hitElem.id
                syncToolbarState(from: hitElem)
                if hitElem.tool == .text && event.clickCount >= 2 {
                    beginInlineTextEditor(at: pt, inside: sel, editingExisting: hitElem)
                    return
                }
                activeAnnotationDrag = .move(
                    id: hitElem.id,
                    initialElement: hitElem,
                    initialCanvasPoint: pt,
                    initialAnnotations: annotations,
                    didMoveBeyondThreshold: false
                )
                NSCursor.closedHand.set()
                return
            }

            // 4. Selection frame border/corner handles (enlarge/shrink screenshot even with annotations!)
            let allowSelectionMove = (activeAnnotationTool == .none && annotations.isEmpty)
            if let handle = hitTestHandle(at: pt, in: sel, includeInteriorMove: allowSelectionMove, outerBorderOnly: activeAnnotationTool != .none) {
                if handle == .move && event.clickCount >= 2 {
                    onQuickCopyRequested?()
                    return
                }
                activeResizeHandle = handle
                resizeInitialRect = sel
                resizeInitialAnnotations = annotations
                dragStart = pt
                updateResizeCursor(for: handle)
                return
            }

            // Double-click empty interior of finalized selection in pointer mode copies screenshot immediately (WeChat gesture)
            if activeAnnotationTool == .none && event.clickCount >= 2 && sel.contains(pt) {
                selectedAnnotationID = nil
                onQuickCopyRequested?()
                return
            }
        }

        // 4. Active annotation drawing tool
        if activeAnnotationTool != .none {
            // Clicking empty space while editing text commits that text cleanly without spawning a second empty box
            if wasEditingText && activeAnnotationTool == .text {
                return
            }
            guard let sel = selectionRect, sel.contains(pt) else {
                // Clicking outside selection while annotating clears selection highlight without destroying work
                selectedAnnotationID = nil
                return
            }
            let norm = normalizedPoint(pt, inside: sel)
            switch activeAnnotationTool {
            case .text:
                beginInlineTextEditor(at: pt, inside: sel)
            case .emoji:
                let elem = AnnotationElement(
                    tool: .emoji,
                    startNormalized: norm,
                    endNormalized: norm,
                    text: toolbarState.selectedEmoji,
                    fontSize: toolbarState.emojiSize
                )
                appendCommittedAnnotation(elem, selectAfterCommit: true)
                // Allow immediate hold-and-drag repositioning right as the emoji is placed!
                activeAnnotationDrag = .move(
                    id: elem.id,
                    initialElement: elem,
                    initialCanvasPoint: pt,
                    initialAnnotations: annotations,
                    didMoveBeyondThreshold: false
                )
            case .number:
                let num = toolbarState.nextSequenceNumber
                let elem = AnnotationElement(
                    tool: .number,
                    startNormalized: norm,
                    endNormalized: norm,
                    strokeHex: toolbarState.strokeHex,
                    lineWidth: toolbarState.lineWidth,
                    sequenceNumber: num
                )
                appendCommittedAnnotation(elem, selectAfterCommit: true)
                activeAnnotationDrag = .move(
                    id: elem.id,
                    initialElement: elem,
                    initialCanvasPoint: pt,
                    initialAnnotations: annotations,
                    didMoveBeyondThreshold: false
                )
            case .pen, .highlighter:
                selectedAnnotationID = nil
                inProgressAnnotation = AnnotationElement(
                    tool: activeAnnotationTool,
                    startNormalized: norm,
                    endNormalized: norm,
                    pointsNormalized: [norm],
                    strokeHex: toolbarState.strokeHex,
                    lineWidth: toolbarState.lineWidth
                )
                overlayDrawingView.inProgressAnnotation = inProgressAnnotation
                overlayDrawingView.needsDisplay = true
            default:
                selectedAnnotationID = nil
                inProgressAnnotation = AnnotationElement(
                    tool: activeAnnotationTool,
                    startNormalized: norm,
                    endNormalized: norm,
                    strokeHex: toolbarState.strokeHex,
                    lineWidth: toolbarState.lineWidth,
                    mosaicStyle: toolbarState.mosaicStyle,
                    mosaicBlockSize: toolbarState.mosaicBlockSize
                )
                overlayDrawingView.inProgressAnnotation = inProgressAnnotation
                overlayDrawingView.needsDisplay = true
            }
            return
        }

        // 5. Clicking blank area while annotations exist only clears current annotation selection (never destroys work)
        if !annotations.isEmpty {
            selectedAnnotationID = nil
            return
        }

        // 6. Start either a snap-confirm click OR a fresh manual selection drag
        if let snap = snappedLocalRect, snap.contains(pt) {
            pendingSnapOnMouseDown = snap
        } else {
            pendingSnapOnMouseDown = nil
        }

        activeAnnotationTool = .none
        selectedAnnotationID = nil
        annotations.removeAll()
        undoHistory.removeAll()
        redoHistory.removeAll()
        inProgressAnnotation = nil
        overlayDrawingView.annotations = []
        overlayDrawingView.inProgressAnnotation = nil
        overlayDrawingView.selectedAnnotationID = nil
        onNewSelectionStarted?()
        dragStart = pt
        if pendingSnapOnMouseDown == nil {
            snappedLocalRect = nil
            overlayDrawingView.snappedTitle = ""
            selectionRect = CGRect(origin: pt, size: .zero)
        }
        updateLoupe(at: pt)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isTornDown else { return }
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))

        // 1. Moving or resizing an existing annotation
        if let drag = activeAnnotationDrag, let sel = selectionRect {
            switch drag {
            case .move(let id, let initialElement, let initialPt, let initialAnnotations, let movedAlready):
                let dx = pt.x - initialPt.x
                let dy = pt.y - initialPt.y
                let passedThreshold = movedAlready || hypot(dx, dy) >= 2.5
                guard passedThreshold else { return }
                if !movedAlready {
                    activeAnnotationDrag = .move(
                        id: id,
                        initialElement: initialElement,
                        initialCanvasPoint: initialPt,
                        initialAnnotations: initialAnnotations,
                        didMoveBeyondThreshold: true
                    )
                }
                if let idx = annotations.firstIndex(where: { $0.id == id }) {
                    annotations[idx] = AnnotationGeometry.translated(initialElement, delta: CGPoint(x: dx, y: dy), in: sel)
                    overlayDrawingView.annotations = annotations
                    overlayDrawingView.needsDisplay = true
                }
                return

            case .resize(let id, let handle, let initialElement, let initialTextSize, _):
                if let idx = annotations.firstIndex(where: { $0.id == id }) {
                    let snapAngle = event.modifierFlags.contains(.shift)
                    let updated = AnnotationGeometry.resized(
                        initialElement,
                        handle: handle,
                        to: pt,
                        in: sel,
                        initialMeasuredTextBounds: initialTextSize,
                        snapAngle: snapAngle
                    )
                    annotations[idx] = updated
                    syncToolbarState(from: updated)
                    overlayDrawingView.annotations = annotations
                    overlayDrawingView.needsDisplay = true
                }
                return
            }
        }

        // 2. Drawing a new annotation
        if var draft = inProgressAnnotation, let sel = selectionRect {
            let norm = normalizedPoint(pt, inside: sel)
            if draft.tool == .pen || draft.tool == .highlighter {
                if let last = draft.pointsNormalized.last {
                    let dx = (norm.x - last.x) * sel.width
                    let dy = (norm.y - last.y) * sel.height
                    if hypot(dx, dy) >= 1.8 {
                        draft.pointsNormalized.append(norm)
                    }
                } else {
                    draft.pointsNormalized.append(norm)
                }
            }
            draft.endNormalized = norm
            inProgressAnnotation = draft
            overlayDrawingView.inProgressAnnotation = draft
            overlayDrawingView.needsDisplay = true
            return
        }

        // 3. Resizing or moving screenshot selection box (remaps existing annotations live so they stay anchored on screen!)
        if let handle = activeResizeHandle, let initial = resizeInitialRect, let start = dragStart {
            let dx = pt.x - start.x
            let dy = pt.y - start.y
            let nextRect = applyResize(handle: handle, initial: initial, dx: dx, dy: dy)
            if !resizeInitialAnnotations.isEmpty {
                annotations = AnnotationGeometry.remappedAnnotations(resizeInitialAnnotations, from: initial, to: nextRect)
                overlayDrawingView.annotations = annotations
            }
            selectionRect = nextRect
            return
        }

        // 4. Manual drag selection (cancels any pending snap once drag exceeds 5pt)
        if let start = dragStart {
            if pendingSnapOnMouseDown != nil {
                if hypot(pt.x - start.x, pt.y - start.y) < 5.0 {
                    return
                }
                pendingSnapOnMouseDown = nil
                snappedLocalRect = nil
                overlayDrawingView.snappedTitle = ""
            }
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
        guard !isTornDown else { return }
        let pt = clampedToBounds(convert(event.locationInWindow, from: nil))

        if let drag = activeAnnotationDrag {
            activeAnnotationDrag = nil
            switch drag {
            case .move(_, _, _, let initialAnnotations, _),
                 .resize(_, _, _, _, let initialAnnotations):
                if annotations != initialAnnotations {
                    pushUndoSnapshot(initialAnnotations)
                    notifyAnnotationsMutated()
                }
            }
            updateCursorForTool()
            return
        }

        if var draft = inProgressAnnotation, let sel = selectionRect {
            let norm = normalizedPoint(pt, inside: sel)
            draft.endNormalized = norm
            if draft.tool == .pen || draft.tool == .highlighter {
                if draft.pointsNormalized.last != norm {
                    draft.pointsNormalized.append(norm)
                }
            }
            let wPts = abs(draft.endNormalized.x - draft.startNormalized.x) * sel.width
            let hPts = abs(draft.endNormalized.y - draft.startNormalized.y) * sel.height
            inProgressAnnotation = nil
            overlayDrawingView.inProgressAnnotation = nil

            let isValid: Bool
            switch draft.tool {
            case .arrow, .line:
                isValid = hypot(wPts, hPts) >= 4
            case .pen, .highlighter:
                isValid = draft.pointsNormalized.count >= 2
            default:
                isValid = (wPts >= 3 && hPts >= 3)
            }
            if isValid {
                let selectAfter = (draft.tool != .pen && draft.tool != .highlighter)
                appendCommittedAnnotation(draft, selectAfterCommit: selectAfter)
            } else {
                overlayDrawingView.needsDisplay = true
            }
            return
        }

        if activeResizeHandle != nil {
            let hadAnnotations = !resizeInitialAnnotations.isEmpty
            let initialRect = resizeInitialRect
            activeResizeHandle = nil
            resizeInitialRect = nil
            resizeInitialAnnotations.removeAll()
            dragStart = nil
            if let rect = selectionRect, rect.width >= 6, rect.height >= 6 {
                if let initialRect, initialRect != rect {
                    undoHistory = undoHistory.map { AnnotationGeometry.remappedAnnotations($0, from: initialRect, to: rect) }
                    redoHistory = redoHistory.map { AnnotationGeometry.remappedAnnotations($0, from: initialRect, to: rect) }
                }
                if hadAnnotations {
                    onAnnotationsChanged?(annotations, !undoHistory.isEmpty, !redoHistory.isEmpty)
                }
                onSelectionAdjusted?(rect)
            }
            return
        }

        // Option A Snap Confirm: single click while snap highlight is active locks that UI box!
        if let snapRect = pendingSnapOnMouseDown {
            pendingSnapOnMouseDown = nil
            dragStart = nil
            snappedLocalRect = nil
            overlayDrawingView.snappedTitle = ""
            loupeView?.isHidden = true
            selectionRect = snapRect
            onSelectionFinished?(snapRect)
            return
        }

        // Only commit a brand-new selection drag if `mouseDown` actually started one (`dragStart != nil`).
        // Otherwise clicks that placed/edited text or deselected annotations would falsely reset the toolbar!
        guard dragStart != nil else { return }
        dragStart = nil
        if let rect = selectionRect, rect.width >= 6, rect.height >= 6 {
            loupeView?.isHidden = true
            onSelectionFinished?(rect)
        } else {
            overlayDrawingView.cursorPoint = pt
            selectionRect = nil
        }
    }

    // MARK: - Selection Resize Handle Helpers

    private func hitTestHandle(
        at pt: CGPoint,
        in rect: CGRect,
        includeInteriorMove: Bool = true,
        outerBorderOnly: Bool = false
    ) -> SelectionResizeHandle? {
        let outerMargin: CGFloat = 9.0
        let innerMargin: CGFloat = outerBorderOnly ? 3.5 : 8.0
        let nearLeft = (pt.x >= rect.minX - outerMargin) && (pt.x <= rect.minX + innerMargin)
        let nearRight = (pt.x >= rect.maxX - innerMargin) && (pt.x <= rect.maxX + outerMargin)
        let nearBottom = (pt.y >= rect.minY - outerMargin) && (pt.y <= rect.minY + innerMargin)
        let nearTop = (pt.y >= rect.maxY - innerMargin) && (pt.y <= rect.maxY + outerMargin)
        let withinX = pt.x >= rect.minX - outerMargin && pt.x <= rect.maxX + outerMargin
        let withinY = pt.y >= rect.minY - outerMargin && pt.y <= rect.maxY + outerMargin

        if nearLeft && nearTop { return .topLeft }
        if nearRight && nearTop { return .topRight }
        if nearLeft && nearBottom { return .bottomLeft }
        if nearRight && nearBottom { return .bottomRight }
        if nearLeft && withinY { return .left }
        if nearRight && withinY { return .right }
        if nearTop && withinX { return .top }
        if nearBottom && withinX { return .bottom }
        if includeInteriorMove && rect.contains(pt) { return .move }
        return nil
    }

    private func updateResizeCursor(for handle: SelectionResizeHandle?) {
        switch handle {
        case .left, .right:
            NSCursor.resizeLeftRight.set()
        case .top, .bottom:
            NSCursor.resizeUpDown.set()
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            NSCursor.crosshair.set()
        case .move:
            NSCursor.openHand.set()
        case nil:
            NSCursor.crosshair.set()
        }
    }

    private func applyResize(handle: SelectionResizeHandle, initial: CGRect, dx: CGFloat, dy: CGFloat) -> CGRect {
        let minDim: CGFloat = 12.0
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY

        switch handle {
        case .move:
            let w = initial.width
            let h = initial.height
            let nx = min(max(bounds.minX, initial.origin.x + dx), bounds.maxX - w)
            let ny = min(max(bounds.minY, initial.origin.y + dy), bounds.maxY - h)
            return CGRect(x: nx, y: ny, width: w, height: h)
        case .left:
            minX = min(max(bounds.minX, minX + dx), maxX - minDim)
        case .right:
            maxX = max(min(bounds.maxX, maxX + dx), minX + minDim)
        case .bottom:
            minY = min(max(bounds.minY, minY + dy), maxY - minDim)
        case .top:
            maxY = max(min(bounds.maxY, maxY + dy), minY + minDim)
        case .topLeft:
            minX = min(max(bounds.minX, minX + dx), maxX - minDim)
            maxY = max(min(bounds.maxY, maxY + dy), minY + minDim)
        case .topRight:
            maxX = max(min(bounds.maxX, maxX + dx), minX + minDim)
            maxY = max(min(bounds.maxY, maxY + dy), minY + minDim)
        case .bottomLeft:
            minX = min(max(bounds.minX, minX + dx), maxX - minDim)
            minY = min(max(bounds.minY, minY + dy), maxY - minDim)
        case .bottomRight:
            maxX = max(min(bounds.maxX, maxX + dx), minX + minDim)
            minY = min(max(bounds.minY, minY + dy), maxY - minDim)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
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

// MARK: - Transparent Drawing Layer (Selection, Snap Highlight, Annotations)

private final class SelectionAndAnnotationLayerView: NSView {
    let hintText: String
    let modeBadgeText: String
    let snapPromptText: String
    let hasLoupe: Bool
    var selectionRect: CGRect?
    var selectionCroppedImage: CGImage?
    var snappedRect: CGRect?
    var snappedTitle: String = ""
    var cursorPoint: CGPoint?
    var annotations: [AnnotationElement] = []
    var inProgressAnnotation: AnnotationElement?
    var selectedAnnotationID: UUID?
    var hiddenAnnotationID: UUID?

    init(frame: NSRect, hintText: String, modeBadgeText: String, snapPromptText: String, hasLoupe: Bool) {
        self.hintText = hintText
        self.modeBadgeText = modeBadgeText
        self.snapPromptText = snapPromptText
        self.hasLoupe = hasLoupe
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
            drawCornerBrackets(in: ctx, rect: sel)
            drawEdgeMidpointHandles(in: ctx, rect: sel)
            ctx.restoreGState()

            if let selID = selectedAnnotationID,
               selID != hiddenAnnotationID,
               let selectedItem = annotations.first(where: { $0.id == selID }) {
                drawSelectedAnnotationHandles(in: ctx, item: selectedItem, selection: sel)
            }

            let dimLabel = "\(modeBadgeText) · \(Int(sel.width)) × \(Int(sel.height))"
            drawBadge(dimLabel, at: CGPoint(x: sel.minX, y: min(bounds.maxY - 26, sel.maxY + 6)))
        } else {
            if let snap = snappedRect, snap.width > 4, snap.height > 4 {
                ctx.saveGState()
                ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor)
                ctx.fill(snap)
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.setLineWidth(2.2)
                ctx.stroke(snap.insetBy(dx: -1, dy: -1))
                drawCornerBrackets(in: ctx, rect: snap)
                ctx.restoreGState()

                let titlePart = snappedTitle.isEmpty ? "" : "\(snappedTitle) · "
                let snapLabel = "\(titlePart)\(Int(snap.width)) × \(Int(snap.height)) · \(snapPromptText)"
                drawBadge(snapLabel, at: CGPoint(x: snap.minX, y: min(bounds.maxY - 26, snap.maxY + 6)))
            }

            drawHintBanner()
            if let pt = cursorPoint {
                drawCursorViewfinderBadge(at: pt)
            }
        }
    }

    private func drawCornerBrackets(in ctx: CGContext, rect: CGRect) {
        let arm = min(14.0, min(rect.width, rect.height) * 0.35)
        guard arm >= 4 else { return }
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineCap(.round)

        ctx.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))

        ctx.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + arm))

        ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY - arm))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.minX + arm, y: rect.maxY))

        ctx.move(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        ctx.strokePath()
    }

    private func drawCursorViewfinderBadge(at pt: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = (modeBadgeText as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 9
        let padY: CGFloat = 4
        let badgeW = textSize.width + padX * 2 + 12
        let badgeH = textSize.height + padY * 2

        let loupeFlippedUp = hasLoupe && (pt.y - 96 - 22 < 10)
        var x = pt.x + 16
        var y = loupeFlippedUp ? (pt.y - badgeH - 16) : (pt.y + 14)

        if x + badgeW > bounds.maxX - 10 {
            x = pt.x - badgeW - 16
        }
        if y + badgeH > bounds.maxY - 10 {
            if hasLoupe {
                x = (pt.x - badgeW - 16 >= bounds.minX + 10) ? (pt.x - badgeW - 16) : (pt.x + 16)
                y = max(bounds.minY + 10, pt.y - badgeH - 16)
            } else {
                y = pt.y - badgeH - 16
            }
        }
        if y < bounds.minY + 10 {
            y = min(bounds.maxY - badgeH - 10, pt.y + 14)
        }

        let rect = CGRect(x: x, y: y, width: badgeW, height: badgeH)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        NSColor.black.withAlphaComponent(0.76).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 1
        path.stroke()

        let dot = CGRect(x: rect.minX + 8, y: rect.midY - 3, width: 6, height: 6)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: dot).fill()

        (modeBadgeText as NSString).draw(
            at: CGPoint(x: rect.minX + 19, y: rect.minY + padY),
            withAttributes: attrs
        )
    }

    private func drawEdgeMidpointHandles(in ctx: CGContext, rect: CGRect) {
        guard rect.width >= 48 && rect.height >= 48 else { return }
        let points = [
            CGPoint(x: rect.midX, y: rect.maxY),
            CGPoint(x: rect.midX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.midY),
            CGPoint(x: rect.maxX, y: rect.midY)
        ]
        let r: CGFloat = 3.5
        ctx.saveGState()
        for pt in points {
            let dot = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: dot)
        }
        ctx.restoreGState()
    }

    private func drawSelectedAnnotationHandles(in ctx: CGContext, item: AnnotationElement, selection: CGRect) {
        let textBounds = (item.tool == .text) ? AnnotationRenderer.measureTextSize(for: item, pixelScale: 1.0) : nil
        let handles = AnnotationGeometry.handles(for: item, in: selection, measuredTextBounds: textBounds)
        guard !handles.isEmpty else { return }

        ctx.saveGState()
        if item.tool != .arrow && item.tool != .line {
            let rawBox = AnnotationGeometry.boundingBox(of: item, in: selection, measuredTextBounds: textBounds)
            let box = (item.tool == .pen || item.tool == .highlighter) ? rawBox.insetBy(dx: -4, dy: -4) : rawBox
            ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.25)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(box)
            ctx.setLineDash(phase: 0, lengths: [])
        } else {
            let p1 = AnnotationGeometry.canvasPoint(fromNormalized: item.startNormalized, in: selection)
            let p2 = AnnotationGeometry.canvasPoint(fromNormalized: item.endNormalized, in: selection)
            ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.beginPath()
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        let handleRadius: CGFloat = 4.5
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2.0, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        for entry in handles {
            let dot = CGRect(
                x: entry.point.x - handleRadius,
                y: entry.point.y - handleRadius,
                width: handleRadius * 2,
                height: handleRadius * 2
            )
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: dot)
        }
        ctx.restoreGState()
    }

    private func drawAnnotationsPreview(in ctx: CGContext, selection: CGRect) {
        let visibleCommitted = annotations.filter { $0.id != hiddenAnnotationID }
        let all = visibleCommitted + (inProgressAnnotation.map { [$0] } ?? [])
        guard !all.isEmpty else { return }

        ctx.saveGState()
        ctx.clip(to: selection)
        for item in all {
            try? AnnotationRenderer.drawElement(
                item,
                in: ctx,
                canvasRect: selection,
                baseImage: selectionCroppedImage,
                pixelScale: 1.0,
                strictPrivacyRedaction: false
            )
        }
        ctx.restoreGState()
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
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let badgeW = size.width + 16
        let badgeH = size.height + 8
        let clampedX = min(max(bounds.minX + 6, origin.x), max(bounds.minX + 6, bounds.maxX - badgeW - 6))
        let clampedY = min(max(bounds.minY + 6, origin.y), max(bounds.minY + 6, bounds.maxY - badgeH - 6))
        let rect = CGRect(x: clampedX, y: clampedY, width: badgeW, height: badgeH)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        NSColor.black.withAlphaComponent(0.80).setFill()
        path.fill()
        (text as NSString).draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 4), withAttributes: attrs)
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
        if !cropRect.isNull, cropRect.width >= 1, cropRect.height >= 1 {
            sampledImage = frozenImage.cropping(to: cropRect)
        } else {
            sampledImage = nil
        }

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
