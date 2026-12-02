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
    nonisolated public static let finderExtensionBundleID = OclixIPC.finderExtensionBundleIdentifier

    @Published public var snapshot = PermissionSnapshot()
    @Published public var lastFinderExtensionError: String?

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

    @discardableResult
    public func attemptEnableFinderExtension() async -> (succeeded: Bool, error: String?) {
        let appexPath = Bundle.main.builtInPlugInsURL?
            .appendingPathComponent("OclixFinderSync.appex").path

        let result: (Bool, String?) = await Task.detached {
            var errors: [String] = []
            if let path = appexPath, FileManager.default.fileExists(atPath: path) {
                do {
                    let addRes = try ProcessRunner.run(
                        executablePath: "/usr/bin/pluginkit",
                        arguments: ["-a", path],
                        timeoutSeconds: 10
                    )
                    if addRes.terminationStatus != 0 {
                        errors.append(addRes.stderrString.isEmpty ? "pluginkit -a failed (\(addRes.terminationStatus))" : addRes.stderrString)
                    }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }

            do {
                let enableRes = try ProcessRunner.run(
                    executablePath: "/usr/bin/pluginkit",
                    arguments: ["-e", "use", "-i", PermissionManager.finderExtensionBundleID],
                    timeoutSeconds: 10
                )
                if enableRes.terminationStatus != 0 {
                    errors.append(enableRes.stderrString.isEmpty ? "pluginkit -e failed (\(enableRes.terminationStatus))" : enableRes.stderrString)
                }
            } catch {
                errors.append(error.localizedDescription)
            }

            return (errors.isEmpty, errors.isEmpty ? nil : errors.joined(separator: "; "))
        }.value

        await refreshAll()
        let finalOK = result.0 && snapshot.finderExtensionEnabled
        lastFinderExtensionError = finalOK ? nil : (result.1 ?? "FinderSync extension was not enabled by macOS.")
        return (finalOK, lastFinderExtensionError)
    }

    public func checkFinderExtensionEnabled() async -> Bool {
        await Task.detached {
            do {
                let res = try ProcessRunner.run(
                    executablePath: "/usr/bin/pluginkit",
                    arguments: ["-m", "-v", "-i", PermissionManager.finderExtensionBundleID],
                    timeoutSeconds: 10
                )
                guard res.terminationStatus == 0 else { return false }
                return res.stdoutString
                    .components(separatedBy: .newlines)
                    .contains { line in
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        return trimmed.hasPrefix("+") && trimmed.contains(PermissionManager.finderExtensionBundleID)
                    }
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
