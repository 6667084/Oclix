import AppKit
import ApplicationServices
import Darwin
import FinderSync
import Foundation
import OclixCore
import Security

public enum FinderExtensionStatus: Sendable, Equatable {
    case enabled(path: String)
    case pathMismatch(activePath: String, expectedPath: String)
    case registeredDisabled(path: String)
    case notRegistered
    case notBundled

    public var isReady: Bool {
        if case .enabled = self { return true }
        return false
    }
}

public struct SystemEnvironmentSnapshot: Sendable, Equatable {
    public var macOSVersionString: String
    public var architectureDisplay: String
    public var appVersion: String
    public var appBundlePath: String
    public var isInstalledInApplications: Bool
    public var isRunningFromAppBundle: Bool
    public var socketPath: String
    public var socketPathBytes: Int
    public var socketPathValid: Bool
    public var registeredExtensionPaths: [String]
    public var hasStableCodeIdentity: Bool

    public init(
        macOSVersionString: String = ProcessInfo.processInfo.operatingSystemVersionString,
        architectureDisplay: String = OclixVersion.currentArchitectureDisplayName,
        appVersion: String = OclixVersion.current,
        appBundlePath: String = Bundle.main.bundleURL.resolvingSymlinksInPath().path,
        isInstalledInApplications: Bool = false,
        isRunningFromAppBundle: Bool = false,
        socketPath: String = OclixIPC.defaultSocketPath(),
        socketPathBytes: Int = 0,
        socketPathValid: Bool = true,
        registeredExtensionPaths: [String] = [],
        hasStableCodeIdentity: Bool = false
    ) {
        self.macOSVersionString = macOSVersionString
        self.architectureDisplay = architectureDisplay
        self.appVersion = appVersion
        self.appBundlePath = appBundlePath
        self.isInstalledInApplications = isInstalledInApplications
        self.isRunningFromAppBundle = isRunningFromAppBundle
        self.socketPath = socketPath
        self.socketPathBytes = socketPathBytes
        self.socketPathValid = socketPathValid
        self.registeredExtensionPaths = registeredExtensionPaths
        self.hasStableCodeIdentity = hasStableCodeIdentity
    }
}

public struct PermissionSnapshot: Sendable, Equatable {
    public var screenRecordingGranted: Bool
    public var accessibilityGranted: Bool
    public var fullDiskAccessGranted: Bool
    public var finderExtensionEnabled: Bool
    public var finderExtensionStatus: FinderExtensionStatus
    public var zhEnTranslationStatus: LanguagePackStatus
    public var checkedLanguagePair: (source: String, target: String)
    public var hasCompletedInitialCheck: Bool

    public init(
        screenRecordingGranted: Bool = false,
        accessibilityGranted: Bool = false,
        fullDiskAccessGranted: Bool = false,
        finderExtensionEnabled: Bool = false,
        finderExtensionStatus: FinderExtensionStatus = .notRegistered,
        zhEnTranslationStatus: LanguagePackStatus = .downloadable,
        checkedLanguagePair: (source: String, target: String) = ("en", "zh-Hans"),
        hasCompletedInitialCheck: Bool = false
    ) {
        self.screenRecordingGranted = screenRecordingGranted
        self.accessibilityGranted = accessibilityGranted
        self.fullDiskAccessGranted = fullDiskAccessGranted
        self.finderExtensionEnabled = finderExtensionEnabled
        self.finderExtensionStatus = finderExtensionStatus
        self.zhEnTranslationStatus = zhEnTranslationStatus
        self.checkedLanguagePair = checkedLanguagePair
        self.hasCompletedInitialCheck = hasCompletedInitialCheck
    }

    public static func == (lhs: PermissionSnapshot, rhs: PermissionSnapshot) -> Bool {
        lhs.screenRecordingGranted == rhs.screenRecordingGranted
            && lhs.accessibilityGranted == rhs.accessibilityGranted
            && lhs.fullDiskAccessGranted == rhs.fullDiskAccessGranted
            && lhs.finderExtensionEnabled == rhs.finderExtensionEnabled
            && lhs.finderExtensionStatus == rhs.finderExtensionStatus
            && lhs.zhEnTranslationStatus == rhs.zhEnTranslationStatus
            && lhs.checkedLanguagePair.source == rhs.checkedLanguagePair.source
            && lhs.checkedLanguagePair.target == rhs.checkedLanguagePair.target
            && lhs.hasCompletedInitialCheck == rhs.hasCompletedInitialCheck
    }
}

@MainActor
public final class PermissionManager: ObservableObject {
    public static let shared = PermissionManager()
    nonisolated public static let finderExtensionBundleID = OclixIPC.finderExtensionBundleIdentifier

