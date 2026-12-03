import AppKit
import ApplicationServices
import Carbon
import Foundation
import OclixCore

/// Monitors standalone modifier key gestures for:
/// 1. Hold-to-hover word OCR translation (e.g. holding `Control ⌃` over an English word, supporting both offline & online/multi-engine)
/// 2. Double-tap modifier region capture translation (e.g. double-tapping `Control ⌃⌃` to launch the region translation frame)
/// 3. Authoritative Accessibility text selection extraction (off-main, 250ms timeout, zero clipboard mutation)
///
/// Performance & resilience hardened:
/// - `.mouseMoved` monitors are attached STRICTLY on demand (0 idle wakeups on 120Hz displays).
/// - Resets gesture state on sleep/wake/screen-lock/app-switch and guards against macOS Secure Event Input stuck keys.
/// - Cleanly separates quick double-taps from continuous holds even when both share the same modifier key (e.g. `Control`).
@MainActor
public final class HoverLookupMonitor {
    private var globalMonitors: [Any] = []
    private var localMonitors: [Any] = []
    private var globalMoveMonitor: Any?
    private var localMoveMonitor: Any?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    // Hover trigger tracking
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
    private var holdDismissTask: Task<Void, Never>?
    private var isAwaitingDelayedHoldDismiss = false

    // Double-tap modifier capture-translate tracking
    private var isDoubleTapCandidateDown = false
    private var doubleTapPhysicalKeyCode: UInt16?
    private var doubleTapPressTime: Date = .distantPast
    private var doubleTapDirty = false
    private var lastCleanDoubleTapReleaseAt: Date = .distantPast
    private var lastProcessedEventTimestamp: TimeInterval = 0
    private static let doubleTapMaxHoldSeconds: TimeInterval = 0.28
    private static let doubleTapMaxGapSeconds: TimeInterval = 0.38

    public private(set) var isMonitoringActive: Bool = false

    public var hoverEnabled: Bool = false
    public var triggerKey: HoverTriggerKey = .control
    public var triggerMode: HoverTriggerMode = .holdContinuous
    public var hoverDismissDelaySeconds: TimeInterval = 2.0
    public var doubleTapCaptureKey: DoubleTapModifierKey = .control
    public var preferredOCRLanguages: [String] = ["zh-Hans", "en-US"]
    public var preferSelectedText: Bool = true
    public var isOnlineEngine: Bool = false

    public var onHoverLookupText: ((String, CGPoint, UUID) -> Void)?
    public var onHoverDismissRequested: ((UUID) -> Void)?
    public var onDoubleTapCaptureTranslate: (() -> Void)?
    public var isPointInsideActivePopup: ((CGPoint) -> Bool)?
    public var shouldSuppressTriggers: (() -> Bool)?
    public var onPermissionRequired: ((String) -> Void)?

    public init() {}

    deinit {
        // Explicit teardown is driven by stopMonitoring() on MainActor
    }

    public func update(from settings: OclixSettings) {
        let prevHoverKey = triggerKey
        let prevDoubleTapKey = doubleTapCaptureKey

        hoverEnabled = settings.enableTranslationModule && settings.translation.hoverEnabled
        triggerKey = settings.translation.hoverTriggerKey
        triggerMode = settings.translation.hoverTriggerMode
        hoverDismissDelaySeconds = min(10.0, max(0.0, settings.translation.hoverDismissDelaySeconds))
        doubleTapCaptureKey = settings.enableTranslationModule ? settings.translation.captureTranslateDoubleTapKey : .disabled
        preferredOCRLanguages = settings.ocr.preferredLanguages
        preferSelectedText = settings.translation.selectionTranslateEnabled
        isOnlineEngine = settings.translation.usesAnyOnlineEngine

        if prevHoverKey != triggerKey || prevDoubleTapKey != doubleTapCaptureKey {
            lastCleanDoubleTapReleaseAt = .distantPast
        }

        let shouldMonitor = hoverEnabled || doubleTapCaptureKey != .disabled
        if shouldMonitor && !isMonitoringActive {
            startMonitoring()
        } else if !shouldMonitor && isMonitoringActive {
            stopMonitoring()
        } else {
            if !hoverEnabled {
                hoverDebounceTask?.cancel()
                hoverDebounceTask = nil
                isTriggerDown = false
                if let sid = activeHoverSessionID {
                    activeHoverSessionID = nil
                    onHoverDismissRequested?(sid)
                }
            }
            syncMouseMoveMonitors()
        }
    }

