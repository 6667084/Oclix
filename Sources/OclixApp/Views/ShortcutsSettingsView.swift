import AppKit
import Carbon
import OclixCore
import SwiftUI

/// Owns the active local keyDown monitor + app-resign observer outside SwiftUI view structs so closing
/// a non-released NSWindow (`isReleasedWhenClosed = false`) removes the monitor synchronously with zero race.
@MainActor
private final class ShortcutCaptureSession: ObservableObject {
    @Published var recordingAction: ShortcutAction? = nil
    @Published var invalidAttemptMessage: String? = nil
    @Published var invalidAttemptAction: ShortcutAction? = nil

    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var onDidEnd: (() -> Void)?

    func start(
        action: ShortcutAction,
        language: AppLanguage,
        onWillStart: () -> Void,
        onDidEnd: @escaping () -> Void,
        onCaptured: @escaping (KeyCombo) -> Void
    ) {
        stop(notifyResume: false)
        invalidAttemptMessage = nil
        invalidAttemptAction = nil
        self.onDidEnd = onDidEnd
        onWillStart()
        recordingAction = action

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recordingAction == action else { return event }
            if event.keyCode == 53 { // ESC cancels recording
                self.stop(notifyResume: true)
                return nil
            }
            let mods = GlobalShortcutManager.carbonModifiers(from: event.modifierFlags)
            let candidate = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
            guard candidate.isValidGlobalShortcut else {
                self.invalidAttemptAction = action
                self.invalidAttemptMessage = L10n.tr("shortcut.invalid_bare_key", language: language)
                return nil
            }
            self.invalidAttemptMessage = nil
            self.invalidAttemptAction = nil
            // Detach monitor & update state before invoking callbacks to prevent re-entrancy
            self.stop(notifyResume: false)
            onCaptured(candidate)
            onDidEnd()
            return nil
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.recordingAction != nil else { return }
                self.stop(notifyResume: true)
            }
        }
    }

    func stop(notifyResume: Bool) {
        if let mon = keyMonitor {
            NSEvent.removeMonitor(mon)
            keyMonitor = nil
        }
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
        let wasRecording = (recordingAction != nil)
        recordingAction = nil
        let resumeHandler = onDidEnd
        onDidEnd = nil
        if notifyResume && wasRecording {
            resumeHandler?()
        }
    }

    func clearInvalidMessage(for action: ShortcutAction) {
        if invalidAttemptAction == action {
            invalidAttemptAction = nil
            invalidAttemptMessage = nil
        }
    }
}

