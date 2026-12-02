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
    case failed(String)

    public var availableUpdate: ReleaseUpdateInfo? {
        switch self {
        case .updateAvailable(let info),
             .downloading(let info, _, _, _),
             .verifying(let info),
             .installingAndRestarting(let info):
            return info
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
        switch self {
        case .downloading, .verifying:
            return true
        default:
            return false
        }
    }
}

public enum UpdateError: LocalizedError, Sendable {
    case invalidResponse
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

    @Published public private(set) var state: UpdateState = .idle
    @Published public private(set) var lastCheckedAt: Date?

    public var onUpdateAvailabilityChanged: (() -> Void)?

    private var activeOperationID = UUID()
    private var activeTask: Task<Void, Never>?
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
            await self?.checkForUpdates(userInitiated: false)
        }
    }

    public func checkForUpdates(userInitiated: Bool) async {
        guard !state.isBusy, activeTask == nil else { return }

        let opID = UUID()
        activeOperationID = opID
        if userInitiated {
            state = .checking
        }

        let checkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeOperationID == opID {
                    self.activeTask = nil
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
                    if userInitiated {
                        self.state = .failed("Unable to parse release tag '\(badTag)' from GitHub.")
                    }
                }
                self.onUpdateAvailabilityChanged?()
            } catch is CancellationError {
                return
            } catch {
                guard self.activeOperationID == opID else { return }
                if userInitiated {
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

    public func installUpdateAndRestart(_ info: ReleaseUpdateInfo, language: AppLanguage) {
        guard !state.isBusy, activeTask == nil else { return }

        let targetAppURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        guard targetAppURL.pathExtension.lowercased() == "app",
              fm.fileExists(atPath: targetAppURL.appendingPathComponent("Contents/Info.plist").path) else {
            state = .failed(L10n.tr("update.dev_mode_unsupported", language: language))
            return
        }

        if let vals = try? targetAppURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           vals.volumeIsReadOnly == true {
            state = .failed(L10n.tr("update.read_only_volume", language: language))
            return
        }

        let parentDir = targetAppURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parentDir.path) && fm.isWritableFile(atPath: targetAppURL.path) else {
            state = .failed(L10n.tr("update.not_writable_location", language: language, parentDir.path))
            return
        }

        // Pre-check volume capability for kernel-atomic RENAME_SWAP before downloading
        guard AtomicBundleUpdater.volumeSupportsAtomicSwap(atDirectoryPath: parentDir.path) else {
            state = .failed(L10n.tr("update.swap_unsupported_volume", language: language))
            return
        }

        // Verify our currently installed trusted CLI updater helper exists before downloading
        let trustedCurrentCLI = targetAppURL.appendingPathComponent("Contents/MacOS/cli/oclix")
        guard fm.isExecutableFile(atPath: trustedCurrentCLI.path) else {
            state = .failed(UpdateError.updaterHelperMissing.localizedDescription)
            return
        }

        // Fail-closed: require valid signing metadata of running installation
        guard let selfMeta = IPCPeerAuthenticator.currentProcessSigningMetadata() else {
            state = .failed(UpdateError.selfIdentityUnavailable.localizedDescription)
            return
        }

        let opID = UUID()
        activeOperationID = opID
        activeTask?.cancel()
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runInstallPipeline(
                opID: opID,
                info: info,
                targetAppURL: targetAppURL,
                trustedCurrentCLI: trustedCurrentCLI,
                selfTeamID: selfMeta.teamID,
                language: language
            )
        }
    }

    private func runInstallPipeline(
        opID: UUID,
        info: ReleaseUpdateInfo,
        targetAppURL: URL,
        trustedCurrentCLI: URL,
        selfTeamID: String?,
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

            // 1. Download paired .sha256 and Ed25519 v2 manifest (.sig) with per-hop HTTPS validation & 1 MiB cap
            guard activeOperationID == opID else { return }
            state = .downloading(info: info, progress: 0.0, receivedBytes: 0, totalBytes: info.fileSize)

            let shaContent = try await downloadTrustedText(from: info.sha256DownloadURL)
            guard let expectedSHA = SHA256ChecksumParser.parseExpectedHex(
                from: shaContent,
                expectedAssetName: info.dmgAssetName
            ) else {
                throw UpdateError.checksumMissingOrMalformed
            }

            let sigContent = try await downloadTrustedText(from: info.signatureDownloadURL)
            guard let signedManifest = UpdateSignatureVerifier.verifyManifest(
                rawContent: sigContent,
                expectedVersion: info.version.description,
                expectedAssetName: info.dmgAssetName,
                expectedDMGSHA256Hex: expectedSHA
            ) else {
                throw UpdateError.signatureMissingOrInvalid
            }
            try Task.checkCancellation()
            guard activeOperationID == opID else { return }

            // 2. Download DMG with progress updates guarded by BOTH opID AND current `.downloading` phase!
            let downloader = TrustedFileDownloader()
            self.activeDownloader = downloader
            try await downloader.download(from: info.dmgDownloadURL, to: dmgLocalURL) { [weak self] received, total in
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
            guard activeOperationID == opID else { return }

            // 3. Verify streaming SHA-256 of downloaded DMG and re-verify Ed25519 manifest against actual file digest
            state = .verifying(info)
            let actualSHA = try await Task.detached(priority: .userInitiated) {
                try Self.computeFileSHA256Hex(at: dmgLocalURL)
            }.value
            guard actualSHA.lowercased() == expectedSHA.lowercased() else {
                throw UpdateError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
            }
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

            // 5. Copy the CURRENTLY INSTALLED TRUSTED CLI binary (verifying its static CDHash matches
            //    our running bundle's sealed CLI binary so untrusted code is NEVER executed!).
            guard let expectedCLIInfo = IPCPeerAuthenticator.readSigningInfo(at: trustedCurrentCLI),
                  let expectedCLIHex = expectedCLIInfo.cdHash?.map({ String(format: "%02x", $0) }).joined() else {
                throw UpdateError.updaterHelperMissing
            }
            let standaloneUpdater = stagingRoot.appendingPathComponent("oclix-updater")
            try fm.copyItem(at: trustedCurrentCLI, to: standaloneUpdater)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: standaloneUpdater.path)
            guard let copiedCLIInfo = IPCPeerAuthenticator.readSigningInfo(at: standaloneUpdater),
                  copiedCLIInfo.cdHash?.map({ String(format: "%02x", $0) }).joined() == expectedCLIHex else {
                throw UpdateError.codeSignatureInvalid("Copied updater helper CDHash changed before handoff.")
            }

            // 6. Commit point (non-cancellable): launch detached native atomic swapper as normal user
            state = .installingAndRestarting(info)
            let wasFinderEnabled = await PermissionManager.shared.checkFinderExtensionEnabled()
            guard activeOperationID == opID else { return }

            let txID = UUID().uuidString
            try launchDetachedNativeUpdater(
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
            handoffSucceeded = true

            // 7. Terminate current app cleanly so trusted helper performs journaled atomic swap, health ACK & relaunch
            try? await Task.sleep(for: .milliseconds(120))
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
                state = .failed(L10n.tr("update.signature_invalid", language: language))
            }
        } catch {
            if activeOperationID == opID {
                state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Per-Hop Trusted HTTPS Networking (Size-Capped)

    private func fetchLatestRelease() async throws -> GitHubReleasePayload {
        var req = URLRequest(url: UpdateTrustPolicy.latestReleaseAPIURL)
        req.timeoutInterval = 15
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Oclix/\(OclixVersion.current)", forHTTPHeaderField: "User-Agent")

        let data = try await TrustedDataFetcher.fetch(
            request: req,
            maxBytes: 1_048_576,
            urlValidator: UpdateTrustPolicy.isTrustedAPIURL
        )
        return try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
    }

    private func downloadTrustedText(from url: URL) async throws -> String {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Oclix/\(OclixVersion.current)", forHTTPHeaderField: "User-Agent")
        let data = try await TrustedDataFetcher.fetch(
            request: req,
            maxBytes: 65_536,
            urlValidator: UpdateTrustPolicy.isTrustedDownloadURL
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
    ) throws {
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
        } catch {
            throw UpdateError.launchHelperFailed(error.localizedDescription)
        }
    }
}

// MARK: - Per-Hop Redirect-Validating & Size-Capped Data Fetcher

private final class TrustedDataFetcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let urlValidator: @Sendable (URL) -> Bool

    private init(urlValidator: @escaping @Sendable (URL) -> Bool) {
        self.urlValidator = urlValidator
    }

    static func fetch(
        request: URLRequest,
        maxBytes: Int,
        urlValidator: @escaping @Sendable (URL) -> Bool
    ) async throws -> Data {
        guard let initialURL = request.url, urlValidator(initialURL) else {
            throw UpdateError.invalidResponse
        }
        let delegate = TrustedDataFetcher(urlValidator: urlValidator)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              let finalURL = http.url,
              urlValidator(finalURL) else {
            throw UpdateError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateError.httpStatus(http.statusCode)
        }
        if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
            throw UpdateError.responseTooLarge
        }

        var collected = Data()
        for try await byte in bytes {
            if collected.count >= maxBytes {
                throw UpdateError.responseTooLarge
            }
            collected.append(byte)
        }
        return collected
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
        }
    }
}