    /// Rebuilds event monitors if previously incomplete (e.g. after user grants Accessibility permission).
    public func rebuildMonitorsIfIncomplete() {
        guard isMonitoringActive, !monitorsComplete else { return }
        startMonitoring()
    }

    /// Called when the translation popup is dismissed externally (ESC / click outside) so sticky mouse monitors
    /// detach immediately and the user can immediately re-lookup the same word.
    public func notifyPopupDismissedExternally() {
        holdDismissTask?.cancel()
        holdDismissTask = nil
        isAwaitingDelayedHoldDismiss = false
        activeHoverSessionID = nil
        lastLookedUpText = ""
        syncMouseMoveMonitors()
    }

    private func handleMouseClickInterruption() {
        lastCleanDoubleTapReleaseAt = .distantPast
        // Only treat a click as interrupting a modifier chord when a trigger/modifier is actually held down!
        if isTriggerDown || isDoubleTapCandidateDown || !previousRelevantModifiers.isEmpty {
            markGestureDirty()
        }
    }

    private func handleScrollInterruption() {
        // Intercept Control+Scroll (macOS zoom) or modifier+scroll without affecting plain scrolling
        if isTriggerDown || isDoubleTapCandidateDown || !previousRelevantModifiers.isEmpty {
            lastCleanDoubleTapReleaseAt = .distantPast
            markGestureDirty()
        }
    }

    public func startMonitoring() {
        stopMonitoring()
        isMonitoringActive = true

        let gFlags = Self.addGlobalFlagsMonitor { [weak self] flagsRaw, keyCode, ts in
            Task { @MainActor [weak self] in
                self?.handleFlagsChanged(modifierFlagsRaw: flagsRaw, keyCode: keyCode, isLocal: false, timestamp: ts)
            }
        }
        let lFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(
                modifierFlagsRaw: event.modifierFlags.rawValue,
                keyCode: event.keyCode,
                isLocal: true,
                timestamp: event.timestamp
            )
            return event
        }

