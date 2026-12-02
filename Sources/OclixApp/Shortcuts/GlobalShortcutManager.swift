import AppKit
import Carbon
import Foundation
import OclixCore

@MainActor
public final class GlobalShortcutManager {
    public static let shared = GlobalShortcutManager()

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: ShortcutAction] = [:]
    private var nextID: UInt32 = 1

    public var onActionTriggered: ((ShortcutAction) -> Void)?

    private init() {
        installHandler()
    }

    public func register(shortcuts: [ShortcutAction: KeyCombo]) {
        unregisterAll()
        let signature = OSType(0x4F434C58) // 'OCLX'

        for (action, combo) in shortcuts {
            let id = nextID
            nextID += 1
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: signature, id: id)
            let status = RegisterEventHotKey(
                combo.keyCode,
                combo.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )
            if status == noErr, let ref = hotKeyRef {
                hotKeyRefs[id] = ref
                idToAction[id] = action
            }
        }
    }

    public func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        idToAction.removeAll()
    }

    private func installHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return noErr }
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
                if status == noErr {
                    let manager = Unmanaged<GlobalShortcutManager>.fromOpaque(userData).takeUnretainedValue()
                    let id = hotKeyID.id
                    Task { @MainActor in
                        if let action = manager.idToAction[id] {
                            manager.onActionTriggered?(action)
                        }
                    }
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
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
