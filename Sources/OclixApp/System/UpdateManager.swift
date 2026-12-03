import AppKit
import CryptoKit
import Foundation
import OclixCore
import Security

public enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String, checkedAt: Date)
    case updateAvailable(ReleaseUpdateInfo)
    case manualUpdateAvailable(version: SemanticVersion, releasePageURL: URL, reason: String)
    case downloading(info: ReleaseUpdateInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(ReleaseUpdateInfo)
    case installingAndRestarting(ReleaseUpdateInfo)
    case failed(String, retryInfo: ReleaseUpdateInfo? = nil)

    public var availableUpdate: ReleaseUpdateInfo? {
        switch self {
        case .updateAvailable(let info),
             .downloading(let info, _, _, _),
             .verifying(let info),
             .installingAndRestarting(let info):
            return info
        case .failed(_, let retryInfo):
            return retryInfo
        default:
            return nil
        }
    }

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installingAndRestarting:
            return true
        default:
            return false
        }
    }

    public var isCancellable: Bool {
        if case .downloading = self {
            return true
        }
        return false
    }
}

public enum UpdateError: LocalizedError, Sendable {
    case invalidResponse
    case invalidProxy(String)
    case responseTooLarge
    case httpStatus(Int)
    case checksumMissingOrMalformed
    case checksumMismatch(expected: String, actual: String)
    case signatureMissingOrInvalid
    case mountFailed(String)
    case appBundleMissingInDMG
    case bundleIdentityMismatch(String)
    case codeSignatureInvalid(String)
    case selfIdentityUnavailable
    case teamIdentifierMismatch
    case unsupportedInstallLocation
    case readOnlyVolume
    case atomicSwapUnsupported
    case notWritableLocation(String)
    case copyStagingFailed(String)
    case updaterHelperMissing
    case launchHelperFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid or untrusted response from GitHub Releases."
        case .invalidProxy(let detail):
            return detail
        case .responseTooLarge:
            return "GitHub metadata/signature response exceeded maximum allowed size."
        case .httpStatus(let code):
            return "GitHub returned HTTP \(code)."
        case .checksumMissingOrMalformed:
            return "Release SHA-256 checksum file is missing or malformed."
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 checksum mismatch (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
        case .signatureMissingOrInvalid:
            return "Ed25519 publisher manifest verification failed; automatic update aborted."
        case .mountFailed(let msg):
            return "Failed to mount update DMG: \(msg)"
        case .appBundleMissingInDMG:
            return "Oclix.app was not found inside the downloaded DMG."
        case .bundleIdentityMismatch(let detail):
            return "Downloaded app bundle verification failed: \(detail)"
        case .codeSignatureInvalid(let msg):
            return "Downloaded app code signature check failed: \(msg)"
        case .selfIdentityUnavailable:
            return "Unable to inspect signing metadata of the running Oclix installation."
        case .teamIdentifierMismatch:
            return "Downloaded app signing Team ID does not match the installed app."
        case .unsupportedInstallLocation:
            return "Current binary is not running inside an installed .app bundle."
        case .readOnlyVolume:
            return "Oclix is running from a read-only disk image (e.g. DMG). Drag Oclix.app into Applications first."
        case .atomicSwapUnsupported:
            return "Current filesystem volume does not support atomic RENAME_SWAP."
        case .notWritableLocation(let path):
            return "Install directory '\(path)' is not writable by current user. Download the DMG manually from GitHub."
        case .copyStagingFailed(let msg):
            return "Failed to stage updated app bundle: \(msg)"
        case .updaterHelperMissing:
            return "Trusted internal updater binary (Contents/MacOS/cli/oclix) missing in current installation."
        case .launchHelperFailed(let msg):
            return "Failed to launch native atomic updater: \(msg)"
        case .cancelled:
            return "Update download cancelled."
        }
    }
}

/// Manages one-click GitHub Releases update checking, per-hop trusted HTTPS downloads,
/// Ed25519 v2 manifest verification (binding BOTH DMG SHA-256 AND exact embedded Oclix.app CDHashes),
/// same-volume `RENAME_SWAP` executed strictly by the currently installed trusted CLI helper
/// (ZERO root elevation, ZERO shell scripts, ZERO TOCTOU between DMG & mounted app),
/// journaled transaction recovery, and transaction-bound health-check ACK with automatic rollback.
@MainActor
public final class UpdateManager: ObservableObject {
    public static let shared = UpdateManager()

    @Published public private(set) var state: UpdateState = .idle {
        didSet {
            if oldValue.availableUpdate?.version != state.availableUpdate?.version {
                onUpdateAvailabilityChanged?()
            }
        }
    }
    @Published public private(set) var lastCheckedAt: Date?

    public var onUpdateAvailabilityChanged: (() -> Void)?
    /// Supplies the active global network proxy configuration (configured in Settings → General).
    public var networkProxyProvider: (@MainActor () -> NetworkProxyConfig)?

