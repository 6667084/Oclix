import AppKit
import ApplicationServices
import Foundation
import OclixCore

/// Monitors standalone modifier key gestures for SnapTraTranslator-style cursor hover OCR translation
/// and authoritatively extracts focused Accessibility text selections (never mutating or guessing clipboard ownership).
@MainActor
public final class HoverLookupMonitor {
    private var globalMonitors: [Any] = []
    private var localMonitors: [Any] = []
    private var resignObserver: NSObjectProtocol?

    private var isTriggerDown = false
    private var gestureDirty = false
    private var chordBlockedUntilAllReleased = false
    private var monitorsComplete = false
    private var previousRelevantModifiers: NSEvent.ModifierFlags = []
    private var activeModifierKeyCodes: Set<UInt16> = []
    private var triggerPhysicalKeyCode: UInt16?
    private var activeOrdinaryKeyCodes: Set<UInt16> = []
    private var lastTriggerPressTime: Date = .distantPast
    private var lastLookupPoint: CGPoint = .zero
    private var lastLookedUpText: String = ""
    private var activeHoverSessionID: UUID?
    private var hoverDebounceTask: Task<Void, Never>?

    public var isEnabled: Bool = false {
        didSet {
            if oldValue != isEnabled {
                if isEnabled { startMonitoring() } else { stopMonitoring() }
            }
        }
    }
    public var triggerKey: HoverTriggerKey = .option
    public var triggerMode: HoverTriggerMode = .holdContinuous
    public var preferredOCRLanguages: [String] = ["zh-Hans", "en-US"]
    public var preferSelectedText: Bool = true
    public var isOnlineEngine: Bool = false

    public var onHoverLookupText: ((String, CGPoint, UUID) -> Void)?
    public var onHoverDismissRequested: ((UUID) -> Void)?
    public var isPointInsideActivePopup: ((CGPoint) -> Bool)?

    public init() {}

    deinit {
        // Explicit cleanup is driven by stopMonitoring() on MainActor
    }

    public func update(from settings: OclixSettings) {
        triggerKey = settings.translation.hoverTriggerKey
        triggerMode = settings.translation.hoverTriggerMode
        preferredOCRLanguages = settings.ocr.preferredLanguages
        preferSelectedText = settings.translation.selectionTranslateEnabled
        isOnlineEngine = settings.translation.engine != .appleOffline
        isEnabled = settings.enableTranslationModule && settings.translation.hoverEnabled
    }

