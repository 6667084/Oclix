import CryptoKit
import Darwin
import Foundation

/// GitHub Releases API response models for Oclix self-updating.
public struct GitHubReleaseAsset: Codable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: String
    public let size: Int64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }

    public init(name: String, browserDownloadURL: String, size: Int64) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }
}

public struct GitHubReleasePayload: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: String
    public let draft: Bool
    public let prerelease: Bool
    public let publishedAt: String?
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        htmlURL: String,
        draft: Bool = false,
        prerelease: Bool = false,
        publishedAt: String? = nil,
        assets: [GitHubReleaseAsset]
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.draft = draft
        self.prerelease = prerelease
        self.publishedAt = publishedAt
        self.assets = assets
    }
}

public struct ReleaseUpdateInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let releaseNotes: String
    public let releasePageURL: URL
    public let dmgAssetName: String
    public let dmgDownloadURL: URL
    public let sha256DownloadURL: URL
    public let signatureDownloadURL: URL
    public let fileSize: Int64

    public init(
        version: SemanticVersion,
        tagName: String,
        title: String,
        releaseNotes: String,
        releasePageURL: URL,
        dmgAssetName: String,
        dmgDownloadURL: URL,
        sha256DownloadURL: URL,
        signatureDownloadURL: URL,
        fileSize: Int64
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.releasePageURL = releasePageURL
        self.dmgAssetName = dmgAssetName
        self.dmgDownloadURL = dmgDownloadURL
        self.sha256DownloadURL = sha256DownloadURL
        self.signatureDownloadURL = signatureDownloadURL
        self.fileSize = fileSize
    }
}

/// Distinguishes "already up to date", "signed auto-update available", "manual download only",
/// and "unparseable release tag" so malformed or missing assets never falsely report "up to date".
public enum UpdateSelectionOutcome: Equatable, Sendable {
    case upToDate
    case available(ReleaseUpdateInfo)
    case manualDownloadOnly(version: SemanticVersion, releasePageURL: URL, reason: String)
    case invalidRemoteVersion(tagName: String, releasePageURL: URL)
}

public enum UpdateTrustPolicy {
    public static let repositoryOwner = "6667084"
    public static let repositoryName = "Oclix"
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/6667084/Oclix/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/6667084/Oclix/releases")!

    /// Built-in public GitHub Release mirror prefixes used strictly as automatic fallback when direct
    /// GitHub CDN connections fail or time out. Every downloaded artifact MUST still pass local pinned
    /// Ed25519 v2 manifest verification (DMG SHA-256 + embedded Oclix.app Mach-O CDHashes).
    public static let defaultGitHubMirrorPrefixes: [String] = [
        "https://gh-proxy.com/",
        "https://ghfast.top/",
        "https://ghproxy.net/"
    ]

    /// Pinned Ed25519 publisher public key (raw 32-byte Curve25519 signing public key, base64).
    /// Authenticates BOTH the DMG SHA-256 AND the exact embedded `Oclix.app` bundle CDHash(es),
    /// eliminating any TOCTOU window between DMG download and mounted bundle installation.
    public static let pinnedEd25519PublicKeyBase64 = "5N7qpSytdb0efnCem9WCReCZFRElClzIOyynrnNJLZY="

    public static func normalizedMirrorPrefix(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return trimmed.hasSuffix("/") ? trimmed : "\(trimmed)/"
    }

    public static func mirroredDownloadURL(for originalURL: URL, mirrorPrefix: String) -> URL? {
        guard isTrustedDownloadURL(originalURL),
              let prefix = normalizedMirrorPrefix(mirrorPrefix) else {
            return nil
        }
        return URL(string: "\(prefix)\(originalURL.absoluteString)")
    }

    /// Returns ordered download candidates: direct GitHub URL first, followed by custom user mirror prefix (if any)
    /// and built-in GitHub mirror prefixes (deduplicated).
    public static func candidateDownloadSources(
        for originalURL: URL,
        customMirrorPrefix: String = "",
        includeBuiltInMirrors: Bool = true
    ) -> [(url: URL, mirrorHost: String?, label: String)] {
        guard isTrustedDownloadURL(originalURL) else { return [] }
        var result: [(url: URL, mirrorHost: String?, label: String)] = [
            (originalURL, nil, "GitHub")
        ]
        var seenPrefixes = Set<String>()

        var prefixes: [String] = []
        if let custom = normalizedMirrorPrefix(customMirrorPrefix) {
            prefixes.append(custom)
        }
        if includeBuiltInMirrors {
            prefixes.append(contentsOf: defaultGitHubMirrorPrefixes)
        }

        for rawPrefix in prefixes {
            guard let prefix = normalizedMirrorPrefix(rawPrefix),
                  seenPrefixes.insert(prefix.lowercased()).inserted,
                  let wrapped = mirroredDownloadURL(for: originalURL, mirrorPrefix: prefix),
                  let host = wrapped.host?.lowercased() else {
                continue
            }
            result.append((wrapped, host, host))
        }
        return result
    }