    private var activeNetworkProxy: NetworkProxyConfig {
        networkProxyProvider?() ?? NetworkProxyConfig()
    }

    private var activeOperationID = UUID()
    private var activeTask: Task<Void, Never>?
    private var activeCheckIsUserInitiated = false
    private var activeDownloader: TrustedFileDownloader?
    private let autoCheckThrottleInterval: TimeInterval = 6 * 3600

    private init() {}

    public func scheduleStartupCheckIfEnabled(autoCheckEnabled: Bool) {
        guard autoCheckEnabled else { return }
        if let last = lastCheckedAt, Date().timeIntervalSince(last) < autoCheckThrottleInterval {
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self else { return }
            // Re-check throttle & busy state after delay in case user checked manually in the meantime
            if let last = self.lastCheckedAt, Date().timeIntervalSince(last) < self.autoCheckThrottleInterval {
                return
            }
            guard !self.state.isBusy, self.activeTask == nil else { return }
            await self.checkForUpdates(userInitiated: false)
        }
    }

    public func checkForUpdates(userInitiated: Bool, language: AppLanguage = .system) async {
        if let running = activeTask {
            // If a silent background check is already running and user clicks Check Now,
            // elevate it to visible `.checking` and await its completion instead of silently ignoring the click!
            if userInitiated && !state.isBusy {
                activeCheckIsUserInitiated = true
                state = .checking
            }
            await running.value
            return
        }
        guard !state.isBusy else { return }

        let opID = UUID()
        activeOperationID = opID
        activeCheckIsUserInitiated = userInitiated
        if userInitiated {
            state = .checking
        }

        let checkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeOperationID == opID {
                    self.activeTask = nil
                    self.activeCheckIsUserInitiated = false
                }
            }
            do {
                let release = try await self.fetchLatestRelease()
                guard !Task.isCancelled, self.activeOperationID == opID else { return }
                let now = Date()
                self.lastCheckedAt = now

                guard let currentSemVer = SemanticVersion(parsing: OclixVersion.current) else {
                    self.state = .upToDate(currentVersion: OclixVersion.current, checkedAt: now)
                    return
                }

                let outcome = UpdateAssetSelector.evaluate(
                    release: release,
                    currentVersion: currentSemVer,
                    architecture: OclixVersion.currentArchitectureIdentifier
                )
                switch outcome {
                case .upToDate:
                    self.state = .upToDate(currentVersion: OclixVersion.current, checkedAt: now)
                case .available(let info):
                    self.state = .updateAvailable(info)
                case .manualDownloadOnly(let version, let pageURL, let reason):
                    self.state = .manualUpdateAvailable(version: version, releasePageURL: pageURL, reason: reason)
                case .invalidRemoteVersion(let badTag, _):
                    if self.activeCheckIsUserInitiated {
                        self.state = .failed(L10n.tr("update.invalid_remote_version", language: language, badTag))
                    }
                }
                self.onUpdateAvailabilityChanged?()
            } catch is CancellationError {
                return
            } catch {
                guard self.activeOperationID == opID else { return }
                if self.activeCheckIsUserInitiated {
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
        activeTask = checkTask
        await checkTask.value
    }

    public func cancelOngoingUpdate() {
        // Explicit non-cancellable commit point: never cancel after `.installingAndRestarting` handoff starts
        guard state.isCancellable else { return }
        let fallbackInfo = state.availableUpdate
        activeOperationID = UUID()
        activeDownloader?.cancel()
        activeDownloader = nil
        activeTask?.cancel()
        activeTask = nil
        if let info = fallbackInfo {
            state = .updateAvailable(info)
        } else {
            state = .idle
        }
    }

    public func installUpdateAndRestart(
        _ info: ReleaseUpdateInfo,
        language: AppLanguage,
        mirrorPrefix: String = "https://gh-proxy.com/"
    ) {
        switch state {
        case .downloading, .verifying, .installingAndRestarting:
            return
        default:
            break
        }
        // Cancel any lingering background check task so user click on "Install & Restart" is never silently dropped
        activeTask?.cancel()
        activeTask = nil

        let targetAppURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        guard targetAppURL.pathExtension.lowercased() == "app",
              fm.fileExists(atPath: targetAppURL.appendingPathComponent("Contents/Info.plist").path) else {
            state = .failed(L10n.tr("update.dev_mode_unsupported", language: language), retryInfo: info)
            return
        }

        if let vals = try? targetAppURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           vals.volumeIsReadOnly == true {
            state = .failed(L10n.tr("update.read_only_volume", language: language), retryInfo: info)
            return
        }

        let parentDir = targetAppURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parentDir.path) && fm.isWritableFile(atPath: targetAppURL.path) else {
            state = .failed(L10n.tr("update.not_writable_location", language: language, parentDir.path), retryInfo: info)
            return
        }

        // Pre-check volume capability for kernel-atomic RENAME_SWAP before downloading
        guard AtomicBundleUpdater.volumeSupportsAtomicSwap(atDirectoryPath: parentDir.path) else {
            state = .failed(L10n.tr("update.swap_unsupported_volume", language: language), retryInfo: info)
            return
        }

        // Verify our currently installed trusted CLI updater helper exists before downloading
        let trustedCurrentCLI = targetAppURL.appendingPathComponent("Contents/MacOS/cli/oclix")
        guard fm.isExecutableFile(atPath: trustedCurrentCLI.path) else {
            state = .failed(UpdateError.updaterHelperMissing.localizedDescription, retryInfo: info)
            return
        }

        // Fail-closed: require valid signing metadata of running installation
        guard let selfMeta = IPCPeerAuthenticator.currentProcessSigningMetadata() else {
            state = .failed(UpdateError.selfIdentityUnavailable.localizedDescription, retryInfo: info)
            return
        }

        let opID = UUID()
        activeOperationID = opID
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runInstallPipeline(
                opID: opID,
                info: info,
                targetAppURL: targetAppURL,
                trustedCurrentCLI: trustedCurrentCLI,
                selfTeamID: selfMeta.teamID,
                mirrorPrefix: mirrorPrefix,
                language: language
            )
        }
    }

    public func preferredManualDownloadURL(for info: ReleaseUpdateInfo, mirrorPrefix: String) -> URL {
        if let mirrored = UpdateTrustPolicy.mirroredDownloadURL(for: info.dmgDownloadURL, mirrorPrefix: mirrorPrefix) {
            return mirrored
        }
        if let firstBuiltIn = UpdateTrustPolicy.defaultGitHubMirrorPrefixes.first,
           let mirrored = UpdateTrustPolicy.mirroredDownloadURL(for: info.dmgDownloadURL, mirrorPrefix: firstBuiltIn) {
            return mirrored
        }
        return info.dmgDownloadURL
    }

    private func runInstallPipeline(
        opID: UUID,
        info: ReleaseUpdateInfo,
        targetAppURL: URL,
        trustedCurrentCLI: URL,
        selfTeamID: String?,
        mirrorPrefix: String,
        language: AppLanguage
    ) async {
        let fm = FileManager.default
        let parentDir = targetAppURL.deletingLastPathComponent()
        let stagingRoot = parentDir.appendingPathComponent(".oclix-update-stage-\(UUID().uuidString.prefix(8))", isDirectory: true)
        var handoffSucceeded = false

        defer {
            if !handoffSucceeded {
                try? fm.removeItem(at: stagingRoot)
            }
            if activeOperationID == opID {
                activeDownloader = nil
                activeTask = nil
            }
        }

        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let dmgLocalURL = stagingRoot.appendingPathComponent(info.dmgAssetName)

            // 1. Download paired .sha256 and Ed25519 v2 manifest (.sig) with automatic GitHub -> Mirror fallback.
            //    Every candidate is cryptographically validated locally so mirror errors/HTML pages fail over cleanly.
            guard activeOperationID == opID else { return }
            state = .downloading(info: info, progress: 0.0, receivedBytes: 0, totalBytes: info.fileSize)

            var preferredMirrorHost: String? = nil

            let (expectedSHA, shaMirrorHost): (String, String?) = try await downloadValidatedTextWithFallback(
                originalURL: info.sha256DownloadURL,
                customMirrorPrefix: mirrorPrefix,
                preferredMirrorHost: preferredMirrorHost
            ) { text in
                guard let parsed = SHA256ChecksumParser.parseExpectedHex(
                    from: text,
                    expectedAssetName: info.dmgAssetName
                ) else {
                    throw UpdateError.checksumMissingOrMalformed
                }
                return parsed
            }
            preferredMirrorHost = shaMirrorHost

            let ((sigContent, signedManifest), sigMirrorHost): ((String, SignedReleaseManifest), String?) = try await downloadValidatedTextWithFallback(
                originalURL: info.signatureDownloadURL,
                customMirrorPrefix: mirrorPrefix,
                preferredMirrorHost: preferredMirrorHost
            ) { text in
                guard let manifest = UpdateSignatureVerifier.verifyManifest(
                    rawContent: text,
                    expectedVersion: info.version.description,
                    expectedAssetName: info.dmgAssetName,
                    expectedDMGSHA256Hex: expectedSHA
                ) else {
                    throw UpdateError.signatureMissingOrInvalid
                }
                return (text, manifest)
            }
            preferredMirrorHost = sigMirrorHost
            try Task.checkCancellation()
            guard activeOperationID == opID else { return }

            // 2 & 3. Download DMG with automatic GitHub -> Mirror fallback and immediate streaming SHA-256 verification.
            //        If a mirror returns a truncated/corrupted payload, cleanly fall over to the next candidate source.
            let actualSHA = try await downloadAndVerifyDMGWithFallback(
                opID: opID,
                info: info,
                destinationURL: dmgLocalURL,
                expectedSHA: expectedSHA,
                customMirrorPrefix: mirrorPrefix,
                preferredMirrorHost: preferredMirrorHost
            )
            guard UpdateSignatureVerifier.verifyManifest(
                rawContent: sigContent,
                expectedVersion: info.version.description,
                expectedAssetName: info.dmgAssetName,
                expectedDMGSHA256Hex: actualSHA
            ) == signedManifest else {
                throw UpdateError.signatureMissingOrInvalid
            }
            try Task.checkCancellation()
            guard activeOperationID == opID else { return }

            // 4. Mount DMG read-only, verify Info.plist, deep strict codesign, publisher-signed appCDHashes
            //    (cryptographically binding the mounted bundle to the Ed25519 manifest — ZERO DMG-swap TOCTOU!),
            //    and stage onto target volume via ditto
            let stagedAppURL = stagingRoot.appendingPathComponent("Oclix.app", isDirectory: true)
            let expectedSignedCDHashes = signedManifest.appCDHashes

            try await Task.detached(priority: .userInitiated) {
                try Self.mountVerifyAndStageApp(
                    dmgURL: dmgLocalURL,
                    expectedVersion: info.version,
                    expectedSignedCDHashes: expectedSignedCDHashes,
                    expectedTeamID: selfTeamID,
                    stagedAppURL: stagedAppURL
                )
            }.value
            try Task.checkCancellation()
            guard activeOperationID == opID else { return }

            // Remove DMG once staged bundle is verified
            try? fm.removeItem(at: dmgLocalURL)

            // 5. Copy and verify CURRENTLY INSTALLED TRUSTED CLI binary off the main thread
            let standaloneUpdater = stagingRoot.appendingPathComponent("oclix-updater")
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                guard let expectedCLIInfo = IPCPeerAuthenticator.readSigningInfo(at: trustedCurrentCLI),
                      let expectedCLIHex = expectedCLIInfo.cdHash?.map({ String(format: "%02x", $0) }).joined() else {
                    throw UpdateError.updaterHelperMissing
                }
                try fm.copyItem(at: trustedCurrentCLI, to: standaloneUpdater)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: standaloneUpdater.path)
                guard let copiedCLIInfo = IPCPeerAuthenticator.readSigningInfo(at: standaloneUpdater),
                      copiedCLIInfo.cdHash?.map({ String(format: "%02x", $0) }).joined() == expectedCLIHex else {
                    throw UpdateError.codeSignatureInvalid("Copied updater helper CDHash changed before handoff.")
                }
            }.value
            guard activeOperationID == opID else { return }

            // 6. Commit point (non-cancellable): launch detached native atomic swapper as normal user
            state = .installingAndRestarting(info)
            // Use fast cached Finder extension state to avoid a 10s pluginkit stall at the commit point
            let wasFinderEnabled = PermissionManager.shared.snapshot.finderExtensionEnabled
            guard activeOperationID == opID else { return }

            let txID = UUID().uuidString
            let helperPID = try launchDetachedNativeUpdater(
                updaterExecutable: standaloneUpdater,
                transactionID: txID,
                oldPID: ProcessInfo.processInfo.processIdentifier,
                stagedAppPath: stagedAppURL.path,
                targetAppPath: targetAppURL.path,
                stagingRootPath: stagingRoot.path,
                expectedVersion: info.version.description,
                reEnableFinderExtension: wasFinderEnabled,
                expectedSignedCDHashes: expectedSignedCDHashes,
                expectedTeamID: selfTeamID ?? ""
            )
            // Persist initial `.prepared` journal BEFORE terminating so crashes leave zero orphan staging dirs
            _ = AtomicBundleUpdater.writePreLaunchPreparedJournal(
                transactionID: txID,
                helperPID: helperPID,
                targetAppPath: targetAppURL.path,
                stagedAppPath: stagedAppURL.path,
                stagingRootPath: stagingRoot.path,
                expectedVersion: info.version.description,
                expectedCDHashes: expectedSignedCDHashes,
                reEnableFinderExtension: wasFinderEnabled
            )
            handoffSucceeded = true

            // 7. Terminate current app cleanly so trusted helper performs journaled atomic swap, health ACK & relaunch
            try? await Task.sleep(for: .milliseconds(150))
            NSApp.terminate(nil)
        } catch is CancellationError {
            if activeOperationID == opID {
                state = .updateAvailable(info)
            }
        } catch UpdateError.cancelled {
            if activeOperationID == opID {
                state = .updateAvailable(info)
            }
        } catch UpdateError.signatureMissingOrInvalid {
            if activeOperationID == opID {
                state = .failed(L10n.tr("update.signature_invalid", language: language), retryInfo: info)
            }
        } catch {
            if activeOperationID == opID {
                state = .failed(error.localizedDescription, retryInfo: info)
            }
        }
    }

    // MARK: - Per-Hop Trusted HTTPS Networking (Size-Capped)

    /// Probes live reachability of the GitHub Releases API through the given proxy configuration
    /// and returns round-trip latency in milliseconds.
    public func testGitHubConnectivity(proxy: NetworkProxyConfig) async -> Result<Int, Error> {
        let start = CFAbsoluteTimeGetCurrent()
        var req = URLRequest(url: UpdateTrustPolicy.latestReleaseAPIURL)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Oclix/\(OclixVersion.current)", forHTTPHeaderField: "User-Agent")
        do {
            _ = try await TrustedDataFetcher.fetch(
                request: req,
                maxBytes: 1_048_576,
                proxyConfig: proxy,
                urlValidator: UpdateTrustPolicy.isTrustedAPIURL
            )
            let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded()))
            return .success(elapsedMs)
        } catch {
            return .failure(error)
        }
    }

    private func fetchLatestRelease() async throws -> GitHubReleasePayload {
        var req = URLRequest(url: UpdateTrustPolicy.latestReleaseAPIURL)
        req.timeoutInterval = 15
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Oclix/\(OclixVersion.current)", forHTTPHeaderField: "User-Agent")

        let data = try await TrustedDataFetcher.fetch(
            request: req,
            maxBytes: 1_048_576,
            proxyConfig: activeNetworkProxy,
            urlValidator: UpdateTrustPolicy.isTrustedAPIURL
        )
        return try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
    }

    private func orderedCandidates(
        for originalURL: URL,
        customMirrorPrefix: String,
        preferredMirrorHost: String?
    ) -> [(url: URL, mirrorHost: String?, label: String)] {
        var candidates = UpdateTrustPolicy.candidateDownloadSources(
            for: originalURL,
            customMirrorPrefix: customMirrorPrefix,
            includeBuiltInMirrors: true
        )
        if let preferred = preferredMirrorHost?.lowercased(),
           let idx = candidates.firstIndex(where: { $0.mirrorHost?.lowercased() == preferred }),
           idx > 0 {
            let chosen = candidates.remove(at: idx)
            candidates.insert(chosen, at: 0)
        }
        return candidates
    }

    private func downloadValidatedTextWithFallback<T>(
        originalURL: URL,
        customMirrorPrefix: String,
        preferredMirrorHost: String?,
        validate: (String) throws -> T
    ) async throws -> (value: T, mirrorHost: String?) {
        let candidates = orderedCandidates(
            for: originalURL,
            customMirrorPrefix: customMirrorPrefix,
            preferredMirrorHost: preferredMirrorHost
        )
        guard !candidates.isEmpty else {
            throw UpdateError.invalidResponse
        }
        var lastError: Error = UpdateError.invalidResponse
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                let text = try await downloadTrustedText(from: candidate.url, allowedMirrorHost: candidate.mirrorHost)
                let parsed = try validate(text)
                return (parsed, candidate.mirrorHost)
            } catch is CancellationError {
                throw CancellationError()
            } catch UpdateError.invalidProxy(let msg) {
                throw UpdateError.invalidProxy(msg)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func downloadAndVerifyDMGWithFallback(
        opID: UUID,
        info: ReleaseUpdateInfo,
        destinationURL: URL,
        expectedSHA: String,
        customMirrorPrefix: String,
        preferredMirrorHost: String?
    ) async throws -> String {
        let candidates = orderedCandidates(
            for: info.dmgDownloadURL,
            customMirrorPrefix: customMirrorPrefix,
            preferredMirrorHost: preferredMirrorHost
        )
        guard !candidates.isEmpty else {
            throw UpdateError.invalidResponse
        }
        let fm = FileManager.default
        var lastError: Error = UpdateError.invalidResponse

        for candidate in candidates {
            try Task.checkCancellation()
            guard activeOperationID == opID else { throw UpdateError.cancelled }

            try? fm.removeItem(at: destinationURL)
            state = .downloading(info: info, progress: 0.0, receivedBytes: 0, totalBytes: info.fileSize)

            let downloader = TrustedFileDownloader()
            self.activeDownloader = downloader
            do {
                try await downloader.download(
                    from: candidate.url,
                    to: destinationURL,
                    allowedMirrorHost: candidate.mirrorHost,
                    proxyConfig: activeNetworkProxy
                ) { [weak self] received, total in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.activeOperationID == opID,
                              case .downloading = self.state else { return }
                        let expectedTotal = total > 0 ? total : max(1, info.fileSize)
                        let frac = min(1.0, max(0.0, Double(received) / Double(expectedTotal)))
                        self.state = .downloading(info: info, progress: frac, receivedBytes: received, totalBytes: expectedTotal)
                    }
                }
                if activeOperationID == opID {
                    self.activeDownloader = nil
                }
                try Task.checkCancellation()
                guard activeOperationID == opID else { throw UpdateError.cancelled }

                state = .verifying(info)
                let actualSHA = try await Task.detached(priority: .userInitiated) {
                    try Self.computeFileSHA256Hex(at: destinationURL)
                }.value
                if actualSHA.lowercased() == expectedSHA.lowercased() {
                    return actualSHA
                }
                lastError = UpdateError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
                try? fm.removeItem(at: destinationURL)
            } catch is CancellationError {
                if activeOperationID == opID { self.activeDownloader = nil }
                throw CancellationError()
            } catch UpdateError.cancelled {
                if activeOperationID == opID { self.activeDownloader = nil }
                throw UpdateError.cancelled
            } catch UpdateError.invalidProxy(let msg) {
                if activeOperationID == opID { self.activeDownloader = nil }
                throw UpdateError.invalidProxy(msg)
            } catch {
                if activeOperationID == opID { self.activeDownloader = nil }
                lastError = error
                try? fm.removeItem(at: destinationURL)
            }
        }
        throw lastError
    }

    private func downloadTrustedText(from url: URL, allowedMirrorHost: String? = nil) async throws -> String {
        var req = URLRequest(url: url)
        req.timeoutInterval = 18
        req.setValue("Oclix/\(OclixVersion.current)", forHTTPHeaderField: "User-Agent")
        let data = try await TrustedDataFetcher.fetch(
            request: req,
            maxBytes: 65_536,
            proxyConfig: activeNetworkProxy,
            urlValidator: { candidate in
                UpdateTrustPolicy.isTrustedDownloadURL(candidate, allowedMirrorHost: allowedMirrorHost)
            }
        )
        guard let text = String(data: data, encoding: .utf8) else {
            throw UpdateError.checksumMissingOrMalformed
        }
        return text
    }

    // MARK: - Verification & Staging (Off-Main, Deadlock-Free ProcessRunner)

    nonisolated public static func computeFileSHA256Hex(at fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 65_536)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func mountVerifyAndStageApp(
        dmgURL: URL,
        expectedVersion: SemanticVersion,
        expectedSignedCDHashes: [String],
        expectedTeamID: String?,
        stagedAppURL: URL
    ) throws {
        let mountPoint = try attachDMGReadOnly(dmgURL: dmgURL)
        defer {
            detachDMG(mountPoint: mountPoint)
        }

        let mountedAppURL = mountPoint.appendingPathComponent("Oclix.app", isDirectory: true)
        let infoPlistURL = mountedAppURL.appendingPathComponent("Contents/Info.plist")
        guard FileManager.default.fileExists(atPath: infoPlistURL.path) else {
            throw UpdateError.appBundleMissingInDMG
        }

        let plistData = try Data(contentsOf: infoPlistURL)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              bundleID == OclixIPC.hostBundleIdentifier,
              let verString = plist["CFBundleShortVersionString"] as? String,
              let bundleSemVer = SemanticVersion(parsing: verString),
              bundleSemVer == expectedVersion else {
            throw UpdateError.bundleIdentityMismatch("CFBundleIdentifier or CFBundleShortVersionString mismatch")
        }

        let verifyResult = try ProcessRunner.run(
            executablePath: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", mountedAppURL.path],
            timeoutSeconds: 25
        )
        guard verifyResult.terminationStatus == 0 else {
            throw UpdateError.codeSignatureInvalid(verifyResult.stderrString)
        }

        // Cryptographically bind mounted Oclix.app bundle to EXACT set of publisher's Ed25519-signed appCDHashes!
        let actualSliceHashes = Set(
            IPCPeerAuthenticator.readAllSliceCDHashes(at: mountedAppURL)
                .map { $0.map { String(format: "%02x", $0) }.joined() }
        )
        let signedSet = Set(expectedSignedCDHashes.map { $0.lowercased() })
        guard !actualSliceHashes.isEmpty,
              actualSliceHashes == signedSet else {
            throw UpdateError.signatureMissingOrInvalid
        }

        if let requiredTeam = expectedTeamID, !requiredTeam.isEmpty {
            guard let newMeta = IPCPeerAuthenticator.readSigningInfo(at: mountedAppURL),
                  newMeta.teamID == requiredTeam else {
                throw UpdateError.teamIdentifierMismatch
            }
        }

        let dittoResult = try ProcessRunner.run(
            executablePath: "/usr/bin/ditto",
            arguments: [mountedAppURL.path, stagedAppURL.path],
            timeoutSeconds: 60
        )
        guard dittoResult.terminationStatus == 0 else {
            throw UpdateError.copyStagingFailed(dittoResult.stderrString.isEmpty ? "ditto failed" : dittoResult.stderrString)
        }
    }

    nonisolated private static func attachDMGReadOnly(dmgURL: URL) throws -> URL {
        let res = try ProcessRunner.run(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path],
            timeoutSeconds: 30
        )
        guard res.terminationStatus == 0 else {
            throw UpdateError.mountFailed(res.stderrString)
        }
        guard let plist = try PropertyListSerialization.propertyList(from: res.stdout, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw UpdateError.mountFailed("Unable to parse hdiutil plist output.")
        }
        for entity in entities {
            if let mp = entity["mount-point"] as? String, !mp.isEmpty {
                return URL(fileURLWithPath: mp, isDirectory: true)
            }
        }
        throw UpdateError.mountFailed("No mount-point found in DMG.")
    }

    nonisolated private static func detachDMG(mountPoint: URL) {
        _ = try? ProcessRunner.run(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["detach", "-quiet", "-force", mountPoint.path],
            timeoutSeconds: 15
        )
    }

    private func launchDetachedNativeUpdater(
        updaterExecutable: URL,
        transactionID: String,
        oldPID: Int32,
        stagedAppPath: String,
        targetAppPath: String,
        stagingRootPath: String,
        expectedVersion: String,
        reEnableFinderExtension: Bool,
        expectedSignedCDHashes: [String],
        expectedTeamID: String
    ) throws -> Int32 {
        let proc = Process()
        proc.executableURL = updaterExecutable
        proc.arguments = [
            "_apply-update",
            transactionID,
            String(oldPID),
            stagedAppPath,
            targetAppPath,
            stagingRootPath,
            expectedVersion,
            reEnableFinderExtension ? "1" : "0",
            expectedSignedCDHashes.joined(separator: ","),
            expectedTeamID
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            return proc.processIdentifier
        } catch {
            throw UpdateError.launchHelperFailed(error.localizedDescription)
        }
    }
}