    public func startMonitoring() {
        stopMonitoring()

        let gFlags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in self?.handleFlagsChanged(event) }
        }
        let lFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }

        // Track full press + release lifecycle of ordinary keys so slow chords (e.g. hold Option 1s, then press C)
        // or keys held before modifier press NEVER trigger hover lookups or online requests!
        let gKeyDown = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode
            Task { @MainActor [weak self] in self?.handleOrdinaryKeyDown(code) }
        }
        let lKeyDown = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleOrdinaryKeyDown(event.keyCode)
            return event
        }

        let gKeyUp = NSEvent.addGlobalMonitorForEvents(matching: .keyUp) { [weak self] event in
            let code = event.keyCode
            Task { @MainActor [weak self] in self?.handleOrdinaryKeyUp(code) }
        }
        let lKeyUp = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            self?.handleOrdinaryKeyUp(event.keyCode)
            return event
        }

        let gClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.markGestureDirty() }
        }
        let lClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.markGestureDirty()
            return event
        }

        let gMove = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleMouseMoved() }
        }
        let lMove = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.handleMouseMoved()
            return event
        }

        globalMonitors = [gFlags, gKeyDown, gKeyUp, gClick, gMove].compactMap { $0 }
        localMonitors = [lFlags, lKeyDown, lKeyUp, lClick, lMove].compactMap { $0 }
        monitorsComplete = (globalMonitors.count == 5 && localMonitors.count == 5)

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetActiveGestureState()
            }
        }
    }

    public func stopMonitoring() {
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        if let sid = activeHoverSessionID {
            activeHoverSessionID = nil
            onHoverDismissRequested?(sid)
        }
        for m in globalMonitors { NSEvent.removeMonitor(m) }
        for m in localMonitors { NSEvent.removeMonitor(m) }
        globalMonitors.removeAll()
        localMonitors.removeAll()
        monitorsComplete = false
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
        resetActiveGestureState()
    }

    private func resetActiveGestureState() {
        isTriggerDown = false
        gestureDirty = false
        let liveMods = NSEvent.modifierFlags.intersection([.option, .control, .shift, .command, .function])
        previousRelevantModifiers = liveMods
        // If any modifier is still physically held across focus loss/reset, block until ALL modifiers are released
        chordBlockedUntilAllReleased = !liveMods.isEmpty
        activeModifierKeyCodes.removeAll()
        triggerPhysicalKeyCode = nil
        activeOrdinaryKeyCodes.removeAll()
        lastLookedUpText = ""
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
    }

    private func handleOrdinaryKeyDown(_ keyCode: UInt16) {
        activeOrdinaryKeyCodes.insert(keyCode)
        markGestureDirty()
    }

    private func handleOrdinaryKeyUp(_ keyCode: UInt16) {
        activeOrdinaryKeyCodes.remove(keyCode)
        if activeOrdinaryKeyCodes.isEmpty && previousRelevantModifiers.isEmpty {
            chordBlockedUntilAllReleased = false
        }
    }

    private func markGestureDirty() {
        gestureDirty = true
        chordBlockedUntilAllReleased = true
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let relevant = event.modifierFlags.intersection([.option, .control, .shift, .command, .function])
        let targetFlag = targetModifierFlag()
        let onlyTargetPressed = (relevant == targetFlag)
        let targetStillPressed = relevant.contains(targetFlag)
        let prev = previousRelevantModifiers
        previousRelevantModifiers = relevant

        // Track physical left/right modifier keyCodes so pressing Left+Right Option or switching sides
        // is reliably detected as a multi-key chord rather than a single standalone key tap!
        let kc = event.keyCode
        if relevant.isEmpty {
            activeModifierKeyCodes.removeAll()
        } else if let keyFlag = Self.modifierFlag(forKeyCode: kc) {
            if !relevant.contains(keyFlag) {
                activeModifierKeyCodes.remove(kc)
            } else if activeModifierKeyCodes.contains(kc) {
                // Releasing one side while the opposite side of the same modifier remains held
                activeModifierKeyCodes.remove(kc)
                chordBlockedUntilAllReleased = true
                if isTriggerDown { markGestureDirty() }
            } else {
                activeModifierKeyCodes.insert(kc)
            }
        }

        let multiplePhysicalModifiers = activeModifierKeyCodes.count > 1
        let switchedPhysicalTrigger = isTriggerDown && triggerPhysicalKeyCode != nil && !activeModifierKeyCodes.contains(triggerPhysicalKeyCode!)

        if !relevant.isEmpty && (!onlyTargetPressed || multiplePhysicalModifiers || switchedPhysicalTrigger) {
            chordBlockedUntilAllReleased = true
            if isTriggerDown {
                markGestureDirty()
            }
        }

        if relevant.isEmpty {
            defer {
                triggerPhysicalKeyCode = nil
                if activeOrdinaryKeyCodes.isEmpty {
                    chordBlockedUntilAllReleased = false
                }
            }
            if isTriggerDown {
                handleTriggerRelease()
            }
            return
        }

        // Start a fresh standalone gesture ONLY from clean idle state (no prior modifiers, single physical key, no ordinary keys held)
        if prev.isEmpty
            && activeOrdinaryKeyCodes.isEmpty
            && onlyTargetPressed
            && activeModifierKeyCodes.count == 1
            && !isTriggerDown
            && !chordBlockedUntilAllReleased {
            // For online engines, refuse to start a gesture unless ALL global + local event monitors are active
            if isOnlineEngine && !monitorsComplete { return }

            isTriggerDown = true
            triggerPhysicalKeyCode = activeModifierKeyCodes.first
            gestureDirty = false
            lastTriggerPressTime = Date()
            lastLookedUpText = ""

            // For online engines, NEVER transmit text while key is still held down (even slowly):
            // wait strictly for clean standalone key-up so slow chords can NEVER trigger unintended uploads!
            guard !isOnlineEngine else { return }

            switch triggerMode {
            case .holdContinuous:
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 200)
            case .tapSingle:
                break
            case .shortPressSticky:
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 220)
            }
        } else if (!targetStillPressed || switchedPhysicalTrigger) && isTriggerDown {
            handleTriggerRelease()
        }
    }

    private func handleTriggerRelease() {
        let wasDirty = gestureDirty || chordBlockedUntilAllReleased || !activeOrdinaryKeyCodes.isEmpty
        let heldDuration = Date().timeIntervalSince(lastTriggerPressTime)
        isTriggerDown = false
        triggerPhysicalKeyCode = nil
        gestureDirty = false

        // When using an online engine, EVERY hover mode waits for clean standalone release AND complete monitors
        if isOnlineEngine {
            if monitorsComplete && !wasDirty && heldDuration <= 0.85 {
                lastLookedUpText = ""
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 10)
            }
            return
        }

        switch triggerMode {
        case .holdContinuous:
            hoverDebounceTask?.cancel()
            hoverDebounceTask = nil
            lastLookedUpText = ""
            if let sid = activeHoverSessionID {
                activeHoverSessionID = nil
                onHoverDismissRequested?(sid)
            }

        case .tapSingle:
            if !wasDirty && heldDuration <= 0.55 {
                lastLookedUpText = ""
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 10)
            }

        case .shortPressSticky:
            if wasDirty {
                hoverDebounceTask?.cancel()
                hoverDebounceTask = nil
            } else if heldDuration > 0.65 {
                hoverDebounceTask?.cancel()
                hoverDebounceTask = nil
                lastLookedUpText = ""
                if let sid = activeHoverSessionID {
                    activeHoverSessionID = nil
                    onHoverDismissRequested?(sid)
                }
            } else if activeHoverSessionID == nil {
                lastLookedUpText = ""
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 10)
            }
        }
    }

    private func handleMouseMoved() {
        let current = NSEvent.mouseLocation
        if !isOnlineEngine && isTriggerDown && !gestureDirty && !chordBlockedUntilAllReleased && triggerMode == .holdContinuous {
            let moved = hypot(current.x - lastLookupPoint.x, current.y - lastLookupPoint.y)
            if moved > 18 {
                scheduleHoverLookup(at: current, delayMs: 180)
            }
        } else if !isTriggerDown && triggerMode == .shortPressSticky, let sid = activeHoverSessionID {
            if isPointInsideActivePopup?(current) == true {
                return
            }
            let moved = hypot(current.x - lastLookupPoint.x, current.y - lastLookupPoint.y)
            if moved > 72 {
                activeHoverSessionID = nil
                lastLookedUpText = ""
                onHoverDismissRequested?(sid)
            }
        }
    }

    private func scheduleHoverLookup(at point: CGPoint, delayMs: Int) {
        hoverDebounceTask?.cancel()
        let sessionID = UUID()
        hoverDebounceTask = Task { @MainActor [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard !Task.isCancelled, let self, !self.gestureDirty, !self.chordBlockedUntilAllReleased else { return }
            if !self.isOnlineEngine && self.triggerMode == .holdContinuous && !self.isTriggerDown {
                return
            }
            self.lastLookupPoint = point
            await self.performLookup(at: point, sessionID: sessionID)
        }
    }

    private func performLookup(at point: CGPoint, sessionID: UUID) async {
        let startedOnline = isOnlineEngine
        guard !Task.isCancelled, !gestureDirty, !chordBlockedUntilAllReleased else { return }
        if startedOnline && !monitorsComplete { return }
        if !startedOnline && triggerMode == .holdContinuous && !isTriggerDown { return }

        if preferSelectedText, let selected = Self.extractAXSelectedText(), !selected.isEmpty {
            guard !Task.isCancelled, !gestureDirty, !chordBlockedUntilAllReleased, isOnlineEngine == startedOnline else { return }
            if !startedOnline && triggerMode == .holdContinuous && !isTriggerDown { return }
            if selected != lastLookedUpText {
                lastLookedUpText = selected
                activeHoverSessionID = sessionID
                onHoverLookupText?(selected, point, sessionID)
            }
            return
        }

        do {
            let captured = try await ScreenCaptureEngine.shared.captureRegionAround(appKitPoint: point)
            guard !Task.isCancelled, !gestureDirty, !chordBlockedUntilAllReleased, isOnlineEngine == startedOnline else { return }
            if !startedOnline && triggerMode == .holdContinuous && !isTriggerDown { return }

            let normX = (point.x - captured.regionInAppKit.minX) / max(1, captured.regionInAppKit.width)
            let normY = (point.y - captured.regionInAppKit.minY) / max(1, captured.regionInAppKit.height)
            let normalizedCursor = CGPoint(x: min(1, max(0, normX)), y: min(1, max(0, normY)))

            if let hit = try await VisionOCREngine.shared.recognizeNearCursor(
                image: captured.image,
                normalizedCursor: normalizedCursor,
                preferredLanguages: preferredOCRLanguages
            ) {
                guard !Task.isCancelled, !gestureDirty, !chordBlockedUntilAllReleased, isOnlineEngine == startedOnline else { return }
                if !startedOnline && triggerMode == .holdContinuous && !isTriggerDown { return }

                let candidate = hit.word.isEmpty ? hit.sentence : hit.word
                if candidate != lastLookedUpText {
                    lastLookedUpText = candidate
                    activeHoverSessionID = sessionID
                    onHoverLookupText?(candidate, point, sessionID)
                }
            }
        } catch {
            // Silently ignore if screen recording permission hasn't been granted yet or cancelled
        }
    }

    private func targetModifierFlag() -> NSEvent.ModifierFlags {
        switch triggerKey {
        case .option: return .option
        case .control: return .control
        case .shift: return .shift
        case .command: return .command
        case .fn: return .function
        }
    }

    /// Maps physical macOS modifier keyCodes (left & right sides distinctly) to their logical ModifierFlags.
    private static func modifierFlag(forKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch keyCode {
        case 58, 61: return .option   // Left / Right Option
        case 59, 62: return .control  // Left / Right Control
        case 56, 60: return .shift    // Left / Right Shift
        case 55, 54: return .command  // Left / Right Command
        case 63: return .function     // Fn / Globe
        default: return nil
        }
    }

    // MARK: - Authoritative Accessibility Selection Extraction (Zero Clipboard Mutation)

    /// Reads currently highlighted text directly from the focused UI element via macOS Accessibility API.
    /// Deliberately NEVER synthesizes `⌘C` or mutates/guesses pasteboard ownership so concurrent clipboard
    /// contents from other processes can never be leaked or overwritten.
    public static func extractAXSelectedText() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
              let focusedElement = focusedObj else {
            return nil
        }

        var selectedObj: CFTypeRef?
        guard CFGetTypeID(focusedElement) == AXUIElementGetTypeID() else { return nil }
        let axElement = unsafeDowncast(focusedElement as AnyObject, to: AXUIElement.self)
        guard AXUIElementCopyAttributeValue(axElement, kAXSelectedTextAttribute as CFString, &selectedObj) == .success,
              let text = selectedObj as? String else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