    public static func isTrustedAPIURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "api.github.com" else {
            return false
        }
        return url.standardized.path.lowercased().hasPrefix("/repos/\(repositoryOwner)/\(repositoryName)/".lowercased())
    }

    public static func isTrustedDownloadURL(_ url: URL, allowedMirrorHost: String? = nil) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        if host == "github.com" {
            let prefix = "/\(repositoryOwner)/\(repositoryName)/releases/".lowercased()
            return url.standardized.path.lowercased().hasPrefix(prefix)
        }
        if host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com") {
            return true
        }
        if let mirrorHost = allowedMirrorHost?.lowercased(), !mirrorHost.isEmpty {
            if host == mirrorHost || host.hasSuffix(".\(mirrorHost)") {
                return true
            }
        }
        return false
    }

    public static func isTrustedReleasePageURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com" else {
            return false
        }
        let prefix = "/\(repositoryOwner)/\(repositoryName)/".lowercased()
        return url.standardized.path.lowercased().hasPrefix(prefix)
    }
}

/// Ed25519-signed release manifest (`<dmg>.sig`) binding version, DMG asset name, DMG SHA-256,
/// AND the exact expected `Oclix.app` Mach-O CDHash(es) across all architectures.
public struct SignedReleaseManifest: Codable, Equatable, Sendable {
    public let format: String
    public let version: String
    public let assetName: String
    public let dmgSHA256: String
    public let appCDHashes: [String]
    public let signature: String

    public init(
        format: String = "oclix-release-v2",
        version: String,
        assetName: String,
        dmgSHA256: String,
        appCDHashes: [String],
        signature: String
    ) {
        self.format = format
        self.version = version
        self.assetName = assetName
        self.dmgSHA256 = dmgSHA256.lowercased()
        self.appCDHashes = appCDHashes.map { $0.lowercased() }.sorted()
        self.signature = signature
    }
}

/// Cryptographic Ed25519 publisher signature verification for Oclix release manifests (`oclix-release-v2`).
public enum UpdateSignatureVerifier {
    public static func canonicalPayloadV2(
        version: String,
        assetName: String,
        dmgSHA256Hex: String,
        appCDHashes: [String]
    ) -> Data {
        let sortedHashes = appCDHashes.map { $0.lowercased() }.sorted().joined(separator: ",")
        let normalized = "oclix-release-v2\n\(version)\n\(assetName)\n\(dmgSHA256Hex.lowercased())\n\(sortedHashes)\n"
        return Data(normalized.utf8)
    }

    /// Parses and cryptographically verifies a `SignedReleaseManifest` JSON string against the pinned
    /// Ed25519 publisher public key, expected version, expected asset name, and expected DMG SHA-256.
    /// Returns the authenticated manifest (containing the publisher-pinned `appCDHashes`) or `nil` on any mismatch.
    public static func verifyManifest(
        rawContent: String,
        expectedVersion: String,
        expectedAssetName: String,
        expectedDMGSHA256Hex: String,
        publicKeyBase64: String = UpdateTrustPolicy.pinnedEd25519PublicKeyBase64
    ) -> SignedReleaseManifest? {
        guard let data = rawContent.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let manifest = try? JSONDecoder().decode(SignedReleaseManifest.self, from: data) else {
            return nil
        }

        guard manifest.format == "oclix-release-v2",
              manifest.version == expectedVersion,
              manifest.assetName == expectedAssetName,
              manifest.dmgSHA256.lowercased() == expectedDMGSHA256Hex.lowercased(),
              !manifest.appCDHashes.isEmpty,
              manifest.appCDHashes.allSatisfy({ $0.count == 40 && $0.lowercased().allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) }) else {
            return nil
        }

        let cleanPub = publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSig = manifest.signature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pubBytes = Data(base64Encoded: cleanPub),
              let sigBytes = Data(base64Encoded: cleanSig),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubBytes) else {
            return nil
        }

        let payload = canonicalPayloadV2(
            version: manifest.version,
            assetName: manifest.assetName,
            dmgSHA256Hex: manifest.dmgSHA256,
            appCDHashes: manifest.appCDHashes
        )
        guard publicKey.isValidSignature(sigBytes, for: payload) else {
            return nil
        }
        return manifest
    }
}

