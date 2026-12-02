import AppKit
import ApplicationServices
import Foundation
import OclixCore

/// Monitors modifier key presses for SnapTraTranslator-style cursor hover OCR translation
/// and extracts focused accessibility text selections for instant selection translation.
@MainActor
public final class HoverLookupMonitor {
    private var flagsMonitor: Any?
    private var mouseMoveMonitor: Any?
    private var isTriggerDown = false
    private var lastTriggerPressTime: Date = .distantPast
    private var lastLookupPoint: CGPoint = .zero
    private var lastLookedUpText: String = ""
    private var hoverDebounceTask: Task<Void, Never>?

    public var isEnabled: Bool = false {
        didSet {
            if isEnabled { startMonitoring() } else { stopMonitoring() }
        }
    }
    public var triggerKey: HoverTriggerKey = .option
    public var triggerMode: HoverTriggerMode = .holdContinuous
    public var preferredOCRLanguages: [String] = ["zh-Hans", "en-US"]
    public var preferSelectedText: Bool = true

    public var onHoverLookupText: ((String, CGPoint) -> Void)?
    public var onHoverDismissRequested: (() -> Void)?

    public init() {}

    public func update(from settings: OclixSettings) {
        triggerKey = settings.translation.hoverTriggerKey
        triggerMode = settings.translation.hoverTriggerMode
        preferredOCRLanguages = settings.ocr.preferredLanguages
        preferSelectedText = settings.translation.selectionTranslateEnabled
        isEnabled = settings.enableTranslationModule && settings.translation.hoverEnabled
    }

    public func startMonitoring() {
        stopMonitoring()

        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleFlagsChanged(event)
            }
        }

        mouseMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMouseMoved()
            }
        }
    }

    public func stopMonitoring() {
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        if let f = flagsMonitor {
            NSEvent.removeMonitor(f)
            flagsMonitor = nil
        }
        if let m = mouseMoveMonitor {
            NSEvent.removeMonitor(m)
            mouseMoveMonitor = nil
        }
        isTriggerDown = false
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let pressed = isOnlyTargetModifierPressed(event.modifierFlags)
        if pressed && !isTriggerDown {
            isTriggerDown = true
            lastTriggerPressTime = Date()
            scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 120)
        } else if !pressed && isTriggerDown {
            isTriggerDown = false
            hoverDebounceTask?.cancel()
            let heldDuration = Date().timeIntervalSince(lastTriggerPressTime)

            switch triggerMode {
            case .holdContinuous:
                onHoverDismissRequested?()
            case .tapSingle:
                // Leave interactive popup open
                break
            case .shortPressSticky:
                if heldDuration > 0.65 {
                    onHoverDismissRequested?()
                }
            }
        }
    }

    private func handleMouseMoved() {
        let current = NSEvent.mouseLocation
        if isTriggerDown && triggerMode == .holdContinuous {
            let moved = hypot(current.x - lastLookupPoint.x, current.y - lastLookupPoint.y)
            if moved > 18 {
                scheduleHoverLookup(at: current, delayMs: 180)
            }
        } else if !isTriggerDown && triggerMode == .shortPressSticky {
            let moved = hypot(current.x - lastLookupPoint.x, current.y - lastLookupPoint.y)
            if moved > 60 {
                onHoverDismissRequested?()
            }
        }
    }

    private func scheduleHoverLookup(at point: CGPoint, delayMs: Int) {
        hoverDebounceTask?.cancel()
        hoverDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.lastLookupPoint = point
            await self.performLookup(at: point)
        }
    }

    private func performLookup(at point: CGPoint) async {
        // 1. If text is already selected in the frontmost app, bypass OCR for higher accuracy & speed
        if preferSelectedText, let selected = Self.extractAXSelectedText(), !selected.isEmpty {
            if selected != lastLookedUpText {
                lastLookedUpText = selected
                onHoverLookupText?(selected, point)
            }
            return
        }

        // 2. Capture small neighborhood around cursor and run Vision cursor-word OCR
        do {
            let captured = try await ScreenCaptureEngine.shared.captureRegionAround(appKitPoint: point)
            let normX = (point.x - captured.regionInAppKit.minX) / max(1, captured.regionInAppKit.width)
            let normY = (point.y - captured.regionInAppKit.minY) / max(1, captured.regionInAppKit.height)
            let normalizedCursor = CGPoint(x: min(1, max(0, normX)), y: min(1, max(0, normY)))

            if let hit = try await VisionOCREngine.shared.recognizeNearCursor(
                image: captured.image,
                normalizedCursor: normalizedCursor,
                preferredLanguages: preferredOCRLanguages
            ) {
                let candidate = hit.word.isEmpty ? hit.sentence : hit.word
                if candidate != lastLookedUpText {
                    lastLookedUpText = candidate
                    onHoverLookupText?(candidate, point)
                }
            }
        } catch {
            // Silently ignore if screen recording permission hasn't been granted yet
        }
    }

    private func isOnlyTargetModifierPressed(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant = flags.intersection([.option, .control, .shift, .command, .function])
        switch triggerKey {
        case .option: return relevant == .option
        case .control: return relevant == .control
        case .shift: return relevant == .shift
        case .command: return relevant == .command
        case .fn: return relevant == .function
        }
    }

    /// Reads currently highlighted text from the focused UI element using Accessibility API.
    public static func extractAXSelectedText() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
              let focusedElement = focusedObj else {
            return nil
        }

        var selectedObj: CFTypeRef?
        // swiftlint:disable:next force_cast
        let axElement = focusedElement as! AXUIElement
        guard AXUIElementCopyAttributeValue(axElement, kAXSelectedTextAttribute as CFString, &selectedObj) == .success,
              let text = selectedObj as? String else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Explicit selection translation helper: tries Accessibility first, then safely simulates Cmd+C and restores clipboard.
    public static func extractSelectedTextWithClipboardFallback() async -> String? {
        if let axText = extractAXSelectedText() {
            return axText
        }

        let pb = NSPasteboard.general
        let previousString = pb.string(forType: .string)
        let previousChangeCount = pb.changeCount

        // Synthesize Command+C to copy current selection in apps like Electron/browsers without AX text exposure
        let src = CGEventSource(stateID: .combinedSessionState)
        if let keyDown = CGEvent(keyboardEventSource: src, virtualKey: 0x08, keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: src, virtualKey: 0x08, keyDown: false) {
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        try? await Task.sleep(for: .milliseconds(110))
        guard pb.changeCount != previousChangeCount,
              let copied = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !copied.isEmpty else {
            return nil
        }

        if let prev = previousString {
            pb.clearContents()
            pb.setString(prev, forType: .string)
        }
        return copied
    }
}
