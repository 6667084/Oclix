import AppKit
import ApplicationServices
import Carbon
import Foundation
import OclixCore

/// Monitors standalone modifier key gestures for SnapTraTranslator-style cursor hover OCR translation
/// and authoritatively extracts focused Accessibility text selections (never mutating or guessing clipboard ownership).
/// Performance & resilience hardened:
/// - `.mouseMoved` monitors are attached STRICTLY on demand (0 idle wakeups on 120Hz displays!).
/// - Resets gesture state on sleep/wake/screen-lock/app-switch and guards against macOS Secure Event Input stuck keys.
/// - Runs AX selection extraction off the main thread with a 250ms messaging timeout.
@MainActor
public final class HoverLookupMonitor {
    private var globalMonitors: [Any] = []
    private var localMonitors: [Any] = []
    private var globalMoveMonitor: Any?
    private var localMoveMonitor: Any?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    private var isTriggerDown = false
    private var gestureDirty = false
    private var chordBlockedUntilAllReleased = false
    private var monitorsComplete = false
    private var previousRelevantModifiers: NSEvent.ModifierFlags = []
    private var activeModifierKeyCodes: Set<UInt16> = []
    private var triggerPhysicalKeyCode: UInt16?
    private var activeOrdinaryKeyCodes: Set<UInt16> = []
    private var lastOrdinaryKeyEventAt: Date = .distantPast
    private var lastTriggerPressTime: Date = .distantPast
    private var lastLookupPoint: CGPoint = .zero
    private var lastLookedUpText: String = ""
    private var lastConsumedAXSelection: String = ""
    private var lastPermissionNoticeAt: Date = .distantPast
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
    public var onPermissionRequired: ((String) -> Void)?

    public init() {}

    deinit {
        // Explicit teardown is driven by stopMonitoring() on MainActor
    }

    public func update(from settings: OclixSettings) {
        triggerKey = settings.translation.hoverTriggerKey
        triggerMode = settings.translation.hoverTriggerMode
        preferredOCRLanguages = settings.ocr.preferredLanguages
        preferSelectedText = settings.translation.selectionTranslateEnabled
        isOnlineEngine = settings.translation.engine != .appleOffline
        isEnabled = settings.enableTranslationModule && settings.translation.hoverEnabled
        syncMouseMoveMonitors()
    }

    /// Rebuilds event monitors if previously incomplete (e.g. after user grants Accessibility permission).
    public func rebuildMonitorsIfIncomplete() {
        guard isEnabled, !monitorsComplete else { return }
        startMonitoring()
    }

    /// Called when the translation popup is dismissed externally (ESC / click outside) so sticky mouse monitors
    /// detach immediately and the user can immediately re-lookup the same word.
    public func notifyPopupDismissedExternally() {
        activeHoverSessionID = nil
        lastLookedUpText = ""
        syncMouseMoveMonitors()
    }

