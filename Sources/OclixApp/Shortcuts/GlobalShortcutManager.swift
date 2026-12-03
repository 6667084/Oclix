import AppKit
import Carbon
import Foundation
import OclixCore

@MainActor
public final class GlobalShortcutManager: ObservableObject {
    public static let shared = GlobalShortcutManager()

    private nonisolated static let hotKeySignature = OSType(0x4F434C58) // 'OCLX'

    private struct ActiveRegistration {
        let id: UInt32
        let combo: KeyCombo
        let ref: EventHotKeyRef
    }

    private var eventHandlerRef: EventHandlerRef?
    private var activeRegistrations: [ShortcutAction: ActiveRegistration] = [:]
    private var idToAction: [UInt32: ShortcutAction] = [:]
    private var nextID: UInt32 = 1
    private var pausedShortcutsBackup: [ShortcutAction: KeyCombo]?
    private var isPausedForRecording = false

    @Published public private(set) var registrationFailures: [ShortcutAction: OSStatus] = [:]
    @Published public private(set) var handlerInstallStatus: OSStatus = noErr
    public var isRecordingPaused: Bool { isPausedForRecording }
    public var onActionTriggered: ((ShortcutAction) -> Void)?

    private init() {
        installHandler()
    }

    /// Temporarily unregisters all Carbon hotkeys while the user records a new shortcut in Settings,
    /// preventing existing Oclix shortcuts from hijacking the keystroke and launching capture overlays.
    public func pauseForRecording() {
        guard !isPausedForRecording else { return }
        isPausedForRecording = true
        pausedShortcutsBackup = activeRegistrations.mapValues(\.combo)
        for (_, reg) in activeRegistrations {
            UnregisterEventHotKey(reg.ref)
        }
        activeRegistrations.removeAll()
        idToAction.removeAll()
    }

    public func resumeAfterRecording(desiredShortcuts: [ShortcutAction: KeyCombo]? = nil) {
        guard isPausedForRecording else { return }
        isPausedForRecording = false
        let toRestore = desiredShortcuts ?? pausedShortcutsBackup ?? [:]
        pausedShortcutsBackup = nil
        _ = register(shortcuts: toRestore)
    }

    /// Differentially updates global Carbon hotkeys while preserving previously working registrations
    /// when a newly edited shortcut conflicts or fails system registration.
    @discardableResult
    public func register(shortcuts: [ShortcutAction: KeyCombo]) -> [ShortcutAction: OSStatus] {
        if isPausedForRecording {
            pausedShortcutsBackup = shortcuts
            return [:]
        }
        var failures: [ShortcutAction: OSStatus] = [:]

        // 1. Unregister actions removed from active map (e.g., disabled module)
        for action in Array(activeRegistrations.keys) where shortcuts[action] == nil {
            unregister(action: action)
        }

        // 2. Detect internal duplicates up front
        let internalDups = ShortcutConflictDetector.internalConflicts(in: shortcuts)

        // 3. Apply changes per-action: skip unchanged active combos; roll back if a modified combo fails registration
        for action in ShortcutAction.allCases {
            guard let desired = shortcuts[action] else { continue }

            if internalDups[action] != nil {
                // Actively unregister conflicting duplicates so runtime behavior strictly matches UI warnings
                unregister(action: action)
                failures[action] = OSStatus(eventHotKeyExistsErr)
                continue
            }

            if let existing = activeRegistrations[action], existing.combo == desired {
                continue
            }

            guard desired.isValidGlobalShortcut else {
                unregister(action: action)
                failures[action] = OSStatus(paramErr)
                continue
            }

            // Temporarily hold previous combo so we can restore it if the new combo is already claimed by another app
            let previousCombo = activeRegistrations[action]?.combo
            if previousCombo != nil {
                unregister(action: action)
            }

            let status = registerSingle(action: action, combo: desired)
            if status != noErr {
                failures[action] = status
                // Restore previous working registration if one existed
                if let fallback = previousCombo {
                    _ = registerSingle(action: action, combo: fallback)
                }
            }
        }

        registrationFailures = failures
        return failures
    }

    public func unregisterAll() {
        isPausedForRecording = false
        pausedShortcutsBackup = nil
        for (_, reg) in activeRegistrations {
            UnregisterEventHotKey(reg.ref)
        }
        activeRegistrations.removeAll()
        idToAction.removeAll()
        nextID = 1
        registrationFailures = [:]
    }

    public func shutdown() {
        unregisterAll()
        if let ref = eventHandlerRef {
            RemoveEventHandler(ref)
            eventHandlerRef = nil
        }
    }

    private func unregister(action: ShortcutAction) {
        guard let reg = activeRegistrations.removeValue(forKey: action) else { return }
        idToAction.removeValue(forKey: reg.id)
        UnregisterEventHotKey(reg.ref)
    }

    private func registerSingle(action: ShortcutAction, combo: KeyCombo) -> OSStatus {
        let id = nextID
        nextID += 1
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: id)
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let ref = hotKeyRef {
            activeRegistrations[action] = ActiveRegistration(id: id, combo: combo, ref: ref)
            idToAction[id] = action
        }
        return status
    }

    private func installHandler() {
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var ref: EventHandlerRef?
        let status = Self.installCarbonHotKeyHandler(userData: selfPtr, outRef: &ref)
        eventHandlerRef = ref
        handlerInstallStatus = status
    }

    private nonisolated static func installCarbonHotKeyHandler(
        userData: UnsafeMutableRawPointer,
        outRef: inout EventHandlerRef?
    ) -> OSStatus {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        return InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, rawUserData -> OSStatus in
                guard let eventRef, let rawUserData else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if status == noErr, hotKeyID.signature == GlobalShortcutManager.hotKeySignature {
                    let manager = Unmanaged<GlobalShortcutManager>.fromOpaque(rawUserData).takeUnretainedValue()
                    let id = hotKeyID.id
                    Task { @MainActor in
                        manager.dispatchTriggeredHotKey(id: id)
                    }
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &outRef
        )
    }

    private func dispatchTriggeredHotKey(id: UInt32) {
        if !isPausedForRecording, let action = idToAction[id] {
            onActionTriggered?(action)
        }
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= KeyModifiers.command.rawValue }
        if flags.contains(.shift)   { result |= KeyModifiers.shift.rawValue }
        if flags.contains(.option)  { result |= KeyModifiers.option.rawValue }
        if flags.contains(.control) { result |= KeyModifiers.control.rawValue }
        return result
    }
}