// MARK: - Streaming Trusted File Downloader (Strict Per-Hop Redirect Policy + Cancellation)

private final class TrustedFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var destinationURL: URL?
    private var onProgress: (@Sendable (Int64, Int64) -> Void)?
    private var continuation: CheckedContinuation<Void, Error>?
    private var settled = false

    func download(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        guard UpdateTrustPolicy.isTrustedDownloadURL(url) else {
            throw UpdateError.invalidResponse
        }

        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            self.destinationURL = destination
            self.onProgress = onProgress
            self.continuation = cont
            self.settled = false
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 600
            let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            self.session = sess
            var req = URLRequest(url: url)
            req.setValue("Oclix/\(OclixVersion.current)", forHTTPHeaderField: "User-Agent")
            let dlTask = sess.downloadTask(with: req)
            self.task = dlTask
            lock.unlock()
            dlTask.resume()
        }
    }

    func cancel() {
        lock.lock()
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
        if let nextURL = request.url, UpdateTrustPolicy.isTrustedDownloadURL(nextURL) {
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
        if totalBytesWritten > Self.maxDMGBytes || totalBytesExpectedToWrite > Self.maxDMGBytes {
            downloadTask.cancel()
            finish(with: .failure(UpdateError.responseTooLarge))
            return
        }
        lock.lock()
        let cb = onProgress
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