public enum UpdateAssetSelector {
    public static func evaluate(
        release: GitHubReleasePayload,
        currentVersion: SemanticVersion,
        architecture: String = OclixVersion.currentArchitectureIdentifier
    ) -> UpdateSelectionOutcome {
        guard !release.draft, !release.prerelease else { return .upToDate }

        let fallbackPage = URL(string: release.htmlURL).flatMap {
            UpdateTrustPolicy.isTrustedReleasePageURL($0) ? $0 : nil
        } ?? UpdateTrustPolicy.releasesPageURL

        guard let remoteVersion = SemanticVersion(parsing: release.tagName) else {
            return .invalidRemoteVersion(tagName: release.tagName, releasePageURL: fallbackPage)
        }
        guard remoteVersion > currentVersion else {
            return .upToDate
        }

        let dmgAssets = release.assets.filter { $0.name.lowercased().hasSuffix(".dmg") }
        let chosenDMG: GitHubReleaseAsset?
        if architecture == "arm64" {
            chosenDMG = dmgAssets.first(where: { $0.name.lowercased().contains("arm64") })
                ?? dmgAssets.first(where: { $0.name.lowercased().contains("universal") })
        } else {
            chosenDMG = dmgAssets.first(where: { $0.name.lowercased().contains("universal") })
                ?? dmgAssets.first(where: { $0.name.lowercased().contains("x86_64") })
        }

        guard let dmg = chosenDMG else {
            return .manualDownloadOnly(
                version: remoteVersion,
                releasePageURL: fallbackPage,
                reason: "No compatible DMG asset found for \(architecture)."
            )
        }

        let expectedShaName = "\(dmg.name).sha256"
        let expectedSigName = "\(dmg.name).sig"
        guard let shaAsset = release.assets.first(where: { $0.name == expectedShaName }),
              let sigAsset = release.assets.first(where: { $0.name == expectedSigName }) else {
            return .manualDownloadOnly(
                version: remoteVersion,
                releasePageURL: fallbackPage,
                reason: "Release is missing verified SHA-256 or Ed25519 publisher signature (.sig); download manually from GitHub."
            )
        }

        guard let dmgURL = URL(string: dmg.browserDownloadURL),
              let shaURL = URL(string: shaAsset.browserDownloadURL),
              let sigURL = URL(string: sigAsset.browserDownloadURL),
              UpdateTrustPolicy.isTrustedDownloadURL(dmgURL),
              UpdateTrustPolicy.isTrustedDownloadURL(shaURL),
              UpdateTrustPolicy.isTrustedDownloadURL(sigURL) else {
            return .manualDownloadOnly(
                version: remoteVersion,
                releasePageURL: fallbackPage,
                reason: "Release asset download URL failed trust policy validation."
            )
        }

        let displayTitle = (release.name?.isEmpty == false) ? (release.name ?? "Oclix \(release.tagName)") : "Oclix \(release.tagName)"
        return .available(ReleaseUpdateInfo(
            version: remoteVersion,
            tagName: release.tagName,
            title: displayTitle,
            releaseNotes: release.body ?? "",
            releasePageURL: fallbackPage,
            dmgAssetName: dmg.name,
            dmgDownloadURL: dmgURL,
            sha256DownloadURL: shaURL,
            signatureDownloadURL: sigURL,
            fileSize: dmg.size
        ))
    }
}

public enum SHA256ChecksumParser {
    public static func parseExpectedHex(from content: String, expectedAssetName: String? = nil) -> String? {
        let lines = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for line in lines {
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard let first = parts.first else { continue }
            let hex = String(first).lowercased()
            guard hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                continue
            }
            if let expected = expectedAssetName, parts.count == 2 {
                let rawName = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: " *\t"))
                let baseName = URL(fileURLWithPath: rawName).lastPathComponent
                if baseName != expected {
                    continue
                }
            }
            return hex
        }
        return nil
    }
}

/// Persisted record of the most recent atomic update attempt so the next launch can report rollbacks or warnings.
public struct UpdateInstallRecord: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let expectedVersion: String
    public let succeeded: Bool
    public let rolledBack: Bool
    public let message: String
    public let extensionWarning: String?

    public init(
        timestamp: Date = Date(),
        expectedVersion: String,
        succeeded: Bool,
        rolledBack: Bool,
        message: String,
        extensionWarning: String? = nil
    ) {
        self.timestamp = timestamp
        self.expectedVersion = expectedVersion
        self.succeeded = succeeded
        self.rolledBack = rolledBack
        self.message = message
        self.extensionWarning = extensionWarning
    }
}

/// Persistent transaction journal written BEFORE swapping so mid-update crashes/reboots recover cleanly on next launch.
public struct UpdateTransactionJournal: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case prepared
        case swapped
        case committed
        case rolledBack
    }

    public let transactionID: String
    public let helperPID: Int32
    public let targetAppPath: String
    public let stagedAppPath: String
    public let stagingRootPath: String
    public let expectedVersion: String
    public let expectedCDHashes: [String]
    public let previousCDHashes: [String]
    public let reEnableFinderExtension: Bool
    public var phase: Phase
    public var updatedAt: Date
}

/// Native kernel-atomic (`renamex_np(RENAME_SWAP)`) same-volume app swapper with persistent transaction journal,
/// publisher-signed CDHash verification, transaction-bound startup health ACK, and clean candidate termination before rollback.
/// Executed strictly by the currently installed trusted CLI binary as the normal user (zero root elevation, zero shell scripts).
public enum AtomicBundleUpdater {
    public struct ApplyOutcome: Equatable, Sendable {
        public let succeeded: Bool
        public let rolledBack: Bool
        public let message: String

        public init(succeeded: Bool, rolledBack: Bool, message: String) {
            self.succeeded = succeeded
            self.rolledBack = rolledBack
            self.message = message
        }
    }

    public static func atomicSwapDirectories(pathA: String, pathB: String) -> Int32 {
        Darwin.renamex_np(pathA, pathB, UInt32(RENAME_SWAP))
    }