// MARK: - Per-Hop Redirect-Validating & Size-Capped Chunked Data Fetcher (Zero Byte-by-Byte Overhead)

private final class TrustedDataFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let urlValidator: @Sendable (URL) -> Bool
    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var continuation: CheckedContinuation<Data, Error>?
    private var settled = false
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?

    private init(urlValidator: @escaping @Sendable (URL) -> Bool, maxBytes: Int) {
        self.urlValidator = urlValidator
        self.maxBytes = maxBytes
    }

    static func fetch(
        request: URLRequest,
        maxBytes: Int,
        proxyConfig: NetworkProxyConfig = NetworkProxyConfig(),
        urlValidator: @escaping @Sendable (URL) -> Bool
    ) async throws -> Data {
        guard let initialURL = request.url, urlValidator(initialURL) else {
            throw UpdateError.invalidResponse
        }
        let proxyDict: [AnyHashable: Any]?
        do {
            proxyDict = try proxyConfig.buildCFNetworkProxyDictionary(forHost: initialURL.host)
        } catch {
            throw UpdateError.invalidProxy(error.localizedDescription)
        }
        let fetcher = TrustedDataFetcher(urlValidator: urlValidator, maxBytes: maxBytes)
        return try await withTaskCancellationHandler {
            try await fetcher.execute(request: request, proxyDictionary: proxyDict)
        } onCancel: {
            fetcher.cancel()
        }
    }

    private func execute(request: URLRequest, proxyDictionary: [AnyHashable: Any]?) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if settled {
                lock.unlock()
                cont.resume(throwing: CancellationError())
                return
            }
            self.continuation = cont
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 30
            cfg.connectionProxyDictionary = proxyDictionary
            let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            self.session = sess
            let task = sess.dataTask(with: request)
            self.dataTask = task
            lock.unlock()
            task.resume()
        }
    }

    private func cancel() {
        lock.lock()
        let t = dataTask
        lock.unlock()
        t?.cancel()
        finish(with: .failure(CancellationError()))
    }

    private func finish(with result: Result<Data, Error>) {
        lock.lock()
        if settled {
            lock.unlock()
            return
        }
        settled = true
        let cont = continuation
        let sess = session
        continuation = nil
        session = nil
        dataTask = nil
        lock.unlock()

        sess?.invalidateAndCancel()
        switch result {
        case .success(let data): cont?.resume(returning: data)
        case .failure(let err): cont?.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let nextURL = request.url, urlValidator(nextURL) {
            completionHandler(request)
        } else {
            completionHandler(nil)
            task.cancel()
            finish(with: .failure(UpdateError.invalidResponse))
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              let finalURL = http.url,
              urlValidator(finalURL) else {
            completionHandler(.cancel)
            finish(with: .failure(UpdateError.invalidResponse))
            return
        }
        guard (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            finish(with: .failure(UpdateError.httpStatus(http.statusCode)))
            return
        }
        if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
            completionHandler(.cancel)
            finish(with: .failure(UpdateError.responseTooLarge))
            return
        }
        if http.expectedContentLength > 0 {
            lock.lock()
            buffer.reserveCapacity(min(maxBytes, Int(http.expectedContentLength)))
            lock.unlock()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if buffer.count + data.count > maxBytes {
            lock.unlock()
            dataTask.cancel()
            finish(with: .failure(UpdateError.responseTooLarge))
            return
        }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                finish(with: .failure(CancellationError()))
            } else {
                finish(with: .failure(error))
            }
        } else {
            lock.lock()
            let data = buffer
            lock.unlock()
            finish(with: .success(data))
        }
    }
}