    private func handleMouseClickInterruption() {
        // Only treat a click as interrupting a modifier chord when the trigger/modifier is actually held down!
        // Ordinary clicks or text drag-selections must NEVER set `chordBlockedUntilAllReleased` and eat the next hover trigger.
        if isTriggerDown || !previousRelevantModifiers.isEmpty {
            markGestureDirty()
        }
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
            Task { @MainActor [weak self] in self?.handleMouseClickInterruption() }
        }
        let lClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handleMouseClickInterruption()
            return event
        }

        globalMonitors = [gFlags, gKeyDown, gKeyUp, gClick].compactMap { $0 }
        localMonitors = [lFlags, lKeyDown, lKeyUp, lClick].compactMap { $0 }
        monitorsComplete = (globalMonitors.count == 4 && localMonitors.count == 4)

        let nc = NotificationCenter.default
        let resignObs = nc.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.resetActiveGestureState() }
        }
        lifecycleObservers = [resignObs]

        // Observe system sleep/wake, screen lock, and active-app changes so LSUIElement background
        // gesture tracking can never stay permanently wedged after Secure Input or screen sleep!
        let wsNC = NSWorkspace.shared.notificationCenter
        let wsEvents: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.didActivateApplicationNotification
        ]
        workspaceObservers = wsEvents.map { name in
            wsNC.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resetActiveGestureState()
                }
            }
        }
    }

    public func stopMonitoring() {
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        let sidToDismiss = activeHoverSessionID
        activeHoverSessionID = nil
        detachMouseMoveMonitors()

        for m in globalMonitors { NSEvent.removeMonitor(m) }
        for m in localMonitors { NSEvent.removeMonitor(m) }
        globalMonitors.removeAll()
        localMonitors.removeAll()
        monitorsComplete = false

        let nc = NotificationCenter.default
        for obs in lifecycleObservers { nc.removeObserver(obs) }
        lifecycleObservers.removeAll()

        let wsNC = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { wsNC.removeObserver(obs) }
        workspaceObservers.removeAll()

        resetActiveGestureState()

        if let sid = sidToDismiss {
            DispatchQueue.main.async { [weak self] in
                self?.onHoverDismissRequested?(sid)
            }
        }
    }

    /// Dynamically attaches `.mouseMoved` monitors ONLY while actively hovering (`holdContinuous` key held
    /// or `shortPressSticky` card visible). Eliminates 100% of idle 120Hz mouse wakeups!
    private func syncMouseMoveMonitors() {
        let needsMove = isEnabled && (
            (!isOnlineEngine && isTriggerDown && triggerMode == .holdContinuous)
            || (!isTriggerDown && triggerMode == .shortPressSticky && activeHoverSessionID != nil)
        )
        if needsMove {
            if globalMoveMonitor == nil {
                globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.handleMouseMoved() }
                }
            }
            if localMoveMonitor == nil {
                localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                    self?.handleMouseMoved()
                    return event
                }
            }
        } else {
            detachMouseMoveMonitors()
        }
    }

    private func detachMouseMoveMonitors() {
        if let gm = globalMoveMonitor { NSEvent.removeMonitor(gm); globalMoveMonitor = nil }
        if let lm = localMoveMonitor { NSEvent.removeMonitor(lm); localMoveMonitor = nil }
    }

    private func resetActiveGestureState() {
        isTriggerDown = false
        gestureDirty = false
        let liveMods = NSEvent.modifierFlags.intersection([.option, .control, .shift, .command, .function])
        previousRelevantModifiers = liveMods
        chordBlockedUntilAllReleased = !liveMods.isEmpty
        activeModifierKeyCodes.removeAll()
        triggerPhysicalKeyCode = nil
        activeOrdinaryKeyCodes.removeAll()
        lastLookedUpText = ""
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        syncMouseMoveMonitors()
    }

    private func handleOrdinaryKeyDown(_ keyCode: UInt16) {
        activeOrdinaryKeyCodes.insert(keyCode)
        lastOrdinaryKeyEventAt = Date()
        markGestureDirty()
    }

    private func handleOrdinaryKeyUp(_ keyCode: UInt16) {
        activeOrdinaryKeyCodes.remove(keyCode)
        lastOrdinaryKeyEventAt = Date()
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

        // Recover gracefully if macOS Secure Event Input (password field) swallowed an earlier `.keyUp`
        if !activeOrdinaryKeyCodes.isEmpty {
            let staleTimeout = Date().timeIntervalSince(lastOrdinaryKeyEventAt) > 3.5
            let stillPhysicallyHeld = activeOrdinaryKeyCodes.contains { code in
                CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(code))
            }
            if staleTimeout || !stillPhysicallyHeld || IsSecureEventInputEnabled() {
                activeOrdinaryKeyCodes.removeAll()
            }
        }

        let kc = event.keyCode
        if relevant.isEmpty {
            activeModifierKeyCodes.removeAll()
        } else if let keyFlag = Self.modifierFlag(forKeyCode: kc) {
            if !relevant.contains(keyFlag) {
                activeModifierKeyCodes.remove(kc)
            } else if activeModifierKeyCodes.contains(kc) {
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
                syncMouseMoveMonitors()
            }
            if isTriggerDown {
                handleTriggerRelease()
            }
            return
        }

        // Start a fresh standalone gesture ONLY from clean idle state
        if prev.isEmpty
            && activeOrdinaryKeyCodes.isEmpty
            && onlyTargetPressed
            && activeModifierKeyCodes.count == 1
            && !isTriggerDown
            && !chordBlockedUntilAllReleased {
            if isOnlineEngine && !monitorsComplete {
                notifyPermissionHintThrottled("accessibility")
                return
            }

            isTriggerDown = true
            triggerPhysicalKeyCode = activeModifierKeyCodes.first
            gestureDirty = false
            lastTriggerPressTime = Date()
            lastLookedUpText = ""
            syncMouseMoveMonitors()

            guard !isOnlineEngine else { return }

            switch triggerMode {
            case .holdContinuous:
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 180)
            case .tapSingle:
                break
            case .shortPressSticky:
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: 200)
            }
        } else if (!targetStillPressed || switchedPhysicalTrigger) && isTriggerDown {
            handleTriggerRelease()
            syncMouseMoveMonitors()
        }
    }

    private func handleTriggerRelease() {
        let wasDirty = gestureDirty || chordBlockedUntilAllReleased || !activeOrdinaryKeyCodes.isEmpty
        let heldDuration = Date().timeIntervalSince(lastTriggerPressTime)
        isTriggerDown = false
        triggerPhysicalKeyCode = nil
        gestureDirty = false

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
                scheduleHoverLookup(at: current, delayMs: 160)
            }
        } else if !isTriggerDown && triggerMode == .shortPressSticky, let sid = activeHoverSessionID {
            if isPointInsideActivePopup?(current) == true {
                return
            }
            let moved = hypot(current.x - lastLookupPoint.x, current.y - lastLookupPoint.y)
            if moved > 72 {
                activeHoverSessionID = nil
                lastLookedUpText = ""
                syncMouseMoveMonitors()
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

        // Only prefer AX selection when it is newly selected (never let a stale selection hijack hover OCR elsewhere!)
        if preferSelectedText,
           let selected = await Self.extractAXSelectedTextAsync(),
           !selected.isEmpty,
           selected != lastConsumedAXSelection {
            guard !Task.isCancelled, !gestureDirty, !chordBlockedUntilAllReleased, isOnlineEngine == startedOnline else { return }
            if !startedOnline && triggerMode == .holdContinuous && !isTriggerDown { return }
            lastConsumedAXSelection = selected
            lastLookedUpText = selected
            activeHoverSessionID = sessionID
            syncMouseMoveMonitors()
            onHoverLookupText?(selected, point, sessionID)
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
                    syncMouseMoveMonitors()
                    onHoverLookupText?(candidate, point, sessionID)
                }
            }
        } catch ScreenCaptureError.permissionDenied {
            notifyPermissionHintThrottled("screen_recording")
        } catch {
            // Silently ignore transient cancellation or empty region
        }
    }

    private func notifyPermissionHintThrottled(_ kind: String) {
        let now = Date()
        guard now.timeIntervalSince(lastPermissionNoticeAt) > 10.0 else { return }
        lastPermissionNoticeAt = now
        onPermissionRequired?(kind)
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

    private static func modifierFlag(forKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch keyCode {
        case 58, 61: return .option
        case 59, 62: return .control
        case 56, 60: return .shift
        case 55, 54: return .command
        case 63: return .function
        default: return nil
        }
    }

    // MARK: - Authoritative Off-Main Accessibility Selection Extraction (Zero Clipboard Mutation, 250ms Timeout)

    private nonisolated static let axQueue = DispatchQueue(label: "io.github.6667084.oclix.ax", qos: .userInitiated)

    public nonisolated static func extractAXSelectedText() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)

        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
              let focusedElement = focusedObj else {
            return nil
        }

        guard CFGetTypeID(focusedElement) == AXUIElementGetTypeID() else { return nil }
        let axElement = unsafeDowncast(focusedElement as AnyObject, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(axElement, 0.25)

        var selectedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axElement, kAXSelectedTextAttribute as CFString, &selectedObj) == .success,
              let text = selectedObj as? String else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func extractAXSelectedTextAsync() async -> String? {
        await withCheckedContinuation { cont in
            axQueue.async {
                cont.resume(returning: Self.extractAXSelectedText())
            }
        }
    }
}