public struct ShortcutsSettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject public var router: WindowRouter
    @ObservedObject private var shortcutManager = GlobalShortcutManager.shared
    @StateObject private var captureSession = ShortcutCaptureSession()
    @State private var closeHandlerToken: UUID? = nil

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        let internalDuplicates = ShortcutConflictDetector.internalConflicts(in: coordinator.settings.shortcuts)
        Form {
            if shortcutManager.handlerInstallStatus != noErr {
                Section {
                    Label(
                        L10n.tr("shortcut.handler_failed", language: lang, Int(shortcutManager.handlerInstallStatus)),
                        systemImage: "exclamationmark.octagon.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                }
            }

            Section {
                ForEach(ShortcutAction.allCases) { action in
                    ShortcutRowView(
                        action: action,
                        combo: coordinator.settings.shortcuts[action],
                        duplicateActions: internalDuplicates[action] ?? [],
                        registrationError: shortcutManager.registrationFailures[action],
                        language: lang,
                        isRecording: captureSession.recordingAction == action,
                        invalidAttemptMessage: captureSession.invalidAttemptAction == action ? captureSession.invalidAttemptMessage : nil,
                        onToggleRecord: {
                            if captureSession.recordingAction == action {
                                captureSession.stop(notifyResume: true)
                            } else {
                                captureSession.start(
                                    action: action,
                                    language: lang,
                                    onWillStart: { GlobalShortcutManager.shared.pauseForRecording() },
                                    onDidEnd: { GlobalShortcutManager.shared.resumeAfterRecording(desiredShortcuts: activeShortcutMap()) },
                                    onCaptured: { combo in
                                        coordinator.updateSettings { $0.shortcuts[action] = combo }
                                    }
                                )
                            }
                        },
                        onClear: {
                            if captureSession.recordingAction != nil {
                                captureSession.stop(notifyResume: true)
                            }
                            captureSession.clearInvalidMessage(for: action)
                            coordinator.updateSettings { $0.shortcuts.removeValue(forKey: action) }
                        }
                    )
                }

                HStack {
                    Spacer()
                    Button(L10n.tr("shortcut.reset", language: lang)) {
                        captureSession.stop(notifyResume: true)
                        coordinator.updateSettings {
                            $0.shortcuts = OclixSettings.defaultShortcuts
                            $0.translation.hoverTriggerKey = .control
                            $0.translation.captureTranslateDoubleTapKey = .control
                        }
                    }
                    .controlSize(.small)
                }
            }

            Section(L10n.tr("shortcut.modifier_gestures", language: lang)) {
                Picker(L10n.tr("shortcut.hover_key", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.hoverTriggerKey },
                    set: { val in coordinator.updateSettings { $0.translation.hoverTriggerKey = val } }
                )) {
                    ForEach(HoverTriggerKey.allCases) { k in
                        Text(k.displayName).tag(k)
                    }
                }

                Picker(L10n.tr("trans.double_tap_capture", language: lang), selection: Binding(
                    get: { coordinator.settings.translation.captureTranslateDoubleTapKey },
                    set: { val in coordinator.updateSettings { $0.translation.captureTranslateDoubleTapKey = val } }
                )) {
                    ForEach(DoubleTapModifierKey.allCases) { key in
                        Text(key.displayName(language: lang)).tag(key)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let session = captureSession
            closeHandlerToken = router.registerCloseHandler {
                session.stop(notifyResume: true)
            }
        }
        .onDisappear {
            router.unregisterCloseHandler(closeHandlerToken)
            closeHandlerToken = nil
            let wasRecording = (captureSession.recordingAction != nil)
            captureSession.stop(notifyResume: false)
            if wasRecording {
                let desired = activeShortcutMap()
                Task { @MainActor in
                    GlobalShortcutManager.shared.resumeAfterRecording(desiredShortcuts: desired)
                }
            }
        }
    }

    private func activeShortcutMap() -> [ShortcutAction: KeyCombo] {
        var active: [ShortcutAction: KeyCombo] = [:]
        for (action, combo) in coordinator.settings.shortcuts {
            switch action {
            case .captureOCR, .clipboardOCR:
                if coordinator.settings.enableOCRModule { active[action] = combo }
            case .captureTranslate, .selectionTranslate, .toggleHoverTranslate:
                if coordinator.settings.enableTranslationModule { active[action] = combo }
            case .unifiedCapture:
                active[action] = combo
            }
        }
        return active
    }
}

private struct ShortcutRowView: View {
    let action: ShortcutAction
    let combo: KeyCombo?
    let duplicateActions: [ShortcutAction]
    let registrationError: OSStatus?
    let language: AppLanguage
    let isRecording: Bool
    let invalidAttemptMessage: String?
    let onToggleRecord: () -> Void
    let onClear: () -> Void

    var body: some View {
        let actionTitle = L10n.tr(action.localizationKey, language: language)
        let keyLabel = isRecording
            ? L10n.tr("shortcut.recording", language: language)
            : (combo?.displayString ?? L10n.tr("shortcut.unassigned", language: language))

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(actionTitle)
                Spacer()
                Button(action: onToggleRecord) {
                    Text(keyLabel)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(combo == nil && !isRecording ? .secondary : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            isRecording ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(actionTitle), \(keyLabel)")
                .accessibilityHint(L10n.tr("shortcut.record", language: language))

                if combo != nil && !isRecording {
                    Button(action: onClear) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(actionTitle) \(L10n.tr("shortcut.clear", language: language))")
                    .help(L10n.tr("shortcut.clear", language: language))
                }
            }

            if let invalidMsg = invalidAttemptMessage {
                Label(invalidMsg, systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !duplicateActions.isEmpty {
                let names = duplicateActions.map { L10n.tr($0.localizationKey, language: language) }.joined(separator: ", ")
                Label(L10n.tr("shortcut.internal_conflict", language: language, names), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let combo, let conflict = combo.knownExternalConflict(language: language) {
                Label(
                    L10n.tr("shortcut.conflict_warning", language: language, conflict),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            if let errCode = registrationError {
                Label(
                    localizedRegistrationError(errCode),
                    systemImage: "exclamationmark.octagon.fill"
                )
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
    }

    private func localizedRegistrationError(_ code: OSStatus) -> String {
        if code == OSStatus(paramErr) {
            return L10n.tr("shortcut.invalid_bare_key", language: language)
        }
        return L10n.tr("shortcut.register_failed", language: language, Int(code))
    }
}