    @Published public var snapshot = PermissionSnapshot()
    @Published public var environment = SystemEnvironmentSnapshot()
    @Published public var lastFinderExtensionError: String?
    @Published public var isRefreshing = false
    @Published public var isEnablingFinderExtension = false
    @Published public var launchAtLoginState: LaunchAtLoginState = .disabled

    /// Fired when Accessibility transitions from false -> true so monitors (e.g. HoverLookupMonitor) can rebuild immediately.
    public var onAccessibilityBecameGranted: (() -> Void)?

    private var inFlightRefreshTask: Task<Void, Never>?
    private var lastRefreshCompletedAt: Date = .distantPast
    private var lastCheckedPair: (String, String) = ("en", "zh-Hans")

    private init() {
        environment = Self.collectLocalEnvironment(registeredExtensionPaths: [], hasStableCodeIdentity: false)
        launchAtLoginState = LaunchAtLoginManager.status
    }

    /// Single-flight coalesced refresh with parallel Finder extension, FDA, signing identity & Translation pack probes.
    /// Avoids redundant `@Published` mutations when values did not change so tab transitions stay stutter-free.
    public func refreshAll(
        force: Bool = false,
        translationSource: String = "en",
        translationTarget: String = "zh-Hans"
    ) async {
        while let existing = inFlightRefreshTask {
            await existing.value
            let pairChangedNow = (lastCheckedPair.0 != translationSource || lastCheckedPair.1 != translationTarget)
            if !force && !pairChangedNow {
                syncFastLocalFlags()
                return
            }
        }

        let pairChanged = (lastCheckedPair.0 != translationSource || lastCheckedPair.1 != translationTarget)
        if !force && !pairChanged && snapshot.hasCompletedInitialCheck && Date().timeIntervalSince(lastRefreshCompletedAt) < 5.0 {
            // Still update ultra-fast synchronous TCC flags without triggering unnecessary view redraws
            syncFastLocalFlags()
            return
        }

        if !isRefreshing {
            isRefreshing = true
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.isRefreshing {
                    self.isRefreshing = false
                }
                self.inFlightRefreshTask = nil
                self.lastRefreshCompletedAt = Date()
            }

            let prevAX = self.snapshot.accessibilityGranted
            let screen = CGPreflightScreenCaptureAccess()
            let ax = AXIsProcessTrusted()

            let expectedAppexPath = Bundle.main.builtInPlugInsURL?
                .appendingPathComponent("OclixFinderSync.appex")
                .resolvingSymlinksInPath().path

            async let finderProbe = Self.probeFinderExtensionOffMain(expectedAppexPath: expectedAppexPath)
            async let fdaProbe = Self.probeFullDiskAccessOffMain()
            async let identityProbe = Self.probeStableCodeIdentityOffMain()
            async let loginProbe = Task.detached(priority: .utility) { LaunchAtLoginManager.status }.value
            async let langPack = AppleTranslationBridge.shared.checkAvailability(
                sourceCode: translationSource,
                targetCode: translationTarget
            )

            let (extResult, fdaGranted, stableIdentity, loginState, packStatus) = await (
                finderProbe,
                fdaProbe,
                identityProbe,
                loginProbe,
                langPack
            )

            self.lastCheckedPair = (translationSource, translationTarget)
            if self.launchAtLoginState != loginState {
                self.launchAtLoginState = loginState
            }
            let nextEnv = Self.collectLocalEnvironment(
                registeredExtensionPaths: extResult.allPaths,
                hasStableCodeIdentity: stableIdentity
            )
            if self.environment != nextEnv {
                self.environment = nextEnv
            }
            let nextSnapshot = PermissionSnapshot(
                screenRecordingGranted: screen,
                accessibilityGranted: ax,
                fullDiskAccessGranted: fdaGranted,
                finderExtensionEnabled: extResult.status.isReady,
                finderExtensionStatus: extResult.status,
                zhEnTranslationStatus: packStatus,
                checkedLanguagePair: (translationSource, translationTarget),
                hasCompletedInitialCheck: true
            )
            if self.snapshot != nextSnapshot {
                self.snapshot = nextSnapshot
            }

            if extResult.status.isReady && self.lastFinderExtensionError != nil {
                self.lastFinderExtensionError = nil
            }
            if !prevAX && ax {
                self.onAccessibilityBecameGranted?()
            }
        }
        inFlightRefreshTask = task
        await task.value
    }

    private func syncFastLocalFlags() {
        let prevAX = snapshot.accessibilityGranted
        let screen = CGPreflightScreenCaptureAccess()
        let ax = AXIsProcessTrusted()
        if snapshot.screenRecordingGranted != screen || snapshot.accessibilityGranted != ax {
            var updated = snapshot
            updated.screenRecordingGranted = screen
            updated.accessibilityGranted = ax
            snapshot = updated
        }
        if !prevAX && ax {
            onAccessibilityBecameGranted?()
        }
    }

    public func openScreenRecordingSettings() {
        CGRequestScreenCaptureAccess()
        // Slight delay prevents System Settings window from covering the native TCC consent alert
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            _ = self.openSettingsURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
    }

    public func openAccessibilitySettings() {
        let promptKey = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            _ = self.openSettingsURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    @discardableResult
    public func openFullDiskAccessSettings() -> Bool {
        openSettingsURL("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    @discardableResult
    public func openFilesAndFoldersSettings() -> Bool {
        openSettingsURL("x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
    }

    /// Resets legacy cdhash-pinned TCC entries for Oclix so users upgrading from <= v1.4.1 can
    /// cleanly re-grant once under the new stable identifier Designated Requirement.
    public func resetStaleTCCPermissions() async -> (allCleared: Bool, anyCleared: Bool) {
        let bundleID = Bundle.main.bundleIdentifier ?? OclixIPC.hostBundleIdentifier
        let outcome: (Bool, Bool) = await Task.detached(priority: .userInitiated) {
            let services = ["ScreenCapture", "Accessibility", "SystemPolicyAllFiles"]
            var allOK = true
            var anyOK = false
            for service in services {
                if let res = try? ProcessRunner.run(
                    executablePath: "/usr/bin/tccutil",
                    arguments: ["reset", service, bundleID],
                    timeoutSeconds: 6
                ), res.terminationStatus == 0 {
                    anyOK = true
                } else {
                    allOK = false
                }
            }
            return (allOK, anyOK)
        }.value

        await refreshAll(force: true, translationSource: lastCheckedPair.0, translationTarget: lastCheckedPair.1)
        return outcome
    }

    /// Opens macOS 15 Sequoia's Finder Extension management pane using official FinderSync API first,
    /// then deep-linking to FinderSync extensions / Login Items & Extensions as reliable fallbacks.
    @discardableResult
    public func openFinderExtensionSettings() -> Bool {
        if environment.isRunningFromAppBundle {
            // Native macOS API designed specifically to reveal FinderSync extension toggles
            FIFinderSyncController.showExtensionManagementInterface()
            return true
        }
        let candidates = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.FinderSync",
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences"
        ]
        for uri in candidates {
            if openSettingsURL(uri) {
                return true
            }
        }
        return false
    }

    @discardableResult
    public func openTranslationLanguageSettings() -> Bool {
        let candidates = [
            "x-apple.systempreferences:com.apple.Localization-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.language"
        ]
        for uri in candidates {
            if openSettingsURL(uri) {
                return true
            }
        }
        return false
    }

    @discardableResult
    public func attemptEnableFinderExtension() async -> (succeeded: Bool, error: String?) {
        guard !isEnablingFinderExtension else {
            return (snapshot.finderExtensionEnabled, lastFinderExtensionError)
        }
        isEnablingFinderExtension = true
        defer { isEnablingFinderExtension = false }

        let appexPath = Bundle.main.builtInPlugInsURL?
            .appendingPathComponent("OclixFinderSync.appex")
            .resolvingSymlinksInPath().path

        let result: (Bool, String?) = await Task.detached(priority: .userInitiated) {
            guard let path = appexPath, FileManager.default.fileExists(atPath: path) else {
                return (false, "OclixFinderSync.appex is not embedded in this build (run from Oclix.app).")
            }

            // 1. Clean up stale registrations from older / duplicate install paths (e.g. Downloads or dist/)
            _ = AtomicBundleUpdater.unregisterStaleFinderExtensions(keepingAppexPath: path)

            var errors: [String] = []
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

        await refreshAll(force: true, translationSource: lastCheckedPair.0, translationTarget: lastCheckedPair.1)
        let finalOK = result.0 && snapshot.finderExtensionEnabled
        lastFinderExtensionError = finalOK ? nil : (result.1 ?? "macOS requires enabling Oclix Finder Extension manually in System Settings.")
        return (finalOK, lastFinderExtensionError)
    }

    public func checkFinderExtensionEnabled() async -> Bool {
        let expectedAppexPath = Bundle.main.builtInPlugInsURL?
            .appendingPathComponent("OclixFinderSync.appex")
            .resolvingSymlinksInPath().path
        let probe = await Self.probeFinderExtensionOffMain(expectedAppexPath: expectedAppexPath)
        return probe.status.isReady
    }

    /// Non-intrusive, read-only probe for macOS Full Disk Access using standard TCC-protected paths.
    /// Never reads or modifies any file contents; simply checks whether `open(..., O_RDONLY)` is permitted by TCC.
    private nonisolated static func probeFullDiskAccessOffMain() async -> Bool {
        await Task.detached(priority: .utility) {
            let home = OclixIPC.realUserHomeDirectory()
            let probePaths = [
                "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
                "/Library/Application Support/com.apple.TCC/TCC.db",
                "\(home)/Library/Safari/Bookmarks.plist",
                "\(home)/Library/Safari/CloudTabs.db"
            ]
            for path in probePaths {
                let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
                if fd >= 0 {
                    Darwin.close(fd)
                    return true
                }
            }
            return false
        }.value
    }

    private nonisolated static func probeFinderExtensionOffMain(
        expectedAppexPath: String?
    ) async -> (status: FinderExtensionStatus, allPaths: [String]) {
        await Task.detached(priority: .utility) {
            let hasEmbeddedAppex = expectedAppexPath.map { FileManager.default.fileExists(atPath: $0) } ?? false

            var regs: [AtomicBundleUpdater.PluginkitRegistration] = []
            if let res = try? ProcessRunner.run(
                executablePath: "/usr/bin/pluginkit",
                arguments: ["-m", "-D", "-v", "-i", PermissionManager.finderExtensionBundleID],
                timeoutSeconds: 6
            ), res.terminationStatus == 0 {
                regs = AtomicBundleUpdater.parsePluginkitRegistrations(
                    res.stdoutString,
                    bundleID: PermissionManager.finderExtensionBundleID
                )
            }

            let allPaths = regs.map(\.path)
            guard hasEmbeddedAppex, let expected = expectedAppexPath else {
                // Running outside a bundled .app (e.g. `swift run`)
                if let enabledReg = regs.first(where: { $0.isEnabled }) {
                    return (.pathMismatch(activePath: enabledReg.path, expectedPath: "(swift run / non-.app)"), allPaths)
                }
                return (.notBundled, allPaths)
            }

            let canonicalExpected = URL(fileURLWithPath: expected).resolvingSymlinksInPath().path
            let matchingReg = regs.first {
                URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == canonicalExpected
            }
            let otherEnabledReg = regs.first {
                $0.isEnabled && URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path != canonicalExpected
            }

            if let matched = matchingReg, matched.isEnabled {
                return (.enabled(path: matched.path), allPaths)
            }
            if let other = otherEnabledReg {
                return (.pathMismatch(activePath: other.path, expectedPath: canonicalExpected), allPaths)
            }
            if let matched = matchingReg {
                return (.registeredDisabled(path: matched.path), allPaths)
            }
            // Fallback to native FinderSync API when pluginkit DB hasn't flushed yet
            if FIFinderSyncController.isExtensionEnabled {
                return (.enabled(path: canonicalExpected), allPaths)
            }
            return (.notRegistered, allPaths)
        }.value
    }

    /// Checks whether the running binary's Designated Requirement is identifier/certificate-anchored
    /// (rather than per-build `cdhash`-only) so macOS TCC permissions survive future app updates.
    private nonisolated static func probeStableCodeIdentityOffMain() async -> Bool {
        await Task.detached(priority: .utility) {
            var selfCode: SecCode?
            guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else {
                return false
            }
            var staticCode: SecStaticCode?
            guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sc = staticCode else {
                return false
            }
            var req: SecRequirement?
            guard SecCodeCopyDesignatedRequirement(sc, [], &req) == errSecSuccess, let dr = req else {
                return false
            }
            var reqStr: CFString?
            guard SecRequirementCopyString(dr, [], &reqStr) == errSecSuccess, let text = reqStr as String? else {
                return false
            }
            let lower = text.lowercased()
            return lower.contains("identifier ") && !lower.contains("cdhash")
        }.value
    }

    private static func collectLocalEnvironment(
        registeredExtensionPaths: [String],
        hasStableCodeIdentity: Bool
    ) -> SystemEnvironmentSnapshot {
        let bundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let bundlePath = bundleURL.path
        let isApp = bundleURL.pathExtension.lowercased() == "app"
            && FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("Contents/Info.plist").path)
        let inApps = bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix("\(NSHomeDirectory())/Applications/")
        let sockPath = OclixIPC.defaultSocketPath()
        let sockCheck = OclixIPC.validateSocketPathLength(sockPath)

        return SystemEnvironmentSnapshot(
            macOSVersionString: ProcessInfo.processInfo.operatingSystemVersionString,
            architectureDisplay: OclixVersion.currentArchitectureDisplayName,
            appVersion: "\(OclixVersion.current) (\(OclixVersion.buildNumber))",
            appBundlePath: bundlePath,
            isInstalledInApplications: inApps,
            isRunningFromAppBundle: isApp,
            socketPath: sockPath,
            socketPathBytes: sockCheck.byteCount,
            socketPathValid: sockCheck.valid,
            registeredExtensionPaths: registeredExtensionPaths,
            hasStableCodeIdentity: hasStableCodeIdentity
        )
    }

    @discardableResult
    private func openSettingsURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