    /// Checks whether the filesystem containing `directoryPath` supports kernel-atomic `RENAME_SWAP`
    /// (`VOL_CAP_INT_RENAME_SWAP`) before downloading or handing off an update.
    public static func volumeSupportsAtomicSwap(atDirectoryPath directoryPath: String) -> Bool {
        var attrList = attrlist()
        attrList.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrList.volattr = attrgroup_t(ATTR_VOL_CAPABILITIES)

        struct VolCapBuf {
            var length: UInt32 = 0
            var capabilities: vol_capabilities_attr_t = vol_capabilities_attr_t()
        }
        var buf = VolCapBuf()
        let rc = getattrlist(directoryPath, &attrList, &buf, MemoryLayout<VolCapBuf>.size, 0)
        guard rc == 0 else { return false }
        let validInt = buf.capabilities.valid.1
        let capInt = buf.capabilities.capabilities.1
        let swapBit = UInt32(VOL_CAP_INT_RENAME_SWAP)
        return (validInt & swapBit) != 0 && (capInt & swapBit) != 0
    }

    /// Cleans up or recovers any GENUINELY interrupted update transaction journal left behind by an unexpected crash/reboot.
    /// NEVER interferes with a live active update helper process (`helperPID` still running or `--post-update` launch)
    /// and NEVER deletes `.swapped` backups unless the running new version itself is confirmed healthy!
    public static func recoverInterruptedTransactionIfNeeded(
        launchedPostUpdate: Bool = false,
        isHealthy: Bool = true,
        journalURL: URL = SharedConfigStore().updateTransactionURL,
        statusRecordURL: URL = SharedConfigStore().lastUpdateResultURL
    ) {
        // Never touch active staging/backup directory while the update helper is waiting for our `--post-update` ACK!
        if launchedPostUpdate { return }

        let fm = FileManager.default
        guard fm.fileExists(atPath: journalURL.path),
              let data = try? Data(contentsOf: journalURL) else {
            return
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let journal = try? dec.decode(UpdateTransactionJournal.self, from: data) else {
            try? fm.removeItem(at: journalURL)
            return
        }

        // If the updater helper process is STILL ALIVE, do NOT touch its staging dir or journal!
        if journal.helperPID > 0 && Darwin.kill(journal.helperPID, 0) == 0 {
            return
        }

        let currentHashes = Set(
            IPCPeerAuthenticator.readAllSliceCDHashes(at: URL(fileURLWithPath: journal.targetAppPath))
                .map { $0.map { String(format: "%02x", $0) }.joined() }
        )
        let expectedSet = Set(journal.expectedCDHashes.map { $0.lowercased() })
        let matchesNew = !currentHashes.isEmpty && currentHashes == expectedSet

        switch journal.phase {
        case .prepared:
            // Crash may have happened before swap OR right after swap before `.swapped` hit disk -> check actual bundle identity!
            if matchesNew {
                // Only clean up leftover backup once new version is confirmed healthy on normal launch
                guard isHealthy else { return }
                try? fm.removeItem(atPath: journal.stagingRootPath)
                try? fm.removeItem(at: journalURL)
            } else {
                // Swap never happened -> remove unused staging candidate and journal
                try? fm.removeItem(atPath: journal.stagingRootPath)
                try? fm.removeItem(at: journalURL)
            }
        case .swapped:
            if matchesNew {
                // Helper crashed after swapping: keep backup intact unless new app itself passed health checks!
                guard isHealthy else { return }
                try? fm.removeItem(atPath: journal.stagingRootPath)
                try? fm.removeItem(at: journalURL)
                _ = writeInstallRecord(
                    UpdateInstallRecord(
                        expectedVersion: journal.expectedVersion,
                        succeeded: true,
                        rolledBack: false,
                        message: "Recovered interrupted update transaction; running v\(journal.expectedVersion)."
                    ),
                    to: statusRecordURL
                )
            } else {
                // Target reverted to previous version after an interrupted swap; clean up leftover staging dir + journal
                try? fm.removeItem(atPath: journal.stagingRootPath)
                try? fm.removeItem(at: journalURL)
            }
        case .committed, .rolledBack:
            try? fm.removeItem(atPath: journal.stagingRootPath)
            try? fm.removeItem(at: journalURL)
        }
    }

    /// Persists an initial `.prepared` transaction journal before the host app terminates,
    /// closing the crash window before the detached updater helper takes over.
    @discardableResult
    public static func writePreLaunchPreparedJournal(
        transactionID: String,
        helperPID: Int32,
        targetAppPath: String,
        stagedAppPath: String,
        stagingRootPath: String,
        expectedVersion: String,
        expectedCDHashes: [String],
        reEnableFinderExtension: Bool,
        journalURL: URL = SharedConfigStore().updateTransactionURL
    ) -> Bool {
        let journal = UpdateTransactionJournal(
            transactionID: transactionID,
            helperPID: helperPID,
            targetAppPath: targetAppPath,
            stagedAppPath: stagedAppPath,
            stagingRootPath: stagingRootPath,
            expectedVersion: expectedVersion,
            expectedCDHashes: expectedCDHashes.sorted(),
            previousCDHashes: [],
            reEnableFinderExtension: reEnableFinderExtension,
            phase: .prepared,
            updatedAt: Date()
        )
        return writeJournal(journal, to: journalURL)
    }

    /// Runs the complete journaled atomic swap -> quarantine strip -> FinderSync re-register -> relaunch ->
    /// transaction-bound startup ACK -> clean termination + atomic rollback if unhealthy.
    public static func applyStagedUpdate(
        transactionID: String,
        oldPID: Int32,
        stagedAppPath: String,
        targetAppPath: String,
        stagingRootPath: String,
        expectedVersion: String,
        reEnableFinderExtension: Bool,
        expectedCDHashes: [String],
        expectedTeamID: String? = nil,
        statusRecordURL: URL? = nil,
        journalURL: URL? = nil,
        launchRelauncher: Bool = true
    ) -> ApplyOutcome {
        let fm = FileManager.default
        let recordURL: URL
        let txJournalURL: URL
        let pendingExtWarnURL: URL
        if let customRecord = statusRecordURL, let customJournal = journalURL {
            recordURL = customRecord
            txJournalURL = customJournal
            pendingExtWarnURL = customRecord.deletingLastPathComponent().appendingPathComponent("pending-extension-warning.txt")
        } else {
            let store = SharedConfigStore()
            recordURL = statusRecordURL ?? store.lastUpdateResultURL
            txJournalURL = journalURL ?? store.updateTransactionURL
            pendingExtWarnURL = store.pendingExtensionWarningURL
        }

        func persistRecord(_ record: UpdateInstallRecord) -> Bool {
            writeInstallRecord(record, to: recordURL)
        }

        func finish(_ outcome: ApplyOutcome, extensionWarning: String? = nil) -> ApplyOutcome {
            let record = UpdateInstallRecord(
                expectedVersion: expectedVersion,
                succeeded: outcome.succeeded,
                rolledBack: outcome.rolledBack,
                message: outcome.message,
                extensionWarning: extensionWarning
            )
            if !persistRecord(record) {
                return ApplyOutcome(
                    succeeded: false,
                    rolledBack: outcome.rolledBack,
                    message: "\(outcome.message) (warning: failed to persist update result record)"
                )
            }
            return outcome
        }

        // Fail-closed: MUST have transactionID and publisher-signed expectedCDHashes!
        let normalizedExpectedHashes = Set(expectedCDHashes.map { $0.lowercased() }.filter { $0.count == 40 })
        guard !transactionID.isEmpty, !normalizedExpectedHashes.isEmpty else {
            return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Missing required transaction ID or publisher-signed CDHash."))
        }

        // 1. Wait cleanly for old process PID to terminate (up to 15s); abort if it refuses to exit
        if oldPID > 0 {
            var exited = false
            for _ in 0..<150 {
                if Darwin.kill(oldPID, 0) != 0 && errno == ESRCH {
                    exited = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            if !exited {
                return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Previous Oclix instance (PID \(oldPID)) did not exit within timeout; update aborted."))
            }
        }

        func relaunchOldIfNeeded() {
            guard launchRelauncher else { return }
            _ = try? ProcessRunner.run(
                executablePath: "/usr/bin/open",
                arguments: ["-n", targetAppPath],
                timeoutSeconds: 10
            )
        }

        // 2. Final fail-closed integrity check on staged candidate bundle AND target bundle right before swap
        guard fm.fileExists(atPath: stagedAppPath),
              fm.fileExists(atPath: targetAppPath) else {
            relaunchOldIfNeeded()
            return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Staged or target bundle missing."))
        }

        let parentDir = URL(fileURLWithPath: targetAppPath).deletingLastPathComponent().path
        guard volumeSupportsAtomicSwap(atDirectoryPath: parentDir) else {
            relaunchOldIfNeeded()
            return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Target volume does not support atomic RENAME_SWAP."))
        }

        do {
            let verify = try ProcessRunner.run(
                executablePath: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", stagedAppPath],
                timeoutSeconds: 20
            )
            guard verify.terminationStatus == 0 else {
                relaunchOldIfNeeded()
                return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Final staged bundle signature check failed: \(verify.stderrString)"))
            }
        } catch {
            relaunchOldIfNeeded()
            return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Final staged bundle signature verification error: \(error.localizedDescription)"))
        }

        let actualStagedHashes = Set(
            IPCPeerAuthenticator.readAllSliceCDHashes(at: URL(fileURLWithPath: stagedAppPath))
                .map { $0.map { String(format: "%02x", $0) }.joined() }
        )
        // Require EXACT set match against publisher-signed appCDHashes (not merely a subset)
        guard !actualStagedHashes.isEmpty,
              actualStagedHashes == normalizedExpectedHashes else {
            relaunchOldIfNeeded()
            return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Staged bundle CDHashes do not exactly match publisher-signed manifest; aborting."))
        }

        if let reqTeam = expectedTeamID, !reqTeam.isEmpty {
            guard let meta = IPCPeerAuthenticator.readSigningInfo(at: URL(fileURLWithPath: stagedAppPath)),
                  meta.teamID == reqTeam else {
                relaunchOldIfNeeded()
                return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Staged bundle Team ID mismatch before swap; aborting."))
            }
        }

        let previousHashes = IPCPeerAuthenticator.readAllSliceCDHashes(at: URL(fileURLWithPath: targetAppPath))
            .map { $0.map { String(format: "%02x", $0) }.joined() }

        // 3. Persist transaction journal BEFORE swapping (recording live helperPID so new app never deletes our staging dir!)
        var journal = UpdateTransactionJournal(
            transactionID: transactionID,
            helperPID: ProcessInfo.processInfo.processIdentifier,
            targetAppPath: targetAppPath,
            stagedAppPath: stagedAppPath,
            stagingRootPath: stagingRootPath,
            expectedVersion: expectedVersion,
            expectedCDHashes: Array(normalizedExpectedHashes).sorted(),
            previousCDHashes: previousHashes.sorted(),
            reEnableFinderExtension: reEnableFinderExtension,
            phase: .prepared,
            updatedAt: Date()
        )
        guard writeJournal(journal, to: txJournalURL) else {
            relaunchOldIfNeeded()
            return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "Failed to persist update transaction journal; update aborted safely."))
        }

        // 4. Single-syscall kernel-atomic swap: `targetAppPath` becomes NEW app, `stagedAppPath` becomes intact OLD backup!
        let swapRC = atomicSwapDirectories(pathA: stagedAppPath, pathB: targetAppPath)
        guard swapRC == 0 else {
            let errText = String(cString: strerror(errno))
            try? fm.removeItem(at: txJournalURL)
            relaunchOldIfNeeded()
            return finish(ApplyOutcome(
                succeeded: false,
                rolledBack: false,
                message: "Atomic RENAME_SWAP failed (errno=\(errno)): \(errText)"
            ))
        }

        journal.phase = .swapped
        journal.updatedAt = Date()
        _ = writeJournal(journal, to: txJournalURL)

        // 5. Strip quarantine and re-register embedded FinderSync extension as normal user.
        //    Persist any extension warning BEFORE launching the new app so it is deterministically visible on launch!
        _ = try? ProcessRunner.run(
            executablePath: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", targetAppPath],
            timeoutSeconds: 10
        )
        let extWarning = registerEmbeddedFinderExtension(in: targetAppPath, enable: reEnableFinderExtension)
        if let extWarning, !extWarning.isEmpty {
            try? Data((extWarning + "\n").utf8).write(to: pendingExtWarnURL, options: .atomic)
        } else {
            try? fm.removeItem(at: pendingExtWarnURL)
        }

        guard launchRelauncher else {
            journal.phase = .committed
            _ = writeJournal(journal, to: txJournalURL)
            try? fm.removeItem(at: txJournalURL)
            return finish(ApplyOutcome(succeeded: true, rolledBack: false, message: "Atomic swap completed (dry-run mode)."), extensionWarning: extWarning)
        }

        // 6. Launch updated app and require transaction-bound startup health ACK (`OK:<txID>:<ver>:<pid>`)
        let ackFile = "\(stagingRootPath)/update-ack-\(transactionID).txt"
        try? fm.removeItem(atPath: ackFile)

        let launchRes = try? ProcessRunner.run(
            executablePath: "/usr/bin/open",
            arguments: ["-n", targetAppPath, "--args", "--post-update", "--update-tx-id", transactionID, "--update-ack-file", ackFile],
            timeoutSeconds: 10
        )

        var confirmed = false
        var candidatePID: pid_t? = nil
        if launchRes?.terminationStatus == 0 {
            let expectedPrefix = "OK:\(transactionID):\(expectedVersion):"
            for _ in 0..<300 { // wait up to 30s for verified health ACK (accommodates macOS 15 first-launch XProtect/Gatekeeper checks)
                if let text = try? String(contentsOfFile: ackFile, encoding: .utf8) {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix(expectedPrefix),
                       let pidVal = Int32(trimmed.dropFirst(expectedPrefix.count)),
                       pidVal > 0,
                       processExecutableMatches(pid: pidVal, expectedAppBundlePath: targetAppPath) {
                        candidatePID = pidVal
                        confirmed = true
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }

        if confirmed {
            journal.phase = .committed
            _ = writeJournal(journal, to: txJournalURL)
            try? fm.removeItem(at: txJournalURL)
            try? fm.removeItem(atPath: stagingRootPath)
            return finish(
                ApplyOutcome(succeeded: true, rolledBack: false, message: "Updated to v\(expectedVersion) (PID \(candidatePID ?? 0)) and confirmed healthy startup."),
                extensionWarning: extWarning
            )
        }

        // 7. Startup ACK failed -> terminate any lingering candidate process AND confirm it actually exited BEFORE rolling back!
        let candidateExited = terminateLingeringCandidateProcesses(
            appBundlePath: targetAppPath,
            excludingPID: ProcessInfo.processInfo.processIdentifier
        )
        guard candidateExited else {
            return finish(ApplyOutcome(
                succeeded: false,
                rolledBack: false,
                message: "New version v\(expectedVersion) failed startup health check and refused to exit; previous backup preserved at \(stagingRootPath)."
            ))
        }

        let rollbackRC = atomicSwapDirectories(pathA: stagedAppPath, pathB: targetAppPath)
        if rollbackRC == 0 {
            let rbExtWarning = registerEmbeddedFinderExtension(in: targetAppPath, enable: reEnableFinderExtension)
            if let rbExtWarning, !rbExtWarning.isEmpty {
                try? Data((rbExtWarning + "\n").utf8).write(to: pendingExtWarnURL, options: .atomic)
            } else {
                try? fm.removeItem(at: pendingExtWarnURL)
            }
            journal.phase = .rolledBack
            _ = writeJournal(journal, to: txJournalURL)
            let outcome = finish(
                ApplyOutcome(succeeded: false, rolledBack: true, message: "New version v\(expectedVersion) failed startup health check; atomically rolled back to previous installation."),
                extensionWarning: rbExtWarning
            )
            // Clean up journal & staging dir BEFORE relaunching the restored app to prevent race with recovery
            try? fm.removeItem(at: txJournalURL)
            try? fm.removeItem(atPath: stagingRootPath)
            _ = try? ProcessRunner.run(
                executablePath: "/usr/bin/open",
                arguments: ["-n", targetAppPath],
                timeoutSeconds: 10
            )
            return outcome
        }

        return finish(ApplyOutcome(succeeded: false, rolledBack: false, message: "New version failed health check and rollback swap failed (errno=\(errno))."))
    }

    public struct PluginkitRegistration: Sendable, Equatable {
        public let statusMarker: String // "+", "-", "!", or ""
        public let isEnabled: Bool
        public let bundleID: String
        public let version: String?
        public let uuid: String?
        public let path: String

        public init(
            statusMarker: String,
            isEnabled: Bool,
            bundleID: String,
            version: String?,
            uuid: String?,
            path: String
        ) {
            self.statusMarker = statusMarker
            self.isEnabled = isEnabled
            self.bundleID = bundleID
            self.version = version
            self.uuid = uuid
            self.path = path
        }
    }

    /// Parses `pluginkit -m -D -v -i <bundleID>` lines into structured registrations including exact `.appex` paths.
    public static func parsePluginkitRegistrations(_ stdout: String, bundleID: String) -> [PluginkitRegistration] {
        var results: [PluginkitRegistration] = []
        for rawLine in stdout.components(separatedBy: .newlines) {
            guard rawLine.range(of: bundleID, options: .caseInsensitive) != nil else { continue }
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            var marker = ""
            if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") || trimmed.hasPrefix("!") {
                marker = String(trimmed.prefix(1))
            }
            // Tab-separated columns in `pluginkit -m -v`: "<flag> <bundleID>(<ver>)\t<UUID>\t<timestamp>\t<path>"
            let cols = rawLine.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            let path: String
            let uuid: String?
            if cols.count >= 4 {
                uuid = cols[1]
                path = cols[3]
            } else if let range = rawLine.range(of: "/.*\\.appex", options: .regularExpression) {
                uuid = cols.count >= 2 ? cols[1] : nil
                path = String(rawLine[range]).trimmingCharacters(in: .whitespaces)
            } else {
                continue
            }
            var version: String?
            if let openParen = cols[0].firstIndex(of: "("), let closeParen = cols[0].lastIndex(of: ")"), openParen < closeParen {
                version = String(cols[0][cols[0].index(after: openParen)..<closeParen])
            }
            results.append(PluginkitRegistration(
                statusMarker: marker,
                isEnabled: marker == "+",
                bundleID: bundleID,
                version: version,
                uuid: uuid,
                path: path
            ))
        }
        return results
    }

    /// Removes stale `pluginkit` registrations whose `.appex` path does not match `keepingAppexPath`,
    /// and gently terminates lingering `OclixFinderSync` processes from other install paths so macOS `pkd`
    /// reloads the active bundle's extension cleanly.
    public static func unregisterStaleFinderExtensions(keepingAppexPath: String?) -> [String] {
        let canonicalKeep = keepingAppexPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        var removedPaths: [String] = []
        if let res = try? ProcessRunner.run(
            executablePath: "/usr/bin/pluginkit",
            arguments: ["-m", "-D", "-v", "-i", OclixIPC.finderExtensionBundleIdentifier],
            timeoutSeconds: 8
        ), res.terminationStatus == 0 {
            let regs = parsePluginkitRegistrations(res.stdoutString, bundleID: OclixIPC.finderExtensionBundleIdentifier)
            for reg in regs {
                let canonicalReg = URL(fileURLWithPath: reg.path).resolvingSymlinksInPath().path
                if let keep = canonicalKeep, canonicalReg == keep {
                    continue
                }
                _ = try? ProcessRunner.run(
                    executablePath: "/usr/bin/pluginkit",
                    arguments: ["-r", reg.path],
                    timeoutSeconds: 6
                )
                removedPaths.append(reg.path)
            }
        }
        terminateStaleFinderExtensionProcesses(keepingAppexPath: canonicalKeep)
        return removedPaths
    }

    private static func terminateStaleFinderExtensionProcesses(keepingAppexPath: String?) {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let bytesCount = Int32(pids.count * MemoryLayout<pid_t>.size)
        let numPids = Int(proc_listallpids(&pids, bytesCount))
        guard numPids > 0 else { return }
        let bounded = min(numPids, pids.count)
        let expectedExec = keepingAppexPath.map {
            URL(fileURLWithPath: $0).appendingPathComponent("Contents/MacOS/OclixFinderSync").resolvingSymlinksInPath().path
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        for i in 0..<bounded {
            let pid = pids[i]
            if pid <= 0 || pid == selfPID { continue }
            var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let len = proc_pidpath(pid, &buf, UInt32(buf.count))
            guard len > 0 else { continue }
            let rawPath = String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard rawPath.hasSuffix("/OclixFinderSync.appex/Contents/MacOS/OclixFinderSync") else { continue }
            let canonicalPath = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().path
            if let expectedExec, canonicalPath == expectedExec {
                continue
            }
            _ = Darwin.kill(pid, SIGTERM)
        }
    }

    private static func registerEmbeddedFinderExtension(in appPath: String, enable: Bool) -> String? {
        let appexPath = "\(appPath)/Contents/PlugIns/OclixFinderSync.appex"
        guard FileManager.default.fileExists(atPath: appexPath) else { return nil }
        _ = unregisterStaleFinderExtensions(keepingAppexPath: appexPath)
        var warnings: [String] = []
        do {
            let addRes = try ProcessRunner.run(
                executablePath: "/usr/bin/pluginkit",
                arguments: ["-a", appexPath],
                timeoutSeconds: 10
            )
            if addRes.terminationStatus != 0 {
                warnings.append("pluginkit -a failed (\(addRes.terminationStatus))")
            }
        } catch {
            warnings.append("pluginkit -a error: \(error.localizedDescription)")
        }
        if enable {
            do {
                let enableRes = try ProcessRunner.run(
                    executablePath: "/usr/bin/pluginkit",
                    arguments: ["-e", "use", "-i", OclixIPC.finderExtensionBundleIdentifier],
                    timeoutSeconds: 10
                )
                if enableRes.terminationStatus != 0 {
                    warnings.append("pluginkit -e failed (\(enableRes.terminationStatus))")
                }
            } catch {
                warnings.append("pluginkit -e error: \(error.localizedDescription)")
            }
        }
        // Gently terminate any previous extension instance at the same path after swap so pkd respawns the new binary
        let expectedExec = URL(fileURLWithPath: appexPath)
            .appendingPathComponent("Contents/MacOS/OclixFinderSync")
            .resolvingSymlinksInPath().path
        let count = proc_listallpids(nil, 0)
        if count > 0 {
            var pids = [pid_t](repeating: 0, count: Int(count) + 64)
            let bytesCount = Int32(pids.count * MemoryLayout<pid_t>.size)
            let numPids = Int(proc_listallpids(&pids, bytesCount))
            if numPids > 0 {
                for i in 0..<min(numPids, pids.count) {
                    let pid = pids[i]
                    if pid <= 0 { continue }
                    var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                    let len = proc_pidpath(pid, &buf, UInt32(buf.count))
                    if len > 0 {
                        let p = URL(fileURLWithPath: String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self))
                            .resolvingSymlinksInPath().path
                        if p == expectedExec {
                            _ = Darwin.kill(pid, SIGTERM)
                        }
                    }
                }
            }
        }
        return warnings.isEmpty ? nil : warnings.joined(separator: "; ")
    }

    private static func processExecutableMatches(pid: pid_t, expectedAppBundlePath: String) -> Bool {
        guard Darwin.kill(pid, 0) == 0 else { return false }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        guard len > 0 else { return false }
        let bytes = pathBuf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        let actualPath = URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).resolvingSymlinksInPath().path
        let expectedExec = URL(fileURLWithPath: expectedAppBundlePath)
            .appendingPathComponent("Contents/MacOS/Oclix")
            .resolvingSymlinksInPath()
            .path
        return actualPath == expectedExec
    }

    /// Finds any running `Contents/MacOS/Oclix` binary inside `appBundlePath`, stops it cleanly,
    /// and returns `true` ONLY when all matched candidate processes are confirmed exited.
    private static func terminateLingeringCandidateProcesses(appBundlePath: String, excludingPID: pid_t) -> Bool {
        let expectedExec = URL(fileURLWithPath: appBundlePath)
            .appendingPathComponent("Contents/MacOS/Oclix")
            .resolvingSymlinksInPath()
            .path
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return true }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let bytesCount = Int32(pids.count * MemoryLayout<pid_t>.size)
        // NOTE: On Darwin/macOS, `proc_listallpids` returns the NUMBER OF PIDS (NOT byte count!).
        let numPids = Int(proc_listallpids(&pids, bytesCount))
        guard numPids > 0 else { return true }
        let boundedCount = min(numPids, pids.count)

        var targets: [pid_t] = []
        for i in 0..<boundedCount {
            let pid = pids[i]
            if pid <= 0 || pid == excludingPID { continue }
            var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let len = proc_pidpath(pid, &buf, UInt32(buf.count))
            if len > 0 {
                let path = URL(fileURLWithPath: String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self))
                    .resolvingSymlinksInPath().path
                if path == expectedExec {
                    targets.append(pid)
                }
            }
        }
        guard !targets.isEmpty else { return true }

        for pid in targets { _ = Darwin.kill(pid, SIGTERM) }
        for _ in 0..<30 {
            if targets.allSatisfy({ Darwin.kill($0, 0) != 0 && errno == ESRCH }) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        for pid in targets { _ = Darwin.kill(pid, SIGKILL) }
        for _ in 0..<20 {
            if targets.allSatisfy({ Darwin.kill($0, 0) != 0 && errno == ESRCH }) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return targets.allSatisfy({ Darwin.kill($0, 0) != 0 && errno == ESRCH })
    }

    private static func writeInstallRecord(_ record: UpdateInstallRecord, to url: URL) -> Bool {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try enc.encode(record)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func writeJournal(_ journal: UpdateTransactionJournal, to url: URL) -> Bool {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try enc.encode(journal)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