// MARK: - Streaming Trusted File Downloader (Strict Per-Hop Redirect Policy + Throttled Progress + Cancellation)

private final class TrustedFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var destinationURL: URL?
    private var allowedMirrorHost: String?
    private var onProgress: (@Sendable (Int64, Int64) -> Void)?
    private var continuation: CheckedContinuation<Void, Error>?
    private var settled = false
    private var cancelledBeforeStart = false
    private var lastProgressEmitTime: TimeInterval = 0
    private var lastProgressFraction: Double = -1.0

    func download(
        from url: URL,
        to destination: URL,
        allowedMirrorHost: String? = nil,
        proxyConfig: NetworkProxyConfig = NetworkProxyConfig(),
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard UpdateTrustPolicy.isTrustedDownloadURL(url, allowedMirrorHost: allowedMirrorHost) else {
            throw UpdateError.invalidResponse
        }
        let proxyDict: [AnyHashable: Any]?
        do {
            proxyDict = try proxyConfig.buildCFNetworkProxyDictionary(forHost: url.host)
        } catch {
            throw UpdateError.invalidProxy(error.localizedDescription)
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if cancelledBeforeStart || settled {
                    settled = true
                    lock.unlock()
                    cont.resume(throwing: UpdateError.cancelled)
                    return
                }
                self.destinationURL = destination
                self.allowedMirrorHost = allowedMirrorHost
                self.onProgress = onProgress
                self.continuation = cont
                self.lastProgressEmitTime = 0
                self.lastProgressFraction = -1.0
                let cfg = URLSessionConfiguration.ephemeral
                cfg.timeoutIntervalForRequest = 20
                cfg.timeoutIntervalForResource = 600
                cfg.connectionProxyDictionary = proxyDict
                let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
                self.session = sess
                var req = URLRequest(url: url)
                req.setValue("Oclix/\(OclixVersion.current)", forHTTPHeaderField: "User-Agent")
                let dlTask = sess.downloadTask(with: req)
                self.task = dlTask
                lock.unlock()
                dlTask.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        lock.lock()
        cancelledBeforeStart = true
        let t = task
        lock.unlock()
        t?.cancel()
        finish(with: .failure(UpdateError.cancelled))
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        if settled {
            lock.unlock()
            return
        }
        settled = true
        let cont = continuation
        let sess = session
        continuation = nil
        task = nil
        session = nil
        lock.unlock()

        sess?.invalidateAndCancel()
        switch result {
        case .success:
            cont?.resume()
        case .failure(let err):
            cont?.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        let mirrorHost = allowedMirrorHost
        lock.unlock()
        if let nextURL = request.url, UpdateTrustPolicy.isTrustedDownloadURL(nextURL, allowedMirrorHost: mirrorHost) {
            completionHandler(request)
        } else {
            completionHandler(nil)
            finish(with: .failure(UpdateError.invalidResponse))
        }
    }

    private static let maxDMGBytes: Int64 = 250_000_000 // 250 MB safety cap

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if let http = downloadTask.response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                downloadTask.cancel()
                finish(with: .failure(UpdateError.httpStatus(http.statusCode)))
                return
            }
            if let mime = http.mimeType?.lowercased(), mime.contains("text/html") {
                downloadTask.cancel()
                finish(with: .failure(UpdateError.invalidResponse))
                return
            }
        }
        if totalBytesWritten > Self.maxDMGBytes || totalBytesExpectedToWrite > Self.maxDMGBytes {
            downloadTask.cancel()
            finish(with: .failure(UpdateError.responseTooLarge))
            return
        }
        // Throttle UI progress notifications to <= 10 Hz or >= 1% delta so SwiftUI stays buttery smooth
        let now = ProcessInfo.processInfo.systemUptime
        let frac = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0.0
        lock.lock()
        let shouldEmit = (now - lastProgressEmitTime >= 0.1)
            || (abs(frac - lastProgressFraction) >= 0.01)
            || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
        let cb: (@Sendable (Int64, Int64) -> Void)?
        if shouldEmit {
            lastProgressEmitTime = now
            lastProgressFraction = frac
            cb = onProgress
        } else {
            cb = nil
        }
        lock.unlock()
        cb?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(UpdateError.httpStatus(http.statusCode)))
            return
        }
        lock.lock()
        let dest = destinationURL
        lock.unlock()
        guard let dest else {
            finish(with: .failure(UpdateError.invalidResponse))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: location, to: dest)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(with: .failure(UpdateError.cancelled))
        } else {
            finish(with: .failure(error))
        }
    }
}