        let gKeyDown = Self.addGlobalKeyMonitor(matching: .keyDown) { [weak self] code, ts in
            Task { @MainActor [weak self] in self?.handleOrdinaryKeyDown(code, timestamp: ts) }
        }
        let lKeyDown = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleOrdinaryKeyDown(event.keyCode, timestamp: event.timestamp)
            return event
        }

        let gKeyUp = Self.addGlobalKeyMonitor(matching: .keyUp) { [weak self] code, ts in
            Task { @MainActor [weak self] in self?.handleOrdinaryKeyUp(code, timestamp: ts) }
        }
        let lKeyUp = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            self?.handleOrdinaryKeyUp(event.keyCode, timestamp: event.timestamp)
            return event
        }

        let gClick = Self.addGlobalSimpleMonitor(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] in
            Task { @MainActor [weak self] in self?.handleMouseClickInterruption() }
        }
        let lClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.handleMouseClickInterruption()
            return event
        }

        let gScroll = Self.addGlobalSimpleMonitor(matching: .scrollWheel) { [weak self] in
            Task { @MainActor [weak self] in self?.handleScrollInterruption() }
        }
        let lScroll = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleScrollInterruption()
            return event
        }

        globalMonitors = [gFlags, gKeyDown, gKeyUp, gClick, gScroll].compactMap { $0 }
        localMonitors = [lFlags, lKeyDown, lKeyUp, lClick, lScroll].compactMap { $0 }
        monitorsComplete = (globalMonitors.count == 5 && localMonitors.count == 5)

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
        isMonitoringActive = false
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        holdDismissTask?.cancel()
        holdDismissTask = nil
        isAwaitingDelayedHoldDismiss = false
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
        let needsMove = isMonitoringActive && hoverEnabled && (
            (isTriggerDown && triggerMode == .holdContinuous)
            || (!isTriggerDown && triggerMode == .shortPressSticky && activeHoverSessionID != nil)
            || (!isTriggerDown && isAwaitingDelayedHoldDismiss && activeHoverSessionID != nil)
        )
        if needsMove {
            if globalMoveMonitor == nil {
                globalMoveMonitor = Self.addGlobalSimpleMonitor(matching: .mouseMoved) { [weak self] in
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
        isDoubleTapCandidateDown = false
        doubleTapPhysicalKeyCode = nil
        doubleTapDirty = false
        lastCleanDoubleTapReleaseAt = .distantPast
        let liveMods = NSEvent.modifierFlags.intersection([.option, .control, .shift, .command, .function])
        previousRelevantModifiers = liveMods
        chordBlockedUntilAllReleased = !liveMods.isEmpty
        activeModifierKeyCodes.removeAll()
        triggerPhysicalKeyCode = nil
        activeOrdinaryKeyCodes.removeAll()
        lastLookedUpText = ""
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        holdDismissTask?.cancel()
        holdDismissTask = nil
        isAwaitingDelayedHoldDismiss = false
        if let sid = activeHoverSessionID {
            activeHoverSessionID = nil
            onHoverDismissRequested?(sid)
        }
        syncMouseMoveMonitors()
    }

    private func handleOrdinaryKeyDown(_ keyCode: UInt16, timestamp: TimeInterval) {
        if timestamp > 0 && timestamp < lastProcessedEventTimestamp {
            return
        }
        lastProcessedEventTimestamp = max(lastProcessedEventTimestamp, timestamp)
        activeOrdinaryKeyCodes.insert(keyCode)
        lastOrdinaryKeyEventAt = Date()
        lastCleanDoubleTapReleaseAt = .distantPast
        markGestureDirty()
    }

    private func handleOrdinaryKeyUp(_ keyCode: UInt16, timestamp: TimeInterval) {
        if timestamp > 0 && timestamp < lastProcessedEventTimestamp {
            return
        }
        lastProcessedEventTimestamp = max(lastProcessedEventTimestamp, timestamp)
        activeOrdinaryKeyCodes.remove(keyCode)
        lastOrdinaryKeyEventAt = Date()
        if activeOrdinaryKeyCodes.isEmpty && previousRelevantModifiers.isEmpty {
            chordBlockedUntilAllReleased = false
        }
    }

    private func markGestureDirty() {
        gestureDirty = true
        doubleTapDirty = true
        chordBlockedUntilAllReleased = true
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
    }

    private var sharesHoverAndDoubleTapKey: Bool {
        guard hoverEnabled, let dtFlag = doubleTapModifierFlag() else { return false }
        return dtFlag == targetModifierFlag()
    }

    private func handleFlagsChanged(
        modifierFlagsRaw: UInt,
        keyCode kc: UInt16,
        isLocal: Bool,
        timestamp: TimeInterval
    ) {
        if shouldSuppressTriggers?() == true {
            resetActiveGestureState()
            return
        }
        // Drop stale out-of-order async global events that arrived after a newer local sync event
        if !isLocal && timestamp > 0 && timestamp < lastProcessedEventTimestamp {
            return
        }
        lastProcessedEventTimestamp = max(lastProcessedEventTimestamp, timestamp)

        let flags = NSEvent.ModifierFlags(rawValue: modifierFlagsRaw)

        // When Accessibility is not granted, global `.keyDown` events are not delivered by macOS;
        // refuse global standalone triggers so Ctrl+C / Ctrl+Tab never falsely look like bare Ctrl taps.
        if !isLocal && !monitorsComplete {
            if !flags.intersection([.option, .control, .shift, .command, .function]).isEmpty {
                notifyPermissionHintThrottled("accessibility")
            }
            return
        }

        let relevant = flags.intersection([.option, .control, .shift, .command, .function])
        let hoverFlag = targetModifierFlag()
        let doubleTapFlag = doubleTapModifierFlag()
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

        if relevant.isEmpty {
            activeModifierKeyCodes.removeAll()
        } else if let keyFlag = Self.modifierFlag(forKeyCode: kc) {
            if !relevant.contains(keyFlag) {
                activeModifierKeyCodes.remove(kc)
            } else if activeModifierKeyCodes.contains(kc) {
                activeModifierKeyCodes.remove(kc)
                chordBlockedUntilAllReleased = true
                lastCleanDoubleTapReleaseAt = .distantPast
                if isTriggerDown || isDoubleTapCandidateDown { markGestureDirty() }
            } else {
                activeModifierKeyCodes.insert(kc)
            }
        }

        let multiplePhysicalModifiers = activeModifierKeyCodes.count > 1
        let isOnlyHoverKey = hoverEnabled && (relevant == hoverFlag)
        let isOnlyDoubleTapKey = (doubleTapFlag != nil && relevant == doubleTapFlag)
        let isCleanSingleTrackedModifier = !relevant.isEmpty && !multiplePhysicalModifiers && (isOnlyHoverKey || isOnlyDoubleTapKey)

        let switchedHoverPhysical: Bool
        if isTriggerDown, let phys = triggerPhysicalKeyCode {
            switchedHoverPhysical = !activeModifierKeyCodes.contains(phys)
        } else {
            switchedHoverPhysical = false
        }
        let switchedDoubleTapPhysical: Bool
        if isDoubleTapCandidateDown, let phys = doubleTapPhysicalKeyCode {
            switchedDoubleTapPhysical = !activeModifierKeyCodes.contains(phys)
        } else {
            switchedDoubleTapPhysical = false
        }

        if !relevant.isEmpty && (!isCleanSingleTrackedModifier || switchedHoverPhysical || switchedDoubleTapPhysical) {
            chordBlockedUntilAllReleased = true
            lastCleanDoubleTapReleaseAt = .distantPast
            if isTriggerDown || isDoubleTapCandidateDown {
                markGestureDirty()
            }
        }

        // All modifiers released
        if relevant.isEmpty {
            let wasHoverDown = isTriggerDown
            let wasDoubleTapDown = isDoubleTapCandidateDown
            defer {
                triggerPhysicalKeyCode = nil
                doubleTapPhysicalKeyCode = nil
                if activeOrdinaryKeyCodes.isEmpty {
                    chordBlockedUntilAllReleased = false
                }
                syncMouseMoveMonitors()
            }

            var firedDoubleTap = false
            if wasDoubleTapDown {
                firedDoubleTap = handleDoubleTapCandidateRelease()
            }
            if wasHoverDown {
                if firedDoubleTap {
                    cancelHoverWithoutLookup()
                } else {
                    handleTriggerRelease()
                }
            }
            return
        }

        // Start a fresh standalone gesture ONLY from clean idle state
        if prev.isEmpty
            && activeOrdinaryKeyCodes.isEmpty
            && activeModifierKeyCodes.count == 1
            && !chordBlockedUntilAllReleased {
            let physicalCode = activeModifierKeyCodes.first

            if isOnlyDoubleTapKey && !isDoubleTapCandidateDown {
                isDoubleTapCandidateDown = true
                doubleTapPhysicalKeyCode = physicalCode
                doubleTapPressTime = Date()
                doubleTapDirty = false
            }

            if isOnlyHoverKey && !isTriggerDown {
                // Cancel any pending tapSingle delayed lookup or delayed hold-dismiss before starting new press
                hoverDebounceTask?.cancel()
                hoverDebounceTask = nil
                holdDismissTask?.cancel()
                holdDismissTask = nil
                isAwaitingDelayedHoldDismiss = false

                isTriggerDown = true
                triggerPhysicalKeyCode = physicalCode
                gestureDirty = false
                lastTriggerPressTime = Date()
                lastLookedUpText = ""
                syncMouseMoveMonitors()

                // Strictly exceed `doubleTapMaxHoldSeconds` (280ms) when hover & double-tap share the same key
                // so quick double-taps never fire a premature screen capture or OCR pass.
                let holdDelayMs: Int
                if isOnlineEngine {
                    holdDelayMs = sharesHoverAndDoubleTapKey ? 340 : 260
                } else {
                    holdDelayMs = sharesHoverAndDoubleTapKey ? 310 : 180
                }

                switch triggerMode {
                case .holdContinuous:
                    scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: holdDelayMs)
                case .tapSingle:
                    break
                case .shortPressSticky:
                    scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: max(holdDelayMs, 310))
                }
            }
            return
        }

        // Handle early release of tracked key while another modifier remains pressed
        if isDoubleTapCandidateDown, let dtFlag = doubleTapFlag, (!relevant.contains(dtFlag) || switchedDoubleTapPhysical) {
            isDoubleTapCandidateDown = false
            doubleTapPhysicalKeyCode = nil
            doubleTapDirty = false
            lastCleanDoubleTapReleaseAt = .distantPast
        }
        if isTriggerDown && (!relevant.contains(hoverFlag) || switchedHoverPhysical) {
            handleTriggerRelease()
            syncMouseMoveMonitors()
        }
    }

    private func handleDoubleTapCandidateRelease() -> Bool {
        let wasDirty = doubleTapDirty || chordBlockedUntilAllReleased || !activeOrdinaryKeyCodes.isEmpty
        let now = Date()
        let heldDuration = now.timeIntervalSince(doubleTapPressTime)
        isDoubleTapCandidateDown = false
        doubleTapPhysicalKeyCode = nil
        doubleTapDirty = false

        guard !wasDirty, heldDuration <= Self.doubleTapMaxHoldSeconds else {
            lastCleanDoubleTapReleaseAt = .distantPast
            return false
        }

        let gap = now.timeIntervalSince(lastCleanDoubleTapReleaseAt)
        if gap > 0 && gap <= Self.doubleTapMaxGapSeconds {
            lastCleanDoubleTapReleaseAt = .distantPast
            cancelHoverWithoutLookup()
            onDoubleTapCaptureTranslate?()
            return true
        }

        lastCleanDoubleTapReleaseAt = now
        return false
    }

    private func cancelHoverWithoutLookup() {
        isTriggerDown = false
        triggerPhysicalKeyCode = nil
        gestureDirty = false
        hoverDebounceTask?.cancel()
        hoverDebounceTask = nil
        holdDismissTask?.cancel()
        holdDismissTask = nil
        isAwaitingDelayedHoldDismiss = false
        lastLookedUpText = ""
        if let sid = activeHoverSessionID {
            activeHoverSessionID = nil
            onHoverDismissRequested?(sid)
        }
        syncMouseMoveMonitors()
    }

    private func scheduleHoldDismiss(for sessionID: UUID) {
        holdDismissTask?.cancel()
        holdDismissTask = nil
        let delay = hoverDismissDelaySeconds
        guard delay > 0.01 else {
            isAwaitingDelayedHoldDismiss = false
            if activeHoverSessionID == sessionID {
                activeHoverSessionID = nil
                onHoverDismissRequested?(sessionID)
            }
            syncMouseMoveMonitors()
            return
        }
        if isPointInsideActivePopup?(NSEvent.mouseLocation) == true {
            // Cursor is already inside the translation card (e.g. saving vocabulary): keep visible until cursor leaves
            return
        }
        holdDismissTask = Task { @MainActor [weak self] in
            let ms = Int((delay * 1000.0).rounded())
            try? await Task.sleep(for: .milliseconds(ms))
            guard !Task.isCancelled, let self else { return }
            guard !self.isTriggerDown, self.isAwaitingDelayedHoldDismiss, self.activeHoverSessionID == sessionID else {
                return
            }
            if self.isPointInsideActivePopup?(NSEvent.mouseLocation) == true {
                self.holdDismissTask = nil
                return
            }
            self.holdDismissTask = nil
            self.isAwaitingDelayedHoldDismiss = false
            self.activeHoverSessionID = nil
            self.syncMouseMoveMonitors()
            self.onHoverDismissRequested?(sessionID)
        }
    }

    private func handleTriggerRelease() {
        let wasDirty = gestureDirty || chordBlockedUntilAllReleased || !activeOrdinaryKeyCodes.isEmpty
        let heldDuration = Date().timeIntervalSince(lastTriggerPressTime)
        isTriggerDown = false
        triggerPhysicalKeyCode = nil
        gestureDirty = false

        switch triggerMode {
        case .holdContinuous:
            hoverDebounceTask?.cancel()
            hoverDebounceTask = nil
            lastLookedUpText = ""
            if let sid = activeHoverSessionID {
                if hoverDismissDelaySeconds <= 0.01 {
                    holdDismissTask?.cancel()
                    holdDismissTask = nil
                    isAwaitingDelayedHoldDismiss = false
                    activeHoverSessionID = nil
                    onHoverDismissRequested?(sid)
                } else {
                    isAwaitingDelayedHoldDismiss = true
                    scheduleHoldDismiss(for: sid)
                }
            }
            syncMouseMoveMonitors()

        case .tapSingle:
            if !wasDirty && heldDuration <= 0.55 {
                lastLookedUpText = ""
                // Delay single-tap lookup slightly when sharing the same key with double-tap capture
                let delay = sharesHoverAndDoubleTapKey ? 340 : 10
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: delay)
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
                let delay = sharesHoverAndDoubleTapKey ? 340 : 10
                scheduleHoverLookup(at: NSEvent.mouseLocation, delayMs: delay)
            }
        }
    }

    private func handleMouseMoved() {
        let current = NSEvent.mouseLocation
        if hoverEnabled && isTriggerDown && !gestureDirty && !chordBlockedUntilAllReleased && triggerMode == .holdContinuous {
            let moved = hypot(current.x - lastLookupPoint.x, current.y - lastLookupPoint.y)
            let moveThreshold: CGFloat = isOnlineEngine ? 24 : 18
            let moveDebounceMs = isOnlineEngine ? 280 : 160
            if moved > moveThreshold {
                scheduleHoverLookup(at: current, delayMs: moveDebounceMs)
            }
        } else if hoverEnabled && !isTriggerDown && isAwaitingDelayedHoldDismiss, let sid = activeHoverSessionID {
            if isPointInsideActivePopup?(current) == true {
                // Pause auto-dismiss while pointer interacts with the card (e.g. clicking Save Vocabulary / Speak / Copy)
                holdDismissTask?.cancel()
                holdDismissTask = nil
            } else if holdDismissTask == nil {
                scheduleHoldDismiss(for: sid)
            }
        } else if hoverEnabled && !isTriggerDown && triggerMode == .shortPressSticky, let sid = activeHoverSessionID {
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
            guard !Task.isCancelled, let self, self.hoverEnabled, !self.gestureDirty, !self.chordBlockedUntilAllReleased else { return }
            if self.shouldSuppressTriggers?() == true { return }
            if self.triggerMode == .holdContinuous && !self.isTriggerDown {
                return
            }
            self.lastLookupPoint = point
            await self.performLookup(at: point, sessionID: sessionID)
        }
    }

    private func performLookup(at point: CGPoint, sessionID: UUID) async {
        guard !Task.isCancelled, hoverEnabled, !gestureDirty, !chordBlockedUntilAllReleased else { return }
        if shouldSuppressTriggers?() == true { return }
        if triggerMode == .holdContinuous && !isTriggerDown { return }

        // Only prefer AX selection when it is newly selected (never let a stale selection hijack hover OCR elsewhere!)
        if preferSelectedText,
           let selected = await Self.extractAXSelectedTextAsync(),
           !selected.isEmpty,
           selected != lastConsumedAXSelection {
            guard !Task.isCancelled, hoverEnabled, !gestureDirty, !chordBlockedUntilAllReleased else { return }
            if triggerMode == .holdContinuous && !isTriggerDown { return }
            lastConsumedAXSelection = selected
            lastLookedUpText = selected
            activeHoverSessionID = sessionID
            syncMouseMoveMonitors()
            onHoverLookupText?(selected, point, sessionID)
            return
        }

        do {
            let captured = try await ScreenCaptureEngine.shared.captureRegionAround(appKitPoint: point)
            guard !Task.isCancelled, hoverEnabled, !gestureDirty, !chordBlockedUntilAllReleased else { return }
            if triggerMode == .holdContinuous && !isTriggerDown { return }

            let normX = (point.x - captured.regionInAppKit.minX) / max(1, captured.regionInAppKit.width)
            let normY = (point.y - captured.regionInAppKit.minY) / max(1, captured.regionInAppKit.height)
            let normalizedCursor = CGPoint(x: min(1, max(0, normX)), y: min(1, max(0, normY)))

            if let hit = try await VisionOCREngine.shared.recognizeNearCursor(
                image: captured.image,
                normalizedCursor: normalizedCursor,
                preferredLanguages: preferredOCRLanguages
            ) {
                guard !Task.isCancelled, hoverEnabled, !gestureDirty, !chordBlockedUntilAllReleased else { return }
                if triggerMode == .holdContinuous && !isTriggerDown { return }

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

    private func doubleTapModifierFlag() -> NSEvent.ModifierFlags? {
        switch doubleTapCaptureKey {
        case .disabled: return nil
        case .control: return .control
        case .option: return .option
        case .shift: return .shift
        case .command: return .command
        }
    }

    private static func modifierFlag(forKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch keyCode {
        case 58, 61: return .option
        case 59, 62: return .control
        case 56, 60: return .shift
        case 55, 54: return .command
        case 63, 179: return .function
        default: return nil
        }
    }

    // MARK: - Non-Isolated Global Event Monitor Bridges (Zero Swift 6 MainActor Assertions on Raw Callbacks)

    private nonisolated static func addGlobalFlagsMonitor(
        handler: @escaping @Sendable (UInt, UInt16, TimeInterval) -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
            handler(event.modifierFlags.rawValue, event.keyCode, event.timestamp)
        }
    }

    private nonisolated static func addGlobalKeyMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @Sendable (UInt16, TimeInterval) -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: mask) { event in
            handler(event.keyCode, event.timestamp)
        }
    }

    private nonisolated static func addGlobalSimpleMonitor(
        matching mask: NSEvent.EventTypeMask,
        handler: @escaping @Sendable () -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in
            handler()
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
        let axElement = unsafeDowncast(focusedElement, to: AXUIElement.self)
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
