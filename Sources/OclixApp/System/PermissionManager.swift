import AppKit
import ApplicationServices
import Foundation
import OclixCore

public struct PermissionSnapshot: Sendable {
    public var screenRecordingGranted: Bool
    public var accessibilityGranted: Bool
    public var finderExtensionEnabled: Bool
    public var zhEnTranslationStatus: LanguagePackStatus

    public init(
        screenRecordingGranted: Bool = false,
        accessibilityGranted: Bool = false,
        finderExtensionEnabled: Bool = false,
        zhEnTranslationStatus: LanguagePackStatus = .downloadable
    ) {
        self.screenRecordingGranted = screenRecordingGranted
        self.accessibilityGranted = accessibilityGranted
        self.finderExtensionEnabled = finderExtensionEnabled
        self.zhEnTranslationStatus = zhEnTranslationStatus
    }
}

@MainActor
public final class PermissionManager: ObservableObject {
    public static let shared = PermissionManager()
    nonisolated public static let finderExtensionBundleID = "io.github.6667084.oclix.FinderSync"

    @Published public var snapshot = PermissionSnapshot()

    private init() {}

    public func refreshAll() async {
        let screen = CGPreflightScreenCaptureAccess()
        let ax = AXIsProcessTrusted()
        let finderExt = await checkFinderExtensionEnabled()
        let langPack = await AppleTranslationBridge.shared.checkAvailability(sourceCode: "en", targetCode: "zh-Hans")

        snapshot = PermissionSnapshot(
            screenRecordingGranted: screen,
            accessibilityGranted: ax,
            finderExtensionEnabled: finderExt,
            zhEnTranslationStatus: langPack
        )
    }

    public func openScreenRecordingSettings() {
        CGRequestScreenCaptureAccess()
        openSettingsURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    public func openAccessibilitySettings() {
        let promptKey = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        openSettingsURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    public func openFinderExtensionSettings() {
        openSettingsURL("x-apple.systempreferences:com.apple.ExtensionsPreferences")
    }

    public func openTranslationLanguageSettings() {
        openSettingsURL("x-apple.systempreferences:com.apple.Localization-Settings.extension")
    }

    public func attemptEnableFinderExtension() async {
        await Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            proc.arguments = ["-e", "use", "-i", PermissionManager.finderExtensionBundleID]
            try? proc.run()
            proc.waitUntilExit()
        }.value
        await refreshAll()
    }

    private func checkFinderExtensionEnabled() async -> Bool {
        await Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            proc.arguments = ["-m", "-v", "-i", PermissionManager.finderExtensionBundleID]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            do {
                try proc.run()
                proc.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""
                return output.contains("+\t") || output.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("+")
            } catch {
                return false
            }
        }.value
    }

    private func openSettingsURL(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
